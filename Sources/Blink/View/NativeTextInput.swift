#if canImport(UIKit)
import UIKit

/// Native view поля (план 25) — общее у UITextField и UITextView острова: сессия, настройка, composition, запись
/// patch'а с сохранением выделения. Свойства-требования у обоих классов UIKit уже есть.
@MainActor protocol NativeTextInput: UIView, UITextInput {
  var session: TextFieldSession { get }
  /// Настройка, уже положенная во view; nil — ещё ни одной.
  var applied: TextFieldSetup? { get set }
  /// Идёт composition: marked text (IME, диктовка), у UITextView — и Writing Tools. Patch ждёт её конца.
  var isComposing: Bool { get }
  var document: String { get }
  func setDocument(_ text: String)
  /// Своя часть настройки (подсказка, secure, подпись); стиль и признаки — configureStyle.
  func configure(_ setup: TextFieldSetup)
  /// Размер на предложенную ширину; nil — остров заполняет constraints.
  func fit(_ width: Float) -> SIMD2<Float>?
  /// Teardown: фокус, сессия, callbacks.
  func dismantle()
  var font: UIFont? { get set }
  var textColor: UIColor? { get set }
  var textAlignment: NSTextAlignment { get set }
  var keyboardType: UIKeyboardType { get set }
  var textContentType: UITextContentType! { get set }
  var autocapitalizationType: UITextAutocapitalizationType { get set }
  var autocorrectionType: UITextAutocorrectionType { get set }
  var returnKeyType: UIReturnKeyType { get set }
}

extension NativeTextInput {
  var isComposing: Bool { markedTextRange != nil }

  /// Patch с UIActor. Во время composition — отложен целиком (session.admit): ни текста, ни выделения, ни стиля ради
  /// эха. Иначе — настройка, если сменилась, и текст, если patch его меняет (равный не пишется — выделение цело).
  @discardableResult func receive(_ c: TextFieldContent) -> Bool {
    session.focus = c.focus
    session.tracksSelection = c.tracksSelection
    guard let c = session.admit(c, composing: isComposing) else { return false }
    let configured = applied != c.setup
    if configured {
      configureStyle(c.setup)
      configure(c.setup)
      applied = c.setup
    }
    guard session.accepts(c) else { return configured }
    session.writing = true
    defer { session.writing = false }
    let replacement = session.patch(c, document: document)
    if let replacement { replace(with: replacement) }
    if let offsets = c.selection, offsets != selectedOffsets { select(offsets) }
    if c.tracksSelection { session.rememberSelection(selectedOffsets) }
    return configured || replacement != nil
  }

  /// Composition могла кончиться (правка, выделение, конец редактирования): отложенный patch — сейчас, после
  /// документа, каким его оставил UIKit (session.resume); размер — заново, host мерил документ до patch'а.
  func settle() {
    guard !session.writing, let c = session.resume(document: document, composing: isComposing,
                                                   selection: session.tracksSelection ? selectedOffsets : nil)
    else { return }
    if receive(c) { BlinkIsland.invalidateSize(self) }
  }

  /// Документ — t; выделение остаётся на месте, зажатое в t по границам составных символов (эмодзи, суррогатные пары
  /// не режутся). Offsets UITextInput — UTF-16, как у NSString.
  private var selectedOffsets: Range<Int>? {
    guard let range = selectedTextRange else { return nil }
    let start = offset(from: beginningOfDocument, to: range.start)
    let end = offset(from: beginningOfDocument, to: range.end)
    return start >= 0 && start <= end ? start..<end : nil
  }

  private func select(_ offsets: Range<Int>) {
    guard let a = position(from: beginningOfDocument, offset: offsets.lowerBound),
          let b = position(from: beginningOfDocument, offset: offsets.upperBound) else { return }
    selectedTextRange = textRange(from: a, to: b)
  }

  private func replace(with t: String) {
    let old = selectedOffsets
    setDocument(t)
    guard let old else { return }
    let s = t as NSString
    func clamp(_ i: Int) -> Int {
      let i = min(max(i, 0), s.length)
      return i < s.length ? s.rangeOfComposedCharacterSequence(at: i).location : i
    }
    select(clamp(old.lowerBound)..<clamp(old.upperBound))
  }

  func documentChanged() {
    guard !session.writing else { return }
    session.edited(document, selection: session.tracksSelection ? selectedOffsets : nil)
  }

  func selectionChanged() {
    if session.tracksSelection { documentChanged() }
    settle()
  }

  func activate(_ descriptor: SubmitActivation, gesture: UInt32) {
    guard session.targets(descriptor) else { return }
    if markedTextRange != nil { unmarkText() }
    guard !isComposing else { return }
    settle()
    documentChanged()
    guard session.activate(descriptor, gesture: gesture), descriptor.clears else { return }
    session.writing = true
    let changed = !document.isEmpty
    if changed { setDocument("") }
    if selectedOffsets != 0..<0 { select(0..<0) }
    session.writing = false
    if changed, applied?.kind == .vertical { BlinkIsland.invalidateSize(self) }
  }

  func refreshFocus() {
    guard let scene = session.scene, !session.focus.isEmpty else { return }
    let requests = session.focus.filter { session.handledFocus[$0.target.id] != $0.revision }
    guard !requests.isEmpty else { return }
    var desired: FocusRequest?
    for request in requests where request.wanted {
      let match = scene.islands.focusTarget(request.target.id)
      guard let island = match.island,
            (scene.islands.entry(island)?.content as? TextFieldContent)?.field == session.field else { continue }
      #if DEBUG
      if match.ambiguous { print("Blink FocusState: multiple candidates, focusing the first") }
      #endif
      desired = request
      break
    }
    if desired != nil {
      guard window != nil, !isHidden, !bounds.isEmpty, isUserInteractionEnabled else { return }
      if isFirstResponder { session.focused(true) }
      else if !becomeFirstResponder() { return }
    } else if isFirstResponder, requests.contains(where: { !$0.wanted && $0.revision != 0 }) {
      if !resignFirstResponder() { return }
    }
    for request in requests { session.handledFocus[request.target.id] = request.revision }
  }

  /// Стиль и признаки ввода из окружения. Шрифт — тот же CTFont, что у Text (FontTable), Dynamic Type уже в его размере;
  /// выравнивание leading/trailing — по направлению окружения, как у Text.
  private func configureStyle(_ s: TextFieldSetup) {
    font = FontTable.shared.ctFont(for: s.font) as UIFont
    textColor = s.textColor
    textAlignment = switch s.alignment {
    case .leading: .natural
    case .center: .center
    case .trailing: s.rightToLeft ? .left : .right
    }
    semanticContentAttribute = s.rightToLeft ? .forceRightToLeft : .forceLeftToRight
    keyboardType = s.traits.keyboard.flatMap(UIKeyboardType.init(rawValue:)) ?? .default
    textContentType = s.traits.contentType.map(UITextContentType.init(rawValue:))
    autocapitalizationType = s.traits.autocapitalization.flatMap { UITextAutocapitalizationType(rawValue: $0.raw) }
      ?? .sentences
    autocorrectionType = s.traits.autocorrectionDisabled ? .no : .default
    returnKeyType = s.traits.returnKey.flatMap { UIReturnKeyType(rawValue: $0.rawValue) } ?? .default
  }
}

extension TextFieldSetup {
  /// Доля непрозрачности системного placeholderText от цвета текста (label).
  static let placeholderOpacity: CGFloat = 0.3

  var textColor: UIColor {
    UIColor(red: CGFloat(color.r), green: CGFloat(color.g), blue: CGFloat(color.b), alpha: CGFloat(color.a))
  }
  /// Подсказка — цвет текста окружения с прозрачностью placeholderText: системный цвет следует теме UIKit и на тёмной
  /// сцене Blink в светлой теме системы почти не виден.
  var placeholderColor: UIColor { textColor.withAlphaComponent(CGFloat(color.a) * Self.placeholderOpacity) }
}

/// UITextField поля (однострочное, SecureField), сессия — в нём. `.editingChanged` — UIAction, а не target-action: та
/// идёт через UIApplication и без неё (тесты без host-приложения) не доходит; действие поле держит само — оно ловит
/// поле слабо. Сам себе delegate — ради конца composition (смена выделения, конец редактирования).
final class NativeTextField: UITextField, NativeTextInput, UITextFieldDelegate {
  static let editAction = UIAction.Identifier("dev.blink.textField.edited")
  let session: TextFieldSession
  var applied: TextFieldSetup?
  /// Подпись VoiceOver без своей: заголовок, если подсказкой показан prompt (иначе заголовок и есть подсказка).
  private var titleLabel: String?

  init(_ c: TextFieldContent) {
    session = TextFieldSession(c)
    super.init(frame: .zero)
    delegate = self
    addAction(UIAction(identifier: Self.editAction) { [weak self] _ in
      guard let self else { return }
      documentChanged()
      settle()
    }, for: .editingChanged)
  }

  required init?(coder: NSCoder) { fatalError("NativeTextField: только программно") }

  var document: String { text ?? "" }
  func setDocument(_ text: String) { self.text = text }

  func configure(_ s: TextFieldSetup) {
    isSecureTextEntry = s.kind == .secure
    attributedPlaceholder = NSAttributedString(string: s.prompt ?? s.title,
                                               attributes: [.foregroundColor: s.placeholderColor])
    titleLabel = s.title.isEmpty ? nil : s.title
  }

  /// `.accessibilityLabel` поля host кладёт сюда же; без неё — заголовок.
  override var accessibilityLabel: String? {
    get { super.accessibilityLabel ?? titleLabel }
    set { super.accessibilityLabel = newValue }
  }

  /// Ширина — предложенная, высота — строка поля по его шрифту.
  func fit(_ width: Float) -> SIMD2<Float>? {
    let h = sizeThatFits(CGSize(width: CGFloat(width), height: .greatestFiniteMagnitude)).height
    return SIMD2(width, Float(h.rounded(.up)))
  }

  override func didMoveToWindow() { super.didMoveToWindow(); refreshFocus() }
  func textFieldDidChangeSelection(_ textField: UITextField) { selectionChanged() }
  func textFieldDidBeginEditing(_ textField: UITextField) { session.focused(true) }
  func textFieldDidEndEditing(_ textField: UITextField) { settle(); session.focused(false) }
  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard !isComposing else { return true }
    documentChanged()
    session.submit()
    return true
  }

  /// Фокус — первым: уходя, UIKit может дописать документ (принять автоисправление, завершить marked text) — эта
  /// правка ещё уходит живому владельцу. Затем сессия молчит, действие и delegate сняты.
  func dismantle() {
    resignFirstResponder()
    session.end()
    removeAction(identifiedBy: Self.editAction, for: .editingChanged)
    delegate = nil
  }
}

/// UITextView поля (вертикальный TextField, TextEditor), сессия — в нём. TextKit 2: legacy layoutManager не трогаем —
/// обращение к нему откатило бы view на TextKit 1. Сам себе delegate: правка, выделение, конец редактирования и
/// Writing Tools (итог — только простой текст: документ поля — String).
final class NativeTextView: UITextView, NativeTextInput, UITextViewDelegate {
  let session: TextFieldSession
  var applied: TextFieldSetup?
  private let kind: TextFieldSetup.Kind
  /// Подсказка: у UITextView своей нет. Не элемент доступности — элемент сам view, подпись — заголовок.
  let placeholder = UILabel()
  private var titleLabel: String?

  init(_ c: TextFieldContent) {
    session = TextFieldSession(c)
    kind = c.setup.kind
    super.init(frame: .zero, textContainer: nil)
    delegate = self
    backgroundColor = .clear
    allowedWritingToolsResultOptions = [.plainText]
    if kind == .vertical {
      // Как однострочное поле: без внутренних отступов, высота — сами строки.
      textContainerInset = .zero
      textContainer.lineFragmentPadding = 0
      isScrollEnabled = false
    }
    placeholder.isAccessibilityElement = false
    placeholder.isHidden = true
    addSubview(placeholder)
  }

  required init?(coder: NSCoder) { fatalError("NativeTextView: только программно") }

  var isComposing: Bool { markedTextRange != nil || isWritingToolsActive }
  var document: String { text ?? "" }

  func setDocument(_ text: String) {
    self.text = text
    showPlaceholder()
  }

  func configure(_ s: TextFieldSetup) {
    placeholder.text = s.prompt ?? s.title
    placeholder.font = font
    placeholder.textColor = s.placeholderColor
    placeholder.textAlignment = textAlignment
    placeholder.semanticContentAttribute = semanticContentAttribute
    titleLabel = s.title.isEmpty ? nil : s.title
    showPlaceholder()
    setNeedsLayout()
  }

  private func showPlaceholder() { placeholder.isHidden = !document.isEmpty || (placeholder.text ?? "").isEmpty }

  override var accessibilityLabel: String? {
    get { super.accessibilityLabel ?? titleLabel }
    set { super.accessibilityLabel = newValue }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard !placeholder.isHidden else { return }
    let inset = textContainerInset, pad = textContainer.lineFragmentPadding
    let w = max(0, bounds.width - inset.left - inset.right - 2 * pad)
    let h = placeholder.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
    placeholder.frame = CGRect(x: inset.left + pad, y: inset.top, width: w, height: h)
  }

  /// Вертикальное поле: высота — нативная мера UITextView на предложенную ширину (TextKit 2: отступы, отступ строки,
  /// пустая строка после последнего перевода) в пределах строк lineLimit; выше потолка — прокрутка внутри, ужатие
  /// её выключает. Мера и границы округлены вверх до пикселя: дробь не дёргает высоту и прокрутку. TextEditor своего
  /// размера не даёт — документ на каждый символ не перемеряется.
  func fit(_ width: Float) -> SIMD2<Float>? {
    guard kind == .vertical else { return nil }
    let scale = max(1, traitCollection.displayScale)
    func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded(.up) / scale }
    let content = px(sizeThatFits(CGSize(width: CGFloat(width), height: .greatestFiniteMagnitude)).height)
    let line = font?.lineHeight ?? 0
    let insets = textContainerInset.top + textContainerInset.bottom
    let limits = applied?.lines
    let lo = px(line * CGFloat(limits?.min ?? 1) + insets)
    var hi = limits.map { px(line * CGFloat($0.max) + insets) } ?? .infinity
    if let limits, content > hi, abs(textContainer.size.width - CGFloat(width)) <= 1 / scale,
       let cap = lineCap(limits.max) {
      hi = max(lo, px(cap + insets))
    }
    let scrolls = content > hi
    if isScrollEnabled != scrolls {
      isScrollEnabled = scrolls
      if !scrolls { contentOffset = .zero }
    }
    return SIMD2(width, Float(min(max(content, lo), hi)))
  }

  private func lineCap(_ limit: Int) -> CGFloat? {
    guard let manager = textLayoutManager else { return nil }
    var remaining = limit
    var bottom: CGFloat = 0
    manager.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
      for line in fragment.textLineFragments {
        remaining -= 1
        bottom = fragment.layoutFragmentFrame.minY + line.typographicBounds.maxY
        if remaining == 0 { return false }
      }
      return true
    }
    return remaining == 0 && bottom > 0 ? bottom : nil
  }

  func textViewDidChange(_ textView: UITextView) {
    documentChanged()
    showPlaceholder()
    if kind == .vertical { BlinkIsland.invalidateSize(self) }
    settle()
  }
  override func didMoveToWindow() { super.didMoveToWindow(); refreshFocus() }
  func textViewDidChangeSelection(_ textView: UITextView) { selectionChanged() }
  func textViewDidBeginEditing(_ textView: UITextView) { session.focused(true) }
  func textViewDidEndEditing(_ textView: UITextView) { settle(); session.focused(false) }
  func textViewWritingToolsDidEnd(_ textView: UITextView) { settle() }

  /// Порядок — как у NativeTextField.dismantle.
  func dismantle() {
    resignFirstResponder()
    session.end()
    delegate = nil
  }
}

extension TextFieldContent: UIViewRepresentable {
  @MainActor func makeUIView() -> UIView {
    switch setup.kind {
    case .field, .secure: NativeTextField(self)
    case .vertical, .editor: NativeTextView(self)
    }
  }

  @MainActor func updateUIView(_ view: UIView) { (view as? NativeTextInput)?.receive(self) }

  @MainActor func sizeThatFits(_ proposal: SIMD2<Float>, uiView view: UIView) -> SIMD2<Float>? {
    (view as? NativeTextInput)?.fit(proposal.x)
  }

  /// Teardown (поле удалено, host отцеплен) — NativeTextInput.dismantle.
  @MainActor static func dismantleUIView(_ view: UIView) { (view as? NativeTextInput)?.dismantle() }
}
#endif
