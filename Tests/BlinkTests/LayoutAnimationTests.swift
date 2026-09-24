import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Столбец полос 20×20 по id.
private struct Rows: View {
  var items: [Int]
  var body: some View {
    VStack(spacing: 0) { ForEach(items, id: \.self) { _ in Rectangle(fill: .white).frame(width: 20, height: 20) } }
  }
}

@UIActor private func scene(_ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  return s
}

/// y нарисованных полос (frame + смещение) по порядку.
@UIActor private func drawn(_ s: Scene) -> [Float] {
  s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame.origin.y).sorted()
}

@Test @UIActor func removalSlidesTheRestIntoPlace() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1, 2])) }
  s.commit()
  #expect(drawn(s) == [20, 40])                                         // остались, где были
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [10, 30])
  clock.now = 1.1; s.commit()
  #expect(drawn(s) == [0, 20] && !s.tree.isAnimating)
}

@Test @UIActor func insertionPushesSiblingsSmoothly() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [0, 1, 2])) }
  s.commit()
  #expect(drawn(s) == [0, 0, 20])                                       // новая сразу на месте, соседи — ещё на старых
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [0, 10, 30])
}

@Test @UIActor func reorderSwapsSmoothly() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1, 0])) }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [10, 10])                                         // встречаются посередине
}

@Test @UIActor func withoutAnimationNothingSlides() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1, 2])); s.commit()
  s.setContent(Rows(items: [1, 2])); s.commit()
  #expect(drawn(s) == [0, 20] && !s.tree.isAnimating && !s.tree.hasLayoutAnimations)
}
