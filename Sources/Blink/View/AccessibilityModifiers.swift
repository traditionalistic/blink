/// Модификатор accessibility (решение 1 плана 7): нода .zstack с AccessibilityProps. Не скрытая — элемент, который
/// собирает поддерево: тексты и цели тапа внутри — его части, подпись из них, если своей нет (решение 2). Несколько
/// модификаторов подряд — вложенные ноды: внешняя — элемент, внутренние — части, итог тот же, что у одного модификатора
/// со всеми полями. nil — нода прозрачна для accessibility. Обёртка .zstack — как у opacity/offset: tight-constraints
/// родителя ребёнку приходят ослабленными, и он встаёт в top-leading угол.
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
  /// Поддерево — один элемент с подписью из текстов внутри (как `.accessibilityElement(children: .combine)` у SwiftUI).
  public func accessibilityElement() -> _AccessibilityModifier<Self> { .init(props: AccessibilityProps(), content: self) }
  /// Поддерево не видно ассистивным технологиям; false — модификатор ничего не делает.
  public func accessibilityHidden(_ hidden: Bool = true) -> _AccessibilityModifier<Self> {
    .init(props: hidden ? AccessibilityProps(hidden: true) : nil, content: self)
  }
}
