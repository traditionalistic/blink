/// Модификаторы v1 оборачивают content в ноду (решение 7): padding → .padding, frame/flexGrow → .frame,
/// opacity/clipped → .zstack с paint. ponytail: слияние LayoutProps в ноду ребёнка-примитива — когда упрётся layout.
public struct _PaddingModifier<Content: View>: PrimitiveView {
  let insets: Insets
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .padding, layout: LayoutProps(padding: view.insets), content: view.content)
  }
}

public struct _FrameModifier<Content: View>: PrimitiveView {
  let layout: LayoutProps
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .frame, layout: view.layout, content: view.content)
  }
}

public struct _GroupModifier<Content: View>: PrimitiveView {
  let paint: PaintProps
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .zstack, paint: view.paint, content: view.content)
  }
}

extension View {
  public func padding(_ insets: Insets) -> _PaddingModifier<Self> { .init(insets: insets, content: self) }
  public func padding(_ all: Float = 16) -> _PaddingModifier<Self> { padding(Insets(all: all)) }

  /// Фиксированный размер по заданным осям (Flutter ConstrainedBox: ребёнок принуждается).
  public func frame(width: Float? = nil, height: Float? = nil) -> _FrameModifier<Self> {
    var l = LayoutProps()
    if let w = width { l.minSize.x = w; l.maxSize.x = w }
    if let h = height { l.minSize.y = h; l.maxSize.y = h }
    return .init(layout: l, content: self)
  }
  public func frame(minWidth: Float = 0, maxWidth: Float = .infinity, minHeight: Float = 0, maxHeight: Float = .infinity) -> _FrameModifier<Self> {
    .init(layout: LayoutProps(minSize: SIMD2(minWidth, minHeight), maxSize: SIMD2(maxWidth, maxHeight)), content: self)
  }
  /// Доля свободного места по main-оси родительского стека.
  public func flexGrow(_ grow: Float = 1) -> _FrameModifier<Self> { .init(layout: LayoutProps(flexGrow: grow), content: self) }

  public func opacity(_ value: Float) -> _GroupModifier<Self> { .init(paint: PaintProps(opacity: value), content: self) }
  public func clipped() -> _GroupModifier<Self> { .init(paint: PaintProps(clipsChildren: true), content: self) }

  public func font(_ f: Font) -> _EnvironmentModifier<Self, Font> { environment(\.font, f) }
  public func foregroundColor(_ c: RGBA) -> _EnvironmentModifier<Self, RGBA> { environment(\.foregroundColor, c) }
}
