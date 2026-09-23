import Testing
@testable import Blink

@UIActor private final class EventLog { var events: [String] = [] }

private struct Card: View {
  let log: EventLog
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50)
      .onDrag(changed: { log.events.append("changed \($0.translation.x)") },
              ended: { log.events.append("ended \($0.translation.x)") })
  }
}

@UIActor private func card(_ log: EventLog) -> (Scene, UInt32) {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Card(log: log))
  scene.commit()
  return (scene, scene.source.hitTest(SIMD2(5, 5), mask: .drag)!)
}

private func drag(_ kind: GestureEvent.Kind, _ id: UInt32, _ x: Float) -> GestureEvent {
  GestureEvent(kind: kind, target: id, location: SIMD2(5 + x, 5), translation: SIMD2(x, 0))
}

/// Ждём, пока доставки придут (dispatch прыгает на UIActor задачей), и ещё немного — лишние успели бы тоже.
@UIActor private func settle(_ log: EventLog, count: Int) async {
  for _ in 0..<200 where log.events.count < count { try? await Task.sleep(for: .milliseconds(5)) }
  try? await Task.sleep(for: .milliseconds(20))
}

@Test @UIActor func dragChangedEventsCoalesceToTheLatest() async {
  let log = EventLog()
  let (scene, id) = card(log)
  for k in 1...10 { scene.dispatch(drag(.dragChanged, id, Float(k))) }   // десять событий за один ход UIActor
  scene.dispatch(drag(.dragEnded, id, 15))
  await settle(log, count: 2)
  #expect(log.events == ["changed 10.0", "ended 15.0"])
}

@Test @UIActor func eventsKeepTheirOrderAcrossGestures() async {
  let log = EventLog()
  let (scene, id) = card(log)
  scene.dispatch(drag(.dragChanged, id, 1))
  scene.dispatch(drag(.dragEnded, id, 2))
  scene.dispatch(drag(.dragChanged, id, 3))                              // следующий жест
  await settle(log, count: 3)
  #expect(log.events == ["changed 1.0", "ended 2.0", "changed 3.0"])
}

/// Тап-цель поверх drag-цели: два id в одной точке.
private struct Pad: View {
  let log: EventLog
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50)
      .onDrag(changed: { log.events.append("changed \($0.translation.x)") })
      .onTapGesture { log.events.append("tap") }
  }
}

/// Поток событий не с UIActor (P8): 500 событий вперемешку — тап, dragChanged, тап… Соседних dragChanged нет,
/// коалесцировать нечего — доходят все и по порядку, пока разборщик на UIActor работает параллельно с отправкой.
@Test @UIActor func alternatingEventsFromAnotherThreadArriveInOrder() async {
  let log = EventLog()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Pad(log: log))
  scene.commit()
  let tapID = scene.source.hitTest(SIMD2(5, 5), mask: .tap)!, dragID = scene.source.hitTest(SIMD2(5, 5), mask: .drag)!
  #expect(tapID != dragID)
  let count = 500
  await Task.detached {
    for k in 0..<count {
      scene.dispatch(k % 2 == 0 ? GestureEvent(kind: .tap, target: tapID, location: SIMD2(5, 5)) : drag(.dragChanged, dragID, Float(k)))
    }
  }.value
  await settle(log, count: count)
  #expect(log.events == (0..<count).map { $0 % 2 == 0 ? "tap" : "changed \(Float($0))" })
}
