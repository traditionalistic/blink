/// Событие жеста от host view (решение 8): цель — id из hit-test'а (PaintProps.hitID), координаты — сцены.
public struct GestureEvent: Equatable, Sendable {
  public enum Kind: UInt8, Sendable {
    case tap, longPress, dragChanged, dragEnded
    /// Какой маской искать цель в hit-test'е.
    public var mask: GestureMask {
      switch self {
      case .tap: .tap
      case .longPress: .longPress
      case .dragChanged, .dragEnded: .drag
      }
    }
  }
  public var kind: Kind
  public var target: UInt32
  public var location: SIMD2<Float>
  public var translation: SIMD2<Float>     // drag: от начала жеста; иначе 0
  /// drag: прогноз точки пальца к показу кадра (predictedTouches, решение 7 плана 10); без прогноза — location.
  public var predicted: SIMD2<Float>
  public init(kind: Kind, target: UInt32, location: SIMD2<Float>, translation: SIMD2<Float> = .zero,
              predicted: SIMD2<Float>? = nil) {
    self.kind = kind; self.target = target; self.location = location; self.translation = translation
    self.predicted = predicted ?? location
  }
}

/// Значение перетаскивания для onDrag: точка пальца (координаты сцены), сдвиг от начала жеста и прогноз точки к показу
/// кадра (predictedTouches, решение 7 плана 10) — перетаскиваемое, нарисованное по прогнозу, не отстаёт на кадр.
public struct DragValue: Equatable, Sendable {
  public var location: SIMD2<Float>
  public var translation: SIMD2<Float>
  /// Прогноз касания на один кадр (predictedTouches UIKit) — против задержки; не `predictedEndLocation` SwiftUI
  /// (баллистический конец броска): для fling-to-dismiss не годится. Без прогноза (конец жеста, UIKit не дал) — location.
  public var predictedLocation: SIMD2<Float>
  public var predictedTranslation: SIMD2<Float> { translation + predictedLocation - location }
  public init(location: SIMD2<Float>, translation: SIMD2<Float>, predictedLocation: SIMD2<Float>? = nil) {
    self.location = location; self.translation = translation; self.predictedLocation = predictedLocation ?? location
  }
}

/// Бокс элемента-модификатора жеста: обработчики из последнего rebuild и id цели (ElementStore.register).
final class GestureBox: ElementBox {
  var id: UInt32 = 0
  var tap: (@UIActor () -> Void)?
  var longPress: (@UIActor () -> Void)?
  var dragChanged: (@UIActor (DragValue) -> Void)?
  var dragEnded: (@UIActor (DragValue) -> Void)?

  func handle(_ e: GestureEvent) {
    let v = DragValue(location: e.location, translation: e.translation, predictedLocation: e.predicted)
    switch e.kind {
    case .tap: tap?()
    case .longPress: longPress?()
    case .dragChanged: dragChanged?(v)
    case .dragEnded: dragEnded?(v)
    }
  }
}

/// Цель жестов (решение 7): нода .zstack вокруг content с hitID/hitMask в paint. Каждый модификатор — своя нода и
/// свой id; вложенные цели делят жесты по маске, из вложенных побеждает внутренняя.
public struct _GestureModifier<Content: View>: PrimitiveView {
  let mask: GestureMask
  let tap: (@UIActor () -> Void)?
  let longPress: (@UIActor () -> Void)?
  let dragChanged: (@UIActor (DragValue) -> Void)?
  let dragEnded: (@UIActor (DragValue) -> Void)?
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { GestureBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: GestureBox.self)
    if created { r.store.register(box) }
    box.tap = view.tap
    box.longPress = view.longPress
    box.dragChanged = view.dragChanged
    box.dragEnded = view.dragEnded
    let n = r.store.elements[Int(e)].node
    r.setPaint(n, PaintProps(hitID: box.id, hitMask: view.mask), created: created)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  public func onTapGesture(perform action: @escaping @UIActor () -> Void) -> _GestureModifier<Self> {
    .init(mask: .tap, tap: action, longPress: nil, dragChanged: nil, dragEnded: nil, content: self)
  }

  public func onLongPressGesture(perform action: @escaping @UIActor () -> Void) -> _GestureModifier<Self> {
    .init(mask: .longPress, tap: nil, longPress: action, dragChanged: nil, dragEnded: nil, content: self)
  }

  /// Перетаскивание: цель берётся в точке касания и держит жест до конца. ponytail: внутри скролла UIKit может отдать
  /// жест UIScrollView (решение 8).
  public func onDrag(changed: @escaping @UIActor (DragValue) -> Void,
                     ended: @escaping @UIActor (DragValue) -> Void = { _ in }) -> _GestureModifier<Self> {
    .init(mask: .drag, tap: nil, longPress: nil, dragChanged: changed, dragEnded: ended, content: self)
  }
}
