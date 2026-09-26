import Testing
@testable import Blink

/// Высота по чётности id: 30/10, оценка 25 — замеры расходятся с оценкой.
private struct Msg: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 10) }
}

private struct Chat: View {
  var ids: [Int]
  var bottom = true
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 25) { Msg(id: $0) }.defaultScrollAnchor(bottom ? .bottom : .top)
  }
}

@UIActor private func nodes(_ s: Scene) -> (scroll: Int32, list: Int32) {
  let scroll = s.tree.children(of: s.root)[0]
  return (scroll, s.tree.children(of: scroll)[0])
}

/// Несколько commit'ов: окно и поправки сходятся за 1–3 прохода на commit.
@UIActor private func settle(_ s: Scene) { for _ in 0..<6 { s.commit() } }

/// Пользователь прокрутил скролл до y (координаты UIScrollView): main, догнавший все поправки.
@UIActor private func userScroll(_ s: Scene, to y: Double) {
  let sp = s.tree.scroll(nodes(s).scroll)
  s.scrollOffsets.set(sp.id, SIMD2(0, y), shift: sp.shift)
  settle(s)
}

@UIActor private func bottomGap(_ s: Scene) -> Double {
  let (scroll, list) = nodes(s)
  let l = s.tree.list(list)
  return l.heights.total - (s.tree.scroll(scroll).offset.y + l.lead + 100)
}

@Test @UIActor func bottomAnchoredListOpensAtTheBottom() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let l = s.tree.list(nodes(s).list)
  #expect(l.edge == 1 && abs(bottomGap(s)) < 0.01)                 // низ контента — у низа экрана
  #expect(Int(l.first + l.built) == 100)                            // построен хвост
  #expect(s.source.snapshot.scrolls[0].shift.y == s.tree.scroll(nodes(s).scroll).shift.y)
}

@Test @UIActor func appendingWhilePinnedStaysAtTheBottom() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  s.setContent(Chat(ids: Array(0..<103))); settle(s)
  #expect(s.tree.list(nodes(s).list).edge == 1 && abs(bottomGap(s)) < 0.01)
}

@Test @UIActor func appendingWhileScrolledUpKeepsTheVisibleRows() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: s.tree.scroll(scroll).offset.y - 400)
  let before = s.tree.scroll(scroll).offset.y
  #expect(s.tree.list(list).edge == 0)
  s.setContent(Chat(ids: Array(0..<103))); settle(s)
  #expect(abs(s.tree.scroll(scroll).offset.y - before) < 0.01 && s.tree.list(list).edge == 0)
}

@Test @UIActor func prependingKeepsTheVisibleRowsAndGrowsTheInset() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: s.tree.scroll(scroll).offset.y - 400)
  let before = s.tree.scroll(scroll).offset.y, lead = s.tree.list(list).lead
  s.setContent(Chat(ids: Array(-40..<100))); settle(s)
  #expect(abs(s.tree.scroll(scroll).offset.y - before) < 0.01)     // смещение UIScrollView то же
  #expect(s.tree.list(list).lead >= lead + 40 * 10)                 // 40 строк ушли в отступ над origin
}

@Test @UIActor func measuringRowsAboveTheAnchorKeepsItsRowInPlace() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<400), bottom: false)); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: 5000)                                           // прыжок: строки между верхом и окном не замерены
  let l = s.tree.list(list), sp = s.tree.scroll(scroll)
  #expect(l.anchorUnit == 0 && abs(l.heights.prefix(Int(l.anchorRow)) + l.anchorDelta - (sp.offset.y + l.lead)) < 0.01)
  #expect(sp.shift.y != 0)                                          // замеры над якорем довели смещение
  #expect(s.source.snapshot.scrolls[0].shift == sp.shift)
}

@Test @UIActor func shortBottomAnchoredContentSitsAtTheBottom() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: [0, 1])); settle(s)                       // 30 + 10 = 40 < 100
  let (scroll, _) = nodes(s)
  #expect(s.tree.scroll(scroll).offset.y == -60)                    // контент прижат к низу экрана
  #expect(s.source.snapshot.scrolls[0].leading == 60)               // отступ даёт UIScrollView туда доехать
}

@Test func deltasAddCorrectionsMainHasNotAppliedYet() {
  let o = ScrollOffsets()
  o.set(7, SIMD2(0, 100))
  var info = FrameSnapshot.ScrollInfo(id: 7, axis: .vertical, parent: -1, frame: .zero, origin: .zero,
                                      contentSize: .zero, anchor: .zero, offset: .zero)
  info.shift = SIMD2(0, 30)
  var out = ContiguousArray<SIMD2<Float>>()
  _ = o.deltas(for: [info], into: &out)
  #expect(out[0].y == 130)                                          // main ещё не применил +30
  o.set(7, SIMD2(0, 130), shift: SIMD2(0, 30))                      // применил
  _ = o.deltas(for: [info], into: &out)
  #expect(out[0].y == 130)
  info.shift = .zero                                                // старый snapshot, main уже впереди
  _ = o.deltas(for: [info], into: &out)
  #expect(out[0].y == 100)
  #expect(o.offset(7, shift: SIMD2(0, 50)) == SIMD2(0, 150) && o.offset(7) == SIMD2(0, 130))
}

@Test @UIActor func pullingPastTheTopEdgeIsNotPulledBack() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100), bottom: false)); settle(s)
  userScroll(s, to: -50)                                            // резинка/pull-to-refresh над верхом
  let (scroll, list) = nodes(s)
  #expect(s.tree.scroll(scroll).offset.y == -50 && s.tree.scroll(scroll).shift.y == 0 && s.tree.list(list).edge == -1)
}

@Test @UIActor func pullingPastTheBottomEdgeIsNotPulledBackAndStaysPinned() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let (scroll, list) = nodes(s)
  let shift = s.tree.scroll(scroll).shift.y
  userScroll(s, to: s.tree.scroll(scroll).offset.y + 40)             // резинка под низом
  #expect(s.tree.scroll(scroll).shift.y == shift && s.tree.list(list).edge == 1)
  #expect(abs(bottomGap(s) + 40) < 0.01)                            // на 40 за низом — как тянет палец
}
