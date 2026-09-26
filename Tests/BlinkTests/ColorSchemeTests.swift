import Testing
@testable import Blink

@Test @UIActor func darkSchemePicksTheMaterialsDarkTint() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.colorScheme = .dark }
  s.setContent(Rectangle(fill: .clear).background(.bar))
  s.commit()
  let dark = try #require(Material.bar.darkTint)
  #expect(s.source.snapshot.paint.first?.fill == dark)
}

@Test @UIActor func reduceTransparencyMakesTheDarkTintOpaque() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.colorScheme = .dark; $0.accessibilityReduceTransparency = true }
  s.setContent(Rectangle(fill: .clear).background(.regular))
  s.commit()
  let t = try #require(Material.regular.darkTint)
  #expect(s.source.snapshot.paint.first?.fill == RGBA(r: t.r, g: t.g, b: t.b, a: 1))
}

@Test @UIActor func customMaterialWithoutDarkTintKeepsItsTint() {
  let m = Material(radius: 10, tint: RGBA(r: 0.2, g: 0.2, b: 0.2, a: 0.5))
  #expect(m.tint(for: .dark) == m.tint)
}
