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
  /// тому, что под ним. ponytail: VoiceOver — цель тапа под выключением не кнопка, но подписи и прочие элементы поддерева
  /// остаются, а активация любого элемента — тап в его центре через hit-test: элемент под оверлеем активирует то, что
  /// над ним. Апгрейд — адресная активация (запись несёт hitID, активация сверяет его с hit-test'ом) — в проходе
  /// VoiceOver в конце, вместе с `accessibilityViewIsModal`.
  public func allowsHitTesting(_ enabled: Bool) -> _HitTestingModifier<Self> { .init(enabled: enabled, content: self) }

  /// Заслон (решение 8 плана 14): рамка view принимает касания без жестов — цели под ней их не получают (модальная
  /// панель, подложка меню). В Blink hit-область — всегда рамка, форма не нужна. Заливки и материалы без жестов касаний
  /// не заслоняют: бару над лентой (`.safeAreaInset`), панели поверх скролла — `.contentShape()` (решение I3 финальной
  /// волны плана 14).
  public func contentShape() -> _GroupModifier<Self> {
    .init(paint: PaintProps(hitID: FrameSnapshot.HitTarget.occluder, hitMask: .occluder), content: self)
  }
}
