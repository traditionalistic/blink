import Testing
import CoreText
import Foundation
@testable import Blink

private let body = Font(size: 17)
private func shape(_ s: String, _ spans: [TextSpan] = [], width: Float = .infinity, alignment: TextAlignment = .leading,
                   lineSpacing: Float = 0, reserve: SIMD2<Float> = .zero, maxLines: Int32 = 0, rtl: Bool = false) -> ShapedText {
  TextShaper.shape(TextProps(s, font: body, maxLines: maxLines, rightToLeft: rtl, spans: ContiguousArray(spans),
                             alignment: alignment, lineSpacing: lineSpacing, trailingReserve: reserve), maxWidth: width)
}
/// x первого глифа символа c (id сверяется в шрифте самого глифа).
private func x(of c: Character, in t: ShapedText) -> Float {
  t.glyphs.first { g in
    var u = Array(String(c).utf16), id = CGGlyph(0)
    CTFontGetGlyphsForCharacters(FontTable.shared.entry(g.font).font, &u, &id, 1)
    return g.id == id
  }!.position.x
}
/// UTF-16 диапазон подстроки.
private func u16(_ s: String, _ sub: String) -> Range<Int> {
  let r = s.range(of: sub)!
  return s.utf16.distance(from: s.utf16.startIndex, to: r.lowerBound)..<s.utf16.distance(from: s.utf16.startIndex, to: r.upperBound)
}
private let red = RGBA(r: 1, g: 0, b: 0, a: 1)

/// Оракул — CoreText напрямую, как прежний простой путь: позиции глифов строки и типографские размеры, округлённые вверх.
/// Спан без смены шрифта (цвет, ссылка) шейпинг не меняет.
@Test func plainTextKeepsThePreviousShape() {
  let text = "Привет, мир"
  let attrs = [kCTFontAttributeName as NSAttributedString.Key: FontTable.shared.ctFont(for: body)]
  let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
  var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
  let w = Float(CTLineGetTypographicBounds(line, &asc, &desc, &lead) - CTLineGetTrailingWhitespaceWidth(line))
  var xs: [Float] = []
  for run in CTLineGetGlyphRuns(line) as! [CTRun] {
    var pos = [CGPoint](repeating: .zero, count: CTRunGetGlyphCount(run))
    CTRunGetPositions(run, CFRange(), &pos)
    xs += pos.map { Float($0.x) }
  }
  let b = shape(text)
  #expect(b.size == SIMD2(w.rounded(.up), (Float(asc) + Float(desc + lead)).rounded(.up)) && b.glyphs.map(\.position.x) == xs)
  #expect(b.colors.count == 1 && b.decorations.isEmpty && b.links.isEmpty && b.glyphs.allSatisfy { $0.color == 0 })
  let colored = shape(text, [TextSpan(range: 0..<6, attributes: TextAttributes(color: red, link: "x"))])
  #expect(colored.size == b.size && colored.glyphs.map(\.position) == b.glyphs.map(\.position))
}

@Test func boldSpanUsesAHeavierFontAndIsWider() {
  let plain = shape("aaaa")
  let bold = shape("aaaa", [TextSpan(range: 0..<4, attributes: TextAttributes(weight: 700))])
  #expect(bold.size.x > plain.size.x && bold.glyphs[0].font != plain.glyphs[0].font)
}

@Test func italicAndMonospacedGetTheirOwnFonts() {
  let s = shape("ab", [TextSpan(range: 0..<1, attributes: TextAttributes(italic: true)),
                       TextSpan(range: 1..<2, attributes: TextAttributes(monospaced: true))])
  let base = shape("ab")
  #expect(s.glyphs[0].font != base.glyphs[0].font && s.glyphs[1].font != base.glyphs[1].font && s.glyphs[0].font != s.glyphs[1].font)
}

@Test func coloredSpanIndexesThePalette() {
  let s = shape("abc", [TextSpan(range: 1..<2, attributes: TextAttributes(color: red))])
  #expect(s.glyphs.map(\.color) == [0, 1, 0] && s.colors.count == 2 && s.colors[1] == red)
}

/// underlineColor/strikethroughColor (Task 3 плана 15, `Text.underline(_:color:)`) — своя линия, отдельно от цвета текста.
@Test func underlineAndStrikethroughColorOverrideTheTextColor() {
  let blue = RGBA(r: 0, g: 0, b: 1, a: 1)
  let s = shape("ab", [TextSpan(range: 0..<1, attributes: TextAttributes(color: red, underline: true, underlineColor: blue)),
                       TextSpan(range: 1..<2, attributes: TextAttributes(strikethrough: true, strikethroughColor: blue))])
  let u = s.decorations.first { $0.kind == .underline }!, st = s.decorations.first { $0.kind == .strikethrough }!
  #expect(s.colors[Int(u.color)] == blue && s.colors[Int(st.color)] == blue)
  // Без явного цвета линии — как раньше, цвет текста спана (или его отсутствие → 0, окружение).
  let plain = shape("a", [TextSpan(range: 0..<1, attributes: TextAttributes(color: red, underline: true))])
  #expect(plain.decorations[0].color == plain.glyphs[0].color)
}

@Test func backgroundUnderlineAndStrikethroughBecomeDecorations() {
  let s = shape("abcdef", [TextSpan(range: 0..<2, attributes: TextAttributes(background: red)),
                           TextSpan(range: 2..<4, attributes: TextAttributes(underline: true)),
                           TextSpan(range: 4..<6, attributes: TextAttributes(strikethrough: true))])
  let kinds = s.decorations.map(\.kind)
  #expect(kinds.contains(.background) && kinds.contains(.underline) && kinds.contains(.strikethrough))
  let bg = s.decorations.first { $0.kind == .background }!
  #expect(bg.rect.origin.x == 0 && bg.rect.size.y > 10 && bg.color == 1)
  let u = s.decorations.first { $0.kind == .underline }!
  #expect(u.rect.origin.x > bg.rect.maxX - 1 && u.rect.size.y < 3 && u.color == 0)
}

@Test func aWrappedLinkGivesOneRectPerLine() {
  let text = "см. https://example.com/very/long/path/that/wraps"
  let s = shape(text, [TextSpan(range: 4..<text.utf16.count, attributes: TextAttributes(link: "https://example.com"))], width: 120)
  #expect(s.linkTargets == ["https://example.com"] && s.links.count >= 2 && s.links.allSatisfy { $0.link == 0 })
  #expect(s.links[1].rect.origin.y > s.links[0].rect.origin.y)
}

@Test func centerAndTrailingAlignLinesInsideTheBlock() {
  let text = "длинная первая строка\nкороткая"
  let l = shape(text), c = shape(text, alignment: .center), t = shape(text, alignment: .trailing)
  let lastLeading = l.glyphs.last!.position.x, lastCenter = c.glyphs.last!.position.x, lastTrailing = t.glyphs.last!.position.x
  #expect(lastLeading < lastCenter && lastCenter < lastTrailing)
  #expect(abs((lastCenter - lastLeading) * 2 - (lastTrailing - lastLeading)) < 1)
}

@Test func lineSpacingAddsBetweenLinesOnly() {
  let one = shape("a"), two = shape("a\nb"), spaced = shape("a\nb", lineSpacing: 6)
  #expect(spaced.size.y == two.size.y + 6 && shape("a", lineSpacing: 6).size.y == one.size.y)
}

@Test func trailingReserveFitsOnTheLastLineOrAddsALine() {
  let plain = shape("ок", width: 200)
  let fits = shape("ок", width: 200, reserve: SIMD2(40, 14))
  #expect(fits.size.y == plain.size.y && fits.size.x >= plain.lastLineWidth + 40)
  let full = shape("очень длинное сообщение до края", width: 200)
  let wraps = shape("очень длинное сообщение до края", width: full.lastLineWidth + 10, reserve: SIMD2(40, 14))
  #expect(wraps.size.y > shape("очень длинное сообщение до края", width: full.lastLineWidth + 10).size.y)
}

/// Хвост в строке — у её trailing-края: выравнивание не заводит на него текст (LTR — резерв справа, RTL — слева),
/// оформление строки едет вместе с глифами.
@Test func alignedLastLineLeavesTheReserveFree() {
  let text = "длинная первая строка\nок"
  let underline = [TextSpan(range: 22..<24, attributes: TextAttributes(underline: true))]
  func last(_ a: TextAlignment, rtl: Bool) -> (x0: Float, x1: Float, width: Float, underline: Float) {
    let s = TextShaper.shape(TextProps(text, font: body, rightToLeft: rtl, spans: ContiguousArray(underline), alignment: a,
                                       trailingReserve: SIMD2(40, 14)), maxWidth: .infinity)
    let x0 = s.glyphs[s.glyphs.count - 2].position.x
    return (x0, x0 + s.lastLineWidth, s.size.x, s.decorations[0].rect.origin.x)
  }
  let t = last(.trailing, rtl: false), l = last(.leading, rtl: true), r = last(.trailing, rtl: true)
  #expect(abs(t.x1 - (t.width - 40)) < 1 && abs(l.x1 - l.width) < 1 && abs(r.x0 - 40) < 1)
  #expect(abs(t.underline - t.x0) < 0.5 && abs(l.underline - l.x0) < 0.5 && abs(r.underline - r.x0) < 0.5)
}

/// Кусок спана встречного направления (URL в абзаце на иврите, иврит в латинском) — прямоугольник по его глифам.
@Test func aSpanAgainstTheParagraphDirectionKeepsItsRect() {
  let t = "שלום https://x.com עולם", r = u16(t, "https://x.com"), url = shape("https://x.com").lastLineWidth
  for rtl in [false, true] {
    let s = shape(t, [TextSpan(range: r, attributes: TextAttributes(underline: true, link: "u"))], rtl: rtl)
    #expect(s.links.count == 1 && abs(s.links[0].rect.size.x - url) < 2 && abs(s.links[0].rect.origin.x - x(of: "h", in: s)) < 0.01)
    #expect(s.decorations.count == 1 && s.decorations[0].rect.origin.x == s.links[0].rect.origin.x)
  }
  let h = "abc אבג def", word = shape("אבג").lastLineWidth
  let s = shape(h, [TextSpan(range: u16(h, "אבג"), attributes: TextAttributes(background: red, link: "h"))])
  #expect(s.links.count == 1 && abs(s.links[0].rect.size.x - word) < 2 && abs(s.decorations[0].rect.size.x - word) < 2)
}

/// Усечение по maxLines: скрытые символы глифов не имеют — ни оформления, ни ссылки; «…» ничьим куском не становится.
@Test func truncatedTextCoversOnlyVisibleGlyphs() {
  let t = "aaaa bbbb cccc dddd eeee ffff gggg"
  func link(_ r: Range<Int>) -> ShapedText {
    shape(t, [TextSpan(range: r, attributes: TextAttributes(background: red, link: "l"))], width: 90, maxLines: 1)
  }
  let hidden = link(u16(t, "gggg"))
  #expect(hidden.links.isEmpty && hidden.decorations.isEmpty)
  let visible = shape(t, width: 90, maxLines: 1).glyphs.count - 1   // видимые символы (ASCII: глиф на символ) без «…»
  let atCut = link(visible..<t.utf16.count)                          // «…» несёт индекс первого скрытого — этого спана
  #expect(atCut.links.isEmpty && atCut.decorations.isEmpty)
  let partial = link(2..<visible + 2), ellipsis = partial.glyphs.last!.position.x
  #expect(partial.links.count == 1 && abs(partial.links[0].rect.origin.x - partial.glyphs[2].position.x) < 0.01)
  #expect(partial.links[0].rect.maxX <= ellipsis + 0.01 && partial.links[0].rect.maxX > ellipsis - 20)
}

@Test func negativeLineSpacingActsAsZero() {
  #expect(shape("a\nb", lineSpacing: -100).size.y == shape("a\nb").size.y)
}

/// Хвост при усечении по maxLines встаёт в последнюю строку: «…» — под ширину без резерва.
@Test func truncatedLastLineMakesRoomForTheReserve() {
  let s = shape("aaaa bbbb cccc dddd", width: 90, reserve: SIMD2(40, 14), maxLines: 1)
  #expect(s.lineCount == 1 && s.size.y == shape("a").size.y && s.lastLineWidth + 40 <= 90 && s.size.x <= 90)
}

/// Решение контроллера: цели ссылок — в порядке первого появления, одинаковые строки — один индекс.
@Test func linkTargetsFollowFirstAppearance() {
  let s = shape("b a b c", [TextSpan(range: 0..<1, attributes: TextAttributes(link: "B")),
                            TextSpan(range: 2..<3, attributes: TextAttributes(link: "A")),
                            TextSpan(range: 4..<5, attributes: TextAttributes(link: "B")),
                            TextSpan(range: 6..<7, attributes: TextAttributes(link: "C"))])
  #expect(s.linkTargets == ["B", "A", "C"] && s.links.map(\.link) == [0, 1, 0, 2])
}

@Test func resolvedFontKeepsItalicAndDesign() {
  let f = Font.system(.body, italic: true, design: .monospaced).resolved(for: .accessibility5)
  #expect(f.italic && f.design == .monospaced && f.textStyle == nil)
}

@Test func lastLineWidthExcludesTrailingWhitespace() {
  #expect(shape("ok   ").lastLineWidth == shape("ok").lastLineWidth && shape("ok\n").lastLineWidth == shape("ok").lastLineWidth)
}

/// RenderTree.sameProps сравнивает поля TextProps списком: новое поле без правки там — устаревший шейпинг.
@Test func renderTreeComparesEveryTextPropsField() {
  #expect(Mirror(reflecting: TextProps("")).children.count == 8)
}

/// lineLimit и жёсткие переносы (решение M1 финальной волны плана 15): последняя разрешённая строка кончается на конце
/// своего абзаца и получает «…», если дальше есть текст; глифов следующих абзацев нет. Оракул — тот же текст, где
/// «…» уже стоит на месте остатка.
@Test func lineLimitEndsTheLastLineAtItsParagraphWithAnEllipsis() {
  let oracle = shape("первая\nвторая\u{2026}").glyphs.map(\.id)
  for width: Float in [.infinity, 300] {
    let s = shape("первая\nвторая\nтретья", width: width, maxLines: 2)
    #expect(s.lineCount == 2 && s.glyphs.map(\.id) == oracle, "width \(width)")
  }
  // После абзаца только переносы — скрывать нечего, «…» нет.
  let tail = shape("первая\nвторая\n\n", maxLines: 2)
  #expect(tail.lineCount == 2 && !tail.glyphs.contains { $0.id == oracle.last })
}

/// Подсветка поверх спанов разного начертания (решение M2 финальной волны плана 15): куски одного цвета вплотную на
/// одной строке — один прямоугольник, без зазубрин на стыках.
@Test func abuttingHighlightPiecesMergeIntoOneRect() {
  let yellow = RGBA(r: 1, g: 1, b: 0, a: 1)
  let t = (Text("поиск ") + Text("совпа").bold() + Text("дение")).highlight(yellow)
  let s = TextShaper.shape(TextProps(t.string, font: body, spans: t.spans), maxWidth: .infinity)
  let bgs = s.decorations.filter { $0.kind == .background }
  #expect(t.spans.count == 3 && bgs.count == 1)
  #expect(bgs.first?.rect.origin.x == 0 && abs((bgs.first?.rect.maxX ?? 0) - s.lastLineWidth) < 0.01)
}

/// Квантование (аудит памяти плана 15): 1000 разных Float-весов спанов дают не больше 9 шрифтов (шаг CSS 100…900) —
/// без него CoreText заводит ~950 разных CTFont, и FontTable (только растёт) их все держит.
@Test func spanWeightsAreQuantizedToCSSSteps() {
  let n = 1000
  let spans = (0..<n).map { TextSpan(range: $0..<($0 + 1), attributes: TextAttributes(weight: 100 + Float($0) * 0.8)) }
  let s = shape(String(repeating: "a", count: n), spans)
  #expect(Set(s.glyphs.map(\.font)).count <= 9)
  let half = shape("ab", [TextSpan(range: 0..<1, attributes: TextAttributes(size: 20.2)),
                          TextSpan(range: 1..<2, attributes: TextAttributes(size: 19.9))])
  #expect(half.glyphs[0].font == half.glyphs[1].font)   // оба — 20 pt
}

/// Хэш `TextProps` — по дешёвым полям, `==` — точный (аудит производительности плана 15): спаны разных атрибутов с
/// тем же числом — разные ключи TextCache, два шейпинга.
@Test func textCacheTellsApartSpansOfTheSameCount() {
  var cache = TextCache()
  let a = TextProps("ab", font: body, spans: [TextSpan(range: 0..<1, attributes: TextAttributes(link: "a"))])
  let b = TextProps("ab", font: body, spans: [TextSpan(range: 0..<1, attributes: TextAttributes(link: "b"))])
  #expect(a.hashValue == b.hashValue && a != b)
  let sa = cache.shaped(a, maxWidth: .infinity), sb = cache.shaped(b, maxWidth: .infinity)
  #expect(cache.misses == 2 && sa.linkTargets == ["a"] && sb.linkTargets == ["b"])
  _ = cache.shaped(a, maxWidth: .infinity)
  #expect(cache.misses == 2)
}
