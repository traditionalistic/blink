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

@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func mixedRectAndQuadInOneEncode() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let tex = PixelHarness.makeTexture(ctx.device, width: 2, height: 2, bgra: checker)
  let slot = renderer.textures.register(tex)
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(8, 16), color0: SIMD4(1, 0, 0, 1)))   // opaque pass
    l.addQuad(QuadInstance(origin: SIMD2(8, 0), size: SIMD2(8, 16), slot: slot))            // transparent pass
    l.addRect(RectInstance(origin: .zero, size: SIMD2(8, 16), color0: SIMD4(1, 1, 1, 0.5)))
  }
  #expect(near(px[3, 8], 255, 128, 128, a: 255, tol: 3))
  // uv растёт вправо/вниз, текстура 2x2 с linear + clamp_to_edge: чистый TR-тексель (зелёный)
  // только при uv >= 0.75 по x и <= 0.25 по y, то есть x >= 14 и y <= 3 внутри квада 8x16.
  // px[12,4] лежит между текселями (uv 0.5625, 0.28125) и даёт билинейную смесь (100, 159, 16),
  // а не чистый зелёный — поэтому проба на [14,2].
  #expect(near(px[14, 2], 0, 255, 0))
}

/// Квад 8×8 с центром (8, 8), ×2: шахматка растягивается на весь таргет 16×16.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func scaledQuadCoversItsImage() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let slot = renderer.textures.register(PixelHarness.makeTexture(ctx.device, width: 2, height: 2, bgra: checker))
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    let k = l.addTransform(Transform2D(scale: SIMD2(2, 2)).affine(in: Rect(x: 4, y: 4, width: 8, height: 8)))
    l.addQuad(QuadInstance(origin: SIMD2(4, 4), size: SIMD2(8, 8), slot: slot, transform: k))
  }
  #expect(near(px[1, 1], 255, 0, 0))
  #expect(near(px[14, 1], 0, 255, 0))
  #expect(near(px[14, 14], 255, 255, 255))
}

@Test func textureTableReusesFreedSlots() throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let t = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255])
  let a = table.register(t), b = table.register(t)
  #expect(a == 0 && b == 1)
  table.retire(a, frame: 1)
  table.recycle(frame: 1 + TextureTable.reuseDelay)   // слот возвращается только через reuseDelay кадров
  #expect(table.register(t) == 0)
}

/// Самая частая реальная композиция — текст или картинка поверх непрозрачной карточки: rect уходит в opaque-проход
/// с записью depth, quad — во второй, только с тестом. Неверный depth или порядок проходов срезал бы quad,
/// а соседний тест ставит их рядом, не внахлёст, и этого не видит.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func quadDrawsOverOpaqueRect() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let green = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 255, 0, 255])
  let slot = renderer.textures.register(green)
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: SIMD4(1, 0, 0, 1)))   // непрозрачная карточка
    l.addQuad(QuadInstance(origin: SIMD2(4, 4), size: SIMD2(8, 8), slot: slot))              // «текст» на ней
  }
  #expect(near(px[8, 8], 0, 255, 0))   // quad поверх непрозрачного rect
  #expect(near(px[1, 1], 255, 0, 0))   // вне quad — карточка
}

/// Residual round (пункт 7): quad_fragment клампил слот в MSL как `min(q.slot, 63u)` — на capacity 256
/// это больше не no-op, а либо чужая картинка (слоты 64…255 читались бы как 63), либо чтение
/// gpuResourceID вытесненного слота. Слот 70 (после 70 предварительно занятых слотов 0..<70) — за пределами
/// старого клампа 63, но далеко в пределах нынешней capacity 256.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func quadSamplesTextureInSlotAbove64() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let black = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255])
  for _ in 0..<70 { _ = renderer.textures.register(black) }        // слоты 0..<70 заняты чёрным
  let green = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 255, 0, 255])
  let slot = renderer.textures.register(green)                     // слот 70 — за старым клампом 63
  #expect(slot >= 64)
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    l.addQuad(QuadInstance(origin: .zero, size: SIMD2(16, 16), slot: slot))
  }
  #expect(near(px[8, 8], 0, 255, 0))   // под старым min(_, 63u) это был бы слот 63 — чёрный, не зелёный
}
