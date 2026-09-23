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

/// Ждёт (≤ 1 с), пока условие на UIActor не станет истинным: commit'ы из scrollDidChange и события из dispatch
/// приходят Task'ами.
private func eventually(_ cond: @escaping @UIActor () -> Bool) async -> Bool {
  for _ in 0..<200 {
    if await Task(operation: { @UIActor in cond() }).value { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return false
}

/// Контент строится внутри замыкания на UIActor: view-значение, созданное на main, в Swift 6 туда не передать.
@MainActor
private func host(_ content: @escaping @UIActor @Sendable (Scene) -> Void) async throws -> (BlinkHostView, Scene, FrameLoop) {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
  let scene = Scene(viewport: SIMD2(100, 100))
  await Task { @UIActor in content(scene); scene.commit() }.value
  let loop = try view.attach(scene: scene)
  return (view, scene, loop)
}

@MainActor
@Test func hostMirrorsScrollNodesAsScrollViews() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Feed(count: 60)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.scrollViews.count == 1 && sv.superview === view)
  #expect(sv.frame == CGRect(x: 0, y: 0, width: 100, height: 100) && sv.contentSize == CGSize(width: 100, height: 3000))
  #expect(sv.contentInsetAdjustmentBehavior == .never && sv.alwaysBounceVertical)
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
#endif
