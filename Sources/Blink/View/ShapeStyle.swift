/// Paint resolved using the environment at the point where it is drawn.
public protocol ShapeStyle: Sendable {
  associatedtype Resolved: Sendable
  func resolve(in environment: EnvironmentValues) -> Resolved
}

/// Resolved paint that can fill a shape or background.
public protocol ShapeFill: Sendable {
  @UIActor func applyFill<Shape: ShapeView>(to shape: Shape) -> Shape
}

/// Resolved paint that can trace a shape's outline.
public protocol ShapeStroke: Sendable {
  @UIActor func applyStroke<Shape: ShapeView>(to shape: Shape, style: StrokeStyle, inset: Bool) -> Shape
}

extension RGBA: ShapeStyle, ShapeFill, ShapeStroke {
  public func resolve(in environment: EnvironmentValues) -> Self { self }
  public func applyFill<Shape: ShapeView>(to shape: Shape) -> Shape { shape.fill(self) }
  public func applyStroke<Shape: ShapeView>(to shape: Shape, style: StrokeStyle, inset: Bool) -> Shape {
    inset ? shape.strokeBorder(self, style: style) : shape.stroke(self, style: style)
  }
}

extension ShapeStyle where Self == RGBA {
  public static var clear: Self { RGBA.clear }
  public static var black: Self { RGBA.black }
  public static var white: Self { RGBA.white }
}

extension Color: ShapeStyle {
  public nonisolated func resolve(in environment: EnvironmentValues) -> RGBA {
    resolve(in: environment.colorScheme, contrast: environment.colorSchemeContrast)
  }
}

extension LinearGradient: ShapeStyle, ShapeFill, ShapeStroke {
  public func resolve(in environment: EnvironmentValues) -> Self { self }
  public func applyFill<Shape: ShapeView>(to shape: Shape) -> Shape { shape.fill(self) }
  public func applyStroke<Shape: ShapeView>(to shape: Shape, style: StrokeStyle, inset: Bool) -> Shape {
    inset ? shape.strokeBorder(self, style: style) : shape.stroke(self, style: style)
  }
}

extension RadialGradient: ShapeStyle, ShapeFill {
  public func resolve(in environment: EnvironmentValues) -> Self { self }
  public func applyFill<Shape: ShapeView>(to shape: Shape) -> Shape { shape.fill(self) }
}

extension AngularGradient: ShapeStyle, ShapeStroke {
  public func resolve(in environment: EnvironmentValues) -> Self { self }
  public func applyStroke<Shape: ShapeView>(to shape: Shape, style: StrokeStyle, inset: Bool) -> Shape {
    inset ? shape.strokeBorder(self, style: style) : shape.stroke(self, style: style)
  }
}

extension ShapeView {
  public func fill<S: ShapeStyle>(_ style: S) -> _StyledShape<Self> where S.Resolved: ShapeFill {
    _StyledShape { _ in self }.fill(style)
  }

  public func stroke<S: ShapeStyle>(_ style: S, lineWidth: Float = 1) -> _StyledShape<Self> where S.Resolved: ShapeStroke {
    stroke(style, style: StrokeStyle(lineWidth: lineWidth))
  }

  public func stroke<S: ShapeStyle>(_ paint: S, style: StrokeStyle) -> _StyledShape<Self> where S.Resolved: ShapeStroke {
    _StyledShape { _ in self }.stroke(paint, style: style)
  }

  public func strokeBorder<S: ShapeStyle>(_ style: S, lineWidth: Float = 1) -> _StyledShape<Self> where S.Resolved: ShapeStroke {
    strokeBorder(style, style: StrokeStyle(lineWidth: lineWidth))
  }

  public func strokeBorder<S: ShapeStyle>(_ paint: S, style: StrokeStyle) -> _StyledShape<Self> where S.Resolved: ShapeStroke {
    _StyledShape { _ in self }.strokeBorder(paint, style: style)
  }
}

extension Rectangle {
  public func fill<S: ShapeStyle>(_ style: S) -> _StyledShape<RoundedRectangle> where S.Resolved: ShapeFill {
    styledRectangle.fill(style)
  }

  public func stroke<S: ShapeStyle>(_ style: S, lineWidth: Float = 1) -> _StyledShape<RoundedRectangle>
    where S.Resolved: ShapeStroke {
    styledRectangle.stroke(style, lineWidth: lineWidth)
  }

  public func stroke<S: ShapeStyle>(_ paint: S, style: StrokeStyle) -> _StyledShape<RoundedRectangle>
    where S.Resolved: ShapeStroke {
    styledRectangle.stroke(paint, style: style)
  }

  public func strokeBorder<S: ShapeStyle>(_ style: S, lineWidth: Float = 1) -> _StyledShape<RoundedRectangle>
    where S.Resolved: ShapeStroke {
    styledRectangle.strokeBorder(style, lineWidth: lineWidth)
  }

  public func strokeBorder<S: ShapeStyle>(_ paint: S, style: StrokeStyle) -> _StyledShape<RoundedRectangle>
    where S.Resolved: ShapeStroke {
    styledRectangle.strokeBorder(paint, style: style)
  }

  private var styledRectangle: RoundedRectangle {
    var shape = RoundedRectangle(cornerRadius: 0)
    shape.paint = paint
    return shape
  }
}

/// A shape whose paint is resolved during reconciliation.
public struct _StyledShape<Shape: ShapeView>: View, _ShapedShadow {
  private let render: @UIActor (EnvironmentValues) -> Shape
  @Environment(\.self) private var environment

  init(_ render: @escaping @UIActor (EnvironmentValues) -> Shape) { self.render = render }

  public var body: Shape { render(environment) }

  public func fill<S: ShapeStyle>(_ style: S) -> Self where S.Resolved: ShapeFill {
    updating { shape, environment in style.resolve(in: environment).applyFill(to: shape) }
  }

  public func stroke<S: ShapeStyle>(_ style: S, lineWidth: Float = 1) -> Self where S.Resolved: ShapeStroke {
    stroke(style, style: StrokeStyle(lineWidth: lineWidth))
  }

  public func stroke<S: ShapeStyle>(_ paint: S, style: StrokeStyle) -> Self where S.Resolved: ShapeStroke {
    updating { shape, environment in paint.resolve(in: environment).applyStroke(to: shape, style: style, inset: false) }
  }

  public func strokeBorder<S: ShapeStyle>(_ style: S, lineWidth: Float = 1) -> Self where S.Resolved: ShapeStroke {
    strokeBorder(style, style: StrokeStyle(lineWidth: lineWidth))
  }

  public func strokeBorder<S: ShapeStyle>(_ paint: S, style: StrokeStyle) -> Self where S.Resolved: ShapeStroke {
    updating { shape, environment in paint.resolve(in: environment).applyStroke(to: shape, style: style, inset: true) }
  }

  public func shadow(color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.33), radius: Float, x: Float = 0, y: Float = 0) -> Self {
    updating { shape, _ in shape.shadow(color: color, radius: radius, x: x, y: y) }
  }

  private func updating(_ update: @escaping @UIActor (Shape, EnvironmentValues) -> Shape) -> Self {
    let render = render
    return Self { environment in update(render(environment), environment) }
  }
}

extension View {
  public func background<S: ShapeStyle>(_ style: S, cornerRadius: Float = 0,
                                         ignoresSafeAreaEdges edges: Edge.Set = .all) -> _StyledBackground<Self, S>
    where S.Resolved: ShapeFill {
    _StyledBackground(content: self, style: style, cornerRadius: cornerRadius, edges: edges)
  }
}

/// A background that resolves its paint in the current environment.
public struct _StyledBackground<Content: View, Style: ShapeStyle>: View, _ShapedShadow where Style.Resolved: ShapeFill {
  let content: Content
  let style: Style
  private var shape: RoundedRectangle
  @Environment(\.self) private var environment

  init(content: Content, style: Style, cornerRadius: Float, edges: Edge.Set) {
    self.content = content
    self.style = style
    shape = RoundedRectangle(cornerRadius: cornerRadius)
    shape.paint.safeAreaEdges = cornerRadius > 0 ? [] : edges
  }

  public var body: _GroupModifier<Content> {
    let resolved = style.resolve(in: environment).applyFill(to: shape)
    return _GroupModifier(paint: resolved.paint, gradient: resolved._gradient, content: content)
  }

  public func shadow(color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.33), radius: Float, x: Float = 0, y: Float = 0) -> Self {
    var copy = self
    copy.shape = shape.shadow(color: color, radius: radius, x: x, y: y)
    return copy
  }
}
