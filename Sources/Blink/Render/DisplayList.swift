import simd

/// Плоский список команд одного кадра в painter's order. Value-тип, чистые мутации.
public struct DisplayList: Sendable {
  /// .layer — композит слоя (решение 1 плана 12): квад в `quads`, его slot — индекс слоя в `layers`.
  @frozen public enum Kind: UInt8, Sendable { case rect, quad, layer }
  @frozen public struct Item: Equatable, Sendable {
    public var kind: Kind
    public var index: Int32   // в rects или quads
    public var clip: Int32    // в clips
    /// Слой, в текстуру которого рисуется элемент (решение 1 плана 12); 0 — сам кадр.
    public var layer: Int32 = 0
  }

  /// Слой кадра (решение 1 плана 12): offscreen-текстура на кусок экрана `rect`. Группа (`backdrop == false`) —
  /// содержимое между pushGroup и popGroup: композитится в родительский слой одним квадом с opacity группы (честная
  /// opacity перекрывающихся детей), при blur > 0 — размытой. Подложка — то, что родительский слой нарисовал до её
  /// композита под `rect`, размытое с насыщенностью saturation. Слой 0 — сам кадр.
  @frozen public struct Layer: Equatable, Sendable {
    /// Экран, points, по целым пикселям — текстура ложится 1:1; пустая — слой невидим, его элементы не рисуются.
    public var rect: Rect
    /// σ Гаусса в экранных points; 0 — без размытия.
    public var blur: Float
    /// Насыщенность размытого (подложка); 1 — как есть.
    public var saturation: Float
    /// Слой, куда композитится; −1 у слоя 0.
    public var parent: Int32
    public var backdrop: Bool
    /// Индекс элемента-композита в `items`; −1 у слоя 0.
    public var item: Int32
    /// Эффект слоя (решение 2 плана 20): id функции в `effectFunctions` (0 — обычный композит), её параметры и запас —
    /// от левого верхнего угла `rect` до образа рамки ноды, экранные points. Рамка такого слоя задана заранее
    /// (`pushEffect`), текстура — ровно она: uv функции [0, 1] ложится на неё. У подложки `parameters` — стекло
    /// (решение 3 плана 20): x — сила преломления, y — яркость кромки; нули — материал (`addBackdrop`).
    public var effect: Int32 = 0
    public var parameters: SIMD4<Float> = .zero
    public var inset: SIMD2<Float> = .zero
    /// У эффекта с `blur` > 0 (`.contentShadow`, Task 10 плана 21) размытие — копия рядом со слоем, а не вместо него (его
    /// функции — texture(1)); `offset` — сдвиг копии, экранные points.
    public var offset: SIMD2<Float> = .zero
    public init(rect: Rect, blur: Float, saturation: Float, parent: Int32, backdrop: Bool, item: Int32) {
      self.rect = rect; self.blur = blur; self.saturation = saturation; self.parent = parent
      self.backdrop = backdrop; self.item = item
    }
    public static let frame = Layer(rect: .infinite, blur: 0, saturation: 1, parent: -1, backdrop: false, item: -1)
  }

  /// ponytail: сторона слоя — до 8192 px (лимит текстуры Metal на старых GPU); больше — обрезается справа и снизу.
  /// Апгрейд-путь — тайлы или уменьшенная копия.
  public static let maxLayerPixels = 8192

  public private(set) var rects: ContiguousArray<RectInstance> = []
  public private(set) var quads: ContiguousArray<QuadInstance> = []
  public private(set) var clips: ContiguousArray<Rect> = [.infinite]
  public private(set) var items: ContiguousArray<Item> = []
  private var clipStack: ContiguousArray<Int32> = [0]

  /// Формы clip'ов кадра (решение 1 плана 11): индекс 0 — `.none`; у инстанса — индекс сюда (ставит addRect/addQuad).
  public private(set) var shapes: ContiguousArray<ShapeClip> = [.none]
  /// Текущая форма на каждом уровне стека clip'ов: clip без формы наследует форму родителя.
  private var shapeStack: ContiguousArray<UInt32> = [0]
  public var currentShape: UInt32 { shapeStack[shapeStack.count - 1] }
  /// «Крест» формы (решение 3 плана 11, деривация внутри pushClip — M4 финальной волны): горизонтальная и
  /// вертикальная полосы рамки формы без угловых областей, на экране; параллельно `shapes`. Пустые — форма под
  /// поворотом/масштабом, вложенная или форма подложки: не проверять.
  private var bands: ContiguousArray<(h: Rect, v: Rect)> = [(.zero, .zero)]

  /// Цель кадра на экране (решение C1 финальной волны плана 12): рамки слоёв не выходят за неё дальше, чем на 3σ.
  public var screen: Rect = .infinite

  /// Ближайшая смена кадра анимированных картинок этого кадра (время показа, решение 3 плана 17); ∞ — их нет.
  /// SnapshotSource перестраивает кадр, когда время показа до неё дошло.
  public var nextImageFrame = Double.infinity
  /// Видео этого кадра (id VideoRegistry, решение 4 плана 17; без повторов — слои одного плеера делят id): SnapshotSource
  /// спрашивает их о новом кадре на каждом vsync.
  public internal(set) var videos: ContiguousArray<UInt32> = []
  /// Таблица градиентов snapshot'а (решение 4 плана 19): ссылка, шейдеру — буфером стопов.
  /// `RectInstance.style` — id в ней.
  public internal(set) var gradients: ContiguousArray<GradientStop> = []
  /// Версия таблицы (`RenderTree.gradientsVersion`): по ней Renderer узнаёт ту же таблицу.
  public internal(set) var gradientsVersion: UInt64 = 0
  /// Функции эффектов слоя snapshot'а (решение 2 плана 20): ссылка; `Layer.effect` — id в ней (с 1).
  public internal(set) var effectFunctions: ContiguousArray<EffectFunction> = []
  /// Время показа кадра (`DisplayListBuilder.build(time:)`): функциям эффектов — `BlinkLayerEffect.time`.
  public internal(set) var time: Double = 0

  /// Слои кадра (решение 1 плана 12): 0 — сам кадр.
  public private(set) var layers: ContiguousArray<Layer> = [.frame]
  private var layerStack: ContiguousArray<Int32> = [0]
  public var currentLayer: Int32 { layerStack[layerStack.count - 1] }
  /// Рамка содержимого слоя на экране, параллельно `layers`: объединение образов элементов под clip'ом. Ведётся у групп.
  private var layerBounds: ContiguousArray<Rect> = [.zero]
  /// Clip родительского слоя на момент pushGroup (параллельно `layers`): за ним композит не виден.
  private var layerOuter: ContiguousArray<Rect> = [.infinite]

  /// Сдвиг op-пространства текущего скролла (решение 3): экран = op − translation. Стек — вложенные скроллы.
  public private(set) var translation: SIMD2<Float> = .zero
  private var translations: ContiguousArray<SIMD2<Float>> = []

  /// Экранные преобразования инстансов кадра (решение 4 плана 8): индекс — тот же, что у op'а в snapshot'е; 0 — тождество.
  public private(set) var transforms: ContiguousArray<Affine2D> = [.identity]
  /// Скретч суммарных сдвигов скроллов для loadTransforms.
  private var shifts: ContiguousArray<SIMD2<Float>> = []

  public init() {}

  public var currentClip: Rect { clips[Int(clipStack[clipStack.count - 1])] }

  public mutating func reset() {
    screen = .infinite
    nextImageFrame = .infinity
    videos.removeAll(keepingCapacity: true)
    rects.removeAll(keepingCapacity: true)
    quads.removeAll(keepingCapacity: true)
    items.removeAll(keepingCapacity: true)
    clips.removeAll(keepingCapacity: true); clips.append(.infinite)
    clipStack.removeAll(keepingCapacity: true); clipStack.append(0)
    shapes.removeAll(keepingCapacity: true); shapes.append(.none)
    shapeStack.removeAll(keepingCapacity: true); shapeStack.append(0)
    bands.removeAll(keepingCapacity: true); bands.append((.zero, .zero))
    layers.removeAll(keepingCapacity: true); layers.append(.frame)
    layerStack.removeAll(keepingCapacity: true); layerStack.append(0)
    layerBounds.removeAll(keepingCapacity: true); layerBounds.append(.zero)
    layerOuter.removeAll(keepingCapacity: true); layerOuter.append(.infinite)
    translations.removeAll(keepingCapacity: true); translation = .zero
    transforms.removeAll(keepingCapacity: true); transforms.append(.identity)
  }

  public mutating func addRect(_ r: RectInstance) {
    var r = r
    r.shape = r.transform == 0 && r.blur == 0 ? shape(for: Rect(origin: r.origin, size: r.size)) : currentShape
    items.append(Item(kind: .rect, index: Int32(rects.count), clip: clipStack[clipStack.count - 1], layer: currentLayer))
    rects.append(r)
    // AA-ramp (0.5 px) и тень (3·blur) выходят за рамку — запас max(3·blur, 1) pt.
    if currentLayer != 0 { grow(Rect(origin: r.origin, size: r.size).insetBy(-max(3 * r.blur, 1)), transform: r.transform) }
  }

  public mutating func addQuad(_ q: QuadInstance) {
    var q = q
    q.shape = q.transform == 0 ? shape(for: Rect(origin: q.origin, size: q.size)) : currentShape
    items.append(Item(kind: .quad, index: Int32(quads.count), clip: clipStack[clipStack.count - 1], layer: currentLayer))
    quads.append(q)
    if currentLayer != 0 { grow(Rect(origin: q.origin, size: q.size), transform: q.transform) }
  }

  /// clip c (scissor) и, если есть, форма (решение 1 плана 11): её родитель — текущая форма. «Крест» — derived
  /// изнутри, из самой формы (решение M4 финальной волны плана 11): звать `bands:` больше не нужно.
  public mutating func pushClip(_ c: Rect, shape: ShapeClip? = nil) {
    let r = currentClip.intersection(c)
    if r == currentClip {
      // Тот же scissor, что у родителя (решение M2 финальной волны плана 11): форма (если есть) режет сама SDF'ом —
      // новый индекс clip'а не заводим, иначе повторяющиеся по значению scissor'ы всё равно рвут батч по индексу.
      clipStack.append(clipStack[clipStack.count - 1])
    } else {
      clips.append(r)
      clipStack.append(Int32(clips.count - 1))
    }
    if var s = shape {
      s.parent = currentShape
      bands.append(Self.crossBands(s))
      shapes.append(s)
      shapeStack.append(UInt32(shapes.count - 1))
    } else {
      shapeStack.append(currentShape)
    }
  }

  /// «Крест» формы s (решение 3 плана 11, деривация — M4 финальной волны): полосы рамки без угловых областей —
  /// только когда преобразование формы в экран — чистый сдвиг (инверсия без поворота/масштаба: c0 == (1,0),
  /// c1 == (0,1)) и у формы нет родителя (frame origin = −inverse.t).
  private static func crossBands(_ s: ShapeClip) -> (h: Rect, v: Rect) {
    // ponytail (решение W7 финальной волны плана 11): вложенная форма «креста» не получает вовсе — перф-обрыв под
    // глубоко вложенным clipShape (все инстансы внутри всегда идут через SDF). Апгрейд-путь: пересекать с полосой
    // родителя вместо (.zero, .zero).
    guard s.parent == 0, s.inverse.c0 == SIMD2(1, 0), s.inverse.c1 == SIMD2(0, 1) else { return (.zero, .zero) }
    let origin = -s.inverse.t
    let r = min(s.radii.max(), min(s.size.x, s.size.y) / 2) + 1   // + 1 pt: AA-ramp инстанса не заходит в угол
    return (Rect(x: origin.x, y: origin.y + r, width: s.size.x, height: max(0, s.size.y - 2 * r)),
            Rect(x: origin.x + r, y: origin.y, width: max(0, s.size.x - 2 * r), height: s.size.y))
  }

  /// Форма для инстанса с экранным прямоугольником r (без преобразования и тени): внутри «креста» — 0.
  @inline(__always) private func shape(for r: Rect) -> UInt32 {
    let s = currentShape
    guard s != 0 else { return 0 }
    let b = bands[Int(s)]
    return b.h.contains(r) || b.v.contains(r) ? 0 : s
  }

  public mutating func popClip() {
    precondition(clipStack.count > 1, "popClip without pushClip")
    clipStack.removeLast()
    shapeStack.removeLast()
  }

  /// Группа (решение 1 плана 12): всё до popGroup рисуется в свою текстуру; в текущий слой встаёт элемент-композит
  /// (квад с opacity, форма — текущая). Внутри группы форма начинается заново (край режет композит), scissor — тот же
  /// (за ним группа всё равно не видна), а у размытой — раздутый на 3σ: содержимое за краем попадает в размытие у края.
  /// blur — σ в экранных points.
  public mutating func pushGroup(opacity: Float, blur: Float) {
    let outer = currentClip
    let index = Int32(layers.count)
    var q = QuadInstance(origin: .zero, size: .zero, tint: SIMD4(1, 1, 1, opacity), slot: UInt32(index))
    q.shape = currentShape
    layers.append(Layer(rect: .zero, blur: blur, saturation: 1, parent: currentLayer, backdrop: false,
                        item: Int32(items.count)))
    items.append(Item(kind: .layer, index: Int32(quads.count), clip: clipStack[clipStack.count - 1], layer: currentLayer))
    quads.append(q)
    layerBounds.append(.zero)
    layerOuter.append(outer)
    layerStack.append(index)
    if blur > 0 {
      clips.append(outer.insetBy(-3 * blur))
      clipStack.append(Int32(clips.count - 1))
    } else {
      clipStack.append(clipStack[clipStack.count - 1])
    }
    shapeStack.append(0)
  }

  /// Эффект слоя (решение 2 плана 20): группа, чья рамка задана заранее — `bounds` (экранный образ рамки ноды, раздутой
  /// на запас выборки) по целым пикселям scale, не больше maxLayerPixels по стороне; `frame` — образ самой рамки ноды
  /// (запас `inset` — от угла слоя до него). Композит — квад на всю рамку с opacity 1 и без формы: функция эффекта
  /// ни tint, ни форму не видит — opacity уже в содержимом (snapshot), форма снаружи продолжается внутри и режет
  /// содержимое. Scissor внутри — снаружи, раздутый на запас: частицам нужен источник за краем. blur > 0 — размытая копия
  /// слоя рядом с ним со сдвигом offset (`Layer.offset`, тень по альфе — Task 10 плана 21), экранные points.
  /// Не public: `function` — id в `effectFunctions`, а её снаружи модуля не заполнить (`internal(set)`) — чужой id уронил
  /// бы render thread.
  /// ponytail: слой — вся раздутая рамка, без обрезки clip'ом и экраном (uv функции привязан к рамке): эффект на ноде
  /// больше экрана тратит текстуру на невидимое, а зажим в maxLayerPixels (8192 px) по стороне до обрезки экраном
  /// теряет хвост ноды выше 8192 px / scale. Апгрейд — сообщать функции смещение обрезанного слоя.
  mutating func pushEffect(_ bounds: Rect, frame: Rect, function: Int32, parameters: SIMD4<Float>, scale: Float,
                           blur: Float = 0, offset: SIMD2<Float> = .zero) {
    let outer = currentClip
    let index = Int32(layers.count)
    var r = Self.pixelAligned(bounds, scale: scale)
    r.size = pointwiseMin(r.size, SIMD2(repeating: Float(Self.maxLayerPixels) / scale))
    let inset = frame.origin - r.origin
    var layer = Layer(rect: r, blur: blur, saturation: 1, parent: currentLayer, backdrop: false, item: Int32(items.count))
    layer.effect = function; layer.parameters = parameters; layer.inset = inset; layer.offset = offset
    layers.append(layer)
    items.append(Item(kind: .layer, index: Int32(quads.count), clip: clipStack[clipStack.count - 1], layer: currentLayer))
    quads.append(QuadInstance(origin: r.origin, size: r.size, tint: SIMD4(1, 1, 1, 1), slot: UInt32(index)))
    layerBounds.append(.zero)
    layerOuter.append(outer)
    layerStack.append(index)
    clips.append(outer.insetBy(-inset))
    clipStack.append(Int32(clips.count - 1))
    shapeStack.append(currentShape)
  }

  /// Конец группы: рамка слоя — содержимое с запасом 3σ под размытие внутри clip'а на pushGroup (с тем же запасом:
  /// содержимое за краем нужно размытию у края), по целым пикселям scale, не больше maxLayerPixels по стороне. Квад-композит
  /// встаёт на неё и растит рамку родителя. Пустое содержимое — пустая рамка: BatchBuilder такой слой не рисует. У эффекта
  /// (`pushEffect`) рамка своя, заданная заранее.
  public mutating func popGroup(scale: Float) {
    precondition(layerStack.count > 1, "popGroup without pushGroup")
    let index = Int(layerStack.removeLast())
    clipStack.removeLast()
    shapeStack.removeLast()
    var r = layerBounds[index]
    if layers[index].effect != 0 {
      r = r.isEmpty ? .zero : layers[index].rect
    } else if !r.isEmpty {
      let pad = 3 * layers[index].blur
      // Слои не выходят за экран дальше, чем на 3σ (решение C1 финальной волны плана 12): без этого группы на корне,
      // где layerOuter == .infinite, не ограничены ничем и могут вылезти за maxLayerPixels в неверную сторону.
      r = Self.pixelAligned(r.insetBy(-pad).intersection(layerOuter[index].insetBy(-pad)).intersection(screen.insetBy(-pad)),
                            scale: scale)
      r.size = pointwiseMin(r.size, SIMD2(repeating: Float(Self.maxLayerPixels) / scale))
    }
    layers[index].rect = r
    let q = Int(items[Int(layers[index].item)].index)
    quads[q].origin = r.origin
    quads[q].size = r.size
    if currentLayer != 0, !r.isEmpty { grow(r, transform: 0) }
  }

  /// Подложка (решение 1 плана 12): то, что текущий слой нарисовал до этого места под `box` (экранный прямоугольник
  /// образа ноды), размытое на σ = blur экранных points с насыщенностью saturation. Композит — квад по box с opacity;
  /// shape (форма ноды на экране, если есть) режет его край, её родитель — текущая форма. Захват — рамка box с запасом
  /// 3σ по целым пикселям scale (за краем цели Renderer повторяет крайний пиксель). box вне текущего clip — ничего.
  /// glass — стекло (решение 3 плана 20): сила преломления и яркость кромки у края shape (без формы края нет — материал).
  public mutating func addBackdrop(_ box: Rect, shape: ShapeClip?, blur: Float, saturation: Float, opacity: Float,
                                   scale: Float, glass: SIMD2<Float> = .zero) {
    guard box.intersects(currentClip) else { return }
    let pad = 3 * blur
    // Захват ограничен clip'ом и экраном (решение C1 финальной волны плана 12): без этого высокий ScrollView-контент
    // (rect.height тысячи pt) даёт текстуру захвата на весь рост ноды — Metal аборт по высоте текстуры. Части квада-
    // композита за пределами region лежат за scissor элемента, а сэмплинг подложки всё равно зажат в занятую часть —
    // видимый результат не меняется, меняется только размер захвата.
    var region = Self.pixelAligned(box.insetBy(-pad).intersection(currentClip.insetBy(-pad)).intersection(screen.insetBy(-pad)),
                                   scale: scale)
    region.size = pointwiseMin(region.size, SIMD2(repeating: Float(Self.maxLayerPixels) / scale))
    let index = Int32(layers.count)
    var layer = Layer(rect: region, blur: blur, saturation: saturation, parent: currentLayer, backdrop: true,
                      item: Int32(items.count))
    if shape != nil { layer.parameters = SIMD4(glass.x, glass.y, 0, 0) }
    layers.append(layer)
    layerBounds.append(.zero)
    layerOuter.append(currentClip)
    var q = QuadInstance(origin: box.origin, size: box.size, uv0: (box.origin - region.origin) / region.size,
                         uv1: (box.origin + box.size - region.origin) / region.size, tint: SIMD4(1, 1, 1, opacity),
                         slot: UInt32(index))
    if var s = shape {
      s.parent = currentShape
      shapes.append(s)
      bands.append((.zero, .zero))   // параллельно shapes; «креста» у формы подложки нет
      q.shape = UInt32(shapes.count - 1)
    } else {
      q.shape = currentShape
    }
    items.append(Item(kind: .layer, index: Int32(quads.count), clip: clipStack[clipStack.count - 1], layer: currentLayer))
    quads.append(q)
    if currentLayer != 0 { grow(box, transform: 0) }
  }

  /// Рамка содержимого текущего слоя (решение 1 плана 12) растёт на экранный образ r под текущим clip'ом.
  private mutating func grow(_ r: Rect, transform t: UInt32) {
    let l = Int(currentLayer)
    layerBounds[l] = layerBounds[l].union((t == 0 ? r : transforms[Int(t)].bounds(r)).intersection(currentClip))
  }

  /// r, расширенный до целых пикселей scale: текстура слоя ложится на экран 1:1.
  static func pixelAligned(_ r: Rect, scale: Float) -> Rect {
    let lo = (r.origin * scale).rounded(.down), hi = ((r.origin + r.size) * scale).rounded(.up)
    return Rect(origin: lo / scale, size: (hi - lo) / scale)
  }

  public mutating func pushTranslation(_ d: SIMD2<Float>) {
    translations.append(translation)
    translation += d
  }

  public mutating func popTranslation() {
    precondition(!translations.isEmpty, "popTranslation without pushTranslation")
    translation = translations.removeLast()
  }

  /// Экранные преобразования кадра из snapshot'а под сдвиги скроллов (решение 4 плана 8): см. FrameSnapshot.screenTransforms.
  public mutating func loadTransforms(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>>) {
    s.screenTransforms(deltas: deltas, into: &transforms, shifts: &shifts)
  }

  /// Преобразование для ручной сборки списка (тесты): индекс для `RectInstance/QuadInstance.transform`.
  public mutating func addTransform(_ a: Affine2D) -> UInt32 {
    transforms.append(a)
    return UInt32(transforms.count - 1)
  }
}
