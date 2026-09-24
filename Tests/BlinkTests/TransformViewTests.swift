import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Цель жеста внутри масштаба: хит следует за образом. Корень — zstack в левом верхнем углу, плитка 20×20 в (0, 0),
/// масштаб от левого верхнего угла.
private struct Tile: View {
  var big: Bool
  var body: some View {
    Rectangle(fill: .white).frame(width: 20, height: 20)
      .onTapGesture {}
      .scaleEffect(big ? 2 : 1, anchor: .topLeading)
  }
}

@Test @UIActor func scaleEffectAnimatesAndHitTestFollowsTheImage() {
  let clock = Clock()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { clock.now }
  scene.setContent(Tile(big: false)); scene.commit()
  #expect(scene.source.snapshot.transforms.count == 1)             // тождество — преобразований нет
  #expect(scene.source.hitTest(SIMD2(25, 25), mask: .tap) == nil)
  withAnimation(.linear(duration: 1)) { scene.setContent(Tile(big: true)) }
  scene.commit()
  clock.now += 0.5; scene.commit()                                     // ×1.5: образ 0…30
  #expect(scene.source.hitTest(SIMD2(25, 25), mask: .tap) != nil)
  #expect(scene.source.hitTest(SIMD2(35, 35), mask: .tap) == nil)
  clock.now += 0.6; scene.commit()                                     // ×2: образ 0…40
  #expect(scene.source.hitTest(SIMD2(35, 35), mask: .tap) != nil)
  #expect(!scene.tree.isAnimating)
}

/// Внешний модификатор применяется последним: поворот ∘ масштаб. Квадрат 20×20 в (0, 0), ×(2, 1) вокруг центра
/// (10, 10) — 40×20; поворот на 90° вокруг того же центра — 20×40. Обратный порядок (сначала поворот квадрата, потом
/// масштаб) дал бы 40×20.
@Test @UIActor func chainedTransformModifiersCompose() throws {
  let scene = Scene(viewport: SIMD2(200, 200))
  scene.setContent(Rectangle(fill: .white).frame(width: 20, height: 20).scaleEffect(x: 2, y: 1).rotationEffect(.degrees(90)))
  scene.commit()
  let s = scene.source.snapshot
  let rect = try #require(s.ops.first { $0.kind == .rect })
  #expect(s.transforms.count == 3 && rect.transform == 2)
  var screen = ContiguousArray<Affine2D>(), shifts = ContiguousArray<SIMD2<Float>>()
  s.screenTransforms(deltas: [], into: &screen, shifts: &shifts)
  let b = screen[2].bounds(rect.frame)
  #expect(abs(b.width - 20) < 1e-3 && abs(b.height - 40) < 1e-3)
  #expect(abs(b.x + b.width / 2 - 10) < 1e-3 && abs(b.y + b.height / 2 - 10) < 1e-3)   // центр на месте
  #expect(abs(Angle.degrees(180).radians - .pi) < 1e-6 && UnitPoint.bottomTrailing == UnitPoint(x: 1, y: 1))
}
