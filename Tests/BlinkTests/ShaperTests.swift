import Testing
import CoreText
@testable import Blink

@Test func singleLineHasWidthAndOneBaseline() {
  let s = TextShaper.shape(TextProps("Hello", font: Font(size: 17)), maxWidth: .infinity)
  #expect(s.lineCount == 1 && s.glyphs.count == 5 && s.size.x > 20 && s.size.y >= 17 && s.wrapWidth == .infinity)
  #expect(s.glyphs[0].position.x == 0 && s.glyphs[4].position.x > s.glyphs[3].position.x)
  #expect(s.glyphs.allSatisfy { $0.position.y == s.glyphs[0].position.y })
  #expect(s.glyphs[0].position.y > 0 && s.glyphs[0].position.y < s.size.y)   // baseline внутри строки, y вниз
}

@Test func wrapsAtMaxWidth() {
  let p = TextProps("one two three four five six", font: Font(size: 17))
  let free = TextShaper.shape(p, maxWidth: .infinity)
  let narrow = TextShaper.shape(p, maxWidth: free.size.x / 2)
  #expect(narrow.lineCount >= 2 && narrow.size.x <= free.size.x / 2 + 1 && narrow.size.y > free.size.y)
  #expect(narrow.glyphs.count == free.glyphs.count && narrow.wrapWidth == free.size.x / 2)   // перенос не теряет глифов
}

@Test func lineLimitTruncatesWithEllipsis() {
  let p = TextProps("one two three four five six seven eight", font: Font(size: 17), maxLines: 1)
  let free = TextShaper.shape(p, maxWidth: .infinity)
  let s = TextShaper.shape(p, maxWidth: free.size.x / 2)
  #expect(s.lineCount == 1 && s.size.x <= free.size.x / 2 + 1 && s.glyphs.count < free.glyphs.count && s.glyphs.count > 1)
}

@Test func emojiRunUsesColorFont() {
  let s = TextShaper.shape(TextProps("a👋", font: Font(size: 17)), maxWidth: .infinity)
  let fonts = Set(s.glyphs.map(\.font))
  #expect(s.glyphs.count == 2 && fonts.count == 2 && fonts.contains { FontTable.shared.entry($0).isColor })
}

@Test func emptyStringKeepsLineHeight() {
  let s = TextShaper.shape(TextProps("", font: Font(size: 17)), maxWidth: 100)
  #expect(s.glyphs.isEmpty && s.size.x == 0 && s.size.y >= 17 && s.lineCount == 1)
}

@Test func shapingIsDeterministic() {
  let p = TextProps("Blink — мир 🎉", font: Font(size: 13, weight: 700))
  let a = TextShaper.shape(p, maxWidth: 60), b = TextShaper.shape(p, maxWidth: 60)
  #expect(a.size == b.size && a.glyphs == b.glyphs && a.lineCount == b.lineCount)
}

@Test func fontTableDedupesAndMapsWeight() {
  let a = FontTable.shared.slot(for: Font(size: 17)), b = FontTable.shared.slot(for: Font(size: 17))
  let c = FontTable.shared.slot(for: Font(size: 17, weight: 700))
  #expect(a == b && a != c && !FontTable.shared.entry(a).isColor)
  #expect(CTFontGetSymbolicTraits(FontTable.shared.entry(c).font).contains(.traitBold))
  #expect(FontTable.shared.slot(for: FontTable.shared.entry(c).font) == c)   // CTFont run'а → тот же слот
}

/// Глифы второй строки лежат на line-height ниже первой. Агрегаты (lineCount, size, число глифов) ошибку
/// знака в конверсии y-up → y-down не ловят: она прячется внутри суммы.
@Test func secondLineSitsOneLineHeightBelowTheFirst() {
  let p = TextProps("one two", font: Font(size: 17))
  let free = TextShaper.shape(p, maxWidth: .infinity)
  let s = TextShaper.shape(p, maxWidth: free.size.x * 0.6)
  #expect(s.lineCount == 2 && s.glyphs.count == free.glyphs.count)
  let baselines = Set(s.glyphs.map(\.position.y))
  #expect(baselines.count == 2)
  let first = s.glyphs[0].position.y, second = s.glyphs[s.glyphs.count - 1].position.y
  #expect(second > first)                                       // вторая строка ниже, а не выше
  #expect(abs((second - first) - s.size.y / 2) <= 1)            // ровно на одну строку
  #expect(s.glyphs[s.glyphs.count - 1].position.x < s.size.x)   // и начинается заново слева
}

@Test func rightToLeftParagraphAlignsLinesRight() {
  let text = "one two three four five six"
  let free = TextShaper.shape(TextProps(text, font: Font(size: 17)), maxWidth: .infinity)
  let rtl = TextShaper.shape(TextProps(text, font: Font(size: 17), rightToLeft: true), maxWidth: free.size.x / 2)
  let ltr = TextShaper.shape(TextProps(text, font: Font(size: 17)), maxWidth: free.size.x / 2)
  #expect(rtl.lineCount >= 2 && rtl.glyphs.count == ltr.glyphs.count)
  // Правый край видимой части каждой строки — точно у правого края блока: x самого правого глифа строки плюс
  // его advance равны size.x (с точностью до округления size.x вверх).
  for b in Set(rtl.glyphs.map(\.position.y)) {
    let g = rtl.glyphs.filter { $0.position.y == b }.max { $0.position.x < $1.position.x }!
    let advance = CTFontGetAdvancesForGlyphs(FontTable.shared.entry(g.font).font, .horizontal, [g.id], nil, 1)
    #expect(abs(Double(g.position.x) + advance - Double(rtl.size.x)) < 1)
  }
  // В LTR у короткой последней строки запас справа есть — тест различает направления.
  let lastLTR = ltr.glyphs.filter { $0.position.y == ltr.glyphs.last!.position.y }.map(\.position.x).max()!
  #expect(lastLTR < ltr.size.x - 17)
}

/// Иврит CoreText детектит как RTL сам, даже без baseWritingDirection — им нельзя доказать, что применяется именно
/// атрибут абзаца. Берём латиницу: при RTL-абзаце порядок глифов в строке обратный, "!" оказывается левее "H".
@Test func rightToLeftAppliesBaseWritingDirection() {
  let font = FontTable.shared.ctFont(for: Font(size: 17))
  var chars = Array("H!".utf16)
  var ids = [CGGlyph](repeating: 0, count: 2)
  CTFontGetGlyphsForCharacters(font, &chars, &ids, 2)
  let h = ids[0], bang = ids[1]
  let rtl = TextShaper.shape(TextProps("Hello!", font: Font(size: 17), rightToLeft: true), maxWidth: .infinity)
  let ltr = TextShaper.shape(TextProps("Hello!", font: Font(size: 17), rightToLeft: false), maxWidth: .infinity)
  #expect(rtl.glyphs.first { $0.id == bang }!.position.x < rtl.glyphs.first { $0.id == h }!.position.x)
  #expect(ltr.glyphs.first { $0.id == bang }!.position.x > ltr.glyphs.first { $0.id == h }!.position.x)
  // Иврит по-прежнему шейпится внутри своего блока, без крашей и пустот.
  let heb = TextShaper.shape(TextProps("שלום עולם", font: Font(size: 17), rightToLeft: true), maxWidth: .infinity)
  #expect(heb.glyphs.count > 5 && heb.size.x > 30)
}
