import Testing
@testable import Blink

private let red = SIMD4<Float>(1, 0, 0, 1)
private let blue = SIMD4<Float>(0, 0, 1, 1)

@Test func opaqueRectCoversExactPixels() throws {
  let px = try PixelHarness.render(size: (64, 64)) { l in
    l.addRect(RectInstance(origin: SIMD2(10, 10), size: SIMD2(20, 20), color0: red))
  }
  #expect(near(px[15, 15], 255, 0, 0))
  #expect(near(px[29, 29], 255, 0, 0))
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
  #expect(near(px[8, 8], 255, 128, 128, tol: 3))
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
    l.pushClip(ClipRect(x: 0, y: 0, width: 16, height: 16))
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
