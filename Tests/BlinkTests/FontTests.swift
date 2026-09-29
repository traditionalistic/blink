import Testing
import CoreText
@testable import Blink

private func ct(_ f: Font) -> CTFont { FontTable.shared.ctFont(for: f) }
private func family(_ f: CTFont) -> String { CTFontCopyFamilyName(f) as String }
/// Ширина строки шрифтом f (типографская, округлена вверх до points).
private func width(_ f: Font) -> Float { TextShaper.shape(TextProps("Hamburgefonstiv 0123", font: f), maxWidth: .infinity).size.x }

@Test func customFamilyShapesWithItsFaceForTheWeight() {
  let avenir = Font.custom("Avenir Next", size: 17)
  #expect(family(ct(avenir)) == "Avenir Next")
  #expect(width(avenir) != width(Font(size: 17)))
  #expect(width(.custom("Avenir Next", size: 17, weight: 700)) > width(avenir))
}

/// У Chalkboard SE (есть и на macOS, и на iOS) курсивного начертания нет — наклон синтетический, сдвиг tan 12°
/// (верх глифа правее низа); у Avenir Next — своё курсивное начертание без сдвига.
@Test func italicUsesTheFamilyFaceOrASyntheticShear() {
  let upright = ct(.custom("Chalkboard SE", size: 17)), slanted = ct(.custom("Chalkboard SE", size: 17, italic: true))
  #expect(family(slanted) == "Chalkboard SE" && !CTFontGetSymbolicTraits(slanted).contains(.traitItalic))
  #expect(CTFontGetMatrix(upright).c == 0 && CTFontGetMatrix(slanted).c == 0.2126)
  let face = ct(.custom("Avenir Next", size: 17, italic: true))
  #expect(CTFontGetSymbolicTraits(face).contains(.traitItalic) && CTFontGetMatrix(face).c == 0)
}

@Test func unknownFamilyFallsBackToTheSystemFont() {
  let missing = Font.custom("No Such Family Blink", size: 17)
  #expect(width(missing) == width(Font(size: 17)))
  #expect(FontTable.shared.slot(for: missing) == FontTable.shared.slot(for: Font(size: 17)))
}

@Test func boldSpanKeepsTheCustomFamily() {
  let t = Text("a") + Text("b").bold()
  let s = TextShaper.shape(TextProps(t.string, font: .custom("Avenir Next", size: 17), spans: t.spans), maxWidth: .infinity)
  let a = FontTable.shared.entry(s.glyphs[0].font).font, b = FontTable.shared.entry(s.glyphs[1].font).font
  #expect(family(a) == "Avenir Next" && family(b) == "Avenir Next")
  #expect(!CTFontGetSymbolicTraits(a).contains(.traitBold) && CTFontGetSymbolicTraits(b).contains(.traitBold))
}

@Test func familyIsPartOfTheFontTableKey() {
  let avenir = Font.custom("Avenir Next", size: 17)
  #expect(avenir != Font(size: 17) && avenir != .custom("Chalkboard SE", size: 17))
  #expect(FontTable.shared.slot(for: avenir) != FontTable.shared.slot(for: Font(size: 17)))
}

@Test func customFamilyScalesWithDynamicTypeLikeTheSystemFont() {
  let f = Font.custom("Avenir Next", size: 17, weight: 600, relativeTo: .body, italic: true)
  #expect(f.resolved(for: .accessibility5) == .custom("Avenir Next", size: 53, weight: 600, italic: true))
}
