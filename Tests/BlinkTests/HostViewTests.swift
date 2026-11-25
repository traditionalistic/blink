#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@MainActor
@Test func hostViewConfiguresMetalLayer() throws {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
  #expect(view.metalLayer.pixelFormat == Renderer.colorFormat)
  #expect(view.metalLayer.maximumDrawableCount == 3)
  #expect(view.metalLayer.presentsWithTransaction == false)
  #expect(view.metalLayer.framebufferOnly == false)   // подложка читает кадр (решение 3 плана 12)
  view.metalLayer.contentsScale = 3
  view.layoutSubviews()
  #expect(view.metalLayer.drawableSize == CGSize(width: 300, height: 150))
}

final class StaticSource: FrameSource {
  var clearColor: RGBA { .black }
  func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool {
    var list = DisplayList()
    list.addRect(RectInstance(origin: .zero, size: SIMD2(10, 10), color0: SIMD4(1, 0, 0, 1)))
    BatchBuilder.build(list, into: &frame)
    return true
  }
}

@MainActor
@Test func frameLoopStartsAndStops() throws {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
  let loop = try view.attach(StaticSource())
  loop.stop()
  #expect(loop.thread.isCancelled)
  // Ограниченное ожидание закрывает окно между done.signal() и флагом isFinished у Foundation.
  // Потерянный stop проваливает этот тест за 2 с, а не подвешивает его.
  let deadline = ContinuousClock.now + .seconds(2)
  while !loop.thread.isFinished && ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.001) }
  #expect(loop.thread.isFinished)
  #expect(loop.stats.fps >= 0)
}

/// Scale едет к render thread только через main thread: FrameLoop берёт стартовое значение у слоя,
/// дальше его пишет BlinkHostView там же, где ставит layer.contentsScale.
@MainActor
@Test func hostViewPushesContentsScaleToFrameLoop() throws {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
  view.metalLayer.contentsScale = 2
  let loop = try view.attach(StaticSource())
  defer { loop.stop() }
  #expect(loop.contentsScale == 2)
  view.metalLayer.contentsScale = 3
  view.layoutSubviews()
  #expect(loop.contentsScale == 3)
}

/// Решение 2 плана 23: iPhone с экраном выше 60 Гц без `CADisableMinimumFrameDurationOnPhone == true` в Info.plist
/// получит 60 Гц — предупреждаем; ключ `true`, экран 60 Гц или iPad — нет.
@Test func highFrameRateKeyWarningPredicate() {
  #expect(BlinkHostView.lacksHighRateKey(idiom: .phone, maximumFramesPerSecond: 120, plistValue: nil))
  #expect(BlinkHostView.lacksHighRateKey(idiom: .phone, maximumFramesPerSecond: 120, plistValue: false))
  #expect(!BlinkHostView.lacksHighRateKey(idiom: .phone, maximumFramesPerSecond: 120, plistValue: NSNumber(value: true)))
  #expect(!BlinkHostView.lacksHighRateKey(idiom: .phone, maximumFramesPerSecond: 60, plistValue: nil))
  #expect(!BlinkHostView.lacksHighRateKey(idiom: .pad, maximumFramesPerSecond: 120, plistValue: nil))
}
// MARK: - Решение 4 плана 16: политики распознавателей (delegate-методы напрямую — касания XCTest не синтезирует; у
// распознавателя без касаний location(in:) и translation(in:) — (0, 0))

/// Строки 50×20 со свайпом по оси в вертикальном List: правее x 50 — строка без цели.
private struct Rows: View {
  var axis: Axis? = .horizontal
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in
      HStack { Rectangle(fill: .white).frame(width: 50, height: 20).onDrag(axis: axis, changed: { _ in }); Spacer() }
    }
  }
}

/// Двойной тап — квадрат 50×50 в углу, одиночный — на всей панели.
private struct Likes: View {
  var body: some View {
    ZStack(alignment: .topLeading) {
      Rectangle(fill: .black).onTapGesture {}
      Rectangle(fill: .white).frame(width: 50, height: 50).onTapGesture(count: 2) {}
    }
  }
}

private struct Pinchable: View {
  var body: some View { Rectangle(fill: .white).frame(width: 50, height: 50).onPinch(changed: { _ in }) }
}

private struct Hold: View {
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50).onLongPressGesture(minimumDuration: 0.3, perform: {})
  }
}

@Test func panAxisGateComparesTheFirstMovement() {
  #expect(BlinkHostView.panShouldBegin(axis: 1, translation: CGPoint(x: 10, y: 3)))
  #expect(!BlinkHostView.panShouldBegin(axis: 1, translation: CGPoint(x: 3, y: 10)))
  #expect(BlinkHostView.panShouldBegin(axis: 2, translation: CGPoint(x: -3, y: -10)))
  #expect(!BlinkHostView.panShouldBegin(axis: 2, translation: CGPoint(x: -10, y: 3)))
  #expect(BlinkHostView.panShouldBegin(axis: 0, translation: CGPoint(x: 0, y: 10)))
}

/// Ось доходит до pan'а host'а из snapshot'а: цель с осью без сдвига не начинается (сдвиг не больше по оси), без оси —
/// начинается, как раньше.
@MainActor
@Test func panGateReadsTheTargetAxis() async throws {
  let (view1, scene1, loop1) = try await host { $0.setContent(Rows()) }
  defer { loop1.stop() }
  let (view2, scene2, loop2) = try await host { $0.setContent(Rows(axis: nil)) }
  defer { loop2.stop() }
  withExtendedLifetime((scene1, scene2)) {
    #expect(view1.gestureRecognizerShouldBegin(view1.pan) == false)
    #expect(view2.gestureRecognizerShouldBegin(view2.pan) == true)
  }
}

/// Цель и ось — от точки касания из touchesBegan (`pan.start`): translation(in:) UIKit в этот момент уже за вычетом
/// порога (на симуляторе — (0, 0)). Палец сейчас в (0, 0): из (10, 2) он ушёл по x, из (2, 10) — по y; обе точки — на
/// цели строки 0.
@MainActor
@Test func panGateMeasuresFromTheTouchDownPoint() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Rows()) }
  defer { loop.stop() }
  withExtendedLifetime(scene) {
    view.pan.start = CGPoint(x: 10, y: 2)
    #expect(view.gestureRecognizerShouldBegin(view.pan) == true)
    view.pan.start = CGPoint(x: 2, y: 10)
    #expect(view.gestureRecognizerShouldBegin(view.pan) == false)
    view.pan.start = CGPoint(x: 80, y: 2)                                      // мимо цели
    #expect(view.gestureRecognizerShouldBegin(view.pan) == false)
  }
}

@MainActor
@Test func scrollWaitsForHostPanOnlyOverADragTarget() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Rows()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  withExtendedLifetime(scene) {
    #expect(view.gestureRecognizer(view.pan, shouldBeRequiredToFailBy: sv.panGestureRecognizer) == false)  // касаний нет
    view.pan.start = CGPoint(x: 10, y: 30)                                     // строка 1, цель свайпа
    #expect(view.gestureRecognizer(view.pan, shouldBeRequiredToFailBy: sv.panGestureRecognizer) == true)
    #expect(view.gestureRecognizer(view.pan, shouldBeRequiredToFailBy: view.tap) == false)
    view.pan.start = CGPoint(x: 80, y: 30)                                     // та же строка, мимо цели
    #expect(view.gestureRecognizer(view.pan, shouldBeRequiredToFailBy: sv.panGestureRecognizer) == false)
  }
}

@MainActor
@Test func singleTapWaitsForDoubleTapOnlyOverItsTarget() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Likes()) }
  defer { loop.stop() }
  withExtendedLifetime(scene) {
    #expect(view.receives(view.doubleTap, on: view, at: CGPoint(x: 10, y: 10)))
    #expect(!view.receives(view.doubleTap, on: view, at: CGPoint(x: 80, y: 80)))   // одиночный тап — без двойного
    #expect(view.receives(view.tap, on: view, at: CGPoint(x: 80, y: 80)))
    #expect(!view.receives(view.doubleTap, on: UIView(), at: CGPoint(x: 10, y: 10)))  // касание острова — не host'а
    // tap.location без касаний — (0, 0): в углу цель двойного тапа.
    #expect(view.gestureRecognizer(view.tap, shouldRequireFailureOf: view.doubleTap))
    #expect(!view.gestureRecognizer(view.doubleTap, shouldRequireFailureOf: view.tap))
  }
  let (view2, scene2, loop2) = try await host { $0.setContent(Rows()) }          // двойного тапа нет
  defer { loop2.stop() }
  withExtendedLifetime(scene2) {
    #expect(!view2.gestureRecognizer(view2.tap, shouldRequireFailureOf: view2.doubleTap))
  }
}

@MainActor
@Test func pinchGateAndSimultaneityWithPan() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Pinchable()) }
  defer { loop.stop() }
  let (view2, scene2, loop2) = try await host { $0.setContent(Rows()) }
  defer { loop2.stop() }
  withExtendedLifetime((scene, scene2)) {
    #expect(view.gestureRecognizerShouldBegin(view.pinch) == true)                // цель pinch под (0, 0)
    #expect(view2.gestureRecognizerShouldBegin(view2.pinch) == false)
    #expect(view.gestureRecognizer(view.pinch, shouldRecognizeSimultaneouslyWith: view.pan))
    #expect(view.gestureRecognizer(view.pan, shouldRecognizeSimultaneouslyWith: view.pinch))
    #expect(!view.gestureRecognizer(view.tap, shouldRecognizeSimultaneouslyWith: view.pan))
  }
}

private final class StubRotation: UIRotationGestureRecognizer {
  var reportedState = UIGestureRecognizer.State.changed
  override var state: UIGestureRecognizer.State { get { reportedState } set {} }
  override func location(in view: UIView?) -> CGPoint { CGPoint(x: 65, y: 35) }
}

@UIActor private final class Rotations {
  var values: [RotationValue] = []
}

@MainActor
@Test func rotationComposesWithPinchAndDragAndReportsCancellation() async throws {
  let log = Rotations()
  let (view, scene, loop) = try await host {
    $0.setContent(Rectangle(fill: .white).frame(width: 50, height: 50)
      .onPinch(changed: { _ in })
      .onDrag(changed: { _ in })
      .onRotation(changed: { log.values.append($0) }, ended: { log.values.append($0) }))
  }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  #expect(view.gestureRecognizerShouldBegin(view.rotation))
  #expect(view.gestureRecognizer(view.rotation, shouldRecognizeSimultaneouslyWith: view.pinch))
  #expect(view.gestureRecognizer(view.pan, shouldRecognizeSimultaneouslyWith: view.rotation))
  #expect(!view.gestureRecognizer(view.tap, shouldRecognizeSimultaneouslyWith: view.rotation))
  #expect(!view.hasTarget(.rotation, at: CGPoint(x: 65, y: 35)))

  let recognizer = StubRotation()
  recognizer.rotation = 0.5
  view.handleRotation(recognizer)
  recognizer.reportedState = .cancelled
  view.handleRotation(recognizer)
  recognizer.reportedState = .changed
  view.handleRotation(recognizer)

  let changed = RotationValue(angle: .radians(0.5), center: SIMD2(65, 35), isCancelled: false)
  let cancelled = RotationValue(angle: .radians(0.5), center: SIMD2(65, 35), isCancelled: true)
  #expect(await eventually { log.values == [changed, cancelled] })
}

/// Выдержка long press — у цели под касанием: UIKit заводит таймер после shouldReceive.
@MainActor
@Test func longPressTakesTheTargetDuration() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Hold()) }
  defer { loop.stop() }
  withExtendedLifetime(scene) {
    #expect(view.longPress.minimumPressDuration == 0.5)
    #expect(view.receives(view.longPress, on: view, at: CGPoint(x: 10, y: 10)))
    #expect(abs(view.longPress.minimumPressDuration - 0.3) < 1e-6)
  }
}
/// Карточка (шторка) с drag'ом, внутри — List: касание на строках находит объемлющую drag-цель.
private struct Card: View {
  var axis: Axis?
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .onDrag(axis: axis, changed: { _ in })
  }
}

/// Поправка I1 ревью задачи 3: прокрутка ждёт pan host'а только ради цели внутри себя — строки со свайпом; List внутри
/// drag-карточки прокручивается первым (иначе вдоль оси карточки — а без оси вовсе — он мёртв).
@MainActor
@Test func scrollWaitsOnlyForDragTargetsInsideIt() async throws {
  let (rows, rowsScene, rowsLoop) = try await host { $0.setContent(Rows()) }
  defer { rowsLoop.stop() }
  let rowsScroll = try #require(rows.scrollViews.values.first)
  withExtendedLifetime(rowsScene) {
    rows.pan.start = CGPoint(x: 10, y: 30)
    #expect(rows.gestureRecognizer(rows.pan, shouldBeRequiredToFailBy: rowsScroll.panGestureRecognizer) == true)
  }
  for axis in [Axis?.none, .vertical] {
    let (card, scene, loop) = try await host { $0.setContent(Card(axis: axis)) }
    defer { loop.stop() }
    let sv = try #require(card.scrollViews.values.first)
    withExtendedLifetime(scene) {
      card.pan.start = CGPoint(x: 10, y: 30)
      #expect(scene.source.hitTest(SIMD2(10, 30), mask: .drag) != nil)            // цель под пальцем есть — объемлющая
      #expect(card.gestureRecognizer(card.pan, shouldBeRequiredToFailBy: sv.panGestureRecognizer) == false)
    }
  }
}

/// Страницы pinch 80×100 через 20 в горизонтальном скролле: в зазоре цели нет. Два пальца на странице — pan скролла
/// уступает pinch'у (поправка M1): решает `hasTarget(.pinch, at:)` по центру касаний.
private struct Pager: View {
  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 20) {
        ForEach(0..<5) { _ in Rectangle(fill: .white).frame(width: 80, height: 100).onPinch(changed: { _ in }) }
      }
    }
  }
}

@MainActor
@Test func pinchTargetLookupForTheScrollYield() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Pager()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  withExtendedLifetime(scene) {
    #expect(view.hasTarget(.pinch, at: CGPoint(x: 40, y: 50)))
    #expect(!view.hasTarget(.pinch, at: CGPoint(x: 90, y: 50)))                     // зазор
    #expect(!view.hasTarget(.drag, at: CGPoint(x: 40, y: 50)))
    #expect(sv.delegate === view)                                                    // BlinkScrollView находит host так
  }
}

/// Цель без выдержки (0 — императивное дерево) возвращает выдержку UIKit, а не прошлой цели (поправка M2).
private struct TwoHolds: View {
  var body: some View {
    HStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 50, height: 50).onLongPressGesture(minimumDuration: 2, perform: {})
      _GestureModifier(mask: .longPress, on: GestureHandlers(longPress: {}),
                       content: Rectangle(fill: .white).frame(width: 50, height: 50))
    }
  }
}

@MainActor
@Test func longPressWithoutDurationFallsBackToTheDefault() async throws {
  let (view, scene, loop) = try await host { $0.setContent(TwoHolds()) }
  defer { loop.stop() }
  withExtendedLifetime(scene) {
    _ = view.receives(view.longPress, on: view, at: CGPoint(x: 10, y: 10))
    #expect(view.longPress.minimumPressDuration == 2)
    _ = view.receives(view.longPress, on: view, at: CGPoint(x: 70, y: 10))
    #expect(view.longPress.minimumPressDuration == 0.5)
  }
}

/// Состояние распознавателя без касаний: UIKit ставит state сам только в цикле касаний, тест подменяет его.
private final class StubPress: UILongPressGestureRecognizer {
  var stub = UIGestureRecognizer.State.began
  override var state: UIGestureRecognizer.State { get { stub } set {} }
}

@UIActor private final class PressEnds { var values: [DragValue] = [] }

/// Отмена long press системой (.cancelled/.failed) — конец с `isCancelled`, подъём пальца (.ended) — без (решение M4
/// финальной волны плана 16): демо не отправляет голосовое, когда звонок прервал запись.
@MainActor
@Test func cancelledLongPressEndsWithTheFlag() async throws {
  let ends = PressEnds()
  let (view, scene, loop) = try await host {
    $0.setContent(Rectangle(fill: .white).frame(width: 50, height: 50)
      .onLongPressGesture(perform: {}, onEnded: { ends.values.append($0) }))
  }
  defer { loop.stop() }
  let g = StubPress()
  for end in [UIGestureRecognizer.State.cancelled, .failed, .ended] {
    g.stub = .began
    view.handleLongPress(g)                                                        // цель под (0, 0)
    g.stub = end
    view.handleLongPress(g)
  }
  #expect(await eventually { ends.values.map(\.isCancelled) == [true, true, false] })
  withExtendedLifetime(scene) {}
}

/// Pan без касаний: состояние, сдвиг и скорость — заглушки.
private final class StubPan: UIPanGestureRecognizer {
  var stub = UIGestureRecognizer.State.changed
  override var state: UIGestureRecognizer.State { get { stub } set {} }
  override func translation(in view: UIView?) -> CGPoint { CGPoint(x: 40, y: 5) }
  override func velocity(in view: UIView?) -> CGPoint { CGPoint(x: 900, y: -100) }
}

@UIActor private final class Drags { var values: [DragValue] = [] }

/// Задача 6 подпроекта 21: `.onDrag` получает скорость pan'а (pt/с) и проекцию конца броска —
/// translation + velocity · 0.998 / (1 − 0.998) / 1000 (как `UIScrollView.decelerationRate.normal`).
@MainActor
@Test func dragValueCarriesThePanVelocityAndItsProjection() async throws {
  let drags = Drags()
  let (view, scene, loop) = try await host {
    $0.setContent(Rectangle(fill: .white).frame(width: 50, height: 50)
      .onDrag(changed: { drags.values.append($0) }, ended: { drags.values.append($0) }))
  }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  view.pan.start = CGPoint(x: 10, y: 10)
  #expect(view.gestureRecognizerShouldBegin(view.pan))                         // цель без оси под пальцем
  let g = StubPan()
  view.handlePan(g)
  g.stub = .ended
  view.handlePan(g)
  view.pan.start = nil
  #expect(await eventually { drags.values.count == 2 })
  let values = await Task { @UIActor in drags.values }.value
  for v in values {
    #expect(v.velocity == SIMD2(900, -100) && v.translation == SIMD2(40, 5))
    #expect(abs(v.predictedEndTranslation.x - (40 + 900 * 0.499)) < 1e-3)
    #expect(abs(v.predictedEndTranslation.y - (5 - 100 * 0.499)) < 1e-3)
  }
}
#endif
