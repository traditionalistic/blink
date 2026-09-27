import Testing
@testable import Blink

// Дуга (trim) и угловой градиент обводки (решение 2 плана 17). Пиксели — rect-инстансы, без TextureTable.

@UIActor private func snapshot(_ v: some View) -> FrameSnapshot {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

@UIActor private final class Clock { var now = 0.0 }

/// Кольцо side×side у корня (по умолчанию 40): `strokeBorder` 4 (внутрь) — внешний радиус 20, внутренний 16, центр
/// (20, 20); обводка по центру — отдельные тесты в конце файла. Путь
/// snapshot → DisplayListBuilder → шейдер целиком. Доли — от 3 часов по часовой, как у SwiftUI. Середины четвертей
/// кольца (ρ ≈ 17.7): правая нижняя (32, 32) — доля 0.125, левая нижняя (7, 32) — 0.375, левая верхняя (7, 7) — 0.625,
/// правая верхняя (32, 7) — 0.875.
@UIActor private func ring(_ shape: Circle, side: Int = 40) throws -> Pixels {
  let snap = snapshot(shape.frame(width: Float(side), height: Float(side)))
  return try PixelHarness.render(size: (side, side)) { DisplayListBuilder.build(snap, into: &$0) }
}

private let white = RGBA(r: 1, g: 1, b: 1)
private let redToBlue = AngularGradient(colors: [RGBA(r: 1, g: 0, b: 0), RGBA(r: 0, g: 0, b: 1)])

@Test @UIActor func arcToAQuarterPaintsOnlyTheLowerRightQuadrantOfTheRing() throws {
  let p = try ring(Circle().trim(from: 0, to: 0.25).strokeBorder(white, lineWidth: 4))
  #expect(near(p[32, 32], 255, 255, 255))
  #expect(near(p[32, 7], 0, 0, 0) && near(p[7, 32], 0, 0, 0) && near(p[7, 7], 0, 0, 0))
  // Плоские концы по лучам 3 и 6 часов, AA 1 px: центр пикселя в 0.5 px по нужную сторону луча — целиком внутри/вне.
  #expect(near(p[37, 20], 255, 255, 255) && near(p[37, 19], 0, 0, 0))   // луч 3 часов — y = 20
  #expect(near(p[20, 37], 255, 255, 255) && near(p[19, 37], 0, 0, 0))   // луч 6 часов — x = 20
  #expect(near(p[20, 20], 0, 0, 0))                                     // дырка кольца
}

/// Путь демо (решение 2 плана 17): кольцо от 12 часов — дуга от 3 часов, повёрнутая на −90°, как в SwiftUI.
@Test @UIActor func ringRotatedMinus90StartsAtTwelve() throws {
  let snap = snapshot(Circle().trim(from: 0, to: 0.25).strokeBorder(white, lineWidth: 4).frame(width: 40, height: 40)
    .rotationEffect(.degrees(-90)))
  let p = try PixelHarness.render(size: (40, 40)) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(near(p[32, 7], 255, 255, 255))
  #expect(near(p[32, 32], 0, 0, 0) && near(p[7, 32], 0, 0, 0) && near(p[7, 7], 0, 0, 0))
}

/// Дуга или зазор уже пикселя (I1 ревью Task 2): без полуплоскости биссектрисы прямые концов почти совпадают, и напротив
/// дуги AA-рампа давала «призрак» до 0.5. Кольцо 41×41: центр (20.5, 20.5), точка напротив 3 часов — (2, 20), ρ = 18.
@Test @UIActor func subPixelArcOrGapLeavesNoGhostOnTheOppositeSide() throws {
  let tiny = try ring(Circle().trim(from: 0, to: 0.001).strokeBorder(white, lineWidth: 4), side: 41)
  #expect(near(tiny[2, 20], 0, 0, 0))            // было 99/255
  let nearlyFull = try ring(Circle().trim(from: 0, to: 0.9999).strokeBorder(white, lineWidth: 4), side: 41)
  #expect(near(nearlyFull[2, 20], 255, 255, 255))   // было 130/255
}

@Test @UIActor func fullTrimIsAWholeRingAndThreeQuartersSkipTheLastQuadrant() throws {
  let full = try ring(Circle().trim(from: 0, to: 1).strokeBorder(white, lineWidth: 4))
  #expect(near(full[32, 7], 255, 255, 255) && near(full[32, 32], 255, 255, 255))
  #expect(near(full[7, 32], 255, 255, 255) && near(full[7, 7], 255, 255, 255))
  #expect(near(full[20, 20], 0, 0, 0))
  // Шире половины оборота — объединение полуплоскостей концов, а не пересечение.
  let most = try ring(Circle().trim(from: 0, to: 0.75).strokeBorder(white, lineWidth: 4))
  #expect(near(most[32, 32], 255, 255, 255) && near(most[7, 32], 255, 255, 255) && near(most[7, 7], 255, 255, 255))
  #expect(near(most[32, 7], 0, 0, 0))
  // Пустая дуга (to ≤ from) — ничего, а не волосок по лучу.
  let empty = try ring(Circle().trim(from: 0, to: 0).strokeBorder(white, lineWidth: 4))
  #expect(near(empty[37, 20], 0, 0, 0) && near(empty[32, 32], 0, 0, 0))
}

/// Доли вне [0, 1] обрезаются, как у SwiftUI (M1 ревью Task 2), а не заворачиваются по кругу.
@Test @UIActor func trimOutsideZeroOneIsClampedNotWrapped() throws {
  let before = try ring(Circle().trim(from: -0.25, to: 0.25).strokeBorder(white, lineWidth: 4))   // → [0, 0.25]
  #expect(near(before[32, 32], 255, 255, 255) && near(before[32, 7], 0, 0, 0))
  let past = try ring(Circle().trim(from: 0.25, to: 1.25).strokeBorder(white, lineWidth: 4))      // → [0.25, 1], не кольцо
  #expect(near(past[32, 32], 0, 0, 0) && near(past[7, 7], 255, 255, 255) && near(past[32, 7], 255, 255, 255))
}

@Test @UIActor func angularGradientStartsAtThreeIsHalfwayAtNineAndIgnoresTheTrim() throws {
  let p = try ring(Circle().strokeBorder(redToBlue, lineWidth: 4))
  #expect(near(p[38, 20], 255, 0, 0))             // 3 часа, под швом: доля ≈ 0.004
  #expect(near(p[1, 20], 128, 0, 127, tol: 3))    // 9 часов: доля ≈ 0.496 — середина
  // Дуга 0.5…1 (9 → 12 → 3): градиент привязан к форме, как у SwiftUI, а не к началу дуги; нижняя половина пуста.
  let arc = try ring(Circle().trim(from: 0.5, to: 1).strokeBorder(redToBlue, lineWidth: 4))
  #expect(near(arc[1, 19], 127, 0, 128, tol: 3))  // сразу по часовой от 9 часов — середина, не color0
  #expect(near(arc[32, 7], 32, 0, 223, tol: 3))   // доля 0.875
  #expect(near(arc[1, 20], 0, 0, 0) && near(arc[32, 32], 0, 0, 0))
}

private struct Progress: View {
  var to: Float
  var body: some View { Circle().trim(from: 0, to: to).strokeBorder(white, lineWidth: 4).frame(width: 40, height: 40) }
}

@Test @UIActor func trimToAnimatesUnderWithAnimation() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(Progress(to: 0))
  s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Progress(to: 1)) }
  s.commit()
  #expect(s.tree.animations.entries.contains { $0.property == .trimTo && $0.to.x == 1 })
  func trimTo() -> Float { s.source.snapshot.paint[Int(s.source.snapshot.ops.first { $0.kind == .rect }!.paint)].trimTo }
  clock.now = 0.5
  s.commit()
  #expect(trimTo() == 0.5)
  clock.now = 1
  s.commit()
  #expect(trimTo() == 1 && s.tree.animations.isEmpty)
}

// MARK: - Обводка по центру контура (`.stroke`, M6 ревью Task 2) против внутрь (`.strokeBorder`).

/// Круг 40 pt с отступом 10 — центр (30, 30) на холсте 60×60; строка пикселей y = 30 (центр 30.5, dy = 0.5).
@UIActor private func padded(_ shape: Circle) throws -> Pixels {
  let snap = snapshot(shape.frame(width: 40, height: 40).padding(10))
  return try PixelHarness.render(size: (60, 60)) { DisplayListBuilder.build(snap, into: &$0) }
}

@Test @UIActor func centeredStrokeInksFromFifteenToTwentyFiveAndStrokeBorderFromTenToTwenty() throws {
  // lineWidth 10 по центру контура радиуса 20: краска на ρ ∈ [15, 25]. Пиксель x → ρ ≈ 29.5 − x слева.
  let c = try padded(Circle().stroke(white, lineWidth: 10))
  #expect(near(c[3, 30], 0, 0, 0))              // ρ ≈ 26.5 — снаружи
  #expect(near(c[5, 30], 255, 255, 255))        // ρ ≈ 24.5
  #expect(near(c[14, 30], 255, 255, 255))       // ρ ≈ 15.5
  #expect(near(c[16, 30], 0, 0, 0))             // ρ ≈ 13.5 — дырка
  #expect(near(c[54, 30], 255, 255, 255) && near(c[56, 30], 0, 0, 0))   // справа: ρ ≈ 24.5 / 26.5
  // Внутрь: ρ ∈ [10, 20].
  let b = try padded(Circle().strokeBorder(white, lineWidth: 10))
  #expect(near(b[5, 30], 0, 0, 0) && near(b[11, 30], 255, 255, 255))    // ρ ≈ 24.5 / 18.5
  #expect(near(b[19, 30], 255, 255, 255) && near(b[21, 30], 0, 0, 0))   // ρ ≈ 10.5 / 8.5
}

@Test @UIActor func arcAndAngularGradientFollowTheCenteredStroke() throws {
  // Дуга 0…0.25 — правая нижняя четверть кольца [15, 25]: середина четверти ρ ≈ 20 — (44, 44).
  let arc = try padded(Circle().trim(from: 0, to: 0.25).stroke(white, lineWidth: 10))
  #expect(near(arc[44, 44], 255, 255, 255))
  #expect(near(arc[15, 44], 0, 0, 0) && near(arc[44, 15], 0, 0, 0) && near(arc[15, 15], 0, 0, 0))
  #expect(near(arc[53, 32], 255, 255, 255))     // внешняя половина линии (x > 50, ρ ≈ 23.6) за рамкой ноды — тоже дуга
  // Угловой градиент: 3 часа (ρ ≈ 23.5, снаружи рамки ноды) — color0, 9 часов — середина.
  let g = try padded(Circle().stroke(redToBlue, lineWidth: 10))
  #expect(near(g[53, 30], 255, 0, 0))
  #expect(near(g[6, 30], 128, 0, 127, tol: 3))
}

/// Culling — по раздутой рамке: нода целиком левее экрана (x ∈ [−42, −2]), но внешняя половина линии (до x = 3) —
/// в кадре. По голой рамке её rect-op отсёкся бы.
@Test @UIActor func centeredStrokeIsCulledByItsInflatedBounds() {
  let snap = snapshot(Circle().stroke(white, lineWidth: 10).frame(width: 40, height: 40).offset(x: -42))
  let op = snap.ops.first { $0.kind == .rect }
  #expect(op?.frame == Rect(x: -47, y: -5, width: 50, height: 50))
  #expect(snapshot(Circle().strokeBorder(white, lineWidth: 10).frame(width: 40, height: 40).offset(x: -42))
    .ops.allSatisfy { $0.kind != .rect })
}

/// Почти полное кольцо (M2 ревью Task 2): зазор на внешнем радиусе уже полупикселя — кольцо целиком, без выемки на
/// луче шва. Кольцо 41×41: центр (20.5, 20.5), пиксель (38, 20) — центр ровно на луче 3 часов, ρ = 17.5.
@Test @UIActor func nearlyFullRingHasNoNotchOnTheSeam() throws {
  let p = try ring(Circle().trim(from: 0, to: 0.9999).strokeBorder(white, lineWidth: 4), side: 41)
  #expect(near(p[38, 20], 255, 255, 255))                       // было 127
  let gap = try ring(Circle().trim(from: 0, to: 0.99).strokeBorder(white, lineWidth: 4), side: 41)
  #expect(gap[38, 20].r < 200)                                  // зазор ≈ 1.3 pt — дуга, шов виден
}

/// `setPaint` под анимацией (M4 ревью Task 2): `trimFrom` и `isCircle` неанимируемы — встают сразу, `trimTo` едет.
private struct Arc: View {
  var from: Float, to: Float, circle: Bool
  var body: some View {
    var r = Rectangle(fill: white)
    r.paint.trimFrom = from; r.paint.trimTo = to; r.paint.isCircle = circle
    return r.frame(width: 40, height: 40)
  }
}

@Test @UIActor func trimFromAndIsCircleJumpWhileTrimToAnimates() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(Arc(from: 0, to: 0.1, circle: false))
  s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Arc(from: 0.1, to: 0.9, circle: true)) }
  s.commit()
  clock.now = 0.5
  s.commit()
  let p = s.source.snapshot.paint[Int(s.source.snapshot.ops.first { $0.kind == .rect }!.paint)]
  #expect(p.trimFrom == 0.1 && p.isCircle && abs(p.trimTo - 0.5) < 1e-4)
}

#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

/// F7.7 финального ревью: дуга обводки под скруглённым clip'ом (SDF формы в прозрачном проходе) и внутри группы-слоя
/// (`compositingGroup()` при opacity < 1 — офскрин) — те же пиксели, что у корня. Круг 40 с отступом 10: центр
/// (30, 30), линия ρ ∈ [17, 23]; clip 60×60 с радиусом 8 дугу не режет. Opacity 0.5 у всех трёх — у корня она
/// поэлементная, у группы — к слою: для одной фигуры без перекрытий одно и то же.
@Test(.disabled(if: onSimulator, "group layers and pixels are checked on Mac")) @UIActor
func arcUnderRoundedClipAndInsideGroupLayerMatchesTheRoot() throws {
  let arc = Circle().trim(from: 0, to: 0.5).stroke(white, lineWidth: 6).frame(width: 40, height: 40).padding(10)
  func pixels(_ v: some View) throws -> Pixels {
    let snap = snapshot(v)
    return try PixelHarness.render(size: (60, 60)) { DisplayListBuilder.build(snap, into: &$0) }
  }
  let root = try pixels(arc.opacity(0.5))
  #expect(near(root[30, 50], 128, 128, 128) && near(root[30, 9], 0, 0, 0))   // 6 часов — дуга, 12 — нет
  let variants = [try pixels(arc.clipShape(.roundedRect(cornerRadius: 8)).opacity(0.5)),
                  try pixels(arc.compositingGroup().opacity(0.5)),
                  try pixels(arc.clipShape(.roundedRect(cornerRadius: 8)).compositingGroup().opacity(0.5))]
  for (k, v) in variants.enumerated() {
    var worst = 0
    for y in 0..<60 {
      for x in 0..<60 {
        let a = root[x, y], b = v[x, y]
        worst = max(worst, abs(Int(a.r) - Int(b.r)), abs(Int(a.g) - Int(b.g)), abs(Int(a.b) - Int(b.b)))
      }
    }
    #expect(worst <= 2, "вариант \(k): расхождение \(worst)")
  }
}
