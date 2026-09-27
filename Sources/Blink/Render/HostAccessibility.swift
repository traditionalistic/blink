#if canImport(UIKit)
import UIKit

/// Элемент accessibility одной ноды (решение 5 плана 7). Frame — в пространстве контейнера (host или контент
/// UIScrollView): прокрутку UIKit учитывает сам, элемент от неё не пересобирается. Активация (двойной тап VoiceOver) —
/// `.tap` своей цели (`target`, решение 2 плана 18) с точкой в центре элемента: цель поверх элемента её не перехватит.
/// Элемент без цели или с целью, которой в последнем snapshot'е уже нет (I1 ревью задачи 1: зеркало отстаёт до 0.1 с),
/// — тап в центре через hit-test сцены, как палец: успех — только если там нашлась цель.
final class BlinkAccessibilityElement: UIAccessibilityElement {
  weak var host: BlinkHostView?
  var target: UInt32 = 0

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
  }

  override func accessibilityActivate() -> Bool {
    guard let host, let container = accessibilityContainer as? UIView else { return false }
    let f = accessibilityFrameInContainerSpace
    let centre = container.convert(CGPoint(x: f.midX, y: f.midY), to: host)
    guard target != 0, let scene = host.scene, scene.source.hasTapTarget(target) else {
      return host.deliver(.tap, at: centre)
    }
    scene.dispatch(GestureEvent(kind: .tap, target: target, location: SIMD2(Float(centre.x), Float(centre.y))))
    return true
  }
}

/// Ключ переиспользования элемента: нода и контейнер (переезд в другой скролл — новый объект).
struct AccessibilityKey: Hashable {
  let node: Int32
  let container: ObjectIdentifier
}

extension AccessibilityTraits {
  /// В UIKit (решение 2 плана 7).
  var uiKit: UIAccessibilityTraits {
    var t = UIAccessibilityTraits()
    if contains(.button) { t.insert(.button) }
    if contains(.header) { t.insert(.header) }
    if contains(.selected) { t.insert(.selected) }
    if contains(.image) { t.insert(.image) }
    if contains(.staticText) { t.insert(.staticText) }
    if contains(.link) { t.insert(.link) }
    return t
  }
}

extension BlinkHostView {
  /// Main: элементы accessibility по snapshot'у s (решения 4, 5 плана 7) — по контейнерам: host (`hostElements`) и
  /// UIScrollView скроллов (`accessibilityElements`). Запись в скролле, которого нет в зеркале, пропускается (её frame —
  /// в координатах чужого контейнера). Объекты элементов переиспользуются по (нода, контейнер). Сменились состав или
  /// порядок — layoutChanged: VoiceOver перечитает дерево.
  func rebuildAccessibility(_ s: FrameSnapshot) {
    var lists: [Int32: [Any]] = [:]
    var cache: [AccessibilityKey: BlinkAccessibilityElement] = [:]
    var order: [ObjectIdentifier] = []
    for item in FrameSnapshot.AccessibilityItem.resolve(s.accessibility) {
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
        entry = v
      case .island:
        guard let v = islandViews[UInt32(bitPattern: item.index)]?.view else { continue }
        entry = v
      case .part:
        continue                                             // частей после resolve нет
      }
      lists[item.container, default: []].append(entry)
      order.append(ObjectIdentifier(entry))
    }
    accessibilityCache = cache
    hostElements = lists[-1] ?? []
    for (k, info) in s.scrolls.enumerated() { scrollViews[info.id]?.accessibilityElements = lists[Int32(k)] ?? [] }
    if order != accessibilityOrder {
      accessibilityOrder = order
      UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }
  }
}
#endif
