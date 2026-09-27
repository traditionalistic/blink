import Testing
@testable import Blink

/// Решение 4 плана 16: двойной тап, long press → drag, drag с осью, pinch — маски и записи целей в snapshot'е,
/// обработчики через scene.handle.
@UIActor private final class Log { var events: [String] = [] }

private struct Tile: View {
  let log: Log
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50)
      .onTapGesture { log.events.append("tap") }
      .onTapGesture(count: 2) { log.events.append("double") }
  }
}

@UIActor private func scene(_ content: some View) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(content)
  s.commit()
  return s
}

@Test @UIActor func doubleTapIsItsOwnTargetBesideTheSingleTap() {
  let log = Log()
  let s = scene(Tile(log: log))
  let double = s.source.hitTarget(SIMD2(10, 10), mask: .doubleTap)
  let single = s.source.hitTarget(SIMD2(10, 10), mask: .tap)
  #expect(double?.mask == .doubleTap && single?.mask == .tap && double?.id != single?.id)
  #expect(s.source.hitTest(SIMD2(80, 80), mask: .doubleTap) == nil)
  s.handle(GestureEvent(kind: .doubleTap, target: double!.id, location: SIMD2(10, 10)))
  s.handle(GestureEvent(kind: .tap, target: single!.id, location: SIMD2(10, 10)))
  #expect(log.events == ["double", "tap"])
}

private struct Mic: View {
  let log: Log
  var duration: Double = 0.5
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50)
      .onLongPressGesture(minimumDuration: duration, perform: { log.events.append("hold") },
                          onChanged: { log.events.append("changed \($0.translation.x) \($0.translation.y)") },
                          onEnded: { log.events.append("ended \($0.translation.x)") })
  }
}

@Test @UIActor func longPressContinuesIntoADrag() {
  let log = Log()
  let s = scene(Mic(log: log))
  let t = s.source.hitTarget(SIMD2(10, 10), mask: .longPress)!
  #expect(t.duration == 0.5)
  s.handle(GestureEvent(kind: .longPress, target: t.id, location: SIMD2(10, 10)))
  s.handle(GestureEvent(kind: .longPressChanged, target: t.id, location: SIMD2(50, 10), translation: SIMD2(40, 0)))
  s.handle(GestureEvent(kind: .longPressEnded, target: t.id, location: SIMD2(50, 10), translation: SIMD2(40, 0)))
  #expect(log.events == ["hold", "changed 40.0 0.0", "ended 40.0"])
  #expect(scene(Mic(log: log, duration: 0.3)).source.hitTarget(SIMD2(10, 10), mask: .longPress)?.duration == 0.3)
}

/// Продолжение long press коалесцируется, как dragChanged: пальцу важна последняя точка.
@Test @UIActor func longPressChangesCoalesce() async {
  let log = Log()
  let s = scene(Mic(log: log))
  let id = s.source.hitTest(SIMD2(10, 10), mask: .longPress)!
  for k in 1...10 {
    s.dispatch(GestureEvent(kind: .longPressChanged, target: id, location: SIMD2(10, 10),
                            translation: SIMD2(Float(k), 0)))
  }
  s.dispatch(GestureEvent(kind: .longPressEnded, target: id, location: SIMD2(10, 10), translation: SIMD2(12, 0)))
  for _ in 0..<200 where log.events.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
  try? await Task.sleep(for: .milliseconds(20))
  #expect(log.events == ["changed 10.0 0.0", "ended 12.0"])
}

@UIActor private final class PinchLog { var changed: [PinchValue] = []; var ended: [PinchValue] = [] }

private struct Photo: View {
  let log: PinchLog
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50)
      .onPinch(changed: { log.changed.append($0) }, ended: { log.ended.append($0) })
  }
}

@Test @UIActor func pinchReachesItsHandlersWithScale() {
  let log = PinchLog()
  let s = scene(Photo(log: log))
  let id = s.source.hitTest(SIMD2(25, 25), mask: .pinch)!
  #expect(s.source.hitTest(SIMD2(25, 25), mask: .drag) == nil)
  s.handle(GestureEvent(kind: .pinchChanged, target: id, location: SIMD2(25, 25), scale: 1.5))
  s.handle(GestureEvent(kind: .pinchEnded, target: id, location: SIMD2(25, 25), scale: 1.5))
  #expect(log.changed == [PinchValue(scale: 1.5, center: SIMD2(25, 25))])
  #expect(log.ended.map(\.scale) == [1.5])
}

private struct Swipe: View {
  var axis: Axis?
  var body: some View { Rectangle(fill: .white).frame(width: 50, height: 50).onDrag(axis: axis, changed: { _ in }) }
}

/// Ось drag-цели едет на main в записи цели snapshot'а: 0 — любая, 1 — x, 2 — y.
@Test @UIActor func dragAxisTravelsInTheSnapshot() {
  #expect(scene(Swipe(axis: .horizontal)).source.hitTarget(SIMD2(10, 10), mask: .drag)?.axis == 1)
  #expect(scene(Swipe(axis: .vertical)).source.hitTarget(SIMD2(10, 10), mask: .drag)?.axis == 2)
  #expect(scene(Swipe(axis: nil)).source.hitTarget(SIMD2(10, 10), mask: .drag)?.axis == 0)
}

/// axis — в padding'е после mask (поправка M3 ревью задачи 3): запись цели — 16 байт.
@Test func hitTargetStaysSixteenBytes() {
  #expect(MemoryLayout<FrameSnapshot.HitTarget>.stride == 16)
}

@UIActor private final class Ends { var values: [DragValue] = [] }

private struct Cancellable: View {
  let ends: Ends
  var body: some View {
    HStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 50, height: 50)
        .onLongPressGesture(perform: {}, onEnded: { ends.values.append($0) })
      Rectangle(fill: .white).frame(width: 50, height: 50).onDrag(changed: { _ in }, ended: { ends.values.append($0) })
    }
  }
}

/// Отмена системой доходит до `onEnded`/`ended` флагом (решение M4 финальной волны плана 16), подъём пальца — без него;
/// коалесцированные изменения перед концом флаг не съедают (концы не коалесцируются).
@Test @UIActor func cancelledEndsReachTheHandlersWithTheFlag() async {
  let ends = Ends()
  let s = scene(Cancellable(ends: ends))
  let press = s.source.hitTest(SIMD2(10, 10), mask: .longPress)!, drag = s.source.hitTest(SIMD2(60, 10), mask: .drag)!
  s.dispatch(GestureEvent(kind: .longPressChanged, target: press, location: SIMD2(10, 10)))
  s.dispatch(GestureEvent(kind: .longPressEnded, target: press, location: SIMD2(10, 10), isCancelled: true))
  s.dispatch(GestureEvent(kind: .dragChanged, target: drag, location: SIMD2(60, 10)))
  s.dispatch(GestureEvent(kind: .dragEnded, target: drag, location: SIMD2(60, 10), isCancelled: true))
  s.dispatch(GestureEvent(kind: .dragEnded, target: drag, location: SIMD2(60, 10)))
  for _ in 0..<200 where ends.values.count < 3 { try? await Task.sleep(for: .milliseconds(5)) }
  #expect(ends.values.map(\.isCancelled) == [true, true, false])
}

/// Память hit-test'а касания (решение 3 финальной волны плана 16): та же точка после нового commit'а — ответ по новому
/// snapshot'у, другая маска в той же точке — своя цель, а не чужая из памяти.
@Test @UIActor func hitMemoAnswersForTheCurrentSnapshot() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Rectangle(fill: .white).frame(width: 50, height: 50).onTapGesture {})
  s.commit()
  let tap = s.source.hitTest(SIMD2(10, 10), mask: .tap)
  #expect(tap != nil && s.source.hitTest(SIMD2(10, 10), mask: .longPress) == nil)
  #expect(s.source.hitTest(SIMD2(10, 10), mask: .tap) == tap)
  s.setContent(Rectangle(fill: .white).frame(width: 50, height: 50).onLongPressGesture {})
  s.commit()
  #expect(s.source.hitTest(SIMD2(10, 10), mask: .tap) == nil)
  #expect(s.source.hitTest(SIMD2(10, 10), mask: .longPress) != nil)
}
