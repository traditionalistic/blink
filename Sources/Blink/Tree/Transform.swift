import Foundation   // cos, sin

/// Аффинное преобразование плоскости (решение 2 плана 8): p ↦ c0·p.x + c1·p.y + t — столбцы линейной части и сдвиг.
/// Зеркало `Affine` в Shaders.metal, 24 байта.
@frozen public struct Affine2D: Equatable, Sendable {
  public var c0: SIMD2<Float>
  public var c1: SIMD2<Float>
  public var t: SIMD2<Float>
  public init(c0: SIMD2<Float>, c1: SIMD2<Float>, t: SIMD2<Float>) { self.c0 = c0; self.c1 = c1; self.t = t }
  public static let identity = Affine2D(c0: SIMD2(1, 0), c1: SIMD2(0, 1), t: .zero)

  /// Линейная часть — без сдвига.
  @inlinable public func linear(_ v: SIMD2<Float>) -> SIMD2<Float> { c0 * v.x + c1 * v.y }
  @inlinable public func apply(_ p: SIMD2<Float>) -> SIMD2<Float> { linear(p) + t }

  /// self ∘ o: сначала o, потом self.
  public func concatenating(_ o: Affine2D) -> Affine2D {
    Affine2D(c0: linear(o.c0), c1: linear(o.c1), t: apply(o.t))
  }

  /// Обратное преобразование; nil — вырожденное (масштаб 0 по какой-то оси, решение 5).
  public func inverted() -> Affine2D? {
    let det = c0.x * c1.y - c1.x * c0.y
    guard abs(det) > 1e-12 else { return nil }
    let i0 = SIMD2(c1.y, -c0.y) / det, i1 = SIMD2(-c1.x, c0.x) / det
    return Affine2D(c0: i0, c1: i1, t: -(i0 * t.x + i1 * t.y))
  }

  /// Ограничивающий прямоугольник образа r: culling, clip, accessibility, острова (решение 3).
  public func bounds(_ r: Rect) -> Rect {
    let a = apply(r.origin), b = apply(SIMD2(r.maxX, r.y)), c = apply(SIMD2(r.x, r.maxY)), d = apply(r.origin + r.size)
    let lo = pointwiseMin(pointwiseMin(a, b), pointwiseMin(c, d))
    let hi = pointwiseMax(pointwiseMax(a, b), pointwiseMax(c, d))
    return Rect(origin: lo, size: hi - lo)
  }
}

/// Трансформ ноды (решение 1 плана 8): масштаб и поворот вокруг якоря — доли её frame, (0.5, 0.5) — центр. Layout его
/// не видит; рисование, culling и hit-test — видят. Поворот в радианах, положительный — по часовой (ось y вниз).
@frozen public struct Transform2D: Equatable, Sendable {
  public var scale: SIMD2<Float>
  public var rotation: Float
  public var anchor: SIMD2<Float>
  /// Сдвиг в долях своего frame (решение 1 плана 9): (−1, 0) — на свою ширину влево. Переходу `.move(edge:)` нужен
  /// размер ноды, которого при вставке ещё нет, — доля разрешается здесь, по frame.
  public var translation: SIMD2<Float>
  public init(scale: SIMD2<Float> = SIMD2(1, 1), rotation: Float = 0, anchor: SIMD2<Float> = SIMD2(0.5, 0.5),
              translation: SIMD2<Float> = .zero) {
    self.scale = scale; self.rotation = rotation; self.anchor = anchor; self.translation = translation
  }
  public static let identity = Transform2D()

  /// Якорь у тождества ни на что не влияет.
  @inlinable public var isIdentity: Bool { scale == SIMD2(1, 1) && rotation == 0 && translation == .zero }

  /// p ↦ c + R·S·(p − c) + translation·size, c — якорь в frame.
  public func affine(in frame: Rect) -> Affine2D {
    let c = frame.origin + anchor * frame.size
    let cs = cos(rotation), sn = sin(rotation)
    let c0 = SIMD2(cs, sn) * scale.x, c1 = SIMD2(-sn, cs) * scale.y
    return Affine2D(c0: c0, c1: c1, t: c - (c0 * c.x + c1 * c.y) + translation * frame.size)
  }
}
