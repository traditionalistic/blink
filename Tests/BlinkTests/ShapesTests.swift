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

/// `.stroke` — по центру контура (M6 ревью Task 2): op раздут на lineWidth/2, ненулевые радиусы тоже, острые углы
/// остаются острыми; `.strokeBorder` — рамка ноды и радиусы как есть. hit-op — по рамке ноды в обоих случаях.
@Test @UIActor func strokeCentersOnTheOutlineAndStrokeBorderStaysInside() {
  let green = RGBA(r: 0, g: 1, b: 0)
  let centered = snapshot(RoundedRectangle(cornerRadius: 8).stroke(green, lineWidth: 3).frame(width: 40, height: 40))
  let op = centered.ops.first { $0.kind == .rect }!
  #expect(op.frame == Rect(x: -1.5, y: -1.5, width: 43, height: 43))
  #expect(centered.paint[Int(op.paint)].radii == SIMD4(repeating: 9.5) && centered.paint[Int(op.paint)].centeredStroke)
  let sharp = snapshot(RoundedRectangle(cornerRadius: 0).stroke(green, lineWidth: 4).frame(width: 40, height: 40))
  #expect(firstPaint(sharp).radii == .zero)   // miter, как у SwiftUI: острый угол смещённого контура остаётся острым
  let inside = snapshot(RoundedRectangle(cornerRadius: 8).strokeBorder(green, lineWidth: 3).frame(width: 40, height: 40))
  let iop = inside.ops.first { $0.kind == .rect }!
  #expect(iop.frame == Rect(x: 0, y: 0, width: 40, height: 40) && inside.paint[Int(iop.paint)].radii == SIMD4(repeating: 8))
  #expect(!inside.paint[Int(iop.paint)].centeredStroke)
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

// MARK: - .shadow слито в обёртку заливки под ней (round 1 ревью, Ruling 1 плана 17).

/// Карточка 40×40 с фоном `.background(_:cornerRadius: 15)` и тенью НА НЕЙ ЖЕ (не на своей обёртке): у корня, без
/// смещения — (0, 0)–(40, 40), как и у `ShadowCard` выше.
private struct RoundedShadowCard: View {
  var body: some View {
    Rectangle(fill: .clear).frame(width: 40, height: 40)
      .background(RGBA(r: 0, g: 0, b: 1), cornerRadius: 15)
      .shadow(color: RGBA(r: 0, g: 0, b: 0, a: 0.9), radius: 3)
  }
}

@Test @UIActor func shadowMergesIntoTheBackgroundWrapperBeneathIt() {
  let snap = snapshot(Rectangle(fill: .clear).frame(width: 40, height: 40)
    .background(RGBA(r: 0, g: 0, b: 1), cornerRadius: 15)
    .shadow(color: RGBA(r: 0, g: 0, b: 0, a: 0.9), radius: 3, x: 1, y: 2))
  let rectOps = snap.ops.filter { $0.kind == .rect }
  #expect(rectOps.count == 1)   // заливка и тень слиты в одну ноду, не в две отдельные обёртки
  let p = snap.paint[Int(rectOps[0].paint)]
  #expect(p.radii == SIMD4(repeating: 15) && p.fill == RGBA(r: 0, g: 0, b: 1))   // фон — как было
  #expect(p.shadowBlur == 3 && p.shadowOffset == SIMD2(1, 2) && p.shadowColor == RGBA(r: 0, g: 0, b: 0, a: 0.9))
}

@Test @UIActor func shadowMergedIntoARoundedBackgroundIsRoundedNotRectangular() throws {
  let snap = snapshot(RoundedShadowCard())
  let p = try PixelHarness.render(size: (100, 100), clear: .white) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(near(p[20, 20], 0, 0, 255))     // внутри карточки — заливка
  // Угол СНАРУЖИ скругления (r 15): d ≈ 4.8 от центра формы — вне и заливки, и тени (blur 3 не долетает).
  // Прямоугольная тень (баг до фикса) залила бы этот угол — d там был бы отрицательным (внутри).
  #expect(near(p[1, 1], 255, 255, 255))
  // Прямой край (не угол), 1pt за границей — тень видна: слияние не «съело» её вовсе, просто скруглило.
  #expect(p[20, 41].r < 230 && p[20, 41].g < 230 && p[20, 41].b < 230)
}

@Test @UIActor func groupWrapperDoesNotMergeShadowIntoItself() {
  // .compositingGroup() ставит флаг на СВОЁ обёртке между .background и .shadow — тень не должна слиться в неё
  // (её rect рисуется бы внутри pushGroup/popGroup) и не должна слиться в .background в обход группы.
  let snap = snapshot(Rectangle(fill: .clear).frame(width: 40, height: 40)
    .background(RGBA(r: 0, g: 0, b: 1), cornerRadius: 12)
    .compositingGroup()
    .shadow(color: RGBA(r: 0, g: 0, b: 0, a: 0.5), radius: 4))
  let shadowPaint = snap.paint.first { $0.hasShadow }!
  #expect(shadowPaint.radii == .zero)   // своя (прямоугольная) обёртка — не подхватила radii 12 фона
  let fillPaint = snap.paint.first { $0.fill == RGBA(r: 0, g: 0, b: 1) }!
  #expect(fillPaint.radii == SIMD4(repeating: 12) && !fillPaint.hasShadow)   // фон — как был, тень туда не слилась
}

// MARK: - .shadow на фигуре-листе — в её paint, по её форме (Task 2 плана 17).

@Test @UIActor func shapeShadowLandsOnTheLeafAndFollowsTheCircle() throws {
  let snap = snapshot(Circle().fill(RGBA(r: 0, g: 0, b: 1)).shadow(color: RGBA(r: 0, g: 0, b: 0, a: 0.9), radius: 3)
    .frame(width: 40, height: 60))
  let rectOps = snap.ops.filter { $0.kind == .rect }
  #expect(rectOps.count == 1)   // тень и заливка — один лист, без обёртки
  #expect(snap.paint[Int(rectOps[0].paint)].isCircle && snap.paint[Int(rectOps[0].paint)].hasShadow)
  let p = try PixelHarness.render(size: (40, 60), clear: .white) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(near(p[20, 30], 0, 0, 255))        // центр круга — заливка
  // Круг диаметра 40 с центром (20, 30). Угол его квадрата (1, 11): d ≈ 6.2 — вне тени (blur 3). Над кругом (20, 5):
  // d = 4.5 — тоже. Прямоугольная тень обёртки 40×60 залила бы обе точки.
  #expect(near(p[1, 11], 255, 255, 255) && near(p[20, 5], 255, 255, 255))
  // Сразу под кругом (20, 51): d = 1.5 — тень 0.9 · (1 − smoothstep(−3, 3, 1.5)) ≈ 0.14, белый → ≈ 219.
  #expect(p[20, 51].r < 235 && p[20, 51].g < 235 && p[20, 51].b < 235)
}

// MARK: - Внутренняя кромка обводки без тёмной каймы (I2 ревью Task 2 плана 17).

@Test @UIActor func strokeInnerEdgeBlendsToTheBackgroundWithoutADarkFringe() throws {
  let snap = snapshot(Circle().strokeBorder(RGBA(r: 1, g: 0, b: 0), lineWidth: 4).frame(width: 40, height: 40))
  let p = try PixelHarness.render(size: (40, 40), clear: .white) { DisplayListBuilder.build(snap, into: &$0) }
  // (33, 28): p = (13.5, 8.5), ρ ≈ 15.95 — внутренняя кромка, доля рамки 1 − 0.547. Красный поверх белого:
  // (255, 139, 139). В straight alpha rgb тянулся к чёрному прозрачной заливки и затем ещё раз умножался — было 192.
  #expect(near(p[33, 28], 255, 139, 139, tol: 3))
}
