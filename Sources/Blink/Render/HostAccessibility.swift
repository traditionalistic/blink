#if canImport(UIKit)
import UIKit

/// Элемент accessibility одной ноды (решение 5 плана 7). Frame — в пространстве контейнера (host или контент
/// UIScrollView): прокрутку UIKit учитывает сам, элемент от неё не пересобирается. Активация (двойной тап VoiceOver) —
/// `.tap` своей цели (`target`, решение 2 плана 18) с точкой в центре элемента: цель поверх элемента её не перехватит.
/// Элемент без цели или с целью, которой в последнем snapshot'е уже нет (I1 ревью задачи 1: зеркало отстаёт до 0.1 с),
/// — тап в центре через hit-test сцены, как палец: успех — только если там нашлась цель.
/// Действия (решения 3, 4 плана 18): пользовательские — `accessibilityCustomActions` (`.accessibilityAction` цели
/// действия, ссылка — `.tap` цели ссылки, если она ещё в кадре); escape и magic tap — первое своё или унаследованное
/// от контейнера (`resolve`), нет — false: UIKit спросит контейнеры выше. ponytail: остров внутри оверлея с escape его
/// не получает (UIView острова — чужой, UIKit дойдёт до host view); апгрейд — `accessibilityPerformEscape` host view:
/// остров под фокусом по обратной карте view → id, escape — от контейнера его записи.
final class BlinkAccessibilityElement: UIAccessibilityElement {
  weak var host: BlinkHostView?
  var target: UInt32 = 0
  var contextMenuTarget: UInt32 = 0
  var actions: [AccessibilityActionRef] = []
  var links: ContiguousArray<AccessibilityActionRef> = []

  override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
    get {
      let base = super.accessibilityCustomActions
      let target = contextMenuTarget
      guard target != 0, let host, let scene = host.scene,
            let menu = scene.islands.contextMenu(target) else { return base }
      var actions = base ?? []
      for item in menu.items where item.enabled && !actions.contains(where: { $0.name == item.title }) {
        actions.append(UIAccessibilityCustomAction(name: item.title) { [weak host, weak scene, id = item.id] _ in
          guard let host, let scene else { return false }
          return host.performContextAction(id, target: target, scene: scene)
        })
      }
      return actions.isEmpty ? nil : actions
    }
    set { super.accessibilityCustomActions = newValue }
  }

  func apply(_ item: FrameSnapshot.AccessibilityItem) {
    let p = item.props
    accessibilityLabel = p.label.isEmpty ? nil : p.label
    accessibilityValue = p.value.isEmpty ? nil : p.value
    accessibilityHint = p.hint.isEmpty ? nil : p.hint
    accessibilityIdentifier = p.identifier.isEmpty ? nil : p.identifier
    accessibilityTraits = p.traits.uiKit
    accessibilityFrameInContainerSpace = CGRect(x: item.origin.x, y: item.origin.y,
                                                width: CGFloat(item.size.x), height: CGFloat(item.size.y))
    target = item.target
    contextMenuTarget = item.contextMenuTarget
    // Объекты действий — только при смене: пересборка раз в 0.1 с не должна их пересоздавать.
    if item.props.actions != actions || item.links != links {
      actions = item.props.actions
      links = item.links
      var custom: [UIAccessibilityCustomAction] = []
      for a in actions { if case .named(let name) = a.kind { custom.append(customAction(name, a.id, link: false)) } }
      for l in links { if case .named(let name) = l.kind { custom.append(customAction(name, l.id, link: true)) } }
      accessibilityCustomActions = custom.isEmpty ? nil : custom
    }
  }

  private func customAction(_ name: String, _ id: UInt32, link: Bool) -> UIAccessibilityCustomAction {
    UIAccessibilityCustomAction(name: name) { [weak self] _ in
      guard let self else { return false }
      return link ? send(.tap, to: id, live: true) : send(.accessibilityAction, to: id, live: false)
    }
  }

  /// Событие цели id через `Scene.dispatch` с точкой в центре элемента. `live` — цель тапа должна быть в последнем
  /// snapshot'е (I1 ревью задачи 1); у целей действий hit-op'ов нет — снятая просто теряется в `Scene.handle`.
  private func send(_ kind: GestureEvent.Kind, to id: UInt32, live: Bool) -> Bool {
    guard let host, let scene = host.scene, let container = accessibilityContainer as? UIView,
          !live || scene.source.hasTapTarget(id) else { return false }
    let f = accessibilityFrameInContainerSpace
    let centre = container.convert(CGPoint(x: f.midX, y: f.midY), to: host)
    return host.activate(kind, target: id, at: centre)
  }

  override func accessibilityPerformEscape() -> Bool {
    guard let a = actions.first(where: { $0.kind == .escape }) else { return false }
    return send(.accessibilityAction, to: a.id, live: false)
  }

  override func accessibilityPerformMagicTap() -> Bool {
    guard let a = actions.first(where: { $0.kind == .magicTap }) else { return false }
    return send(.accessibilityAction, to: a.id, live: false)
  }

  override func accessibilityIncrement() { adjust(.increment) }
  override func accessibilityDecrement() { adjust(.decrement) }

  private func adjust(_ kind: AccessibilityActionKind) {
    guard accessibilityTraits.contains(.adjustable), !accessibilityTraits.contains(.notEnabled),
          let action = actions.first(where: { $0.kind == kind }) else { return }
    _ = send(.accessibilityAction, to: action.id, live: false)
  }

  override func accessibilityActivate() -> Bool {
    guard !accessibilityTraits.contains(.notEnabled) else { return false }
    if target != 0, send(.tap, to: target, live: true) { return true }
    guard let host, let container = accessibilityContainer as? UIView else { return false }
    let f = accessibilityFrameInContainerSpace
    return host.deliver(.tap, at: container.convert(CGPoint(x: f.midX, y: f.midY), to: host))
  }
}

/// Ключ переиспользования элемента: нода и контейнер (переезд в другой скролл — новый объект).
struct AccessibilityKey: Hashable {
  let node: Int32
  let container: ObjectIdentifier
}

extension AccessibilityTraits {
  /// В UIKit (решение 2 плана 7). `.isModal` (решение 5 плана 18) сюда не попадает: это не трейт UIKit-элемента, а
  /// поведение host'а — модальный фильтр `AccessibilityItem.modalRange`.
  var uiKit: UIAccessibilityTraits {
    var t = UIAccessibilityTraits()
    if contains(.button) { t.insert(.button) }
    if contains(.header) { t.insert(.header) }
    if contains(.selected) { t.insert(.selected) }
    if contains(.image) { t.insert(.image) }
    if contains(.staticText) { t.insert(.staticText) }
    if contains(.link) { t.insert(.link) }
    if contains(.notEnabled) { t.insert(.notEnabled) }
    if contains(.adjustable) { t.insert(.adjustable) }
    if contains(.toggleButton) { t.insert(.toggleButton) }
    return t
  }
}

extension BlinkHostView {
  /// Main: элементы accessibility по snapshot'у s (решения 4, 5 плана 7) — по контейнерам: host (`hostElements`) и
  /// UIScrollView скроллов (`accessibilityElements`). Запись в скролле, которого нет в зеркале, пропускается (её frame —
  /// в координатах чужого контейнера). Объекты элементов переиспользуются по (нода, контейнер). Сменились состав или
  /// порядок — layoutChanged: VoiceOver перечитает дерево.
  /// Модальный фильтр (решение 5 плана 18): есть модальная запись — `resolve` обходит только её диапазон
  /// (`modalRange`). Скроллы и острова вне диапазона просто не встречаются среди записей, так что их зеркала
  /// (`accessibilityElements` скролла, `lists[-1]` host'а) остаются без элементов сами по себе — отдельного скрытия
  /// не нужно. Смена модальности (появление, переход на другой оверлей или снятие) постит `.screenChanged`:
  /// аргумент — первый элемент нового оверлея, nil — при снятии. ponytail: при снятии аргумент — не элемент, что был
  /// в фокусе до того (это по спеку допустимо); апгрейд — если понадобится точнее, host мог бы запоминать последний
  /// сфокусированный объект. Аргумент — только запись-элемент (F3 финального ревью): не скролл-предок из цепочки
  /// `resolve(_:in:)` и не скролл/остров первым ребёнком оверлея; элементов нет — nil.
  /// id скролла и острова (F5 финального ревью): `BlinkScrollView` — свой view Blink, id ставится всегда (и снимается);
  /// view острова — чужой: id ставится, только пока свой у него nil, — id из UIKit-кода острова побеждает.
  /// ponytail: однажды поставленный Blink'ом id острова при смене модификатора не меняется (view уже не nil); апгрейд —
  /// помнить поставленный id в `IslandSlot` и заменять только его. Подпись и подсказку острова (план 25: модификатор
  /// над полем ввода) модификатор ставит всегда — она главнее UIKit-кода.
  /// Выпавшие из кэша объекты (сняты, ушли за экран, под модальным; F2 финального ревью) теряют host: VoiceOver
  /// может ещё держать их, но активация и действия вернут false — накрытая модальным живая цель недостижима.
  func rebuildAccessibility(_ s: FrameSnapshot) {
    var lists: [Int32: [Any]] = [:]
    var cache: [AccessibilityKey: BlinkAccessibilityElement] = [:]
    var order: [ObjectIdentifier] = []
    let modal = FrameSnapshot.AccessibilityItem.modalRange(s.accessibility)
    var firstModalEntry: AnyObject?
    for item in FrameSnapshot.AccessibilityItem.resolve(s.accessibility, in: modal) {
      guard let container = mirrorContainer(item.container, in: s) else { continue }
      let entry: AnyObject
      switch item.kind {
      case .element:
        let key = AccessibilityKey(node: item.node, container: ObjectIdentifier(container))
        let e = accessibilityCache[key] ?? BlinkAccessibilityElement(accessibilityContainer: container)
        e.host = self
        e.apply(item)
        cache[key] = e
        entry = e
      case .scroll:
        guard let v = scrollViews[s.scrolls[Int(item.index)].id] else { continue }
        v.accessibilityIdentifier = item.props.identifier.isEmpty ? nil : item.props.identifier
        entry = v
      case .island:
        guard let v = islandViews[UInt32(bitPattern: item.index)]?.view else { continue }
        if v is NativeTextInput {
          v.accessibilityIdentifier = item.props.identifier.isEmpty ? nil : item.props.identifier
          v.accessibilityLabel = item.props.label.isEmpty ? nil : item.props.label
          v.accessibilityHint = item.props.hint.isEmpty ? nil : item.props.hint
          entry = v
          break
        }
        if v.accessibilityIdentifier == nil, !item.props.identifier.isEmpty { v.accessibilityIdentifier = item.props.identifier }
        // Подпись и подсказка модификатора над островом (план 25, finishRecord) — его view; заданное модификатором
        // главнее подписи из UIKit-кода. ponytail: снятый модификатор подпись не снимает, как и id.
        if !item.props.label.isEmpty, v.accessibilityLabel != item.props.label { v.accessibilityLabel = item.props.label }
        if !item.props.hint.isEmpty, v.accessibilityHint != item.props.hint { v.accessibilityHint = item.props.hint }
        entry = v
      case .part, .container:
        continue                                             // частей и контейнеров после resolve нет
      }
      if firstModalEntry == nil, item.kind == .element { firstModalEntry = entry }
      lists[item.container, default: []].append(entry)
      order.append(ObjectIdentifier(entry))
    }
    for (key, e) in accessibilityCache where cache[key] == nil { e.host = nil }
    accessibilityCache = cache
    hostElements = lists[-1] ?? []
    for (k, info) in s.scrolls.enumerated() { scrollViews[info.id]?.accessibilityElements = lists[Int32(k)] ?? [] }
    if order != accessibilityOrder {
      accessibilityOrder = order
      UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }
    let modalNode = modal.map { s.accessibility[$0.lowerBound].node }
    if modalNode != lastModalNode {
      lastModalNode = modalNode
      let argument = modalNode != nil ? firstModalEntry : nil
      willPostScreenChanged?(argument)
      UIAccessibility.post(notification: .screenChanged, argument: argument)
    }
  }
}
#endif
