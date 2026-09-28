/// Прямоугольник в points. Один тип на layout (frames), snapshot и scissor.
@frozen public struct Rect: Hashable, Sendable {
  public var origin: SIMD2<Float>
  public var size: SIMD2<Float>

  public init(origin: SIMD2<Float>, size: SIMD2<Float>) { self.origin = origin; self.size = size }
  public init(x: Float, y: Float, width: Float, height: Float) {
    origin = SIMD2(x, y); size = SIMD2(width, height)
  }

  public static let zero = Rect(origin: .zero, size: .zero)
  public static let infinite = Rect(x: -1e9, y: -1e9, width: 2e9, height: 2e9)

  @inlinable public var x: Float { origin.x }
  @inlinable public var y: Float { origin.y }
  @inlinable public var width: Float { size.x }
  @inlinable public var height: Float { size.y }
  @inlinable public var maxX: Float { origin.x + size.x }
  @inlinable public var maxY: Float { origin.y + size.y }
  @inlinable public var isEmpty: Bool { size.x <= 0 || size.y <= 0 }

  @inlinable public func intersection(_ o: Rect) -> Rect {
    let lo = pointwiseMax(origin, o.origin)
    let hi = pointwiseMin(origin + size, o.origin + o.size)
    return Rect(origin: lo, size: pointwiseMax(hi - lo, .zero))
  }
  @inlinable public func intersects(_ o: Rect) -> Bool { !intersection(o).isEmpty }
  @inlinable public func offset(by d: SIMD2<Float>) -> Rect { Rect(origin: origin + d, size: size) }

  /// Наименьший прямоугольник, содержащий оба; пустой — нейтральный (решение 1 плана 12: рамка содержимого слоя).
  @inlinable public func union(_ o: Rect) -> Rect {
    if isEmpty { return o }
    if o.isEmpty { return self }
    let lo = pointwiseMin(origin, o.origin)
    return Rect(origin: lo, size: pointwiseMax(origin + size, o.origin + o.size) - lo)
  }
  /// Сжатый на d с каждой стороны; d < 0 — раздутый.
  @inlinable public func insetBy(_ d: Float) -> Rect { Rect(origin: origin + d, size: size - 2 * d) }
  /// Сжатый на d.x слева и справа, на d.y сверху и снизу; d < 0 — раздутый.
  @inlinable public func insetBy(_ d: SIMD2<Float>) -> Rect { Rect(origin: origin + d, size: size - 2 * d) }

  /// Полуоткрытый: левая и верхняя граница внутри, правая и нижняя — нет (соседние rect не делят точку).
  @inlinable public func contains(_ p: SIMD2<Float>) -> Bool {
    p.x >= origin.x && p.y >= origin.y && p.x < maxX && p.y < maxY
  }

  /// Замкнутый: p внутри или на любой границе — пустой остров на нижнем/правом краю clip'а в кадре (решение I1 ревью
  /// задачи 2 плана 16).
  @inlinable public func touches(_ p: SIMD2<Float>) -> Bool {
    p.x >= origin.x && p.y >= origin.y && p.x <= maxX && p.y <= maxY
  }

  /// r целиком внутри (включая границы): пустая полоса (ширина/высота 0) не содержит непустой r.
  @inlinable public func contains(_ r: Rect) -> Bool {
    r.x >= x && r.y >= y && r.maxX <= maxX && r.maxY <= maxY
  }
}
