import simd

@frozen public struct Batch: Equatable, Sendable {
  public var kind: DisplayList.Kind
  /// Первый инстанс в rects/quads; у .layer — индекс квада-композита в `FrameBatches.quads` (count всегда 1).
  public var start: Int32
  public var count: Int32
  public var clip: Int32
  public init(kind: DisplayList.Kind, start: Int32, count: Int32, clip: Int32) {
    self.kind = kind; self.start = start; self.count = count; self.clip = clip
  }
}

/// Результат BatchBuilder. Владелец переиспользует один экземпляр между кадрами.
public struct FrameBatches: Sendable {
  /// Проход по цели слоя (решение 2 плана 12): кусок слоя между захватами подложек. load — продолжение слоя после
  /// захвата (цель не очищается); батчи — полуоткрытые диапазоны индексов в `opaque`/`transparent`. capture — слой-подложка,
  /// который захватывается из цели этого слоя прямо перед проходом (её композит — в нём); −1 — нет.
  @frozen public struct Segment: Equatable, Sendable {
    public var layer: Int32
    public var load: Bool
    public var capture: Int32
    public var opaqueStart: Int32 = 0, opaqueEnd: Int32 = 0
    public var transparentStart: Int32 = 0, transparentEnd: Int32 = 0
  }

  /// Шаг кодирования кадра (решение 2 плана 12).
  @frozen public struct Step: Equatable, Sendable {
    @frozen public enum Kind: UInt8, Sendable {
      case draw      // index — сегмент
      case blur      // index — слой-группа: размыть её текстуру после последнего сегмента
      case capture   // index — слой-подложка: захватить из текущей цели родителя и размыть
    }
    public var kind: Kind
    public var index: Int32
  }

  public internal(set) var rects: ContiguousArray<RectInstance> = []
  public internal(set) var quads: ContiguousArray<QuadInstance> = []
  public internal(set) var clips: ContiguousArray<Rect> = []
  public internal(set) var opaque: ContiguousArray<Batch> = []
  public internal(set) var transparent: ContiguousArray<Batch> = []
  public internal(set) var transforms: ContiguousArray<Affine2D> = []
  public internal(set) var shapes: ContiguousArray<ShapeClip> = []
  /// Таблица градиентов кадра (решение 4 плана 19): ссылка на `DisplayList.gradients`; Renderer — буфером стопов.
  public internal(set) var gradients: ContiguousArray<GradientStop> = []
  public internal(set) var gradientsVersion: UInt64 = 0
  /// Функции эффектов слоя и время показа кадра (решение 2 плана 20): из `DisplayList`, Renderer'у.
  public internal(set) var effectFunctions: ContiguousArray<EffectFunction> = []
  public internal(set) var time: Double = 0
  public internal(set) var layers: ContiguousArray<DisplayList.Layer> = []
  /// Живой слой (решение 2 плана 12): непустая рамка, живой родитель, композит не под пустым clip'ом. Слой 0 — всегда.
  public internal(set) var live: ContiguousArray<Bool> = []
  public internal(set) var segments: ContiguousArray<Segment> = []
  public internal(set) var steps: ContiguousArray<Step> = []
  var opaqueKeys: ContiguousArray<OpaqueKey> = []     // scratch
  var opaqueSorted: ContiguousArray<OpaqueKey> = []   // scratch
  var clipStarts: ContiguousArray<Int32> = []         // scratch
  var segmentStarts: ContiguousArray<Int32> = []      // scratch
  var itemSegment: ContiguousArray<Int32> = []        // scratch: сегмент элемента, −1 — не рисуется
  var layerSegment: ContiguousArray<Int32> = []       // scratch: открытый сегмент слоя, −1 — ещё нет
  var transparentKeys: ContiguousArray<Int32> = []    // scratch: элементы прозрачного прохода
  var transparentSorted: ContiguousArray<Int32> = []  // scratch

  struct OpaqueKey { var segment: Int32; var clip: Int32; var depth: Float; var index: Int32 }

  public init() {}

  public mutating func reset() {
    rects.removeAll(keepingCapacity: true); quads.removeAll(keepingCapacity: true)
    clips.removeAll(keepingCapacity: true)
    opaque.removeAll(keepingCapacity: true); transparent.removeAll(keepingCapacity: true)
    transforms.removeAll(keepingCapacity: true)
    shapes.removeAll(keepingCapacity: true)
    layers.removeAll(keepingCapacity: true); live.removeAll(keepingCapacity: true)
    segments.removeAll(keepingCapacity: true); steps.removeAll(keepingCapacity: true)
    opaqueKeys.removeAll(keepingCapacity: true); opaqueSorted.removeAll(keepingCapacity: true)
    clipStarts.removeAll(keepingCapacity: true); segmentStarts.removeAll(keepingCapacity: true)
    itemSegment.removeAll(keepingCapacity: true); layerSegment.removeAll(keepingCapacity: true)
    transparentKeys.removeAll(keepingCapacity: true); transparentSorted.removeAll(keepingCapacity: true)
  }
}

public enum BatchBuilder {
  /// Повёрнутый или скошенный rect — в прозрачный проход: в непрозрачном нет AA (решение 4 плана 8). Осевое
  /// преобразование (масштаб, зеркало: c0.y == 0 && c1.x == 0) остаётся непрозрачным — дробные края без AA там и так
  /// у нетрансформированных rect'ов, а масштаб листа не должен гнать все его непрозрачные rect'ы в overdraw.
  /// transforms — `DisplayList.transforms`.
  /// С формой clip'а — в прозрачный проход: край формы сглажен blending'ом (решение 2 плана 11).
  /// С дугой (trim, решение 2 плана 17) — тоже: непрозрачный шейдер выходит до маски дуги и залил бы весь rect.
  /// С таблицей градиента (решение 4 плана 19, `style` ≥ 256) — тоже: непрозрачность стопов здесь не проверить.
  static func isOpaque(_ r: RectInstance, _ transforms: ContiguousArray<Affine2D>) -> Bool {
    guard r.color0.w >= 1 && (r.style & 7 == 0 || r.color1.w >= 1) && r.style >> 8 == 0
      && r.borderWidth == 0 && r.blur == 0 && r.radii == .zero && r.shape == 0
      && r.trimFrom <= 0 && r.trimTo >= 1 else { return false }
    if r.transform == 0 { return true }
    let a = transforms[Int(r.transform)]
    return a.c0.y == 0 && a.c1.x == 0
  }

  /// Чистая функция: `out` полностью определяется `list`.
  /// Порядок `out.opaque`: сегмент, внутри clip по возрастанию, внутри clip depth по возрастанию (front-to-back).
  /// `out.transparent`: сегмент, внутри — painter's order исходного списка. Сегменты и шаги — решение 2 плана 12.
  public static func build(_ list: DisplayList, into out: inout FrameBatches) {
    out.reset()
    out.clips.append(contentsOf: list.clips)
    out.transforms.append(contentsOf: list.transforms)
    out.shapes.append(contentsOf: list.shapes)
    out.gradients = list.gradients
    out.gradientsVersion = list.gradientsVersion
    out.effectFunctions = list.effectFunctions
    out.time = list.time
    out.layers.append(contentsOf: list.layers)
    let n = list.items.count
    let scale = 1 / Float(n + 1)

    // Живость слоёв: родитель в layers всегда раньше ребёнка — один проход.
    var l = 0
    while l < list.layers.count {
      let layer = list.layers[l]
      out.live.append(l == 0 || (!layer.rect.isEmpty && out.live[Int(layer.parent)]
                                 && !list.clips[Int(list.items[Int(layer.item)].clip)].isEmpty))
      out.layerSegment.append(-1)
      l += 1
    }

    // Сегменты: слой 0 открывается всегда (очистка кадра); композит подложки открывает новый сегмент своего слоя с
    // захватом перед ним, а если слой до неё ничего не рисовал — сначала пустой (очистка цели).
    openSegment(&out, layer: 0, load: false, capture: -1)
    var k = 0
    while k < n {
      let item = list.items[k]
      k += 1
      let layer = Int(item.layer)
      var drawn = out.live[layer] && !list.clips[Int(item.clip)].isEmpty
      if drawn, item.kind == .layer {
        let child = Int(list.quads[Int(item.index)].slot)
        drawn = out.live[child]
        if drawn, list.layers[child].backdrop {
          if out.layerSegment[layer] < 0 { openSegment(&out, layer: Int32(layer), load: false, capture: -1) }
          openSegment(&out, layer: Int32(layer), load: true, capture: Int32(child))
        }
      }
      if drawn, out.layerSegment[layer] < 0 { openSegment(&out, layer: Int32(layer), load: false, capture: -1) }
      out.itemSegment.append(drawn ? out.layerSegment[layer] : -1)
    }

    // Проход 1: непрозрачные rect'ы в ключи. k с конца: depth = (n - k) * scale, ключи ложатся по возрастанию depth.
    k = n - 1
    while k >= 0 {
      let item = list.items[k]
      let s = out.itemSegment[k]
      if s >= 0, item.kind == .rect, isOpaque(list.rects[Int(item.index)], list.transforms) {
        out.opaqueKeys.append(.init(segment: s, clip: item.clip, depth: Float(n - k) * scale, index: item.index))
      }
      k -= 1
    }
    // Две устойчивые сортировки подсчётом (LSD): по clip, потом по сегменту. Swift sort на 20k ключей mallocs scratch
    // каждый кадр — здесь всё в переиспользуемых буферах.
    sortByClip(&out, clipCount: list.clips.count)
    sortBySegment(&out)
    var seg: Int32 = -1
    for key in out.opaqueKeys {
      if key.segment != seg {
        seg = key.segment
        out.segments[Int(seg)].opaqueStart = Int32(out.opaque.count)
      }
      var r = list.rects[Int(key.index)]
      r.depth = key.depth
      appendBatch(&out.opaque, kind: .rect, clip: key.clip, at: Int32(out.rects.count),
                  from: out.segments[Int(seg)].opaqueStart)
      out.rects.append(r)
      out.segments[Int(seg)].opaqueEnd = Int32(out.opaque.count)
    }

    // Проход 2: прозрачное в painter's order, устойчиво по сегментам.
    k = 0
    while k < n {
      let item = list.items[k]
      if out.itemSegment[k] >= 0, !(item.kind == .rect && isOpaque(list.rects[Int(item.index)], list.transforms)) {
        out.transparentKeys.append(Int32(k))
      }
      k += 1
    }
    sortTransparent(&out)
    seg = -1
    for key in out.transparentSorted {
      let item = list.items[Int(key)]
      let s = out.itemSegment[Int(key)]
      if s != seg {
        seg = s
        out.segments[Int(s)].transparentStart = Int32(out.transparent.count)
      }
      let depth = Float(n - Int(key)) * scale
      let from = out.segments[Int(s)].transparentStart
      switch item.kind {
      case .rect:
        var r = list.rects[Int(item.index)]
        r.depth = depth
        appendBatch(&out.transparent, kind: .rect, clip: item.clip, at: Int32(out.rects.count), from: from)
        out.rects.append(r)
      case .quad, .layer:
        var q = list.quads[Int(item.index)]
        q.depth = depth
        appendBatch(&out.transparent, kind: item.kind, clip: item.clip, at: Int32(out.quads.count), from: from)
        out.quads.append(q)
      }
      out.segments[Int(s)].transparentEnd = Int32(out.transparent.count)
    }

    // Шаги: слои по убыванию индекса (ребёнок позже родителя в layers — его текстура готова к композиту), подложки —
    // внутри родителя (захват перед сегментом с их композитом); размытие группы — после её последнего сегмента.
    // ponytail: O(слои × сегменты) — оба счёта малы (десятки); индекс сегментов по слою — когда упрёмся.
    l = list.layers.count - 1
    while l >= 0 {
      if out.live[l], !list.layers[l].backdrop {
        var s = 0
        while s < out.segments.count {
          let segment = out.segments[s]
          if segment.layer == Int32(l) {
            if segment.capture >= 0 { out.steps.append(.init(kind: .capture, index: segment.capture)) }
            out.steps.append(.init(kind: .draw, index: Int32(s)))
          }
          s += 1
        }
        if l > 0, list.layers[l].blur > 0 { out.steps.append(.init(kind: .blur, index: Int32(l))) }
      }
      l -= 1
    }
  }

  static func openSegment(_ out: inout FrameBatches, layer: Int32, load: Bool, capture: Int32) {
    out.layerSegment[Int(layer)] = Int32(out.segments.count)
    out.segments.append(FrameBatches.Segment(layer: layer, load: load, capture: capture))
  }

  /// Устойчивая сортировка подсчётом opaqueKeys → opaqueSorted по clip.
  static func sortByClip(_ out: inout FrameBatches, clipCount: Int) {
    for _ in 0...clipCount { out.clipStarts.append(0) }
    for key in out.opaqueKeys { out.clipStarts[Int(key.clip) + 1] += 1 }
    for i in 1...clipCount { out.clipStarts[i] += out.clipStarts[i - 1] }   // exclusive prefix sum
    for key in out.opaqueKeys { out.opaqueSorted.append(key) }              // размер; значения ниже
    for key in out.opaqueKeys {
      let c = Int(key.clip)
      out.opaqueSorted[Int(out.clipStarts[c])] = key
      out.clipStarts[c] += 1
    }
  }

  /// Устойчивая сортировка подсчётом opaqueSorted → opaqueKeys (тот же размер) по сегменту.
  static func sortBySegment(_ out: inout FrameBatches) {
    let count = out.segments.count   // ≥ 1: сегмент слоя 0 есть всегда
    out.segmentStarts.removeAll(keepingCapacity: true)
    for _ in 0...count { out.segmentStarts.append(0) }
    for key in out.opaqueSorted { out.segmentStarts[Int(key.segment) + 1] += 1 }
    for i in 1...count { out.segmentStarts[i] += out.segmentStarts[i - 1] }
    for key in out.opaqueSorted {
      let s = Int(key.segment)
      out.opaqueKeys[Int(out.segmentStarts[s])] = key
      out.segmentStarts[s] += 1
    }
  }

  /// Устойчивая сортировка подсчётом transparentKeys → transparentSorted по сегменту.
  static func sortTransparent(_ out: inout FrameBatches) {
    let count = out.segments.count
    out.segmentStarts.removeAll(keepingCapacity: true)
    for _ in 0...count { out.segmentStarts.append(0) }
    for key in out.transparentKeys { out.segmentStarts[Int(out.itemSegment[Int(key)]) + 1] += 1 }
    for i in 1...count { out.segmentStarts[i] += out.segmentStarts[i - 1] }
    for key in out.transparentKeys { out.transparentSorted.append(key) }
    for key in out.transparentKeys {
      let s = Int(out.itemSegment[Int(key)])
      out.transparentSorted[Int(out.segmentStarts[s])] = key
      out.segmentStarts[s] += 1
    }
  }

  /// Композит слоя — всегда свой батч (своя текстура); батч не переходит границу сегмента (floor — индекс первого
  /// батча сегмента).
  static func appendBatch(_ batches: inout ContiguousArray<Batch>, kind: DisplayList.Kind, clip: Int32, at start: Int32,
                          from floor: Int32 = 0) {
    if kind != .layer, Int32(batches.count) > floor, let last = batches.last, last.kind == kind, last.clip == clip,
       last.start + last.count == start {
      batches[batches.count - 1].count += 1
    } else {
      batches.append(Batch(kind: kind, start: start, count: 1, clip: clip))
    }
  }
}
