import simd

@frozen public struct ClipRect: Hashable, Sendable {
  public var x: Float, y: Float, width: Float, height: Float
  public init(x: Float, y: Float, width: Float, height: Float) {
    self.x = x; self.y = y; self.width = width; self.height = height
  }
  public static let infinite = ClipRect(x: -1e9, y: -1e9, width: 2e9, height: 2e9)
  @inlinable public var isEmpty: Bool { width <= 0 || height <= 0 }
  @inlinable public var maxX: Float { x + width }
  @inlinable public var maxY: Float { y + height }
  @inlinable public func intersection(_ o: ClipRect) -> ClipRect {
    let nx = max(x, o.x), ny = max(y, o.y)
    return ClipRect(x: nx, y: ny, width: max(0, min(maxX, o.maxX) - nx), height: max(0, min(maxY, o.maxY) - ny))
  }
}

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
  public private(set) var clips: ContiguousArray<ClipRect> = [.infinite]
  public private(set) var items: ContiguousArray<Item> = []
  private var clipStack: ContiguousArray<Int32> = [0]

  public init() {}

  public var currentClip: ClipRect { clips[Int(clipStack[clipStack.count - 1])] }

  public mutating func reset() {
    rects.removeAll(keepingCapacity: true)
    quads.removeAll(keepingCapacity: true)
    items.removeAll(keepingCapacity: true)
    clips.removeAll(keepingCapacity: true); clips.append(.infinite)
    clipStack.removeAll(keepingCapacity: true); clipStack.append(0)
  }

  public mutating func addRect(_ r: RectInstance) {
    items.append(Item(kind: .rect, index: Int32(rects.count), clip: clipStack[clipStack.count - 1]))
    rects.append(r)
  }

  public mutating func addQuad(_ q: QuadInstance) {
    items.append(Item(kind: .quad, index: Int32(quads.count), clip: clipStack[clipStack.count - 1]))
    quads.append(q)
  }

  public mutating func pushClip(_ c: ClipRect) {
    clips.append(currentClip.intersection(c))
    clipStack.append(Int32(clips.count - 1))
  }

  public mutating func popClip() {
    precondition(clipStack.count > 1, "popClip without pushClip")
    clipStack.removeLast()
  }
}
