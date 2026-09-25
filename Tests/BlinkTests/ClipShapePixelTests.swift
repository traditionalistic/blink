import Testing
import Metal
@testable import Blink

// В симуляторе нет Metal 3 (supportsFamily(.metal3) == false, argumentBuffersSupport == tier1),
// поэтому bindless-таблица текстур TextureTable там не работает: quad рисуется чёрным (см. QuadPixelTests.swift).
#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

/// Белый квадрат 40×40 под формой рамки 40×40 со скруглением r (экран — тождество).
private func clippedSquare(radius r: Float, screen: Affine2D = .identity, shapeFrame: Rect = Rect(x: 0, y: 0, width: 40, height: 40))
  throws -> Pixels {
  try PixelHarness.render(size: (40, 40)) { list in
    list.pushClip(Rect(x: 0, y: 0, width: 40, height: 40),
                  shape: ShapeClip(frame: shapeFrame, radii: SIMD4(repeating: r), screen: screen))
    list.addRect(RectInstance(origin: .zero, size: SIMD2(40, 40), color0: SIMD4(1, 1, 1, 1)))
    list.popClip()
  }
}

@Test func roundedShapeCutsCornersWithAntialiasing() throws {
  let p = try clippedSquare(radius: 20)                            // круг радиуса 20
  #expect(p[1, 1].r < 10 && p[38, 38].r < 10)                      // углы вне круга — фон
  #expect(p[20, 20].r > 245 && p[20, 1].r > 200 && p[1, 20].r > 200)   // центр и середины сторон — внутри
  #expect(p[5, 6].r > 20 && p[5, 6].r < 235)                       // край круга проходит через пиксель — полутон
}

@Test func squareShapeLeavesRectUntouchedAndRectWithoutShapeIsOpaque() throws {
  let p = try clippedSquare(radius: 0)
  #expect(p[0, 0].r > 245 && p[39, 39].r > 245)
  var list = DisplayList()
  list.addRect(RectInstance(origin: .zero, size: SIMD2(40, 40), color0: SIMD4(1, 1, 1, 1)))
  list.pushClip(Rect(x: 0, y: 0, width: 40, height: 40),
                shape: ShapeClip(frame: Rect(x: 0, y: 0, width: 40, height: 40), radii: SIMD4(repeating: 8), screen: .identity))
  list.addRect(RectInstance(origin: .zero, size: SIMD2(40, 40), color0: SIMD4(1, 1, 1, 1)))
  list.popClip()
  #expect(list.rects[0].shape == 0 && list.rects[1].shape == 1 && list.shapes.count == 2)
  var frame = FrameBatches()
  BatchBuilder.build(list, into: &frame)
  #expect(frame.opaque.count == 1 && frame.transparent.count == 1 && frame.shapes.count == 2)   // с формой — прозрачный
}

@Test func rotatedShapeFollowsItsTransform() throws {
  // Квадрат-форма 20×20 с центром в (20, 20), повёрнутая на 45°: ромб. Углы холста — фон, центр — белый,
  // точки на осях ромба внутри, а бывшие углы квадрата (±10, ±10 от центра) — снаружи.
  let c = Float(0.70710677)
  let rot = Affine2D(c0: SIMD2(c, c), c1: SIMD2(-c, c), t: .zero)
  // экран = T(20,20)·R(45°)·T(−10,−10): локальная точка (10,10) — центр формы — уходит в (20,20).
  let toCenter = Affine2D(c0: SIMD2(1, 0), c1: SIMD2(0, 1), t: SIMD2(20, 20))
  let fromCenter = Affine2D(c0: SIMD2(1, 0), c1: SIMD2(0, 1), t: SIMD2(-10, -10))
  let p = try clippedSquare(radius: 0, screen: toCenter.concatenating(rot).concatenating(fromCenter),
                            shapeFrame: Rect(x: 0, y: 0, width: 20, height: 20))
  #expect(p[20, 20].r > 245 && p[20, 8].r > 245 && p[8, 20].r > 245)   // по осям ромба (≈14 от центра) — внутри
  #expect(p[11, 11].r < 10 && p[29, 29].r < 10 && p[1, 1].r < 10)      // бывшие углы квадрата — снаружи
}

@Test func nestedShapesMultiply() throws {
  let p = try PixelHarness.render(size: (40, 40)) { list in
    let full = Rect(x: 0, y: 0, width: 40, height: 40)
    list.pushClip(full, shape: ShapeClip(frame: full, radii: SIMD4(repeating: 20), screen: .identity))
    list.pushClip(full, shape: ShapeClip(frame: Rect(x: 20, y: 0, width: 20, height: 40), radii: .zero, screen: .identity))
    list.addRect(RectInstance(origin: .zero, size: SIMD2(40, 40), color0: SIMD4(1, 1, 1, 1)))
    list.popClip(); list.popClip()
  }
  #expect(p[10, 20].r < 10)                        // левая половина — вне внутренней формы
  #expect(p[30, 20].r > 245 && p[38, 38].r < 10)   // правая половина внутри круга; угол — вне внешней формы
}

@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func quadIsClippedToo() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let tex = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [255, 255, 255, 255])
  let slot = renderer.textures.register(tex)
  let p = try PixelHarness.render(size: (40, 40), renderer: renderer) { list in
    let full = Rect(x: 0, y: 0, width: 40, height: 40)
    list.pushClip(full, shape: ShapeClip(frame: full, radii: SIMD4(repeating: 20), screen: .identity))
    list.addQuad(QuadInstance(origin: .zero, size: SIMD2(40, 40), slot: slot))
    list.popClip()
  }
  #expect(p[1, 1].r < 10 && p[20, 20].r > 245)
}
