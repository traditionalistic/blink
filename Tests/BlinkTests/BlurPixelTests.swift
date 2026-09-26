import Testing
import Metal
@testable import Blink

private func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ c: SIMD4<Float>) -> RectInstance {
  RectInstance(origin: SIMD2(x, y), size: SIMD2(w, h), color0: c)
}
private let red = SIMD4<Float>(1, 0, 0, 1), blue = SIMD4<Float>(0, 0, 1, 1), white = SIMD4<Float>(1, 1, 1, 1)

@Test func blurredGroupSpreadsSymmetricallyAndFades() throws {
  let p = try PixelHarness.render(size: (80, 80)) { list in
    list.pushGroup(opacity: 1, blur: 4)
    list.addRect(rect(30, 30, 20, 20, white))
    list.popGroup(scale: 1)
  }
  #expect(p[40, 40].r > 225)                                        // центр почти белый
  #expect(p[30, 40].r > 90 && p[30, 40].r < 190)                    // край квадрата — около половины
  #expect(p[18, 40].r < 12 && p[40, 18].r < 12)                     // дальше 3σ от края — фон
  #expect(abs(Int(p[25, 40].r) - Int(p[54, 40].r)) <= 4 && abs(Int(p[40, 25].r) - Int(p[40, 54].r)) <= 4)
  #expect(p[26, 40].r > p[24, 40].r && p[24, 40].r > p[22, 40].r)   // монотонно гаснет наружу
}

@Test func largeBlurStaysSmooth() throws {
  let p = try PixelHarness.render(size: (200, 200)) { list in
    list.pushGroup(opacity: 1, blur: 20)
    list.addRect(rect(80, 80, 40, 40, white))
    list.popGroup(scale: 1)
  }
  #expect(p[100, 100].r > 90 && p[100, 100].r < 150)               // 40 pt при σ 20: центр ≈ 0.47
  var worst = 0
  for x in 20..<180 { worst = max(worst, abs(Int(p[x + 1, 100].r) - Int(p[x, 100].r))) }
  #expect(worst <= 6)                                               // без ступенек уменьшения
  #expect(p[100, 100].r >= p[90, 100].r && p[90, 100].r > p[60, 100].r)
}

@Test func backdropBlursOnlyWhatIsBehindInsideItsBox() throws {
  let p = try PixelHarness.render(size: (80, 40)) { list in
    list.addRect(rect(0, 0, 40, 40, red))
    list.addRect(rect(40, 0, 40, 40, blue))
    list.addBackdrop(Rect(x: 20, y: 0, width: 40, height: 40), shape: nil, blur: 4, saturation: 1, opacity: 1, scale: 1)
    list.addRect(rect(38, 10, 4, 4, white))                        // поверх подложки — резкий
  }
  #expect(p[40, 30].r > 60 && p[40, 30].b > 60)                     // на стыке внутри подложки — смесь
  #expect(p[23, 30].r > 240 && p[23, 30].b < 15)                    // внутри, дальше 4σ от стыка — чистый красный
  #expect(near(p[10, 30], 255, 0, 0) && near(p[70, 30], 0, 0, 255)) // снаружи — как было
  #expect(near(p[39, 11], 255, 255, 255))
}

@Test func backdropSaturationZeroTurnsItGray() throws {
  let p = try PixelHarness.render(size: (40, 40)) { list in
    list.addRect(rect(0, 0, 40, 40, red))
    list.addBackdrop(Rect(x: 0, y: 0, width: 40, height: 40), shape: nil, blur: 1, saturation: 0, opacity: 1, scale: 1)
  }
  #expect(near(p[20, 20], 54, 54, 54, tol: 4))                      // яркость чистого красного — 0.2126
}

@Test func roundedBackdropLeavesTheCornersSharp() throws {
  let p = try PixelHarness.render(size: (40, 40)) { list in
    var x: Float = 0
    while x < 40 { list.addRect(rect(x, 0, 2, 40, white)); x += 4 }   // полосы 2 pt через 2
    let full = Rect(x: 0, y: 0, width: 40, height: 40)
    list.addBackdrop(full, shape: ShapeClip(frame: full, radii: SIMD4(repeating: 20), screen: .identity),
                     blur: 3, saturation: 1, opacity: 1, scale: 1)
  }
  #expect(p[20, 20].r > 90 && p[20, 20].r < 165)                    // центр — полосы размыты в серое
  #expect(p[0, 0].r > 245 && p[2, 0].r < 10)                        // угол вне круга — полосы как были
}

/// Подложка первой в группе захватывает очищенную текстуру группы, а не прошлое содержимое пула: первый кадр заливает
/// текстуру пула белым, второй берёт её же.
@Test func backdropFirstInAGroupSeesTheClearedGroup() throws {
  let renderer = try Renderer(context: MetalContext.make())
  _ = try PixelHarness.render(size: (40, 40), renderer: renderer) { list in
    list.pushGroup(opacity: 1, blur: 0)
    list.addRect(rect(0, 0, 40, 40, white))
    list.popGroup(scale: 1)
  }
  let p = try PixelHarness.render(size: (40, 40), renderer: renderer) { list in
    list.addRect(rect(0, 0, 40, 40, red))
    list.pushGroup(opacity: 1, blur: 0)
    list.addBackdrop(Rect(x: 0, y: 0, width: 40, height: 40), shape: nil, blur: 2, saturation: 1, opacity: 1, scale: 1)
    list.popGroup(scale: 1)
  }
  #expect(near(p[20, 20], 255, 0, 0))
}
