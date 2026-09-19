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

  public init() {}

  public var currentClip: Rect { clips[Int(clipStack[clipStack.count - 1])] }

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

  public mutating func pushClip(_ c: Rect) {
    clips.append(currentClip.intersection(c))
    clipStack.append(Int32(clips.count - 1))
  }

  public mutating func popClip() {
    precondition(clipStack.count > 1, "popClip without pushClip")
    clipStack.removeLast()
  }
}
