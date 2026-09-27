/// `.allowsHitTesting(_:)` (решение 8 плана 14): нода .zstack с флагом noHits.
public struct _HitTestingModifier<Content: View>: PrimitiveView {
  let enabled: Bool
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setHitTesting(n, view.enabled)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Как `.allowsHitTesting` у SwiftUI: false — поддерево не принимает касаний (жесты, острова, прокрутка), касание идёт
  /// тому, что под ним. VoiceOver: цель тапа под выключением не кнопка и не цель активации (решение 2 плана 18), но
  /// подписи и прочие элементы поддерева остаются. ponytail: элемент без своей цели тапа активируется тапом в центре
  /// через hit-test — под оверлеем он активирует то, что над ним. Апгрейд — `.isModal` оверлея (решение 5 плана 18).
  public func allowsHitTesting(_ enabled: Bool) -> _HitTestingModifier<Self> { .init(enabled: enabled, content: self) }

  /// Заслон (решение 8 плана 14): рамка view принимает касания без жестов — цели под ней их не получают (модальная
  /// панель, подложка меню). В Blink hit-область — всегда рамка, форма не нужна. Заливки и материалы без жестов касаний
  /// не заслоняют: бару над лентой (`.safeAreaInset`), панели поверх скролла — `.contentShape()` (решение I3 финальной
  /// волны плана 14).
  public func contentShape() -> _GroupModifier<Self> {
    .init(paint: PaintProps(hitID: FrameSnapshot.HitTarget.occluder, hitMask: .occluder), content: self)
  }
}
