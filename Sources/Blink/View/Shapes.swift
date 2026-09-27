/// Фигуры-листья (решение 1 плана 17): `Circle`/`Capsule`/`RoundedRectangle` — те же `.rect`-листья, что
/// `Rectangle`, но заливка/обводка приходят модификаторами (`.fill`/`.stroke`), а не конструктором. Общий протокол
/// делит эти два модификатора на три типа без дублирования — сам он не публичный API, три конкретных типа ниже — да.
public protocol ShapeView: PrimitiveView, _ShapedShadow where _Shadowed == Self {
  var paint: PaintProps { get set }
}

extension ShapeView {
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.leaf(Self.self, kind: .rect, paint: view.paint) }

  /// Сплошная заливка; радиусы/форму (заданные `init`) не трогает. После обводки (`.stroke(b).fill(a)`) заменяет
  /// краску целиком: обводка снимается (рамка и `centeredStroke` сбрасываются), остаётся заливка. Обратный порядок
  /// (`.fill(a).stroke(b)`) — заливка и обводка вместе, см. `stroke` (решение F6 финального ревью).
  public func fill(_ color: RGBA) -> Self {
    var s = self.unstroked; s.paint.fill = color; s.paint.fill2 = .clear; s.paint.gradientAxis = 0; return s
  }
  /// Линейный градиент как заливка — те же `fill`/`fill2` + `gradientAxis`, что у `.background(_: LinearGradient)`.
  /// Порядок с обводкой — как у `fill(_: RGBA)`.
  public func fill(_ gradient: LinearGradient) -> Self {
    var s = self.unstroked
    s.paint.fill = gradient.colors[0]; s.paint.fill2 = gradient.colors[1]; s.paint.gradientAxis = gradient.axis.rawValue + 1
    return s
  }
  private var unstroked: Self {
    var s = self; s.paint.borderColor = .clear; s.paint.borderWidth = 0; s.paint.centeredStroke = false; return s
  }
  /// Обводка по центру контура, как у SwiftUI (решение M6 ревью Task 2 плана 17): половина линии — снаружи рамки
  /// ноды. `borderColor`/`borderWidth` + `centeredStroke`: snapshot раздувает paint-frame и радиусы на `lineWidth/2`,
  /// рамка рисуется внутрь от раздутого края (SDF, план 11). Hit-test — по рамке ноды.
  /// После заливки (`.fill(a).stroke(b)`, как у SwiftUI iOS 17) заливка остаётся под обводкой — один инстанс рисует
  /// обе. Без заливки фигура прозрачна внутри. Угловой градиент обводки и линейный заливки делят `fill2`/`gradientAxis`:
  /// побеждает градиент обводки, заливка — первым цветом своего градиента (решение F6 финального ревью).
  public func stroke(_ color: RGBA, lineWidth: Float = 1) -> Self { stroked(color, .clear, axis: 0, lineWidth, centered: true) }
  /// Обводка внутрь от контура, как `strokeBorder` у SwiftUI: линия целиком в рамке ноды.
  public func strokeBorder(_ color: RGBA, lineWidth: Float = 1) -> Self {
    stroked(color, .clear, axis: 0, lineWidth, centered: false)
  }
  /// Обводка угловым градиентом по центру контура (решение 2 плана 17, кольца сторис): `gradientAxis == 3` красит
  /// рамку от `borderColor` (3 часа, как у SwiftUI) к `fill2` по часовой. Второй цвет — в `fill2`, а не в новом поле:
  /// `fill2` уже «конец градиента, если gradientAxis != 0», анимируется, и RectInstance (112 байт) несёт его в
  /// `color1`; заливка (`fill` → `color0`) остаётся прозрачной — `hasFill`/непрозрачный проход BatchBuilder'а не
  /// меняются.
  public func stroke(_ gradient: AngularGradient, lineWidth: Float = 1) -> Self {
    stroked(gradient.colors[0], gradient.colors[1], axis: 3, lineWidth, centered: true)
  }
  /// Угловой градиент внутрь от контура (`strokeBorder`).
  public func strokeBorder(_ gradient: AngularGradient, lineWidth: Float = 1) -> Self {
    stroked(gradient.colors[0], gradient.colors[1], axis: 3, lineWidth, centered: false)
  }
  private func stroked(_ color: RGBA, _ end: RGBA, axis: UInt8, _ lineWidth: Float, centered: Bool) -> Self {
    var s = self
    if axis == 3 {                                  // угловая обводка: её конец — в fill2
      s.paint.fill2 = end; s.paint.gradientAxis = 3
    } else if s.paint.gradientAxis == 3 {           // сплошная обводка поверх угловой — угловой больше нет
      s.paint.fill2 = .clear; s.paint.gradientAxis = 0
    }
    s.paint.borderColor = color; s.paint.borderWidth = lineWidth; s.paint.centeredStroke = centered
    return s
  }
  /// Тень по форме самой фигуры (Task 2 плана 17): поля тени — в paint листа, и DisplayListBuilder рисует её тем же
  /// op'ом, что заливку: с её радиусами и рамкой (у `Circle` — квадрат по центру). Обобщённая `View.shadow` дала бы
  /// прямоугольную обёртку вокруг ноды. `.frame`/`.padding` между фигурой и `.shadow` передают тень сюда же
  /// (`_ShapedShadow`, решение F3 финального ревью): `Circle().fill(c).frame(width: 40, height: 40).shadow(…)` — круглая.
  public func shadow(color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.33), radius: Float, x: Float = 0, y: Float = 0) -> Self {
    var s = self
    s.paint.shadowColor = color; s.paint.shadowBlur = radius; s.paint.shadowOffset = SIMD2(x, y)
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
  /// Дуга (решение 2 плана 17, кольца прогресса): доли окружности по часовой от 3 часов (+x), как у SwiftUI; кольцо
  /// от 12 часов — `.rotationEffect(.degrees(-90))`. Для обводки: заливка дугой — сектор (ponytail). `to`
  /// анимируется.
  public func trim(from: Float = 0, to: Float = 1) -> Self {
    var s = self; s.paint.trimFrom = from; s.paint.trimTo = to; return s
  }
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
/// (`PaintProps.fill`/`fill2` + `gradientAxis`, RectInstance в Shaders.metal). Больше цветов и радиальный — не в этом
/// плане (см. «Отложено»); угловой — `AngularGradient` ниже.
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

/// Угловой (конический) градиент (решение 2 плана 17): `colors[0]` на 3 часах (+x), к `colors[1]` по часовой — как у
/// SwiftUI, привязан к форме, а не к `trim`. Только для обводки (`.stroke(_: AngularGradient, lineWidth:)`) и только
/// 2 цвета — как у `LinearGradient`. Шов (colors[1] → colors[0]) — на 3 часах.
public struct AngularGradient: Equatable, Sendable {
  public let colors: [RGBA]
  public nonisolated init(colors: [RGBA]) {
    precondition(colors.count == 2, "AngularGradient: рендер умеет ровно 2 цвета, получено \(colors.count)")
    self.colors = colors
  }
}
