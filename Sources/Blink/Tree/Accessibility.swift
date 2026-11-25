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
  /// Оверлей-модальность (решение 5 плана 18): `.uiKit` его никуда не отображает — на iOS модальность не трейт
  /// элемента, а поведение host'а (модальный фильтр `AccessibilityItem.modalRange`).
  public static let isModal    = AccessibilityTraits(rawValue: 64)
  public static let notEnabled = AccessibilityTraits(rawValue: 128)
  public static let adjustable = AccessibilityTraits(rawValue: 256)
  public static let toggleButton = AccessibilityTraits(rawValue: 512)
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
  /// Действия (решение 3 плана 18) в порядке объявления: вид и id цели в реестре жестов `ElementStore` — обработчики
  /// живут там (`AccessibilityActionBox`), здесь только id и строки.
  public var actions: [AccessibilityActionRef]
  /// Нода-контейнер (решение C2 ревью задачи 1, решения 3, 5 плана 18): только `.accessibilityIdentifier`, и/или
  /// `.accessibilityAction(.escape / .magicTap)`, и/или трейт `.isModal` один (без других трейтов и прочих props) —
  /// не элемент. id получают записи-элементы, скроллы и острова её поддерева без своего (ближайшая такая нода
  /// побеждает; строки скролла — нет, F5 финального ревью), escape и magic tap — элементы поддерева без своих (запись
  /// `.container`), `.isModal` — сам это поддерево для host'а (решение 5:
  /// `AccessibilityItem.modalRange`); внутри элемента всё это — владельцу. Тестовый id, escape и модальность оверлея
  /// не меняют дерево VoiceOver, как в SwiftUI. Любой другой модификатор цепочки (включая `.isModal` с другим трейтом
  /// или подписью) снимает флаг: нода — элемент.
  var container = false
  public init(label: String = "", value: String = "", hint: String = "", traits: AccessibilityTraits = [],
              hidden: Bool = false, identifier: String = "", actions: [AccessibilityActionRef] = []) {
    self.label = label; self.value = value; self.hint = hint; self.traits = traits; self.hidden = hidden
    self.identifier = identifier; self.actions = actions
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
      /// Контейнер escape / magic tap и/или `.isModal` (решения 3, 5 плана 18): нода-контейнер с этими действиями
      /// и/или трейтом вне элемента. Записи `(k, end)` — её поддерево; `resolve` раздаёт действия элементам в нём,
      /// `modalRange` — этот диапазон host'у, и в ответ контейнер не пишет.
      case container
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
    /// id меню в поддереве элемента или у его предка; 0 — меню нет.
    var contextMenuTarget: UInt32 = 0
    /// Индекс записи сразу за поддеревом ноды (решения 3, 5 плана 18), как `HitTarget.end`: записи `(k, end)` — её
    /// части, контент скролла, элементы контейнера.
    public var end: Int32 = 0
    /// Ссылки текста под `.onLinkTap` (решение 4 плана 18): «Ссылка: <видимый текст>» и id цели ссылки — действие шлёт
    /// ей `.tap`, как палец. У владельца — ссылки всех частей по порядку.
    public var links: ContiguousArray<AccessibilityActionRef> = []

    /// Части — в своих владельцев (решение 2 плана 7): пустая подпись владельца собирается из подписей частей через
    /// ", "; value, hint, identifier и target — первое непустое (владелец, затем части по порядку; решения 1, 2 плана
    /// 18: у `.onTapGesture {}.accessibilityLabel(…)` элемент — нода модификатора, цель — её часть); traits
    /// объединяются; действия и ссылки — владельца, затем частей (решения 3, 4). Частей в ответе нет. Подписей из
    /// поддерева ноды со своей подписью здесь уже нет — их не пишет SnapshotBuilder, так что явная подпись
    /// части-модификатора заменяет тексты под ней.
    /// Контейнеры (решение 3): элемент в `(c, c.end)` без своего escape / magic tap получает их от ближайшего
    /// контейнера, у которого они есть (своё — первое в списке, host берёт первое). Контейнеров в ответе нет.
    /// `range` (решение 5 плана 18) сужает обход до диапазона модального (`modalRange`): индексы в записях —
    /// абсолютные (`owner`, вложенные контейнеры), поэтому это срез обхода, а не копия отдельного под-массива.
    /// Цепочка скроллов-предков диапазона (C1 ревью задачи 3): их запись `.scroll` лежит до `range.lowerBound` —
    /// visitScroll пишет её перед контентом — и обычный обход её пропускает. Без неё зеркало предка
    /// (`UIScrollView`) осталось бы вне достижимого дерева хоста, а с ним и всё поддерево диапазона, хоть оно и
    /// вычислено верно: `rebuildAccessibility` находит объекты только среди того, что вернула эта функция. Такие
    /// записи идут первыми, от внешнего к внутреннему (по возрастанию индекса — вложенность даёт тот же порядок),
    /// как обычные `.scroll`; на escape / magic tap внутри диапазона не влияют — открытых контейнеров тут нет.
    /// Граница модального (F4 финального ревью, решение — срез): escape и magic tap контейнеров вне диапазона внутрь
    /// не наследуются — `open` стартует пустым. Внешнее «назад» не должно срабатывать из меню; magic tap режется
    /// вместе с ним ради простоты правила (свой magic tap оверлей ставит сам).
    /// Чистая; main зовёт её при пересборке элементов, не на каждом кадре.
    public static func resolve(_ items: ContiguousArray<AccessibilityItem>, in range: Range<Int>? = nil) -> [AccessibilityItem] {
      var out: [AccessibilityItem] = []
      var slot = [Int](repeating: -1, count: items.count)   // индекс записи-элемента в out
      var parts: [[String]] = []                             // подписи частей по индексу в out
      var open: [Inherited] = []                             // контейнеры, внутри которых запись k
      var inherit: [(slot: Int, from: Inherited)] = []      // элементы в контейнерах
      if let range {
        for k in 0..<range.lowerBound where items[k].kind == .scroll && items[k].end > range.lowerBound {
          slot[k] = out.count
          out.append(items[k])
          parts.append([])
        }
      }
      for k in range ?? items.indices {                      // по индексу: запись не копируется целиком (retain полей)
        while let c = open.last, c.end <= k { open.removeLast() }
        switch items[k].kind {
        case .container:
          let outer = open.last
          open.append(Inherited(end: Int(items[k].end), escape: items[k].props.action(.escape) ?? outer?.escape,
                                magicTap: items[k].props.action(.magicTap) ?? outer?.magicTap))
        case .part:
          let item = items[k]
          let o = slot[Int(item.owner)]
          guard o >= 0 else { continue }
          out[o].props.traits.formUnion(item.props.traits)
          if out[o].props.value.isEmpty { out[o].props.value = item.props.value }
          if out[o].props.hint.isEmpty { out[o].props.hint = item.props.hint }
          if out[o].props.identifier.isEmpty { out[o].props.identifier = item.props.identifier }
          if out[o].target == 0 { out[o].target = item.target }
          if out[o].contextMenuTarget == 0 { out[o].contextMenuTarget = item.contextMenuTarget }
          if !item.props.actions.isEmpty { out[o].props.actions += item.props.actions }
          if !item.links.isEmpty { out[o].links += item.links }
          if !item.props.label.isEmpty { parts[o].append(item.props.label) }
        default:
          slot[k] = out.count
          if items[k].kind == .element, let c = open.last { inherit.append((out.count, c)) }
          out.append(items[k])
          parts.append([])
        }
      }
      for o in out.indices where out[o].props.label.isEmpty && !parts[o].isEmpty {
        out[o].props.label = parts[o].joined(separator: ", ")
      }
      for (o, c) in inherit {
        if let e = c.escape, out[o].props.action(.escape) == nil { out[o].props.actions.append(e) }
        if let m = c.magicTap, out[o].props.action(.magicTap) == nil { out[o].props.actions.append(m) }
      }
      return out
    }

    /// Модальный оверлей кадра (решение 5 плана 18): диапазон записей последней в pre-order верхнеуровневой записи
    /// (не части владельца — `owner == -1`, как у контейнера и элемента) с трейтом `.isModal`. nil — модальных
    /// записей нет, кадр открыт целиком. Host передаёт диапазон в `resolve(_:in:)`: скроллы и острова внутри него —
    /// как обычно, вне — не попадают в ответ вовсе, и потому не получают записей в зеркале host'а (ни элементов в
    /// `UIScrollView.accessibilityElements`, ни места среди элементов host'а) — отдельного прохода скрытия нет.
    /// Чистая, как resolve.
    public static func modalRange(_ items: ContiguousArray<AccessibilityItem>) -> Range<Int>? {
      guard let m = items.lastIndex(where: { $0.owner == -1 && $0.props.traits.contains(.isModal) }) else { return nil }
      return m..<Int(items[m].end)
    }

    /// Открытый контейнер в `resolve`: конец его записей и escape / magic tap с учётом внешних.
    private struct Inherited {
      var end: Int
      var escape, magicTap: AccessibilityActionRef?
    }
  }
}
