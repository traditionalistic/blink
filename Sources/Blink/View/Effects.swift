/// Эффект слоя (решение 2 плана 20, как `.layerEffect` у SwiftUI): поддерево рисуется в свою текстуру (группа плана 12)
/// на рамку ноды, раздутую на `maxSampleOffset` с каждой стороны, и композитится своей фрагментной функцией Metal вместо
/// обычного композита. Функция ищется в библиотеке Blink (встроенные: `blink_dissolve`), затем в библиотеке приложения
/// (`device.makeDefaultLibrary()`); нет нигде — обычный композит и одно предупреждение в лог на имя. Сигнатура:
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
  public var parameters: SIMD4<Float>
  public var maxSampleOffset: SIMD2<Float>
  /// Тождество при `parameters.x ≤ 0` (встроенное растворение): слой не заводится — обёртка рисуется, как без эффекта.
  /// Иначе каждый пузырь ленты с `.dissolve(progress: 0)` жил бы в своей текстуре.
  var identityAtZero = false

  public init(function: String, parameters: SIMD4<Float> = .zero, maxSampleOffset: SIMD2<Float> = .zero) {
    self.function = function; self.parameters = parameters; self.maxSampleOffset = maxSampleOffset
  }

  /// Растворение «Танос»: содержимое распадается на ячейки ≈ 2.5 pt, у каждой свой порог и направление (вверх-вправо с
  /// разбросом); ячейка, чей порог позади `progress`, улетает (до 80 pt) и гаснет. 0 — как без эффекта (и без слоя), 1 —
  /// прозрачно. `seed` меняет рисунок ячеек. `withAnimation(.linear(duration: 0.8)) { progress = 1 }`.
  public static func dissolve(progress: Float, seed: Float = 0) -> LayerEffect {
    var e = LayerEffect(function: "blink_dissolve", parameters: SIMD4(progress, seed, 0, 0), maxSampleOffset: SIMD2(80, 80))
    e.identityAtZero = true
    return e
  }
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
}
