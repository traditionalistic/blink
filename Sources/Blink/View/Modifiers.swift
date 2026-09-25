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

/// Смещение поддерева (решение 3 плана 6): нода .zstack со смещением, анимируется. Что обёртка делает с layout —
/// см. `View.offset(x:y:)`.
public struct _OffsetModifier<Content: View>: PrimitiveView {
  let offset: SIMD2<Float>
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setOffset(n, view.offset, animation: created ? nil : r.animation, time: r.time)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

/// Форма clip'а (решение 5 плана 11): край режется со сглаживанием, в том числе под поворотом.
public enum ClipShape: Equatable, Sendable {
  case rect
  /// Радиусы углов: tl, tr, br, bl.
  case roundedRect(radii: SIMD4<Float>)
  /// Радиус — половина меньшей стороны: пилюля; в квадратной рамке — круг. ponytail: радиус 1e5 (SDF зажимает) —
  /// анимация к конечному радиусу идёт с рывком; апгрейд — флаг «половина стороны» в форме.
  case capsule
  public static func roundedRect(cornerRadius r: Float) -> ClipShape { .roundedRect(radii: SIMD4(repeating: r)) }
  var radii: SIMD4<Float> {
    switch self {
    case .rect: .zero
    case .roundedRect(let r): r
    case .capsule: SIMD4(repeating: 1e5)
    }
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

  /// Обрезать поддерево по форме (как `.clipShape` у SwiftUI); радиусы анимируются. Углы физические (tl, tr, br, bl,
  /// как у `Rectangle(radii:)`) — в RTL не зеркалятся (в отличие от `.clipShape(.rect(cornerRadii:))` у SwiftUI).
  /// Не скругляйте заливку тем же радиусом под формой — AA края перемножится (решение M6 финальной волны плана 11).
  /// ponytail: hit-test режет по рамке, а не по форме; острова (UIView) формой не режутся.
  public func clipShape(_ s: ClipShape) -> _GroupModifier<Self> {
    .init(paint: PaintProps(radii: s.radii, clipsChildren: true), content: self)
  }
  /// Скруглить углы поддерева: `.clipShape(.roundedRect(cornerRadius: r))`. См. `clipShape` — физические углы, не
  /// дублируйте радиус в заливке под формой.
  public func cornerRadius(_ r: Float) -> _GroupModifier<Self> { clipShape(.roundedRect(cornerRadius: r)) }

  public func font(_ f: Font) -> _EnvironmentModifier<Self, Font> { environment(\.font, f) }
  public func foregroundColor(_ c: RGBA) -> _EnvironmentModifier<Self, RGBA> { environment(\.foregroundColor, c) }

  /// Сдвиг поддерева (как .offset у SwiftUI); анимируется. Смещение layout не трогает, но обёртка .zstack — как у
  /// opacity/clipped: tight-constraints родителя ребёнку приходят ослабленными, и он встаёт в top-leading угол.
  public func offset(x: Float = 0, y: Float = 0) -> _OffsetModifier<Self> { .init(offset: SIMD2(x, y), content: self) }
}
