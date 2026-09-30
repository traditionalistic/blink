/// value прошлого прохода у `.animation(_:value:)`. Зеркалит последнее значение каждого прохода: сравнение — с прошлой
/// реконсиляцией, а не с последним значением, под которым анимация стартовала (как у SwiftUI).
final class ValueBox<V: Equatable>: ElementBox {
  var value: V
  init(_ v: V) { value = v }
}

/// Неявная анимация (решение 4 плана 9, как `.animation(_:value:)` у SwiftUI): value отличается от прошлого прохода —
/// изменения анимируемых свойств, вставки и удаления в поддереве идут с `animation` (nil — без анимации, даже внутри
/// withAnimation); то же value — поддерево под анимацией прохода. Своя транзакция элемента внутри по-прежнему ближе.
/// Элемент без ноды.
public struct _AnimationModifier<Content: View, V: Equatable>: PrimitiveView {
  let animation: Animation?
  let value: V
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { ValueBox(view.value) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: ValueBox<V>.self)
    let changed = !created && box.value != view.value
    box.value = view.value
    let saved = r.animation
    if changed {
      r.animation = view.animation
      // completion транзакции ждёт и её (задача 8 плана 21), как у SwiftUI; вечный повтор — нет (как у keyframes).
      r.animation?.group = view.animation?.repeatsForever == true ? 0 : saved?.group ?? 0
    }
    r.children(of: e) { $0.child(view.content) }
    r.animation = saved
    r.finish(e)
  }
}

extension View {
  public func animation<V: Equatable>(_ animation: Animation?, value: V) -> _AnimationModifier<Self, V> {
    .init(animation: animation, value: value, content: self)
  }
}
