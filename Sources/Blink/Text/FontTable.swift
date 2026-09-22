import CoreText
import Foundation
import Synchronization

/// Шрифт v1: размер и вес 100…900 (как CSS). Hashable — ключ кэшей шейпинга и FontTable.
public struct Font: Hashable, Sendable {
  public var size: Float
  public var weight: Float
  public init(size: Float = 17, weight: Float = 400) { self.size = size; self.weight = weight }
  public static let body = Font()
  public static func system(size: Float, weight: Float = 400) -> Font { Font(size: size, weight: weight) }
}

/// Процесс-глобальная таблица шрифтов: слот UInt16 ↔ CTFont. UIActor регистрирует при шейпинге (и шрифты
/// fallback-run'ов), render thread читает при растеризации. Только добавление; Mutex — обе стороны ходят сюда
/// редко (промах кэша шейпинга / атласа).
public final class FontTable: Sendable {
  public static let shared = FontTable()

  /// CTFont — иммутабельный CF-объект, читать его можно с любого треда.
  public struct Entry: @unchecked Sendable {
    public let font: CTFont
    public let isColor: Bool   // цветные глифы (эмодзи): рисуются своими цветами, tint — только альфа
  }
  private struct Key: Hashable, @unchecked Sendable {
    let font: CTFont
    static func == (a: Key, b: Key) -> Bool { CFEqual(a.font, b.font) }
    func hash(into h: inout Hasher) { h.combine(CFHash(font)) }
  }
  private struct State { var entries: [Entry] = []; var byFont: [Key: UInt16] = [:]; var byDesc: [Font: UInt16] = [:] }
  private let state = Mutex(State())

  private init() {}

  /// Системный шрифт (SF) с весом через дескриптор — без UIKit, работает и на macOS в тестах.
  static func makeCTFont(_ f: Font) -> CTFont {
    let base = CTFontCreateUIFontForLanguage(.system, CGFloat(f.size), nil)!
    // Шкала CT: −1…1, regular 0, bold 0.4. 100 → −0.8, 300 → −0.27, 600 → 0.27, 700 → 0.4, 900 → 0.67.
    let w = f.weight <= 400 ? (f.weight - 400) / 375 : (f.weight - 400) / 750
    let traits: [CFString: Any] = [kCTFontWeightTrait: CGFloat(max(-1, min(1, w)))]
    let desc = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
    return CTFontCreateCopyWithAttributes(base, CGFloat(f.size), nil, desc)
  }

  /// Слот для Font (создаёт CTFont при первом обращении).
  /// ponytail: таблица только растёт, а ключ — точные Float size/weight, поэтому анимация размера шрифта
  /// заводит CTFont на каждое промежуточное значение; `precondition` на 65535 записей — жёсткий потолок
  /// (молча подменять шрифт хуже явного падения). Апгрейд — квантование размера или вытеснение (подпроект 5).
  public func slot(for f: Font) -> UInt16 {
    state.withLock { s in
      if let i = s.byDesc[f] { return i }
      let i = register(FontTable.makeCTFont(f), &s)
      s.byDesc[f] = i
      return i
    }
  }

  /// Слот для CTFont из run'а (fallback-шрифты CoreText: эмодзи, CJK).
  public func slot(for font: CTFont) -> UInt16 { state.withLock { s in register(font, &s) } }

  public func ctFont(for f: Font) -> CTFont { entry(slot(for: f)).font }

  public func entry(_ slot: UInt16) -> Entry { state.withLock { $0.entries[Int(slot)] } }

  private func register(_ font: CTFont, _ s: inout State) -> UInt16 {
    let k = Key(font: font)
    if let i = s.byFont[k] { return i }
    precondition(s.entries.count < Int(UInt16.max), "FontTable переполнена")
    s.entries.append(Entry(font: font, isColor: CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)))
    let i = UInt16(s.entries.count - 1)
    s.byFont[k] = i
    return i
  }
}
