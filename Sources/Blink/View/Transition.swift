/// Край для `.move(edge:)` (решение 3 плана 9).
public enum Edge: Sendable { case top, leading, bottom, trailing }

/// Состояние перехода (решение 3 плана 9): откуда нода приходит или куда уходит. opacity умножает поддерево, scale —
/// вокруг anchor (доли frame), offset — в точках, shift — в долях своего frame. Тождество ничего не меняет.
public struct TransitionState: Equatable, Sendable {
  public var opacity: Float
  public var scale: SIMD2<Float>
  public var anchor: SIMD2<Float>
  public var offset: SIMD2<Float>
  public var shift: SIMD2<Float>
  public init(opacity: Float = 1, scale: SIMD2<Float> = SIMD2(1, 1), anchor: SIMD2<Float> = SIMD2(0.5, 0.5),
              offset: SIMD2<Float> = .zero, shift: SIMD2<Float> = .zero) {
    self.opacity = opacity; self.scale = scale; self.anchor = anchor; self.offset = offset; self.shift = shift
  }
  public var isIdentity: Bool { opacity == 1 && scale == SIMD2(1, 1) && offset == .zero && shift == .zero }

  /// Оба сразу: opacity и масштаб перемножаются, смещения складываются, якорь — у того, кто масштабирует.
  // ponytail: масштабируют оба — якорь первого, второй масштаб едет вокруг чужого якоря. Апгрейд — хранить два масштаба
  // с якорями (два трансформа на обёртке), если такие пары понадобятся.
  func combined(with o: TransitionState) -> TransitionState {
    TransitionState(opacity: opacity * o.opacity, scale: scale * o.scale,
                    anchor: scale == SIMD2(1, 1) ? o.anchor : anchor, offset: offset + o.offset, shift: shift + o.shift)
  }
}

/// Переход вставки и удаления (решение 3 плана 9) — как AnyTransition у SwiftUI. Работает только в анимированной
/// транзакции (withAnimation, `.animation(_:value:)`): без анимации нода приходит и уходит сразу.
/// ponytail: у SwiftUI view без `.transition` приходит и уходит с `.opacity` по умолчанию; здесь — сразу (соседи при этом
/// съезжают, FLIP). Апгрейд — неявная обёртка `.opacity` у верхних нод вставленного/удалённого поддерева.
public struct AnyTransition: Equatable, Sendable {
  public var insertion: TransitionState
  public var removal: TransitionState
  public init(insertion: TransitionState, removal: TransitionState) { self.insertion = insertion; self.removal = removal }

  static func symmetric(_ s: TransitionState) -> AnyTransition { AnyTransition(insertion: s, removal: s) }

  public static let identity = symmetric(TransitionState())
  public static let opacity = symmetric(TransitionState(opacity: 0))
  public static let scale = AnyTransition.scale(scale: 0)
  public static func scale(scale s: Float, anchor: UnitPoint = .center) -> AnyTransition {
    symmetric(TransitionState(scale: SIMD2(s, s), anchor: SIMD2(anchor.x, anchor.y)))
  }
  /// Приход с края и уход к нему — на свой размер.
  public static func move(edge: Edge) -> AnyTransition {
    let shift: SIMD2<Float> = switch edge {
    case .leading: SIMD2(-1, 0)
    case .trailing: SIMD2(1, 0)
    case .top: SIMD2(0, -1)
    case .bottom: SIMD2(0, 1)
    }
    return symmetric(TransitionState(shift: shift))
  }
  public static func offset(x: Float = 0, y: Float = 0) -> AnyTransition { symmetric(TransitionState(offset: SIMD2(x, y))) }
  /// Приходит слева, уходит вправо.
  public static let slide = asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing))
  public static func asymmetric(insertion: AnyTransition, removal: AnyTransition) -> AnyTransition {
    AnyTransition(insertion: insertion.insertion, removal: removal.removal)
  }
  public func combined(with other: AnyTransition) -> AnyTransition {
    AnyTransition(insertion: insertion.combined(with: other.insertion), removal: removal.combined(with: other.removal))
  }
}

extension AnyTransition {
  /// Переход под окружение элемента (решения 2, 5 плана 10). RTL: края leading/trailing смысловые — сдвиг в долях
  /// frame по x зеркалится (`.move(edge:)`, `.slide`); смещение в точках (`.offset`) остаётся экранным, как `.offset`
  /// у view. Reduce Motion: движение заменяется растворением — остаётся только opacity, а переход без неё — `.opacity`.
  func resolved(in env: EnvironmentValues) -> AnyTransition {
    if env.accessibilityReduceMotion {
      return AnyTransition(insertion: AnyTransition.dissolve(insertion), removal: AnyTransition.dissolve(removal))
    }
    guard env.layoutDirection == .rightToLeft else { return self }
    var t = self
    t.insertion.shift.x = -t.insertion.shift.x
    t.removal.shift.x = -t.removal.shift.x
    return t
  }

  /// Reduce Motion: из состояния остаётся opacity; тождество остаётся тождеством.
  private static func dissolve(_ s: TransitionState) -> TransitionState {
    s.isIdentity ? s : TransitionState(opacity: s.opacity < 1 ? s.opacity : 0)
  }
}

/// Бокс элемента перехода: переход последнего прохода — его состояние ухода нужно, когда элемент удаляют.
final class TransitionBox: ElementBox {
  var transition = AnyTransition.identity
}

/// Переход поддерева (решение 3 плана 9): обёртка .zstack. Новая под анимацией прохода — встаёт в insertion и едет к
/// тождеству (с якорем insertion); уходящая под анимацией — едет в removal призраком (Reconciler.freeNodes). Обёртка —
/// как у opacity/offset: tight-constraints родителя ребёнку приходят ослабленными.
/// Приход — только если родительская нода уже разложена (как у SwiftUI анимируется переход самой вставленной view):
/// переходы внутри поддерева, вставленного целиком, и первый маунт появляются сразу. Свежая строка List — тоже, а её
/// приход и уход (id вставлен или удалён) ведёт обёртка `_ListRow` своей нодой (решение 1 плана 19).
public struct _TransitionModifier<Content: View>: PrimitiveView {
  let transition: AnyTransition
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { TransitionBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: TransitionBox.self)
    box.transition = view.transition.resolved(in: r.store.environments[Int(r.env)])
    let n = r.store.elements[Int(e)].node
    let insertion = box.transition.insertion
    // ponytail: «родитель разложен» — это родитель обёртки, поэтому .transition срабатывает, только если он внешний
    // модификатор вставляемой view: `.transition(.opacity).padding()` приходит сразу (как и уходит). Протягивать
    // переход через внешние модификаторы, как trait у SwiftUI, — если понадобится.
    if created, let animation = r.animation, !insertion.isIdentity,
       r.tree.nodes[Int(r.parentNode)].flags.contains(.laidOut) {
      r.applyTransition(n, insertion, animation: nil)
      r.applyTransition(n, TransitionState(anchor: insertion.anchor), animation: animation)
    }
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  public func transition(_ t: AnyTransition) -> _TransitionModifier<Self> { .init(transition: t, content: self) }
}
