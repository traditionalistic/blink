import Testing
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), green = RGBA(r: 0, g: 1, b: 0), blue = RGBA(r: 0, g: 0, b: 1)

private struct Pair: View {
  var second: Bool
  var body: some View {
    VStack {
      Rectangle(fill: red)
      if second { Rectangle(fill: green) } else { VStack { Rectangle(fill: blue) } }
    }
  }
}

private struct Leaf: View {
  var body: some View { Rectangle(fill: red) }
}

/// Ветки одного типа: отличить переиспользование от новой идентичности можно только по боксу.
private struct SameBranches: View {
  var flag: Bool
  var body: some View {
    VStack { if flag { Leaf() } else { Leaf() } }
  }
}

private struct Optionals: View {
  var show: Bool
  var body: some View {
    VStack {
      if show { Rectangle(fill: red) }
      Rectangle(fill: blue)
    }
  }
}

@Test @UIActor func buildsNodesInOrder() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Pair(second: true), under: root)
  let vs = r.tree.children(of: root)
  #expect(vs.count == 1 && r.tree.nodes[Int(vs[0])].kind == .vstack)
  let kids = r.tree.children(of: vs[0])
  #expect(kids.map { r.tree.nodes[Int($0)].kind } == [.rect, .rect])
  #expect(r.tree.paint[Int(kids[0])].fill == red && r.tree.paint[Int(kids[1])].fill == green)
  #expect(r.rootElement != ElementStore.none && !r.store.isDirty(r.rootElement))
  // элементы: Pair (composite, без ноды) → VStack (нода) → TupleView → [Rectangle, _ConditionalContent → Rectangle]
  let pairKids = r.store.children(of: r.rootElement)
  #expect(pairKids.count == 1 && r.store.elements[Int(pairKids[0])].node == vs[0])
  let tuple = r.store.children(of: pairKids[0])[0]
  #expect(r.store.elements[Int(tuple)].node == RenderTree.none && r.store.children(of: tuple).count == 2)
}

@Test @UIActor func rebuildKeepsNodesAndUpdatesOnlyChangedPaint() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Pair(second: true), under: root)
  let vs = r.tree.children(of: root)[0]
  let before = r.tree.children(of: vs)
  let gen = r.tree.paintGeneration
  r.setRoot(Pair(second: true), under: root)      // те же значения: те же ноды, paintGeneration не растёт
  #expect(r.tree.children(of: vs) == before && r.tree.paintGeneration == gen && r.tree.freeList.isEmpty)
  #expect(r.store.freeList.isEmpty)
}

@Test @UIActor func branchFlipReplacesNodeInPlace() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Pair(second: true), under: root)
  let vs = r.tree.children(of: root)[0]
  let firstRect = r.tree.children(of: vs)[0]
  r.setRoot(Pair(second: false), under: root)
  let kids = r.tree.children(of: vs)
  #expect(kids.count == 2 && kids[0] == firstRect)                    // первый rect остался на месте
  #expect(r.tree.nodes[Int(kids[1])].kind == .vstack)                  // ветка else на второй позиции
  #expect(r.tree.children(of: kids[1]).map { r.tree.paint[Int($0)].fill } == [blue])
  #expect(r.tree.count == 5)                                           // green rect освобождён, его слот занял vstack ветки else
  r.setRoot(Pair(second: true), under: root)
  let back = r.tree.children(of: vs)
  #expect(back[0] == firstRect && r.tree.nodes[Int(back[1])].kind == .rect && r.tree.count == 4)   // vstack + blue освобождены
}

/// Смена ветки _ConditionalContent — новая идентичность поддерева даже при совпадающих типах веток:
/// элемент и ноды переиспользуют слоты, а вот ViewBox обязан быть новым (состояние ветки не переезжает).
@Test @UIActor func branchFlipWithSameTypeMakesNewIdentity() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(SameBranches(flag: true), under: root)
  let vs = r.tree.children(of: root)[0]
  let rects = r.tree.children(of: vs)
  let nodes = r.tree.count
  // Root (composite) → VStack → _ConditionalContent → Leaf (composite, с боксом)
  let cc = r.store.children(of: r.store.children(of: r.rootElement)[0])[0]
  // сильная ссылка, а не ObjectIdentifier: без неё старый бокс освободится и новый может лечь по тому же адресу
  let box = r.store.boxes[Int(r.store.children(of: cc)[0])]!

  r.setRoot(SameBranches(flag: false), under: root)
  let after = r.store.children(of: cc)
  #expect(after.count == 1 && r.store.boxes[Int(after[0])]! !== box)
  #expect(r.tree.children(of: vs) == rects && r.tree.count == nodes)   // ноды те же по порядку и числу

  let box2 = r.store.boxes[Int(after[0])]!
  r.setRoot(SameBranches(flag: true), under: root)
  let back = r.store.children(of: cc)
  #expect(back.count == 1 && r.store.boxes[Int(back[0])]! !== box2)
  #expect(r.tree.children(of: vs) == rects && r.tree.count == nodes)
}

@Test @UIActor func optionalInsertsBeforeSiblingWithoutMovingIt() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Optionals(show: false), under: root)
  let vs = r.tree.children(of: root)[0]
  let blueNode = r.tree.children(of: vs)[0]
  r.setRoot(Optionals(show: true), under: root)
  let kids = r.tree.children(of: vs)
  #expect(kids.count == 2 && kids[1] == blueNode && r.tree.paint[Int(kids[0])].fill == red)
  r.setRoot(Optionals(show: false), under: root)
  #expect(r.tree.children(of: vs) == [blueNode])
}

@Test @UIActor func rootTypeChangeReplacesEverything() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Pair(second: true), under: root)
  r.setRoot(Optionals(show: true), under: root)
  #expect(r.store.elements[Int(r.rootElement)].typeID == ObjectIdentifier(Optionals.self))
  #expect(r.tree.children(of: root).count == 1)
  #expect(r.tree.count == 1 + 1 + 2)      // root + vstack + 2 rect: старые ноды во freeList
}

@Test @UIActor func emptyBuilderMakesContainerWithoutChildren() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(VStack {}, under: root)
  let vs = r.tree.children(of: root)[0]
  #expect(r.tree.nodes[Int(vs)].kind == .vstack && r.tree.children(of: vs).isEmpty)
}
