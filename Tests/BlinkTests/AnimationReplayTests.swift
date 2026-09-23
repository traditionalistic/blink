import Testing
@testable import Blink

/// Спек §2, §12: replay с анимациями — скрипт (время, setContent под withAnimation) → кадры → snapshot'ы;
/// два прогона с нуля дают одно и то же, а конец — ровно цели без анимации.
@UIActor private final class Clock { var now = 0.0 }

private struct Row: View, Equatable {
  let i: Int
  let step: Int
  var body: some View {
    let on = (i + step) % 2 == 0
    return Rectangle(fill: on ? .white : .black, radius: on ? 8 : 0)
      .frame(width: on ? 100 : 60, height: 20)
      .offset(x: on ? 10 : 0)
  }
}

private struct Rows: View {
  let step: Int
  var body: some View { VStack(spacing: 4) { ForEach(0..<6) { Row(i: $0, step: step) } } }
}

private struct AnimReplay: Equatable {
  var ops: [[FrameSnapshot.Op]] = []
  var animating: [Bool] = []
}

@UIActor private func ops(_ scene: Scene) -> [FrameSnapshot.Op] {
  var snap = FrameSnapshot()
  SnapshotBuilder.build(scene.tree, root: scene.root, viewport: scene.viewport, into: &snap)
  return Array(snap.ops)
}

/// Шаг 1 — пружиной в t = 0.1, шаг 2 (обратно к шагу 0) — easeInOut 0.3 с в t = 0.25, перенаправляя идущую пружину.
@UIActor private func replay() -> AnimReplay {
  let clock = Clock()
  let scene = Scene(viewport: SIMD2(200, 200))
  scene.clock = { clock.now }
  scene.setContent(Rows(step: 0))
  scene.commit()
  let script: [(t: Double, step: Int?, animation: Animation?)] = [
    (0.1, 1, .spring(response: 0.3, dampingFraction: 0.6)), (0.15, nil, nil), (0.2, nil, nil),
    (0.25, 2, .easeInOut(duration: 0.3)), (0.3, nil, nil), (0.4, nil, nil), (0.6, nil, nil), (5, nil, nil),
  ]
  var out = AnimReplay()
  for s in script {
    clock.now = s.t
    if let step = s.step { withAnimation(s.animation) { scene.setContent(Rows(step: step)) } }
    scene.commit()
    out.ops.append(ops(scene))
    out.animating.append(scene.tree.isAnimating)
  }
  return out
}

@Test @UIActor func animationReplayIsDeterministic() {
  let a = replay(), b = replay()
  #expect(a == b)
  #expect(a.ops[1] != a.ops[0] && a.ops[2] != a.ops[1] && a.ops[5] != a.ops[4])     // между кадрами значения едут
  #expect(a.animating[0...5].allSatisfy { $0 } && !a.animating[6] && !a.animating[7])
  let still = Scene(viewport: SIMD2(200, 200))
  still.setContent(Rows(step: 2))
  still.commit()
  #expect(a.ops[7] == ops(still))                                                   // конец — ровно цели
}
