import Testing
import Metal
@testable import Blink

// В симуляторе нет Metal 3 (supportsFamily(.metal3) == false, argumentBuffersSupport == tier1),
// поэтому bindless-таблица текстур TextureTable там не работает: quad рисуется чёрным.
#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

// 2x2: TL red, TR green, BL blue, BR white (BGRA premultiplied)
private let checker: [UInt8] = [0, 0, 255, 255,  0, 255, 0, 255,
                                255, 0, 0, 255,  255, 255, 255, 255]

@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func quadSamplesRegisteredTexture() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let tex = PixelHarness.makeTexture(ctx.device, width: 2, height: 2, bgra: checker)
  let slot = renderer.textures.register(tex)
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    l.addQuad(QuadInstance(origin: .zero, size: SIMD2(16, 16), slot: slot))
  }
  #expect(near(px[2, 2], 255, 0, 0))
  #expect(near(px[13, 2], 0, 255, 0))
  #expect(near(px[2, 13], 0, 0, 255))
  #expect(near(px[13, 13], 255, 255, 255))
}

@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func quadTintAlphaBlendsOverBackground() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let tex = PixelHarness.makeTexture(ctx.device, width: 2, height: 2, bgra: checker)
  let slot = renderer.textures.register(tex)
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    l.addQuad(QuadInstance(origin: .zero, size: SIMD2(16, 16), tint: SIMD4(1, 1, 1, 0.5), slot: slot))
  }
  #expect(near(px[2, 2], 128, 0, 0, tol: 3))
}

@Test func textureTableReusesFreedSlots() throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let t = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255])
  let a = table.register(t), b = table.register(t)
  #expect(a == 0 && b == 1)
  table.unregister(a)
  #expect(table.register(t) == 0)
}
