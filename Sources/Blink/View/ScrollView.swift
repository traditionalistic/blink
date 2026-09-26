/// Прокручиваемый контейнер (спек §7, решение 1): нода .scroll, дети — стек по оси (как VStack/HStack без spacing),
/// по main-оси не ограничены. Сам занимает предложенное; в стеке — свободное место (flexGrow 1). Прокрутку ведёт
/// скрытый UIScrollView host view'а (BlinkHostView.attach(scene:)), смещение живёт в ScrollOffsets.
/// Вертикальный ScrollView/List внутри вертикального ScrollView (та же ось) получает высоту 0, если не задать
/// `.frame(height:)` явно: главная ось внешнего стека не ограничена, flexGrow там нечего забирать.
public struct ScrollView<Content: View>: PrimitiveView {
  public var axis: Axis
  public let content: Content
  var controller: ScrollController? = nil

  public init(_ axis: Axis = .vertical, @ViewBuilder content: () -> Content) {
    self.axis = axis
    self.content = content()
  }

  /// Программная прокрутка этого ScrollView (решение 4 плана 13). Звать прямо на ScrollView.
  public func scrollController(_ c: ScrollController) -> ScrollView {
    var s = self
    s.controller = c
    return s
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .scroll) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setScroll(n, axis: view.axis)
    r.tree.setLayout(n, LayoutProps(flexGrow: 1))
    r.place(n)
    if let c = view.controller, !c.isBound(to: nil, scrollID: r.tree.scroll(n).id) {
      c.bind(scene: r.owner as? Scene, scrollID: r.tree.scroll(n).id, owner: nil, row: nil)
    }
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}
