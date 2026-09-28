/// Фигуры-листья (решение 1 плана 17): `Circle`/`Capsule`/`RoundedRectangle` — те же `.rect`-листья, что
/// `Rectangle`, но заливка/обводка приходят модификаторами (`.fill`/`.stroke`), а не конструктором. Общий протокол
/// делит эти два модификатора на три типа без дублирования — сам он не публичный API, три конкретных типа ниже — да.
public protocol ShapeView: PrimitiveView, _ShapedShadow where _Shadowed == Self {
  var paint: PaintProps { get set }
  /// Многоцветный или радиальный градиент до интернирования (решение 4 плана 19): Reconciler кладёт его в таблицу
  /// дерева и пишет id в `paint.gradient`. nil — нет (два цвета — в самом paint).
  var _gradient: _GradientEntry? { get set }
}

extension ShapeView {
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let paint = r.withGradient(view.paint, view._gradient)
    r.leaf(Self.self, kind: .rect, paint: paint)
  }

  /// Сплошная заливка; радиусы/форму (заданные `init`) не трогает. После обводки (`.stroke(b).fill(a)`) заменяет
  /// краску целиком: обводка снимается (рамка и `centeredStroke` сбрасываются), остаётся заливка. Обратный порядок
  /// (`.fill(a).stroke(b)`) — заливка и обводка вместе, см. `stroke` (решение F6 финального ревью).
  public func fill(_ color: RGBA) -> Self {
    var s = self.unstroked
    s.paint.fill = color; s.paint.fill2 = .clear; s.paint.gradientAxis = 0
    s.paint.gradientFlags &= ~PaintProps.GradientFlag.scene; s._gradient = nil
    return s
  }
  /// Линейный градиент как заливка — те же поля, что у `.background(_: LinearGradient)`. Порядок с обводкой — как у
  /// `fill(_: RGBA)`.
  public func fill(_ gradient: LinearGradient) -> Self {
    var s = self.unstroked; s._gradient = gradient.paint(&s.paint); return s
  }
  /// Радиальный градиент как заливка (решение 4 плана 19): центр — в долях рамки фигуры.
  public func fill(_ gradient: RadialGradient) -> Self {
    var s = self.unstroked; s._gradient = gradient.paint(&s.paint); return s
  }
  private var unstroked: Self {
    var s = self; s.paint.borderColor = .clear; s.paint.borderWidth = 0; s.paint.centeredStroke = false
    s.paint.gradientFlags &= ~PaintProps.GradientFlag.roundCap
    return s
  }
  /// Обводка по центру контура, как у SwiftUI (решение M6 ревью Task 2 плана 17): половина линии — снаружи рамки
  /// ноды. `borderColor`/`borderWidth` + `centeredStroke`: snapshot раздувает paint-frame и радиусы на `lineWidth/2`,
  /// рамка рисуется внутрь от раздутого края (SDF, план 11). Hit-test — по рамке ноды.
  /// После заливки (`.fill(a).stroke(b)`, как у SwiftUI iOS 17) заливка остаётся под обводкой — один инстанс рисует
  /// обе. Без заливки фигура прозрачна внутри. Угловой градиент обводки и градиент заливки делят `fill2`/`gradientAxis`
  /// и таблицу: побеждает градиент обводки, заливка — первым цветом своего градиента (решение F6 финального ревью).
  public func stroke(_ color: RGBA, lineWidth: Float = 1) -> Self {
    stroked(color, nil, StrokeStyle(lineWidth: lineWidth), centered: true)
  }
  /// С концами линии (решение 4 плана 19): круглые видны у дуги (`Circle().trim`).
  public func stroke(_ color: RGBA, style: StrokeStyle) -> Self { stroked(color, nil, style, centered: true) }
  /// Обводка внутрь от контура, как `strokeBorder` у SwiftUI: линия целиком в рамке ноды.
  public func strokeBorder(_ color: RGBA, lineWidth: Float = 1) -> Self {
    stroked(color, nil, StrokeStyle(lineWidth: lineWidth), centered: false)
  }
  public func strokeBorder(_ color: RGBA, style: StrokeStyle) -> Self { stroked(color, nil, style, centered: false) }
  /// Обводка угловым градиентом по центру контура (решение 2 плана 17, кольца сторис): `gradientAxis == 3` красит
  /// рамку от `borderColor` (3 часа, как у SwiftUI) к `fill2` по часовой. Второй цвет — в `fill2`, а не в новом поле:
  /// `fill2` уже «конец градиента, если gradientAxis != 0», анимируется, и RectInstance (112 байт) несёт его в
  /// `color1`; заливка (`fill` → `color0`) остаётся прозрачной — `hasFill`/непрозрачный проход BatchBuilder'а не
  /// меняются. Больше двух цветов (решение 4 плана 19) — стопы в таблице дерева, не анимируются.
  public func stroke(_ gradient: AngularGradient, lineWidth: Float = 1) -> Self {
    stroked(.clear, gradient, StrokeStyle(lineWidth: lineWidth), centered: true)
  }
  public func stroke(_ gradient: AngularGradient, style: StrokeStyle) -> Self {
    stroked(.clear, gradient, style, centered: true)
  }
  /// Угловой градиент внутрь от контура (`strokeBorder`).
  public func strokeBorder(_ gradient: AngularGradient, lineWidth: Float = 1) -> Self {
    stroked(.clear, gradient, StrokeStyle(lineWidth: lineWidth), centered: false)
  }
  public func strokeBorder(_ gradient: AngularGradient, style: StrokeStyle) -> Self {
    stroked(.clear, gradient, style, centered: false)
  }
  private func stroked(_ color: RGBA, _ angular: AngularGradient?, _ style: StrokeStyle, centered: Bool) -> Self {
    var s = self
    if let angular {                                // угловая обводка: первый цвет — в borderColor, конец — в fill2
      s._gradient = angular.gradient.paint(&s.paint, axis: 3, border: true)
    } else {
      s.paint.borderColor = color
      if s.paint.gradientAxis == 3 {                // сплошная обводка поверх угловой — угловой больше нет
        s.paint.fill2 = .clear; s.paint.gradientAxis = 0; s._gradient = nil
      }
    }
    s.paint.borderWidth = style.lineWidth; s.paint.centeredStroke = centered
    if style.lineCap == .round {
      s.paint.gradientFlags |= PaintProps.GradientFlag.roundCap
    } else {
      s.paint.gradientFlags &= ~PaintProps.GradientFlag.roundCap
    }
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
  public var _gradient: _GradientEntry?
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
  public var _gradient: _GradientEntry?
  public nonisolated init() {}
}

/// Прямоугольник со скруглёнными углами заданного радиуса.
public struct RoundedRectangle: ShapeView, Equatable {
  public var paint: PaintProps
  public var _gradient: _GradientEntry?
  public nonisolated init(cornerRadius: Float) { paint = PaintProps(radii: SIMD4(repeating: cornerRadius)) }
}

/// Стопы градиента (решение 4 плана 19), как `Gradient` у SwiftUI: цвета на долях [0, 1] по неубыванию. До первого
/// стопа и после последнего — их цвета, между соседними — линейно (premultiplied, без тёмной середины к прозрачному).
/// Больше двух цветов или стопы не на концах — запись таблицы дерева: каждый различный градиент живёт, пока живо дерево;
/// не для стопов/радиусов, меняющихся на каждом кадре (shimmer, `@State`-доля) — для этого двухцветный градиент
/// (анимируется, в таблицу не идёт; решение I1 финальной волны плана 19).
public struct Gradient: Hashable, Sendable {
  public struct Stop: Hashable, Sendable {
    public var color: RGBA
    public var location: Float
    public nonisolated init(color: RGBA, location: Float) { self.color = color; self.location = location }
  }
  public let stops: [Stop]
  /// Равномерно: i-й из n цветов — на доле i / (n − 1).
  public nonisolated init(colors: [RGBA]) {
    precondition(!colors.isEmpty, "Gradient: нет цветов")
    let last = Float(max(colors.count - 1, 1))
    stops = colors.indices.map { Stop(color: colors[$0], location: Float($0) / last) }
  }
  /// Доли — в [0, 1] и не убывают: precondition, а не тихая сортировка.
  public nonisolated init(stops: [Stop]) {
    precondition(!stops.isEmpty, "Gradient: нет стопов")
    precondition(stops.indices.allSatisfy { k in
      0 <= stops[k].location && stops[k].location <= 1 && (k == 0 || stops[k - 1].location <= stops[k].location)
    }, "Gradient: доли стопов — в [0, 1] и по неубыванию")
    self.stops = stops
  }

  /// Два цвета на концах [0, 1] — прежний быстрый путь (`fill`/`fill2`, анимируются), без таблицы.
  var isTwoColor: Bool { stops.count == 2 && stops[0].location == 0 && stops[1].location == 1 }

  /// Градиент в paint (решение 4 плана 19): вид `axis`; первый цвет — в fill (у углового обводки — `border`: в
  /// borderColor), последний — в fill2; флаг сцены. Два цвета на концах — всё, nil. Иначе — запись таблицы для
  /// Reconciler'а (`RenderTree.internGradient`): стопы заменят пару цветов в шейдере, fill/fill2 — лишь её концы.
  func paint(_ p: inout PaintProps, axis: UInt8, border: Bool = false, scene: Bool = false,
             radial: SIMD4<Float>? = nil) -> _GradientEntry? {
    if border { p.borderColor = stops[0].color } else { p.fill = stops[0].color }
    p.fill2 = stops[stops.count - 1].color
    p.gradientAxis = axis
    let flag = PaintProps.GradientFlag.scene
    p.gradientFlags = scene ? p.gradientFlags | flag : p.gradientFlags & ~flag
    return radial == nil && isTwoColor ? nil : _GradientEntry(stops: stops, radial: radial ?? .zero)
  }
}

/// Градиент таблицы дерева до интернирования (решение 4 плана 19): стопы и параметры радиального — центр в долях рамки,
/// начальный и конечный радиусы в points (у линейного и углового — 0). Ключ `RenderTree.internGradient`: одинаковые
/// записи — один id. Публичный только потому, что его несут публичные `ShapeView`.
public struct _GradientEntry: Hashable, Sendable {
  let stops: [Gradient.Stop]
  let radial: SIMD4<Float>
}

/// Пространство линейного градиента (решение 4 плана 19): рамка ноды или вся сцена — у пузырей чата один градиент на
/// экран, цвет пузыря — по его месту на экране. ponytail: окно градиента сцены — вся сцена (viewport), не скролл и не
/// safe area; апгрейд — рамка окна в заголовке таблицы.
public enum GradientSpace: Sendable { case local, scene }

/// Концы линии (решение 4 плана 19), как `CGLineCap`: видны только у дуги (`Circle().trim`); `.square` не заведён.
public enum LineCap: Sendable { case butt, round }

/// Стиль обводки (решение 4 плана 19), как `StrokeStyle` у SwiftUI: толщина и концы.
public struct StrokeStyle: Equatable, Sendable {
  public var lineWidth: Float
  public var lineCap: LineCap
  public nonisolated init(lineWidth: Float = 1, lineCap: LineCap = .butt) {
    self.lineWidth = lineWidth; self.lineCap = lineCap
  }
}

/// Линейный градиент по горизонтали или вертикали (решения 1 плана 17, 4 плана 19): по рамке ноды или по сцене
/// (`space`). Два цвета на концах — `PaintProps.fill`/`fill2` + `gradientAxis` (анимируются); больше или стопы не на
/// концах — таблица дерева (не анимируются, встают сразу; каждый различный живёт, пока живо дерево — не для стопов,
/// меняющихся на каждом кадре: для этого двухцветный, см. `Gradient`).
public struct LinearGradient: Equatable, Sendable {
  /// `let`, не `var` (round 1 ревью плана 17): инвариант стопов проверяет только `init`.
  public let gradient: Gradient
  public let axis: Axis
  public let space: GradientSpace
  public var colors: [RGBA] { gradient.stops.map(\.color) }
  /// Не меньше двух цветов, равномерно.
  public nonisolated init(colors: [RGBA], axis: Axis, space: GradientSpace = .local) {
    precondition(colors.count >= 2, "LinearGradient: нужно хотя бы 2 цвета, получено \(colors.count)")
    self.init(stops: Gradient(colors: colors).stops, axis: axis, space: space)
  }
  public nonisolated init(stops: [Gradient.Stop], axis: Axis, space: GradientSpace = .local) {
    gradient = Gradient(stops: stops); self.axis = axis; self.space = space
  }
  func paint(_ p: inout PaintProps) -> _GradientEntry? {
    gradient.paint(&p, axis: axis.rawValue + 1, scene: space == .scene)
  }
}

/// Угловой (конический) градиент (решения 2 плана 17, 4 плана 19): первый стоп на 3 часах (+x), по часовой — как у
/// SwiftUI, привязан к форме, а не к `trim`. Только для обводки (`.stroke(_: AngularGradient, …)`). Шов (последний →
/// первый) — на 3 часах. Два цвета — fill2 (анимируется), больше — таблица.
public struct AngularGradient: Equatable, Sendable {
  public let gradient: Gradient
  public var colors: [RGBA] { gradient.stops.map(\.color) }
  public nonisolated init(colors: [RGBA]) { gradient = Gradient(colors: colors) }
  public nonisolated init(stops: [Gradient.Stop]) { gradient = Gradient(stops: stops) }
}

/// Радиальный градиент (решение 4 плана 19), как у SwiftUI: доля t = (расстояние от центра − startRadius) /
/// (endRadius − startRadius), зажатая в [0, 1]; центр — в долях рамки, радиусы — в points. Всегда таблица (не
/// анимируется): каждый различный живёт, пока живо дерево — не для центра/радиусов/стопов, меняющихся на каждом кадре
/// (пульс — `.scaleEffect` над постоянным градиентом; см. `Gradient`). Заливка фигуры и `.background`.
public struct RadialGradient: Equatable, Sendable {
  public let gradient: Gradient
  public let center: UnitPoint
  public let startRadius: Float
  public let endRadius: Float
  public nonisolated init(colors: [RGBA], center: UnitPoint = .center, startRadius: Float = 0, endRadius: Float) {
    self.init(stops: Gradient(colors: colors).stops, center: center, startRadius: startRadius, endRadius: endRadius)
  }
  public nonisolated init(stops: [Gradient.Stop], center: UnitPoint = .center, startRadius: Float = 0, endRadius: Float) {
    gradient = Gradient(stops: stops); self.center = center; self.startRadius = startRadius; self.endRadius = endRadius
  }
  func paint(_ p: inout PaintProps) -> _GradientEntry? {
    gradient.paint(&p, axis: 4, radial: SIMD4(center.x, center.y, startRadius, endRadius))
  }
}
