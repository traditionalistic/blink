import simd

@frozen public struct Batch: Equatable, Sendable {
  public var kind: DisplayList.Kind
  public var start: Int32
  public var count: Int32
  public var clip: Int32
  public init(kind: DisplayList.Kind, start: Int32, count: Int32, clip: Int32) {
    self.kind = kind; self.start = start; self.count = count; self.clip = clip
  }
}

/// Результат BatchBuilder. Владелец переиспользует один экземпляр между кадрами.
public struct FrameBatches: Sendable {
  public internal(set) var rects: ContiguousArray<RectInstance> = []
  public internal(set) var quads: ContiguousArray<QuadInstance> = []
  public internal(set) var clips: ContiguousArray<Rect> = []
  public internal(set) var opaque: ContiguousArray<Batch> = []
  public internal(set) var transparent: ContiguousArray<Batch> = []
  public internal(set) var transforms: ContiguousArray<Affine2D> = []
  public internal(set) var shapes: ContiguousArray<ShapeClip> = []
  var opaqueKeys: ContiguousArray<OpaqueKey> = []     // scratch
  var opaqueSorted: ContiguousArray<OpaqueKey> = []   // scratch
  var clipStarts: ContiguousArray<Int32> = []         // scratch

  struct OpaqueKey { var clip: Int32; var depth: Float; var index: Int32 }

  public init() {}

  public mutating func reset() {
    rects.removeAll(keepingCapacity: true); quads.removeAll(keepingCapacity: true)
    clips.removeAll(keepingCapacity: true)
    opaque.removeAll(keepingCapacity: true); transparent.removeAll(keepingCapacity: true)
    transforms.removeAll(keepingCapacity: true)
    shapes.removeAll(keepingCapacity: true)
    opaqueKeys.removeAll(keepingCapacity: true); opaqueSorted.removeAll(keepingCapacity: true)
    clipStarts.removeAll(keepingCapacity: true)
  }
}

public enum BatchBuilder {
  /// Повёрнутый или скошенный rect — в прозрачный проход: в непрозрачном нет AA (решение 4 плана 8). Осевое
  /// преобразование (масштаб, зеркало: c0.y == 0 && c1.x == 0) остаётся непрозрачным — дробные края без AA там и так
  /// у нетрансформированных rect'ов, а масштаб листа не должен гнать все его непрозрачные rect'ы в overdraw.
  /// transforms — `DisplayList.transforms`.
  /// С формой clip'а — в прозрачный проход: край формы сглажен blending'ом (решение 2 плана 11).
  static func isOpaque(_ r: RectInstance, _ transforms: ContiguousArray<Affine2D>) -> Bool {
    guard r.color0.w >= 1 && (r.gradientAxis == 0 || r.color1.w >= 1)
      && r.borderWidth == 0 && r.blur == 0 && r.radii == .zero && r.shape == 0 else { return false }
    if r.transform == 0 { return true }
    let a = transforms[Int(r.transform)]
    return a.c0.y == 0 && a.c1.x == 0
  }

  /// Чистая функция: `out` полностью определяется `list`.
  /// Порядок `out.opaque`: clip по возрастанию, внутри clip depth по возрастанию (front-to-back).
  /// `out.transparent` — painter's order исходного списка.
  public static func build(_ list: DisplayList, into out: inout FrameBatches) {
    out.reset()
    out.clips.append(contentsOf: list.clips)
    out.transforms.append(contentsOf: list.transforms)
    out.shapes.append(contentsOf: list.shapes)
    let n = list.items.count
    let scale = 1 / Float(n + 1)

    // Проход 1: непрозрачные rect в ключи, прозрачное оставляем на проход 2.
    // k с конца: depth = (n - k) * scale, значит ключи ложатся по возрастанию depth (передние первыми).
    for k in stride(from: n - 1, through: 0, by: -1) {
      let item = list.items[k]
      if item.kind == .rect, isOpaque(list.rects[Int(item.index)], list.transforms), !list.clips[Int(item.clip)].isEmpty {
        out.opaqueKeys.append(.init(clip: item.clip, depth: Float(n - k) * scale, index: item.index))
      }
    }
    // Counting sort по clip: устойчива, значит внутри clip остаётся возрастание depth из прохода 1.
    // Swift sort на 20k ключей mallocs scratch каждый кадр — здесь всё в переиспользуемых буферах.
    let clipCount = list.clips.count
    for _ in 0...clipCount { out.clipStarts.append(0) }
    for key in out.opaqueKeys { out.clipStarts[Int(key.clip) + 1] += 1 }
    for i in 1...clipCount { out.clipStarts[i] += out.clipStarts[i - 1] }   // exclusive prefix sum
    for key in out.opaqueKeys { out.opaqueSorted.append(key) }              // размер; значения ниже
    for key in out.opaqueKeys {
      let c = Int(key.clip)
      out.opaqueSorted[Int(out.clipStarts[c])] = key
      out.clipStarts[c] += 1
    }

    for key in out.opaqueSorted {
      var r = list.rects[Int(key.index)]
      r.depth = key.depth
      appendBatch(&out.opaque, kind: .rect, clip: key.clip, at: Int32(out.rects.count))
      out.rects.append(r)
    }

    // Проход 2: прозрачное в painter's order.
    for k in 0..<n {
      let item = list.items[k]
      if list.clips[Int(item.clip)].isEmpty { continue }
      let depth = Float(n - k) * scale
      switch item.kind {
      case .rect:
        var r = list.rects[Int(item.index)]
        if isOpaque(r, list.transforms) { continue }
        r.depth = depth
        appendBatch(&out.transparent, kind: .rect, clip: item.clip, at: Int32(out.rects.count))
        out.rects.append(r)
      case .quad:
        var q = list.quads[Int(item.index)]
        q.depth = depth
        appendBatch(&out.transparent, kind: .quad, clip: item.clip, at: Int32(out.quads.count))
        out.quads.append(q)
      }
    }
  }

  static func appendBatch(_ batches: inout ContiguousArray<Batch>, kind: DisplayList.Kind, clip: Int32, at start: Int32) {
    if let last = batches.last, last.kind == kind, last.clip == clip, last.start + last.count == start {
      batches[batches.count - 1].count += 1
    } else {
      batches.append(Batch(kind: kind, start: start, count: 1, clip: clip))
    }
  }
}
