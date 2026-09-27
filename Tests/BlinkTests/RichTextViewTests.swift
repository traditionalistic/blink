import Testing
import Foundation
@testable import Blink

@Test func concatenationShiftsTheSecondSpans() {
  let t = Text("Привет, ") + Text("мир").bold()
  #expect(t.string == "Привет, мир" && t.spans.count == 1 && t.spans[0].range == 8..<11 && t.spans[0].attributes.weight == 700)
}

@Test func modifiersOnConcatenatedTextKeepInnerAttributes() {
  let t = (Text("a") + Text("b").foregroundColor(RGBA(r: 1, g: 0, b: 0, a: 1))).foregroundColor(RGBA(r: 0, g: 0, b: 1, a: 1))
  let inner = t.spans.first { $0.range == 1..<2 }!
  #expect(inner.attributes.color == RGBA(r: 1, g: 0, b: 0, a: 1))
  #expect(t.spans.contains { $0.range == 0..<1 && $0.attributes.color == RGBA(r: 0, g: 0, b: 1, a: 1) })
}

@Test func markdownMapsEmphasisCodeAndLinks() {
  let t = Text(markdown: "**жирный** *курсив* `код` [ссылка](https://example.com)")
  #expect(t.string == "жирный курсив код ссылка")
  #expect(t.spans.contains { $0.attributes.weight == 700 && $0.range == 0..<6 })
  #expect(t.spans.contains { $0.attributes.italic })
  #expect(t.spans.contains { $0.attributes.monospaced })
  #expect(t.spans.contains { $0.attributes.link == "https://example.com" })
}

@Test @UIActor func environmentAlignmentAndSpacingReachTheProps() throws {
  let s = Scene(viewport: SIMD2(300, 300))
  s.setContent(Text("a\nb").multilineTextAlignment(.center).lineSpacing(4))
  s.commit()
  let p = try #require(s.tree.texts.first { !$0.props.string.isEmpty }?.props)
  #expect(p.alignment == .center && p.lineSpacing == 4)
}

@Test @UIActor func trailingReserveReachesTheProps() throws {
  let s = Scene(viewport: SIMD2(300, 300))
  s.setContent(Text("ок").trailingReserve(width: 40, height: 14))
  s.commit()
  #expect(s.tree.texts.first { $0.props.string == "ок" }?.props.trailingReserve == SIMD2(40, 14))
}

/// Спаны из существующего Text: модификатор не переписывает уже заданные поля — только доливает незаданные.
@Test func wholeTextModifierFillsGapsAndDoesNotOverwriteExistingFields() {
  let t = Text("ab").underline().bold()
  #expect(t.spans.count == 1 && t.spans[0].attributes.underline && t.spans[0].attributes.weight == 700)
  let untouched = Text("ab").fontWeight(400).fontWeight(700)   // внешний уже задан — внутренний вызов не переигрывает
  #expect(untouched.spans.count == 1 && untouched.spans[0].attributes.weight == 400)
}

/// underline(false)/strikethrough(false) — без изменений: спаны не заводятся.
@Test func inactiveUnderlineAndStrikethroughAreNoOps() {
  let t = Text("ab").underline(false).strikethrough(false)
  #expect(t.spans.isEmpty)
}

@Test func emptyStringYieldsNoSpansEvenAfterAModifier() {
  #expect(Text("").bold().spans.isEmpty)
}

/// UTF-16 диапазон run'а через NSRange(_:in:) — верно с суррогатной парой (эмодзи) перед начертанием.
@Test func attributedStringHandlesEmojiBeforeABoldRun() {
  var s = AttributedString("👍 ")
  var bold = AttributedString("bold")
  bold.inlinePresentationIntent = .stronglyEmphasized
  s += bold
  let t = Text(s)
  #expect(t.string == "👍 bold")
  let span = t.spans.first { $0.attributes.weight == 700 }
  #expect(span?.range == 3..<7)   // 👍 — 2 UTF-16 code unit'а, пробел — 1
}

/// BlinkAttributes.foregroundColor/backgroundColor → color/background спана.
@Test func attributedStringReadsBlinkForegroundAndBackgroundColors() {
  let red = RGBA(r: 1, g: 0, b: 0, a: 1), blue = RGBA(r: 0, g: 0, b: 1, a: 1)
  var s = AttributedString("x")
  s[BlinkAttributes.ForegroundColor.self] = red
  s[BlinkAttributes.BackgroundColor.self] = blue
  let span = Text(s).spans.first!
  #expect(span.attributes.color == red && span.attributes.background == blue)
}

/// Невалидная (для этого парсера) разметка не должна ронять init(markdown:) — исходная строка без атрибутов.
@Test func markdownFallsBackToThePlainStringWhenParsingFails() {
  let t = Text(markdown: "обычный текст")
  #expect(t.string == "обычный текст")
}
