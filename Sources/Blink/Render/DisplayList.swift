import simd

/// Плоский список команд одного кадра в painter's order. Value-тип, чистые мутации.
public struct DisplayList: Sendable {
  @frozen public enum Kind: UInt8, Sendable { case rect, quad }
  @frozen public struct Item: Equatable, Sendable {
    public var kind: Kind
    public var index: Int32   // в rects или quads
    public var clip: Int32    // в clips
  }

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
  /// «Крест» формы (решение 3 плана 11): горизонтальная и вертикальная полосы рамки формы без угловых областей, на
  /// экране; параллельно `shapes`. Пустые — форма под поворотом или вложенная: не проверять.
  private var bands: ContiguousArray<(h: Rect, v: Rect)> = [(.zero, .zero)]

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
    rects.removeAll(keepingCapacity: true)
    quads.removeAll(keepingCapacity: true)
    items.removeAll(keepingCapacity: true)
    clips.removeAll(keepingCapacity: true); clips.append(.infinite)
    clipStack.removeAll(keepingCapacity: true); clipStack.append(0)
    shapes.removeAll(keepingCapacity: true); shapes.append(.none)
    shapeStack.removeAll(keepingCapacity: true); shapeStack.append(0)
    bands.removeAll(keepingCapacity: true); bands.append((.zero, .zero))
    translations.removeAll(keepingCapacity: true); translation = .zero
    transforms.removeAll(keepingCapacity: true); transforms.append(.identity)
  }

  public mutating func addRect(_ r: RectInstance) {
    var r = r
    r.shape = r.transform == 0 && r.blur == 0 ? shape(for: Rect(origin: r.origin, size: r.size)) : currentShape
    items.append(Item(kind: .rect, index: Int32(rects.count), clip: clipStack[clipStack.count - 1]))
    rects.append(r)
  }

  public mutating func addQuad(_ q: QuadInstance) {
    var q = q
    q.shape = q.transform == 0 ? shape(for: Rect(origin: q.origin, size: q.size)) : currentShape
    items.append(Item(kind: .quad, index: Int32(quads.count), clip: clipStack[clipStack.count - 1]))
    quads.append(q)
  }

  /// clip c (scissor) и, если есть, форма (решение 1 плана 11): её родитель — текущая форма. bands — «крест» формы
  /// (решение 3), только у форм без родителя.
  public mutating func pushClip(_ c: Rect, shape: ShapeClip? = nil, bands b: (h: Rect, v: Rect)? = nil) {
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
      bands.append(s.parent == 0 ? (b ?? (.zero, .zero)) : (.zero, .zero))   // у вложенной формы «креста» нет
      shapes.append(s)
      shapeStack.append(UInt32(shapes.count - 1))
    } else {
      shapeStack.append(currentShape)
    }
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
