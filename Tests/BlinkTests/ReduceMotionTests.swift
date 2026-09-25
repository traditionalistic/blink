import Testing
@testable import Blink

@UIActor private final class Clock { var now = 0.0 }

/// Карточки 20 × 20 столбцом; приходят и уходят с края и масштабом.
private struct Cards: View {
  var ids: [Int]
  var body: some View {
    VStack(spacing: 0) {
      ForEach(ids, id: \.self) { _ in
        Rectangle(fill: .white).frame(width: 20, height: 20).transition(.move(edge: .leading).combined(with: .scale))
      }
    }
    .frame(width: 100, height: 100)
  }
}

@UIActor private func stack(_ s: Scene) -> Int32 { s.tree.children(of: s.tree.children(of: s.root)[0])[0] }

@UIActor private func scene(reduceMotion: Bool, _ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.updateEnvironment { $0.accessibilityReduceMotion = reduceMotion }
  return s
}

@Test @UIActor func reduceMotionTurnsMovementIntoDissolve() {
  let clock = Clock()
  let s = scene(reduceMotion: true, clock)
  s.setContent(Cards(ids: [0])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Cards(ids: [0, 1])) }
  s.commit()
  let inserted = Int(s.tree.children(of: stack(s))[1])
  #expect(s.tree.paint[inserted].opacity == 0)                                    // движение стало растворением
  #expect(s.tree.transforms[inserted].translation == .zero && s.tree.transforms[inserted].scale == SIMD2(1, 1))
  clock.now = 0.5; s.commit()
  #expect(abs(s.tree.paint[inserted].opacity - 0.5) < 1e-4)
}

@Test @UIActor func reduceMotionSkipsLayoutAnimation() {
  for reduce in [false, true] {
    let clock = Clock()
    let s = scene(reduceMotion: reduce, clock)
    s.setContent(Cards(ids: [0, 1, 2])); s.commit()
    withAnimation(.linear(duration: 1)) { s.setContent(Cards(ids: [1, 2])) }   // первая уходит
    s.commit()
    let kids = s.tree.children(of: stack(s))                                     // [1, 2, призрак 0]: ForEach ставит живых до удаления
    #expect(s.tree.nodes[Int(kids[2])].flags.contains(.ghost) && s.tree.frames[Int(kids[0])].origin.y == 0)
    // Без Reduce Motion вторая едет со старого места (FLIP), с ним — стоит на новом сразу.
    #expect(s.tree.offsets[Int(kids[0])] == (reduce ? .zero : SIMD2(0, 20)))
    clock.now = 0.5; s.commit()
    let scale = s.tree.transforms[Int(kids[2])].scale                          // уход стартует от тождества
    #expect(reduce ? scale == SIMD2(1, 1) : scale.x < 1)                       // под Reduce Motion призрак только гаснет
  }
}

/// Чистая перестановка — без вставок и удалений FLIP записывает только place(): его гейт Reduce Motion.
@Test @UIActor func reduceMotionSkipsFlipOnReorder() {
  for reduce in [false, true] {
    let clock = Clock()
    let s = scene(reduceMotion: reduce, clock)
    s.setContent(Cards(ids: [0, 1, 2])); s.commit()
    withAnimation(.linear(duration: 1)) { s.setContent(Cards(ids: [2, 0, 1])) }
    s.commit()
    let offsets = s.tree.children(of: stack(s)).map { s.tree.offsets[Int($0)] }   // [2, 0, 1] на t = 0
    // Без Reduce Motion третья едет наверх со старого места (y 40 → 0), с ним — все стоят на новых местах сразу.
    #expect(reduce ? offsets.allSatisfy { $0 == .zero } : offsets[0] == SIMD2(0, 40))
  }
}
