import Testing
@testable import Blink

@UIActor private final class Log {
  var flips: [String] = []
  var geometry: ScrollGeometry?
  var refreshes = 0
}

private struct Watched: View {
  let log: Log
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .onScrollGeometryChange(for: Bool.self, of: { $0.isAtBottom }) { old, new in log.flips.append("\(old)→\(new)") }
      .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, g in log.geometry = g }
  }
}

private struct Pull: View {
  let log: Log
  var body: some View {
    List(0..<10, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.refreshable { log.refreshes += 1 }
  }
}

@UIActor private func scrollID(_ s: Scene) -> UInt32 { s.tree.scroll(s.tree.children(of: s.root)[0]).id }

@Test @UIActor func geometryObserverFiresOnlyWhenItsValueChanges() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Watched(log: log)); s.commit()
  #expect(log.flips.isEmpty)                                 // первое значение — точка отсчёта
  s.scrollOffsets.set(scrollID(s), SIMD2(0, 900)); s.commit()   // 50 × 20 − 100: низ
  #expect(log.flips == ["false→true"])
  s.scrollOffsets.set(scrollID(s), SIMD2(0, 890)); s.commit()
  #expect(log.flips == ["false→true", "true→false"])
  s.scrollOffsets.set(scrollID(s), SIMD2(0, 880)); s.commit()
  #expect(log.flips.count == 2)                              // всё ещё не у низа — без события
}

@Test @UIActor func geometryReportsOffsetContentAndVisibleRows() throws {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Watched(log: log)); s.commit()
  s.scrollOffsets.set(scrollID(s), SIMD2(0, 30)); s.commit()
  let g = try #require(log.geometry)
  #expect(g.contentOffset.y == 30 && g.contentSize.y == 1000 && g.containerSize == SIMD2(100, 100))
  #expect(g.visibleRows == 1..<7 && g.distanceToBottom == 870 && !g.isAtTop && !g.isAtBottom)
}

@Test @UIActor func shortBottomAnchoredListIsBothAtTopAndAtBottom() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(List(0..<3, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.defaultScrollAnchor(.bottom))
  for _ in 0..<4 { s.commit() }
  let g = s.tree.scrollGeometry(s.tree.children(of: s.root)[0])
  #expect(g.contentOffset.y == -40 && g.visibleRows == 0..<3 && g.isAtTop && g.isAtBottom)
}

@Test @UIActor func refreshRunsTheActionAndBumpsTheEpoch() async {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Pull(log: log)); s.commit()
  let info = s.source.snapshot.scrolls[0]
  #expect(info.refreshable && info.refreshEpoch == 0)
  await s.startRefresh(info.id)?.value
  s.commit()
  #expect(log.refreshes == 1 && s.source.snapshot.scrolls[0].refreshEpoch == 1)
}
