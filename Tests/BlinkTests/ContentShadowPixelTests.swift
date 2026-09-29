import Testing
@testable import Blink

// Тень по альфе содержимого (Task 10 плана 21): `.contentShadow` — слой эффекта, под содержимым — его размытая копия.

@UIActor private func snapshot(_ v: some View, viewport: SIMD2<Float> = SIMD2(100, 100)) -> FrameSnapshot {
  let s = Scene(viewport: viewport)
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

/// Белый фон 120×120, красный круг 40 pt в (40, 40) с тенью по альфе: чёрная 0.8, σ 2, сдвиг (12, 12).
private struct Shadowed: View {
  var body: some View {
    ZStack(alignment: .topLeading) {
      Rectangle(fill: .white).frame(width: 120, height: 120)
      Circle().fill(RGBA(r: 1, g: 0, b: 0)).frame(width: 40, height: 40)
        .contentShadow(color: RGBA(r: 0, g: 0, b: 0, a: 0.8), radius: 2, x: 12, y: 12)
        .offset(x: 40, y: 40)
    }
    .frame(width: 120, height: 120, alignment: .topLeading)
  }
}

@Test @UIActor func contentShadowIsAnEffectLayerWithABlurredShiftedCopy() {
  let snap = snapshot(Circle().fill(.white).frame(width: 40, height: 40)
    .contentShadow(color: RGBA(r: 1, g: 0, b: 0, a: 0.5), radius: 4, x: 3, y: -5))
  #expect(snap.ops.map(\.kind) == [.pushGroup, .rect, .popGroup])
  let e = snap.effects[Int(snap.ops[0].paint)]
  // Цвет — premultiplied в параметрах (анимируются), запас — 3σ + |сдвиг|: тень целиком в слое.
  #expect(snap.effectFunctions.map(\.name) == ["blink_content_shadow"] && e.parameters == SIMD4(0.5, 0, 0, 0.5))
  #expect(e.blur == 4 && e.offset == SIMD2(3, -5) && e.inset == SIMD2(15, 17))
  var list = DisplayList()
  DisplayListBuilder.build(snap, scale: 2, into: &list)
  #expect(list.layers[1].blur == 4 && list.layers[1].offset == SIMD2(3, -5) && list.layers[1].effect == 1)
  var frame = FrameBatches()
  BatchBuilder.build(list, into: &frame)
  #expect(frame.steps.last == .init(kind: .draw, index: 0) && frame.steps.contains(.init(kind: .blur, index: 1)))
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func contentShadowFollowsTheCircleNotItsFrame() throws {
  let snap = snapshot(Shadowed(), viewport: SIMD2(120, 120))
  let p = try PixelHarness.render(size: (240, 240), scale: 2) { DisplayListBuilder.build(snap, scale: 2, into: &$0) }
  #expect(near(p[120, 120], 255, 0, 0))   // сам круг — поверх тени
  // Под сдвинутым кругом (центр (72, 72) pt), вне самого круга (центр (60, 60), r 20) — тень: белый × (1 − 0.8).
  #expect(near(p[160, 160], 51, 51, 51, tol: 6) && near(p[150, 170], 51, 51, 51, tol: 6))
  // Углы рамки сдвинутого круга (52…92 pt) и рамки самого круга (40…80 pt) вне обоих кругов — фон: тень по альфе, не по рамке.
  #expect(near(p[182, 182], 255, 255, 255) && near(p[182, 106], 255, 255, 255) && near(p[106, 182], 255, 255, 255))
  #expect(near(p[82, 82], 255, 255, 255) && near(p[158, 82], 255, 255, 255) && near(p[82, 158], 255, 255, 255))
}
