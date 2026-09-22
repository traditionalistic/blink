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
  // Глиф шире атласа — отказ, но это не заполнение: иначе настоящее заполнение потом не залогируется.
  #expect(atlas.allocate(GlyphAtlas.size + 1, 1) == nil && !atlas.full)
  #expect(atlas.allocate(10, GlyphAtlas.size) == nil && atlas.full)   // по высоте уже не влезает — вот это full
}

/// Один текстовый op через DisplayListBuilder — как в кадре (build сам зовёт prepare и place).
private func buildText(_ shaped: ShapedText, scale: Float, atlas: GlyphAtlas, into list: inout DisplayList) {
  var snap = FrameSnapshot()
  snap.ops.append(FrameSnapshot.Op(kind: .text, node: 0, paint: 0, opacity: 1, frame: Rect(origin: .zero, size: shaped.size)))
  snap.texts.append(FrameSnapshot.TextRun(shaped: shaped, color: .white))
  DisplayListBuilder.build(snap, scale: scale, glyphs: atlas, into: &list)
}

/// Исчерпанный атлас не роняет кадр и не молчит: глифы просто не рисуются, но их считает droppedGlyphs
/// (без него текст пропадал бы частями без единого сигнала).
@Test func fullAtlasDropsGlyphsAndCountsThem() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  atlas.prepare(scale: 1)
  #expect(atlas.allocate(GlyphAtlas.size, GlyphAtlas.size) != nil)   // одна полка во весь атлас: места больше нет
  let shaped = TextShaper.shape(TextProps("Hello", font: Font(size: 17)), maxWidth: .infinity)
  var list = DisplayList()
  buildText(shaped, scale: 1, atlas: atlas, into: &list)
  #expect(shaped.glyphs.count == 5 && list.quads.isEmpty)
  #expect(atlas.full && atlas.droppedGlyphs == shaped.glyphs.count)
}

/// Смена scale протухает размещение на ShapedText: тот же текст перекладывается по крупнее растеризованным
/// глифам — иначе на экране остался бы мыльный атлас предыдущего scale.
@Test func placementIsRecomputedAfterScaleChange() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  let shaped = TextShaper.shape(TextProps("Hello", font: Font(size: 17)), maxWidth: .infinity)
  var list = DisplayList()
  buildText(shaped, scale: 2, atlas: atlas, into: &list)
  let at2 = Array(list.quads)
  let epoch2 = atlas.epoch
  buildText(shaped, scale: 3, atlas: atlas, into: &list)
  let at3 = Array(list.quads)
  #expect(at2.count == shaped.glyphs.count && at3.count == at2.count && atlas.epoch != epoch2)
  // uv — доля от 2048², то есть прямо размер битмапа: при scale 3 глиф растеризован крупнее.
  #expect(at3[0].uv1.x - at3[0].uv0.x > at2[0].uv1.x - at2[0].uv0.x)
  #expect(at3[0].uv1.y - at3[0].uv0.y > at2[0].uv1.y - at2[0].uv0.y)
  // Размер квада — в points: тот же глиф, ±пиксель запаса под AA.
  #expect(abs(at3[0].size.x - at2[0].size.x) < 1 && abs(at3[0].size.y - at2[0].size.y) < 1)
}

/// Два атласа (два Renderer'а) на один ShapedText: эпохи уникальны на процесс, поэтому каждый кадр несёт
/// slot и uv своего атласа, а не чужое размещение.
@Test func twoAtlasesEachPlaceTheSameTextThemselves() throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)        // общая таблица: слоты атласов заведомо разные
  let a = GlyphAtlas(device: ctx.device, textures: table)
  let b = GlyphAtlas(device: ctx.device, textures: table)
  a.prepare(scale: 2)
  b.prepare(scale: 2)
  #expect(b.allocate(300, 40) != nil)                 // b упакован иначе: тот же глиф ляжет не туда, где в a
  let shaped = TextShaper.shape(TextProps("Hello", font: Font(size: 17)), maxWidth: .infinity)
  var list = DisplayList()
  buildText(shaped, scale: 2, atlas: a, into: &list)
  let inA = Array(list.quads)
  buildText(shaped, scale: 2, atlas: b, into: &list)
  let inB = Array(list.quads)
  buildText(shaped, scale: 2, atlas: a, into: &list)
  let backInA = Array(list.quads)
  #expect(a.slot != b.slot)
  #expect(inA.allSatisfy { $0.slot == a.slot } && inB.allSatisfy { $0.slot == b.slot })
  #expect(inA[0].uv0 != inB[0].uv0)
  #expect(backInA.map(\.uv0) == inA.map(\.uv0) && backInA.allSatisfy { $0.slot == a.slot })
}
