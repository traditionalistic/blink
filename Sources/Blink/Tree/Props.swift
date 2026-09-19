@frozen public struct Insets: Equatable, Sendable {
  public var top: Float, leading: Float, bottom: Float, trailing: Float
  public init(top: Float = 0, leading: Float = 0, bottom: Float = 0, trailing: Float = 0) {
    self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing
  }
  public init(all v: Float) { self.init(top: v, leading: v, bottom: v, trailing: v) }
  public static let zero = Insets()
  @inlinable public var horizontal: Float { leading + trailing }
  @inlinable public var vertical: Float { top + bottom }
}

/// Модель Flutter: min ≤ размер ≤ max по каждой оси; max может быть .infinity.
@frozen public struct BoxConstraints: Equatable, Sendable {
  public var min: SIMD2<Float>
  public var max: SIMD2<Float>
  public init(min: SIMD2<Float> = .zero, max: SIMD2<Float> = SIMD2(.infinity, .infinity)) { self.min = min; self.max = max }
  public static func tight(_ s: SIMD2<Float>) -> BoxConstraints { BoxConstraints(min: s, max: s) }
  public static func loose(_ s: SIMD2<Float>) -> BoxConstraints { BoxConstraints(min: .zero, max: s) }
  public static let unbounded = BoxConstraints()
  @inlinable public var hasBoundedWidth: Bool { max.x.isFinite }
  @inlinable public var hasBoundedHeight: Bool { max.y.isFinite }
  /// Ближайший к `s` размер внутри [min, max].
  @inlinable public func constrain(_ s: SIMD2<Float>) -> SIMD2<Float> { pointwiseMin(pointwiseMax(s, min), max) }
  /// «Заполнить»: max там, где он конечен, иначе min. Так ведут себя rect и frame без ребёнка.
  @inlinable public var biggest: SIMD2<Float> { SIMD2(hasBoundedWidth ? max.x : min.x, hasBoundedHeight ? max.y : min.y) }
  /// Constraints ребёнка у frame: его [lo, hi], зажатые в наш диапазон (Flutter `enforce`). Родитель всегда побеждает.
  @inlinable public func enforcing(min lo: SIMD2<Float>, max hi: SIMD2<Float>) -> BoxConstraints {
    BoxConstraints(min: constrain(lo), max: constrain(hi))
  }
}

/// 48 байт. Какие поля читает какой kind — см. Layout.swift; остальные игнорируются.
@frozen public struct LayoutProps: Equatable, Sendable {
  public var minSize: SIMD2<Float>      // frame: нижняя граница собственных constraints
  public var maxSize: SIMD2<Float>      // frame: верхняя граница (.infinity = нет)
  public var alignment: SIMD2<Float>    // zstack: обе оси; hstack/vstack: cross-ось. 0 leading/top, 0.5 center, 1 trailing/bottom
  public var padding: Insets            // padding
  public var spacing: Float             // hstack/vstack
  public var flexGrow: Float            // ребёнок hstack/vstack: доля свободного места по main-оси
  public init(minSize: SIMD2<Float> = .zero, maxSize: SIMD2<Float> = SIMD2(.infinity, .infinity),
              alignment: SIMD2<Float> = .zero, padding: Insets = .zero, spacing: Float = 0, flexGrow: Float = 0) {
    self.minSize = minSize; self.maxSize = maxSize; self.alignment = alignment
    self.padding = padding; self.spacing = spacing; self.flexGrow = flexGrow
  }
}

/// Paint-свойства ноды. Любая нода (и контейнер) рисует свой rect, если isVisible.
@frozen public struct PaintProps: Equatable, Sendable {
  public var radii: SIMD4<Float>        // tl, tr, br, bl
  public var fill: RGBA
  public var fill2: RGBA                // конец градиента, если gradientAxis != 0
  public var borderColor: RGBA
  public var shadowColor: RGBA
  public var shadowOffset: SIMD2<Float>
  public var borderWidth: Float
  public var shadowBlur: Float          // > 0 включает тень
  public var opacity: Float             // умножается на альфу примитивов поддерева (спек §6, v1)
  public var gradientAxis: UInt8        // 0 нет, 1 горизонтально, 2 вертикально
  public var clipsChildren: Bool        // scissor по собственному frame для поддерева
  public init(fill: RGBA = .clear, fill2: RGBA = .clear, gradientAxis: UInt8 = 0, radii: SIMD4<Float> = .zero,
              borderColor: RGBA = .clear, borderWidth: Float = 0,
              shadowColor: RGBA = .clear, shadowBlur: Float = 0, shadowOffset: SIMD2<Float> = .zero,
              opacity: Float = 1, clipsChildren: Bool = false) {
    self.radii = radii; self.fill = fill; self.fill2 = fill2; self.borderColor = borderColor
    self.shadowColor = shadowColor; self.shadowOffset = shadowOffset; self.borderWidth = borderWidth
    self.shadowBlur = shadowBlur; self.opacity = opacity; self.gradientAxis = gradientAxis; self.clipsChildren = clipsChildren
  }
  @inlinable public var hasFill: Bool {
    fill.a > 0 || (gradientAxis != 0 && fill2.a > 0) || (borderWidth > 0 && borderColor.a > 0)
  }
  @inlinable public var hasShadow: Bool { shadowBlur > 0 && shadowColor.a > 0 }
  @inlinable public var isVisible: Bool { hasFill || hasShadow }
}
