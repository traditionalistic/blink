import Testing
@testable import Blink

private let red = SIMD4<Float>(1, 0, 0, 1)
private let blue = SIMD4<Float>(0, 0, 1, 1)

@Test func opaqueRectCoversExactPixels() throws {
  let px = try PixelHarness.render(size: (64, 64)) { l in
    l.addRect(RectInstance(origin: SIMD2(10, 10), size: SIMD2(20, 20), color0: red))
  }
  #expect(near(px[15, 15], 255, 0, 0, a: 255))
  #expect(near(px[29, 29], 255, 0, 0, a: 255))
  #expect(near(px[30, 15], 0, 0, 0))
  #expect(near(px[5, 5], 0, 0, 0))
}

@Test func roundedCornerIsCutAndEdgeMidpointIsFilled() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), radii: SIMD4(repeating: 8), color0: red))
  }
  #expect(near(px[0, 0], 0, 0, 0))
  #expect(near(px[16, 16], 255, 0, 0))
  #expect(near(px[16, 0], 255, 0, 0))
  #expect(near(px[31, 31], 0, 0, 0))
}

@Test func laterOpaqueRectWinsOverEarlierDespiteSorting() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), color0: red))
    l.addRect(RectInstance(origin: SIMD2(8, 8), size: SIMD2(16, 16), color0: blue))
  }
  #expect(near(px[16, 16], 0, 0, 255))
  #expect(near(px[2, 2], 255, 0, 0))
}

@Test func transparentBlendsOverOpaqueUnderneath() throws {
  let px = try PixelHarness.render(size: (16, 16)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: red))
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: SIMD4(1, 1, 1, 0.5)))
  }
  #expect(near(px[8, 8], 255, 128, 128, a: 255, tol: 3))   // 0.5 поверх непрозрачного снова даёт a = 1
}

@Test func transparentDrawnBeforeOpaqueIsHidden() throws {
  let px = try PixelHarness.render(size: (16, 16)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: SIMD4(1, 1, 1, 0.5)))
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: red))
  }
  #expect(near(px[8, 8], 255, 0, 0))
}

@Test func scissorClipsRect() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.pushClip(Rect(x: 0, y: 0, width: 16, height: 16))
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), color0: red))
    l.popClip()
  }
  #expect(near(px[8, 8], 255, 0, 0))
  #expect(near(px[20, 20], 0, 0, 0))
}

@Test func scaleMapsPointsToPixels() throws {
  let px = try PixelHarness.render(size: (64, 64), scale: 2) { l in
    l.addRect(RectInstance(origin: SIMD2(10, 10), size: SIMD2(10, 10), color0: red))
  }
  #expect(near(px[21, 21], 255, 0, 0))
  #expect(near(px[39, 39], 255, 0, 0))
  #expect(near(px[19, 19], 0, 0, 0))
  #expect(near(px[40, 40], 0, 0, 0))
}

@Test func borderAndGradientRender() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), color0: red, color1: blue,
                           borderColor: SIMD4(0, 1, 0, 1), borderWidth: 4, gradientAxis: 1))
  }
  #expect(near(px[1, 16], 0, 255, 0))          // border
  #expect(near(px[6, 16], 255, 0, 0, tol: 60)) // left: near red
  #expect(near(px[25, 16], 0, 0, 255, tol: 60))// right: near blue
}

@Test func fractionalEdgeIsAntialiasedOutsideBounds() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: SIMD2(10.75, 10), size: SIMD2(10, 10), radii: SIMD4(repeating: 1), color0: red))
  }
  #expect(near(px[10, 15], 64, 0, 0, tol: 4))    // center 10.5 is 0.25 outside: coverage 0.25
  #expect(near(px[11, 15], 255, 0, 0))            // center 11.5 is 0.75 inside: full
  #expect(near(px[20, 15], 191, 0, 0, tol: 4))    // center 20.5 is 0.25 inside the right edge at 20.75
  #expect(near(px[9, 15], 0, 0, 0))
}

// A1: radii больше половины короткой стороны раньше схлопывали rect в ничто.
@Test func hugeRadiusBecomesPillNotEmpty() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), radii: SIMD4(repeating: 999), color0: red))
  }
  #expect(near(px[16, 16], 255, 0, 0))
  #expect(near(px[16, 1], 255, 0, 0))   // середина верхней грани внутри круга r = 16
  #expect(near(px[2, 2], 0, 0, 0))      // угол срезан
  #expect(near(px[29, 29], 0, 0, 0))
}

@Test func shadowFadesOutsideRect() throws {
  let px = try PixelHarness.render(size: (48, 48), clear: .white) { l in
    l.addRect(RectInstance(origin: SIMD2(16, 16), size: SIMD2(16, 16),
                           color0: SIMD4(0, 0, 0, 1), blur: 4))
  }
  // alpha = 1 - smoothstep(-4, 4, d). Центр: d = -7.5 → alpha 1. x = 14.5: d = 1.5 → alpha ≈ 0.23.
  // x = 4.5: d = 11.5 → alpha 0, хотя вершинный pad (3*blur = 12) этот пиксель ещё покрывает.
  #expect(near(px[24, 24], 0, 0, 0, tol: 8))
  #expect(px[14, 24].r > 20 && px[14, 24].r < 235)
  #expect(near(px[4, 24], 255, 255, 255, tol: 4))
}

@Test func verticalGradientRenders() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), color0: red, color1: blue, gradientAxis: 2))
  }
  #expect(near(px[16, 3], 255, 0, 0, tol: 60))    // t = 3.5/32 → r ≈ 227
  #expect(near(px[16, 28], 0, 0, 255, tol: 60))   // t = 28.5/32 → b ≈ 227
  let l = px[3, 16], r = px[28, 16]
  #expect(abs(Int(l.r) - Int(r.r)) <= 10 && abs(Int(l.g) - Int(r.g)) <= 10 && abs(Int(l.b) - Int(r.b)) <= 10)
}

@Test func emptyFrameClearsOnly() throws {
  let px = try PixelHarness.render(size: (8, 8), clear: RGBA(r: 0, g: 0.5, b: 0)) { _ in }
  #expect(near(px[4, 4], 0, 128, 0, a: 255))
}

/// Квадрат 20×20 с центром (32, 32), повёрнутый на 45°: ромб с полудиагональю 14.1.
@Test func rotatedRectIsADiamond() throws {
  let px = try PixelHarness.render(size: (64, 64)) { l in
    let k = l.addTransform(Transform2D(rotation: .pi / 4).affine(in: Rect(x: 22, y: 22, width: 20, height: 20)))
    l.addRect(RectInstance(origin: SIMD2(22, 22), size: SIMD2(20, 20), color0: red, transform: k))
  }
  #expect(near(px[32, 32], 255, 0, 0))
  #expect(near(px[32, 19], 255, 0, 0))                                    // у верхней вершины: |dx| + |dy| = 13 < 14.1
  #expect(near(px[23, 23], 0, 0, 0))                                      // угол исходного квадрата — вне ромба
}

/// Квадрат 10×10 с центром (32, 32), ×2: образ 22…42. Осевое преобразование — непрозрачный проход (BatchBuilder):
/// преобразование применяет и его вершинный шейдер.
@Test func scaledRectGrowsAroundItsAnchor() throws {
  let px = try PixelHarness.render(size: (64, 64)) { l in
    let k = l.addTransform(Transform2D(scale: SIMD2(2, 2)).affine(in: Rect(x: 27, y: 27, width: 10, height: 10)))
    l.addRect(RectInstance(origin: SIMD2(27, 27), size: SIMD2(10, 10), color0: red, transform: k))
  }
  #expect(near(px[22, 32], 255, 0, 0) && near(px[41, 32], 255, 0, 0))
  #expect(near(px[21, 32], 0, 0, 0) && near(px[42, 32], 0, 0, 0))
}

@Test func scissorWithScale() throws {
  let px = try PixelHarness.render(size: (64, 64), scale: 2) { l in
    l.pushClip(Rect(x: 0, y: 0, width: 16, height: 16))   // points → 32x32 пикселей
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), color0: red))
    l.popClip()
  }
  #expect(near(px[20, 20], 255, 0, 0))
  #expect(near(px[31, 31], 255, 0, 0))
  #expect(near(px[32, 32], 0, 0, 0))
  #expect(near(px[40, 40], 0, 0, 0))
}
