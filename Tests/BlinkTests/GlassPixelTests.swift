import Testing
@testable import Blink

@UIActor private func scene(_ v: some View, viewport: SIMD2<Float> = SIMD2(100, 100),
                            _ env: (inout EnvironmentValues) -> Void = { _ in }) -> Scene {
  let s = Scene(viewport: viewport)
  s.updateEnvironment(env)
  s.setContent(v)
  s.commit()
  return s
}

@UIActor private func pixels(_ v: some View, size: (Int, Int), scale: Float = 1,
                             _ env: (inout EnvironmentValues) -> Void = { _ in }) throws -> Pixels {
  let snap = scene(v, viewport: SIMD2(Float(size.0), Float(size.1)) / scale, env).source.snapshot
  return try PixelHarness.render(size: size, scale: scale) { DisplayListBuilder.build(snap, scale: scale, into: &$0) }
}

// Пиксели — только на Mac (Global Constraints плана 20).
#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

private let white12 = RGBA(r: 1, g: 1, b: 1, a: 0.12)
private let halfRed = RGBA(r: 1, g: 0, b: 0, a: 0.5)
@UIActor private var pane: some View { Rectangle(fill: .clear).frame(width: 80, height: 40) }

/// Пластина 80×40 (x 40…120, y 10…50) сцены 160×60 над фоном: горизонтальный градиент чёрный → белый по x 20…140
/// (`ramp`) или серый 0.5. `glass` nil — материал с той же подложкой и тоном, что у `.regular` (σ 3, насыщенность 1.3,
/// белый 0.12, капсула): без преломления и кромки.
private struct Lens: View {
  var glass: Glass?
  var ramp = true
  var body: some View {
    ZStack {
      if ramp {
        Rectangle(fill: .clear).frame(width: 120, height: 60)
          .background(LinearGradient(colors: [.black, .white], axis: .horizontal))
      } else {
        Rectangle(fill: RGBA(r: 0.5, g: 0.5, b: 0.5)).frame(width: 160, height: 60)
      }
      if let glass {
        pane.glassEffect(glass)
      } else {
        pane.background(Material(radius: 3, saturation: 1.3, tint: white12), cornerRadius: 20)
      }
    }
    .frame(width: 160, height: 60)
  }
}

@Test func samplingStaysSixtyFourBytesWithGlassInItsPads() {
  #expect(MemoryLayout<Sampling>.size == 64 && MemoryLayout<Sampling>.stride == 64)
  #expect(MemoryLayout<Sampling>.offset(of: \.refraction) == 52 && MemoryLayout<Sampling>.offset(of: \.rim) == 56)
}

@Test @UIActor func glassEffectPutsAGlassBackdropAndItsTintUnderTheContent() {
  let snap = scene(Rectangle(fill: .white).frame(width: 60, height: 30).glassEffect()).source.snapshot
  #expect(snap.ops.map(\.kind) == [.backdrop, .rect, .rect])   // подложка, тон, содержимое
  #expect(snap.ops[0].frame.size == SIMD2(60, 30))
  let e = snap.effects[Int(snap.ops[0].paint)]
  #expect(e.blur == 3 && e.saturation == 1.3 && e.radii == SIMD4(repeating: 1e5))   // капсула
  #expect(e.parameters == SIMD4(1, 1, 0, 0))   // преломление, кромка
  #expect(snap.paint[Int(snap.ops[1].paint)].fill == white12 && snap.paint[Int(snap.ops[1].paint)].radii == e.radii)
  #expect(snap.paint[Int(snap.ops[2].paint)].fill == .white)
}

@Test @UIActor func clearGlassInARoundedRectIsSharperAndItsRimSofter() {
  let snap = scene(pane.glassEffect(.clear, in: .roundedRect(cornerRadius: 12))).source.snapshot
  let e = snap.effects[Int(snap.ops[0].paint)]
  #expect(e.blur == 1 && e.saturation == 1.1 && e.radii == SIMD4(repeating: 12) && e.parameters == SIMD4(1, 0.8, 0, 0))
  #expect(snap.paint[Int(snap.ops[1].paint)].fill.a < white12.a)   // тон легче, чем у .regular
}

@Test @UIActor func darkSchemeGivesGlassItsDarkTintAndASofterRim() {
  let snap = scene(pane.glassEffect()) { $0.colorScheme = .dark }.source.snapshot
  let t = snap.paint[Int(snap.ops[1].paint)].fill
  #expect(t.r < 0.2 && t.a == 0.2)   // тёмный тон
  #expect(snap.effects[Int(snap.ops[0].paint)].parameters == SIMD4(1, 0.6, 0, 0))
}

@Test @UIActor func tintMixesOverTheGlassTint() {
  let snap = scene(pane.glassEffect(.regular.tint(halfRed))).source.snapshot
  let t = snap.paint[Int(snap.ops[1].paint)].fill
  // Красный 0.5 поверх белого 0.12: a = 0.5 + 0.12 · 0.5, g = 0.12 · 0.5 / a.
  #expect(abs(t.a - 0.56) < 1e-5 && abs(t.r - 1) < 1e-5 && abs(t.g - 0.06 / 0.56) < 1e-5 && t.g == t.b)
}

@Test @UIActor func reduceTransparencyMakesGlassASolidTintWithoutBackdrop() {
  let snap = scene(pane.glassEffect(.regular.tint(halfRed))) { $0.accessibilityReduceTransparency = true }.source.snapshot
  #expect(snap.ops.map(\.kind) == [.rect])
  let t = snap.paint[Int(snap.ops[0].paint)].fill
  #expect(t.a == 1 && abs(t.r - 1) < 1e-5 && abs(t.g - 0.06 / 0.56) < 1e-5)
}

@Test @UIActor func glassBackdropLayerCarriesItsParametersAndAlwaysAShape() {
  // Прямоугольное стекло тоже с формой: фрагмент стекла берёт из неё SDF края.
  let snap = scene(pane.glassEffect(.regular, in: .rect)).source.snapshot
  var list = DisplayList()
  DisplayListBuilder.build(snap, into: &list)
  #expect(list.layers.count == 2 && list.layers[1].backdrop && list.layers[1].blur == 3 && list.layers[1].saturation == 1.3)
  #expect(list.layers[1].parameters == SIMD4(1, 1, 0, 0))
  let composite = list.quads[Int(list.items[Int(list.layers[1].item)].index)]
  #expect(composite.shape != 0 && list.shapes[Int(composite.shape)].size == SIMD2(80, 40))
  // Материал — без параметров стекла.
  var plain = DisplayList()
  DisplayListBuilder.build(scene(Lens(glass: nil)).source.snapshot, into: &plain)
  #expect(plain.layers.contains { $0.backdrop } && plain.layers.allSatisfy { $0.parameters == .zero })
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func refractionShiftsTheBackdropInwardAtTheEdgeNotAtTheCentre() throws {
  // scale 2: сдвиг — в points. Градиент растёт вправо: выборка левее края сдвинута внутрь (вправо) — светлее материала,
  // у правого края — темнее; в центре — как у материала. Кромка (|d| < 1.5 pt) дальше от проверяемых точек.
  let glass = try pixels(Lens(glass: .regular), size: (320, 120), scale: 2)
  let plain = try pixels(Lens(glass: nil), size: (320, 120), scale: 2)
  func shift(_ x: Int) -> Int { Int(glass[x, 60].r) - Int(plain[x, 60].r) }
  // У края (d ≈ −2.75 pt): band 0.77, сдвиг ≈ 0.59 · min(8, 12 / 2) ≈ 3.6 pt ≈ 3.6/120 · 0.88 · 255 ≈ 6.7 уровня.
  #expect(shift(85) >= 5)
  #expect(shift(234) <= -5)
  #expect(abs(shift(160)) <= 2 && abs(shift(120)) <= 2)   // центр и глубже 12 pt от края — без сдвига
  #expect(shift(85) >= shift(88) && shift(88) > shift(100) + 3)   // к краю — сильнее (линза): d −2.75 / −4.25 / −10.25 pt
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func rimIsLighterThanTheCentreAndBrighterAtTheTop() throws {
  let p = try pixels(Lens(glass: .regular, ramp: false), size: (160, 60))
  let centre = Int(p[80, 30].r), top = Int(p[80, 10].r), bottom = Int(p[80, 49].r)
  #expect(near(p[80, 30], 143, 143, 143, tol: 3))   // серый 0.5 под белым 0.12
  #expect(top > centre + 25)                        // кромка светлее
  #expect(top > bottom + 15 && bottom > centre)     // сверху-слева ярче
  #expect(near(p[80, 5], 128, 128, 128))           // снаружи — фон
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func tintReddensTheGlass() throws {
  let plain = try pixels(Lens(glass: .regular, ramp: false), size: (160, 60))
  let red = try pixels(Lens(glass: .regular.tint(halfRed), ramp: false), size: (160, 60))
  #expect(Int(red[80, 30].r) > Int(plain[80, 30].r) + 30 && Int(red[80, 30].g) < Int(plain[80, 30].g) - 30)
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func reduceTransparencyDrawsTheGlassAsASolidTint() throws {
  let p = try pixels(Lens(glass: .regular.tint(halfRed)), size: (160, 60)) { $0.accessibilityReduceTransparency = true }
  // Красный 0.5 поверх белого 0.12, непрозрачный: (1, 0.107, 0.107) — поверх градиента одинаково слева и справа.
  #expect(near(p[45, 30], 255, 27, 27, tol: 3) && near(p[115, 30], 255, 27, 27, tol: 3))
  #expect(near(p[80, 11], 255, 27, 27, tol: 3))
}
