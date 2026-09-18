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
  public internal(set) var clips: ContiguousArray<ClipRect> = [.infinite]
  public internal(set) var opaque: ContiguousArray<Batch> = []
  public internal(set) var transparent: ContiguousArray<Batch> = []
  var opaqueKeys: ContiguousArray<OpaqueKey> = []   // scratch

  struct OpaqueKey { var clip: Int32; var depth: Float; var index: Int32 }

  public init() {}

  public mutating func reset() {
    rects.removeAll(keepingCapacity: true); quads.removeAll(keepingCapacity: true)
    clips.removeAll(keepingCapacity: true)
    opaque.removeAll(keepingCapacity: true); transparent.removeAll(keepingCapacity: true)
    opaqueKeys.removeAll(keepingCapacity: true)
  }
}

public enum BatchBuilder {
  static func isOpaque(_ r: RectInstance) -> Bool {
    r.color0.w >= 1 && (r.gradientAxis == 0 || r.color1.w >= 1)
      && r.borderWidth == 0 && r.blur == 0 && r.radii == .zero
  }

  /// Чистая функция: `out` полностью определяется `list`.
  public static func build(_ list: DisplayList, into out: inout FrameBatches) {
    out.reset()
    out.clips.append(contentsOf: list.clips)
    let n = list.items.count
    let scale = 1 / Float(n + 1)

    // Проход 1: непрозрачные rect в ключи, прозрачное оставляем на проход 2.
    for k in 0..<n {
      let item = list.items[k]
      if item.kind == .rect, isOpaque(list.rects[Int(item.index)]), !list.clips[Int(item.clip)].isEmpty {
        out.opaqueKeys.append(.init(clip: item.clip, depth: Float(n - k) * scale, index: item.index))
      }
    }
    out.opaqueKeys.sort { $0.clip != $1.clip ? $0.clip < $1.clip : $0.depth < $1.depth }
    for key in out.opaqueKeys {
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
        if isOpaque(r) { continue }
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
