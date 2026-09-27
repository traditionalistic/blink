#if canImport(UIKit)
import UIKit
#endif

/// Модификатор accessibility (решение 1 плана 7): нода .zstack с AccessibilityProps. Не скрытая — элемент, который
/// собирает поддерево: тексты и цели тапа внутри — его части, подпись из них, если своей нет (решение 2). Своя
/// подпись заменяет подписи всего внутри ноды: тексты поддерева в неё не попадают, вложенные цели тапа и модификаторы
/// дают только traits, value и hint. Модификаторы подряд сливаются в одну ноду (перегрузки ниже возвращают Self):
/// поля — последнее заданное значение, traits — объединение. nil — нода прозрачна для accessibility. Обёртка .zstack —
/// как у opacity/offset: tight-constraints родителя ребёнку приходят ослабленными, и он встаёт в top-leading угол.
public struct _AccessibilityModifier<Content: View>: PrimitiveView {
  let props: AccessibilityProps?
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setAccessibility(n, view.props)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  public func accessibilityLabel(_ label: String) -> _AccessibilityModifier<Self> {
    .init(props: AccessibilityProps(label: label), content: self)
  }
  public func accessibilityValue(_ value: String) -> _AccessibilityModifier<Self> {
    .init(props: AccessibilityProps(value: value), content: self)
  }
  public func accessibilityHint(_ hint: String) -> _AccessibilityModifier<Self> {
    .init(props: AccessibilityProps(hint: hint), content: self)
  }
  public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> _AccessibilityModifier<Self> {
    .init(props: AccessibilityProps(traits: traits), content: self)
  }
  /// Как `.accessibilityIdentifier` у SwiftUI (решение 1 плана 18): id для UI-тестов (Maestro — `id`). Один — не
  /// элемент (решение C2 ревью задачи 1): id получают элементы поддерева без своего. В цепочке с другим
  /// `.accessibility*` — элемент с этим id.
  public func accessibilityIdentifier(_ identifier: String) -> _AccessibilityModifier<Self> {
    var p = AccessibilityProps(identifier: identifier)
    p.identifierOnly = true
    return .init(props: p, content: self)
  }
  /// Поддерево — один элемент с подписью из текстов внутри (как `.accessibilityElement(children: .combine)` у SwiftUI).
  public func accessibilityElement() -> _AccessibilityModifier<Self> { .init(props: AccessibilityProps(), content: self) }
  /// Поддерево не видно ассистивным технологиям; false — модификатор ничего не делает.
  public func accessibilityHidden(_ hidden: Bool = true) -> _AccessibilityModifier<Self> {
    .init(props: hidden ? AccessibilityProps(hidden: true) : nil, content: self)
  }
}

/// Цепочка модификаторов — одна нода: член конкретного типа побеждает расширение View. Иначе внутренняя нода с
/// подписью стала бы частью, а её текст — ещё одной частью внешней («Five stars, 5»).
extension _AccessibilityModifier {
  public func accessibilityLabel(_ label: String) -> Self { merged { $0.label = label } }
  public func accessibilityValue(_ value: String) -> Self { merged { $0.value = value } }
  public func accessibilityHint(_ hint: String) -> Self { merged { $0.hint = hint } }
  public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> Self { merged { $0.traits.formUnion(traits) } }
  /// Прозрачной ноде (`accessibilityHidden(false)`) — как один `.accessibilityIdentifier`; иначе флаг ноды прежний.
  public func accessibilityIdentifier(_ identifier: String) -> Self {
    var p = props ?? AccessibilityProps()
    if props == nil { p.identifierOnly = true }
    p.identifier = identifier
    return .init(props: p, content: content)
  }
  /// Прозрачная нода (`accessibilityHidden(false)`) становится элементом; у остальных поля не меняются.
  public func accessibilityElement() -> Self { merged { _ in } }
  public func accessibilityHidden(_ hidden: Bool = true) -> Self { hidden ? merged { $0.hidden = true } : self }

  private func merged(_ change: (inout AccessibilityProps) -> Void) -> Self {
    var p = props ?? AccessibilityProps()
    p.identifierOnly = false                                  // другой модификатор делает ноду элементом
    change(&p)
    return .init(props: p, content: content)
  }
}

/// Уведомления ассистивных технологий, как у SwiftUI (решение 6 плана 18).
public enum AccessibilityNotification {
  /// Объявление: VoiceOver проговаривает text. Глобально — UIKit не привязывает объявление к окну, сцена не нужна.
  public struct Announcement: Sendable {
    public var text: String
    public nonisolated init(_ text: String) { self.text = text }

    /// С любого потока: прыжок на main, там — `UIAccessibility.post(.announcement)`, только когда VoiceOver включён.
    /// На macOS — no-op.
    public nonisolated func post() {
      #if canImport(UIKit)
      let text = text
      Task { @MainActor in
        AccessibilityNotification.willPost?(text)
        guard UIAccessibility.isVoiceOverRunning else { return }
        UIAccessibility.post(notification: .announcement, argument: text)
      }
      #endif
    }
  }

  #if canImport(UIKit)
  /// Тестовый хук: видит объявление на main до проверки VoiceOver (в тестах он выключен).
  @MainActor static var willPost: ((String) -> Void)?
  #endif
}
