import Testing
import Metal
@testable import Blink

private func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ c: SIMD4<Float>) -> RectInstance {
  RectInstance(origin: SIMD2(x, y), size: SIMD2(w, h), color0: c)
}
private let red = SIMD4<Float>(1, 0, 0, 1), blue = SIMD4<Float>(0, 0, 1, 1), white = SIMD4<Float>(1, 1, 1, 1)

// В симуляторе нет Metal 3 (см. ClipShapePixelTests.swift) — bindless-таблица текстур там не работает.
#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

@Test func groupOpacityDoesNotShowTheOverlap() throws {
  let honest = try PixelHarness.render(size: (40, 20)) { list in
    list.pushGroup(opacity: 0.5, blur: 0)
    list.addRect(rect(0, 0, 30, 20, red))
    list.addRect(rect(10, 0, 30, 20, blue))
    list.popGroup(scale: 1)
  }
  #expect(near(honest[20, 10], 0, 0, 128, tol: 3))   // перекрытие — только синий с 0.5
  #expect(near(honest[5, 10], 128, 0, 0, tol: 3) && near(honest[35, 10], 0, 0, 128, tol: 3))
  let perPrimitive = try PixelHarness.render(size: (40, 20)) { list in
    list.addRect(rect(0, 0, 30, 20, red * SIMD4(1, 1, 1, 0.5)))
    list.addRect(rect(10, 0, 30, 20, blue * SIMD4(1, 1, 1, 0.5)))
  }
  #expect(perPrimitive[20, 10].r > 50)               // без группы красный просвечивает
}

@Test func nestedGroupsMultiplyTheirOpacity() throws {
  let p = try PixelHarness.render(size: (20, 20)) { list in
    list.pushGroup(opacity: 0.5, blur: 0)
    list.pushGroup(opacity: 0.5, blur: 0)
    list.addRect(rect(0, 0, 20, 20, white))
    list.popGroup(scale: 1)
    list.popGroup(scale: 1)
  }
  #expect(near(p[10, 10], 64, 64, 64, tol: 3))
}

/// Группа с opacity 1 — тот же кадр, что без неё: текстура слоя ложится на экран 1:1 (scale 2, дробные рамки,
/// скругление с рамкой, тень, поворот).
@Test func opaqueGroupMatchesDirectDrawingPixelForPixel() throws {
  func content(_ list: inout DisplayList) {
    list.addRect(RectInstance(origin: SIMD2(3.3, 4.7), size: SIMD2(20.5, 11), radii: SIMD4(repeating: 4),
                              color0: SIMD4(0.2, 0.7, 0.4, 1), borderColor: SIMD4(1, 1, 0, 1), borderWidth: 1.5))
    list.addRect(RectInstance(origin: SIMD2(8, 20), size: SIMD2(14, 9), color0: SIMD4(0, 0, 0, 0.6), blur: 3))
    let spin = Affine2D(c0: SIMD2(0.8, 0.6), c1: SIMD2(-0.6, 0.8), t: SIMD2(30, 5))
    list.addRect(RectInstance(origin: .zero, size: SIMD2(8, 8), color0: SIMD4(0.9, 0.3, 0.1, 0.9),
                              transform: list.addTransform(spin)))
  }
  let bg = RGBA(r: 0.1, g: 0.1, b: 0.3)
  let direct = try PixelHarness.render(size: (80, 80), scale: 2, clear: bg) { content(&$0) }
  let grouped = try PixelHarness.render(size: (80, 80), scale: 2, clear: bg) { list in
    list.pushGroup(opacity: 1, blur: 0)
    content(&list)
    list.popGroup(scale: 2)
  }
  var worst = 0
  for i in 0..<direct.bytes.count { worst = max(worst, abs(Int(direct.bytes[i]) - Int(grouped.bytes[i]))) }
  #expect(worst <= 3)
}

@Test func groupCompositeIsCutByTheOuterShape() throws {
  let p = try PixelHarness.render(size: (40, 40)) { list in
    let full = Rect(x: 0, y: 0, width: 40, height: 40)
    list.pushClip(full, shape: ShapeClip(frame: full, radii: SIMD4(repeating: 20), screen: .identity))
    list.pushGroup(opacity: 1, blur: 0)
    list.addRect(rect(0, 0, 40, 40, white))
    list.popGroup(scale: 1)
    list.popClip()
  }
  #expect(p[1, 1].r < 10 && p[20, 20].r > 245 && p[38, 38].r < 10)
}

@Test func groupInsideAScissorIsCutByIt() throws {
  let p = try PixelHarness.render(size: (40, 40)) { list in
    list.pushClip(Rect(x: 0, y: 0, width: 20, height: 40))
    list.pushGroup(opacity: 1, blur: 0)
    list.addRect(rect(0, 0, 40, 40, white))
    list.popGroup(scale: 1)
    list.popClip()
  }
  #expect(p[10, 20].r > 245 && p[30, 20].r < 10)
}

/// Пин на bindTextures в оффскрин-проходах (доп. тест обзора финальной волны плана 12): квад с bindless-текстурой
/// внутри группы должен видеть таблицу текстур в своём собственном render pass'е, не только в проходе кадра.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func groupCompositesATexturedQuad() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let tex = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [255, 255, 255, 255])
  let slot = renderer.textures.register(tex)
  let p = try PixelHarness.render(size: (20, 20), renderer: renderer) { list in
    list.pushGroup(opacity: 0.5, blur: 0)
    list.addQuad(QuadInstance(origin: .zero, size: SIMD2(20, 20), slot: slot))
    list.popGroup(scale: 1)
  }
  #expect(near(p[10, 10], 128, 128, 128, tol: 3))
}

@Test func layerTexturesAreReusedFromFrameToFrame() throws {
  let renderer = try Renderer(context: MetalContext.make())
  for _ in 0..<3 {
    _ = try PixelHarness.render(size: (40, 40), renderer: renderer) { list in
      list.pushGroup(opacity: 0.5, blur: 0)
      list.addRect(rect(0, 0, 30, 30, white))
      list.popGroup(scale: 1)
    }
  }
  #expect(renderer.pool.count == 1)
}

@Test func texturePoolCapsItsEntries() throws {
  let pool = TexturePool(device: MTLCreateSystemDefaultDevice()!)
  var i = 0
  while i < 70 {
    _ = pool.acquire(width: 64 * (i + 1), height: 64, depth: false)
    i += 1
  }
  pool.endFrame()
  #expect(pool.count == 64)
}
