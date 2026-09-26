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

/// Как `Chat`, но с программной прокруткой (решение 4 плана 13) — для сценария R3 со «строкой в ожидании».
private struct ControlledChat: View {
  var ids: [Int]
  let c: ScrollController
  var body: some View { List(ids, id: \.self, estimatedRowHeight: 25) { Msg(id: $0) }.scrollController(c) }
}

@UIActor private final class AppearLog { var ids: [Int] = [] }

private struct LoggedChat: View {
  let log: AppearLog
  var body: some View {
    List(Array(0..<100), id: \.self, estimatedRowHeight: 25) { id in
      Msg(id: id).onAppear { log.ids.append(id) }
    }.defaultScrollAnchor(.bottom)
  }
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
  // Якорь, который снимет syncScrolls с прыжка, — по высотам до замеров: строка под верхом и её экранный y.
  let l0 = s.tree.list(list)
  let row = l0.heights.index(at: 5000 + l0.lead), screenY = l0.heights.prefix(row) - (5000 + l0.lead)
  userScroll(s, to: 5000)                                           // прыжок: строки между верхом и окном не замерены
  let l = s.tree.list(list), sp = s.tree.scroll(scroll)
  #expect(l.anchorUnit == 0 && abs(l.heights.prefix(Int(l.anchorRow)) + l.anchorDelta - (sp.offset.y + l.lead)) < 0.01)
  #expect(Int(l.anchorRow) == row && abs(l.heights.prefix(row) - (sp.offset.y + l.lead) - screenY) < 0.01)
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

@Test @UIActor func shrinkingContentBelowTheAnchorLeavesNoBlankPastTheEnd() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100), bottom: false)); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: s.tree.list(list).heights.total - 100 - 200)    // 200 до конца: после удаления 30 строк — за концом
  #expect(s.tree.list(list).edge == 0)
  s.setContent(Chat(ids: Array(0..<70), bottom: false)); settle(s)
  let l = s.tree.list(list)
  #expect(s.tree.scroll(scroll).offset.y + l.lead <= l.heights.total - 100 + 0.01)   // пустоты за концом нет
}

@Test @UIActor func mainOffsetIsReadWithTheShiftMainHasNotAppliedYet() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let (scroll, list) = nodes(s)
  let id = s.tree.scroll(scroll).id, shift = s.tree.scroll(scroll).shift
  #expect(shift.y > 0)
  s.scrollOffsets.set(id, SIMD2(0, -10), shift: .zero)             // main не применил поправку, палец поднял на 10
  s.commit()
  // Смещение пользователя — S − 10; тем же commit'ом settle добавляет поправку за строки, замеренные над якорем (окно
  // поехало вверх): её вычитаем.
  let sp = s.tree.scroll(scroll), l = s.tree.list(list)
  #expect(abs(sp.offset.y - (sp.shift.y - shift.y) - (shift.y - 10)) < 0.01 && l.edge == 0)
  s.scrollOffsets.set(id, SIMD2(0, shift.y - 10), shift: shift)    // main применил поправку, сам не сдвигался
  s.commit()
  let sp2 = s.tree.scroll(scroll), l2 = s.tree.list(list)
  #expect(sp2.offset == sp.offset && sp2.direction == sp.direction)
  #expect(l2.anchorRow == l.anchorRow && l2.anchorDelta == l.anchorDelta && l2.edge == l.edge)
}

@Test @UIActor func bottomAnchoredListDoesNotBuildItsFirstRowOnOpen() {
  let log = AppearLog()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(LoggedChat(log: log)); settle(s)
  #expect(!log.ids.contains(0) && log.ids.contains(99))            // onAppear первой строки — триггер подгрузки
}

@Test @UIActor func deletingARowAboveTheAnchorKeepsTheAnchorMessageInPlace() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: s.tree.scroll(scroll).offset.y - 400)
  var l = s.tree.list(list)
  #expect(l.edge == 0)
  let id = Int(l.anchorRow)                                          // ids 0..<100: id строки — её индекс
  let screenY = l.heights.prefix(id) - (s.tree.scroll(scroll).offset.y + l.lead)
  let ids = Array(0..<100).filter { $0 != id - 5 }                   // строка над якорем
  s.setContent(Chat(ids: ids)); settle(s)
  l = s.tree.list(list)
  let row = ids.firstIndex(of: id)!
  #expect(abs(l.heights.prefix(row) - (s.tree.scroll(scroll).offset.y + l.lead) - screenY) < 0.01)
}

/// Решение R3 доводки плана 13 (дополняет M5 — ListIdentityTests.replacingAllRowsResetsTheOriginAndTheAnchor):
/// прижатая к низу List, прокрученная в середину (край снят), при полной замене данных (ни один старый id не
/// уцелел) открывается заново у своего края — низа, а не «повисает» посередине пустого нового контента — и без
/// нового номера анимированной прокрутки (перезапроса к строке 0 не было).
@Test @UIActor func fullyReplacingRowsMidScrollReopensAtTheBottomWhenBottomAnchored() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)                     // bottom: true по умолчанию
  let (scroll, list) = nodes(s)
  userScroll(s, to: s.tree.scroll(scroll).offset.y - 400)
  #expect(s.tree.list(list).edge == 0)                                    // край снят — где-то в середине
  let requestBefore = s.tree.scroll(scroll).request
  s.setContent(Chat(ids: Array(1000..<1030))); settle(s)                  // ни один id не уцелел
  let l = s.tree.list(list)
  #expect(l.edge == 1 && abs(bottomGap(s)) < 0.01 && l.origin == 0 && l.anchorRow == 0)
  #expect(s.tree.scroll(scroll).request == requestBefore)
}

/// Та же замена у списка, прижатого к верху (`.defaultScrollAnchor(.top)`, как по умолчанию): открывается у верха —
/// смещение 0, не за концом пустого нового контента.
@Test @UIActor func fullyReplacingRowsMidScrollReopensAtTheTopWhenNotBottomAnchored() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100), bottom: false)); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: 400)
  #expect(s.tree.list(list).edge == 0)
  s.setContent(Chat(ids: Array(1000..<1030), bottom: false)); settle(s)
  let l = s.tree.list(list)
  #expect(l.edge == -1 && s.tree.scroll(scroll).offset.y == 0 && l.origin == 0 && l.anchorRow == 0)
}

/// Решение R3: полная замена данных со «строкой в ожидании» анимированной прокрутки — снимается (pendingRow == −1),
/// без нового запроса: цель была в прежних id, которых больше нет — новый запрос к строке 0 был бы виден пользователю
/// незапрошенным скачком.
@Test @UIActor func fullyReplacingRowsCancelsAPendingAnimatedRowRequest() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(ControlledChat(ids: Array(0..<500), c: c)); settle(s)
  let (scroll, list) = nodes(s)
  c.scrollTo(id: 300, animated: true); s.commit()
  #expect(s.tree.list(list).pendingRow >= 0)
  let requestBefore = s.tree.scroll(scroll).request
  s.setContent(ControlledChat(ids: Array(1000..<1500), c: c)); settle(s)
  let l = s.tree.list(list)
  #expect(l.pendingRow == -1 && s.tree.scroll(scroll).request == requestBefore)
  #expect(l.edge == -1 && l.origin == 0 && l.anchorRow == 0)               // верх по умолчанию (без .defaultScrollAnchor)
}
