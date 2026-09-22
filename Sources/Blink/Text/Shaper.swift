import CoreText
import Foundation

/// Текст ноды: строка, шрифт, лимит строк (0 — без лимита). Цвет — paint.fill ноды (решение 6).
public struct TextProps: Hashable, Sendable {
  public var string: String
  public var font: Font
  public var maxLines: Int32
  public init(_ string: String, font: Font = Font(), maxLines: Int32 = 0) {
    self.string = string; self.font = font; self.maxLines = maxLines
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
  /// Выравнивание только leading (отложено).
  public static func shape(_ p: TextProps, maxWidth: Float) -> ShapedText {
    let font = FontTable.shared.ctFont(for: p.font)
    let attrs = [kCTFontAttributeName as NSAttributedString.Key: font]
    let length = p.string.utf16.count
    if length == 0 {
      let h = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
      return ShapedText(size: SIMD2(0, Float(h).rounded(.up)), wrapWidth: maxWidth, lineCount: 1, glyphs: [])
    }
    let attr = NSAttributedString(string: p.string, attributes: attrs)
    let ts = CTTypesetterCreateWithAttributedString(attr)
    let limit = Double(maxWidth.isFinite ? maxWidth : Float.greatestFiniteMagnitude)
    var glyphs = ContiguousArray<Glyph>()
    var start = 0, lines: Int32 = 0
    var y: Float = 0, width: Float = 0
    repeat {
      var n = max(1, CTTypesetterSuggestLineBreak(ts, start, limit))
      var line: CTLine
      if p.maxLines > 0, lines == p.maxLines - 1, start + n < length {
        // Остаток не влезает в лимит строк: вся оставшаяся строка, усечённая с «…» под limit.
        line = CTTypesetterCreateLine(ts, CFRange(location: start, length: length - start))
        let token = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attrs))
        line = CTLineCreateTruncatedLine(line, limit, .end, token) ?? line
        n = length - start
      } else {
        line = CTTypesetterCreateLine(ts, CFRange(location: start, length: n))
      }
      var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
      let w = CTLineGetTypographicBounds(line, &asc, &desc, &lead) - CTLineGetTrailingWhitespaceWidth(line)
      y += Float(asc)
      appendRuns(of: line, baseline: y, into: &glyphs)
      y += Float(desc + lead)
      width = max(width, Float(w))
      lines += 1
      start += n
    } while start < length
    return ShapedText(size: SIMD2(width.rounded(.up), y.rounded(.up)), wrapWidth: maxWidth, lineCount: lines, glyphs: glyphs)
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
