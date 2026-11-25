/// Событие жеста от host view (решение 8): цель — id из hit-test'а (PaintProps.hitID), координаты — сцены.
public struct GestureEvent: Equatable, Sendable {
  public enum Kind: UInt8, Sendable {
    case tap, longPress, dragChanged, dragEnded
    /// Решение 4 плана 16: двойной тап, продолжение long press перетаскиванием, pinch.
    case doubleTap, longPressChanged, longPressEnded, pinchChanged, pinchEnded
    /// Действие accessibility (решение 3 плана 18): host шлёт его по id цели действия, не по точке.
    case accessibilityAction
    case rotationChanged, rotationEnded
    /// Какой маской искать цель в hit-test'е. У `.accessibilityAction` — пустая: hit-test'ом его не ищут, а пустая маска
    /// не пересекается ни с одной целью (`HitTester` — `!isDisjoint`), так что точкой его не доставить никому.
    public var mask: GestureMask {
      switch self {
      case .tap: .tap
      case .doubleTap: .doubleTap
      case .longPress, .longPressChanged, .longPressEnded: .longPress
      case .dragChanged, .dragEnded: .drag
      case .pinchChanged, .pinchEnded: .pinch
      case .rotationChanged, .rotationEnded: .rotation
      case .accessibilityAction: []
      }
    }
    /// Промежуточное событие непрерывного жеста: пальцу важно последнее — Scene.dispatch коалесцирует соседние.
    var coalesces: Bool {
      self == .dragChanged || self == .longPressChanged || self == .pinchChanged || self == .rotationChanged
    }
  }
  public var kind: Kind
  public var target: UInt32
  public var location: SIMD2<Float>        // pinch: центр касаний
  public var translation: SIMD2<Float>     // drag, long press → drag: от начала жеста; иначе 0
  /// drag: прогноз точки пальца к показу кадра (predictedTouches, решение 7 плана 10); без прогноза — location.
  public var predicted: SIMD2<Float>
  /// drag: скорость pan'а, pt/с (`velocity(in:)` UIKit, задача 6 подпроекта 21); иначе 0.
  public var velocity: SIMD2<Float>
  /// pinch: масштаб от начала жеста; иначе 1.
  public var scale: Float
  /// Rotation in radians since the gesture began.
  public var rotation: Float
  /// `dragEnded`/`longPressEnded`: жест отменён системой (`.cancelled`/`.failed` UIKit), а не отпущен пальцем
  /// (решение M4 финальной волны плана 16). Концы не коалесцируются — флаг доходит до обработчика.
  public var isCancelled: Bool
  public init(kind: Kind, target: UInt32, location: SIMD2<Float>, translation: SIMD2<Float> = .zero,
              predicted: SIMD2<Float>? = nil, velocity: SIMD2<Float> = .zero, scale: Float = 1, rotation: Float = 0,
              isCancelled: Bool = false) {
    self.kind = kind; self.target = target; self.location = location; self.translation = translation
    self.predicted = predicted ?? location
    self.velocity = velocity
    self.scale = scale
    self.rotation = rotation
    self.isCancelled = isCancelled
  }
}

/// Значение pinch для onPinch: масштаб от начала жеста и центр касаний (координаты сцены).
public struct PinchValue: Equatable, Sendable {
  public var scale: Float
  public var center: SIMD2<Float>
  public var isCancelled: Bool
  public init(scale: Float, center: SIMD2<Float>, isCancelled: Bool = false) {
    self.scale = scale; self.center = center; self.isCancelled = isCancelled
  }
}

public struct RotationValue: Equatable, Sendable {
  public let angle: Angle
  public let center: SIMD2<Float>
  public let isCancelled: Bool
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
  /// Скорость пальца, pt/с (задача 6 подпроекта 21): бросок — закрытие по скорости, а не только по пути. Long press →
  /// drag — 0.
  public var velocity: SIMD2<Float>
  /// Где остановился бы брошенный палец (как `predictedEndTranslation` SwiftUI): проекция инерции
  /// `UIScrollView.decelerationRate.normal` — translation + velocity · 0.998 / (1 − 0.998) / 1000.
  public var predictedEndTranslation: SIMD2<Float> { translation + velocity * Float(0.998 / (1 - 0.998) / 1000) }
  /// Конец жеста — отмена системой (входящий звонок, Центр управления, view ушёл из окна), а не подъём пальца (решение
  /// M4 финальной волны плана 16). SwiftUI при отмене `onEnded` не зовёт; Blink зовёт `ended`/`onEnded` с
  /// `isCancelled == true` — обработчику всё равно нужно снять своё состояние, но действие «отпустил» делать нельзя.
  public var isCancelled: Bool
  public init(location: SIMD2<Float>, translation: SIMD2<Float>, predictedLocation: SIMD2<Float>? = nil,
              velocity: SIMD2<Float> = .zero, isCancelled: Bool = false) {
    self.location = location; self.translation = translation; self.predictedLocation = predictedLocation ?? location
    self.velocity = velocity
    self.isCancelled = isCancelled
  }
}

/// Обработчики цели жеста; модификатор задаёт свои, остальные nil. `action` — действие accessibility
/// (`AccessibilityActionBox`, решение 3 плана 18): тап по той же цели его не зовёт.
struct GestureHandlers {
  var tap, doubleTap, longPress, action: (@UIActor () -> Void)?
  var spatialTap: (@UIActor (SIMD2<Float>) -> Void)?
  var longPressChanged, longPressEnded, dragChanged, dragEnded: (@UIActor (DragValue) -> Void)?
  var pinchChanged, pinchEnded: (@UIActor (PinchValue) -> Void)?
  var rotationChanged, rotationEnded: (@UIActor (RotationValue) -> Void)?
}

/// Бокс элемента-модификатора жеста: обработчики из последнего rebuild и id цели (ElementStore.register).
class GestureBox: ElementBox {
  var id: UInt32 = 0
  var on = GestureHandlers()
  final func handle(_ e: GestureEvent) {
    let v = DragValue(location: e.location, translation: e.translation, predictedLocation: e.predicted,
                      velocity: e.velocity, isCancelled: e.isCancelled)
    switch e.kind {
    case .tap:
      if let spatialTap = on.spatialTap { spatialTap(e.location) } else { on.tap?() }
    case .doubleTap:
      if let spatialTap = on.spatialTap { spatialTap(e.location) } else { on.doubleTap?() }
    case .longPress: on.longPress?()
    case .longPressChanged: on.longPressChanged?(v)
    case .longPressEnded: on.longPressEnded?(v)
    case .dragChanged: on.dragChanged?(v)
    case .dragEnded: on.dragEnded?(v)
    case .pinchChanged: on.pinchChanged?(PinchValue(scale: e.scale, center: e.location))
    case .pinchEnded: on.pinchEnded?(PinchValue(scale: e.scale, center: e.location, isCancelled: e.isCancelled))
    case .rotationChanged:
      on.rotationChanged?(RotationValue(angle: .radians(e.rotation), center: e.location, isCancelled: e.isCancelled))
    case .rotationEnded:
      on.rotationEnded?(RotationValue(angle: .radians(e.rotation), center: e.location, isCancelled: e.isCancelled))
    case .accessibilityAction: on.action?()
    }
  }
}

/// Цель жестов (решение 7): нода .zstack вокруг content с hitID/hitMask в paint. Каждый модификатор — своя нода и
/// свой id; вложенные цели делят жесты по маске, из вложенных побеждает внутренняя. Ось drag и выдержка long press —
/// в paint же (hitAxis, hitDuration): их читает host на main (решение 4 плана 16).
public struct _GestureModifier<Content: View>: PrimitiveView {
  let mask: GestureMask
  var isLink = false
  var axis: UInt8 = 0
  var duration: Float = 0
  let on: GestureHandlers
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { GestureBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: GestureBox.self)
    if created {
      r.store.register(box)
      if view.isLink { r.tree.nodes[Int(r.store.elements[Int(e)].node)].flags.insert(.linkTarget) }
    }
    box.on = view.on
    r.gestureTarget(e, id: box.id, mask: view.mask, axis: view.axis, duration: view.duration,
                    content: view.content, created: created)
  }
}

extension Reconciler {
  mutating func gestureTarget<C: View>(_ e: Int32, id: UInt32, mask: GestureMask, axis: UInt8 = 0,
                                       duration: Float = 0, content: C, created: Bool) {
    let n = store.elements[Int(e)].node
    setPaint(n, PaintProps(hitID: id, hitMask: mask, hitAxis: axis, hitDuration: duration), created: created)
    place(n)
    let saved = (parentNode, prevNode)
    parentNode = n; prevNode = RenderTree.none
    children(of: e) { $0.child(content) }
    (parentNode, prevNode) = saved
    finish(e)
  }
}

extension View {
  /// Тап; `count: 2` — двойной (решение 4 плана 16): одиночный тап в той же точке ждёт провала двойного, как в SwiftUI,
  /// а без цели двойного тапа под пальцем не задерживается.
  public func onTapGesture(count: Int = 1, perform action: @escaping @UIActor () -> Void) -> _GestureModifier<Self> {
    precondition(count == 1 || count == 2, "onTapGesture: count \(count) — поддержаны 1 и 2")
    return count == 1 ? .init(mask: .tap, on: .init(tap: action), content: self)
      : .init(mask: .doubleTap, on: .init(doubleTap: action), content: self)
  }

  /// Reports the tap location in the scene's coordinate space.
  public func onSpatialTapGesture(count: Int = 1, perform action: @escaping @UIActor (SIMD2<Float>) -> Void)
    -> _GestureModifier<Self> {
    precondition(count == 1 || count == 2, "onSpatialTapGesture accepts one or two taps")
    return .init(mask: count == 1 ? .tap : .doubleTap, on: .init(spatialTap: action), content: self)
  }

  /// Долгое нажатие: `perform` — когда палец продержался `minimumDuration`; `onChanged`/`onEnded` — продолжение того же
  /// касания перетаскиванием (решение 4 плана 16), translation — от точки признания. Цель держит жест до конца.
  /// `onEnded` зовётся и при отмене системой — с `DragValue.isCancelled` (в отличие от SwiftUI).
  public func onLongPressGesture(minimumDuration: Double = 0.5, perform action: @escaping @UIActor () -> Void,
                                 onChanged: (@UIActor (DragValue) -> Void)? = nil,
                                 onEnded: (@UIActor (DragValue) -> Void)? = nil) -> _GestureModifier<Self> {
    // 0 в paint — «по умолчанию UIKit»; нулевая выдержка — почти мгновенная.
    .init(mask: .longPress, duration: max(Float(minimumDuration), 0.001),
          on: .init(longPress: action, longPressChanged: onChanged, longPressEnded: onEnded), content: self)
  }

  /// Перетаскивание: цель берётся в точке касания и держит жест до конца. `axis` (решение 4 плана 16): жест начинается,
  /// только если первый сдвиг больше по этой оси, — иначе палец достаётся скроллу под целью (свайп строки в List).
  /// Внутри скролла прокрутка ждёт провала жеста цели; цель, внутри которой скролл (шторка с ScrollView), оставляет
  /// первенство скроллу — кроме краёв его `.scrollEdgeHandoff(_:)`. `DragValue.velocity` — скорость пальца. ponytail:
  /// цель без оси внутри скролла забирает жест целиком — скролл с неё не начать. `ended` зовётся и при отмене системой
  /// — с `DragValue.isCancelled` (в отличие от SwiftUI).
  public func onDrag(axis: Axis? = nil, changed: @escaping @UIActor (DragValue) -> Void,
                     ended: @escaping @UIActor (DragValue) -> Void = { _ in }) -> _GestureModifier<Self> {
    .init(mask: .drag, axis: axis.map { $0.rawValue + 1 } ?? 0, on: .init(dragChanged: changed, dragEnded: ended),
          content: self)
  }

  /// Pinch (решение 4 плана 16): цель — в центре касаний при начале; идёт вместе с onDrag той же цели (зум с
  /// перемещением).
  public func onPinch(changed: @escaping @UIActor (PinchValue) -> Void,
                      ended: @escaping @UIActor (PinchValue) -> Void = { _ in }) -> _GestureModifier<Self> {
    .init(mask: .pinch, on: .init(pinchChanged: changed, pinchEnded: ended), content: self)
  }

  /// Tracks two-finger rotation around the center of the touches in scene coordinates.
  /// Rotation can run alongside pinch and drag.
  public func onRotation(changed: @escaping @UIActor (RotationValue) -> Void,
                         ended: @escaping @UIActor (RotationValue) -> Void = { _ in }) -> _GestureModifier<Self> {
    .init(mask: .rotation, on: .init(rotationChanged: changed, rotationEnded: ended), content: self)
  }
}
