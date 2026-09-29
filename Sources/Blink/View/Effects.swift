import Foundation   // Bundle

/// Эффект слоя (решение 2 плана 20, как `.layerEffect` у SwiftUI): поддерево рисуется в свою текстуру (группа плана 12)
/// на рамку ноды, раздутую на `maxSampleOffset` с каждой стороны, и композитится своей фрагментной функцией Metal вместо
/// обычного композита. Функция ищется в библиотеке Blink (встроенные: `blink_dissolve`, `blink_alpha_threshold`), затем
/// в библиотеке приложения (`device.makeDefaultLibrary()`); с `bundle` — только в `default.metallib` этого бандла (как
/// `ShaderLibrary.bundle(_:)` у SwiftUI: `.metal` модуля SwiftPM — `bundle: .module`); нет — обычный композит и одно
/// предупреждение в лог на пару (бандл, имя). Сигнатура:
///
///     fragment float4 f(BlinkLayerVarying in [[stage_in]], texture2d<float> layer [[texture(0)]], constant BlinkLayerEffect& e [[buffer(6)]])
///
/// с объявлениями (имена полей `BlinkLayerVarying` — как у вершинной `quad_vertex` Blink, по ним Metal связывает стадии):
///
///     struct BlinkLayerVarying { float4 position [[position]]; float2 uv; uint iid [[flat]]; };   // layout QuadVarying
///     struct BlinkLayerEffect { float4 parameters; float2 size; float2 inset; float time; };
///
/// `in.uv` — [0, 1] по раздутой рамке, текстура `layer` — ровно она (1:1 с экраном, premultiplied, вне содержимого
/// прозрачна); `e.size` — её размер в points экрана, `e.inset` — от её левого верхнего угла до рамки ноды (запас с
/// точностью до пикселя), `e.parameters` — `parameters` (анимируются), `e.time` — время показа кадра в секундах по
/// модулю часа (сам по себе кадр от времени не перерисовывается). Результат — premultiplied; opacity снаружи уже в
/// содержимом текстуры (композит эффекта её не множит).
/// Нода — обёртка с одним ребёнком (раскладка как у `.zstack`). Цели жестов и accessibility — по рамкам нод, как без
/// эффекта: сдвинутые им пиксели не нажимаются.
/// ponytail: эффект — только на композите слоя: эффект внутри эффекта — два прохода; повёрнутая группа — по bbox образа
/// (эффект видит экранный прямоугольник); содержимое за раздутой рамкой обрезается; форма clip'а предка (`.clipShape`)
/// режет содержимое в текстуре, а не результат эффекта — частицы вылетают за скругление. Апгрейд — второй проход композита.
/// ponytail: поддерево культится по clip'у, раздутому на запас (как размытое — на 3σ): у края clip'а записи accessibility и
/// острова поддерева видят раздутый clip. Апгрейд — отдельный clip рисования в `SnapshotBuilder.visit`.
public struct LayerEffect: Equatable, Sendable {
  public var function: String
  /// Бандл, в чьём `default.metallib` функция (Task 10 плана 21); nil — библиотека Blink, затем главного бандла.
  public var bundle: Bundle?
  public var parameters: SIMD4<Float>
  public var maxSampleOffset: SIMD2<Float>
  /// Тождество при `parameters.x ≤ 0` (встроенное растворение): слой не заводится — обёртка рисуется, как без эффекта.
  /// Иначе каждый пузырь ленты с `.dissolve(progress: 0)` жил бы в своей текстуре.
  var identityAtZero = false
  /// Тень по альфе (`.contentShadow`, Task 10 плана 21): σ размытой копии слоя (шаг размытия плана 12) и её сдвиг,
  /// points ноды. Функции — texture(1) и её карта в buffer 5 (`Sampling`, уже со сдвигом); σ 0 — копия резкая.
  var blur: Float = 0
  var offset: SIMD2<Float> = .zero

  public init(function: String, bundle: Bundle? = nil, parameters: SIMD4<Float> = .zero,
              maxSampleOffset: SIMD2<Float> = .zero) {
    self.function = function; self.bundle = bundle; self.parameters = parameters; self.maxSampleOffset = maxSampleOffset
  }

  /// Растворение «Танос»: содержимое распадается на ячейки ≈ 2.5 pt, у каждой свой порог и направление (вверх-вправо с
  /// разбросом); ячейка, чей порог позади `progress`, улетает (до 80 pt) и гаснет. 0 — как без эффекта (и без слоя), 1 —
  /// прозрачно. `seed` меняет рисунок ячеек. `withAnimation(.linear(duration: 0.8)) { progress = 1 }`.
  public static func dissolve(progress: Float, seed: Float = 0) -> LayerEffect {
    var e = LayerEffect(function: "blink_dissolve", parameters: SIMD4(progress, seed, 0, 0), maxSampleOffset: SIMD2(80, 80))
    e.identityAtZero = true
    return e
  }

  /// Порог альфы (Task 10 плана 21), «липкие» капли: альфа — smoothstep от `t − smoothing` до `t + smoothing`, цвет — без
  /// альфы (un-premultiply). Внутри — размытие: `beads.blur(radius: σ).layerEffect(.alphaThreshold(margin: 3 * σ))`;
  /// `margin` — запас выборки (`maxSampleOffset`), не меньше 3σ размытия внутри: за ним хвост размытия обрезается.
  public static func alphaThreshold(_ t: Float = 0.5, smoothing: Float = 0.04, margin: Float) -> LayerEffect {
    LayerEffect(function: "blink_alpha_threshold", parameters: SIMD4(t, smoothing, 0, 0),
                maxSampleOffset: SIMD2(margin, margin))
  }
}

/// Функция эффекта слоя — имя и бандл (Task 10 плана 21): ключ таблицы `RenderTree.effectFunctions` и кэша pipeline'ов
/// Renderer'а — одно имя в разных бандлах — разные функции.
public struct EffectFunction: Hashable, Sendable {
  public var name: String
  public var bundle: Bundle?
}

/// `.layerEffect` (решение 2 плана 20): нода .effect вокруг content; параметры анимируются (`AnimatableProperty.effect`).
public struct _LayerEffectModifier<Content: View>: PrimitiveView {
  let effect: LayerEffect
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .effect) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setEffect(n, view.effect, animation: created ? nil : r.animation, time: r.time)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Свой шейдер по текстуре поддерева — см. `LayerEffect`: `.layerEffect(.dissolve(progress: p))`.
  public func layerEffect(_ e: LayerEffect) -> _LayerEffectModifier<Self> { .init(effect: e, content: self) }

  /// Тень по альфе содержимого (Task 10 плана 21, п. 20 анализа ленты): поддерево — в слой эффекта, под ним — размытая
  /// (σ = radius, шаг размытия плана 12) альфа слоя цветом color со сдвигом (x, y) — тень у сердца, иконки, текста по их
  /// форме. Цвет анимируется (параметры эффекта). `.shadow` — дешёвая тень по радиусам обёртки, без слоя.
  /// ponytail: слой на каждую тень (текстура + размытие) — для единиц на экране, не для каждой строки List; под поворотом
  /// слой — по bbox образа (как у `layerEffect`), содержимое за рамкой ноды дальше 3σ + |сдвиг| обрезается.
  public func contentShadow(color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.33), radius: Float, x: Float = 0,
                            y: Float = 0) -> _LayerEffectModifier<Self> {
    let r = max(0, radius)
    var e = LayerEffect(function: "blink_content_shadow",
                        parameters: SIMD4(color.r * color.a, color.g * color.a, color.b * color.a, color.a),
                        maxSampleOffset: SIMD2(3 * r + abs(x), 3 * r + abs(y)))
    e.blur = r
    e.offset = SIMD2(x, y)
    return .init(effect: e, content: self)
  }
}

/// Стекло (решение 3 плана 20, как `Glass` у SwiftUI iOS 26 — но своим Metal, работает и на iOS 18): подложка под формой
/// (захват нарисованного раньше, как у `Material`) с малым размытием и насыщенностью; у края — преломление (выборка
/// сдвинута внутрь, сильнее у самого края — линза) и тонкая светлая кромка, ярче сверху-слева; поверх — тон. `.regular` —
/// σ 3 pt, насыщенность 1.3; `.clear` — σ 1 pt, насыщенность 1.1, кромка и тон легче. Тон и кромка — свои у тёмной темы.
/// ponytail: калибровочные ручки (тона, кромка тёмной темы × 0.6) — на глаз, Apple значений не публикует; без «жидкого»
/// слияния соседних стёкол (`GlassEffectContainer`) и без реакции на касание (`interactive`).
public struct Glass: Equatable, Sendable {
  let blur: Float
  let saturation: Float
  /// Яркость кромки; сила преломления у обоих пресетов — 1 (см. `PaintProps.glass`).
  let rim: Float
  let lightTint: RGBA
  let darkTint: RGBA
  /// `.tint(_:)`: поверх тона стекла со своей альфой; nil — нет.
  var custom: RGBA? = nil

  public static let regular = Glass(blur: 3, saturation: 1.3, rim: 1, lightTint: RGBA(r: 1, g: 1, b: 1, a: 0.12),
                                    darkTint: RGBA(r: 0.08, g: 0.08, b: 0.1, a: 0.2))
  public static let clear = Glass(blur: 1, saturation: 1.1, rim: 0.8, lightTint: RGBA(r: 1, g: 1, b: 1, a: 0.05),
                                  darkTint: RGBA(r: 0.08, g: 0.08, b: 0.1, a: 0.1))

  /// Тон c поверх стекла со своей альфой (`.regular.tint(c)`); повторный — заменяет прежний.
  public func tint(_ c: RGBA) -> Glass {
    var g = self
    g.custom = c
    return g
  }

  /// Тон темы с `custom` поверх (straight alpha: «over»).
  func tint(for scheme: ColorScheme) -> RGBA {
    let b = scheme == .dark ? darkTint : lightTint
    guard let c = custom else { return b }
    let a = c.a + b.a * (1 - c.a)
    guard a > 0 else { return .clear }
    let k = b.a * (1 - c.a)
    return RGBA(r: (c.r * c.a + b.r * k) / a, g: (c.g * c.a + b.g * k) / a, b: (c.b * c.a + b.b * k) / a, a: a)
  }

  /// Кромка темы: в тёмной — мягче (на тёмном фоне та же яркость режет глаз).
  func rim(for scheme: ColorScheme) -> Float { scheme == .dark ? rim * 0.6 : rim }
}

/// `.glassEffect` (решение 3 плана 20): обёртка .zstack, как `_MaterialModifier` — подложка-стекло и тон по форме под
/// содержимым, содержимое поверх как есть (формой не режется). Тему и Reduce Transparency читает из окружения в reconcile.
public struct _GlassModifier<Content: View>: PrimitiveView {
  let glass: Glass
  let shape: ClipShape
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let env = r.store.environments[Int(r.env)]
    var paint = PaintProps(fill: view.glass.tint(for: env.colorScheme), radii: view.shape.radii)
    if env.accessibilityReduceTransparency {
      paint.fill.a = 1   // как у материала (решение I1 плана 12): непрозрачный тон, подложки нет
    } else {
      paint.backdropBlur = view.glass.blur
      paint.backdropSaturation = view.glass.saturation
      paint.glass = UInt8(clamping: 1 + Int((view.glass.rim(for: env.colorScheme) * 100).rounded()))
    }
    r.container(Self.self, kind: .zstack, paint: paint, content: view.content)
  }
}

extension View {
  /// Стекло под содержимым по форме (как `.glassEffect(_:in:)` у SwiftUI iOS 26) — см. `Glass`. Форма режет только
  /// стекло: содержимое рисуется как есть (как у `.background(_: Material)`). Reduce Transparency — сплошной тон.
  /// ponytail (как у материала): острова под стеклом не преломляются; внутри группы (`.compositingGroup()`, `.blur`)
  /// и эффекта слоя подложка видит только содержимое группы — внутри идущего эффекта захватывает пустой слой (скачок на
  /// старте эффекта).
  public func glassEffect(_ glass: Glass = .regular, in shape: ClipShape = .capsule) -> _GlassModifier<Self> {
    .init(glass: glass, shape: shape, content: self)
  }
}
