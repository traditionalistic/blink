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

private struct Capped: View {
  let cap: Float
  var body: some View {
    ZStack {
      Rectangle(fill: .white)
      ScrollView { Rectangle(fill: .white).frame(height: 1000) }.frame(maxHeight: cap)
    }
    .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: 30) }
  }
}

/// Доводка I1: ограниченный по высоте скролл по центру касается края только с отступом обёртки. Защёлка держит решение
/// «скролла у края нет» — commit затихает, обёртка с отступом, отступов контента нет (было: колебание, cap 4, новый commit
/// на каждом кадре и двойной отступ). Реконсиляция обёртки снимает защёлку: скролл без потолка — отступ контента.
@Test @UIActor func aCappedScrollInTheMiddleSettlesPadded() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Capped(cap: 180))
  s.commit()
  s.commitTask?.cancel(); s.commitTask = nil
  let g = s.source.snapshot.generation
  s.commit()
  #expect(s.source.snapshot.generation == g && s.commitTask == nil)
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).margins == .zero && s.tree.frames[Int(sc)].size.y == 170)
  s.setContent(Capped(cap: 400))                                     // тот же скролл, потолок выше экрана
  for _ in 0..<2 { s.commit() }
  #expect(s.tree.scroll(sc).margins == SIMD2(0, 30) && s.tree.frames[Int(sc)].size.y == 200)
}

private struct Feed: View {
  let loaded: Bool
  var body: some View {
    ZStack {
      if loaded { List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) } }
      else { Rectangle(fill: .white) }
    }
    .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: 30) }
  }
}

/// Доводка I1: «загрузка → List» реконсиляцией обёртки — решение заново: у List отступ контента, у обёртки отступа нет.
@Test @UIActor func contentSwitchedToAListGetsMarginsInsteadOfPadding() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Feed(loaded: false)); s.commit()
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 100, height: 170), Rect(x: 0, y: 170, width: 100, height: 30)])
  s.setContent(Feed(loaded: true))
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).margins == SIMD2(0, 30) && s.tree.frames[Int(sc)].size.y == 200)
}

private struct Screen: View {
  @State private var loaded = false
  var body: some View {
    ZStack {
      if loaded { List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) } }
      else { Rectangle(fill: .white).onAppear { loaded = true } }
    }
  }
}

/// Доводка I1: List появился внутри view со своим @State — обёртку не реконсилировали, но новый скролл в дереве
/// снимает защёлку: у List отступ контента, у обёртки отступа нет.
@Test @UIActor func aListAppearingInsideAStatefulChildGetsMargins() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Screen().safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: 30) })
  for _ in 0..<4 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).margins == SIMD2(0, 30) && s.tree.frames[Int(sc)].size.y == 200)
}

/// Доводка I3: бар из нескольких view меряется целиком (разделитель 1 pt + композер 44 pt).
@Test @UIActor func aBarOfSeveralViewsIsMeasuredWhole() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
    .defaultScrollAnchor(.bottom).safeAreaInset(edge: .bottom) {
    Rectangle(fill: .black).frame(height: 1)
    Rectangle(fill: .white).frame(height: 44)
  })
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).margins == SIMD2(0, 45) && s.tree.scrollGeometry(sc).isAtBottom)
}

/// Доводка M1: ScrollView, оттянутый за верх (резинка), при смене бара сохраняет оттяжку.
@Test @UIActor func aRubberBandedScrollViewKeepsItsPullWhenTheBarChanges() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Pane(bar: 30, controller: c)); s.commit(); s.commit()
  let sc = scrollNode(s)
  s.scrollOffsets.set(s.tree.scroll(sc).id, SIMD2(0, -120), shift: s.tree.scroll(sc).shift); s.commit()
  #expect(s.tree.scroll(sc).offset.y == -120)
  s.setContent(Pane(bar: 40, controller: c)); s.commit()
  #expect(s.tree.scroll(sc).offset.y == -130)
}

private struct Long: View {
  let controller: ScrollController
  var body: some View {
    List(0..<200, id: \.self, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .scrollController(controller)
      .safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: 30) }
      .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: 40) }
  }
}

/// Доводка M3: прокрутка List к строке — в видимой части под барами (экран 300, бары 30 и 40).
@Test @UIActor func scrollingAListToARowLandsItInTheVisiblePart() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 300))
  s.setContent(Long(controller: c))
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  let top = { s.tree.scrollGeometry(sc).contentOffset.y }            // y верха рамки от строки 0
  c.scrollTo(id: 100, anchor: .bottom)
  for _ in 0..<3 { s.commit() }
  #expect(Double(101 * 20) - top() == 300 - 40)                       // низ строки 100 — у нижнего бара
  c.scrollTo(id: 150, animated: true); s.commit()
  #expect(s.tree.scroll(sc).target.y == Double(150 * 20) - 30)        // UIScrollView поедет так, чтобы строка встала под бар
  s.finishScrollAnimation(s.tree.scroll(sc).id)
  for _ in 0..<3 { s.commit() }
  #expect(Double(150 * 20) - top() == 30)                             // верх строки 150 — у верхнего бара
}

/// Решение M3 финальной волны плана 14: visibleRows — строки видимой части под барами (30 сверху, 40 снизу, экран 300),
/// строки под барами не в счёт. У верха видимая часть — [0, 230): строки 0…11; у строки 100 внизу — [1790, 2020): 89…100.
@Test @UIActor func visibleRowsAreTheRowsBetweenTheBars() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 300))
  s.setContent(Long(controller: c))
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.scrollGeometry(sc).contentOffset.y == -30 && s.tree.scrollGeometry(sc).visibleRows == 0..<12)
  c.scrollTo(id: 100, anchor: .bottom)
  for _ in 0..<3 { s.commit() }
  #expect(s.tree.scrollGeometry(sc).visibleRows == 89..<101)
}
