import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Полоса 20×20 сверху и под ней — вторая (цель тапа) с переходом, пока show.
private struct Pair: View {
  var show: Bool
  var transition: AnyTransition = .opacity
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 20, height: 20)
      if show { Rectangle(fill: .white).frame(width: 20, height: 20).onTapGesture {}.transition(transition) }
    }
  }
}

@UIActor private func scene(_ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  return s
}

/// Нижняя полоса в snapshot'е: op rect'а с origin.y 20 (смещение и opacity уже учтены).
@UIActor private func lower(_ s: Scene) -> FrameSnapshot.Op? {
  s.source.snapshot.ops.first { $0.kind == .rect && $0.frame.origin.y == 20 }
}

@Test @UIActor func insertionAnimatesFromTheActiveState() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true)) }
  s.commit()
  #expect(lower(s) == nil)                                              // opacity 0 — не рисуется
  clock.now = 0.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  clock.now = 1.1; s.commit()
  #expect(lower(s)?.opacity == 1 && !s.tree.isAnimating)
}

@Test @UIActor func removalLeavesAGhostThatFadesWithoutTargets() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: true)); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: false)) }
  s.commit()
  #expect(s.tree.count == nodes && s.tree.nodes.contains { $0.flags.contains(.ghost) })   // элемента нет, нода осталась
  clock.now = 0.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  #expect(!s.source.snapshot.ops.contains { $0.kind == .hit })          // призрак не цель
  clock.now = 1.1; s.commit()
  #expect(lower(s) == nil && s.tree.count == nodes - 4 && !s.tree.isAnimating)   // обёртка, жест, frame, rect
}

@Test @UIActor func withoutAnimationTransitionsDoNothing() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false)); s.commit()
  let nodes = s.tree.count
  s.setContent(Pair(show: true)); s.commit()
  #expect(lower(s)?.opacity == 1)
  s.setContent(Pair(show: false)); s.commit()
  #expect(s.tree.count == nodes && lower(s) == nil)
}

/// .move(edge: .leading): при вставке — на свою ширину (20) левее, к тождеству. Screen-преобразование берём из snapshot'а.
@Test @UIActor func moveEdgeUsesTheNodesOwnSize() throws {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false, transition: .move(edge: .leading))); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true, transition: .move(edge: .leading))) }
  s.commit()
  clock.now = 0.5; s.commit()
  let snap = s.source.snapshot
  let op = try #require(snap.ops.first { $0.kind == .rect && $0.transform != 0 })
  var screen = ContiguousArray<Affine2D>(), shifts = ContiguousArray<SIMD2<Float>>()
  snap.screenTransforms(deltas: [], into: &screen, shifts: &shifts)
  #expect(screen[Int(op.transform)].bounds(op.frame) == Rect(x: -10, y: 20, width: 20, height: 20))
}

@Test func transitionCombinatorsComposeStates() {
  let t = AnyTransition.move(edge: .top).combined(with: .opacity)
  #expect(t.insertion == TransitionState(opacity: 0, shift: SIMD2(0, -1)) && t.removal == t.insertion)
  let a = AnyTransition.asymmetric(insertion: .opacity, removal: .scale(scale: 0.5, anchor: .top))
  #expect(a.insertion == TransitionState(opacity: 0))
  #expect(a.removal == TransitionState(scale: SIMD2(0.5, 0.5), anchor: SIMD2(0.5, 0)))
  #expect(AnyTransition.slide.insertion.shift == SIMD2(-1, 0) && AnyTransition.slide.removal.shift == SIMD2(1, 0))
  #expect(AnyTransition.identity.insertion.isIdentity && !AnyTransition.scale.removal.isIdentity)
}

/// Быстро убрать и вернуть: призрак доигрывает, новая нода встаёт на место живых — рядом с ним.
@Test @UIActor func reinsertionDuringRemovalPlacesTheNewNodeAmongLiveOnes() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: true)); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: false)) }
  s.commit()
  clock.now = 0.2
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true)) }
  s.commit()
  #expect(s.tree.count == nodes + 4)                                    // призрак + новая
  clock.now = 3; s.commit()
  #expect(s.tree.count == nodes && lower(s)?.opacity == 1)
}
