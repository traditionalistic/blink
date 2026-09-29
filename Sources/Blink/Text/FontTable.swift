import CoreText
import Foundation
import Synchronization

/// Шрифт v1: размер, вес 100…900 (как CSS), курсив и дизайн (решение 1 плана 15), своё семейство (решение 1 плана 21).
/// Hashable — ключ кэшей шейпинга и FontTable. textStyle ≠ nil — размер следует Dynamic Type (решение 4 плана 10):
/// `size` — при `.large`, настоящий даёт `resolved(for:)`; в TextProps и FontTable идут только разрешённые
/// (textStyle nil).
public struct Font: Hashable, Sendable {
  /// Дизайн системного шрифта: обычный (SF) или моноширинный (SF Mono).
  public enum Design: UInt8, Hashable, Sendable { case `default`, monospaced }
  /// Текстовые стили iOS (HIG Typography).
  public enum TextStyle: UInt8, CaseIterable, Sendable {
    case largeTitle, title, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2
  }
  public var size: Float
  public var weight: Float
  public var textStyle: TextStyle?
  public var italic: Bool
  public var design: Design
  /// Семейство (`Font.custom`); nil — системный шрифт. Часть ключа таблицы шрифтов. С дизайном `.monospaced` (спан
  /// `monospaced`) не действует — моноширинный системный, как `Font.monospaced()` у SwiftUI без такого начертания.
  public var family: String?
  /// Фиксированный размер (как `.system(size:)` у SwiftUI) или, с relativeTo, свой размер, масштабируемый как стиль.
  public init(size: Float = 17, weight: Float = 400, relativeTo style: TextStyle? = nil, italic: Bool = false,
              design: Design = .default) {
    self.size = size; self.weight = weight; self.textStyle = style; self.italic = italic; self.design = design
  }
  public static func system(size: Float, weight: Float = 400, italic: Bool = false, design: Design = .default) -> Font {
    Font(size: size, weight: weight, italic: italic, design: design)
  }
  /// Своё семейство: начертание — ближайшее по весу, курсив — курсивное начертание или синтетический наклон;
  /// relativeTo — Dynamic Type, как у системного. Семейства нет — системный шрифт (и одно сообщение в лог на
  /// семейство). Файлы шрифта регистрирует приложение (`CTFontManagerRegisterFontsForURL`).
  public static func custom(_ family: String, size: Float, weight: Float = 400, relativeTo style: TextStyle? = nil,
                            italic: Bool = false) -> Font {
    var f = Font(size: size, weight: weight, relativeTo: style, italic: italic)
    f.family = family
    return f
  }
  /// Системный шрифт стиля: размер стиля при `.large`, вес стиля (headline — 600) или свой; масштабируется Dynamic Type.
  public static func system(_ style: TextStyle, weight: Float? = nil, italic: Bool = false,
                            design: Design = .default) -> Font {
    Font(size: sizes[Int(style.rawValue) * 12 + Int(DynamicTypeSize.large.rawValue)],
         weight: weight ?? (style == .headline ? 600 : 400), relativeTo: style, italic: italic, design: design)
  }
  public static let largeTitle = system(.largeTitle)
  public static let title = system(.title)
  public static let title2 = system(.title2)
  public static let title3 = system(.title3)
  public static let headline = system(.headline)
  public static let body = system(.body)
  public static let callout = system(.callout)
  public static let subheadline = system(.subheadline)
  public static let footnote = system(.footnote)
  public static let caption = system(.caption)
  public static let caption2 = system(.caption2)

  /// Шрифт под настройку размера: стиль масштабирует size отношением «размер стиля при d / при .large» (body при
  /// .accessibility5 — 53 / 17); без стиля — как есть. Результат фиксированный (textStyle nil).
  public func resolved(for d: DynamicTypeSize) -> Font {
    guard let style = textStyle else { return self }
    let row = Int(style.rawValue) * 12
    var f = self
    f.size = size * Font.sizes[row + Int(d.rawValue)] / Font.sizes[row + Int(DynamicTypeSize.large.rawValue)]
    f.textStyle = nil
    return f
  }

  /// Размеры стилей (HIG, iOS): по 12 на стиль в порядке TextStyle, внутри — xSmall … accessibility5.
  static let sizes: [Float] = [
    31, 32, 33, 34, 36, 38, 40, 44, 48, 52, 56, 60,   // largeTitle
    25, 26, 27, 28, 30, 32, 34, 38, 43, 48, 53, 58,   // title
    19, 20, 21, 22, 24, 26, 28, 34, 39, 44, 50, 56,   // title2
    17, 18, 19, 20, 22, 24, 26, 31, 37, 43, 49, 55,   // title3
    14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53,   // headline
    14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53,   // body
    13, 14, 15, 16, 18, 20, 22, 26, 32, 38, 44, 51,   // callout
    12, 13, 14, 15, 17, 19, 21, 25, 30, 36, 42, 49,   // subheadline
    12, 12, 12, 13, 15, 17, 19, 23, 27, 33, 38, 44,   // footnote
    11, 11, 11, 12, 14, 16, 18, 22, 26, 32, 37, 43,   // caption
    11, 11, 11, 11, 13, 15, 17, 20, 24, 29, 34, 40,   // caption2
  ]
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
  private struct State {
    var entries: [Entry] = []; var byFont: [Key: UInt16] = [:]; var byDesc: [Font: UInt16] = [:]
    var missingFamilies: Set<String> = []   // о них уже сообщено в лог
  }
  private let state = Mutex(State())

  private init() {}

  /// Вес CSS 100…900 в шкалу CT (она же `NSFont.Weight`): −1…1, regular 0, bold 0.4. 100 → −0.8, 300 → −0.27,
  /// 600 → 0.27, 700 → 0.4, 900 → 0.67.
  static func ctWeight(_ weight: Float) -> CGFloat {
    let w = weight <= 400 ? (weight - 400) / 375 : (weight - 400) / 750
    return CGFloat(max(-1, min(1, w)))
  }

  /// Системный шрифт (SF) с весом через дескриптор — без UIKit, работает и на macOS в тестах. Моноширинный — системный
  /// дизайн monospaced (SF Mono) тем же дескриптором; нет его — `kCTFontUIFontUserFixedPitch` (Menlo/Courier).
  /// Своё семейство — дескриптор семейства и веса; CoreText вернул другое семейство (такого нет) — системный шрифт и
  /// одно сообщение в лог на семейство (`missing` — о каких уже сообщено). Курсив — курсивное начертание (symbolic
  /// trait); нет его — синтетический наклон матрицей сдвига tan 12°, как у Stratoapp.
  static func makeCTFont(_ f: Font, missing: inout Set<String>) -> CTFont {
    let size = CGFloat(f.size)
    var traits: [CFString: Any] = [kCTFontWeightTrait: ctWeight(f.weight)]
    func copy(_ ui: CTFontUIFontType) -> CTFont {
      let desc = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
      return CTFontCreateCopyWithAttributes(CTFontCreateUIFontForLanguage(ui, size, nil)!, size, nil, desc)
    }
    func slanted(_ font: CTFont) -> CTFont {
      guard f.italic else { return font }
      if let face = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .traitItalic, .traitItalic) { return face }
      var shear = CGAffineTransform(a: 1, b: 0, c: 0.2126, d: 1, tx: 0, ty: 0)
      return CTFontCreateCopyWithAttributes(font, 0, &shear, nil)
    }
    if let family = f.family, f.design == .default {
      let desc = CTFontDescriptorCreateWithAttributes(
        [kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute: traits] as CFDictionary)
      let font = CTFontCreateWithFontDescriptor(desc, size, nil)
      if (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(family) == .orderedSame { return slanted(font) }
      if missing.insert(family).inserted {
        Signposts.diagnostics.error("FontTable: семейства «\(family, privacy: .public)» нет — системный шрифт")
      }
    }
    // Ключ дизайна — тот, что ставит UIFontDescriptor.withDesign(.monospaced); публичной CT-константы у него нет.
    let design = "NSCTFontUIFontDesignTrait" as CFString
    if f.design == .monospaced { traits[design] = "NSCTFontUIFontDesignMonospaced" }
    var font = copy(.system)
    if f.design == .monospaced, !CTFontGetSymbolicTraits(font).contains(.traitMonoSpace) {
      traits[design] = nil
      font = copy(.userFixedPitch)
    }
    return slanted(font)
  }

  /// Слот для Font (создаёт CTFont при первом обращении).
  /// ponytail: таблица только растёт, а ключ — точные Float size/weight, поэтому анимация размера шрифта
  /// заводит CTFont на каждое промежуточное значение; `precondition` на 65535 записей — жёсткий потолок
  /// (молча подменять шрифт хуже явного падения). Вес и размер спанов шейпер квантует (шаг CSS 100, 0.5 pt — аудит
  /// памяти плана 15); `Font` из `.font(_:)` идёт как есть. Апгрейд — то же квантование для него или вытеснение.
  public func slot(for f: Font) -> UInt16 {
    state.withLock { s in
      if let i = s.byDesc[f] { return i }
      let i = register(FontTable.makeCTFont(f, missing: &s.missingFamilies), &s)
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
