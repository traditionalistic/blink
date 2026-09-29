import Foundation
import Testing
@testable import Blink

// Штрих обводки круга (Task 9 плана 21): `StrokeStyle(dash:dashPhase:)` — по длине дуги средней линии кольца от начала
// дуги. Пиксели — rect-инстансы (путь snapshot → DisplayListBuilder → шейдер целиком).

@UIActor private func snapshot(_ v: some View) -> FrameSnapshot {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

/// Кольцо 40×40 у корня, `strokeBorder` 4: средняя линия ρ = 18, центр (20, 20).
@UIActor private func ring(_ shape: Circle) throws -> Pixels {
  let snap = snapshot(shape.frame(width: 40, height: 40))
  return try PixelHarness.render(size: (40, 40)) { DisplayListBuilder.build(snap, into: &$0) }
}

/// Пиксель на средней линии на длине дуги `s` от доли оборота `turn` (от 3 часов по часовой).
private func onLine(_ p: Pixels, _ s: Float, from turn: Float = 0) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
  let a = 2 * Float.pi * turn + s / 18
  return p[Int(20 + 18 * cos(a)), Int(20 + 18 * sin(a))]
}

private let white = RGBA(r: 1, g: 1, b: 1)
private let dashed = StrokeStyle(lineWidth: 4, dash: [8, 16])

/// dash [8, 16]: штрихи [0, 8), [24, 32), пробел [8, 24) — по 2 pt от краёв (пиксель ≤ 0.71 pt от точки линии).
@Test @UIActor func dashedRingAlternatesDashesAndGapsOfTheGivenLength() throws {
  let p = try ring(Circle().strokeBorder(white, style: dashed))
  for s: Float in [2, 4, 6, 26, 28, 30] { #expect(near(onLine(p, s), 255, 255, 255), "штрих на s = \(s)") }
  for s: Float in [10, 16, 22, 34, 46] { #expect(near(onLine(p, s), 0, 0, 0), "пробел на s = \(s)") }
  // Сдвиг фазы на 8: s = 4 — в пробеле, s = 20 — в штрихе.
  let phased = try ring(Circle().strokeBorder(white, style: StrokeStyle(lineWidth: 4, dash: [8, 16], dashPhase: 8)))
  #expect(near(onLine(phased, 4), 0, 0, 0) && near(onLine(phased, 20), 255, 255, 255))
}

/// Штрих у дуги — от её начала (6 часов), до начала — не рисуется (trim).
@Test @UIActor func dashOfATrimmedArcStartsAtTheArcStart() throws {
  let p = try ring(Circle().trim(from: 0.25, to: 1).strokeBorder(white, style: dashed))
  for s: Float in [2, 4, 6, 26, 28] { #expect(near(onLine(p, s, from: 0.25), 255, 255, 255), "штрих на s = \(s)") }
  for s: Float in [10, 16, 22] { #expect(near(onLine(p, s, from: 0.25), 0, 0, 0), "пробел на s = \(s)") }
  #expect(near(onLine(p, 4, from: 0.1), 0, 0, 0))                   // до начала дуги
}

/// Круглые концы — у каждого штриха: полукруг радиуса 2 за концом штриха (s = 9), дальше — пробел.
@Test @UIActor func roundCapsCapEveryDash() throws {
  let p = try ring(Circle().strokeBorder(white, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [8, 16])))
  #expect(near(onLine(p, 9), 255, 255, 255, tol: 40) && near(onLine(p, 16), 0, 0, 0))
  let butt = try ring(Circle().strokeBorder(white, style: dashed))
  #expect(near(onLine(butt, 9.5), 0, 0, 0, tol: 40))
}

/// Заливка под пунктиром (решение F6 плана 17 — заливка и обводка одним инстансом): в пробелах `strokeBorder` видна
/// заливка — полоса целиком внутри фигуры.
@Test @UIActor func fillShowsInTheGapsOfADashedStrokeBorder() throws {
  let red = RGBA(r: 1, g: 0, b: 0)
  let p = try ring(Circle().fill(red).strokeBorder(white, style: dashed))
  #expect(near(onLine(p, 16), 255, 0, 0) && near(onLine(p, 4), 255, 255, 255) && near(p[20, 20], 255, 0, 0))
}

/// Обводка по центру: заливка кончается на контуре. Круг 40 с отступом 10 — контур ρ = 20, полоса [18, 22]; пробел на
/// 45° (s ≈ 16): внутренняя половина (43, 43), ρ ≈ 19.1 — заливка, внешняя (44, 45), ρ ≈ 21.2 — прозрачно.
@Test @UIActor func fillEndsAtTheContourInTheGapsOfACenteredDashedStroke() throws {
  let red = RGBA(r: 1, g: 0, b: 0)
  let snap = snapshot(Circle().fill(red).stroke(white, style: dashed).frame(width: 40, height: 40).padding(10))
  let p = try PixelHarness.render(size: (60, 60)) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(near(p[43, 43], 255, 0, 0) && near(p[44, 45], 0, 0, 0))
  #expect(near(p[49, 33], 255, 255, 255) && near(p[30, 30], 255, 0, 0))   // штрих (s ≈ 3.6) и середина
}

/// Штрих — только у круга: у других фигур обводка сплошная (ponytail в `StrokeStyle`).
@Test @UIActor func dashIsIgnoredBesideTheCircle() {
  let snap = snapshot(RoundedRectangle(cornerRadius: 8).strokeBorder(white, style: dashed).frame(width: 40, height: 40))
  #expect(snap.paint[Int(snap.ops.first { $0.kind == .rect }!.paint)].gradient == 0)
}
