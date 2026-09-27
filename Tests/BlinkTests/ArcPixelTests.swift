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

/// Кольцо 40×40 у корня: обводка 4 — внешний радиус 20, внутренний 16, центр (20, 20). Путь snapshot →
/// DisplayListBuilder → шейдер целиком. Середины четвертей кольца (ρ ≈ 17.7): правая верхняя (32, 7) — доля 0.125,
/// правая нижняя (32, 32) — 0.375, левая нижняя (7, 32) — 0.625, левая верхняя (7, 7) — 0.875.
@UIActor private func ring(_ shape: Circle) throws -> Pixels {
  let snap = snapshot(shape.frame(width: 40, height: 40))
  return try PixelHarness.render(size: (40, 40)) { DisplayListBuilder.build(snap, into: &$0) }
}

private let white = RGBA(r: 1, g: 1, b: 1)
private let redToBlue = AngularGradient(colors: [RGBA(r: 1, g: 0, b: 0), RGBA(r: 0, g: 0, b: 1)])

@Test @UIActor func arcToAQuarterPaintsOnlyTheUpperRightQuadrantOfTheRing() throws {
  let p = try ring(Circle().trim(from: 0, to: 0.25).stroke(white, lineWidth: 4))
  #expect(near(p[32, 7], 255, 255, 255))
  #expect(near(p[32, 32], 0, 0, 0) && near(p[7, 32], 0, 0, 0) && near(p[7, 7], 0, 0, 0))
  // Плоские концы по лучам 12 и 3 часов, AA 1 px: центр пикселя в 0.5 px по нужную сторону луча — целиком внутри/вне.
  #expect(near(p[20, 2], 255, 255, 255) && near(p[19, 2], 0, 0, 0))     // луч 12 часов — x = 20
  #expect(near(p[37, 19], 255, 255, 255) && near(p[37, 20], 0, 0, 0))   // луч 3 часов — y = 20
  #expect(near(p[20, 20], 0, 0, 0))                                     // дырка кольца
}

@Test @UIActor func fullTrimIsAWholeRingAndThreeQuartersSkipTheLastQuadrant() throws {
  let full = try ring(Circle().trim(from: 0, to: 1).stroke(white, lineWidth: 4))
  #expect(near(full[32, 7], 255, 255, 255) && near(full[32, 32], 255, 255, 255))
  #expect(near(full[7, 32], 255, 255, 255) && near(full[7, 7], 255, 255, 255))
  #expect(near(full[20, 20], 0, 0, 0))
  // Шире половины оборота — объединение полуплоскостей концов, а не пересечение.
  let most = try ring(Circle().trim(from: 0, to: 0.75).stroke(white, lineWidth: 4))
  #expect(near(most[32, 7], 255, 255, 255) && near(most[32, 32], 255, 255, 255) && near(most[7, 32], 255, 255, 255))
  #expect(near(most[7, 7], 0, 0, 0))
  // Пустая дуга (to ≤ from) — ничего, а не волосок по лучу.
  let empty = try ring(Circle().trim(from: 0, to: 0).stroke(white, lineWidth: 4))
  #expect(near(empty[20, 2], 0, 0, 0) && near(empty[32, 7], 0, 0, 0))
}

@Test @UIActor func angularGradientStartsAtTwelveIsHalfwayAtSixAndShiftsWithTheArc() throws {
  let p = try ring(Circle().stroke(redToBlue, lineWidth: 4))
  #expect(near(p[20, 1], 255, 0, 0))              // 12 часов, справа от шва: доля ≈ 0.004
  #expect(near(p[20, 38], 128, 0, 127, tol: 3))   // 6 часов: доля ≈ 0.496 — середина
  // Дуга с 6 часов: градиент начинается с её начала (fract(доля − trimFrom)), правая половина пуста.
  let arc = try ring(Circle().trim(from: 0.5, to: 1).stroke(redToBlue, lineWidth: 4))
  #expect(near(arc[19, 38], 255, 0, 0))           // сразу по часовой от 6 часов — color0
  #expect(near(arc[20, 38], 0, 0, 0) && near(arc[32, 7], 0, 0, 0))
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
