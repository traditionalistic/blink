import Testing
import Metal
import CoreText
@testable import Blink

@Test func atlasPacksRasterizesAndCaches() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  atlas.prepare(scale: 2)
  let font = FontTable.shared.slot(for: Font(size: 17))
  var g: CGGlyph = 0
  var ch: [UniChar] = [66]   // "B"
  CTFontGetGlyphsForCharacters(FontTable.shared.entry(font).font, &ch, &g, 1)
  let a = try #require(atlas.resolve(font: font, glyph: g, sub: 0))
  let b = try #require(atlas.resolve(font: font, glyph: g, sub: 0))
  let c = try #require(atlas.resolve(font: font, glyph: g, sub: 1))
  #expect(a.uv0 == b.uv0 && a.uv0 != c.uv0)                                       // кэш по ключу; другой субпиксель — другая запись
  #expect(a.size.x > 10 && a.size.y > 15 && a.uv1.x > a.uv0.x && a.uv1.y > a.uv0.y && a.uv1.x <= 1 && a.uv1.y <= 1)
  #expect(a.offset.y < 0 && !a.isColor)                                            // верх битмапа выше baseline
  // Под глифом в буфере есть непрозрачные пиксели (белые, premultiplied → B == A).
  let side = Float(GlyphAtlas.size), bpr = atlas.bytesPerRow
  let px = Int(a.uv0.x * side), py = Int(a.uv0.y * side)
  let p = atlas.buffer.contents().assumingMemoryBound(to: UInt8.self)
  var ink = 0, white = true
  for y in 0..<Int(a.size.y) {
    for x in 0..<Int(a.size.x) {
      let i = (py + y) * bpr + (px + x) * 4
      if p[i + 3] > 0 { ink += 1; white = white && p[i] == p[i + 3] && p[i + 2] == p[i + 3] }
    }
  }
  #expect(ink > 50 && white)
  let epoch = atlas.epoch
  atlas.prepare(scale: 3)                                                          // смена scale — сброс, эпоха новая
  let big = try #require(atlas.resolve(font: font, glyph: g, sub: 0))
  #expect(atlas.epoch != epoch && big.size.x > a.size.x && big.uv0 == a.uv0)     // упаковка с нуля: тот же угол
}

@Test func atlasDrawsColorEmoji() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  atlas.prepare(scale: 2)
  let s = TextShaper.shape(TextProps("👋", font: Font(size: 17)), maxWidth: .infinity)
  let g = s.glyphs[0]
  let e = try #require(atlas.resolve(font: g.font, glyph: g.id, sub: 0))
  #expect(e.isColor)
  let side = Float(GlyphAtlas.size), bpr = atlas.bytesPerRow
  let px = Int(e.uv0.x * side), py = Int(e.uv0.y * side)
  let p = atlas.buffer.contents().assumingMemoryBound(to: UInt8.self)
  var colored = 0
  for y in 0..<Int(e.size.y) {
    for x in 0..<Int(e.size.x) {
      let i = (py + y) * bpr + (px + x) * 4
      if p[i + 3] > 0 && (p[i] != p[i + 1] || p[i + 1] != p[i + 2]) { colored += 1 }
    }
  }
  #expect(colored > 50)
}

@Test func atlasOpensNewShelfAndReportsFull() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  atlas.prepare(scale: 1)
  #expect(atlas.allocate(GlyphAtlas.size - 10, 20) != nil)
  let second = try #require(atlas.allocate(20, 30))          // не влезает в первую полку → новая под ней
  #expect(second.x == 0 && second.y == 20)
  #expect(atlas.allocate(GlyphAtlas.size + 1, 1) == nil && atlas.full)
}
