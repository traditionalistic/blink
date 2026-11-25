import Testing
import Dispatch
import Observation
import Synchronization
@testable import Blink

@UIActor @Observable private final class Model {
  var count = 0
  var a = 0
  var b = 0
  var x: Float = 10
  var name = "a"
}

@UIActor @Observable private final class Item: Identifiable {
  let id: Int
  var title: String
  var header = false
  init(_ id: Int) { self.id = id; title = "t\(id)" }
}

/// Модель, которую пишут с чужого потока (колбэк сети): Sendable за счёт Mutex, подписка — registrar вручную.
private final class Remote: Observable, Sendable {
  private let registrar = ObservationRegistrar()
  private let storage = Mutex(0)
  var count: Int {
    get { registrar.access(self, keyPath: \.count); return storage.withLock { $0 } }
    set { registrar.withMutation(of: self, keyPath: \.count) { storage.withLock { $0 = newValue } } }
  }
}

/// Счётчик вызовов body по имени view.
@UIActor private final class Calls {
  var n: [String: Int] = [:]
  func hit(_ k: String) { n[k, default: 0] += 1 }
}

@UIActor private final class Clock { var now = 0.0 }

/// Строки текстовых нод дерева в порядке документа.
@UIActor private func texts(_ s: Scene) -> [String] {
  var out: [String] = []
  func walk(_ n: Int32) {
    if s.tree.nodes[Int(n)].kind == .text { out.append(s.tree.texts[Int(s.tree.nodes[Int(n)].payload)].props.string) }
    for c in s.tree.children(of: n) { walk(c) }
  }
  walk(s.root)
  return out
}

/// Элемент, чей бокс — ViewBox<V>.
@UIActor private func element<V: View>(_ s: Scene, _: V.Type) -> Int32? {
  s.elements.boxes.firstIndex { $0 is ViewBox<V> }.map { Int32($0) }
}

private struct Reader: View {
  let m: Model
  let calls: Calls
  var body: some View {
    calls.hit("reader")
    return Text("\(m.count)")
  }
}

private struct Quiet: View {
  let calls: Calls
  var body: some View {
    calls.hit("quiet")
    return Text("q")
  }
}

private struct Screen: View {
  let m: Model
  let calls: Calls
  var body: some View {
    calls.hit("screen")
    return VStack { Reader(m: m, calls: calls); Quiet(calls: calls) }
  }
}

@Test @UIActor func writeRebuildsOnlyTheReadingElement() {
  let m = Model(), calls = Calls()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Screen(m: m, calls: calls)); s.commit()
  m.count = 5
  #expect(s.commit())
  #expect(texts(s) == ["5", "q"])
  #expect(calls.n == ["screen": 1, "reader": 2, "quiet": 1])
}

private struct Inner: View {
  let m: Model
  let calls: Calls
  var body: some View {
    calls.hit("inner")
    return Text("a\(m.a)")
  }
}

private struct Outer: View {
  let m: Model
  let calls: Calls
  var body: some View {
    calls.hit("outer")
    return VStack { Text("b\(m.b)"); Inner(m: m, calls: calls) }
  }
}

/// Чтения вложенного composite не достаются родителю.
@Test @UIActor func nestedReadsStayWithTheNestedElement() {
  let m = Model(), calls = Calls()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Outer(m: m, calls: calls)); s.commit()
  m.a = 1
  s.commit()
  #expect(texts(s) == ["b0", "a1"] && calls.n == ["outer": 1, "inner": 2])
  m.b = 1
  s.commit()
  #expect(texts(s) == ["b1", "a1"] && calls.n["outer"] == 2)
}

private struct Bar: View {
  let m: Model
  var body: some View { Rectangle(fill: .white).frame(width: m.x, height: 10) }
}

/// withAnimation вокруг записи в модель на UIActor анимирует, как у @State: onChange идёт синхронно в транзакции.
@Test @UIActor func withAnimationOnModelAnimates() {
  let m = Model(), clock = Clock()
  let s = Scene(viewport: SIMD2(200, 100))
  s.clock = { clock.now }
  s.setContent(Bar(m: m)); s.commit()
  withAnimation(.linear(duration: 1)) { m.x = 100 }
  s.commit()
  clock.now = 0.5; s.commit()
  let w = s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame.size.x)
  #expect(w == [55])
}

private struct RemoteReader: View {
  let m: Remote
  var body: some View { Text("\(m.count)") }
}

/// Запись с чужого потока: onChange не на UIActor → переход задачей; UIActor.isCurrent отличает потоки.
@Test @UIActor func writeFromAnotherThreadArrives() async throws {
  #expect(UIActor.isCurrent)
  let m = Remote()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(RemoteReader(m: m)); s.commit()
  let off = await Task.detached { m.count = 7; return UIActor.isCurrent }.value
  #expect(!off)
  let deadline = ContinuousClock.now + .seconds(2)
  while texts(s) != ["7"], ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(texts(s) == ["7"])
}

private struct Writer: View {
  let m: Model
  var body: some View {
    if m.count == 0 { m.count = 1 }
    return Text("w")
  }
}

/// Запись в модель во время body: читатель, собранный раньше в том же проходе, пересобирается следующим commit'ом.
@Test @UIActor func writeDuringBodyAppliesOnNextCommit() {
  let m = Model(), calls = Calls()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { Reader(m: m, calls: calls); Writer(m: m) })
  #expect(texts(s) == ["0", "w"])
  #expect(s.commit())
  #expect(texts(s) == ["1", "w"])
}

private struct Switch: View {
  let m: Model
  let mode: Int
  let calls: Calls
  var body: some View {
    if mode == 0 { Reader(m: m, calls: calls) } else if mode == 2 { Quiet(calls: calls) }
  }
}

/// Элемент удалён, его слот занят другим — запись в модель, которую читал удалённый, никого не пересобирает.
@Test @UIActor func removedElementIgnoresLaterWrites() {
  let m = Model(), calls = Calls()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Switch(m: m, mode: 0, calls: calls)); s.commit()
  let slot = element(s, Reader.self)
  s.setContent(Switch(m: m, mode: 1, calls: calls)); s.commit()
  s.setContent(Switch(m: m, mode: 2, calls: calls)); s.commit()
  #expect(slot != nil && element(s, Quiet.self) == slot)
  m.count = 9
  #expect(!s.commit())
  #expect(calls.n["quiet"] == 1 && texts(s) == ["q"])
}

private struct Rows: View {
  let items: [Item]
  var body: some View { VStack { ForEach(items) { Text($0.title) } } }
}

/// Чтения в content ForEach подписывают composite, в чьём body стоит ForEach.
@Test @UIActor func forEachRowReadsUpdateTheRow() {
  let items = (0..<5).map(Item.init)
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Rows(items: items))
  s.commit()
  items[3].title = "new"
  s.commit()
  #expect(texts(s) == ["t0", "t1", "t2", "new", "t4"])
}

/// Строки List строятся и вне прохода родителя (сдвиг окна): их чтения всё равно подписаны.
@Test @UIActor func listRowReadsSurviveLeavingAndReenteringTheWindow() {
  let items = (0..<1000).map(Item.init)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(List(items, estimatedRowHeight: 20) { Text($0.title).frame(height: 20) })
  s.commit()
  items[3].title = "new"
  s.commit()
  #expect(texts(s).prefix(5) == ["t0", "t1", "t2", "new", "t4"])
  let scroll = s.tree.children(of: s.root)[0]
  let id = s.tree.scroll(scroll).id
  s.scrollOffsets.set(id, SIMD2(0, 10_000)); s.commit()           // строка 3 ушла
  #expect(!texts(s).contains("new"))
  items[3].title = "gone"      // снимает подписку строки 3 из прошлого окна; пересборка List её не ставит — строки нет
  s.commit()
  s.scrollOffsets.set(id, SIMD2(0, 0)); s.commit()                // вернулась — собрана и подписана сдвигом окна
  #expect(texts(s).prefix(5) == ["t0", "t1", "t2", "gone", "t4"])
  items[3].title = "again"                                        // сработать может только подписка возвращения
  s.commit()
  #expect(texts(s).prefix(5) == ["t0", "t1", "t2", "again", "t4"])
}

private struct Editor: View {
  @Bindable var m: Model
  var body: some View { Text("e") }
  var name: Binding<String> { $m.name }
}

private struct Form: View {
  @State private var m = Model()
  let calls: Calls
  var body: some View {
    calls.hit("form")
    return VStack { Text(m.name); Editor(m: m) }
  }
}

/// Модель в @State, $m.name из дочернего @Bindable пишет — родитель, читающий name, пересобирается.
@Test @UIActor func bindableWriteFromChildRebuildsReadingParent() {
  let calls = Calls()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Form(calls: calls)); s.commit()
  let editor = element(s, Editor.self)!
  (s.elements.boxes[Int(editor)] as! ViewBox<Editor>).view.name.wrappedValue = "b"
  #expect(s.commit())
  #expect(texts(s) == ["b", "e"] && calls.n["form"] == 2)
}

private struct Paused: View {
  let m: Model
  var body: some View { TimelineView(.animation(paused: true)) { _ in Text("\(m.count)") } }
}

/// Содержимое TimelineView собирается вне body родителя — его чтения подписывают сам TimelineView.
@Test @UIActor func pausedTimelineContentReadsUpdate() {
  let m = Model()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Paused(m: m)); s.commit()
  m.count = 3
  s.commit()
  #expect(texts(s) == ["3"])
}

/// Поиск липкого заголовка выше окна (stickyHeaders) читает строки вне окна — их запись пересобирает List.
@Test @UIActor func stickyHeaderSearchReadsUpdateTheList() {
  let items = (0..<1000).map(Item.init)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(List(items, estimatedRowHeight: 20) { Text($0.title).frame(height: 20) }.stickyHeaders { $0.header })
  s.commit()
  let scroll = s.tree.children(of: s.root)[0]
  let list = s.tree.children(of: scroll)[0]
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 10_000))
  for _ in 0..<10 where s.commit() {}                               // окно и высоты улеглись
  #expect(!s.commit() && s.tree.list(list).stickyRow == -1)
  items[300].header = true                                          // строка 300 ни разу не была в окне
  s.commit()
  #expect(s.tree.list(list).stickyRow == 300)
}

private struct Ticking: View {
  let m: Model
  var body: some View { TimelineView(.animation) { _ in Text("\(m.count)") } }
}

/// Кадры TimelineView с неизменной моделью не ставят подписку заново; запись всё ещё доходит.
@Test @UIActor func timelineFramesDoNotPileUpSubscriptions() {
  let m = Model(), clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(Ticking(m: m)); s.commit()
  let before = ElementBox.observationInstalls
  for _ in 0..<120 { clock.now += 1.0 / 60; s.commit() }
  #expect(ElementBox.observationInstalls - before <= 2)
  m.count = 4
  clock.now += 1.0 / 60; s.commit()
  #expect(texts(s) == ["4"])
}

/// Сдвиги окна List без записей подписывают только въехавшие строки, а не всё окно на каждом сдвиге.
@Test @UIActor func listWindowShiftsDoNotPileUpSubscriptions() {
  let items = (0..<1000).map(Item.init)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(List(items, estimatedRowHeight: 20) { Text($0.title).frame(height: 20) })
  s.commit()
  let scroll = s.tree.children(of: s.root)[0]
  let list = s.tree.children(of: scroll)[0], id = s.tree.scroll(scroll).id
  func window() -> Range<Int> { Int(s.tree.list(list).first)..<Int(s.tree.list(list).first + s.tree.list(list).built) }
  var seen = Set(window())
  let initial = seen.count, before = ElementBox.observationInstalls
  var shifts = 0, rows = 0
  for k in 1...12 {
    let w = window()
    s.scrollOffsets.set(id, SIMD2(0, Double(k * 60))); s.commit()
    if window() != w { shifts += 1 }
    rows += window().count
    seen.formUnion(window())
  }
  let installs = ElementBox.observationInstalls - before, entered = seen.count - initial
  #expect(shifts >= 10 && installs <= entered && entered < rows)
  let row = Int(s.tree.list(list).first) + 2
  items[row].title = "moved"
  s.commit()
  #expect(texts(s).contains("moved"))
}

/// Пишущий поток задержан между willSet и сохранением: commit, запущенный переходом, читает старое значение, а
/// перепроверка после него — новое.
private final class Gate: Sendable {
  let reached = Atomic<Bool>(false)
  let release = DispatchSemaphore(value: 0)
  let stored = DispatchSemaphore(value: 0)
}

private final class Gated: Observable, Sendable {
  private let registrar = ObservationRegistrar()
  private let storage = Mutex(0)
  let gate = Gate()
  var count: Int {
    get { registrar.access(self, keyPath: \.count); return storage.withLock { $0 } }
    set {
      registrar.willSet(self, keyPath: \.count)
      gate.reached.store(true, ordering: .sequentiallyConsistent)
      gate.release.wait()
      storage.withLock { $0 = newValue }
      gate.stored.signal()
      registrar.didSet(self, keyPath: \.count)
    }
  }
}

private struct GatedReader: View {
  let m: Gated
  var body: some View {
    let v = m.count
    // Пересборка от перехода: прочитали старое — только теперь пишущий поток сохраняет значение.
    if m.gate.reached.exchange(false, ordering: .sequentiallyConsistent) { m.gate.release.signal(); m.gate.stored.wait() }
    return Text("\(v)")
  }
}

@Test @UIActor func offActorWriteLandingAfterTheCommitIsRechecked() async {
  let m = Gated()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(GatedReader(m: m)); s.commit()
  let writer = Task.detached { m.count = 7 }
  for _ in 0..<400 where texts(s) != ["7"] { try? await Task.sleep(for: .milliseconds(5)) }
  await writer.value
  #expect(texts(s) == ["7"])
}

/// Одна подписка List на все строки: срабатывание одной строки переподписывает всё окно — вторая запись в ту же
/// строку тоже доходит.
@Test @UIActor func secondWriteToTheSameListRowArrives() {
  let items = (0..<1000).map(Item.init)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(List(items, estimatedRowHeight: 20) { Text($0.title).frame(height: 20) })
  s.commit()
  items[3].title = "a"; s.commit()
  #expect(texts(s).prefix(5) == ["t0", "t1", "t2", "a", "t4"])
  items[3].title = "b"; s.commit()
  #expect(texts(s).prefix(5) == ["t0", "t1", "t2", "b", "t4"])
}

private struct TickRows: View {
  let items: [Item]
  var body: some View { TimelineView(.animation) { _ in VStack { ForEach(items) { Text($0.title) } } } }
}

/// То же для строк ForEach внутри TimelineView без кадра между записями.
@Test @UIActor func secondWriteToTheSameTimelineRowArrives() {
  let items = (0..<4).map(Item.init), clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(TickRows(items: items)); s.commit()
  items[2].title = "a"; s.commit()
  #expect(texts(s) == ["t0", "t1", "a", "t3"])
  items[2].title = "b"; s.commit()
  #expect(texts(s) == ["t0", "t1", "b", "t3"])
}

private struct TickRange: View {
  let items: [Item]
  var body: some View { TimelineView(.animation) { _ in VStack { ForEach(0..<items.count) { Text(items[$0].title) } } } }
}

/// ForEach по диапазону (те же id — путь без перестановок) внутри TimelineView: вторая запись доходит.
@Test @UIActor func secondWriteToTheSameRangeForEachRowArrives() {
  let items = (0..<4).map(Item.init), clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(TickRange(items: items)); s.commit()
  items[1].title = "a"; s.commit()
  #expect(texts(s) == ["t0", "a", "t2", "t3"])
  items[1].title = "b"; s.commit()
  #expect(texts(s) == ["t0", "b", "t2", "t3"])
}

/// Держит вызывающий поток до сигнала (синхронно: из async-контекста wait недоступен).
private func block(_ s: DispatchSemaphore) { s.wait() }

/// Пачка срабатываний одного токена с чужого потока — одна задача перехода.
@Test @UIActor func offActorBurstHopsOnce() async {
  let m = Remote(), spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  for _ in 0..<5 { r.setRoot(RemoteReader(m: m), under: root) }    // пять подписок одного токена
  let done = DispatchSemaphore(value: 0)
  Task.detached { m.count = 1; done.signal() }
  block(done)                                                     // UIActor занят: переходы ещё не выполнялись
  await Task { @UIActor in }.value
  #expect(spy.invalidated.count == 1)
}

/// 30 записей в одну строку List: у каждой строки свой токен — подписка на запись одна, а не по одной на строку окна.
@Test @UIActor func writesToOneListRowDoNotMultiplyWindowSubscriptions() {
  let items = (0..<1000).map(Item.init)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(List(items, estimatedRowHeight: 20) { Text($0.title).frame(height: 20) })
  s.commit()
  let list = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  let w = Int(s.tree.list(list).built), before = ElementBox.observationInstalls
  for k in 0..<30 { items[3].title = "w\(k)"; s.commit() }
  #expect(ElementBox.observationInstalls - before <= 30 + w)
  #expect(texts(s).prefix(5) == ["t0", "t1", "t2", "w29", "t4"])
}

/// То же для строк ForEach внутри TimelineView.
@Test @UIActor func writesToOneTimelineRowDoNotMultiplySubscriptions() {
  let items = (0..<8).map(Item.init), clock = Clock()
  let s = Scene(viewport: SIMD2(100, 400))
  s.clock = { clock.now }
  s.setContent(TickRows(items: items)); s.commit()
  let before = ElementBox.observationInstalls
  for k in 0..<30 { items[2].title = "w\(k)"; clock.now += 1.0 / 60; s.commit() }
  #expect(ElementBox.observationInstalls - before <= 30 + items.count)
  #expect(texts(s)[2] == "w29")
}

/// Не-@Observable флаг теста: content строки пишет в чужую строку, пока идёт сдвиг окна.
@UIActor private final class Trigger { var target: Item? }

/// Запись в строку во время прохода её владельца (сдвиг окна List): сработавшая строка подписывается снова, и
/// следующая запись в неё доходит.
@Test @UIActor func rowWrittenDuringItsOwnersPassStaysSubscribed() {
  let items = (0..<1000).map(Item.init), trigger = Trigger()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(List(items, estimatedRowHeight: 20) { item in
    if item.id == 5, let t = trigger.target { trigger.target = nil; t.title = "during" }
    return Text(item.title).frame(height: 20)
  })
  s.commit()
  let scroll = s.tree.children(of: s.root)[0]
  trigger.target = items[3]
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 20)); s.commit()   // окно сдвинулось, строка 3 осталась
  s.commit()
  #expect(texts(s).contains("during"))
  items[3].title = "after"
  s.commit()
  #expect(texts(s).contains("after"))
}

/// Замыкание ForEach исполняет Blink даже без пользовательского composite-владельца.
@Test @UIActor func primitiveRootForEachObservesAndReplacesModels() {
  let original = (0..<3).map(Item.init)
  let replacement = (0..<3).map(Item.init)
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(VStack { ForEach(original) { Text($0.title) } }); s.commit()
  original[0].title = "first"; s.commit()
  #expect(texts(s) == ["first", "t1", "t2"])
  s.setContent(VStack { ForEach(replacement) { Text($0.title) } }); s.commit()
  replacement[0].title = "replacement"; s.commit()
  #expect(texts(s) == ["replacement", "t1", "t2"])
}

/// Таймлайн заново создаёт List: поздняя запись не должна вызывать по callback на каждый прошлый кадр.
@Test @UIActor func timelineListKeepsLiveSubscriptionsBounded() {
  let items = (0..<20).map(Item.init), spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  r.setRoot(TimelineView(.animation) { _ in
    List(items, estimatedRowHeight: 20) { Text($0.title).frame(height: 20) }
  }, under: root)
  let timeline = r.rootElement
  r.tree.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  for frame in 1...120 { r.time = Double(frame) / 60; r.rebuildElement(timeline) }
  #expect(r.tree.texts.contains { $0.props.string == "t3" })
  #expect(spy.invalidated.isEmpty, "замена подписки не инвалидирует UI")
  spy.invalidated.removeAll()
  items[3].title = "late"
  #expect(!spy.invalidated.isEmpty && spy.invalidated.count <= 2)
  for e in Set(spy.invalidated) { r.store.markNeedsBuild(e) }
  r.rebuildDirty()
  #expect(r.tree.texts.contains { $0.props.string == "late" })
}

/// Записи одной inline-строки не оставляют по регистрации на остальных строках при каждой пересборке composite.
@Test @UIActor func compositeForEachKeepsLiveSubscriptionsBounded() {
  let items = (0..<8).map(Item.init), spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Rows(items: items), under: root)
  for k in 0..<30 {
    items[0].title = "w\(k)"
    for e in Set(spy.invalidated) { r.store.markNeedsBuild(e) }
    spy.invalidated.removeAll()
    r.rebuildDirty()
  }
  #expect(spy.invalidated.isEmpty, "замена подписки не инвалидирует UI")
  spy.invalidated.removeAll()
  items[7].title = "late"
  #expect(!spy.invalidated.isEmpty && spy.invalidated.count <= 2)
  for e in Set(spy.invalidated) { r.store.markNeedsBuild(e) }
  r.rebuildDirty()
  #expect(r.tree.texts.contains { $0.props.string == "late" })
}

private struct SelectedRows: View {
  let items: [Item]
  let names: Bool
  var body: some View { ForEach(items) { Text(names ? $0.title : String($0.header)) } }
}

/// Новые входы переключают и модель с тем же id, и прочитанное свойство — прежняя подписка не замораживает read set.
@Test @UIActor func freshInputsReplaceObservationReadSets() {
  let old = [Item(0)], current = [Item(0)]
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(SelectedRows(items: old, names: true)); s.commit()
  for _ in 0..<5 { s.setContent(SelectedRows(items: current, names: false)); s.commit() }
  current[0].header = true; s.commit()
  #expect(texts(s) == ["true"])
  s.setContent(SelectedRows(items: current, names: true)); s.commit()
  current[0].title = "name"; s.commit()
  #expect(texts(s) == ["name"])
}
