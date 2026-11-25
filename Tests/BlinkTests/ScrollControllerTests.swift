import Testing
@testable import Blink

private struct Msg: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 10) }
}

private struct Chat: View {
  let ids: [Int]
  let c: ScrollController
  var body: some View { List(ids, id: \.self, estimatedRowHeight: 25) { Msg(id: $0) }.scrollController(c) }
}

private struct Page: View {
  let c: ScrollController
  var body: some View { ScrollView { ForEach(0..<40) { _ in Rectangle(fill: .white).frame(height: 50) } }.scrollController(c) }
}

@UIActor private func nodes(_ s: Scene) -> (scroll: Int32, list: Int32) {
  let scroll = s.tree.children(of: s.root)[0]
  return (scroll, s.tree.children(of: scroll)[0])
}

@UIActor private func settle(_ s: Scene) { for _ in 0..<6 { s.commit() } }

@Test @UIActor func scrollToIdWithoutAnimationPutsTheRowAtTheTopAndKeepsIt() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  c.scrollTo(id: 300, animated: false); settle(s)
  let (scroll, list) = nodes(s)
  let l = s.tree.list(list), sp = s.tree.scroll(scroll)
  #expect(abs(l.heights.prefix(300) - (sp.offset.y + l.lead)) < 0.01)   // верх строки 300 — у верха экрана
  #expect(Int(l.first) <= 300 && Int(l.first + l.built) > 300)           // строка построена и замерена
  #expect(s.source.snapshot.scrolls[0].shift == sp.shift && sp.shift.y > 0)
}

private extension Int {
  var projectedID: Int { -self }
}

@Test @UIActor func scrollToIdUsesTheKeyPathWhenArrayElementsAndIDsHaveTheSameType() {
  let controller = ScrollController()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(List(Array(0..<500), id: \.projectedID, estimatedRowHeight: 25) { Msg(id: $0) }
    .scrollController(controller))
  settle(scene)
  controller.scrollTo(id: -300)
  settle(scene)
  let (scroll, list) = nodes(scene)
  let layout = scene.tree.list(list)
  #expect(abs(layout.heights.prefix(300) - (scene.tree.scroll(scroll).offset.y + layout.lead)) < 0.01)
}

@Test @UIActor func scrollToBottomEdgeOnATopAnchoredList() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<200), c: c)); settle(s)
  c.scrollTo(edge: .bottom, animated: false); settle(s)
  let (scroll, list) = nodes(s)
  let l = s.tree.list(list)
  #expect(abs(l.heights.total - (s.tree.scroll(scroll).offset.y + l.lead + 100)) < 0.01)
}

@Test @UIActor func animatedScrollPublishesARequestAndFinishesWithoutAnimation() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  let (scroll, list) = nodes(s)
  c.scrollTo(id: 300, anchor: .center, animated: true); s.commit()
  let info = s.source.snapshot.scrolls[0]
  #expect(info.request == 1)
  #expect(info.target.y == s.tree.listTarget(list, row: 300, anchorY: 0.5) - s.tree.list(list).lead)
  s.scrollOffsets.set(info.id, info.target, shift: info.shift); settle(s)   // main «доехал» по оценкам высот
  s.finishScrollAnimation(info.id); settle(s)                               // доводка по замерам
  let l = s.tree.list(list)
  let middle = l.heights.prefix(300) + Double(l.heights.heights[300]) / 2
  #expect(abs(middle - (s.tree.scroll(scroll).offset.y + l.lead + 50)) < 0.01)
  #expect(l.pendingRow == -1)
}

@Test @UIActor func scrollViewScrollsToItsEdgesThroughTheShift() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Page(c: c)); settle(s)
  c.scrollTo(edge: .bottom, animated: false); settle(s)
  let scroll = s.tree.children(of: s.root)[0]
  #expect(s.tree.scroll(scroll).offset.y == 1900 && s.source.snapshot.scrolls[0].shift.y == 1900)
  c.scrollTo(edge: .top, animated: true); s.commit()
  #expect(s.source.snapshot.scrolls[0].request == 1 && s.source.snapshot.scrolls[0].target.y == 0)
}

@Test @UIActor func controllerOfARemovedListDoesNothing() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<50), c: c)); settle(s)
  s.setContent(Rectangle(fill: .white)); settle(s)
  c.scrollTo(id: 10, animated: false)                                   // скролла больше нет — без падения
  c.scrollTo(edge: .bottom, animated: true)
  settle(s)
}

@Test @UIActor func bindingSurvivesWindowRebuildsWhileScrolling() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  let (scroll, list) = nodes(s)
  let id = s.tree.scroll(scroll).id
  var y = 0.0
  for _ in 0..<5 { y += 400; s.scrollOffsets.set(id, SIMD2(0, y)); settle(s) }   // окно пересобирается на каждом сдвиге
  #expect(s.tree.list(list).first > 0)
  c.scrollTo(id: 10, animated: false); settle(s)
  let l = s.tree.list(list)
  #expect(abs(l.heights.prefix(10) - (s.tree.scroll(scroll).offset.y + l.lead)) < 0.01)
}

@Test @UIActor func scrollWithoutAnimationCancelsThePendingRowOfAnAnimatedOne() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  let (scroll, list) = nodes(s)
  c.scrollTo(id: 300, animated: true); s.commit()
  c.scrollTo(id: 100, animated: false); settle(s)
  #expect(s.tree.list(list).pendingRow == -1)
  s.finishScrollAnimation(s.tree.scroll(scroll).id); settle(s)                // конец прежней анимации — не к строке 300
  let l = s.tree.list(list)
  #expect(abs(l.heights.prefix(100) - (s.tree.scroll(scroll).offset.y + l.lead)) < 0.01)
}

private struct Feed: View {
  let ids: [Int]
  let c: ScrollController
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 25) { Msg(id: $0) }.defaultScrollAnchor(.bottom).scrollController(c)
  }
}

@Test @UIActor func animatedScrollToBottomPinsEvenWithRowsAppendedOnTheWay() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Feed(ids: Array(0..<200), c: c)); settle(s)
  let (scroll, list) = nodes(s)
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 100), shift: s.tree.scroll(scroll).shift); settle(s)   // ушёл наверх
  #expect(s.tree.list(list).edge == 0)
  c.scrollTo(edge: .bottom, animated: true); s.commit()
  let info = s.source.snapshot.scrolls[0]
  s.setContent(Feed(ids: Array(0..<220), c: c)); settle(s)                   // по дороге — 20 новых снизу
  s.scrollOffsets.set(info.id, info.target, shift: info.shift); settle(s)    // main доехал до прежней цели
  s.finishScrollAnimation(info.id); settle(s)
  let l = s.tree.list(list)
  #expect(l.edge == 1)                                                        // снова прижата к низу
  #expect(abs(l.heights.total - (s.tree.scroll(scroll).offset.y + l.lead + 100)) < 0.01)
}

@Test @UIActor func scrollToIdTakesMainsOffsetNotYetSynced() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  let (scroll, list) = nodes(s)
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 700), shift: s.tree.scroll(scroll).shift)   // commit'а ещё не было
  c.scrollTo(id: 100, animated: false); settle(s)
  let l = s.tree.list(list)
  #expect(abs(l.heights.prefix(100) - (s.tree.scroll(scroll).offset.y + l.lead)) < 0.01)
}

private struct Growing: View {
  @State fileprivate var ids = Array(0..<50)
  let c: ScrollController
  var body: some View { List(ids, id: \.self, estimatedRowHeight: 25) { Msg(id: $0) }.scrollController(c) }
}

@Test @UIActor func scrollToARowAppendedInTheSameHandlerLandsAfterTheNextCommit() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Growing(c: c)); settle(s)
  let v = (s.elements.boxes[Int(s.rootElement)] as! ViewBox<Growing>).view
  v.ids.append(50)                                                            // обработчик: новое сообщение…
  c.scrollTo(id: 50, anchor: .bottom, animated: false)                        // …и к нему, до реконсиляции
  settle(s)
  let (scroll, list) = nodes(s)
  let l = s.tree.list(list)
  #expect(l.heights.count == 51)
  #expect(abs(l.heights.total - (s.tree.scroll(scroll).offset.y + l.lead + 100)) < 0.01)
}

private struct Strip: View {
  let c: ScrollController
  var body: some View {
    ScrollView(.horizontal) { ForEach(0..<10) { _ in Rectangle(fill: .white).frame(width: 50) } }
      .scrollController(c).environment(\.layoutDirection, .rightToLeft)
  }
}

@Test @UIActor func horizontalEdgesFollowLayoutDirection() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Strip(c: c)); settle(s)
  let scroll = s.tree.children(of: s.root)[0]
  c.scrollTo(edge: .leading, animated: false); settle(s)
  #expect(s.tree.scroll(scroll).offset.x == 400)                              // RTL: начало — справа
  c.scrollTo(edge: .trailing, animated: false); settle(s)
  #expect(s.tree.scroll(scroll).offset.x == 0)
}

private struct Sized: View, Equatable {
  let height: Float
  var body: some View { Rectangle(fill: .white).frame(height: height) }
}

/// 200 строк высоты height при оценке 20.
private struct Far: View {
  let height: Float
  let c: ScrollController
  var body: some View { List(0..<200, estimatedRowHeight: 20) { _ in Sized(height: height) }.scrollController(c) }
}

/// Решение I1 финальной волны плана 13: цель анимированной прокрутки по замерам ушла дальше четверти экрана — новый
/// запрос к новой цели; ближе — запрос прежний, к строке доводит конец анимации.
@Test @UIActor func animatedScrollReaimsOnlyWhenTheTargetMovesByMoreThanAQuarterScreen() {
  for (height, reaims) in [(Float(100), true), (22, false)] {
    let c = ScrollController()
    let s = Scene(viewport: SIMD2(100, 100))
    s.setContent(Far(height: height, c: c)); settle(s)
    let (scroll, list) = nodes(s)
    c.scrollTo(id: 50, animated: true); s.commit()
    let first = s.source.snapshot.scrolls[0]
    #expect(first.request == 1)
    // Main доехал до цели по оценкам: строки у неё построены и замерены — три над строкой 50 выше оценки.
    s.scrollOffsets.set(first.id, first.target, shift: first.shift); settle(s)
    let info = s.source.snapshot.scrolls[0]
    let want = s.tree.listTarget(list, row: 50, anchorY: 0) - s.tree.list(list).lead
    if reaims {
      #expect(info.request == 2 && info.target.y == want && want - first.target.y > 25)
    } else {
      #expect(info.request == 1 && info.target == first.target && want != first.target.y)
    }
    s.finishScrollAnimation(info.id); settle(s)                                  // доводка — ровно к строке
    let l = s.tree.list(list)
    #expect(abs(l.heights.prefix(50) - (s.tree.scroll(scroll).offset.y + l.lead)) < 0.01 && l.pendingRow == -1)
  }
}

/// Решение I2 финальной волны плана 13: прокрутка без анимации — новый номер прыжка в snapshot'е (main остановит
/// инерцию); анимированная — нет. Решение M3: без анимации — по умолчанию.
@Test @UIActor func scrollsWithoutAnimationBumpTheJump() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  c.scrollTo(id: 300); settle(s)
  #expect(s.source.snapshot.scrolls[0].jump == 1 && s.source.snapshot.scrolls[0].request == 0)
  c.scrollTo(id: 100, animated: true); settle(s)
  #expect(s.source.snapshot.scrolls[0].jump == 1 && s.source.snapshot.scrolls[0].request == 1)
  let p = ScrollController()
  let page = Scene(viewport: SIMD2(100, 100))
  page.setContent(Page(c: p)); settle(page)
  p.scrollTo(edge: .top); settle(page)                                        // уже у верха — прыжок всё равно
  #expect(page.source.snapshot.scrolls[0].jump == 1)
}

/// Решение M4 финальной волны плана 13: край List без анимации берётся после ближайшего commit'а — строка, дописанная
/// тем же обработчиком, встаёт у края и у списка, прижатого к верху.
@Test @UIActor func scrollToTheBottomEdgeIncludesARowAppendedInTheSameHandler() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Growing(c: c)); settle(s)
  let v = (s.elements.boxes[Int(s.rootElement)] as! ViewBox<Growing>).view
  v.ids.append(50)
  c.scrollTo(edge: .bottom)
  settle(s)
  let (scroll, list) = nodes(s)
  let l = s.tree.list(list)
  #expect(l.heights.count == 51)
  #expect(abs(l.heights.total - (s.tree.scroll(scroll).offset.y + l.lead + 100)) < 0.01)
}

/// Решение Task 4 финальной волны плана 13: палец взял скролл посреди нашей анимированной прокрутки — строка «в
/// ожидании» снята: ни доводки, ни перезапроса.
@Test @UIActor func dragDuringOurAnimationDropsThePendingRow() async throws {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  let (scroll, list) = nodes(s)
  c.scrollTo(id: 300, animated: true); s.commit()
  #expect(s.tree.list(list).pendingRow == 300)
  s.scrollDragBegan(s.tree.scroll(scroll).id)
  for _ in 0..<100 where s.tree.list(list).pendingRow >= 0 { try await Task.sleep(for: .milliseconds(10)) }
  #expect(s.tree.list(list).pendingRow == -1)
}

private struct Rows: View {
  let ids: [Int]
  let c: ScrollController
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.scrollController(c)
  }
}

/// Решение 2 плана 19: scrollTo(y:) у List — в координатах ScrollGeometry (от верха строки 0, строки над origin тоже),
/// зажато в допустимое. Без анимации — смещение, прыжок и якорь по новому смещению (как после пальца); с анимацией —
/// запрос к цели в координатах UIScrollView, строка «в ожидании» прежней прокрутки снята.
@Test @UIActor func scrollToYOnAListWorksInGeometryCoordinates() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Rows(ids: Array(0..<100), c: c)); settle(s)
  s.setContent(Rows(ids: Array(-50..<100), c: c)); settle(s)          // 50 строк сверху — в отступ над origin
  let (scroll, list) = nodes(s)
  #expect(s.tree.list(list).lead == 1000)
  c.scrollTo(y: 1230); settle(s)
  let l = s.tree.list(list)
  #expect(s.tree.scroll(scroll).offset.y == 230 && s.tree.scrollGeometry(scroll).contentOffset.y == 1230)
  #expect(l.edge == 0 && l.anchorRow == 61 && l.anchorDelta == 10)
  #expect(s.source.snapshot.scrolls[0].jump == 1 && s.source.snapshot.scrolls[0].offset.y == 230)
  c.scrollTo(y: 1e6); settle(s)
  #expect(s.tree.scrollGeometry(scroll).contentOffset.y == 2900)        // 150 × 20 − 100
  c.scrollTo(id: 10, animated: true); s.commit()                        // строка «в ожидании»…
  c.scrollTo(y: 400, animated: true); s.commit()                        // …снята прокруткой к смещению
  let info = s.source.snapshot.scrolls[0]
  #expect(info.request == 2 && info.target.y == -600 && s.tree.list(list).pendingRow == -1)
}

/// Решение 2 плана 19: scrollTo(y:)/scrollTo(x:) у ScrollView — как у UIScrollView, зажато в допустимое; не та ось —
/// ничего.
@Test @UIActor func scrollToOffsetClampsAndIgnoresTheOtherAxis() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Page(c: c)); settle(s)                                   // 40 × 50: предел 1900
  let scroll = s.tree.children(of: s.root)[0]
  c.scrollTo(y: 5000); settle(s)
  #expect(s.tree.scroll(scroll).offset.y == 1900 && s.source.snapshot.scrolls[0].jump == 1)
  c.scrollTo(y: -300, animated: true); s.commit()
  #expect(s.source.snapshot.scrolls[0].request == 1 && s.source.snapshot.scrolls[0].target.y == 0)
  c.scrollTo(x: 50); settle(s)
  #expect(s.source.snapshot.scrolls[0].jump == 1 && s.tree.scroll(scroll).offset == SIMD2(0, 1900))
  let h = ScrollController()
  let strip = Scene(viewport: SIMD2(100, 100))
  strip.setContent(Strip(c: h)); settle(strip)                          // 10 × 50: предел 400
  h.scrollTo(x: 120); settle(strip)
  #expect(strip.tree.scroll(strip.tree.children(of: strip.root)[0]).offset.x == 120)
  h.scrollTo(y: 10); settle(strip)
  #expect(strip.source.snapshot.scrolls[0].jump == 1)
}
