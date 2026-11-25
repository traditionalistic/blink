/// Вид действия accessibility (решение 3 плана 18): пользовательское с именем (custom action VoiceOver), escape
/// (жест «Z» двумя пальцами — закрыть) и magic tap (двойной тап двумя пальцами — главное действие экрана).
public enum AccessibilityActionKind: Hashable, Sendable {
  case named(String)
  case escape
  case magicTap
  case increment
  case decrement
}

public enum AccessibilityAdjustmentDirection: Sendable { case increment, decrement }

/// Действие в `AccessibilityProps` / записи кадра: вид и id цели в реестре жестов `ElementStore` (0 — ещё не выдан:
/// id ставит reconcile). Host шлёт по id `GestureEvent(.accessibilityAction)`, ссылкам текста — `.tap`.
public struct AccessibilityActionRef: Hashable, Sendable {
  public var kind: AccessibilityActionKind
  public var id: UInt32
  public init(kind: AccessibilityActionKind, id: UInt32 = 0) { self.kind = kind; self.id = id }
}

extension AccessibilityProps {
  /// Первое действие вида kind (escape, magic tap): своё стоит раньше унаследованного.
  func action(_ kind: AccessibilityActionKind) -> AccessibilityActionRef? { actions.first { $0.kind == kind } }
}

/// Бокс модификатора с действиями (решение 3 плана 18): цель (`GestureBox`, обработчик в `on.action`) на действие, в
/// порядке объявления — как ссылки у `TextLinksBox`. Только у ноды с действиями; действий не стало — бокс снимается.
final class AccessibilityActionBox: ElementBox {
  var actions: ContiguousArray<GestureBox> = []
}

extension Reconciler {
  /// Действия ноды элемента e (решение 3 плана 18): недостающие цели заводятся и регистрируются, лишние снимаются с
  /// реестра, обработчики — с этого reconcile; id целей постоянны и уходят в `props.actions` (dedup `setAccessibility`
  /// их не видит сменившимися). Действий нет — бокса тоже.
  mutating func accessibilityActions(_ e: Int32, _ props: inout AccessibilityProps?,
                                     _ handlers: [@UIActor () -> Void]) {
    assert(handlers.count == (props?.actions.count ?? 0), "обработчики разошлись с props.actions")
    let box = store.boxes[Int(e)].map { unsafeDowncast($0, to: AccessibilityActionBox.self) } ?? AccessibilityActionBox()
    while box.actions.count > handlers.count { store.gestures[box.actions.removeLast().id] = nil }
    guard !handlers.isEmpty else { store.boxes[Int(e)] = nil; return }
    store.boxes[Int(e)] = box
    var k = 0
    while k < handlers.count {
      if k == box.actions.count { let g = GestureBox(); store.register(g); box.actions.append(g) }
      box.actions[k].on.action = handlers[k]
      props?.actions[k].id = box.actions[k].id
      k += 1
    }
  }
}
