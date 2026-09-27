/// Роли и состояния элемента accessibility (решение 2 плана 7). На iOS host переводит их в UIAccessibilityTraits.
@frozen public struct AccessibilityTraits: OptionSet, Hashable, Sendable {
  public var rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }
  public static let button     = AccessibilityTraits(rawValue: 1)
  public static let header     = AccessibilityTraits(rawValue: 2)
  public static let selected   = AccessibilityTraits(rawValue: 4)
  public static let image      = AccessibilityTraits(rawValue: 8)
  public static let staticText = AccessibilityTraits(rawValue: 16)
  public static let link       = AccessibilityTraits(rawValue: 32)
}

/// Accessibility ноды модификатора (решение 1 плана 7): что ассистивные технологии узнают об элементе. Пустая строка —
/// не задано. hidden — поддерево для accessibility не существует (рисуется и принимает касания как обычно).
/// identifier — `accessibilityIdentifier` элемента UIKit (решение 1 плана 18): для UI-тестов (Maestro — `id`), VoiceOver
/// его не читает.
public struct AccessibilityProps: Equatable, Sendable {
  public var label: String
  public var value: String
  public var hint: String
  public var traits: AccessibilityTraits
  public var hidden: Bool
  public var identifier: String
  /// Нода только с `.accessibilityIdentifier` (решение C2 ревью задачи 1 плана 18): не элемент и не часть — id
  /// получают записи-элементы её поддерева без своего (ближайшая такая нода побеждает), внутри элемента — владелец,
  /// если у него id нет. Тестовый id не меняет дерево VoiceOver, как в SwiftUI. Любой другой модификатор цепочки
  /// снимает флаг: нода — элемент с этим id.
  var identifierOnly = false
  public init(label: String = "", value: String = "", hint: String = "", traits: AccessibilityTraits = [],
              hidden: Bool = false, identifier: String = "") {
    self.label = label; self.value = value; self.hint = hint; self.traits = traits; self.hidden = hidden
    self.identifier = identifier
  }
}

public enum AccessibilityTuning {
  /// Host пересобирает элементы accessibility на main не чаще раза в столько секунд (спек §11, решение 5 плана 7).
  public static let rebuildInterval: Double = 0.1
}

extension FrameSnapshot {
  /// Запись accessibility кадра (решения 2–4 плана 7) в pre-order обхода — это и порядок чтения VoiceOver.
  public struct AccessibilityItem: Equatable, Sendable {
    public enum Kind: UInt8, Sendable {
      /// Элемент: текст вне элемента, цель тапа, нода модификатора accessibility.
      case element
      /// Часть элемента `owner` (текст, цель тапа, модификатор внутри него): сливается во владельца в `resolve`.
      case part
      /// Контейнер: UIScrollView скролла `scrolls[index]`; записи его контента — с `container == index`.
      case scroll
      /// Остров с id `UInt32(bitPattern: index)`: его UIView.
      case island
    }
    public var kind: Kind
    /// Слот ноды — ключ, по которому main переиспользует объект элемента (фокус VoiceOver держится за объект).
    public var node: Int32
    /// .part: индекс владельца в `accessibility`; иначе −1.
    public var owner: Int32
    /// Индекс скролла в `scrolls`, в чьём контенте лежит запись; −1 — сцена (host view).
    public var container: Int32
    /// Левый верхний угол в координатах контейнера: сцены или контента UIScrollView (решение 3 плана 7).
    public var origin: SIMD2<Double>
    public var size: SIMD2<Float>
    /// .scroll: индекс в `scrolls`; .island: id острова; иначе −1.
    public var index: Int32
    public var props: AccessibilityProps
    /// id цели тапа (hitID, решение 2 плана 18), которая сделала ноду элементом или частью; 0 — цели нет. Активация
    /// VoiceOver шлёт `.tap` прямо ей — не тап в центре через hit-test, который ушёл бы цели поверх элемента.
    /// ponytail (C1 ревью задачи 1): элемент, собравший несколько целей тапа (`.accessibilityElement()` над рядом
    /// кнопок), активирует первую из них. Апгрейд — остальные цели как пользовательские действия элемента.
    public var target: UInt32 = 0

    /// Части — в своих владельцев (решение 2 плана 7): пустая подпись владельца собирается из подписей частей через
    /// ", "; value, hint, identifier и target — первое непустое (владелец, затем части по порядку; решения 1, 2 плана
    /// 18: у `.onTapGesture {}.accessibilityLabel(…)` элемент — нода модификатора, цель — её часть); traits
    /// объединяются. Частей в ответе нет. Подписей из поддерева ноды со своей подписью здесь уже нет — их не пишет
    /// SnapshotBuilder, так что явная подпись части-модификатора заменяет тексты под ней. Чистая; main зовёт её при
    /// пересборке элементов, не на каждом кадре.
    public static func resolve(_ items: ContiguousArray<AccessibilityItem>) -> [AccessibilityItem] {
      var out: [AccessibilityItem] = []
      var slot = [Int](repeating: -1, count: items.count)   // индекс записи-элемента в out
      var parts: [[String]] = []                             // подписи частей по индексу в out
      for (k, item) in items.enumerated() {
        guard item.kind == .part else {
          slot[k] = out.count
          out.append(item)
          parts.append([])
          continue
        }
        let o = slot[Int(item.owner)]
        guard o >= 0 else { continue }
        out[o].props.traits.formUnion(item.props.traits)
        if out[o].props.value.isEmpty { out[o].props.value = item.props.value }
        if out[o].props.hint.isEmpty { out[o].props.hint = item.props.hint }
        if out[o].props.identifier.isEmpty { out[o].props.identifier = item.props.identifier }
        if out[o].target == 0 { out[o].target = item.target }
        if !item.props.label.isEmpty { parts[o].append(item.props.label) }
      }
      for o in out.indices where out[o].props.label.isEmpty && !parts[o].isEmpty {
        out[o].props.label = parts[o].joined(separator: ", ")
      }
      return out
    }
  }
}
