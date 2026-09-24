import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Полоса шириной width; цвет — от tag (value анимации — только width).
private struct Bar: View {
  var width: Float
  var tag = 0
  var animation: Animation? = .linear(duration: 1)
  var body: some View {
    Rectangle(fill: tag == 0 ? .white : .black).frame(width: width, height: 10).animation(animation, value: width)
  }
}

private struct Reveal: View {
  var show: Bool
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 20, height: 20)
      if show { Rectangle(fill: .white).frame(width: 20, height: 20).transition(.opacity) }
    }
    .animation(.linear(duration: 1), value: show)
  }
}

@UIActor private func scene(_ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  return s
}

@UIActor private func rect(_ s: Scene) -> FrameSnapshot.Op? { s.source.snapshot.ops.first { $0.kind == .rect } }

@Test @UIActor func changedValueAnimatesItsSubtree() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Bar(width: 20)); s.commit()
  s.setContent(Bar(width: 40)); s.commit()                             // без withAnimation
  clock.now = 0.5; s.commit()
  #expect(rect(s)?.frame.size.x == 30)
  clock.now = 1.1; s.commit()
  #expect(rect(s)?.frame.size.x == 40)
}

@Test @UIActor func unchangedValueLeavesOtherChangesImmediate() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Bar(width: 20)); s.commit()
  s.setContent(Bar(width: 20, tag: 1)); s.commit()
  #expect(s.source.snapshot.paint.first?.fill == .black && !s.tree.isAnimating)
}

@Test @UIActor func nilAnimationDisablesAnOuterTransaction() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Bar(width: 20, animation: nil)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Bar(width: 40, animation: nil)) }
  s.commit()
  #expect(rect(s)?.frame.size.x == 40 && !s.tree.isAnimating)
}

@Test @UIActor func implicitAnimationDrivesTransitions() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Reveal(show: false)); s.commit()
  s.setContent(Reveal(show: true)); s.commit()
  clock.now = 0.5; s.commit()
  #expect(s.source.snapshot.ops.contains { $0.kind == .rect && $0.frame.origin.y == 20 && abs($0.opacity - 0.5) < 1e-4 })
}
