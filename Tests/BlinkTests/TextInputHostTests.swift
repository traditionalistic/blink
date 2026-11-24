#if canImport(UIKit)
import Synchronization
import Testing
import UIKit
@testable import Blink

/// Host в ключевом окне: так UITextField/UITextView становятся первым ответчиком и в SwiftPM-тестах без UIApplication
/// (окно, клавиатура, marked text работают — проверено перед задачей 2 плана 25).
@MainActor private func windowed(_ content: @escaping @UIActor @Sendable (Scene) -> Void) async throws
  -> (UIWindow, BlinkHostView, Scene, FrameLoop) {
  let (view, scene, loop) = try await host(size: SIMD2(300, 400), content)
  let window = UIWindow(frame: view.frame)
  window.addSubview(view)
  window.makeKeyAndVisible()
  return (window, view, scene, loop)
}

/// UIActor отработал commit, main применил каждую версию островов (patch'и доставлены).
@MainActor private func caughtUp(_ view: BlinkHostView, _ scene: Scene) async -> Bool {
  await Task { @UIActor in await scene.commitTask?.value }.value
  return await eventuallyOnMain {
    view.islandViews.allSatisfy { scene.islands.entry($0.key)?.version == $0.value.version }
  }
}

@MainActor private func input(_ view: BlinkHostView) throws -> UIView & UITextInput {
  try #require(view.islandViews.values.first?.view as? UIView & UITextInput)
}

/// Фокус без системной клавиатуры: пустой inputView — её рамка (глобальные уведомления) не задевает host'ы
/// параллельных тестов; marked text и insertText — методы UITextInput, клавиатура им не нужна.
@MainActor private func focus(_ field: UIView & UITextInput) -> Bool {
  (field as? UITextField)?.inputView = UIView()
  (field as? UITextView)?.inputView = UIView()
  return field.becomeFirstResponder()
}

@MainActor private func text(_ v: UITextInput) -> String {
  (v as? UITextField)?.text ?? (v as? UITextView)?.text ?? ""
}

/// Выделение в UTF-16 offsets документа.
@MainActor private func selection(_ v: UITextInput) throws -> Range<Int> {
  let r = try #require(v.selectedTextRange)
  return v.offset(from: v.beginningOfDocument, to: r.start)..<v.offset(from: v.beginningOfDocument, to: r.end)
}

@MainActor private func select(_ v: UITextInput, _ r: Range<Int>) throws {
  let a = try #require(v.position(from: v.beginningOfDocument, offset: r.lowerBound))
  let b = try #require(v.position(from: v.beginningOfDocument, offset: r.upperBound))
  v.selectedTextRange = v.textRange(from: a, to: b)
}

private struct Focused: View {
  let draft: Draft
  let vertical: Bool
  var body: some View {
    VStack { TextField("Name", text: draft.binding, axis: vertical ? .vertical : .horizontal).frame(height: 40) }
  }
}

/// Программа пишет модель вне пересборки, затем родитель поля пересобирается — patch с новым поколением.
@MainActor private func replace(_ s: String, _ draft: Draft, _ scene: Scene, vertical: Bool) async {
  await Task { @UIActor in
    draft.text = s
    scene.setContent(Focused(draft: draft, vertical: vertical))
    scene.commit()
  }.value
}

/// Тесты с первым ответчиком — в очереди HostKeyboardTests: фокус и его снятие шлют глобальные уведомления клавиатуры.
extension HostKeyboardTests {
  /// Замена у поля в фокусе (план 25): документ идёт к ней, первый ответчик остаётся, выделение сохраняется и
  /// зажимается в новый документ, не разрезая составные символы; эхо равной строки выделение не трогает.
  @Test(arguments: [false, true]) func focusedReplacementKeepsTheClampedSelection(vertical: Bool) async throws {
    let draft = await Task { @UIActor in Draft(.plain) }.value
    let (window, view, scene, loop) = try await windowed { $0.setContent(Focused(draft: draft, vertical: vertical)) }
    let field = try input(view)
    defer { field.resignFirstResponder(); loop.stop(); window.isHidden = true }
    #expect(focus(field))
    field.insertText("hello world")
    #expect(await eventually { draft.text == "hello world" })
    try select(field, 3..<5)
    await replace("hello world", draft, scene, vertical: vertical)               // эхо: та же строка
    #expect(await caughtUp(view, scene))
    #expect(try selection(field) == 3..<5)
    await replace("HELLO", draft, scene, vertical: vertical)
    #expect(await caughtUp(view, scene))
    #expect(text(field) == "HELLO" && field.isFirstResponder)
    #expect(try selection(field) == 3..<5)
    await replace("HE", draft, scene, vertical: vertical)
    #expect(await caughtUp(view, scene))
    #expect(text(field) == "HE")
    #expect(try selection(field) == 2..<2)
    await replace("a😀b", draft, scene, vertical: vertical)                      // 2 — внутри суррогатной пары
    #expect(await caughtUp(view, scene))
    #expect(text(field) == "a😀b")
    #expect(try selection(field) == 1..<1)
    await replace("", draft, scene, vertical: vertical)
    #expect(await caughtUp(view, scene))
    #expect(text(field) == "" && field.isFirstResponder)
    #expect(try selection(field) == 0..<0)
  }

  /// Marked text (план 25): эхо правки с marked text документ не трогает; программная замена во время composition
  /// ждёт её конца и ложится один раз на unmark. Commit, сменивший строку (UIKit сообщает о выделении раньше правки),
  /// остаётся, хотя эхо прежней marked-правки отложено; отложенная замена побеждает и его. Teardown с marked text:
  /// фокус снят, а набранное — уже в модели (правка несёт строку вместе с marked text). Что настоящий IME или
  /// автоисправление дописывают при уходе фокуса, здесь не видно: программный marked text resign не завершает —
  /// это проверка на устройстве.
  @Test(arguments: [false, true]) func markedTextDefersReplacementUntilCompositionEnds(vertical: Bool) async throws {
    let draft = await Task { @UIActor in Draft(.plain) }.value
    let (window, view, scene, loop) = try await windowed { $0.setContent(Focused(draft: draft, vertical: vertical)) }
    let field = try input(view)
    defer { field.resignFirstResponder(); loop.stop(); window.isHidden = true }
    #expect(focus(field))
    field.insertText("he")
    field.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
    #expect(await eventually { draft.text == "heni" })
    #expect(await caughtUp(view, scene))
    #expect(field.markedTextRange != nil && text(field) == "heni")
    await replace("preset", draft, scene, vertical: vertical)
    #expect(await caughtUp(view, scene))
    #expect(field.markedTextRange != nil && text(field) == "heni")            // замена ждёт
    field.unmarkText()
    #expect(field.markedTextRange == nil && text(field) == "preset")
    #expect(await eventually { draft.text == "preset" })
    // Commit другой строкой (insertText поверх marked text), пока эхо marked-правки отложено: остаётся результат UIKit.
    try select(field, 6..<6)
    field.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
    #expect(await eventually { draft.text == "presetni" })
    #expect(await caughtUp(view, scene))
    field.insertText("X")
    #expect(field.markedTextRange == nil && text(field) == "presetX")
    #expect(await eventually { draft.text == "presetX" })
    // Настоящая замена, отложенная в composition, побеждает и такой commit.
    field.setMarkedText("yo", selectedRange: NSRange(location: 2, length: 0))
    #expect(await eventually { draft.text == "presetXyo" })
    await replace("other", draft, scene, vertical: vertical)
    #expect(await caughtUp(view, scene))
    #expect(field.markedTextRange != nil && text(field) == "presetXyo")
    field.insertText("Z")
    #expect(field.markedTextRange == nil && text(field) == "other")
    #expect(await caughtUp(view, scene))
    #expect(await Task { @UIActor in draft.text }.value == "other" && text(field) == "other")
    try select(field, 5..<5)
    field.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0))
    #expect(await eventually { draft.text == "otherx" })
    view.detach()
    #expect(!field.isFirstResponder)
    #expect(await Task { @UIActor in draft.text }.value == "otherx")
  }
}

@UIActor private final class InputActions {
  enum Field: Hashable { case first, second }
  let draft = Draft(.plain)
  var identity: FocusState<Field?>.Binding?
  var secondFocus: FocusState<Bool>.Binding?
  var selection: TextSelection?
  var submitted: [String] = []
}

private struct FocusForm: View {
  let actions: InputActions
  var handler = "inner"
  var blocking = false
  var firstPresent = true
  @FocusState private var identity: InputActions.Field?
  @FocusState private var secondFocus: Bool

  var body: some View {
    actions.identity = $identity
    actions.secondFocus = $secondFocus
    return VStack(spacing: 0) {
      if firstPresent {
        TextField("First", text: actions.draft.binding,
                  selection: Binding(get: { actions.selection }, set: { actions.selection = $0 }))
          .focused($identity, equals: .first)
          .submitLabel(.search)
          .onSubmit { actions.submitted.append("\(handler):\(actions.draft.text)") }
          .onSubmit(of: .search) { actions.submitted.append("search") }
          .submitScope(blocking)
          .onSubmit { actions.submitted.append("outer") }
          .frame(height: 40)
      }
      TextField("Second", text: .constant(""), axis: .vertical)
        .focused($identity, equals: .second)
        .focused($secondFocus)
        .onSubmit { actions.submitted.append("vertical") }
        .frame(height: 40)
    }
  }
}

private struct SendForm: View {
  let actions: InputActions
  @FocusState private var field: Bool

  var body: some View {
    VStack(spacing: 0) {
      TextField("Message", text: actions.draft.binding, axis: .vertical)
        .focused($field)
        .onSubmit { actions.submitted.append("return") }
        .frame(height: 40)
      Text("Send").frame(height: 40)
        .onTapGesture(submitting: $field, clearingText: true) { actions.submitted.append($0) }
        .accessibilityIdentifier("send")
    }
  }
}

extension HostKeyboardTests {
  @Test func focusAndSelectionFollowTheLiveFieldAndSubmitScope() async throws {
    let actions = await Task { @UIActor in InputActions() }.value
    let (view, scene, loop) = try await host(size: SIMD2(300, 400)) { $0.setContent(FocusForm(actions: actions)) }
    let islands = scene.source.snapshot.islands
    let first = try #require(view.islandViews[islands[0].id]?.view as? NativeTextField)
    let second = try #require(view.islandViews[islands[1].id]?.view as? NativeTextView)
    first.inputView = UIView()
    second.inputView = UIView()
    let window = UIWindow(frame: view.frame)
    defer { first.resignFirstResponder(); second.resignFirstResponder(); loop.stop(); window.isHidden = true }

    await Task { @UIActor in actions.identity?.wrappedValue = .first }.value
    #expect(await caughtUp(view, scene))
    #expect(!first.isFirstResponder)
    await Task { @UIActor in actions.identity?.wrappedValue = nil }.value
    #expect(await caughtUp(view, scene))
    window.addSubview(view)
    window.makeKeyAndVisible()
    #expect(!first.isFirstResponder)

    view.removeFromSuperview()
    await Task { @UIActor in actions.identity?.wrappedValue = .first }.value
    #expect(await caughtUp(view, scene))
    #expect(!first.isFirstResponder)
    window.addSubview(view)
    #expect(await eventuallyOnMain { first.isFirstResponder })
    first.insertText("a😀b")
    try select(first, 1..<3)
    // Программная запись selectedTextRange может не вызвать delegate. Доставляем тот же callback, что от UIKit.
    first.textFieldDidChangeSelection(first)
    let selected = await eventually { actions.draft.text == "a😀b" && actions.selection?.offsets(in: "a😀b") == 1..<3 }
    let observed = await Task { @UIActor in
      "\(actions.draft.text.debugDescription), \(String(describing: actions.selection?.offsets(in: actions.draft.text)))"
    }.value
    let nativeSelection = try selection(first)
    #expect(selected, "Model: \(observed), native: \(nativeSelection), tracking: \(first.session.tracksSelection)")
    let invalid = String.Index(utf16Offset: 2, in: "a😀b")
    await Task { @UIActor in
      actions.selection = TextSelection(insertionPoint: invalid)
      scene.setContent(FocusForm(actions: actions, handler: "fresh", blocking: true))
    }.value
    #expect(await caughtUp(view, scene))
    #expect(try selection(first) == 1..<3)
    #expect(first.returnKeyType == .search)
    first.insertText("X")
    _ = first.textFieldShouldReturn(first)
    #expect(await eventually { actions.submitted == ["fresh:aXb"] })

    await Task { @UIActor in actions.identity?.wrappedValue = .second }.value
    #expect(await eventuallyOnMain { second.isFirstResponder && !first.isFirstResponder })
    first.textFieldDidEndEditing(first)
    second.insertText("\n")
    #expect(await eventually { actions.identity?.wrappedValue == .second && actions.secondFocus?.wrappedValue == true })
    #expect(await Task { @UIActor in actions.submitted }.value == ["fresh:aXb"])
    await Task { @UIActor in actions.secondFocus?.wrappedValue = false }.value
    #expect(await eventuallyOnMain { !second.isFirstResponder })
    #expect(await eventually { actions.identity?.wrappedValue == nil })

    #expect(focus(first))
    #expect(await eventually { actions.identity?.wrappedValue == .first })
    await Task { @UIActor in scene.setContent(FocusForm(actions: actions, firstPresent: false)) }.value
    #expect(await eventually { actions.identity?.wrappedValue == nil })
    #expect(await eventuallyOnMain { !first.isFirstResponder && first.superview == nil })
  }

  @Test func sendClearsImmediatelyAndKeepsTheNextDraftAcrossTwoActivations() async throws {
    let actions = await Task { @UIActor in InputActions() }.value
    let (window, view, scene, loop) = try await windowed { $0.setContent(SendForm(actions: actions)) }
    let field = try input(view)
    defer { field.resignFirstResponder(); loop.stop(); window.isHidden = true }
    try #require(focus(field))
    func sendElement() -> BlinkAccessibilityElement? {
      view.accessibilityElements?.compactMap { $0 as? BlinkAccessibilityElement }
        .first { $0.accessibilityIdentifier == "send" }
    }
    try #require(await eventuallyOnMain { sendElement() != nil })
    let send = try #require(sendElement())
    let frame = send.accessibilityFrameInContainerSpace
    let old = try #require(scene.islands.entry(scene.source.snapshot.islands[0].id)?.content as? TextFieldContent)
    let gate = Atomic(false)
    let began = Atomic(false)
    let held = Task { @UIActor in began.store(true, ordering: .releasing); hold(gate) }
    defer { gate.store(true, ordering: .releasing) }
    try #require(await eventuallyOnMain { began.load(ordering: .acquiring) })

    field.insertText("hel")
    field.setMarkedText("lo", selectedRange: NSRange(location: 2, length: 0))
    try #require(field.markedTextRange != nil)
    #expect(view.deliver(.tap, at: CGPoint(x: frame.midX, y: frame.midY)))
    #expect(text(field).isEmpty && field.isFirstResponder && field.markedTextRange == nil)
    field.insertText("x")
    #expect(send.accessibilityActivate())
    #expect(text(field).isEmpty && field.isFirstResponder)
    field.insertText("y")
    old._updateView(field)
    #expect(text(field) == "y")

    gate.store(true, ordering: .releasing)
    await held.value
    #expect(await eventually { actions.submitted == ["hello", "x"] && actions.draft.text == "y" })
    #expect(await caughtUp(view, scene))
    #expect(text(field) == "y" && field.isFirstResponder)

    func patch() throws -> TextFieldContent {
      try #require(scene.islands.entry(scene.source.snapshot.islands[0].id)?.content as? TextFieldContent)
    }
    #expect(send.accessibilityActivate())
    #expect(await eventually { actions.submitted.last == "y" && actions.draft.text.isEmpty })
    #expect(await caughtUp(view, scene))
    let emptyA = try patch()
    field.insertText("z")
    #expect(send.accessibilityActivate())
    #expect(await eventually { actions.submitted.last == "z" && actions.draft.text.isEmpty })
    #expect(await caughtUp(view, scene))
    let emptyB = try patch()
    let acknowledgements = await Task { @UIActor in
      emptyA.text.isEmpty && emptyB.text.isEmpty && emptyA.epoch < emptyB.epoch
    }.value
    #expect(acknowledgements)
    field.insertText("next")
    emptyB._updateView(field)
    emptyA._updateView(field)
    #expect(text(field) == "next")
    #expect(await eventually { actions.draft.text == "next" })
  }
}

private struct Growing: View {
  let draft: Draft
  var width: Float?
  var body: some View {
    VStack { TextField("Message", text: draft.binding, axis: .vertical).lineLimit(1...3).frame(width: width) }
  }
}

/// Высота вертикального поля (план 25) — нативная мера UITextView: строка → несколько → потолок lineLimit, дальше
/// прокрутка внутри; ужатие выключает прокрутку. Ширина — предложенная, не прежняя рамка; Dynamic Type растит строку.
/// TextKit 2 при этом не откатывается на legacy layoutManager.
@MainActor
@Test func verticalFieldGrowsToItsLineLimitThenScrollsAndShrinks() async throws {
  let draft = await Task { @UIActor in Draft(.plain) }.value
  let (view, scene, loop) = try await host(size: SIMD2(300, 400)) { $0.setContent(Growing(draft: draft)) }
  defer { loop.stop() }
  let tv = try #require(view.islandViews.values.first?.view as? UITextView)
  let height = { scene.source.snapshot.islands.first?.size.y }
  let scale = max(1, tv.traitCollection.displayScale)
  func px(_ v: CGFloat) -> Float { Float((v * scale).rounded(.up) / scale) }
  func lines(_ n: Int) -> Float { px((tv.font?.lineHeight ?? 0) * CGFloat(n)) }
  #expect(await eventuallyOnMain { height() == lines(1) })
  type(tv, "a\n")
  #expect(await eventuallyOnMain { height() == lines(2) } && !tv.isScrollEnabled)
  type(tv, "a\nb\nc")
  let threeLines = px(tv.sizeThatFits(CGSize(width: tv.bounds.width, height: .greatestFiniteMagnitude)).height)
  #expect(await eventuallyOnMain { height() == threeLines } && !tv.isScrollEnabled)
  type(tv, "a\nb\nc\nd\ne")
  let capped = await eventuallyOnMain { height().map { abs($0 - threeLines) <= Float(1 / scale) } == true }
  #expect(capped && tv.isScrollEnabled, "Native height \(String(describing: height())) for three lines at \(threeLines)")
  type(tv, "a")
  #expect(await eventuallyOnMain { height() == lines(1) } && !tv.isScrollEnabled && tv.contentOffset == .zero)
  let words = String(repeating: "word ", count: 4)
  type(tv, words)
  let narrow = px(tv.sizeThatFits(CGSize(width: 120, height: CGFloat.greatestFiniteMagnitude)).height)
  #expect(await eventuallyOnMain { height() == lines(1) })
  #expect(narrow > lines(1))
  #expect(narrow < lines(3))
  await Task { @UIActor in scene.setContent(Growing(draft: draft, width: 120)); scene.commit() }.value
  #expect(await eventuallyOnMain { height() == narrow })
  // Шире: прежняя узкая рамка в новые constraints влезает — мерить по ней значило бы остаться в несколько строк.
  await Task { @UIActor in scene.setContent(Growing(draft: draft)); scene.commit() }.value
  #expect(await eventuallyOnMain { height() == lines(1) })
  type(tv, "a")
  #expect(await eventuallyOnMain { height() == lines(1) })
  let before = lines(1)
  await Task { @UIActor in scene.updateEnvironment { $0.dynamicTypeSize = .accessibility3 } }.value
  #expect(await eventuallyOnMain { (tv.font?.pointSize ?? 0) > 30 && height() == lines(1) } && lines(1) > before)
  #expect(tv.textLayoutManager != nil)
}

private struct Input: View {
  let kind: TextFieldSetup.Kind
  let draft: Draft
  var restyled = false
  var body: some View {
    field
      .keyboardType(restyled ? .numberPad : .emailAddress)
      .textContentType(restyled ? .oneTimeCode : .username)
      .textInputAutocapitalization(restyled ? .characters : .never)
      .autocorrectionDisabled(!restyled)
      .font(.system(size: restyled ? 30 : 20))
      .foregroundColor(restyled ? RGBA(r: 0, g: 1, b: 0) : RGBA(r: 1, g: 0, b: 0))
      .multilineTextAlignment(restyled ? .trailing : .center)
      .environment(\.layoutDirection, restyled ? .rightToLeft : .leftToRight)
      .frame(height: 120)
  }
  @ViewBuilder private var field: some View {
    switch kind {
    case .field: TextField("Name", text: draft.binding)
    case .secure: SecureField("Name", text: draft.binding)
    case .vertical: TextField("Name", text: draft.binding, axis: .vertical)
    case .editor: TextEditor(text: draft.binding)
    }
  }
}

/// Что поле показывает UIKit'у: признаки ввода и стиль.
private struct Look: Equatable {
  var keyboard: UIKeyboardType, content: UITextContentType?, caps: UITextAutocapitalizationType
  var correction: UITextAutocorrectionType, secure: Bool, size: CGFloat?, color: UIColor?, alignment: NSTextAlignment
  var direction: UISemanticContentAttribute

  @MainActor init(_ v: UIView) throws {
    if let f = v as? UITextField {
      (keyboard, content, caps, correction, secure) = (f.keyboardType, f.textContentType, f.autocapitalizationType,
                                                       f.autocorrectionType, f.isSecureTextEntry)
      (size, color, alignment) = (f.font?.pointSize, f.textColor, f.textAlignment)
    } else {
      let t = try #require(v as? UITextView)
      (keyboard, content, caps, correction, secure) = (t.keyboardType, t.textContentType, t.autocapitalizationType,
                                                       t.autocorrectionType, t.isSecureTextEntry)
      (size, color, alignment) = (t.font?.pointSize, t.textColor, t.textAlignment)
    }
    direction = v.semanticContentAttribute
  }

  init(keyboard: UIKeyboardType, content: UITextContentType?, caps: UITextAutocapitalizationType,
       correction: UITextAutocorrectionType, secure: Bool, size: CGFloat?, color: UIColor?, alignment: NSTextAlignment,
       direction: UISemanticContentAttribute) {
    (self.keyboard, self.content, self.caps, self.correction, self.secure) = (keyboard, content, caps, correction, secure)
    (self.size, self.color, self.alignment, self.direction) = (size, color, alignment, direction)
  }
}

/// Общая настройка полей (план 25), все четыре вида: признаки, secure, стиль приходят из окружения; пересборка с другими
/// признаками, стилем и Binding обновляет тот же native view (не пересоздаёт), следующая правка уходит в новый setter.
/// UITextView — TextKit 2; TextEditor своего размера не даёт (занимает предложенное) и прокручивается.
@MainActor
@Test(arguments: [TextFieldSetup.Kind.field, .secure, .vertical, .editor])
func fieldSetupAndCallbacksRefreshOnRebuild(kind: TextFieldSetup.Kind) async throws {
  let (first, second) = await Task { @UIActor in (Draft(.plain), Draft(.plain)) }.value
  let (view, scene, loop) = try await host(size: SIMD2(300, 400)) { $0.setContent(Input(kind: kind, draft: first)) }
  defer { loop.stop() }
  let native = try #require(view.islandViews.values.first?.view)
  let textView = kind == .vertical || kind == .editor
  #expect((native is UITextView) == textView && (native is UITextField) == !textView)
  #expect(try Look(native) == Look(keyboard: .emailAddress, content: .username, caps: .none, correction: .no,
                                   secure: kind == .secure, size: 20, color: UIColor(red: 1, green: 0, blue: 0, alpha: 1),
                                   alignment: .center, direction: .forceLeftToRight))
  if let tv = native as? UITextView {
    #expect(tv.textLayoutManager != nil && tv.isScrollEnabled == (kind == .editor))
    #expect(kind == .vertical ? tv.accessibilityLabel == "Name" : tv.accessibilityLabel == nil)
  }
  if kind == .editor { #expect(view.islandViews.values.first?.size == nil) }
  await Task { @UIActor in scene.setContent(Input(kind: kind, draft: second, restyled: true)); scene.commit() }.value
  #expect(await caughtUp(view, scene))
  #expect(view.islandViews.values.first?.view === native)
  #expect(try Look(native) == Look(keyboard: .numberPad, content: .oneTimeCode, caps: .allCharacters, correction: .default,
                                   secure: kind == .secure, size: 30, color: UIColor(red: 0, green: 1, blue: 0, alpha: 1),
                                   alignment: .left, direction: .forceRightToLeft))
  type(native, "42")
  #expect(await eventually { second.text == "42" && first.text.isEmpty })
}

private struct Labelled: View {
  var body: some View {
    VStack {
      TextField("Message", text: .constant(""), axis: .vertical).padding(4).accessibilityIdentifier("chat-field")
      TextField("Name", text: .constant(""), prompt: Text("Your name")).accessibilityLabel("Full name")
    }
  }
}

/// Доступность поля (план 25): VoiceOver видит сам системный view — заголовок или `.accessibilityLabel` его подпись,
/// `.accessibilityIdentifier` после других модификаторов — его id; Blink поверх своего элемента не заводит.
@MainActor
@Test func fieldViewsAreTheirOwnAccessibilityElements() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(300, 400)) { $0.setContent(Labelled()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 2 })
  let elements = view.accessibilityElements ?? []
  let message = try #require(elements.first as? UITextView)
  let name = try #require(elements.last as? UITextField)
  #expect(message.accessibilityIdentifier == "chat-field" && message.accessibilityLabel == "Message")
  #expect(name.accessibilityLabel == "Full name" && name.placeholder == "Your name")
}
#endif
