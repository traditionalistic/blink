/// `.ignoresSafeArea` (решение 2 плана 14): .padding-нода, отступ которой ставит Scene после layout. Reconcile layout не
/// пишет — иначе каждая пересборка сбрасывала бы отступ, и commit делал бы лишний проход.
public struct _SafeAreaModifier<Content: View>: PrimitiveView {
  let mode: SafeAreaPayload.Mode
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .padding) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setSafeArea(n, view.mode)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Как `.ignoresSafeArea` у SwiftUI (решение 2 плана 14): на краях, которых view касается, её содержимое тянется до
  /// края экрана. Гибкое содержимое растёт, место view в раскладке прежнее; фиксированный размер ставьте снаружи:
  /// `.ignoresSafeArea().frame(height: 44)`. ponytail: внутри скролла и по `.offset`/трансформу касание не ищется.
  /// ponytail: содержимое фиксированного размера (не заполняет расширение) слот не меняет, но встаёт в (−left, −top) —
  /// сдвигается к краю экрана на глубину safe area, а не растёт (`layoutPadding`); SwiftUI поставил бы его в
  /// расширенную область по своему выравниванию. Апгрейд — выравнивать ребёнка по свободному месту расширения.
  public func ignoresSafeArea(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all) -> _SafeAreaModifier<Self> {
    .init(mode: .ignore(edges: edges, regions: regions), content: self)
  }
}
