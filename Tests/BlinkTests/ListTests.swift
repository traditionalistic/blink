import Testing
@testable import Blink

private struct Row: View, Equatable {
  let i: Int
  var body: some View { Text("row \(i)").frame(height: 20) }
}

private struct Feed: View {
  var count: Int
  var body: some View { List(0..<count, estimatedRowHeight: 20) { Row(i: $0) } }
}

@UIActor private func nodes(_ scene: Scene) -> (scroll: Int32, list: Int32) {
  let s = scene.tree.children(of: scene.root)[0]
  return (s, scene.tree.children(of: s)[0])
}

/// Экран 100 pt = 5 строк по 20; в покое окно — экран плюс экран снизу (сверху упёрлись в 0): строки 0..<11.
@Test @UIActor func listBuildsOnlyTheWindowAroundTheViewport() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 100_000))
  #expect(scene.commit())
  let (s, l) = nodes(scene)
  #expect(scene.tree.nodes[Int(l)].kind == .list)
  #expect(scene.tree.list(l).first == 0 && scene.tree.list(l).built == 11 && scene.tree.children(of: l).count == 11)
  #expect(scene.tree.scroll(s).contentSize.y == 2_000_000)
  #expect(scene.tree.count == 3 + 11 * 3)                                 // root, scroll, list; строка — zstack, frame, text
  #expect(!scene.commit())
}

/// Вниз на 50 000: окно [49 950, 50 250] → строки 2497..<2513; строки прошлого окна освобождены.
@Test @UIActor func scrollingMovesTheWindowAndKeepsNodeCountBounded() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 100_000))
  scene.commit()
  let (s, l) = nodes(scene)
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 50_000))
  #expect(scene.commit())
  #expect(scene.tree.list(l).first == 2497 && scene.tree.list(l).built == 16)
  #expect(scene.tree.count == 3 + 16 * 3 && scene.tree.list(l).base == 49_940)
  let rows = scene.tree.children(of: l)
  #expect(scene.tree.frames[Int(rows[0])].origin.y == 0 && scene.tree.frames[Int(rows[1])].origin.y == 20)
  let text = scene.tree.children(of: scene.tree.children(of: rows[0])[0])[0]   // zstack → frame → text
  #expect(scene.tree.texts[Int(scene.tree.nodes[Int(text)].payload)].props.string == "row 2497")
}

private struct Tall: View, Equatable {
  let i: Int
  var body: some View { Rectangle(fill: .white).frame(height: i % 2 == 0 ? 10 : 50) }
}

/// Оценка 20, на деле 10/50 через строку. Первое окно по оценке — 0..<11; после замера сумма первых 8 строк уже
/// 240 > 200, окно сжимается до 0..<8. Высоты строк 8…10 остаются в кэше.
@Test @UIActor func measuredHeightsReplaceTheEstimate() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(List(0..<1000, estimatedRowHeight: 20) { Tall(i: $0) })
  scene.commit()
  let (s, l) = nodes(scene)
  #expect(scene.tree.list(l).first == 0 && scene.tree.list(l).built == 8)
  #expect(scene.tree.scroll(s).contentSize.y == 20_090)                  // 11 измеренных строк + 989 по оценке
  #expect(scene.tree.list(l).heights.heights[9] == 50)
}

private struct Toggle: View, Equatable {
  let i: Int
  @State fileprivate var on = false
  nonisolated static func == (a: Self, b: Self) -> Bool { a.i == b.i }
  var body: some View { Rectangle(fill: on ? .white : .black).frame(height: 20) }
}

/// @State строки живёт, пока строка в окне; ушла из окна — элемент удалён, вернулась — состояние с нуля.
@Test @UIActor func rowStateSurvivesWhileRowStaysInWindow() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(List(0..<1000, estimatedRowHeight: 20) { Toggle(i: $0) })
  scene.commit()
  let (s, l) = nodes(scene)
  func rect(_ k: Int) -> Int32 { scene.tree.children(of: scene.tree.children(of: scene.tree.children(of: l)[k])[0])[0] }
  // Элементы: корень — сам List, его ребёнок — ForEach, дети ForEach — _ListRow, ребёнок _ListRow — Toggle.
  let forEach = scene.elements.children(of: scene.rootElement)[0]
  let toggle = scene.elements.children(of: scene.elements.children(of: forEach)[3])[0]
  (scene.elements.boxes[Int(toggle)] as! ViewBox<Toggle>).view.on = true
  scene.commit()
  #expect(scene.tree.paint[Int(rect(3))].fill == .white)
  let id = scene.tree.scroll(s).id
  scene.scrollOffsets.set(id, SIMD2(0, 40)); scene.commit()               // окно 0..<15: строка 3 осталась
  #expect(scene.tree.list(l).first == 0 && scene.tree.paint[Int(rect(3))].fill == .white)
  scene.scrollOffsets.set(id, SIMD2(0, 10_000)); scene.commit()           // строка 3 ушла
  scene.scrollOffsets.set(id, SIMD2(0, 0)); scene.commit()                // вернулась — новый элемент
  #expect(scene.tree.list(l).first == 0 && scene.tree.paint[Int(rect(3))].fill == .black)
}

@Test @UIActor func shrinkingDataShrinksHeightsAndWindow() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 100_000)); scene.commit()
  scene.setContent(Feed(count: 5)); scene.commit()
  let (s, l) = nodes(scene)
  #expect(scene.tree.list(l).built == 5 && scene.tree.list(l).heights.count == 5 && scene.tree.scroll(s).contentSize.y == 100)
}
