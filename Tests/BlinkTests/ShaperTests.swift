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
