import Testing
import Foundation
@testable import Blink

@Test func concatenationShiftsTheSecondSpans() {
  let t = Text("Привет, ") + Text("мир").bold()
  #expect(t.string == "Привет, мир" && t.spans.count == 1 && t.spans[0].range == 8..<11 && t.spans[0].attributes.weight == 700)
}

/// Внутренний цвет побеждает: у «b» — свой (спан, цвета частей склейки разные), у остального — базовый цвет
/// склейки (решение I1 финальной волны плана 15: `.foregroundColor` на `Text` — не спан, а цвет ноды).
@Test func modifiersOnConcatenatedTextKeepInnerAttributes() {
  let t = (Text("a") + Text("b").foregroundColor(RGBA(r: 1, g: 0, b: 0, a: 1))).foregroundColor(RGBA(r: 0, g: 0, b: 1, a: 1))
  let inner = t.spans.first { $0.range == 1..<2 }!
  #expect(inner.attributes.color == RGBA(r: 1, g: 0, b: 0, a: 1))
  #expect(t.color == RGBA(r: 0, g: 0, b: 1, a: 1) && !t.spans.contains { $0.range == 0..<1 })
}

private let red = RGBA(r: 1, g: 0, b: 0, a: 1), blue = RGBA(r: 0, g: 0, b: 1, a: 1)

/// `+` (решение I1 финальной волны плана 15): равные базовые цвета остаются базовым цветом склейки без спанов;
/// разные — каждый уходит спаном на свою часть (у части без цвета — окружение), у склейки — nil.
@Test func concatenationKeepsAnEqualBaseColorAndSpansDifferentOnes() {
  let same = Text("a").foregroundColor(red) + Text("b").foregroundColor(red)
  #expect(same.color == red && same.spans.isEmpty)
  let left = Text("a").foregroundColor(red) + Text("b")
  #expect(left.color == nil && left.spans == [TextSpan(range: 0..<1, attributes: TextAttributes(color: red))])
  let both = (Text("a").bold() + Text("b")).foregroundColor(red) + Text("c").foregroundColor(blue)
  #expect(both.color == nil)
  #expect(both.spans == [TextSpan(range: 0..<1, attributes: TextAttributes(weight: 700, color: red)),
                         TextSpan(range: 1..<2, attributes: TextAttributes(color: red)),
                         TextSpan(range: 2..<3, attributes: TextAttributes(color: blue))])
  #expect(Text("x").foregroundColor(red) != Text("x").foregroundColor(blue))   // Equatable видит базовый цвет
}

@UIActor private final class Clock { var now = 0.0 }

/// `Text.foregroundColor` анимируется, как цвет окружения (решение I1 финальной волны плана 15): смена под
/// `withAnimation` — запись анимации paint.fill ноды (на полпути — середина), props те же — шейпинга нет.
@Test @UIActor func textForegroundColorAnimatesThePaintAndDoesNotReshape() throws {
  struct Tinted: View { let c: RGBA; var body: some View { VStack { Text("x").foregroundColor(c) } } }
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(Tinted(c: red)); s.commit()
  let n = try #require(s.tree.nodes.indices.first { s.tree.nodes[$0].kind == .text })
  let misses = s.tree.textCache.misses
  #expect(s.tree.paint[n].fill == red)
  withAnimation(.linear(duration: 1)) { s.setContent(Tinted(c: blue)) }
  s.commit()
  #expect(s.tree.paint[n].fill == red && s.tree.isAnimating)
  clock.now = 0.5
  s.commit()
  #expect(s.tree.paint[n].fill == RGBA(r: 0.5, g: 0, b: 0.5, a: 1))
  clock.now = 1
  s.commit()
  #expect(s.tree.paint[n].fill == blue && !s.tree.isAnimating)
  #expect(s.tree.textCache.misses == misses, "смена базового цвета не должна шейпить текст")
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

/// `relativeTo:` (решение I3 финальной волны плана 15): резерв растёт с Dynamic Type отношением размеров стиля, как
/// `Font(size:relativeTo:)` — caption2 при `.accessibility3` 29 / 11; без стиля — как задан.
@Test @UIActor func trailingReserveRelativeToAStyleFollowsDynamicType() throws {
  let s = Scene(viewport: SIMD2(300, 300))
  s.updateEnvironment { $0.dynamicTypeSize = .accessibility3 }
  s.setContent(VStack {
    Text("а").trailingReserve(width: 44, height: 14, relativeTo: .caption2)
    Text("б").trailingReserve(width: 44, height: 14)
  })
  s.commit()
  let scaled = try #require(s.tree.texts.first { $0.props.string == "а" }).props.trailingReserve
  #expect(abs(scaled.x - 44 * 29 / 11) < 0.001 && abs(scaled.y - 14 * 29 / 11) < 0.001)
  #expect(s.tree.texts.first { $0.props.string == "б" }?.props.trailingReserve == SIMD2(44, 14))
}

/// Пузырь демо (padding 8/12, maxWidth 280, время `.caption2` в хвосте; проба P9 финального ревью): при `.large` и
/// `.accessibility3` время не налезает на последнюю строку — либо правее её глифов, либо ниже её baseline.
@Test @UIActor func trailingTimeDoesNotOverlapTheLastLineUnderDynamicType() throws {
  for size in [DynamicTypeSize.large, .accessibility3] {
    for text in ["Ок · 1059", "Давай вечером созвонимся с Иваном, обсудим план на выходные и список покупок · 1060"] {
      let s = Scene(viewport: SIMD2(393, 800))
      s.updateEnvironment { $0.dynamicTypeSize = size }
      s.setContent(VStack(alignment: .leading, spacing: 0) {
        ZStack(alignment: .bottomTrailing) {
          Text(text).trailingReserve(width: 44, height: 14, relativeTo: .caption2)
          Text("23:59").font(.caption2)
        }.padding(Insets(top: 8, leading: 12, bottom: 8, trailing: 12)).frame(maxWidth: 280)
        Spacer()
      })
      s.commit()
      let ops = s.source.snapshot.ops.filter { $0.kind == .text }
      let msg = s.source.snapshot.texts[Int(ops[0].paint)].shaped, time = s.source.snapshot.texts[Int(ops[1].paint)].shaped
      let baseline = msg.glyphs.last!.position.y
      let lineStart = msg.glyphs.first { $0.position.y == baseline }!.position.x
      let lineEnd = ops[0].frame.origin.x + lineStart + msg.lastLineWidth
      let clear = ops[1].frame.origin.x >= lineEnd || ops[1].frame.origin.y >= ops[0].frame.origin.y + baseline
      #expect(clear, "\(size) «\(text)»: время \(time.size) в \(ops[1].frame.origin), строка до x \(lineEnd)")
    }
  }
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
