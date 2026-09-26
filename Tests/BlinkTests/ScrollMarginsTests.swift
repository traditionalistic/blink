import Testing
@testable import Blink

@UIActor private let white = Rectangle(fill: .white)
@UIActor private func rows(_ n: Int) -> some View { List(0..<n, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) } }
@UIActor private func scrollNode(_ s: Scene) -> Int32 { s.tree.scrolls.first { $0.node != RenderTree.none }!.node }
@UIActor private func rects(_ s: Scene) -> [Rect] { s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame) }

private struct Chat: View {
  let bar: Float
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .defaultScrollAnchor(.bottom)
      .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: bar) }
  }
}

@Test @UIActor func bottomInsetBecomesTheListsBottomMarginAndThePinHoldsAboveTheBar() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Chat(bar: 30))
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).margins == SIMD2(0, 30))
  let g = s.tree.scrollGeometry(sc)
  #expect(g.contentInsets == SIMD2(0, 30) && g.isAtBottom && g.distanceToBottom == 0 && g.contentOffset.y == 830)
  s.setContent(Chat(bar: 80)); s.commit()                          // композер вырос — лента прижата над ним
  let h = s.tree.scrollGeometry(sc)
  #expect(s.tree.scroll(sc).margins == SIMD2(0, 80) && h.isAtBottom && h.contentOffset.y == 880)
}

@Test @UIActor func topInsetStartsTheListBelowTheBar() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(rows(50).safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: 30) })
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).offset.y == -30)
  #expect(s.tree.scrollGeometry(sc).isAtTop)
  let info = s.source.snapshot.scrolls[0]
  #expect(info.leading == 30 && info.margins == SIMD2(30, 0))
}

@Test @UIActor func withoutAScrollTheContentSitsAboveTheBar() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(white.safeAreaInset(edge: .bottom, spacing: 10) { Rectangle(fill: .black).frame(height: 30) })
  s.commit()
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 100, height: 160), Rect(x: 0, y: 170, width: 100, height: 30)])
}

@Test @UIActor func ignoringTheTopSafeAreaKeepsRowsBelowTheStatusBar() {
  let s = Scene(viewport: SIMD2(100, 300))
  s.setSafeArea(Insets(top: 50, leading: 0, bottom: 0, trailing: 0))
  s.setContent(rows(50).ignoresSafeArea(edges: .top))
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.sceneFrame(sc) == Rect(x: 0, y: 0, width: 100, height: 300))
  #expect(s.tree.scroll(sc).margins == SIMD2(50, 0) && s.tree.scroll(sc).offset.y == -50)
}

@Test @UIActor func insetAndIgnoredDepthAddUp() {
  let s = Scene(viewport: SIMD2(100, 300))
  s.setSafeArea(Insets(top: 50, leading: 0, bottom: 0, trailing: 0))
  s.setContent(rows(50).ignoresSafeArea(edges: .top).safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: 40) })
  for _ in 0..<3 { s.commit() }
  #expect(s.tree.scroll(scrollNode(s)).margins == SIMD2(90, 0))
}

private struct Pane: View {
  let bar: Float
  let controller: ScrollController
  var body: some View {
    ScrollView { Rectangle(fill: .white).frame(height: 1000) }
      .scrollController(controller)
      .safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: bar) }
      .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: 30) }
  }
}

@Test @UIActor func scrollViewAtTheTopStaysAtTheTopWhenTheMarginChanges() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Pane(bar: 30, controller: c)); s.commit(); s.commit()
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).offset.y == -30)
  s.setContent(Pane(bar: 60, controller: c)); s.commit()
  #expect(s.tree.scroll(sc).offset.y == -60)
  s.scrollOffsets.set(s.tree.scroll(sc).id, SIMD2(0, 200), shift: s.tree.scroll(sc).shift); s.commit()   // main уже применил поправку
  s.setContent(Pane(bar: 30, controller: c)); s.commit()
  #expect(s.tree.scroll(sc).offset.y == 200)                        // прокрученный — остаётся где был
}

@Test @UIActor func scrollViewEdgesAccountForTheMargins() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Pane(bar: 30, controller: c)); s.commit(); s.commit()
  c.scrollTo(edge: .bottom); s.commit()
  #expect(s.tree.scroll(scrollNode(s)).offset.y == 1000 - 200 + 30)
  c.scrollTo(edge: .top); s.commit()
  #expect(s.tree.scroll(scrollNode(s)).offset.y == -30)
}

@Test @UIActor func aZeroHeightBarGivesNoMarginAndThePinFollows() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Chat(bar: 30))
  for _ in 0..<3 { s.commit() }
  s.setContent(Chat(bar: 0)); s.commit()
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).margins == .zero && s.tree.scroll(sc).offset.y == 800)
}
