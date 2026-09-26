import Testing
@testable import Blink

@UIActor private final class Log { var names: [String] = [] }

@UIActor private func fire(_ s: Scene, _ kind: GestureEvent.Kind, at p: SIMD2<Float>) {
  if let id = s.source.hitTest(p, mask: kind.mask) { s.handle(GestureEvent(kind: kind, target: id, location: p)) }
}

@UIActor private func scene(_ v: some View) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100)); s.setContent(v); s.commit(); return s
}

@Test @UIActor func aTargetAboveBlocksTargetsBelowItForOtherGestures() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onDrag { _ in log.names.append("card") }
    Rectangle(fill: .black).frame(width: 40, height: 40).onTapGesture { log.names.append("badge") }
  })
  fire(s, .dragChanged, at: SIMD2(50, 50))        // под значком — драг не проходит к карточке
  fire(s, .dragChanged, at: SIMD2(5, 5))          // мимо значка — карточка
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["card", "badge"])
}

@Test @UIActor func anAncestorTakesTheGestureItsChildDoesNotHandle() {
  let log = Log()
  let s = scene(Rectangle(fill: .white).onTapGesture { log.names.append("button") }.padding(10)
    .onDrag { _ in log.names.append("row") })
  fire(s, .dragChanged, at: SIMD2(50, 50))
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["row", "button"])
}

@Test @UIActor func contentShapeBlocksWithoutGestures() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onTapGesture { log.names.append("below") }
    Rectangle(fill: .clear).frame(width: 40, height: 40).contentShape()
  })
  fire(s, .tap, at: SIMD2(50, 50))
  fire(s, .tap, at: SIMD2(5, 5))
  #expect(log.names == ["below"])
}

@Test @UIActor func allowsHitTestingFalseLetsTouchesThrough() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onTapGesture { log.names.append("below") }
    Rectangle(fill: .black).onTapGesture { log.names.append("above") }.allowsHitTesting(false)
  })
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["below"])
  #expect(s.source.snapshot.hits.count == 1)                     // у выключенного поддерева hit-op'а нет
}

@Test @UIActor func disabledScrollIsNotInteractive() {
  let s = scene(ScrollView { Rectangle(fill: .white).frame(height: 500) }.allowsHitTesting(false))
  #expect(s.source.snapshot.scrolls.first?.interactive == false)
}

@Test @UIActor func hitTargetEndCoversTheSubtree() {
  let s = scene(Rectangle(fill: .white).onTapGesture {}.padding(10).onDrag { _ in })
  let ops = s.source.snapshot.ops
  let hits = ops.indices.filter { ops[$0].kind == .hit }
  #expect(hits.count == 2)
  let outer = s.source.snapshot.hits[Int(ops[hits[0]].paint)]
  #expect(outer.end > Int32(hits[1]) && outer.end <= Int32(ops.count))
}

/// Зеркало островов на main не дёргается от order (он сдвигается при прокрутке соседнего List), но видит interactive.
@Test func islandMirrorIgnoresOrderButNotInteractive() {
  let a = FrameSnapshot.IslandItem(id: 1, container: -1, origin: .zero, size: SIMD2(10, 10), opacity: 1, order: 3,
                                   interactive: true)
  var b = a
  b.order = 7
  #expect(FrameSnapshot.IslandItem.sameMirror([a], [b]))
  b.interactive = false
  #expect(!FrameSnapshot.IslandItem.sameMirror([a], [b]))
}
