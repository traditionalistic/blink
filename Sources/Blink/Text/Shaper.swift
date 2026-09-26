import CoreText
import Foundation

/// Текст ноды: строка, шрифт, лимит строк (0 — без лимита), RTL-раскладка, спаны с атрибутами, выравнивание строк,
/// межстрочный интервал и резерв хвоста (решение 1 плана 15). Цвет текста — paint.fill ноды (решение 6); цвета спанов —
/// палитра `ShapedText.colors`.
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
}

/// Выравнивание строк текста внутри его блока (ширина — самая длинная строка).
public enum TextAlignment: UInt8, Hashable, Sendable { case leading, center, trailing }

/// Атрибуты диапазона текста (решение 1 плана 15): nil и false — как у всего текста. `size` — абсолютный размер.
public struct TextAttributes: Hashable, Sendable {
  public var weight: Float?
  public var italic: Bool
  public var monospaced: Bool
  public var size: Float?
  public var color: RGBA?
  public var background: RGBA?
  public var underline: Bool
  public var strikethrough: Bool
  public var link: String?
  public init(weight: Float? = nil, italic: Bool = false, monospaced: Bool = false, size: Float? = nil, color: RGBA? = nil,
              background: RGBA? = nil, underline: Bool = false, strikethrough: Bool = false, link: String? = nil) {
    self.weight = weight; self.italic = italic; self.monospaced = monospaced; self.size = size; self.color = color
    self.background = background; self.underline = underline; self.strikethrough = strikethrough; self.link = link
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
/// origin текста, uv в атласе, isColor — tint только альфой.
@frozen public struct PlacedGlyph: Sendable {
  public var origin: SIMD2<Float>
  public var size: SIMD2<Float>
  public var uv0: SIMD2<Float>
  public var uv1: SIMD2<Float>
  public var isColor: Bool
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
  nonisolated(unsafe) var placed: ContiguousArray<PlacedGlyph> = []
  nonisolated(unsafe) var placedEpoch: UInt32 = 0
  init(size: SIMD2<Float>, wrapWidth: Float, lineCount: Int32, glyphs: ContiguousArray<Glyph>,
       colors: ContiguousArray<RGBA> = ShapedText.noColors, decorations: ContiguousArray<TextDecoration> = [],
       links: ContiguousArray<TextLinkRect> = [], linkTargets: [String] = [], lastLineWidth: Float = 0) {
    self.size = size; self.wrapWidth = wrapWidth; self.lineCount = lineCount; self.glyphs = glyphs
    self.colors = colors; self.decorations = decorations; self.links = links; self.linkTargets = linkTargets
    self.lastLineWidth = lastLineWidth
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
    var lineCount: Int32 = 0
    var y: Float = 0, width: Float = 0, last: Float = 0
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
          // Остаток не влезает в лимит строк: вся оставшаяся строка, усечённая с «…» под limit.
          line = CTTypesetterCreateLine(ts, CFRange(location: start, length: length - start))
          let token = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attrs))
          line = CTLineCreateTruncatedLine(line, limit, .end, token) ?? line
          n = length - start
        } else {
          line = CTTypesetterCreateLine(ts, CFRange(location: start, length: n))
        }
        var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
        let w = Float(CTLineGetTypographicBounds(line, &asc, &desc, &lead) - CTLineGetTrailingWhitespaceWidth(line))
        if lineCount > 0 { y += p.lineSpacing }
        let top = y
        y += Float(asc)
        if tracksLines { lines.append(Line(glyph: glyphs.count, decoration: decorations.count, link: links.count, width: w)) }
        appendRuns(of: line, baseline: y, colors: styled.colorAt, into: &glyphs)
        if !styled.spans.isEmpty {
          styled.decorate(line, start..<start + n, top: top, baseline: y, height: Float(asc + desc + lead), width: w,
                          into: &decorations, &links)
        }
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
                      lastLineWidth: last)
  }

  /// Начало строки в массивах глифов, оформления и ссылок; ширина для выравнивания и сдвиг хвоста в RTL.
  private struct Line { var glyph: Int, decoration: Int, link: Int, width: Float, pad: Float = 0 }

  /// Спан, готовый к шейпингу: диапазон в пределах текста, его CTFont, индексы палитры (0 — нет) и ссылки (−1 — нет).
  private struct ResolvedSpan {
    var range: Range<Int>
    var font: CTFont
    var attributes: TextAttributes
    var color: UInt16, background: UInt16
    var link: Int
  }

  /// Спаны текста (решение 2 плана 15): палитра уникальных цветов по порядку появления, цели ссылок, индекс цвета на
  /// каждую UTF-16 позицию (пусто — цветов нет).
  private struct Styled {
    var spans: [ResolvedSpan] = []
    var palette = ShapedText.noColors
    var targets: [String] = []
    var colorAt: [UInt16] = []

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
        f.weight = a.weight ?? f.weight
        f.italic = f.italic || a.italic
        if a.monospaced { f.design = .monospaced }
        f.size = a.size ?? f.size
        let ct = f == p.font ? font : FontTable.shared.ctFont(for: f)
        if f != p.font { s.addAttribute(key, value: ct, range: NSRange(location: lo, length: hi - lo)) }
        let color = intern(a.color), background = intern(a.background)
        if color != 0 {
          if colorAt.isEmpty { colorAt = [UInt16](repeating: 0, count: length) }
          for i in lo..<hi { colorAt[i] = color }
        }
        var link = -1
        if let t = a.link {
          link = targets.firstIndex(of: t) ?? targets.count
          if link == targets.count { targets.append(t) }
        }
        spans.append(ResolvedSpan(range: lo..<hi, font: ct, attributes: a, color: color, background: background, link: link))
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

    /// Оформление и ссылки спанов на строке line (UTF-16 диапазон range): x — от offset'а начала до конца куска спана,
    /// в пределах видимой части [0, width] (пробелы конца строки не оформляются); фон и ссылка — на высоту строки.
    /// ponytail: x-интервал — по крайним offset'ам; кусок спана со смешанным направлением (bidi) накроет и чужой
    /// текст между ними. Апгрейд — прямоугольник на run (CTRunGetStringRange + CTRunGetTypographicBounds).
    func decorate(_ line: CTLine, _ range: Range<Int>, top: Float, baseline: Float, height: Float, width: Float,
                  into decorations: inout ContiguousArray<TextDecoration>, _ links: inout ContiguousArray<TextLinkRect>) {
      var j = 0
      while j < spans.count {
        let s = spans[j]
        j += 1
        let a = s.attributes
        let lo = max(s.range.lowerBound, range.lowerBound), hi = min(s.range.upperBound, range.upperBound)
        guard lo < hi, s.background != 0 || a.underline || a.strikethrough || s.link >= 0 else { continue }
        let o0 = Float(CTLineGetOffsetForStringIndex(line, lo, nil)), o1 = Float(CTLineGetOffsetForStringIndex(line, hi, nil))
        let x0 = max(0, min(o0, o1)), x1 = min(width, max(o0, o1))
        guard x1 > x0 else { continue }
        let box = Rect(x: x0, y: top, width: x1 - x0, height: height)
        if s.background != 0 { decorations.append(TextDecoration(rect: box, color: s.background, kind: .background)) }
        let t = max(1, Float(CTFontGetUnderlineThickness(s.font)))
        if a.underline {
          let y = baseline - Float(CTFontGetUnderlinePosition(s.font)) - t / 2
          decorations.append(TextDecoration(rect: Rect(x: x0, y: y, width: x1 - x0, height: t), color: s.color, kind: .underline))
        }
        if a.strikethrough {
          let y = baseline - Float(CTFontGetXHeight(s.font)) / 2 - t / 2
          decorations.append(TextDecoration(rect: Rect(x: x0, y: y, width: x1 - x0, height: t), color: s.color,
                                            kind: .strikethrough))
        }
        if s.link >= 0 { links.append(TextLinkRect(rect: box, link: UInt16(s.link))) }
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

  /// colors — индекс палитры на UTF-16 позицию (пусто — все 0): глиф берёт цвет первого символа своего кластера.
  private static func appendRuns(of line: CTLine, baseline: Float, colors: [UInt16], into glyphs: inout ContiguousArray<Glyph>) {
    let runs = CTLineGetGlyphRuns(line) as! [CTRun]
    for run in runs {
      let c = CTRunGetGlyphCount(run)
      guard c > 0 else { continue }
      let attrs = CTRunGetAttributes(run) as! [CFString: Any]
      let font = attrs[kCTFontAttributeName] as! CTFont
      let slot = FontTable.shared.slot(for: font)
      var ids = [CGGlyph](repeating: 0, count: c), pos = [CGPoint](repeating: .zero, count: c)
      CTRunGetGlyphs(run, CFRange(), &ids)
      CTRunGetPositions(run, CFRange(), &pos)
      var chars: [CFIndex] = []
      if !colors.isEmpty {
        chars = [CFIndex](repeating: 0, count: c)
        CTRunGetStringIndices(run, CFRange(), &chars)
      }
      glyphs.reserveCapacity(glyphs.count + c)
      for i in 0..<c {
        // Позиции run'а — от origin строки, y вверх; у нас y вниз от верха текста.
        var g = Glyph(id: ids[i], font: slot, position: SIMD2(Float(pos[i].x), baseline - Float(pos[i].y)))
        // «…» усечения CoreText относит к первому скрытому символу — цвет его спана; проверка границ — страховка.
        if !chars.isEmpty, chars[i] >= 0, chars[i] < colors.count { g.color = colors[chars[i]] }
        glyphs.append(g)
      }
    }
  }
}
