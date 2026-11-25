#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

private struct Feed: View {
  var count: Int
  var body: some View { ScrollView { ForEach(0..<count) { _ in Rectangle(fill: .white).frame(height: 50) } } }
}

private struct Carousel: View {
  var body: some View {
    ScrollView {
      Rectangle(fill: .black).frame(height: 70)
      ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }.frame(height: 40)
    }
  }
}

private struct Button: View {
  @State fileprivate var taps = 0
  var body: some View {
    Rectangle(fill: taps == 0 ? .black : .white).frame(width: 40, height: 40).onTapGesture { taps += 1 }
  }
}

private struct Presser: View {
  var body: some View { Rectangle(fill: .black).frame(width: 40, height: 40).onLongPressGesture {} }
}

@MainActor
@Test func hostMirrorsScrollNodesAsScrollViews() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Feed(count: 60)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.scrollViews.count == 1 && sv.superview === view)
  #expect(sv.frame == CGRect(x: 0, y: 0, width: 100, height: 100) && sv.contentSize == CGSize(width: 100, height: 3000))
  #expect(sv.contentInsetAdjustmentBehavior == .never && sv.alwaysBounceVertical)
  #expect(sv.keyboardDismissMode == .interactive)                       // палец, дошедший до клавиатуры, тянет её вниз
  sv.contentOffset = CGPoint(x: 0, y: 700)                              // как палец: делегат → ScrollOffsets → commit
  #expect(scene.scrollOffsets.offset(sv.id) == SIMD2(0, 700))
  #expect(await eventually { scene.tree.scroll(scene.tree.children(of: scene.root)[0]).offset == SIMD2(0, 700) })
}

@MainActor
@Test func nestedScrollViewLivesInsideItsParent() async throws {
  let (view, _, loop) = try await host { $0.setContent(Carousel()) }
  defer { loop.stop() }
  #expect(view.scrollViews.count == 2)
  let outer = try #require(view.scrollViews.values.first { $0.superview === view })
  let inner = try #require(view.scrollViews.values.first { $0.superview === outer })
  #expect(inner.frame == CGRect(x: 0, y: 70, width: 100, height: 40) && inner.contentSize == CGSize(width: 300, height: 40))
  #expect(inner.alwaysBounceHorizontal && !inner.alwaysBounceVertical)
  #expect(inner.keyboardDismissMode == .none && outer.keyboardDismissMode == .interactive)   // карусель клавиатуру не трогает
}

@MainActor
@Test func scrollingUIKitContentUsesTransactionPresentation() async throws {
  let (view, scene, loop) = try await host {
    $0.setContent(VStack {
      TextField("Fixed", text: .constant(""))
      Feed(count: 12)
    })
  }
  defer { loop.stop() }
  #expect(!view.metalLayer.presentsWithTransaction)

  await Task { @UIActor in
    scene.setContent(ScrollView {
      Text("Label")
      TextField("Scrolling", text: .constant(""))
      Rectangle(fill: .white).frame(height: 300)
    })
    scene.commit()
  }.value
  #expect(await eventuallyOnMain { view.metalLayer.presentsWithTransaction })
  let scroll = try #require(view.scrollViews.values.first)
  let field = try #require(view.islandViews.values.first?.view)
  #expect(field.superview === scroll)
  let initialY = field.convert(field.bounds, to: view).minY
  scroll.contentOffset = CGPoint(x: 0, y: 180)
  #expect(scene.scrollOffsets.offset(scroll.id)?.y == 180)
  #expect(field.convert(field.bounds, to: view).minY == initialY - 180)

  let replacement = try view.attach(StaticSource())
  defer { replacement.stop() }
  #expect(!view.metalLayer.presentsWithTransaction)
}

@MainActor
@Test func vanishedScrollIsRemovedAndReattachRestoresOffset() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Feed(count: 60)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  let id = sv.id
  sv.contentOffset = CGPoint(x: 0, y: 300)
  // Переподключение (демо переключает сцены): старые UIScrollView уходят, новые берут смещение из ScrollOffsets.
  loop.stop()
  let loop2 = try view.attach(scene: scene)
  defer { loop2.stop() }
  // Пункт 5 фикс-волны: detachScene гасит delegate убранного UIScrollView — decelerating view не должен
  // дописывать офсет в чужую (следующую) сцену задним числом.
  #expect(sv.superview == nil && sv.delegate == nil && view.scrollViews[id]?.contentOffset == CGPoint(x: 0, y: 300))
  let sv2 = try #require(view.scrollViews[id])
  await Task { @UIActor in scene.setContent(Rectangle(fill: .white)); scene.commit() }.value
  view.syncScrollViews()
  #expect(sv2.delegate == nil)   // тот же путь — на этот раз через syncScrollViews, а не detachScene
  #expect(view.scrollViews.isEmpty && scene.scrollOffsets.offset(id) == nil)
}

@MainActor
@Test func deliverHitTestsAndDispatchesTapToUIActor() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Button()) }
  defer { loop.stop() }
  view.deliver(.tap, at: CGPoint(x: 90, y: 90))                          // мимо кнопки
  view.deliver(.tap, at: CGPoint(x: 10, y: 10))
  #expect(await eventually { (scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<Button>).view.taps == 1 })
}

/// Решение 8: жест без цели не мешает скроллам — long press гасится delegate'ом так же, как pan. Реальные касания в
/// XCTest не синтезируются, поэтому проверяем delegate-путь напрямую: у распознавателя без касаний location(in:) —
/// (0, 0) (документировано UIKit), и это как раз левый верхний угол обоих контентов ниже.
/// `scene` из host() держим по имени (не `_`): `BlinkHostView.scene` слабый, а больше его никто не держит — без
/// сильной ссылки Scene уйдёт сразу после возврата из host(), и gestureRecognizerShouldBegin молча свернёт на
/// ветку «нет сцены», выдавая ожидаемое false для длинного нажатия вообще без реального hit-test'а.
@MainActor
@Test func longPressGateChecksHitTestAtCurrentLocation() async throws {
  let (view1, scene1, loop1) = try await host { $0.setContent(Button()) }   // только tap — под (0,0) нет long-press цели
  defer { loop1.stop() }
  withExtendedLifetime(scene1) {
    #expect(view1.gestureRecognizerShouldBegin(view1.longPress) == false)
  }

  let (view2, scene2, loop2) = try await host { $0.setContent(Presser()) }  // onLongPressGesture под (0,0)
  defer { loop2.stop() }
  withExtendedLifetime(scene2) {
    #expect(view2.gestureRecognizerShouldBegin(view2.longPress) == true)
  }
}

@MainActor
@Test func plainAttachDropsSceneInput() async throws {
  let (view, _, loop) = try await host { $0.setContent(Feed(count: 60)) }
  loop.stop()
  let loop2 = try view.attach(StaticSource())                            // StaticSource — из HostViewTests.swift
  defer { loop2.stop() }
  #expect(view.scene == nil && view.scrollViews.isEmpty)
}

private struct Anchored: View {
  var ids: [Int]
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.defaultScrollAnchor(.bottom)
  }
}

@MainActor
@Test func mirrorOpensAnchoredListAtTheBottomAndKeepsItOnPrepend() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Anchored(ids: Array(0..<100))) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { sv.contentOffset.y == 1900 })             // 100 × 20 − 100: открыт внизу
  await Task { @UIActor in scene.setContent(Anchored(ids: Array(-50..<100))) }.value
  #expect(await eventuallyOnMain { sv.contentInset.top == 1000 })            // 50 строк — в отступ над origin
  #expect(sv.contentOffset.y == 1900)                                        // видимое не сдвинулось
  let top = { @UIActor in scene.tree.scroll(scene.tree.children(of: scene.root)[0]).offset.y }
  #expect(await eventually { top() == 1900 })                                // UIActor — то же, сдвига пользователя нет
  // У самого верха (подгрузка старых по onAppear первой строки): видимое стоит, отступ растёт.
  sv.contentOffset = CGPoint(x: 0, y: -sv.contentInset.top)
  #expect(await eventually { top() == -1000 })
  await Task { @UIActor in scene.setContent(Anchored(ids: Array(-100..<100))) }.value
  #expect(await eventuallyOnMain { sv.contentInset.top == 2000 })
  #expect(sv.contentOffset.y == -1000)
  #expect(await eventually { top() == -1000 })
}

@MainActor
@Test func mirrorAppliesCorrectionsAndAnimatedRequests() async throws {
  let c = ScrollController()
  let (view, scene, loop) = try await host { $0.setContent(Page2(c: c)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  await Task { @UIActor in c.scrollTo(edge: .bottom, animated: false) }.value
  #expect(await eventuallyOnMain { sv.contentOffset.y == 2900 && sv.appliedShift.y == 2900 })
  #expect(await eventually { scene.tree.scroll(scene.tree.children(of: scene.root)[0]).offset.y == 2900 })
  await Task { @UIActor in c.scrollTo(edge: .top, animated: true) }.value
  #expect(await eventuallyOnMain { sv.request == 1 })
}

private struct Rows: View {
  var ids: [Int]
  let c: ScrollController
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.scrollController(c)
  }
}

/// Решение I1 финальной волны плана 13: поправка UIActor посреди нашей анимированной прокрутки поглощается — UIKit ведёт
/// анимацию абсолютной интерполяцией и затёр бы запись; ни записи, ни перенацеливания. Без окна UIKit исполняет
/// setContentOffset(animated: true) синхронно — «едем» имитируем флагом, поправку — snapshot'ом с shift на 10.
@MainActor
@Test func correctionDuringOurAnimationIsAbsorbed() async throws {
  let c = ScrollController()
  let (view, scene, loop) = try await host { $0.setContent(Rows(ids: Array(0..<100), c: c)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  sv.requestAnimating = true
  let y = sv.contentOffset.y, request = sv.request
  var infos = scene.source.snapshot.scrolls
  infos[0].shift.y += 10
  view.syncScrollViews(infos)
  #expect(sv.appliedShift == infos[0].shift && sv.contentOffset.y == y)
  #expect(sv.requestAnimating && sv.request == request)
}

/// Решение I2 финальной волны плана 13: новый номер прыжка — UIScrollView встаёт ровно в смещение snapshot'а (не
/// «прежнее плюс разница поправок»: инерция успела увести прежнее) и останавливает нашу анимацию.
@MainActor
@Test func programmaticJumpLandsOnTheSnapshotOffset() async throws {
  let c = ScrollController()
  let (view, scene, loop) = try await host { $0.setContent(Page2(c: c)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  await Task { @UIActor in c.scrollTo(edge: .bottom) }.value
  #expect(await eventuallyOnMain { sv.jump == 1 && sv.contentOffset.y == 2900 })
  sv.requestAnimating = true
  sv.contentOffset.y = 2500                                             // «инерция» после snapshot'а
  var infos = scene.source.snapshot.scrolls
  infos[0].jump += 1
  infos[0].offset.y = 1000
  infos[0].shift.y += 7
  view.syncScrollViews(infos)
  #expect(sv.contentOffset.y == 1000 && sv.jump == infos[0].jump && !sv.requestAnimating)
  #expect(sv.appliedShift == infos[0].shift)
}

private struct Opening: View {
  let c: ScrollController
  var body: some View {
    List(Array(0..<100), id: \.self, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .scrollController(c).onAppear { c.scrollTo(id: 80, animated: true) }
  }
}

/// Запрос, выпущенный до зеркала (onAppear → scrollTo(animated:)): свежий UIScrollView ехать не начинает — доводка сразу.
@MainActor
@Test func requestIssuedBeforeTheMirrorSnapsToTheRow() async throws {
  let c = ScrollController()
  let (view, scene, loop) = try await host { $0.setContent(Opening(c: c)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { sv.request == 1 && !sv.requestAnimating })   // решение M1: запрос приходит commit'ом
  #expect(await eventually {
    let scroll = scene.tree.children(of: scene.root)[0]
    return scene.tree.list(scene.tree.children(of: scroll)[0]).pendingRow == -1 && scene.tree.scroll(scroll).offset.y == 1600
  })
  #expect(await eventuallyOnMain { sv.contentOffset.y == 1600 })
}

private struct Page2: View {
  let c: ScrollController
  var body: some View { ScrollView { ForEach(0..<60) { _ in Rectangle(fill: .white).frame(height: 50) } }.scrollController(c) }
}

private struct Pullable: View {
  var on = true
  var body: some View {
    var s = ScrollView { ForEach(0..<20) { _ in Rectangle(fill: .white).frame(height: 50) } }
    if on { s = s.refreshable {} }
    return s
  }
}

@MainActor
@Test func refreshableScrollGetsARefreshControl() async throws {
  let (view, _, loop) = try await host { $0.setContent(Pullable()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(sv.refreshControl != nil)
}
/// Task 5 финальной волны плана 13: конец refresh у живого UIScrollView (не свежего) снимает спиннер — эпоха выросла;
/// снятый `.refreshable` снимает UIRefreshControl с того же UIScrollView.
@MainActor
@Test func refreshEndStopsTheSpinnerAndRemovingRefreshableRemovesTheControl() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Pullable()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  let rc = try #require(sv.refreshControl)
  rc.beginRefreshing()
  let id = sv.id
  await Task { @UIActor in await scene.startRefresh(id)?.value }.value
  #expect(await eventuallyOnMain { sv.refreshEpoch == 1 && !rc.isRefreshing })
  await Task { @UIActor in scene.setContent(Pullable(on: false)) }.value
  #expect(await eventuallyOnMain { sv.refreshControl == nil })
  #expect(view.scrollViews[id] === sv)
}

/// Край и смещение UIActor'а у List скролла-корня.
@UIActor private func listEdge(_ scene: Scene) -> (edge: Int8, offset: Double) {
  let s = scene.tree.children(of: scene.root)[0]
  return (scene.tree.list(scene.tree.children(of: s)[0]).edge, scene.tree.scroll(s).offset.y)
}

/// Решение C1 финальной волны плана 13: UIScrollView в покое зажимает contentOffset, когда контент ужимается. Зеркало
/// пишет смещение один раз (прежнее плюс поправка) и сообщает его один раз: поправка не ложится поверх зажима, зажим не
/// приходит UIActor'у сдвигом пользователя. Пауза — дать дойти отчёту, который увёл бы смещение.
@MainActor
@Test func pinnedListStaysPinnedWhenItsLastRowsAreDeleted() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Anchored(ids: Array(0..<100))) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { sv.contentOffset.y == 1900 })
  await Task { @UIActor in scene.setContent(Anchored(ids: Array(0..<98))) }.value
  #expect(await eventuallyOnMain { sv.contentSize.height == 1960 && sv.contentOffset.y == 1860 })
  try await Task.sleep(for: .milliseconds(100))
  let st = await Task { @UIActor in listEdge(scene) }.value
  #expect(sv.contentOffset.y == 1860 && st.offset == 1860 && st.edge == 1)          // низ контента у низа, прижата
}

/// Решение C1: короткая прижатая к низу List открывается у низа на обеих сторонах (−(100 − 2 × 20)), не дважды; отступ
/// ужимается дописанной строкой — тоже; переподключение (свежий UIScrollView) держит смещение.
@MainActor
@Test func shortPinnedListSitsAtTheBottomOnBothSides() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Anchored(ids: [0, 1])) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { sv.contentInset.top == 60 && sv.contentOffset.y == -60 })
  try await Task.sleep(for: .milliseconds(100))
  var st = await Task { @UIActor in listEdge(scene) }.value
  #expect(sv.contentOffset.y == -60 && st.offset == -60 && st.edge == 1)
  await Task { @UIActor in scene.setContent(Anchored(ids: [0, 1, 2])) }.value
  #expect(await eventuallyOnMain { sv.contentInset.top == 40 && sv.contentOffset.y == -40 })
  try await Task.sleep(for: .milliseconds(100))
  st = await Task { @UIActor in listEdge(scene) }.value
  #expect(sv.contentOffset.y == -40 && st.offset == -40 && st.edge == 1)
  loop.stop()
  let loop2 = try view.attach(scene: scene)
  defer { loop2.stop() }
  let sv2 = try #require(view.scrollViews[sv.id])
  #expect(sv2 !== sv && sv2.contentInset.top == 40 && sv2.contentOffset.y == -40)
  try await Task.sleep(for: .milliseconds(100))
  st = await Task { @UIActor in listEdge(scene) }.value
  #expect(sv2.contentOffset.y == -40 && st.offset == -40 && st.edge == 1)
}

/// id < 0 — строки над origin высоты above, прочие — 20.
private struct Older: View {
  var ids: [Int]
  var above: Float
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 20) { i in Rectangle(fill: .white).frame(height: i < 0 ? above : 20) }
  }
}

/// Решение C1: прижатая к верху List, чьи строки над origin ужимаются (отступ сверху уменьшается — UIKit зажимает),
/// остаётся у верха на обеих сторонах.
@MainActor
@Test func topPinnedListStaysPinnedWhenRowsAboveTheOriginShrink() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Older(ids: Array(0..<100), above: 10)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  await Task { @UIActor in scene.setContent(Older(ids: Array(-50..<100), above: 10)) }.value
  #expect(await eventuallyOnMain { sv.contentInset.top > 0 && sv.contentOffset.y == -sv.contentInset.top })
  try await Task.sleep(for: .milliseconds(100))
  var st = await Task { @UIActor in listEdge(scene) }.value
  #expect(st.edge == -1 && st.offset == Double(sv.contentOffset.y) && sv.contentOffset.y == -sv.contentInset.top)
  let inset = sv.contentInset.top
  await Task { @UIActor in scene.setContent(Older(ids: Array(-50..<100), above: 5)) }.value
  #expect(await eventuallyOnMain { sv.contentInset.top < inset && sv.contentOffset.y == -sv.contentInset.top })
  try await Task.sleep(for: .milliseconds(100))
  st = await Task { @UIActor in listEdge(scene) }.value
  #expect(st.edge == -1 && st.offset == Double(sv.contentOffset.y) && sv.contentOffset.y == -sv.contentInset.top)
}

/// Решение C1 (детерминизм — R2 доводки плана 13): клавиатура при прижатой к низу List — рамка ужимается и растёт
/// обратно (UIKit зажимает), List у низа на обеих сторонах. Вставка — прямо сцене; host отписан от глобальных
/// уведомлений клавиатуры сразу после host() (решение R2), иначе уведомление от параллельного теста этого файла
/// (`showKeyboard`/`hideKeyboard` в HostKeyboardTests.swift — NotificationCenter общий) могло бы дописать вставку сцены
/// поверх той, что задаёт этот тест, и он прошёл бы даже без перехода show/hide. Геометрия — как у пробника
/// (100 строк × 20, host 100×100, прижат к низу): 1900 в покое, 1940 при вставке 40.
@MainActor
@Test func pinnedListStaysPinnedAcrossKeyboardShowAndHide() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Anchored(ids: Array(0..<100))) }
  defer { loop.stop() }
  NotificationCenter.default.removeObserver(view, name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
  NotificationCenter.default.removeObserver(view, name: UIResponder.keyboardWillHideNotification, object: nil)
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { sv.contentOffset.y == 1900 })
  for inset: Float in [40, 0] {
    await Task { @UIActor in scene.setKeyboardInset(inset, duration: 0) }.value
    #expect(await eventuallyOnMain { sv.frame.height == CGFloat(100 - inset) && sv.contentOffset.y == CGFloat(1900 + inset) })
    try await Task.sleep(for: .milliseconds(100))
    let (st, kb) = await Task { @UIActor in (listEdge(scene), scene.keyboardInset) }.value
    #expect(sv.contentOffset.y == 2000 - sv.frame.height && st.offset == Double(sv.contentOffset.y) && st.edge == 1,
            "inset \(inset) (сцена \(kb)): рамка \(sv.frame.height), main \(sv.contentOffset.y), UIActor \(st.offset), край \(st.edge)")
  }
}

/// Решение R1 доводки плана 13: перезапрос анимированной прокрутки посреди прежней ноги — UIKit шлёт
/// scrollViewDidEndScrollingAnimation ПРЕРВАННОЙ анимации СИНХРОННО внутри setContentOffset(animated:) новой ноги;
/// без сброшенного заранее requestAnimating делегат увидел бы флаг ещё поднятым от прежней ноги и завершил бы
/// прокрутку немедленно, не доехав до новой цели (было: посадка далеко от строки). Настоящий (асинхронный) конец
/// анимации бывает только в окне — host здесь в UIWindow, а анимацию UIKit «катает» сам тест кадрами (сдвигами
/// contentOffset), как палец, — так же, как реальные касания не синтезируются в этом тестовом окружении.
@MainActor
@Test func reRequestMidAnimationDoesNotFinishEarlyOnTheInterruptedAnimationsSyncEnd() async throws {
  let c = ScrollController()
  let (view, scene, loop) = try await host(size: SIMD2(100, 400)) { $0.setContent(FarRows(c: c)) }
  defer { loop.stop() }
  let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 400))
  w.isHidden = false
  w.addSubview(view)
  let sv = try #require(view.scrollViews.values.first)
  await Task { @UIActor in c.scrollTo(id: 300, animated: true) }.value
  #expect(await eventuallyOnMain { sv.request == 1 && sv.requestAnimating })
  var y = sv.contentOffset.y
  var sawReRequest = false
  for _ in 0..<120 {
    y += 100
    sv.contentOffset.y = y
    try await Task.sleep(for: .milliseconds(20))
    if sv.request >= 2 { sawReRequest = true; break }
  }
  #expect(sawReRequest)                                                       // перенацелилось (RenderTree.reaimListRequest)
  #expect(sv.requestAnimating)   // решение R1: вторая нога «едет» — синхронный конец первой не погасил флаг заранее
  let pendingMidLeg2 = await Task { @UIActor in
    let s = scene.tree.children(of: scene.root)[0]
    return scene.tree.list(scene.tree.children(of: s)[0]).pendingRow
  }.value
  #expect(pendingMidLeg2 >= 0)    // решение R1: строка «в ожидании» не снята раньше срока — вторая нога не доехала
  let target2 = await Task { @UIActor in scene.tree.scroll(scene.tree.children(of: scene.root)[0]).target.y }.value
  while abs(Double(sv.contentOffset.y) - target2) > 1 {
    let step = min(100, abs(target2 - Double(sv.contentOffset.y)))
    sv.contentOffset.y += target2 > Double(sv.contentOffset.y) ? CGFloat(step) : -CGFloat(step)
    try await Task.sleep(for: .milliseconds(20))
  }
  view.scrollViewDidEndScrollingAnimation(sv)                                 // настоящий (не синхронный) конец второй ноги
  #expect(await eventually {
    let s = scene.tree.children(of: scene.root)[0]
    return scene.tree.list(scene.tree.children(of: s)[0]).pendingRow == -1
  })
  let rowY = await Task { @UIActor in
    let s = scene.tree.children(of: scene.root)[0]
    let l = scene.tree.list(scene.tree.children(of: s)[0])
    return l.heights.prefix(300) - l.lead
  }.value
  #expect(abs(Double(sv.contentOffset.y) - rowY) < 1)                         // на строке 300, а не за 1200+ pt от неё
}

private struct FarRows: View {
  let c: ScrollController
  var body: some View { List(0..<400, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 60) }.scrollController(c) }
}

/// Решение 4 плана 14: бары `.safeAreaInset` — отступы контента и индикатора зеркала; List в покое стоит под верхним баром.
private struct Barred: View {
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: 20) }
      .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: 30) }
  }
}

@MainActor
@Test func mirrorGetsTheBarsAsContentAndIndicatorInsets() async throws {
  let (view, _, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Barred()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain {
    sv.contentInset.top == 20 && sv.contentInset.bottom == 30 && sv.contentOffset.y == -20
      && sv.verticalScrollIndicatorInsets == UIEdgeInsets(top: 20, left: 0, bottom: 30, right: 0)
  })
}

/// Доводка I2: зеркало в окне с safe area — у индикатора ровно отступы контента (здесь глубина `ignoresSafeArea`); UIKit
/// не прибавляет к нему safe area второй раз (`automaticallyAdjustsScrollIndicatorInsets` выключен). Вставки UIKit
/// считает только в окне — host лежит в view контроллера с additionalSafeAreaInsets, как в HostSafeAreaTests. Окно ниже
/// статус-бара и выше home indicator: его вставки — ровно additional.
private struct UnderStatusBar: View {
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.ignoresSafeArea(edges: .top)
  }
}

@MainActor
@Test func mirrorIndicatorGetsOnlyTheMarginsInAWindowWithASafeArea() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(UnderStatusBar()) }
  let w = UIWindow(frame: CGRect(x: 0, y: 200, width: 100, height: 200))
  let vc = UIViewController()
  vc.additionalSafeAreaInsets = UIEdgeInsets(top: 20, left: 0, bottom: 10, right: 0)
  w.rootViewController = vc
  w.isHidden = false
  // Сцену держит тест (BlinkHostView.scene слабый): без неё смена safe area не дойдёт до commit'а.
  defer { loop.stop(); view.removeFromSuperview(); w.rootViewController = nil; w.isHidden = true; withExtendedLifetime(scene) {} }
  view.frame = w.bounds
  vc.view.addSubview(view)
  #expect(await eventuallyOnMain { w.layoutIfNeeded(); return view.safeAreaInsets.top == 20 })
  let sv = try #require(view.scrollViews.values.first)
  #expect(!sv.automaticallyAdjustsScrollIndicatorInsets)
  #expect(await eventuallyOnMain {
    sv.verticalScrollIndicatorInsets == UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0) && sv.contentInset.top == 20
  })
}

/// Решение 8 плана 14: плашка с жестом над скроллом (по центру, 75…125) — касание под ней host'у (прокрутка под
/// оверлеем молчит, цель найдут распознаватели host'а), мимо — UIScrollView зеркала.
@MainActor
@Test func touchUnderAnOverlayGoesToTheHostNotTheScrollMirror() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) {
    $0.setContent(ZStack {
      ScrollView { Rectangle(fill: .white).frame(height: 1000) }
      Rectangle(fill: .black).frame(height: 50).onTapGesture {}
    })
  }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.hitTest(CGPoint(x: 50, y: 100), with: nil) === view)
  #expect(view.hitTest(CGPoint(x: 50, y: 10), with: nil) === sv)
}

/// `.allowsHitTesting(false)` у скролла: UIScrollView зеркала касаний не принимает — UIKit его пропускает.
@MainActor
@Test func scrollWithoutHitTestingMirrorsAsNonInteractive() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) {
    $0.setContent(ScrollView { Rectangle(fill: .white).frame(height: 1000) }.allowsHitTesting(false))
  }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(!sv.isUserInteractionEnabled)
  #expect(view.hitTest(CGPoint(x: 50, y: 10), with: nil) === view)
}

/// Доводка M2 задачи 5 плана 14: соседние скроллы внахлёст — зеркало позднего (он нарисован поверх) выше раннего в
/// subviews, касание в перекрытии — позднему.
@MainActor
@Test func laterSiblingScrollMirrorIsAboveTheEarlierOne() async throws {
  let (view, scene, loop) = try await host {
    $0.setContent(ZStack {
      ScrollView { Rectangle(fill: .white).frame(height: 500) }
      ScrollView(.horizontal) { Rectangle(fill: .black).frame(width: 500, height: 40).onTapGesture {} }.frame(height: 40)
    })
  }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sc = scene.source.snapshot.scrolls
  #expect(sc.count == 2)
  let early = try #require(view.scrollViews[sc[0].id]), late = try #require(view.scrollViews[sc[1].id])
  let ie = try #require(view.subviews.firstIndex(of: early)), il = try #require(view.subviews.firstIndex(of: late))
  #expect(ie < il)
  #expect(view.hitTest(CGPoint(x: 50, y: 50), with: nil) === late)
}

/// Аудит concurrency финальной волны плана 14: скролл уже ушёл из последнего snapshot'а, а его зеркало — ещё нет (main
/// не синхронизировал) — касание host'у, а не отставшему UIScrollView.
@MainActor
@Test func aStaleMirrorOfAScrollGoneFromTheSnapshotYieldsTheTouchToTheHost() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Feed(count: 60)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.hitTest(CGPoint(x: 50, y: 50), with: nil) === sv)
  scene.observeMirror(nil)                                          // зеркало отстаёт: синхронизации не будет
  await Task { @UIActor in scene.setContent(Rectangle(fill: .white)); scene.commit() }.value
  #expect(sv.superview === view && scene.source.snapshot.scrolls.isEmpty)
  #expect(view.hitTest(CGPoint(x: 50, y: 50), with: nil) === view)
}

private struct Stack: View {
  var ids: [Int]
  var body: some View {
    ZStack { ForEach(ids, id: \.self) { _ in ScrollView { Rectangle(fill: .white).frame(height: 500) } } }
  }
}

/// Решение M5 финальной волны плана 14: исчезнувшее зеркало снимается до расстановки живых, смена порядка отрисовки
/// соседей их переставляет — зеркала host'а первые в subviews, в порядке snapshot'а.
@MainActor
@Test func siblingMirrorsFollowThePaintOrderAcrossRemovalAndReorder() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Stack(ids: [1, 2, 3])) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  func paintOrder() -> [UInt32] { scene.source.snapshot.scrolls.map(\.id) }
  func mirrorsInPaintOrder() -> Bool {
    let ids = paintOrder()
    return ids.count == view.scrollViews.count && ids.count <= view.subviews.count
      && ids.indices.allSatisfy { view.subviews[$0] === view.scrollViews[ids[$0]] }
  }
  #expect(paintOrder().count == 3 && mirrorsInPaintOrder())
  await Task { @UIActor in scene.setContent(Stack(ids: [2, 3])); scene.commit() }.value
  view.syncScrollViews()
  let kept = paintOrder()
  #expect(kept.count == 2 && mirrorsInPaintOrder())
  await Task { @UIActor in scene.setContent(Stack(ids: [3, 2])); scene.commit() }.value
  view.syncScrollViews()
  #expect(paintOrder() == [kept[1], kept[0]] && mirrorsInPaintOrder())   // те же зеркала, переставлены
}

/// Задача 4 плана 16: `.scrollTargetBehavior(.paging)`, `.scrollIndicators(_:)`, `.scrollDisabled(_:)` — зеркало
/// UIScrollView ставит `isPagingEnabled`, `showsVertical/HorizontalScrollIndicator`, `isScrollEnabled` в заглушённом
/// блоке геометрии (`syncScrollViews`).
private struct HPaged: View {
  var body: some View {
    ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 1000) }.scrollTargetBehavior(.paging)
  }
}

@MainActor
@Test func mirrorEnablesPagingForScrollTargetBehaviorPaging() async throws {
  let (view, scene, loop) = try await host { $0.setContent(HPaged()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { sv.isPagingEnabled })
}

private struct HiddenIndicators: View {
  var body: some View { ScrollView { Rectangle(fill: .white).frame(height: 1000) }.scrollIndicators(.hidden) }
}

@MainActor
@Test func mirrorHidesBothIndicatorsWhenScrollIndicatorsIsHidden() async throws {
  let (view, scene, loop) = try await host { $0.setContent(HiddenIndicators()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { !sv.showsHorizontalScrollIndicator && !sv.showsVerticalScrollIndicator })
}

private struct VisibleIndicators: View {
  var body: some View { ScrollView { Rectangle(fill: .white).frame(height: 1000) }.scrollIndicators(.visible) }
}

@MainActor
@Test func mirrorShowsIndicatorsForAutomaticAndVisible() async throws {
  let (view, scene, loop) = try await host { $0.setContent(VisibleIndicators()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(sv.showsVerticalScrollIndicator)                                // .visible — как поведение UIKit по умолчанию
}

private struct DisabledScroll: View {
  var body: some View { ScrollView { Rectangle(fill: .white).frame(height: 1000) }.scrollDisabled(true) }
}

@MainActor
@Test func mirrorDisablesUserScrollingButStaysInteractiveForProgrammaticScrolling() async throws {
  let (view, scene, loop) = try await host { $0.setContent(DisabledScroll()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { !sv.isScrollEnabled })
  // `.scrollDisabled(true)` гасит только палец: зеркало остаётся `isUserInteractionEnabled` — не как у
  // `.allowsHitTesting(false)` — и программная прокрутка (ScrollController) продолжает работать через contentOffset.
  #expect(sv.isUserInteractionEnabled)
  sv.contentOffset = CGPoint(x: 0, y: 200)
  #expect(sv.contentOffset.y == 200)
}

private struct PagedHiddenDisabledList: View {
  var body: some View {
    List(0..<20, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .scrollTargetBehavior(.paging).scrollIndicators(.hidden).scrollDisabled(true)
  }
}

@MainActor
@Test func listMirrorGetsPagingIndicatorsAndDisabledTooTheSameWayAsScrollView() async throws {
  let (view, scene, loop) = try await host { $0.setContent(PagedHiddenDisabledList()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain {
    sv.isPagingEnabled && !sv.showsVerticalScrollIndicator && !sv.showsHorizontalScrollIndicator && !sv.isScrollEnabled
  })
}

/// Ревью задачи 4 плана 16 (Important 2): пейджинг вместе с ненулевыми отступами контента (бары `.safeAreaInset`,
/// решение 4 плана 14) — зеркало ставит и `isPagingEnabled`, и верный `contentInset` одновременно, один не в ущерб
/// другому.
private struct PagedWithBars: View {
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .scrollTargetBehavior(.paging)
      .safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: 20) }
      .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: 30) }
  }
}

@MainActor
@Test func mirrorKeepsPagingAndContentMarginsTogether() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(PagedWithBars()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain {
    sv.isPagingEnabled && sv.contentInset.top == 20 && sv.contentInset.bottom == 30 && sv.contentOffset.y == -20
  })
}

/// Решение 2 плана 19: делегат UIScrollView пишет фазу в ScrollOffsets (UIActor видит её в дереве): палец —
/// interacting, отпустил с инерцией — decelerating, без неё или инерция кончилась — idle; конец нашей анимированной
/// прокрутки снимает animating.
@MainActor
@Test func delegateWritesTheScrollPhase() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Feed(count: 60)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  let phase = { scene.scrollOffsets.phase(sv.id) }
  view.scrollViewWillBeginDragging(sv)
  #expect(phase() == .interacting)
  #expect(await eventually { scene.tree.scroll(scene.tree.children(of: scene.root)[0]).phase == .interacting })
  view.scrollViewDidEndDragging(sv, willDecelerate: true)
  #expect(phase() == .decelerating)
  view.scrollViewDidEndDecelerating(sv)
  #expect(phase() == .idle)
  view.scrollViewWillBeginDragging(sv)
  view.scrollViewDidEndDragging(sv, willDecelerate: false)
  #expect(phase() == .idle)
  scene.scrollOffsets.setPhase(sv.id, .animating)
  view.scrollViewDidEndScrollingAnimation(sv)
  #expect(phase() == .idle)
  #expect(await eventually { scene.tree.scroll(scene.tree.children(of: scene.root)[0]).phase == .idle })
}

/// Доводка: цель — скорость в pt/с (UIKit даёт pt/мс).
private struct ByVelocity: ScrollTargetBehavior {
  func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext) { target.offset.y = context.velocity.y }
}

private struct Flung: View {
  var body: some View { ScrollView { Rectangle(fill: .white).frame(height: 1000) }.scrollTargetBehavior(ByVelocity()) }
}

/// Решение 2 плана 19: scrollViewWillEndDragging меняет targetContentOffset по поведению скролла; `.paging` — как
/// раньше: цель UIKit не трогается, страницы — `isPagingEnabled`.
@MainActor
@Test func willEndDraggingMovesTheTargetByTheBehavior() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Flung()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  var t = CGPoint(x: 0, y: 120)
  view.scrollViewWillEndDragging(sv, withVelocity: CGPoint(x: 0, y: 0.3), targetContentOffset: &t)
  #expect(t == CGPoint(x: 0, y: 300))
  let (paged, pagedScene, pagedLoop) = try await host { $0.setContent(HPaged()) }
  defer { pagedLoop.stop(); withExtendedLifetime(pagedScene) {} }
  let psv = try #require(paged.scrollViews.values.first)
  var p = CGPoint(x: 37, y: 0)
  paged.scrollViewWillEndDragging(psv, withVelocity: CGPoint(x: 1, y: 0), targetContentOffset: &p)
  #expect(p == CGPoint(x: 37, y: 0))                                   // страницы — isPagingEnabled (тест выше)
}

/// Доводка: к 0 или к 180, что ближе.
private struct Snap180: ScrollTargetBehavior {
  func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext) {
    target.offset.y = target.offset.y < 90 ? 0 : 180
  }
}

private struct Snapping: View {
  var body: some View { ScrollView { Rectangle(fill: .white).frame(height: 1000) }.scrollTargetBehavior(Snap180()) }
}

/// Ревью задачи 2, Important 2: отпустил без скорости — UIKit к изменённой цели прыгнул бы; цель — где стоим, а к доводке
/// едет наша анимация. В окне она асинхронна (фаза animating, её конец — покой; кадры анимации UIKit в тестах не идут),
/// без окна UIKit доезжает синхронно — видно, куда она едет, и фаза сразу покой.
@MainActor
@Test func zeroVelocityReleaseAnimatesToTheResolvedTarget() async throws {
  for windowed in [false, true] {
    let (view, scene, loop) = try await host { $0.setContent(Snapping()) }
    defer { loop.stop() }
    let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
    if windowed { w.isHidden = false; w.addSubview(view) }
    let sv = try #require(view.scrollViews.values.first)
    sv.contentOffset = CGPoint(x: 0, y: 120)
    view.scrollViewWillBeginDragging(sv)
    var t = sv.contentOffset
    view.scrollViewWillEndDragging(sv, withVelocity: .zero, targetContentOffset: &t)
    #expect(t == CGPoint(x: 0, y: 120))                                 // UIKit не прыгает
    view.scrollViewDidEndDragging(sv, willDecelerate: false)
    if windowed {
      #expect(scene.scrollOffsets.phase(sv.id) == .animating && sv.contentOffset.y == 120)
      view.scrollViewDidEndScrollingAnimation(sv)
    } else {
      #expect(sv.contentOffset.y == 180)                                // доводка — к 180
    }
    #expect(scene.scrollOffsets.phase(sv.id) == .idle)
  }
}

/// Задача 6 подпроекта 21: `.scrollBounceBehavior` — резинка по оси самого скролла; `.basedOnSize` снимает
/// `alwaysBounce…` (UIKit тянет резинку, только когда контент больше контейнера).
private struct Bouncy: View {
  var axis: Axis
  var bounce: ScrollBounceBehavior
  var body: some View {
    ScrollView(axis) { Rectangle(fill: .white).frame(width: 50, height: 50) }.scrollBounceBehavior(bounce)
  }
}

@MainActor
@Test func mirrorBouncesAlongItsAxisByTheBehavior() async throws {
  let cases: [(Axis, ScrollBounceBehavior, Bool)] = [(.horizontal, .basedOnSize, false), (.horizontal, .always, true),
                                                     (.vertical, .basedOnSize, false), (.vertical, .automatic, true)]
  for (axis, bounce, bounces) in cases {
    let (view, scene, loop) = try await host { $0.setContent(Bouncy(axis: axis, bounce: bounce)) }
    defer { loop.stop(); withExtendedLifetime(scene) {} }
    let sv = try #require(view.scrollViews.values.first)
    #expect(await eventuallyOnMain {
      sv.alwaysBounceHorizontal == (bounces && axis == .horizontal)
        && sv.alwaysBounceVertical == (bounces && axis == .vertical)
    })
  }
}

/// Лента: карусель 100×40 с кнопкой mute 20×20 в углу, над всем — баннер 100×5 с тапом.
private struct MutedCarousel: View {
  var body: some View {
    ZStack(alignment: .top) {
      ScrollView {
        ZStack(alignment: .topLeading) {
          ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }.frame(height: 40)
          Rectangle(fill: .black).frame(width: 20, height: 20).onTapGesture {}
        }
        Rectangle(fill: .white).frame(height: 500)
      }
      Rectangle(fill: .black).frame(height: 5).onTapGesture {}
    }
  }
}

/// Задача 6 подпроекта 21 (пункт 8 анализа): касание на заслоне над внутренним скроллом — ближайшему незакрытому
/// скроллу-предку (вертикальный свайп с кнопки mute едет лентой; тап кнопки host получает от него же), закрыт и он —
/// host'у.
@MainActor
@Test func touchOnACoverOverAnInnerScrollGoesToTheOuterScroll() async throws {
  let (view, scene, loop) = try await host { $0.setContent(MutedCarousel()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let outer = try #require(view.scrollViews.values.first { $0.superview === view })
  let inner = try #require(view.scrollViews.values.first { $0.superview === outer })
  #expect(inner.frame == CGRect(x: 0, y: 0, width: 100, height: 40))
  #expect(view.hitTest(CGPoint(x: 10, y: 10), with: nil) === outer)             // кнопка над каруселью
  #expect(view.hitTest(CGPoint(x: 60, y: 10), with: nil) === inner)
  #expect(view.hitTest(CGPoint(x: 60, y: 60), with: nil) === outer)
  #expect(view.hitTest(CGPoint(x: 10, y: 2), with: nil) === view)               // баннер закрывает и ленту
}

/// Просмотр с закрытием свайпом по x, внутри — карусель 100×40 с контентом 300.
private struct Viewer: View {
  var body: some View {
    ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }.scrollEdgeHandoff(.leading).frame(height: 40)
      .onDrag(axis: .horizontal, changed: { _ in })
  }
}

/// Задача 6 подпроекта 21: решение `BlinkScrollView.gestureRecognizerShouldBegin` — край из набора зеркала, смещение
/// UIScrollView, сдвиг от точки касания (`pan.start` host'а) и объемлющая drag-цель из snapshot'а.
@MainActor
@Test func carouselHandsItsLeadingEdgeToTheEnclosingDrag() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Viewer()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { sv.handoff == [.leading] })
  view.pan.start = CGPoint(x: 50, y: 20)
  #expect(view.handsOff(sv, at: CGPoint(x: 62, y: 21)))                         // у начала, палец вправо
  #expect(!view.handsOff(sv, at: CGPoint(x: 38, y: 21)))                        // палец влево — листает
  sv.contentOffset = CGPoint(x: 100, y: 0)
  #expect(!view.handsOff(sv, at: CGPoint(x: 62, y: 21)))                        // не у края
  sv.contentOffset = CGPoint(x: 200, y: 0)
  #expect(!view.handsOff(sv, at: CGPoint(x: 38, y: 21)))                        // trailing не отдан
  view.pan.start = nil
}
#endif
