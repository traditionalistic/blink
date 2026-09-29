import CoreText
import Foundation

/// Текст ноды: строка, шрифт, лимит строк (0 — без лимита), RTL-раскладка, спаны с атрибутами, выравнивание строк,
/// межстрочный интервал и резерв хвоста (решение 1 плана 15). Цвет текста — paint.fill ноды (решение 6); цвета спанов —
/// палитра `ShapedText.colors`. Новое поле — добавь и в сравнение `RenderTree.sameProps`.
public struct TextProps: Hashable, Sendable {
  public var string: String
  public var font: Font
  public var maxLines: Int32
  /// Прижать строки вправо (RTL-раскладка); направление абзаца — из самого текста, как natural у UIKit.
  public var rightToLeft: Bool
  /// Спаны: UTF-16 диапазоны, непересекающиеся, по возрастанию. Пусто — простой текст, путь шейпинга прежний.
  public var spans: ContiguousArray<TextSpan>
  /// Выравнивание строк внутри блока; в RTL leading и trailing меняются местами.
  public var alignment: TextAlignment
  /// Добавка между строками, points (после последней — нет).
  public var lineSpacing: Float
  /// Место (ширина, высота) под хвост последней строки — время в пузыре чата (решение 3 плана 15).
  public var trailingReserve: SIMD2<Float>
  public init(_ string: String, font: Font = Font(), maxLines: Int32 = 0, rightToLeft: Bool = false,
              spans: ContiguousArray<TextSpan> = [], alignment: TextAlignment = .leading, lineSpacing: Float = 0,
              trailingReserve: SIMD2<Float> = .zero) {
    self.string = string; self.font = font; self.maxLines = maxLines; self.rightToLeft = rightToLeft
    self.spans = spans; self.alignment = alignment; self.lineSpacing = lineSpacing; self.trailingReserve = trailingReserve
  }
  /// Хэш по дешёвым полям (аудит производительности плана 15): синтезированный хэшировал бы каждый спан (строки ссылок)
  /// на каждом обращении к `TextCache`. Спаны — только числом; `==` остаётся синтезированным и точным, так что разные
  /// спаны с тем же числом — одна корзина словаря, но разные ключи.
  public func hash(into h: inout Hasher) {
    h.combine(string); h.combine(font); h.combine(maxLines); h.combine(rightToLeft); h.combine(alignment)
    h.combine(lineSpacing); h.combine(trailingReserve); h.combine(spans.count)
  }
}

/// Выравнивание строк текста внутри его блока (ширина — самая длинная строка).
public enum TextAlignment: UInt8, Hashable, Sendable { case leading, center, trailing }

/// Атрибуты диапазона текста (решение 1 плана 15): nil и false — как у всего текста. `size` — абсолютный размер.
/// `underlineColor`/`strikethroughColor` (Task 3 плана 15, `Text.underline(_:color:)`/`.strikethrough(_:color:)`) —
/// цвет линии отдельно от цвета текста; nil — линия цвета текста (спана или окружения), как раньше.
public struct TextAttributes: Hashable, Sendable {
  public var weight: Float?
  public var italic: Bool
  public var monospaced: Bool
  public var size: Float?
  public var color: RGBA?
  public var background: RGBA?
  public var underline: Bool
  public var underlineColor: RGBA?
  public var strikethrough: Bool
  public var strikethroughColor: RGBA?
  public var link: String?
  public init(weight: Float? = nil, italic: Bool = false, monospaced: Bool = false, size: Float? = nil, color: RGBA? = nil,
              background: RGBA? = nil, underline: Bool = false, underlineColor: RGBA? = nil, strikethrough: Bool = false,
              strikethroughColor: RGBA? = nil, link: String? = nil) {
    self.weight = weight; self.italic = italic; self.monospaced = monospaced; self.size = size; self.color = color
    self.background = background; self.underline = underline; self.underlineColor = underlineColor
    self.strikethrough = strikethrough; self.strikethroughColor = strikethroughColor; self.link = link
  }
  /// Доливает поле только если оно не задано (nil/false) — уже заданное (внутренний спан) побеждает. Для текстовых
  /// модификаторов `Text` на весь текст (решение 6 плана 15): `.bold()`/`.foregroundColor(_:)`/… .
  mutating func fillingUnset(from other: TextAttributes) {
    weight = weight ?? other.weight
    italic = italic || other.italic
    monospaced = monospaced || other.monospaced
    size = size ?? other.size
    color = color ?? other.color
    background = background ?? other.background
    underline = underline || other.underline
    underlineColor = underlineColor ?? other.underlineColor
    strikethrough = strikethrough || other.strikethrough
    strikethroughColor = strikethroughColor ?? other.strikethroughColor
    link = link ?? other.link
  }
}

/// Атрибуты на UTF-16 диапазоне строки (как у NSAttributedString/CoreText).
public struct TextSpan: Hashable, Sendable {
  public var range: Range<Int>
  public var attributes: TextAttributes
  public init(range: Range<Int>, attributes: TextAttributes) { self.range = range; self.attributes = attributes }
}

/// Прямоугольник оформления в координатах текста (верх-лево блока, y вниз). color — индекс палитры (0 — цвет текста).
public struct TextDecoration: Equatable, Sendable {
  public enum Kind: UInt8, Sendable { case background, underline, strikethrough }
  public var rect: Rect
  public var color: UInt16
  public var kind: Kind
}

/// Кусок ссылки в одной строке: прямоугольник в координатах текста и индекс в `ShapedText.linkTargets`.
public struct TextLinkRect: Equatable, Sendable {
  public var rect: Rect
  public var link: UInt16
}

/// Глиф после шейпинга: id в шрифте `font` (слот FontTable), позиция в points от левого верхнего угла текста,
/// y — baseline строки (вниз), color — индекс палитры `ShapedText.colors` (0 — цвет текста). `font` выдаётся в
/// порядке первой регистрации в процессе и потому не воспроизводим между запусками: на нём нельзя строить golden-файлы.
@frozen public struct Glyph: Equatable, Sendable {
  public var id: UInt16
  public var font: UInt16
  /// Перед position — в паддинге выравнивания SIMD2: stride прежние 16 байт.
  public var color: UInt16 = 0
  public var position: SIMD2<Float>
}

/// Размещение глифа в атласе при данном scale (render thread): origin/size в px относительно снапнутого
/// origin текста, uv в атласе, isColor — tint только альфой. color — индекс палитры `ShapedText.colors`, скопирован
/// с исходного `Glyph.color` в `place()` (решение 4 плана 15): `placed` пропускает нерастеризуемые глифы (пробелы),
/// и его индексы не совпадают с индексами `glyphs` — без своей копии тинт спана было бы не найти.
@frozen public struct PlacedGlyph: Sendable {
  public var origin: SIMD2<Float>
  public var size: SIMD2<Float>
  public var uv0: SIMD2<Float>
  public var uv1: SIMD2<Float>
  public var isColor: Bool
  public var color: UInt16 = 0
}

/// Результат шейпинга — неизменяемый и разделяемый между UIActor (дерево, snapshot) и render thread.
/// `placed`/`placedEpoch` — кэш размещения глифов в атласе; его пишет и читает только render thread
/// (DisplayListBuilder.place), UIActor эти поля не трогает — отсюда @unchecked Sendable (решение 4).
public final class ShapedText: @unchecked Sendable {
  public let size: SIMD2<Float>
  /// Ширина, под которую делались переносы (.infinity — без переносов).
  public let wrapWidth: Float
  public let lineCount: Int32
  public let glyphs: ContiguousArray<Glyph>
  /// Палитра цветов спанов по `Glyph.color`/`TextDecoration.color`; [0] — заглушка (цвет текста берётся из paint).
  public let colors: ContiguousArray<RGBA>
  public let decorations: ContiguousArray<TextDecoration>
  public let links: ContiguousArray<TextLinkRect>
  /// Цели ссылок по `TextLinkRect.link`: в порядке первого появления в тексте, одинаковые строки — один индекс.
  public let linkTargets: [String]
  /// Ширина последней строки без пробелов в конце (без резерва хвоста).
  public let lastLineWidth: Float
  /// В палитре есть видимый цвет спана (`colors[1...]`, a > 0): текст с прозрачным цветом окружения всё равно рисуется.
  /// Считается при шейпинге — snapshot проверяет флаг, а не палитру (аудит производительности плана 15).
  public let hasVisiblePalette: Bool
  /// Текст упёрся в `maxLines` (решение 7 плана 21): остаток не показан — последняя строка усечена «…» или отброшены
  /// следующие абзацы. Скрытые пустые строки в конце — не усечение.
  public let truncated: Bool
  nonisolated(unsafe) var placed: ContiguousArray<PlacedGlyph> = []
  nonisolated(unsafe) var placedEpoch: UInt32 = 0
  init(size: SIMD2<Float>, wrapWidth: Float, lineCount: Int32, glyphs: ContiguousArray<Glyph>,
       colors: ContiguousArray<RGBA> = ShapedText.noColors, decorations: ContiguousArray<TextDecoration> = [],
       links: ContiguousArray<TextLinkRect> = [], linkTargets: [String] = [], lastLineWidth: Float = 0,
       truncated: Bool = false) {
    self.size = size; self.wrapWidth = wrapWidth; self.lineCount = lineCount; self.glyphs = glyphs
    self.colors = colors; self.decorations = decorations; self.links = links; self.linkTargets = linkTargets
    self.lastLineWidth = lastLineWidth; self.truncated = truncated
    hasVisiblePalette = colors.dropFirst().contains { $0.a > 0 }
  }
  /// Палитра текста без цветных спанов — одна на процесс, без аллокации на шейпинг.
  static let noColors: ContiguousArray<RGBA> = [.clear]
}

public enum TextShaper {
  /// Чистая (при фиксированных шрифтах системы): CTTypesetter → строки по maxWidth → глифы run'ов с их шрифтами
  /// (fallback-шрифты регистрируются в FontTable). Ширина — максимум типографских ширин строк без trailing
  /// whitespace, высота — сумма ascent + descent + leading по строкам плюс lineSpacing между ними; обе округлены вверх
  /// до points. maxLines > 0: последняя разрешённая строка усекается с «…» (CTLineCreateTruncatedLine).
  /// Спаны (решение 2 плана 15): свой CTFont на спан, индекс палитры на глиф, прямоугольники оформления и ссылок.
  /// Выравнивание и хвост — решение 3: строки сдвигаются внутри блока; RTL-раскладка — прежнее прижатие вправо как
  /// `.leading`. Направление абзаца — natural (из текста, Unicode P2/P3), как у UIKit.
  public static func shape(_ p: TextProps, maxWidth: Float) -> ShapedText {
    let font = FontTable.shared.ctFont(for: p.font)
    let attrs: [NSAttributedString.Key: Any] = [kCTFontAttributeName as NSAttributedString.Key: font]
    let length = p.string.utf16.count
    // Доля свободного места блока слева от строки: 0 — прижата влево, 1 — вправо.
    let k: Float = switch (p.alignment, p.rightToLeft) {
    case (.leading, false), (.trailing, true): 0
    case (.center, _): 0.5
    default: 1
    }
    let tracksLines = k != 0 || p.rightToLeft
    var glyphs = ContiguousArray<Glyph>()
    var decorations = ContiguousArray<TextDecoration>(), links = ContiguousArray<TextLinkRect>()
    var styled = Styled()
    var scratch = RunScratch()
    var lineCount: Int32 = 0
    var y: Float = 0, width: Float = 0, last: Float = 0
    var truncated = false
    var lines: [Line] = []
    if length == 0 {
      y = Float(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
      lineCount = 1
    } else {
      let attr = p.spans.isEmpty ? NSAttributedString(string: p.string, attributes: attrs)
                                 : styled.resolve(p, font: font, length: length)
      let ts = CTTypesetterCreateWithAttributedString(attr)
      let limit = Double(maxWidth.isFinite ? maxWidth : Float.greatestFiniteMagnitude)
      var start = 0
      repeat {
        var n = max(1, CTTypesetterSuggestLineBreak(ts, start, limit))
        var line: CTLine
        if p.maxLines > 0, lineCount == p.maxLines - 1, start + n < length {
          // Остаток не влезает в лимит строк: строка до конца абзаца, усечённая с «…» под limit; с хвостом — под
          // limit − reserve.x, чтобы хвост встал в эту же строку, а не под лимит. «…» помечен: он не текст спанов.
          var tokenAttrs = attrs
          tokenAttrs[Styled.ellipsis] = true
          let token = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: tokenAttrs))
          let r = p.trailingReserve.x
          // Жёсткий перенос (решение M1 финальной волны плана 15): строка кончается на конце своего абзаца — иначе
          // следующие абзацы склеивались в неё без «…». Текст после абзаца есть — «…» ставится всегда: CoreText
          // усекает только слишком широкую строку, поэтому «…» (помеченный) заменяет остаток прямо в строке, а
          // широкую строку CoreText усекает дальше как обычно. Индексы до абзаца те же — цвета и спаны на месте.
          let ns = attr.string as NSString
          let rest = NSRange(location: start, length: length - start)
          let end = ns.rangeOfCharacter(from: .newlines, options: [], range: rest).location
          let more = end != NSNotFound
            && ns.rangeOfCharacter(from: CharacterSet.newlines.inverted, options: [],
                                   range: NSRange(location: end, length: length - end)).location != NSNotFound
          // Усечение: дальше есть текст, или перенос этой строки — по ширине, а не по концу абзаца (за ним лишь пустые
          // строки — их скрытие не в счёт).
          truncated = more || end == NSNotFound || start + n < end
          if more {
            let cut = NSMutableAttributedString(attributedString: attr)
            cut.replaceCharacters(in: NSRange(location: end, length: length - end),
                                  with: NSAttributedString(string: "\u{2026}", attributes: tokenAttrs))
            line = CTTypesetterCreateLine(CTTypesetterCreateWithAttributedString(cut), CFRange(location: start, length: end + 1 - start))
          } else {
            line = CTTypesetterCreateLine(ts, CFRange(location: start, length: length - start))
          }
          line = CTLineCreateTruncatedLine(line, r > 0 && r < maxWidth ? limit - Double(r) : limit, .end, token) ?? line
          n = length - start
        } else {
          line = CTTypesetterCreateLine(ts, CFRange(location: start, length: n))
        }
        var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
        let w = Float(CTLineGetTypographicBounds(line, &asc, &desc, &lead) - CTLineGetTrailingWhitespaceWidth(line))
        if lineCount > 0 { y += max(0, p.lineSpacing) }   // отрицательный — как 0 (как у NSParagraphStyle)
        let box = LineBox(top: y, baseline: y + Float(asc), height: Float(asc + desc + lead), width: w)
        y += Float(asc)
        if tracksLines { lines.append(Line(glyph: glyphs.count, decoration: decorations.count, link: links.count, width: w)) }
        appendRuns(of: line, box, styled, &scratch, into: &glyphs, &decorations, &links)
        y += Float(desc + lead)
        width = max(width, w)
        last = w
        lineCount += 1
        start += n
      } while start < length
    }
    // Хвост (решение 3): влезает в последнюю строку — она шире на reserve.x; нет — под него новая строка.
    let reserve = p.trailingReserve
    let inline = last + reserve.x <= maxWidth
    if inline {
      width = max(width, last + reserve.x)
      if !lines.isEmpty {
        // Хвост — у trailing-края строки: в выравнивании строка шире на него, в RTL он слева от текста.
        lines[lines.count - 1].width += reserve.x
        if p.rightToLeft { lines[lines.count - 1].pad = reserve.x }
      }
    } else {
      y += max(reserve.y, 0)
      width = max(width, reserve.x)
    }
    let size = SIMD2(width.rounded(.up), y.rounded(.up))
    if tracksLines { alignLines(lines, k: k, width: size.x, &glyphs, &decorations, &links) }
    return ShapedText(size: size, wrapWidth: maxWidth, lineCount: lineCount, glyphs: glyphs,
                      colors: styled.palette, decorations: decorations, links: links, linkTargets: styled.targets,
                      lastLineWidth: last, truncated: truncated)
  }

  /// Начало строки в массивах глифов, оформления и ссылок; ширина для выравнивания и сдвиг хвоста в RTL.
  private struct Line { var glyph: Int, decoration: Int, link: Int, width: Float, pad: Float = 0 }

  /// Буферы run'а на один вызов `shape` (аудит производительности плана 15): растут до самого длинного run'а текста и
  /// переиспользуются всеми его run'ами — без четырёх аллокаций на run. chars/advances — только когда нужны.
  private struct RunScratch {
    var ids: [CGGlyph] = [], pos: [CGPoint] = [], chars: [CFIndex] = [], advances: [CGSize] = []
    mutating func fit(_ c: Int, chars needChars: Bool, advances needAdvances: Bool) {
      if ids.count < c { ids = [CGGlyph](repeating: 0, count: c); pos = [CGPoint](repeating: .zero, count: c) }
      if needChars, chars.count < c { chars = [CFIndex](repeating: 0, count: c) }
      if needAdvances, advances.count < c { advances = [CGSize](repeating: .zero, count: c) }
    }
  }

  /// Строка в координатах текста: верх, baseline, высота (ascent + descent + leading), видимая ширина без пробелов конца.
  private struct LineBox { var top: Float, baseline: Float, height: Float, width: Float }

  /// Бегущий кусок спана: глифы подряд в визуальном порядке с одним спаном (−1 — без оформления и ссылки), x-экстент.
  private struct Piece { var span: Int32 = -1, x0: Float = 0, x1: Float = 0 }

  /// Спан, готовый к шейпингу: диапазон в пределах текста, его CTFont, индексы палитры (0 — нет) и ссылки (−1 — нет).
  private struct ResolvedSpan {
    var range: Range<Int>
    var font: CTFont
    var attributes: TextAttributes
    var color: UInt16, background: UInt16
    var underlineColor: UInt16, strikethroughColor: UInt16
    var link: Int
  }

  /// Спаны текста (решение 2 плана 15): палитра уникальных цветов по порядку появления, цели ссылок, индекс цвета на
  /// каждую UTF-16 позицию (пусто — цветов нет).
  private struct Styled {
    /// Метка run'а «…» усечения: у него индекс первого скрытого символа, но оформления и ссылок на нём нет.
    static let ellipsis = NSAttributedString.Key("BlinkTruncationToken")
    var spans: [ResolvedSpan] = []
    var palette = ShapedText.noColors
    var targets: [String] = []
    var colorAt: [UInt16] = []
    /// Индекс спана с оформлением или ссылкой на UTF-16 позицию (−1 — нет); пусто — таких спанов нет.
    var spanAt: [Int32] = []

    /// Строка с CTFont на каждый спан, чей шрифт отличается от шрифта текста (спан только с цветом run не режет).
    mutating func resolve(_ p: TextProps, font: CTFont, length: Int) -> NSAttributedString {
      let key = kCTFontAttributeName as NSAttributedString.Key
      let s = NSMutableAttributedString(string: p.string, attributes: [key: font])
      spans.reserveCapacity(p.spans.count)
      for span in p.spans {
        let lo = max(0, span.range.lowerBound), hi = min(length, span.range.upperBound)
        guard lo < hi else { continue }
        let a = span.attributes
        var f = p.font
        // Квантование (аудит памяти плана 15): FontTable только растёт, ключ — точные Float, поэтому вес спана — к
        // шагу CSS (100…900), размер — к 0.5 pt; до сравнения с `p.font`, чтобы короткий путь «шрифт текста» работал.
        if let w = a.weight { f.weight = min(900, max(100, (w / 100).rounded() * 100)) }
        f.italic = f.italic || a.italic
        if a.monospaced { f.design = .monospaced }
        if let size = a.size { f.size = max(0.5, (size * 2).rounded() / 2) }
        let ct = f == p.font ? font : FontTable.shared.ctFont(for: f)
        if f != p.font { s.addAttribute(key, value: ct, range: NSRange(location: lo, length: hi - lo)) }
        let color = intern(a.color), background = intern(a.background)
        let underlineColor = intern(a.underlineColor), strikethroughColor = intern(a.strikethroughColor)
        if color != 0 {
          if colorAt.isEmpty { colorAt = [UInt16](repeating: 0, count: length) }
          for i in lo..<hi { colorAt[i] = color }
        }
        var link = -1
        if let t = a.link {
          link = targets.firstIndex(of: t) ?? targets.count
          if link == targets.count { targets.append(t) }
        }
        if background != 0 || a.underline || a.strikethrough || link >= 0 {
          if spanAt.isEmpty { spanAt = [Int32](repeating: -1, count: length) }
          for i in lo..<hi { spanAt[i] = Int32(spans.count) }
        }
        spans.append(ResolvedSpan(range: lo..<hi, font: ct, attributes: a, color: color, background: background,
                                  underlineColor: underlineColor, strikethroughColor: strikethroughColor, link: link))
      }
      return s
    }

    /// Индекс цвета в палитре (0 — цвета нет); [0] — заглушка, в поиске не участвует (прозрачный спан — свой индекс).
    private mutating func intern(_ c: RGBA?) -> UInt16 {
      guard let c else { return 0 }
      if let i = palette[1...].firstIndex(of: c) { return UInt16(i) }
      palette.append(c)
      return UInt16(palette.count - 1)
    }

    /// Оформление и ссылки куска спана (x-экстент его глифов на строке) в пределах видимой части [0, width]: пробелы
    /// конца строки не оформляются. Фон и ссылка — на высоту строки; линии — по метрикам CTFont спана.
    func emit(_ p: Piece, _ box: LineBox, into decorations: inout ContiguousArray<TextDecoration>,
              _ links: inout ContiguousArray<TextLinkRect>) {
      guard p.span >= 0 else { return }
      let x0 = max(0, p.x0), x1 = min(box.width, p.x1)
      guard x1 > x0 else { return }
      let s = spans[Int(p.span)], a = s.attributes
      let rect = Rect(x: x0, y: box.top, width: x1 - x0, height: box.height)
      if s.background != 0 { background(rect, s.background, into: &decorations) }
      let t = max(1, Float(CTFontGetUnderlineThickness(s.font)))
      if a.underline {
        let y = box.baseline - Float(CTFontGetUnderlinePosition(s.font)) - t / 2
        let c = s.underlineColor != 0 ? s.underlineColor : s.color
        decorations.append(TextDecoration(rect: Rect(x: x0, y: y, width: x1 - x0, height: t), color: c, kind: .underline))
      }
      if a.strikethrough {
        let y = box.baseline - Float(CTFontGetXHeight(s.font)) / 2 - t / 2
        let c = s.strikethroughColor != 0 ? s.strikethroughColor : s.color
        decorations.append(TextDecoration(rect: Rect(x: x0, y: y, width: x1 - x0, height: t), color: c,
                                          kind: .strikethrough))
      }
      if s.link >= 0 { links.append(TextLinkRect(rect: rect, link: UInt16(s.link))) }
    }

    /// Фон куска (решение M2 финальной волны плана 15): вплотную к прежнему фону того же цвета на той же строке — тот
    /// же прямоугольник, шире. Иначе подсветка поверх спанов разного начертания рисовалась бы кусками со своими
    /// скруглениями — зазубрины на стыках. Назад — до ближайшего фона: линии и ссылки между ними фоном не рвутся.
    private func background(_ rect: Rect, _ color: UInt16, into decorations: inout ContiguousArray<TextDecoration>) {
      var j = decorations.count - 1
      while j >= 0, decorations[j].kind != .background { j -= 1 }
      if j >= 0, decorations[j].color == color, decorations[j].rect.origin.y == rect.origin.y,
         abs(decorations[j].rect.maxX - rect.origin.x) <= 0.01 {
        decorations[j].rect.size.x = rect.maxX - decorations[j].rect.origin.x
      } else {
        decorations.append(TextDecoration(rect: rect, color: color, kind: .background))
      }
    }
  }

  /// Выравнивание (решение 3 плана 15): строка сдвигается на (width − w)·k (+ pad — хвост слева в RTL) вместе со своим
  /// оформлением и ссылками. Видимая часть строки у CoreText — [0, w] в абзаце любого направления; пробелы конца строки
  /// (без чернил) — правее w в LTR-абзаце и левее нуля в RTL. Прежний RTL-сдвиг (решение 3 плана 10) — случай k = 1.
  private static func alignLines(_ lines: [Line], k: Float, width: Float, _ glyphs: inout ContiguousArray<Glyph>,
                                 _ decorations: inout ContiguousArray<TextDecoration>, _ links: inout ContiguousArray<TextLinkRect>) {
    var j = 0
    while j < lines.count {
      let l = lines[j]
      let next = j + 1 < lines.count ? lines[j + 1] : Line(glyph: glyphs.count, decoration: decorations.count, link: links.count, width: 0)
      let dx = (width - l.width) * k + l.pad
      var i = l.glyph
      while i < next.glyph { glyphs[i].position.x += dx; i += 1 }
      i = l.decoration
      while i < next.decoration { decorations[i].rect.origin.x += dx; i += 1 }
      i = l.link
      while i < next.link { links[i].rect.origin.x += dx; i += 1 }
      j += 1
    }
  }

  /// Глифы строки. Цвет глифа — по индексу первого символа его кластера (`Styled.colorAt`). Оформление и ссылки — по
  /// кускам: run'ы строки и глифы в них CoreText отдаёт в визуальном порядке (слева направо, и у RTL-run'ов), поэтому
  /// глифы одного спана подряд — один кусок, x-экстент — от их позиций и advance'ов. Спан, разнесённый bidi на части,
  /// даёт прямоугольник на часть; скрытые усечением символы глифов не имеют, «…» — ни в одном куске (цвет у него — как у
  /// первого скрытого символа).
  private static func appendRuns(of line: CTLine, _ box: LineBox, _ styled: Styled, _ scratch: inout RunScratch,
                                 into glyphs: inout ContiguousArray<Glyph>,
                                 _ decorations: inout ContiguousArray<TextDecoration>, _ links: inout ContiguousArray<TextLinkRect>) {
    let runs = CTLineGetGlyphRuns(line) as! [CTRun]
    let colors = styled.colorAt, spanAt = styled.spanAt
    var piece = Piece()
    for run in runs {
      let c = CTRunGetGlyphCount(run)
      guard c > 0 else { continue }
      let attrs = CTRunGetAttributes(run) as! [CFString: Any]
      let font = attrs[kCTFontAttributeName] as! CTFont
      let slot = FontTable.shared.slot(for: font)
      scratch.fit(c, chars: !colors.isEmpty || !spanAt.isEmpty, advances: !spanAt.isEmpty)
      CTRunGetGlyphs(run, CFRange(location: 0, length: c), &scratch.ids)
      CTRunGetPositions(run, CFRange(location: 0, length: c), &scratch.pos)
      if !colors.isEmpty || !spanAt.isEmpty { CTRunGetStringIndices(run, CFRange(location: 0, length: c), &scratch.chars) }
      let ownText = attrs[Styled.ellipsis.rawValue as CFString] == nil   // не «…» усечения
      if !spanAt.isEmpty { CTRunGetAdvances(run, CFRange(location: 0, length: c), &scratch.advances) }
      glyphs.reserveCapacity(glyphs.count + c)
      for i in 0..<c {
        // Позиции run'а — от origin строки, y вверх; у нас y вниз от верха текста.
        let p = scratch.pos[i]
        var g = Glyph(id: scratch.ids[i], font: slot, position: SIMD2(Float(p.x), box.baseline - Float(p.y)))
        // «…» усечения CoreText относит к первому скрытому символу — цвет его спана; проверка границ — страховка.
        if !colors.isEmpty, scratch.chars[i] >= 0, scratch.chars[i] < colors.count { g.color = colors[scratch.chars[i]] }
        glyphs.append(g)
        guard !spanAt.isEmpty else { continue }
        let ch = scratch.chars[i]
        let span: Int32 = ownText && ch >= 0 && ch < spanAt.count ? spanAt[ch] : -1
        let x0 = g.position.x, x1 = x0 + Float(scratch.advances[i].width)
        if span == piece.span {
          piece.x0 = min(piece.x0, x0)
          piece.x1 = max(piece.x1, x1)
        } else {
          styled.emit(piece, box, into: &decorations, &links)
          piece = Piece(span: span, x0: x0, x1: x1)
        }
      }
    }
    styled.emit(piece, box, into: &decorations, &links)
  }
}
