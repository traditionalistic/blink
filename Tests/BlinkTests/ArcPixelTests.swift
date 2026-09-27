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

/// Кольцо side×side у корня (по умолчанию 40): обводка 4 — внешний радиус 20, внутренний 16, центр (20, 20). Путь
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
  let p = try ring(Circle().trim(from: 0, to: 0.25).stroke(white, lineWidth: 4))
  #expect(near(p[32, 32], 255, 255, 255))
  #expect(near(p[32, 7], 0, 0, 0) && near(p[7, 32], 0, 0, 0) && near(p[7, 7], 0, 0, 0))
  // Плоские концы по лучам 3 и 6 часов, AA 1 px: центр пикселя в 0.5 px по нужную сторону луча — целиком внутри/вне.
  #expect(near(p[37, 20], 255, 255, 255) && near(p[37, 19], 0, 0, 0))   // луч 3 часов — y = 20
  #expect(near(p[20, 37], 255, 255, 255) && near(p[19, 37], 0, 0, 0))   // луч 6 часов — x = 20
  #expect(near(p[20, 20], 0, 0, 0))                                     // дырка кольца
}

/// Путь демо (решение 2 плана 17): кольцо от 12 часов — дуга от 3 часов, повёрнутая на −90°, как в SwiftUI.
@Test @UIActor func ringRotatedMinus90StartsAtTwelve() throws {
  let snap = snapshot(Circle().trim(from: 0, to: 0.25).stroke(white, lineWidth: 4).frame(width: 40, height: 40)
    .rotationEffect(.degrees(-90)))
  let p = try PixelHarness.render(size: (40, 40)) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(near(p[32, 7], 255, 255, 255))
  #expect(near(p[32, 32], 0, 0, 0) && near(p[7, 32], 0, 0, 0) && near(p[7, 7], 0, 0, 0))
}

/// Дуга или зазор уже пикселя (I1 ревью Task 2): без полуплоскости биссектрисы прямые концов почти совпадают, и напротив
/// дуги AA-рампа давала «призрак» до 0.5. Кольцо 41×41: центр (20.5, 20.5), точка напротив 3 часов — (2, 20), ρ = 18.
@Test @UIActor func subPixelArcOrGapLeavesNoGhostOnTheOppositeSide() throws {
  let tiny = try ring(Circle().trim(from: 0, to: 0.001).stroke(white, lineWidth: 4), side: 41)
  #expect(near(tiny[2, 20], 0, 0, 0))            // было 99/255
  let nearlyFull = try ring(Circle().trim(from: 0, to: 0.9999).stroke(white, lineWidth: 4), side: 41)
  #expect(near(nearlyFull[2, 20], 255, 255, 255))   // было 130/255
}

@Test @UIActor func fullTrimIsAWholeRingAndThreeQuartersSkipTheLastQuadrant() throws {
  let full = try ring(Circle().trim(from: 0, to: 1).stroke(white, lineWidth: 4))
  #expect(near(full[32, 7], 255, 255, 255) && near(full[32, 32], 255, 255, 255))
  #expect(near(full[7, 32], 255, 255, 255) && near(full[7, 7], 255, 255, 255))
  #expect(near(full[20, 20], 0, 0, 0))
  // Шире половины оборота — объединение полуплоскостей концов, а не пересечение.
  let most = try ring(Circle().trim(from: 0, to: 0.75).stroke(white, lineWidth: 4))
  #expect(near(most[32, 32], 255, 255, 255) && near(most[7, 32], 255, 255, 255) && near(most[7, 7], 255, 255, 255))
  #expect(near(most[32, 7], 0, 0, 0))
  // Пустая дуга (to ≤ from) — ничего, а не волосок по лучу.
  let empty = try ring(Circle().trim(from: 0, to: 0).stroke(white, lineWidth: 4))
  #expect(near(empty[37, 20], 0, 0, 0) && near(empty[32, 32], 0, 0, 0))
}

/// Доли вне [0, 1] обрезаются, как у SwiftUI (M1 ревью Task 2), а не заворачиваются по кругу.
@Test @UIActor func trimOutsideZeroOneIsClampedNotWrapped() throws {
  let before = try ring(Circle().trim(from: -0.25, to: 0.25).stroke(white, lineWidth: 4))   // → [0, 0.25]
  #expect(near(before[32, 32], 255, 255, 255) && near(before[32, 7], 0, 0, 0))
  let past = try ring(Circle().trim(from: 0.25, to: 1.25).stroke(white, lineWidth: 4))      // → [0.25, 1], не кольцо
  #expect(near(past[32, 32], 0, 0, 0) && near(past[7, 7], 255, 255, 255) && near(past[32, 7], 255, 255, 255))
}

@Test @UIActor func angularGradientStartsAtThreeIsHalfwayAtNineAndIgnoresTheTrim() throws {
  let p = try ring(Circle().stroke(redToBlue, lineWidth: 4))
  #expect(near(p[38, 20], 255, 0, 0))             // 3 часа, под швом: доля ≈ 0.004
  #expect(near(p[1, 20], 128, 0, 127, tol: 3))    // 9 часов: доля ≈ 0.496 — середина
  // Дуга 0.5…1 (9 → 12 → 3): градиент привязан к форме, как у SwiftUI, а не к началу дуги; нижняя половина пуста.
  let arc = try ring(Circle().trim(from: 0.5, to: 1).stroke(redToBlue, lineWidth: 4))
  #expect(near(arc[1, 19], 127, 0, 128, tol: 3))  // сразу по часовой от 9 часов — середина, не color0
  #expect(near(arc[32, 7], 32, 0, 223, tol: 3))   // доля 0.875
  #expect(near(arc[1, 20], 0, 0, 0) && near(arc[32, 32], 0, 0, 0))
}

private struct Progress: View {
  var to: Float
  var body: some View { Circle().trim(from: 0, to: to).stroke(white, lineWidth: 4).frame(width: 40, height: 40) }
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
