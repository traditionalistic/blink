import Testing
@testable import Blink

private func snapshot(_ paint: PaintProps, opacity: Float = 1,
                      frame: Rect = Rect(x: 1, y: 2, width: 30, height: 40)) -> FrameSnapshot {
  var s = FrameSnapshot()
  s.paint.append(paint)
  s.ops.append(.init(kind: .rect, node: 0, paint: 0, opacity: opacity, frame: frame))
  return s
}

@Test func rectOpBecomesFillInstanceWithOpacityApplied() {
  let s = snapshot(PaintProps(fill: RGBA(r: 1, g: 0, b: 0, a: 0.8), radii: SIMD4(repeating: 4),
                              borderColor: .white, borderWidth: 2), opacity: 0.5)
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 1 && list.items.count == 1)
  let r = list.rects[0]
  #expect(r.origin == SIMD2(1, 2) && r.size == SIMD2(30, 40) && r.radii == SIMD4(repeating: 4))
  #expect(r.color0 == SIMD4(1, 0, 0, 0.4) && r.color1 == r.color0 && r.style == 0)
  #expect(r.borderColor == SIMD4(1, 1, 1, 0.5) && r.borderWidth == 2 && r.blur == 0)
}

@Test func shadowIsEmittedBeforeFillAndGradientMapsAxis() {
  let s = snapshot(PaintProps(fill: .white, fill2: .black, gradientAxis: 2,
                              shadowColor: RGBA(r: 0, g: 0, b: 0, a: 0.5), shadowBlur: 3, shadowOffset: SIMD2(0, 2)))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 2)
  #expect(list.rects[0].blur == 3 && list.rects[0].origin == SIMD2(1, 4) && list.rects[0].color0 == SIMD4(0, 0, 0, 0.5))
  #expect(list.rects[1].blur == 0 && list.rects[1].style == 2 && list.rects[1].color1 == SIMD4(0, 0, 0, 1))
}

@Test func invisibleFillWithShadowOnlyEmitsShadow() {
  let s = snapshot(PaintProps(shadowColor: .black, shadowBlur: 2))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 1 && list.rects[0].blur == 2)
}

@Test func clipOpsMapToDisplayListClipStack() {
  var s = FrameSnapshot()
  s.paint.append(PaintProps(fill: .white))
  let clip = Rect(x: 10, y: 10, width: 20, height: 20)
  s.ops.append(.init(kind: .pushClip, node: 0, paint: -1, opacity: 1, frame: clip))
  s.ops.append(.init(kind: .rect, node: 1, paint: 0, opacity: 1, frame: Rect(x: 0, y: 0, width: 50, height: 50)))
  s.ops.append(.init(kind: .popClip, node: 0, paint: -1, opacity: 1, frame: clip))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.clips == [.infinite, clip] && list.items[0].clip == 1 && list.currentClip == .infinite)
}

@Test func buildReusesDisplayListCapacity() {
  let s = snapshot(PaintProps(fill: .white))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  let cap = list.rects.capacity
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.capacity == cap && list.rects.count == 1)
}

/// Экранные преобразования кадра (решение 4 плана 8): инстанс строки внутри прокрученного скролла под трансформом строки
/// попадает на экран туда же, куда его кладёт hit-test. Скролл 100×100, строки по 50 pt, строка 3 (op 150…200) ×0.5
/// вокруг центра (50, 175); сдвиг скролла 150 → образ на экране 25…75 × 12.5…37.5.
@Test func builderLoadsScreenTransformsWithScrollShift() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  var rows: [Int32] = []
  for _ in 0..<10 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)), paint: PaintProps(fill: .white))
    t.appendChild(r, to: s); rows.append(r)
  }
  t.setTransform(rows[3], Transform2D(scale: SIMD2(0.5, 0.5)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 150))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  var list = DisplayList()
  DisplayListBuilder.build(snap, into: &list)
  let op = try #require(snap.ops.first { $0.node == rows[3] && $0.kind == .rect })
  let inst = try #require(list.rects.first { $0.transform != 0 })
  #expect(inst.transform == UInt32(op.transform) && list.transforms.count == snap.transforms.count)
  let g = list.transforms[Int(inst.transform)]
  #expect(g.bounds(Rect(origin: inst.origin, size: inst.size)) == Rect(x: 25, y: 12.5, width: 50, height: 25))
  var manual = DisplayList()
  #expect(manual.addTransform(g) == 1 && manual.transforms == [.identity, g])
}

/// Глифы трансформированного текста несут индекс преобразования op'а (решение 4 плана 8): иначе текст под
/// `.rotationEffect` рисовался бы неповёрнутым поверх повёрнутого фона.
@Test func glyphQuadsCarryTheTransformIndex() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let text = t.makeText(TextProps("Hello", font: Font(size: 17)))
  t.appendChild(text, to: root)
  t.setTransform(text, Transform2D(rotation: .pi / 6))
  t.layout(root: root, constraints: .tight(SIMD2(200, 100)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(200, 100), into: &snap)
  let op = try #require(snap.ops.first { $0.kind == .text })
  var list = DisplayList()
  DisplayListBuilder.build(snap, scale: 2, glyphs: atlas, into: &list)
  #expect(op.transform == 1 && list.quads.count == 5)
  #expect(list.quads.allSatisfy { $0.transform == UInt32(op.transform) })
}

private func textOpWithDecorations(_ shaped: ShapedText, opacity: Float = 1) -> FrameSnapshot {
  var s = FrameSnapshot()
  s.texts.append(FrameSnapshot.TextRun(shaped: shaped, color: .white))
  s.ops.append(.init(kind: .text, node: 0, paint: 0, opacity: opacity, frame: Rect(origin: .zero, size: shaped.size)))
  return s
}

/// Без атласа (решение 4 плана 15): квадов глифов нет вовсе, но оформление — обычные прямоугольники, они не зависят
/// от готовности атласа (headless-тесты, сравнение только по DisplayList).
@Test func spanDecorationsAreRectsEvenWithoutAGlyphAtlas() {
  let red = RGBA(r: 1, g: 0, b: 0, a: 1)
  let shaped = TextShaper.shape(TextProps("ab", font: Font(size: 17),
                                          spans: ContiguousArray([TextSpan(range: 0..<1, attributes: TextAttributes(background: red)),
                                                                  TextSpan(range: 1..<2, attributes: TextAttributes(underline: true))])),
                                maxWidth: .infinity)
  var list = DisplayList()
  DisplayListBuilder.build(textOpWithDecorations(shaped), into: &list)
  #expect(list.quads.isEmpty && list.rects.count == 2)
  #expect(list.rects[0].radii == SIMD4(repeating: 2) && list.rects[1].radii == .zero)   // фон скруглён, линия — нет
}

/// Порядок примитивов одного op'а `.text` (решение 4 плана 15): фон спана — до квадов глифов, подчёркивание — после.
/// Индексы в `list.items` — painter's order, по образцу `clipOpsMapToDisplayListClipStack`.
@Test func spanBackgroundPrecedesGlyphQuadsAndUnderlineFollows() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  let red = RGBA(r: 1, g: 0, b: 0, a: 1)
  let shaped = TextShaper.shape(TextProps("ab", font: Font(size: 17),
                                          spans: ContiguousArray([TextSpan(range: 0..<1, attributes: TextAttributes(background: red)),
                                                                  TextSpan(range: 1..<2, attributes: TextAttributes(underline: true))])),
                                maxWidth: .infinity)
  var list = DisplayList()
  DisplayListBuilder.build(textOpWithDecorations(shaped), glyphs: atlas, into: &list)
  #expect(list.rects.count == 2 && list.quads.count == 2)   // «ab» — 2 глифа
  let kinds = list.items.map(\.kind)
  #expect(kinds.first == .rect && kinds.last == .rect)
  #expect(kinds.dropFirst().dropLast().allSatisfy { $0 == .quad })
}

/// opacity op'а умножает альфу оформления так же, как альфу заливки (решение 4 плана 15): фон — цвет спана,
/// подчёркивание без своего цвета — цвет текста (индекс палитры 0).
@Test func opacityMultipliesDecorationAlpha() {
  let red = RGBA(r: 1, g: 0, b: 0, a: 1)
  let shaped = TextShaper.shape(TextProps("ab", font: Font(size: 17),
                                          spans: ContiguousArray([TextSpan(range: 0..<1, attributes: TextAttributes(background: red)),
                                                                  TextSpan(range: 1..<2, attributes: TextAttributes(underline: true))])),
                                maxWidth: .infinity)
  var list = DisplayList()
  DisplayListBuilder.build(textOpWithDecorations(shaped, opacity: 0.5), into: &list)
  #expect(list.rects.count == 2)
  #expect(list.rects[0].color0 == SIMD4(1, 0, 0, 0.5))   // фон: красный спана × opacity
  #expect(list.rects[1].color0 == SIMD4(1, 1, 1, 0.5))   // подчёркивание: белый текста (paint.fill) × opacity
}

/// Линии оформления — к пикселям (решение M7 финальной волны плана 15): при дробном origin текста y и толщина
/// подчёркивания — целые пиксели @3x, от того же снапнутого origin, что и глифы; фон — как был (дробный).
@Test func underlineIsSnappedToDevicePixelsFromTheSnappedTextOrigin() {
  let shaped = TextShaper.shape(TextProps("ab", font: Font(size: 17),
                                          spans: ContiguousArray([TextSpan(range: 0..<2, attributes: TextAttributes(underline: true))])),
                                maxWidth: .infinity)
  let u = shaped.decorations.first { $0.kind == .underline }!
  var s = FrameSnapshot()
  s.texts.append(FrameSnapshot.TextRun(shaped: shaped, color: .white))
  s.ops.append(.init(kind: .text, node: 0, paint: 0, opacity: 1, frame: Rect(origin: SIMD2(0.4, 10.3), size: shaped.size)))
  var list = DisplayList()
  DisplayListBuilder.build(s, scale: 3, into: &list)
  let r = list.rects[0]
  let y = r.origin.y * 3, h = r.size.y * 3
  #expect(abs(y - y.rounded()) < 0.001 && abs(h - h.rounded()) < 0.001 && h.rounded() >= 1)
  #expect(abs(y - (31 + (u.rect.origin.y * 3).rounded())) < 0.001)   // 31 — снапнутый origin 10.3 · 3
  #expect(abs(r.origin.x - (1.0 / 3 + u.rect.origin.x)) < 0.001)       // x — от снапнутого origin 0.4 · 3 → 1 px
}

@Test func snapshotSourceSkipsUnchangedGeneration() {
  let src = SnapshotSource(clearColor: .white)
  var frame = FrameBatches()
  #expect(src.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) == false)   // generation 0 == начальный lastGeneration
  var s = snapshot(PaintProps(fill: .white)); s.generation = 1
  src.publish(s)
  #expect(src.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) == true && frame.rects.count == 1)
  #expect(src.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) == false)
  s.generation = 2; src.publish(s)
  #expect(src.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) == true)
  #expect(src.clearColor == .white)
}

/// Id градиента вне таблицы снимка (решение M2 финальной волны плана 19): императивный `PaintProps.gradient`, чей
/// заголовок со всеми стопами не лежит в таблице (за концом, на стопе, таблица короче), — путь двух цветов: style без
/// индекса таблицы, color1 — fill2. Иначе шейдер читал бы за концом буфера.
@Test func gradientIDOutsideTheTableFallsBackToTwoColors() {
  var t = RenderTree()
  let id = t.internGradient(_GradientEntry(stops: Gradient(colors: [.white, .black, .white]).stops, radial: .zero))
  func rect(_ gradient: Int32, table: ContiguousArray<GradientStop>? = nil) -> RectInstance {
    var s = snapshot(PaintProps(fill: .white, fill2: .black, gradientAxis: 1, gradient: gradient))
    s.gradients = table ?? t.gradients   // заголовок 0, стопы 1–3
    var list = DisplayList()
    DisplayListBuilder.build(s, into: &list)
    return list.rects[0]
  }
  #expect(id == 1 && rect(1).style >> 8 == 1 && rect(1).color1 == SIMD4(1, 1, 1, 1))
  for bad in [rect(3), rect(5), rect(99), rect(-1), rect(1, table: ContiguousArray(t.gradients.dropLast()))] {
    #expect(bad.style == 1 && bad.color1 == RGBA.black.simd)
  }
}
