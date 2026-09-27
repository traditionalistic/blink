import Testing
@testable import Blink

@UIActor private func snapshot(_ v: some View) -> FrameSnapshot {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

/// Первый `.rect`-op снимка (обёртка/лист рисуются раньше своих детей — painter's order).
private func firstPaint(_ snap: FrameSnapshot) -> PaintProps {
  snap.paint[Int(snap.ops.first { $0.kind == .rect }!.paint)]
}

// MARK: - .shadow/.border — своя обёртка `_GroupModifier` с paint (решение 1 плана 17).

private struct ShadowCard: View {
  var body: some View {
    Rectangle(fill: RGBA(r: 0, g: 0, b: 1)).frame(width: 40, height: 40)
      .shadow(color: RGBA(r: 0, g: 0, b: 0, a: 0.9), radius: 6, x: 1, y: 2)
  }
}

@Test @UIActor func shadowModifierSetsShadowFieldsOnItsOwnWrapper() {
  let p = firstPaint(snapshot(ShadowCard()))
  #expect(p.shadowBlur == 6 && p.shadowOffset == SIMD2(1, 2) && p.shadowColor == RGBA(r: 0, g: 0, b: 0, a: 0.9))
  #expect(p.hasShadow && !p.hasFill)   // своя обёртка без заливки — только тень
}

private struct BorderCard: View {
  var body: some View {
    Rectangle(fill: RGBA(r: 1, g: 1, b: 1)).frame(width: 40, height: 40)
      .border(RGBA(r: 1, g: 0, b: 0), width: 3, cornerRadius: 6)
  }
}

@Test @UIActor func borderModifierSetsBorderFieldsAndRadiusOnItsOwnWrapper() {
  let p = firstPaint(snapshot(BorderCard()))
  #expect(p.borderWidth == 3 && p.borderColor == RGBA(r: 1, g: 0, b: 0) && p.radii == SIMD4(repeating: 6))
  #expect(p.hasFill)   // прозрачная заливка + непрозрачная рамка — всё равно видима (isVisible)
}

// MARK: - LinearGradient — fill2 + gradientAxis (решение 1 плана 17).

private let gradientColors = [RGBA(r: 1, g: 0, b: 0), RGBA(r: 0, g: 0, b: 1)]

@Test @UIActor func backgroundGradientSetsFill2AndGradientAxis() {
  let horizontal = firstPaint(snapshot(Rectangle(fill: .clear).frame(width: 40, height: 40)
    .background(LinearGradient(colors: gradientColors, axis: .horizontal))))
  #expect(horizontal.fill == gradientColors[0] && horizontal.fill2 == gradientColors[1] && horizontal.gradientAxis == 1)

  let vertical = firstPaint(snapshot(Rectangle(fill: .clear).frame(width: 40, height: 40)
    .background(LinearGradient(colors: gradientColors, axis: .vertical), cornerRadius: 8)))
  #expect(vertical.gradientAxis == 2 && vertical.radii == SIMD4(repeating: 8))
}

@Test @UIActor func shapeFillAcceptsGradientToo() {
  let p = firstPaint(snapshot(RoundedRectangle(cornerRadius: 4).fill(LinearGradient(colors: gradientColors, axis: .horizontal))
    .frame(width: 40, height: 40)))
  #expect(p.fill == gradientColors[0] && p.fill2 == gradientColors[1] && p.gradientAxis == 1)
}

// MARK: - Circle/Capsule/RoundedRectangle — fill/stroke на листе (решение 1 плана 17).

@Test @UIActor func circleFillGetsPillRadiiInATallerFrame() {
  let p = firstPaint(snapshot(Circle().fill(RGBA(r: 1, g: 0, b: 0)).frame(width: 40, height: 60)))
  #expect(p.radii.x >= 20 && p.radii.y >= 20 && p.radii.z >= 20 && p.radii.w >= 20)
  #expect(p.fill == RGBA(r: 1, g: 0, b: 0) && p.isCircle)
}

@Test @UIActor func strokeLeavesFillTransparentAndSetsBorderWidth() {
  let p = firstPaint(snapshot(RoundedRectangle(cornerRadius: 8).stroke(RGBA(r: 0, g: 1, b: 0), lineWidth: 3)
    .frame(width: 40, height: 40)))
  #expect(p.fill.a == 0 && p.borderWidth == 3 && p.borderColor == RGBA(r: 0, g: 1, b: 0))
  #expect(p.hasFill)   // рамка непрозрачна — видима без заливки
}

@Test @UIActor func capsuleAndRoundedRectangleDoNotSquareTheirFrame() {
  #expect(!firstPaint(snapshot(Capsule().fill(.white).frame(width: 40, height: 60))).isCircle)
  #expect(!firstPaint(snapshot(RoundedRectangle(cornerRadius: 4).fill(.white).frame(width: 40, height: 60))).isCircle)
}

// MARK: - Пиксели (только на Mac: симулятор без bindless — Renderer здесь квадов не рисует, но rect не завязан на TextureTable).

@Test @UIActor func circleRendersATrueCircleCenteredInATallerFrame() throws {
  let snap = snapshot(Circle().fill(RGBA(r: 1, g: 0, b: 0)).frame(width: 40, height: 60))
  let p = try PixelHarness.render(size: (40, 60)) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(near(p[20, 30], 255, 0, 0))     // центр круга — заливка
  #expect(near(p[20, 55], 0, 0, 0))       // ниже круга (диаметр 40, высота ноды 60) — фон, не капсула
  #expect(near(p[20, 5], 0, 0, 0))        // выше круга — фон
  #expect(near(p[2, 2], 0, 0, 0))         // дальний угол — фон
}

@Test @UIActor func shadowBlursBehindTheCardOnAWhiteCanvas() throws {
  let snap = snapshot(ShadowCard())   // 40×40 синяя карточка со смещением тени (1, 2), радиус 6, у корня — (0, 0)
  let p = try PixelHarness.render(size: (100, 100), clear: .white) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(near(p[20, 20], 0, 0, 255))      // внутри карточки — непрозрачный синий
  #expect(p[41, 20].r < 245 && p[41, 20].g < 245 && p[41, 20].b < 245)   // сразу за правым краем — тень, не белый фон
  #expect(near(p[95, 95], 255, 255, 255))  // далеко от карточки и тени — чистый белый фон
}
