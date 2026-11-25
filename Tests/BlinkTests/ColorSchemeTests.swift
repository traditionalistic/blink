import Testing
@testable import Blink

@Test @UIActor func darkSchemePicksTheMaterialsDarkTint() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.colorScheme = .dark }
  s.setContent(Rectangle(fill: .clear).background(.bar))
  s.commit()
  // Xcode 27 Mac Release loses the RGBA payload in #require's optional property-access check.
  let tint = Material.bar.darkTint
  let dark = try #require(tint)
  #expect(s.source.snapshot.paint.first?.fill == dark)
}

@Test @UIActor func reduceTransparencyMakesTheDarkTintOpaque() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.colorScheme = .dark; $0.accessibilityReduceTransparency = true }
  s.setContent(Rectangle(fill: .clear).background(.regular))
  s.commit()
  let tint = Material.regular.darkTint
  let t = try #require(tint)
  #expect(s.source.snapshot.paint.first?.fill == RGBA(r: t.r, g: t.g, b: t.b, a: 1))
}

@Test @UIActor func customMaterialWithoutDarkTintKeepsItsTint() {
  let m = Material(radius: 10, tint: RGBA(r: 0.2, g: 0.2, b: 0.2, a: 0.5))
  #expect(m.tint(for: .dark) == m.tint)
}

@Test func namedColorsLoadPlatformAppearances() throws {
  let color = try #require(Color(named: "TestAppearanceColor", bundle: .module))
  #if canImport(UIKit)
  #expect(color.resolve(in: .light).r > 0.99)
  #expect(color.resolve(in: .light).b < 0.01)
  #expect(color.resolve(in: .dark).r < 0.01)
  #expect(color.resolve(in: .dark).b > 0.99)
  let highLight = color.resolve(in: .light, contrast: .increased)
  let highDark = color.resolve(in: .dark, contrast: .increased)
  #expect(highLight.g > 0.99 && highLight.b < 0.01)
  #expect(highDark.g > 0.99 && highDark.b > 0.99)
  #else
  let light = color.resolve(in: .light)
  let dark = color.resolve(in: .dark)
  #expect(light.b < 0.01 && dark.b > 0.99)
  #expect(color.resolve(in: .light, contrast: .increased) == light)
  #expect(color.resolve(in: .dark, contrast: .increased) == dark)
  #endif
  #expect(Color(named: "MissingAppearanceColor", bundle: .module) == nil)
  #expect(Color.primary.resolve(in: .light).r < Color.primary.resolve(in: .dark).r)
}

@Test @UIActor func adaptiveForegroundUsesTheDescendantsSchemeAndRespectsFixedOverrides() {
  let scene = Scene(viewport: SIMD2(200, 200))
  let light = RGBA(r: 0.8, g: 0.1, b: 0.2)
  let dark = RGBA(r: 0.1, g: 0.2, b: 0.8)
  scene.setContent(VStack {
    Text("Inherited appearance")
    Text("Local appearance").environment(\.colorScheme, .light)
    HStack { Text("Fixed color") }.foregroundColor(.white)
  }.foregroundStyle(Color(light: light, dark: dark, highContrastLight: .black, highContrastDark: .white)))
  scene.commit()

  func textColors() -> [RGBA] {
    scene.tree.nodes.indices.filter { scene.tree.nodes[$0].kind == .text }.map { scene.tree.paint[$0].fill }
  }
  #expect(textColors() == [light, light, .white])
  scene.updateEnvironment { $0.colorScheme = .dark }
  scene.commit()
  #expect(textColors() == [dark, light, .white])
  scene.updateEnvironment { $0.colorSchemeContrast = .increased }
  scene.commit()
  #expect(textColors() == [.white, .black, .white])
}

@Test @UIActor func adaptiveBackgroundAndSliderTintUpdateOnSchemeChange() {
  let scene = Scene(viewport: SIMD2(200, 200))
  let light = RGBA(r: 0.8, g: 0.1, b: 0.2)
  let dark = RGBA(r: 0.1, g: 0.2, b: 0.8)
  let background = Color(light: .white, dark: .black)
  scene.setContent(Slider(value: .constant(0.5))
    .tint(Color(light: light, dark: dark, highContrastLight: dark, highContrastDark: light))
    .background(background, cornerRadius: 10))
  scene.commit()
  #expect(scene.source.snapshot.paint.contains { $0.fill == light })
  #expect(scene.source.snapshot.paint.contains { $0.fill == .white && $0.radii == SIMD4(repeating: 10) })
  scene.updateEnvironment { $0.colorScheme = .dark }
  scene.commit()
  #expect(scene.source.snapshot.paint.contains { $0.fill == dark })
  #expect(scene.source.snapshot.paint.contains { $0.fill == .black && $0.radii == SIMD4(repeating: 10) })
  scene.updateEnvironment { $0.colorSchemeContrast = .increased }
  scene.commit()
  #expect(scene.source.snapshot.paint.contains { $0.fill == light })
  #expect(scene.source.snapshot.paint.contains { $0.fill == .black && $0.radii == SIMD4(repeating: 10) })
}
