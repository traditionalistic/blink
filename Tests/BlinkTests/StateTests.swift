import Testing
import Observation
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), green = RGBA(r: 0, g: 1, b: 0)

@UIActor final class DirtySpy: Invalidating {
  var invalidated: [Int32] = []
  func invalidate(_ box: StateBox) { invalidated.append(box.element) }
}

@UIActor enum BodyCounter {
  static var counts: [String: Int] = [:]
  static func hit(_ key: String) { counts[key, default: 0] += 1 }
  static func reset() { counts = [:] }
}

private struct Counter: View {
  @State fileprivate var count = 1
  var label: String
  var body: some View {
    BodyCounter.hit("Counter")
    return VStack {
      if count > 1 { Rectangle(fill: green) }
      Rectangle(fill: red)
    }
  }
}

private struct Static: View, Equatable {
  var n: Int
  var body: some View {
    BodyCounter.hit("Static")
    return Rectangle(fill: red)
  }
}

private struct Screen: View {
  var body: some View {
    VStack {
      Static(n: 1)
      Counter(label: "a")
      Counter(label: "b")
    }
  }
}

/// Screen → VStack → TupleView → [Static, Counter, Counter]
@UIActor private func tupleChildren(_ r: Reconciler) -> [Int32] {
  r.store.children(of: r.store.children(of: r.store.children(of: r.rootElement)[0])[0])
}

@Test @UIActor func stateWriteRebuildsOnlyThatElement() {
  BodyCounter.reset()
  let spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  #expect(BodyCounter.counts["Counter"] == 2 && BodyCounter.counts["Static"] == 1)
  let kids = tupleChildren(r)
  #expect(kids.count == 3)
  let boxB = r.store.boxes[Int(kids[2])] as! ViewBox<Counter>
  #expect(boxB.hasDynamicProperties)
  boxB.view.count = 2                       // запись через handle: StateBox → owner.invalidate
  #expect(spy.invalidated == [kids[2]])
  r.store.markNeedsBuild(kids[2])           // то, что сделает Scene.invalidate (Task 8)
  r.rebuildDirty()
  #expect(BodyCounter.counts["Counter"] == 3 && BodyCounter.counts["Static"] == 1)   // пересобрался только b
  let vs = r.tree.children(of: root)[0]
  let bNodes = r.tree.children(of: r.tree.children(of: vs)[2])
  #expect(bNodes.count == 2 && r.tree.paint[Int(bNodes[0])].fill == green)         // green встал перед red
  #expect(!r.store.isDirty(r.rootElement))
}

@Test @UIActor func statePersistsWhenParentRecreatesView() {
  let spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  let kids = tupleChildren(r)
  let box = r.store.boxes[Int(kids[1])] as! ViewBox<Counter>
  box.view.count = 3
  r.store.markNeedsBuild(kids[1]); r.rebuildDirty()
  r.setRoot(Screen(), under: root)          // родитель пересоздал Counter(label:) с count = 1 по умолчанию
  let box2 = r.store.boxes[Int(kids[1])] as! ViewBox<Counter>
  #expect(box2 === box && box2.view.count == 3)      // тот же бокс, значение из StateBox, не initial
  let vs = r.tree.children(of: root)[0]
  #expect(r.tree.children(of: r.tree.children(of: vs)[1]).count == 2)
}

@Test @UIActor func equatableViewSkipsBodyAndKeepsNodeOrder() {
  BodyCounter.reset()
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  let vs = r.tree.children(of: root)[0]
  let order = r.tree.children(of: vs)
  r.setRoot(Screen(), under: root)
  #expect(BodyCounter.counts["Static"] == 1)          // Equatable и равен → body не вызван
  #expect(BodyCounter.counts["Counter"] == 4)         // non-Equatable → пересчитан
  #expect(r.tree.children(of: vs) == order)           // соседи после пропущенного поддерева не сдвинулись
  let staticBox = r.store.boxes[Int(tupleChildren(r)[0])] as! ViewBox<Static>
  #expect(!staticBox.hasDynamicProperties)            // Mirror больше не зовётся
}

@Test @UIActor func bindingWritesThroughToState() {
  let spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  let c = Counter(label: "x")
  r.setRoot(c, under: root)
  let b = c.$count
  b.wrappedValue = 7
  #expect(c.count == 7 && spy.invalidated == [r.rootElement])
}

/// Сбежавший Binding переживает свою Scene: сцену рушит целиком, willFree() по её элементам не зовётся,
/// и бокс остаётся «живым». owner weak → запись просто кладёт значение; unowned дал бы trap.
@Test @UIActor func bindingOutlivesItsScene() async {
  var scene: Scene? = Scene(viewport: SIMD2(100, 100))
  let c = Counter(label: "z")
  scene!.setContent(c)
  let b = c.$count
  await scene!.commitTask?.value          // плановый commit отработал и отпустил self
  weak var dead: Scene?
  dead = scene
  scene = nil
  #expect(dead == nil)                    // сцена действительно освобождена, иначе тест ничего не проверяет
  b.wrappedValue = 42                     // owner уже nil: значение пишется, invalidate никуда не уходит
  #expect(b.wrappedValue == 42)
}

@Test @UIActor func writeBeforeBindingIsIgnored() {
  let c = Counter(label: "y")
  c.count = 9                                          // ещё не в иерархии: некуда писать
  #expect(c.count == 1)
}

@Test @UIActor func staleBindingAfterRemovalDoesNotInvalidate() {
  let spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  let kids = tupleChildren(r)
  let b = (r.store.boxes[Int(kids[1])] as! ViewBox<Counter>).view.$count
  r.setRoot(VStack { Rectangle(fill: red) }, under: root)   // другой корневой тип → всё поддерево Screen удалено
  let before = spy.invalidated
  b.wrappedValue = 7                                        // мёртвый бокс: значение пишется, invalidate не уходит
  #expect(b.wrappedValue == 7 && spy.invalidated == before)
  #expect(r.store.elements[Int(kids[1])].flags.isEmpty)     // освобождённый слот не помечен задним числом
  let recycled = r.store.make(typeID: ObjectIdentifier(Never.self), node: RenderTree.none, box: nil, env: 0)
  #expect(r.store.elements[Int(recycled)].flags == .needsBuild)   // слот из freeList приходит чистым
}

/// Equatable-обёртка пропускает свой body, но грязного потомка обязана пересобрать (hasDirtyChild → descendDirty).
private struct Shell: View, Equatable {
  var tag: Int
  var body: some View {
    BodyCounter.hit("Shell")
    return VStack { Counter(label: "in") }
  }
}

@Test @UIActor func equatableSkipStillRebuildsDirtyChild() {
  BodyCounter.reset()
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Shell(tag: 1), under: root)
  let vsElement = r.store.children(of: r.rootElement)[0]
  let counterElement = r.store.children(of: vsElement)[0]
  let shellStack = r.tree.children(of: root)[0]
  let order = r.tree.children(of: shellStack)
  (r.store.boxes[Int(counterElement)] as! ViewBox<Counter>).view.count = 2
  r.store.markNeedsBuild(counterElement)
  r.setRoot(Shell(tag: 1), under: root)               // Equatable-равен, но с грязным потомком
  #expect(BodyCounter.counts["Shell"] == 1)           // body обёртки пропущен
  #expect(BodyCounter.counts["Counter"] == 2)         // ровно одна пересборка грязного потомка
  #expect(r.tree.children(of: shellStack) == order)   // порядок нод под обёрткой цел
  let inner = r.tree.children(of: order[0])
  #expect(inner.count == 2 && r.tree.paint[Int(inner[0])].fill == green)
  #expect(!r.store.isDirty(r.rootElement))
}

/// Обёртки вперемешку с обычными полями: офсеты должны попасть ровно в @State/@Environment.
private struct Mixed: View {
  var n: Int
  @State fileprivate var a = 1
  var name: String
  @Environment(\.font) fileprivate var font
  @State fileprivate var b = "s"
  var flag: Bool
  var body: some View { Rectangle(fill: .white) }
}

@Test @UIActor func bindingByOffsetReachesEveryWrapper() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Mixed(n: 1, name: "x", flag: true).environment(\.font, Font(size: 30)), under: root)
  let layout = r.store.layouts[ObjectIdentifier(Mixed.self)]!
  #expect(layout.offsets.count == 3)
  let element = r.store.children(of: r.rootElement)[0]        // Mixed под .environment(...)
  let box = r.store.boxes[Int(element)] as! ViewBox<Mixed>
  #expect(box.states.count == 2 && box.view.a == 1 && box.view.b == "s")   // два бокса у @State; @Environment без бокса
  #expect(box.view.font == Font(size: 30))                     // @Environment реально читает модификатор, не default
  box.view.a = 5
  #expect(box.states[0].value as? Int == 5)
  r.setRoot(Mixed(n: 2, name: "y", flag: false).environment(\.font, Font(size: 30)), under: root)   // новое значение → те же боксы по офсетам
  let element2 = r.store.children(of: r.rootElement)[0]
  let box2 = r.store.boxes[Int(element2)] as! ViewBox<Mixed>
  #expect(box2 === box && box2.view.a == 5 && box2.view.b == "s" && box2.view.n == 2)
  #expect(box2.view.font == Font(size: 30))
  #expect(r.store.layouts.count == 1)                                       // Mirror был один раз на тип
}

/// Тип без динамических свойств: пустой layout, bind выходит сразу.
private struct Plain: View { var n: Int; var body: some View { Rectangle(fill: .white) } }

@Test @UIActor func typeWithoutWrappersHasEmptyLayout() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Plain(n: 1), under: root)
  #expect(r.store.layouts[ObjectIdentifier(Plain.self)]!.offsets.isEmpty)
  #expect((r.store.boxes[Int(r.rootElement)] as! ViewBox<Plain>).hasDynamicProperties == false)
}

@Test @UIActor func bindingConstantIgnoresWrites() {
  let b = Binding.constant(3)
  b.wrappedValue = 9
  #expect(b.wrappedValue == 3)
}

private struct Form { var title = "a"; var age = 1 }

private struct FormView: View {
  @State private var form = Form()
  var title: Binding<String> { $form.title }
  var value: Form { form }
  var body: some View {
    BodyCounter.hit("FormView")
    return Rectangle(fill: red)
  }
}

@Test @UIActor func bindingDynamicMemberWritesFieldAndInvalidatesOwner() {
  let spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  let v = FormView()
  r.setRoot(v, under: root)
  let title = v.title
  #expect(title.wrappedValue == "a")
  title.wrappedValue = "b"
  #expect(v.value.title == "b" && v.value.age == 1 && spy.invalidated == [r.rootElement])
}

@UIActor @Observable private final class Person { var name = "x" }

private struct PersonView: View {
  @Bindable var person: Person
  var body: some View { Rectangle(fill: red) }
}

@Test @UIActor func bindableWritesThroughToObject() {
  let m = Person()
  let v = PersonView(person: m)
  let b = v.$person.name
  b.wrappedValue = "y"
  #expect(m.name == "y" && b.wrappedValue == "y")
  let w = Bindable(m)
  w.name.wrappedValue = "z"
  #expect(m.name == "z")
}
