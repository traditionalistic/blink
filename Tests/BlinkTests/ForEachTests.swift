import Testing
@testable import Blink

private struct Item: Identifiable, Equatable {
  let id: Int
  var color: RGBA
}
private let c1 = RGBA(r: 0.1, g: 0, b: 0), c2 = RGBA(r: 0.2, g: 0, b: 0), c3 = RGBA(r: 0.3, g: 0, b: 0), c9 = RGBA(r: 0.9, g: 0, b: 0)

private struct ListView: View {
  var items: [Item]
  var body: some View {
    VStack { ForEach(items) { i in Rectangle(fill: i.color) } }
  }
}

@UIActor private func rects(_ r: Reconciler, _ root: Int32) -> [Int32] { r.tree.children(of: r.tree.children(of: root)[0]) }
@UIActor private func forEachElement(_ r: Reconciler) -> Int32 {
  // ListView → VStack → ForEach
  r.store.children(of: r.store.children(of: r.rootElement)[0])[0]
}
@UIActor private func forEachBox(_ r: Reconciler) -> ForEachBox<Int> { r.store.boxes[Int(forEachElement(r))] as! ForEachBox<Int> }

@Test @UIActor func reorderInsertRemoveKeepNodesPerID() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(ListView(items: [Item(id: 1, color: c1), Item(id: 2, color: c2), Item(id: 3, color: c3)]), under: root)
  let n = rects(r, root)
  #expect(n.count == 3 && r.tree.paint[Int(n[1])].fill == c2)
  r.setRoot(ListView(items: [Item(id: 3, color: c3), Item(id: 1, color: c1), Item(id: 2, color: c2)]), under: root)
  #expect(rects(r, root) == [n[2], n[0], n[1]] && r.tree.freeList.isEmpty)      // те же ноды в новом порядке
  r.setRoot(ListView(items: [Item(id: 3, color: c3), Item(id: 9, color: c9), Item(id: 1, color: c1), Item(id: 2, color: c2)]), under: root)
  let ins = rects(r, root)
  #expect(ins.count == 4 && ins[0] == n[2] && ins[2] == n[0] && ins[3] == n[1] && r.tree.paint[Int(ins[1])].fill == c9)
  r.setRoot(ListView(items: [Item(id: 9, color: c9), Item(id: 2, color: c2)]), under: root)
  #expect(rects(r, root) == [ins[1], n[1]] && r.tree.freeList.count == 2)      // 3 и 1 освобождены
  #expect(forEachBox(r).ids == [9, 2] && forEachBox(r).index.isEmpty)
}

@Test @UIActor func sameIDsTakeFastPathAndUpdateProps() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(ListView(items: [Item(id: 1, color: c1), Item(id: 2, color: c2)]), under: root)
  let n = rects(r, root)
  let gen = r.tree.paintGeneration
  r.setRoot(ListView(items: [Item(id: 1, color: c1), Item(id: 2, color: c9)]), under: root)
  #expect(rects(r, root) == n && r.tree.paint[Int(n[1])].fill == c9 && r.tree.paintGeneration == gen + 1)
  #expect(forEachBox(r).index.isEmpty)     // словарь не строился
}

private struct Grid: View {
  var rows: Int, cols: Int
  var body: some View {
    VStack {
      ForEach(0..<rows) { r in
        HStack { ForEach(0..<cols) { c in Rectangle(fill: RGBA(r: Float(r), g: Float(c), b: 0)) } }
      }
    }
  }
}

@Test @UIActor func nestedRangesBuildGridAndGrowShrink() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Grid(rows: 2, cols: 3), under: root)
  let vs = r.tree.children(of: root)[0]
  let rows = r.tree.children(of: vs)
  #expect(rows.count == 2 && rows.allSatisfy { r.tree.children(of: $0).count == 3 })
  #expect(r.tree.paint[Int(r.tree.children(of: rows[1])[2])].fill == RGBA(r: 1, g: 2, b: 0))
  r.setRoot(Grid(rows: 3, cols: 2), under: root)
  let rows2 = r.tree.children(of: vs)
  #expect(rows2.count == 3 && rows2[0] == rows[0] && rows2[1] == rows[1])
  #expect(rows2.allSatisfy { r.tree.children(of: $0).count == 2 })
  #expect(r.tree.count == 1 + 1 + 3 + 6)   // живых нод: root, vstack, 3 hstack, 6 rect (освобождённые слоты старых ячеек переиспользованы новым рядом)
}

@Test @UIActor func keyPathIDAndStrings() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(VStack { ForEach(["a", "bb"], id: \.count) { s in Rectangle(fill: RGBA(r: Float(s.count), g: 0, b: 0)) } }, under: root)
  let n = rects(r, root)
  #expect(n.count == 2 && r.tree.paint[Int(n[1])].fill.r == 2)
}

/// Row.body всегда Rectangle(fill: item.color) — при неизменном Item реконсиляция пропускает body по Equatable
/// (composite skip). Ноды такого поддерева не должны застревать на старом месте после перестановки элементов.
private struct Row: View, Equatable {
  let item: Item
  var body: some View { Rectangle(fill: item.color) }
}
private struct RowList: View {
  var items: [Item]
  var body: some View {
    VStack { ForEach(items) { i in Row(item: i) } }
  }
}

@Test @UIActor func reorderPlacesSkippedEquatableSubtrees() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(RowList(items: [Item(id: 1, color: c1), Item(id: 2, color: c2), Item(id: 3, color: c3)]), under: root)
  let n = rects(r, root)
  #expect(n.count == 3)
  r.setRoot(RowList(items: [Item(id: 3, color: c3), Item(id: 1, color: c1), Item(id: 2, color: c2)]), under: root)
  #expect(rects(r, root) == [n[2], n[0], n[1]] && r.tree.freeList.isEmpty)   // Row не пересобирался (Equatable), но нода переехала
}

@Test @UIActor func duplicateIDsDoNotLeakOrCrash() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  func pass(_ items: [Item]) {
    r.setRoot(ListView(items: items), under: root)
    #expect(r.store.children(of: forEachElement(r)).count == forEachBox(r).ids.count)
  }
  pass([Item(id: 1, color: c1), Item(id: 1, color: c1), Item(id: 2, color: c2)])
  pass([Item(id: 2, color: c2), Item(id: 1, color: c1), Item(id: 1, color: c1)])
  pass([Item(id: 1, color: c1), Item(id: 2, color: c2)])
  #expect(r.tree.count == 2 + rects(r, root).count)   // root, vstack, и по одной ноде на живую строку
}

/// @State строки переживает перестановку ForEach: тот же элемент, тот же бокс, та же нода.
private let rowRed = RGBA(r: 1, g: 0, b: 0), rowGreen = RGBA(r: 0, g: 1, b: 0)
private struct StatefulRow: View {
  let id: Int
  @State fileprivate var hits = 0
  var body: some View { Rectangle(fill: hits > 0 ? rowGreen : rowRed) }
}
private struct StatefulList: View {
  var ids: [Int]
  var body: some View {
    VStack { ForEach(ids, id: \.self) { StatefulRow(id: $0) } }
  }
}

@Test @UIActor func stateSurvivesForEachReorder() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(StatefulList(ids: [1, 2, 3]), under: root)
  let n = rects(r, root)
  // StatefulList → VStack → ForEach
  let fe = r.store.children(of: r.store.children(of: r.rootElement)[0])[0]
  let rows = r.store.children(of: fe)
  let box = r.store.boxes[Int(rows[1])] as! ViewBox<StatefulRow>
  let rectElement = r.store.children(of: rows[1])[0]
  #expect(r.store.elements[Int(rectElement)].node == n[1])
  box.view.hits = 1                      // запись через StateBox строки id 2
  r.store.markNeedsBuild(rows[1])
  r.rebuildDirty()
  #expect(r.tree.paint[Int(n[1])].fill == rowGreen)
  r.setRoot(StatefulList(ids: [3, 1, 2]), under: root)
  let moved = r.store.children(of: fe)
  #expect(moved.count == 3 && moved[2] == rows[1])          // тот же слот элемента, просто в конце списка
  #expect(r.store.boxes[Int(moved[2])] === box)             // тот же бокс — StateBox не пересоздан
  #expect(r.store.children(of: moved[2]) == [rectElement] && r.store.elements[Int(rectElement)].node == n[1])
  #expect(rects(r, root) == [n[2], n[0], n[1]])             // ноды переехали в новый порядок
  #expect(r.tree.paint[Int(n[1])].fill == rowGreen)         // hits пережил переезд
}
