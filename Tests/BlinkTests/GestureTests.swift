import Testing
@testable import Blink

/// Кнопка 40×40 в левом верхнем углу (tap) внутри области 100×100 (long press).
private struct Panel: View {
  @State fileprivate var taps = 0
  @State fileprivate var holds = 0
  var body: some View {
    VStack(alignment: .leading) {
      Rectangle(fill: taps == 0 ? .black : .white).frame(width: 40, height: 40)
        .onTapGesture { taps += 1 }
    }
    .frame(width: 100, height: 100, alignment: .topLeading)
    .onLongPressGesture { holds += 1 }
  }
}

@Test @UIActor func tapAndLongPressReachTheirHandlers() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Panel())
  scene.commit()
  let tap = scene.source.hitTest(SIMD2(10, 10), mask: .tap)
  let hold = scene.source.hitTest(SIMD2(10, 10), mask: .longPress)
  #expect(tap != nil && hold != nil && tap != hold)
  #expect(scene.source.hitTest(SIMD2(70, 70), mask: .tap) == nil)
  #expect(scene.source.hitTest(SIMD2(70, 70), mask: .longPress) == hold)
  scene.handle(GestureEvent(kind: .tap, target: tap!, location: SIMD2(10, 10)))
  scene.handle(GestureEvent(kind: .longPress, target: hold!, location: SIMD2(70, 70)))
  let panel = (scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<Panel>).view
  #expect(panel.taps == 1 && panel.holds == 1)
  scene.commit()
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0))
  #expect(frame.rects.contains { $0.color0 == SIMD4(1, 1, 1, 1) })       // кнопка побелела
}

@Test @UIActor func eventForRemovedTargetIsDropped() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Panel())
  scene.commit()
  let tap = scene.source.hitTest(SIMD2(10, 10), mask: .tap)!
  #expect(scene.elements.gestures[tap] != nil)
  scene.setContent(Rectangle(fill: .black))
  scene.commit()
  #expect(scene.elements.gestures.isEmpty)
  scene.handle(GestureEvent(kind: .tap, target: tap, location: .zero))   // никого не зовёт и не падает
}

@UIActor private final class DragLog {
  var changed: [DragValue] = []
  var ended: [DragValue] = []
}

private struct Draggable: View {
  let log: DragLog
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50)
      .onDrag(changed: { log.changed.append($0) }, ended: { log.ended.append($0) })
  }
}

@Test @UIActor func dragEventsCarryTranslation() {
  let log = DragLog()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Draggable(log: log))
  scene.commit()
  let id = scene.source.hitTest(SIMD2(5, 5), mask: .drag)!
  #expect(scene.source.hitTest(SIMD2(5, 5), mask: .tap) == nil)
  scene.handle(GestureEvent(kind: .dragChanged, target: id, location: SIMD2(15, 5), translation: SIMD2(10, 0)))
  scene.handle(GestureEvent(kind: .dragEnded, target: id, location: SIMD2(25, 5), translation: SIMD2(20, 0)))
  #expect(log.changed == [DragValue(location: SIMD2(15, 5), translation: SIMD2(10, 0))])
  #expect(log.ended == [DragValue(location: SIMD2(25, 5), translation: SIMD2(20, 0))])
}

@Test @UIActor func dragCarriesPredictedTouch() {
  let log = DragLog()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Draggable(log: log))
  scene.commit()
  let id = scene.source.hitTest(SIMD2(5, 5), mask: .drag)!
  scene.handle(GestureEvent(kind: .dragChanged, target: id, location: SIMD2(15, 5), translation: SIMD2(10, 0),
                            predicted: SIMD2(19, 6)))
  #expect(log.changed.first?.predictedLocation == SIMD2(19, 6) && log.changed.first?.predictedTranslation == SIMD2(14, 1))
  #expect(GestureEvent(kind: .tap, target: 1, location: SIMD2(3, 4)).predicted == SIMD2(3, 4))   // без прогноза — точка
}

private struct PickList: View {
  @State fileprivate var picked = -1
  var body: some View {
    List(0..<1000, estimatedRowHeight: 20) { i in
      Rectangle(fill: picked == i ? .white : .black).frame(height: 20).onTapGesture { picked = i }
    }
  }
}

/// Смещение 405: точка y 10 на экране — content y 415 — строка 20.
@Test @UIActor func tapInScrolledListHitsTheRowUnderTheFinger() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(PickList())
  scene.commit()
  let s = scene.tree.children(of: scene.root)[0]
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 405))
  scene.commit()
  let target = scene.source.hitTest(SIMD2(50, 10), mask: .tap)!
  scene.handle(GestureEvent(kind: .tap, target: target, location: SIMD2(50, 10)))
  #expect((scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<PickList>).view.picked == 20)
}

@Test @UIActor func dispatchDeliversOnUIActor() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Panel())
  scene.commit()
  let tap = scene.source.hitTest(SIMD2(10, 10), mask: .tap)!
  scene.dispatch(GestureEvent(kind: .tap, target: tap, location: SIMD2(10, 10)))
  var taps = 0
  for _ in 0..<200 where taps == 0 {
    try? await Task.sleep(for: .milliseconds(5))
    taps = (scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<Panel>).view.taps
  }
  #expect(taps == 1)
}
