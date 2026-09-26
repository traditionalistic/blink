import Testing
@testable import Blink

private let body = Font(size: 17)
private func shape(_ s: String, _ spans: [TextSpan] = [], width: Float = .infinity, alignment: TextAlignment = .leading,
                   lineSpacing: Float = 0, reserve: SIMD2<Float> = .zero) -> ShapedText {
  TextShaper.shape(TextProps(s, font: body, spans: ContiguousArray(spans), alignment: alignment, lineSpacing: lineSpacing,
                             trailingReserve: reserve), maxWidth: width)
}
private let red = RGBA(r: 1, g: 0, b: 0, a: 1)

@Test func plainTextKeepsThePreviousShape() {
  let a = TextShaper.shape(TextProps("Привет, мир", font: body), maxWidth: .infinity)
  let b = shape("Привет, мир")
  #expect(a.size == b.size && a.glyphs.count == b.glyphs.count && b.colors.count == 1 && b.decorations.isEmpty && b.links.isEmpty)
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
