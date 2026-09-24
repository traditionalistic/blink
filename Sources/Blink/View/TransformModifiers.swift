/// Угол поворота (решение 7 плана 8). Положительный — по часовой.
public struct Angle: Equatable, Sendable {
  public var radians: Float
  public init(radians: Float) { self.radians = radians }
  public static func radians(_ r: Float) -> Angle { Angle(radians: r) }
  public static func degrees(_ d: Float) -> Angle { Angle(radians: d * .pi / 180) }
  public static let zero = Angle(radians: 0)
}

/// Точка в долях frame: (0, 0) — левый верхний угол, (1, 1) — правый нижний (решение 7 плана 8).
public struct UnitPoint: Equatable, Sendable {
  public var x: Float
  public var y: Float
  public init(x: Float, y: Float) { self.x = x; self.y = y }
  public static let center = UnitPoint(x: 0.5, y: 0.5)
  public static let topLeading = UnitPoint(x: 0, y: 0)
  public static let top = UnitPoint(x: 0.5, y: 0)
  public static let topTrailing = UnitPoint(x: 1, y: 0)
  public static let leading = UnitPoint(x: 0, y: 0.5)
  public static let trailing = UnitPoint(x: 1, y: 0.5)
  public static let bottomLeading = UnitPoint(x: 0, y: 1)
  public static let bottom = UnitPoint(x: 0.5, y: 1)
  public static let bottomTrailing = UnitPoint(x: 1, y: 1)
}

/// Трансформ поддерева (решение 7 плана 8): нода .zstack с Transform2D, анимируется. Layout его не видит — соседи не
/// двигаются; рисование, culling и hit-test — видят (цель жеста внутри модификатора следует за образом, снаружи —
/// хит по нетрансформированной рамке). Вложенные модификаторы — вложенные ноды, внешний применяется последним.
/// Обёртка .zstack — как у offset/opacity: tight-constraints родителя ребёнку приходят ослабленными.
public struct _TransformModifier<Content: View>: PrimitiveView {
  let transform: Transform2D
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setTransform(n, view.transform, animation: created ? nil : r.animation, time: r.time)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  public func scaleEffect(_ s: Float, anchor: UnitPoint = .center) -> _TransformModifier<Self> {
    scaleEffect(x: s, y: s, anchor: anchor)
  }
  public func scaleEffect(x: Float = 1, y: Float = 1, anchor: UnitPoint = .center) -> _TransformModifier<Self> {
    .init(transform: Transform2D(scale: SIMD2(x, y), anchor: SIMD2(anchor.x, anchor.y)), content: self)
  }
  public func rotationEffect(_ angle: Angle, anchor: UnitPoint = .center) -> _TransformModifier<Self> {
    .init(transform: Transform2D(rotation: angle.radians, anchor: SIMD2(anchor.x, anchor.y)), content: self)
  }
}
