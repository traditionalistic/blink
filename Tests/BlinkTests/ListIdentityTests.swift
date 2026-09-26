import Testing
@testable import Blink

/// Строка с высотой по чётности id: 30 у чётных, 10 у нечётных.
private struct Msg: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 10) }
}

private struct Chat: View {
  var ids: [Int]
  var body: some View { List(ids, id: \.self, estimatedRowHeight: 20) { Msg(id: $0) } }
}

@UIActor private func nodes(_ s: Scene) -> (scroll: Int32, list: Int32) {
  let scroll = s.tree.children(of: s.root)[0]
  return (scroll, s.tree.children(of: scroll)[0])
}

@Test @UIActor func prependingRowsPutsThemAboveTheOriginWithTheirOwnHeights() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(100..<110))); s.commit()
  let (scroll, list) = nodes(s)
  let measured = Array(s.tree.list(list).heights.heights)       // все 10 строк в окне и замерены
  s.setContent(Chat(ids: Array(90..<110))); s.commit()
  let l = s.tree.list(list)
  #expect(l.origin == 10 && l.heights.count == 20)
  #expect(Array(l.heights.heights[10..<20]) == measured)        // замеры ехали за своими id
  #expect(l.lead > 0 && s.tree.scroll(scroll).contentSize.y == Float(l.heights.total - l.lead))
  #expect(s.source.snapshot.scrolls[0].leading == l.lead)
}

@Test @UIActor func appendingRowsKeepsTheOrigin() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<10))); s.commit()
  s.setContent(Chat(ids: Array(0..<15))); s.commit()
  let l = s.tree.list(nodes(s).list)
  #expect(l.origin == 0 && l.lead == 0 && l.heights.count == 15)
}

@Test @UIActor func removingARowAboveTheWindowRemapsCachedHeightsById() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<200))); s.commit()                 // первые строки замерены: 30, 10, 30, 10…
  let (scroll, list) = nodes(s)
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 3000)); s.commit()   // окно далеко внизу
  var ids = Array(0..<200)
  ids.remove(at: 1)
  s.setContent(Chat(ids: ids)); s.commit()
  let h = s.tree.list(list).heights
  #expect(h.count == 199 && h.heights[0] == 30 && h.heights[1] == 30 && h.heights[2] == 10)
}

@Test func rowHeightsInsertFrontAndReplaceKeepPrefixSums() {
  var h = RowHeights(count: 3, estimate: 10)
  h.set(0, 5); h.set(1, 7); h.set(2, 9)
  h.insertFront(2)
  #expect(Array(h.heights) == [10, 10, 5, 7, 9] && h.prefix(3) == 25 && h.total == 41)
  h.replace([1, 2, 3])
  #expect(h.count == 3 && h.total == 6 && h.index(at: 1.5) == 1)
}

/// Решение M5 финальной волны плана 13: данные заменены целиком (ни одного прежнего id) — origin и якорь к строке 0, а
/// не за конец: иначе все строки легли бы в отступ над пустым контентом.
@Test @UIActor func replacingAllRowsResetsTheOriginAndTheAnchor() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(100..<110))); s.commit()
  s.setContent(Chat(ids: Array(90..<110))); s.commit()
  let (scroll, list) = nodes(s)
  #expect(s.tree.list(list).origin == 10)
  s.setContent(Chat(ids: Array(500..<530))); s.commit(); s.commit()
  let l = s.tree.list(list)
  #expect(l.origin == 0 && l.lead == 0 && l.anchorRow == 0)
  #expect(s.tree.scroll(scroll).contentSize.y == Float(l.heights.total))
}
