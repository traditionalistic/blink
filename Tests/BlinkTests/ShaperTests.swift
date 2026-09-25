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
  // Правый край каждой строки — у правого края текста: самый правый глиф строки начинается в пределах em от края.
  for b in Set(rtl.glyphs.map(\.position.y)) {
    let right = rtl.glyphs.filter { $0.position.y == b }.map(\.position.x).max()!
    #expect(right > rtl.size.x - 17 && right <= rtl.size.x)
  }
  // В LTR у короткой последней строки запас справа есть — тест различает направления.
  let lastLTR = ltr.glyphs.filter { $0.position.y == ltr.glyphs.last!.position.y }.map(\.position.x).max()!
  #expect(lastLTR < ltr.size.x - 17)
}

@Test func hebrewShapesInsideItsBox() {
  let s = TextShaper.shape(TextProps("שלום עולם", font: Font(size: 17), rightToLeft: true), maxWidth: .infinity)
  #expect(s.glyphs.count > 5 && s.size.x > 30)
  #expect(s.glyphs.allSatisfy { $0.position.x >= -0.5 && $0.position.x <= s.size.x })
}
