import CoreText
import Foundation

/// Текст ноды: строка, шрифт, лимит строк (0 — без лимита), направление абзаца. Цвет — paint.fill ноды (решение 6).
public struct TextProps: Hashable, Sendable {
  public var string: String
  public var font: Font
  public var maxLines: Int32
  /// Абзац справа налево (решение 3 плана 10): базовое направление RTL, строки прижаты к правому краю текста.
  public var rightToLeft: Bool
  public init(_ string: String, font: Font = Font(), maxLines: Int32 = 0, rightToLeft: Bool = false) {
    self.string = string; self.font = font; self.maxLines = maxLines; self.rightToLeft = rightToLeft
  }
}

/// Глиф после шейпинга: id в шрифте `font` (слот FontTable), позиция в points от левого верхнего угла текста,
/// y — baseline строки (вниз). `font` выдаётся в порядке первой регистрации в процессе и потому не
/// воспроизводим между запусками: на нём нельзя строить golden-файлы.
@frozen public struct Glyph: Equatable, Sendable {
  public var id: UInt16
  public var font: UInt16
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
  nonisolated(unsafe) var placed: ContiguousArray<PlacedGlyph> = []
  nonisolated(unsafe) var placedEpoch: UInt32 = 0
  init(size: SIMD2<Float>, wrapWidth: Float, lineCount: Int32, glyphs: ContiguousArray<Glyph>) {
    self.size = size; self.wrapWidth = wrapWidth; self.lineCount = lineCount; self.glyphs = glyphs
  }
}

public enum TextShaper {
  /// Чистая (при фиксированных шрифтах системы): CTTypesetter → строки по maxWidth → глифы run'ов с их шрифтами
  /// (fallback-шрифты регистрируются в FontTable). Ширина — максимум типографских ширин строк без trailing
  /// whitespace, высота — сумма ascent + descent + leading по строкам; обе округлены вверх до points.
  /// maxLines > 0: последняя разрешённая строка усекается с «…» (CTLineCreateTruncatedLine).
  /// RTL (решение 3 плана 10): базовое направление абзаца RTL, строки прижаты вправо; center/trailing — отложено.
  public static func shape(_ p: TextProps, maxWidth: Float) -> ShapedText {
    let font = FontTable.shared.ctFont(for: p.font)
    var attrs: [NSAttributedString.Key: Any] = [kCTFontAttributeName as NSAttributedString.Key: font]
    if p.rightToLeft { attrs[kCTParagraphStyleAttributeName as NSAttributedString.Key] = rightToLeftParagraph() }
    let length = p.string.utf16.count
    if length == 0 {
      let h = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
      return ShapedText(size: SIMD2(0, Float(h).rounded(.up)), wrapWidth: maxWidth, lineCount: 1, glyphs: [])
    }
    let attr = NSAttributedString(string: p.string, attributes: attrs)
    let ts = CTTypesetterCreateWithAttributedString(attr)
    let limit = Double(maxWidth.isFinite ? maxWidth : Float.greatestFiniteMagnitude)
    var glyphs = ContiguousArray<Glyph>()
    var start = 0, lineCount: Int32 = 0
    var y: Float = 0, width: Float = 0
    var lines: [(glyph: Int, width: Float)] = []   // RTL: первый глиф строки и её ширина с пробелами конца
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
      let tw = CTLineGetTypographicBounds(line, &asc, &desc, &lead)
      let w = tw - CTLineGetTrailingWhitespaceWidth(line)
      y += Float(asc)
      if p.rightToLeft { lines.append((glyphs.count, Float(tw))) }
      appendRuns(of: line, baseline: y, into: &glyphs)
      y += Float(desc + lead)
      width = max(width, Float(w))
      lineCount += 1
      start += n
    } while start < length
    let size = SIMD2(width.rounded(.up), y.rounded(.up))
    if p.rightToLeft { alignRight(&glyphs, lines: lines, width: size.x) }
    return ShapedText(size: size, wrapWidth: maxWidth, lineCount: lineCount, glyphs: glyphs)
  }

  /// RTL (решение 3 плана 10): строка сдвигается так, чтобы её правый край встал на правый край текста. Пробелы конца
  /// строки в RTL-абзаце стоят слева, поэтому сдвиг — от типографской ширины с ними.
  private static func alignRight(_ glyphs: inout ContiguousArray<Glyph>, lines: [(glyph: Int, width: Float)], width: Float) {
    var k = 0
    while k < lines.count {
      let end = k + 1 < lines.count ? lines[k + 1].glyph : glyphs.count
      let dx = width - lines[k].width
      var i = lines[k].glyph
      while i < end { glyphs[i].position.x += dx; i += 1 }
      k += 1
    }
  }

  /// Абзац с базовым направлением справа налево. Создаётся на каждый шейпинг RTL-текста: это промах кэша, редкий путь,
  /// а статический CTParagraphStyle не Sendable.
  private static func rightToLeftParagraph() -> CTParagraphStyle {
    var dir = CTWritingDirection.rightToLeft
    return withUnsafeBytes(of: &dir) { raw in
      var setting = CTParagraphStyleSetting(spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size,
                                            value: raw.baseAddress!)
      return CTParagraphStyleCreate(&setting, 1)
    }
  }

  private static func appendRuns(of line: CTLine, baseline: Float, into glyphs: inout ContiguousArray<Glyph>) {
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
      glyphs.reserveCapacity(glyphs.count + c)
      for i in 0..<c {
        // Позиции run'а — от origin строки, y вверх; у нас y вниз от верха текста.
        glyphs.append(Glyph(id: ids[i], font: slot, position: SIMD2(Float(pos[i].x), baseline - Float(pos[i].y))))
      }
    }
  }
}
