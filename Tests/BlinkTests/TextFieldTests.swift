import Testing
import Synchronization
@testable import Blink

enum DraftSetter: Sendable { case plain, rejecting, uppercasing, lagging }

/// Модель поля вне view, без @State: тест пишет её как программа (вне пересборки), а setter её не инвалидирует —
/// patch обязан дойти до main сам. Общая с host-тестами полей (TextInputHostTests).
@UIActor final class Draft {
  var text = ""
  var taps: [String] = []
  let setter: DraftSetter
  init(_ setter: DraftSetter) { self.setter = setter }
  var binding: Binding<String> {
    Binding(get: { self.text }, set: { v in
      switch self.setter {
      case .plain, .lagging: self.text = v
      case .rejecting: break
      case .uppercasing: self.text = v.uppercased()
      }
    })
  }
}

/// Поле и под ним обычная тап-цель (y 40…60), которая читает модель.
private struct Form: View {
  let draft: Draft
  @State private var rebuilds = 0
  var body: some View {
    VStack(spacing: 0) {
      TextField("Name", text: binding).frame(height: 40)
      Rectangle(fill: .white).frame(height: 20).onTapGesture { draft.taps.append(draft.text) }
    }
  }
  /// `.lagging` — как дочерняя view, которой родитель отдал value и setter: getter — значение, снятое при body, setter
  /// пишет модель и пересобирает родителя. Сразу после setter'а getter отдаёт старое — подтвердит пересборка.
  private var binding: Binding<String> {
    guard draft.setter == .lagging else { return draft.binding }
    let value = draft.text
    return Binding(get: { value }, set: { [draft] v in
      draft.text = v
      rebuilds += 1
    })
  }
}

/// Держит очередь UIActor (своя DispatchSerialQueue, не общий пул), пока main не откроет gate: всё, что main поставит
/// в неё до этого, разберётся после. Ожидание — опросом, не семафором: семафор, который отпускает поток ниже по QoS,
/// Thread Performance Checker отмечает как инверсию приоритетов.
@UIActor private func hold(_ gate: borrowing Atomic<Bool>) { while !gate.load(ordering: .acquiring) {} }

/// Нативный документ сценария: строка вместо UITextField поверх той же сессии. composing — идёт marked text: patch
/// откладывается сессией, как у UITextField/UITextView.
@MainActor private final class Document {
  let session: TextFieldSession
  var text = ""   // как модель сценария на старте
  var composing = false
  /// Сколько patch'ей записано в документ: равная строка не пишется (сбросила бы выделение).
  var writes = 0
  init(_ c: TextFieldContent) { session = TextFieldSession(c) }
  func type(_ s: String) { text = s; session.edited(s) }
  func deliver(_ c: TextFieldContent) {
    guard let c = session.admit(c, composing: composing) else { return }
    write(c)
  }
  /// Composition завершилась, строка документа та же: отложенный patch — сейчас.
  func unmark() {
    composing = false
    if let c = session.resume(document: text, composing: false) { write(c) }
  }
  /// IME заменил marked text строкой s (кандидат, insertText) — порядок UIKit: сперва выделение (composition уже
  /// кончилась), потом правка, которая читает документ, каким он стал к этому времени.
  func commit(_ s: String) {
    text = s
    composing = false
    if let c = session.resume(document: text, composing: false) { write(c) }
    session.edited(text)
  }
  private func write(_ c: TextFieldContent) {
    guard let t = session.patch(c, document: text) else { return }
    text = t
    writes += 1
  }
}

/// Шаг сценария: main и UIActor вперемешку, задержку UIActor задаёт выбор patch'а, который доставлен.
enum FieldStep: Sendable {
  /// main: пользователь правит документ — правка уходит в очередь сцены.
  case type(String)
  /// UIActor разобрал очередь и отработал commit; снимается последний patch (k-й sync — patch k).
  case sync
  /// main: дошёл patch k (0 — исходный, с которым создан view).
  case deliver(Int)
  /// UIActor: программа пишет модель вне пересборки.
  case write(String)
  /// UIActor: пересборка родителя поля, как после записи @State.
  case rebuild
  /// main: обычный тап в ту же очередь.
  case tap
  /// Промежуточная проверка: нативный документ сейчас такой.
  case document(String)
  /// main правит документ, пока UIActor занят; снимается patch, который main прочёл бы в окне между разбором
  /// очереди и commit'ом (зеркало синхронизируется в любой момент, по прошлому уведомлению).
  case typeInWindow(String)
  /// main: IME правит документ marked text'ом — правка уходит, composition идёт.
  case compose(String)
  /// main: composition завершилась (unmark), строка документа та же.
  case unmark
  /// main: composition завершилась другой строкой; выделение — раньше правки.
  case commit(String)
}

struct FieldScenario: Sendable, CustomTestStringConvertible {
  let name: String
  var setter = DraftSetter.plain
  let steps: [FieldStep]
  let document: String
  let model: String
  let writes: Int
  var taps: [String] = []
  var testDescription: String { name }
}

private let scenarios: [FieldScenario] = [
  FieldScenario(name: "delayed echo of an older edit keeps newer input",
                steps: [.type("a"), .sync, .type("ab"), .type("abc"), .deliver(1), .document("abc"), .sync,
                        .deliver(2)],
                document: "abc", model: "abc", writes: 0),
  FieldScenario(name: "delayed empty echo keeps newer input",
                steps: [.type("h"), .deliver(0), .document("h"), .sync, .deliver(1)], document: "h", model: "h",
                writes: 0),
  FieldScenario(name: "rejecting setter restores the model", setter: .rejecting,
                steps: [.type("a"), .sync, .type("ab"), .deliver(1), .sync, .deliver(2)],
                document: "", model: "", writes: 1),
  FieldScenario(name: "normalizing setter is read back", setter: .uppercasing,
                steps: [.type("a"), .sync, .deliver(1), .type("Ab"), .sync, .deliver(2)],
                document: "AB", model: "AB", writes: 2),
  FieldScenario(name: "external clear before a queued edit wins, later input is kept",
                steps: [.type("hello"), .sync, .deliver(1), .write(""), .type("hellox"), .sync, .deliver(2),
                        .document(""), .type("y"), .sync, .deliver(3)],
                document: "y", model: "y", writes: 1),
  FieldScenario(name: "external clear after a queued edit wins",
                steps: [.type("hello"), .sync, .deliver(1), .type("hellox"), .write(""), .rebuild, .sync, .deliver(2)],
                document: "", model: "", writes: 1),
  FieldScenario(name: "nonempty replacement before a queued edit wins",
                steps: [.type("hello"), .sync, .deliver(1), .write("preset"), .type("hellox"), .sync, .deliver(2)],
                document: "preset", model: "preset", writes: 1),
  FieldScenario(name: "nonempty replacement after a queued edit wins",
                steps: [.type("hello"), .sync, .deliver(1), .type("hellox"), .write("preset"), .rebuild, .sync,
                        .deliver(2)],
                document: "preset", model: "preset", writes: 1),
  FieldScenario(name: "lagging getter confirms late, newer input is kept", setter: .lagging,
                steps: [.type("a"), .sync, .type("ab"), .sync, .deliver(1), .document("ab"), .deliver(2)],
                document: "ab", model: "ab", writes: 0),
  FieldScenario(name: "lagging getter's stale readback never reaches main", setter: .lagging,
                steps: [.type("a"), .sync, .deliver(1), .typeInWindow("ab"), .deliver(2), .document("ab"), .sync,
                        .deliver(3)],
                document: "ab", model: "ab", writes: 0),
  FieldScenario(name: "replacement during composition waits for unmark, then wins",
                steps: [.type("he"), .sync, .deliver(1), .compose("heni"), .write("preset"), .rebuild, .sync,
                        .deliver(2), .document("heni"), .unmark],
                document: "preset", model: "preset", writes: 1),
  FieldScenario(name: "normalization during composition is applied once after unmark", setter: .uppercasing,
                steps: [.compose("ni"), .sync, .deliver(1), .document("ni"), .compose("nih"), .sync, .deliver(2),
                        .document("nih"), .unmark],
                document: "NIH", model: "NIH", writes: 1),
  FieldScenario(name: "only the latest replacement pending in composition is applied",
                steps: [.compose("a"), .write("x"), .rebuild, .sync, .deliver(1), .write("y"), .rebuild, .sync,
                        .deliver(2), .document("a"), .unmark],
                document: "y", model: "y", writes: 1),
  FieldScenario(name: "an echo pending at unmark never overwrites newer composed text",
                steps: [.compose("に"), .sync, .deliver(1), .compose("日本"), .unmark, .document("日本"), .sync,
                        .deliver(2)],
                document: "日本", model: "日本", writes: 0),
  FieldScenario(name: "a commit that changes the string keeps UIKit's result over a pending echo",
                steps: [.type("he"), .sync, .deliver(1), .compose("heni"), .sync, .deliver(2), .commit("heX"),
                        .document("heX"), .sync, .deliver(3)],
                document: "heX", model: "heX", writes: 0),
  FieldScenario(name: "a replacement pending in composition still wins over a changing commit",
                steps: [.type("he"), .sync, .deliver(1), .compose("heni"), .write("preset"), .rebuild, .sync,
                        .deliver(2), .commit("heX"), .document("preset"), .sync, .deliver(3)],
                document: "preset", model: "preset", writes: 1),
  FieldScenario(name: "edit reaches the model before an ordinary tap",
                steps: [.type("hello"), .tap, .sync, .deliver(1)], document: "hello", model: "hello", writes: 0,
                taps: ["hello"]),
]

/// Протокол поля (план 25): правки идут очередью сцены, после каждой — текущий setter и getter; patch несёт поколение
/// замен и границу правок. Старое эхо (и пустое) не перетирает более новый ввод, отвергнутое и нормализованное
/// возвращается в документ, программная замена побеждает правки старого документа, тап после правки видит её.
/// Во время composition документ не трогается: замена или нормализация ждёт unmark и применяется одна, последняя.
@Test(arguments: scenarios) @MainActor func nativeDocumentAndModelConverge(_ row: FieldScenario) async throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  let draft = await Task { @UIActor in
    let d = Draft(row.setter)
    scene.setContent(Form(draft: d))
    scene.commit()
    return d
  }.value
  let notified = Atomic<Int>(0)
  scene.observeMirror { notified.add(1, ordering: .relaxed) }
  let island = try #require(scene.source.snapshot.islands.first).id
  let tap = try #require(scene.source.hitTest(SIMD2(50, 50), mask: .tap))
  func patch() throws -> TextFieldContent { try #require(scene.islands.entry(island)?.content as? TextFieldContent) }
  var patches = [try patch()]
  let doc = Document(patches[0])
  var typed = false, seen = 0
  for step in row.steps {
    switch step {
    case .type(let s):
      doc.type(s)
      typed = true
    case .sync:
      await Task { @UIActor in await scene.commitTask?.value }.value
      let now = notified.load(ordering: .relaxed)
      if typed { #expect(now > seen, "patch после правки доходит до main и без инвалидации") }
      typed = false
      seen = now
      patches.append(try patch())
    case .deliver(let k):
      doc.deliver(patches[k])
    case .write(let s):
      await Task { @UIActor in draft.text = s }.value
    case .rebuild:
      await Task { @UIActor in scene.setContent(Form(draft: draft)) }.value
    case .tap:
      scene.dispatch(GestureEvent(kind: .tap, target: tap, location: SIMD2(50, 50)))
    case .document(let s):
      #expect(doc.text == s)
    case .typeInWindow(let s):
      let gate = Atomic<Bool>(false)
      let held = Task { @UIActor in hold(gate) }
      doc.type(s)                                             // разбор — сразу после hold, commit — после снимка
      let window = Task { @UIActor in scene.islands.entry(island)?.content as? TextFieldContent }
      gate.store(true, ordering: .releasing)
      await held.value
      patches.append(try #require(await window.value))
      typed = true
    case .compose(let s):
      doc.composing = true
      doc.type(s)
      typed = true
    case .unmark:
      doc.unmark()
    case .commit(let s):
      doc.commit(s)
      typed = true
    }
  }
  let (model, taps) = await Task { @UIActor in (draft.text, draft.taps) }.value
  #expect(doc.text == row.document)
  #expect(model == row.model)
  #expect(doc.writes == row.writes)
  #expect(taps == row.taps)
}

/// Setter, синхронно убравший поле из дерева (setContent из setter'а), не воскрешает его остров в реестре: иначе main
/// держал бы мёртвый view спрятанным, без teardown.
@Test @MainActor func setterThatRemovesTheFieldDoesNotResurrectItsIsland() async throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  await Task { @UIActor [scene] in
    scene.setContent(TextField("Name", text: Binding(get: { "" }, set: { [weak scene] _ in
      scene?.setContent(EmptyView())
    })))
    scene.commit()
  }.value
  let island = try #require(scene.source.snapshot.islands.first).id
  let content = try #require(scene.islands.entry(island)?.content as? TextFieldContent)
  TextFieldSession(content).edited("x")
  await Task { @UIActor in }.value
  #expect(scene.islands.entry(island) == nil)
}

#if canImport(UIKit)
import UIKit

private struct Field: View {
  let draft: Draft
  var show = true
  var body: some View {
    VStack { if show { TextField("Name", text: draft.binding).frame(height: 30) } }
  }
}

/// Пользователь правит поле: UIKit шлёт `.editingChanged` (UITextField) или textViewDidChange (UITextView) на каждую
/// правку документа. Общий с TextInputHostTests.
@MainActor func type(_ v: UIView, _ s: String) {
  if let f = v as? UITextField {
    f.text = s
    f.sendActions(for: .editingChanged)
  } else if let t = v as? UITextView {
    t.text = s
    t.delegate?.textViewDidChange?(t)
  }
}

@MainActor private func textField(_ view: BlinkHostView) throws -> UITextField {
  try #require(view.islandViews.values.first?.view as? UITextField)
}


/// Жизнь поля (план 25): правка, принятая до detach, доходит по порядку; detach снимает сессию — удержанный старый
/// UITextField молчит; reattach — новый view и новая сессия того же владельца; удаление поля из дерева — смерть
/// владельца: правка ещё живой сессии, разобранная после смерти, теряется, удержанный view молчит, а владелец
/// освобождается — сессия и сцена его не держат.
@MainActor
@Test func textFieldOwnerOutlivesSessionsAndDiesWithTheField() async throws {
  let draft = await Task { @UIActor in Draft(.plain) }.value
  let (view, scene, loop) = try await host { $0.setContent(Field(draft: draft)) }
  defer { loop.stop() }
  let first = try textField(view)
  #expect(first.placeholder == "Name")
  let gate = Atomic<Bool>(false)
  let held = Task { @UIActor in hold(gate) }
  type(first, "a")
  view.detach()
  gate.store(true, ordering: .releasing)
  await held.value
  #expect(await eventually { draft.text == "a" })            // принята до detach — разобрана после teardown
  type(first, "zzz")                                         // старая сессия снята teardown'ом
  await Task { @UIActor in }.value
  #expect(await Task { @UIActor in draft.text }.value == "a")
  let loop2 = try view.attach(scene: scene)
  defer { loop2.stop() }
  let second = try textField(view)
  #expect(second !== first && second.text == "a")
  type(second, "ab")
  #expect(await eventually { draft.text == "ab" })
  weak let owner: TextFieldBox? = await Task { @UIActor in scene.elements.fields.values.first }.value
  #expect(owner != nil)
  let removal = Task { @UIActor in scene.setContent(Field(draft: draft, show: false)) }
  type(second, "abc")                // сессия ещё жива, но в очереди — после удаления поля
  await removal.value
  #expect(await eventuallyOnMain { second.superview == nil })
  type(second, "abcd")               // удержанный view после teardown
  await Task { @UIActor in }.value
  #expect(await Task { @UIActor in draft.text }.value == "ab")
  #expect(owner == nil)
}
#endif
