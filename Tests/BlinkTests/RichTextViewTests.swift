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

/// Время в хвосте демо-чата (план 15, Task 5): `ZStack(.bottomTrailing) { Text(...).trailingReserve(w, h); Text(time) }`
/// — контракт, который использует `Pill` демо. Симулятор не рисует текст (нет bindless): здесь проверка на Mac по
/// фреймам snapshot'а, не по пикселям. Влезает на последнюю строку — время лежит в её вертикальной полосе и высота
/// блока не растёт; вспомогательный helper находит op текста по строке (той же, что несёт нода).
@Test @UIActor func trailingTimeSitsOnTheLastLineWhenItFits() throws {
  let s = Scene(viewport: SIMD2(300, 300))
  s.setContent(ZStack(alignment: .bottomTrailing) {
    Text("привет").trailingReserve(width: 44, height: 14)
    Text("23:59").font(.caption2)
  })
  s.commit()
  func frame(of string: String) throws -> Rect {
    let op = try #require(s.source.snapshot.ops.first {
      $0.kind == .text && s.tree.texts[Int(s.tree.nodes[Int($0.node)].payload)].props.string == string
    })
    return op.frame
  }
  let message = try frame(of: "привет"), time = try frame(of: "23:59")
  let plain = TextShaper.shape(TextProps("привет", font: Font.body.resolved(for: .large)), maxWidth: .infinity)
  #expect(abs(message.size.y - plain.size.y) < 1, "резерв влез на строку — высота блока не должна расти")
  #expect(time.origin.y >= message.origin.y && time.maxY <= message.maxY + 0.5, "время должно лежать в полосе последней строки")
  #expect(time.maxX <= message.maxX + 0.5 && time.maxX > message.origin.x)
}

/// Не влезает — шейпер сам добавляет строку под хвост (решение 3 плана 15): блок выше, чем то же сообщение без
/// резерва, и время лежит НИЖЕ последней строки текста-без-резерва (в новой полосе), а не поверх её глифов.
@Test @UIActor func trailingTimeMovesBelowTheLastLineWhenItDoesNotFit() throws {
  let long = "очень длинное сообщение прямо до самого края пузыря"
  let s = Scene(viewport: SIMD2(300, 300))
  s.setContent(ZStack(alignment: .bottomTrailing) {
    Text(long).trailingReserve(width: 44, height: 14).frame(width: 140)
    Text("23:59").font(.caption2)
  })
  s.commit()
  func frame(of string: String) throws -> Rect {
    let op = try #require(s.source.snapshot.ops.first {
      $0.kind == .text && s.tree.texts[Int(s.tree.nodes[Int($0.node)].payload)].props.string == string
    })
    return op.frame
  }
  let message = try frame(of: long), time = try frame(of: "23:59")
  let plain = TextShaper.shape(TextProps(long, font: Font.body.resolved(for: .large)), maxWidth: 140)
  #expect(message.size.y > plain.size.y + 1, "резерв не влез — должна появиться новая строка")
  #expect(time.origin.y >= message.origin.y + plain.size.y - 0.5, "время должно лежать ниже последней строки текста без резерва")
}
