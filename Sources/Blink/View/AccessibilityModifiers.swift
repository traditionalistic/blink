#if canImport(UIKit)
import UIKit
#endif

/// Модификатор accessibility (решение 1 плана 7): нода .zstack с AccessibilityProps. Не скрытая — элемент, который
/// собирает поддерево: тексты и цели тапа внутри — его части, подпись из них, если своей нет (решение 2). Своя
/// подпись заменяет подписи всего внутри ноды: тексты поддерева в неё не попадают, вложенные цели тапа и модификаторы
/// дают только traits, value и hint. Модификаторы подряд сливаются в одну ноду (перегрузки ниже возвращают Self):
/// поля — последнее заданное значение, traits — объединение. nil — нода прозрачна для accessibility. Обёртка .zstack —
/// как у opacity/offset: tight-constraints родителя ребёнку приходят ослабленными, и он встаёт в top-leading угол.
/// Действия (решение 3 плана 18): обработчики — параллельно `props.actions`, на reconcile уходят в реестр
/// (`accessibilityActions`), в props — их id.
public struct _AccessibilityModifier<Content: View>: PrimitiveView {
  var props: AccessibilityProps?
  var handlers: [@UIActor () -> Void] = []
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    var props = view.props
    if !view.handlers.isEmpty || r.store.boxes[Int(e)] != nil { r.accessibilityActions(e, &props, view.handlers) }
    r.tree.setAccessibility(n, props)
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
  /// Единственный трейт `.isModal` (решение 5 плана 18) — как одинокий `.accessibilityIdentifier`: нода-контейнер, не
  /// элемент (иначе оверлей слился бы в один элемент, и внутри ничего было бы не сфокусировать). Совмещённый с другим
  /// трейтом или другим `.accessibility*` в цепочке — элемент.
  public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> _AccessibilityModifier<Self> {
    var p = AccessibilityProps(traits: traits)
    if traits == .isModal { p.container = true }
    return .init(props: p, content: self)
  }
  /// Как `.accessibilityIdentifier` у SwiftUI (решение 1 плана 18): id для UI-тестов (Maestro — `id`). Один — не
  /// элемент (решение C2 ревью задачи 1): id получают элементы поддерева без своего; скролл и остров берут id сами, и
  /// дальше внутрь (строки скролла, UIKit-поддерево острова) он не идёт (F5 финального ревью; id острова из UIKit
  /// главнее). В цепочке с другим `.accessibility*` — элемент с этим id.
  public func accessibilityIdentifier(_ identifier: String) -> _AccessibilityModifier<Self> {
    var p = AccessibilityProps(identifier: identifier)
    p.container = true
    return .init(props: p, content: self)
  }
  /// Пользовательское действие (решение 3 плана 18): VoiceOver предлагает его в ротор «Действия» элемента. Нода —
  /// элемент, как у `.accessibilityLabel`; цепочка действий — одна нода, порядок — порядок объявления.
  public func accessibilityAction(named name: String,
                                  _ handler: @escaping @UIActor () -> Void) -> _AccessibilityModifier<Self> {
    accessibilityAction(.named(name), handler)
  }
  /// Действие вида kind (решение 3 плана 18). `.escape` и `.magicTap` одни элемента не создают — нода-контейнер: их
  /// получают элементы поддерева без своих (оверлей: escape любого элемента внутри закрывает его); на элементе — его.
  public func accessibilityAction(_ kind: AccessibilityActionKind,
                                  _ handler: @escaping @UIActor () -> Void) -> _AccessibilityModifier<Self> {
    _AccessibilityModifier(props: nil, content: self).accessibilityAction(kind, handler)
  }
  public func accessibilityAdjustableAction(
    _ handler: @escaping @UIActor (AccessibilityAdjustmentDirection) -> Void
  ) -> _AccessibilityModifier<Self> {
    accessibilityElement().accessibilityAdjustableAction(handler)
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
  /// `.isModal` один — как `.accessibilityIdentifier`: флаг ноды прежний (решение 5 плана 18); другой трейт — элемент.
  public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> Self {
    traits == .isModal ? containing { $0.traits.formUnion(traits) } : merged { $0.traits.formUnion(traits) }
  }
  /// Прозрачной ноде (`accessibilityHidden(false)`) — как один `.accessibilityIdentifier`; иначе флаг ноды прежний.
  public func accessibilityIdentifier(_ identifier: String) -> Self { containing { $0.identifier = identifier } }
  public func accessibilityAction(named name: String, _ handler: @escaping @UIActor () -> Void) -> Self {
    accessibilityAction(.named(name), handler)
  }
  /// `.named` делает ноду элементом; escape и magic tap — как `.accessibilityIdentifier`: флаг ноды прежний.
  public func accessibilityAction(_ kind: AccessibilityActionKind, _ handler: @escaping @UIActor () -> Void) -> Self {
    var m = kind == .escape || kind == .magicTap ? containing { $0.actions.append(AccessibilityActionRef(kind: kind)) }
      : merged { $0.actions.append(AccessibilityActionRef(kind: kind)) }
    m.handlers.append(handler)
    return m
  }
  public func accessibilityAdjustableAction(
    _ handler: @escaping @UIActor (AccessibilityAdjustmentDirection) -> Void
  ) -> Self {
    accessibilityAddTraits(.adjustable)
      .accessibilityAction(.increment) { handler(.increment) }
      .accessibilityAction(.decrement) { handler(.decrement) }
  }
  /// Прозрачная нода (`accessibilityHidden(false)`) становится элементом; у остальных поля не меняются.
  public func accessibilityElement() -> Self { merged { _ in } }
  public func accessibilityHidden(_ hidden: Bool = true) -> Self { hidden ? merged { $0.hidden = true } : self }

  private func merged(_ change: (inout AccessibilityProps) -> Void) -> Self {
    var m = self
    var p = props ?? AccessibilityProps()
    p.container = false                                       // другой модификатор делает ноду элементом
    change(&p)
    m.props = p
    return m
  }

  /// Изменение, не делающее ноду элементом: прозрачная нода становится контейнером, у остальных флаг прежний.
  private func containing(_ change: (inout AccessibilityProps) -> Void) -> Self {
    var m = self
    var p = props ?? AccessibilityProps()
    if props == nil { p.container = true }
    change(&p)
    m.props = p
    return m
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
