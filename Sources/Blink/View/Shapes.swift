/// Фигуры-листья (решение 1 плана 17): `Circle`/`Capsule`/`RoundedRectangle` — те же `.rect`-листья, что
/// `Rectangle`, но заливка/обводка приходят модификаторами (`.fill`/`.stroke`), а не конструктором. Общий протокол
/// делит эти два модификатора на три типа без дублирования — сам он не публичный API, три конкретных типа ниже — да.
public protocol ShapeView: PrimitiveView {
  var paint: PaintProps { get set }
}

extension ShapeView {
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.leaf(Self.self, kind: .rect, paint: view.paint) }

  /// Сплошная заливка; радиусы/форму (заданные `init`) не трогает.
  public func fill(_ color: RGBA) -> Self {
    var s = self; s.paint.fill = color; s.paint.fill2 = .clear; s.paint.gradientAxis = 0; return s
  }
  /// Линейный градиент как заливка — те же `fill`/`fill2` + `gradientAxis`, что у `.background(_: LinearGradient)`.
  public func fill(_ gradient: LinearGradient) -> Self {
    var s = self
    s.paint.fill = gradient.colors[0]; s.paint.fill2 = gradient.colors[1]; s.paint.gradientAxis = gradient.axis.rawValue + 1
    return s
  }
  /// Обводка без заливки: прозрачная заливка + `borderColor`/`borderWidth` — рендер и так рисует рамку внутрь от
  /// края (SDF, план 11), отдельного контура не нужно.
  public func stroke(_ color: RGBA, lineWidth: Float = 1) -> Self {
    var s = self
    s.paint.fill = .clear; s.paint.fill2 = .clear; s.paint.gradientAxis = 0
    s.paint.borderColor = color; s.paint.borderWidth = lineWidth
    return s
  }
}

/// Круг диаметром `min(w, h)` по центру ноды, как у SwiftUI (решение 1 плана 17): радиусы — тот же пилюльный трюк,
/// что `ClipShape.capsule` (SDF клэмпит их в половину меньшей стороны рамки), а саму рамку листа snapshot ужимает в
/// центрированный квадрат (`PaintProps.isCircle`, `FrameSnapshot.visit`) — иначе прямоугольная нода (например,
/// 40×60) дала бы капсулу, а не круг. `Capsule` — тот же трюк без квадрата: пилюля на всю рамку.
public struct Circle: ShapeView, Equatable {
  public var paint = PaintProps(radii: ClipShape.capsule.radii, isCircle: true)
  public nonisolated init() {}
}

/// Пилюля: радиус — половина меньшей стороны рамки (`ClipShape.capsule`).
public struct Capsule: ShapeView, Equatable {
  public var paint = PaintProps(radii: ClipShape.capsule.radii)
  public nonisolated init() {}
}

/// Прямоугольник со скруглёнными углами заданного радиуса.
public struct RoundedRectangle: ShapeView, Equatable {
  public var paint: PaintProps
  public nonisolated init(cornerRadius: Float) { paint = PaintProps(radii: SIMD4(repeating: cornerRadius)) }
}

/// Линейный градиент (решение 1 плана 17): ровно 2 цвета по горизонтали/вертикали — всё, что умеет рендер
/// (`PaintProps.fill`/`fill2` + `gradientAxis`, RectInstance в Shaders.metal). Больше цветов, радиальный и угловой —
/// не в этом плане (см. «Отложено» и Task 2 — конический для дуг).
public struct LinearGradient: Equatable, Sendable {
  /// `let`, не `var` (round 1 ревью плана 17): инвариант «ровно 2 цвета» проверяет только `init` — мутация после
  /// конструирования (`g.colors = […]`) тихо обошла бы `precondition`. Нужны другие цвета — новый `LinearGradient`.
  public let colors: [RGBA]
  public let axis: Axis
  /// `colors.count` обязано быть 2 — precondition, а не тихое усечение/растяжение: рендер умеет только 2 стопа.
  public nonisolated init(colors: [RGBA], axis: Axis) {
    precondition(colors.count == 2, "LinearGradient: рендер умеет ровно 2 цвета, получено \(colors.count)")
    self.colors = colors; self.axis = axis
  }
}
