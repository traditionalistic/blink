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

/// Поправка UIActor посреди нашей анимированной прокрутки перенаправляет её: цель — на ту же поправку, доводку к строке
/// запускает конец анимации. Без окна UIKit исполняет setContentOffset(animated: true) синхронно, вместе с
/// didEndScrollingAnimation, — живую анимацию тест не поймает. «Едем» имитируем: строка в ожидании у сцены, флаг и цель у
/// UIScrollView, поправка — snapshot'ом с shift на 10. Что перенаправление было анимированным и кончилось нашим концом,
/// видно по доводке: её запускает только didEnd при поднятом флаге (остановка идёт со снятым).
@MainActor
@Test func correctionDuringOurAnimationReaimsIt() async throws {
  let c = ScrollController()
  let (view, scene, loop) = try await host { $0.setContent(Rows(ids: Array(0..<100), c: c)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  await Task { @UIActor in
    scene.tree.setListPending(scene.tree.children(of: scene.tree.children(of: scene.root)[0])[0], row: 80, anchorY: 0)
  }.value
  sv.requestAnimating = true
  sv.requestTarget = SIMD2(0, 1600)
  var infos = scene.source.snapshot.scrolls
  infos[0].shift.y += 10
  view.syncScrollViews(infos)
  #expect(sv.requestTarget.y == 1610 && sv.contentOffset.y == 1610)       // цель сдвинута на поправку, доехали до неё
  #expect(await eventually {
    let scroll = scene.tree.children(of: scene.root)[0]
    let l = scene.tree.list(scene.tree.children(of: scroll)[0])
    return l.pendingRow == -1 && scene.tree.scroll(scroll).offset.y == 1600
  })
  // Поправки +10 в настоящем snapshot'е не было — наблюдатель зеркала о «возврате» не узнает; синк — вручную.
  #expect(await eventuallyOnMain { view.syncScrollViews(); return sv.contentOffset.y == 1600 })   // строка 80 × 20 — у верха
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
  #expect(sv.request == 1 && !sv.requestAnimating)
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
  var body: some View {
    ScrollView { ForEach(0..<20) { _ in Rectangle(fill: .white).frame(height: 50) } }.refreshable {}
  }
}

@MainActor
@Test func refreshableScrollGetsARefreshControl() async throws {
  let (view, _, loop) = try await host { $0.setContent(Pullable()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(sv.refreshControl != nil)
}
#endif
