/// Снимок кадра для render thread: только видимое, абсолютные координаты, painter's order.
/// Value-тип с массивами: передача в другой тред — retain буферов (спек §3).
public struct FrameSnapshot: Sendable {
  @frozen public enum OpKind: UInt8, Sendable { case rect, pushClip, popClip }

  @frozen public struct Op: Equatable, Sendable {
    public var kind: OpKind
    public var node: Int32        // индекс ноды в RenderTree (hit-test, подпроект 5)
    public var paint: Int32       // индекс в `paint` для .rect, иначе -1
    public var opacity: Float     // произведение opacity по пути от корня
    public var frame: Rect        // абсолютный frame; для clip — область scissor
    public init(kind: OpKind, node: Int32, paint: Int32, opacity: Float, frame: Rect) {
      self.kind = kind; self.node = node; self.paint = paint; self.opacity = opacity; self.frame = frame
    }
  }

  public var generation: UInt64 = 0
  public var viewport: SIMD2<Float> = .zero
  public internal(set) var ops: ContiguousArray<Op> = []
  public internal(set) var paint: ContiguousArray<PaintProps> = []

  public init() {}

  public mutating func reset() {
    ops.removeAll(keepingCapacity: true)
    paint.removeAll(keepingCapacity: true)
  }
}

public enum SnapshotBuilder {
  /// Чистая: `out` определяется деревом, root и viewport. Нода перед детьми, дети по nextSibling.
  /// Culling: rect вне текущего clip не попадает; поддерево ноды с clipsChildren и пустым clip пропускается целиком;
  /// эффективная opacity 0 пропускает поддерево. `generation` не трогает — её ставит владелец.
  public static func build(_ tree: RenderTree, root: Int32, viewport: SIMD2<Float>, into out: inout FrameSnapshot) {
    out.reset()
    out.viewport = viewport
    visit(tree, root, origin: .zero, opacity: 1, clip: Rect(origin: .zero, size: viewport), into: &out)
  }

  private static func visit(_ tree: RenderTree, _ i: Int32, origin: SIMD2<Float>, opacity: Float, clip: Rect,
                            into out: inout FrameSnapshot) {
    let n = Int(i)
    let p = tree.paint[n]
    let a = opacity * p.opacity
    if a <= 0 { return }
    let frame = tree.frames[n].offset(by: origin)
    if p.isVisible, frame.intersects(clip) {
      out.ops.append(Op(kind: .rect, node: i, paint: Int32(out.paint.count), opacity: a, frame: frame))
      out.paint.append(p)
    }
    var childClip = clip
    if p.clipsChildren {
      childClip = clip.intersection(frame)
      if childClip.isEmpty { return }
      out.ops.append(Op(kind: .pushClip, node: i, paint: -1, opacity: a, frame: childClip))
    }
    var c = tree.nodes[n].firstChild
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: a, clip: childClip, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    if p.clipsChildren { out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: frame)) }
  }

  private typealias Op = FrameSnapshot.Op
}
