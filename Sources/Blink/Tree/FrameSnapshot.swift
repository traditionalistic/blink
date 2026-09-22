/// Снимок кадра для render thread: только видимое, абсолютные координаты, painter's order.
/// Value-тип с массивами: передача в другой тред — retain буферов (спек §3).
public struct FrameSnapshot: Sendable {
  @frozen public enum OpKind: UInt8, Sendable { case rect, pushClip, popClip, text, image }

  /// Текстовый op: шейпинг (разделяемый класс) и цвет. Глифы в квады превращает render thread (DisplayListBuilder).
  public struct TextRun: Sendable {
    public var shaped: ShapedText
    public var color: RGBA
    public init(shaped: ShapedText, color: RGBA) { self.shaped = shaped; self.color = color }
  }

  @frozen public struct Op: Equatable, Sendable {
    public var kind: OpKind
    /// Переиспользуемый слот ноды в RenderTree, а не стабильный id: removeSubtree кладёт индекс во freeList,
    /// и следующий makeNode отдаёт его другой ноде. Разыменовывать только на UIActor и только против того
    /// поколения дерева, из которого снят snapshot; вне UIActor (hit-test подпроекта 5) — непрозрачный токен.
    public var node: Int32
    /// .rect: индекс в paint; .text: индекс в texts; .image: payload ноды (ImageID | fit); иначе -1
    public var paint: Int32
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
  public internal(set) var texts: ContiguousArray<TextRun> = []

  public init() {}

  public mutating func reset() {
    ops.removeAll(keepingCapacity: true)
    paint.removeAll(keepingCapacity: true)
    texts.removeAll(keepingCapacity: true)
  }
}

public enum SnapshotBuilder {
  /// Чистая: `out` определяется деревом, root и viewport. Нода перед детьми, дети по nextSibling.
  /// Culling: rect вне текущего clip не попадает (с тенью — по frame, раздутому на blur + |offset|);
  /// поддерево ноды с clipsChildren и пустым clip пропускается целиком;
  /// эффективная opacity 0 пропускает поддерево; text/image — по frame, без rect'а.
  /// `generation` не трогает — её ставит владелец.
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
    switch tree.nodes[n].kind {
    case .text:
      // Лист без собственного rect'а: fill — цвет текста (решение 6). Culling по frame.
      if tree.nodes[n].payload != RenderTree.none, let s = tree.texts[Int(tree.nodes[n].payload)].shaped,
         p.fill.a > 0, frame.intersects(clip) {
        out.ops.append(Op(kind: .text, node: i, paint: Int32(out.texts.count), opacity: a, frame: frame))
        out.texts.append(FrameSnapshot.TextRun(shaped: s, color: p.fill))
      }
      return
    case .image:
      // Квад на весь frame; слот/декод — render thread (решение 8). Свой rect не рисует.
      if tree.nodes[n].payload != RenderTree.none, frame.intersects(clip) {
        out.ops.append(Op(kind: .image, node: i, paint: tree.nodes[n].payload, opacity: a, frame: frame))
      }
      return
    default: break
    }
    if p.isVisible {
      // Тень выходит за frame: blur размывает во все стороны, offset сдвигает. Культим по раздутому
      // прямоугольнику, иначе нода чуть за clip теряет тень, которая ещё видна. В op идёт голый frame.
      var bound = frame
      if p.hasShadow {
        let bleed = SIMD2(p.shadowBlur + abs(p.shadowOffset.x), p.shadowBlur + abs(p.shadowOffset.y))
        bound = Rect(origin: frame.origin - bleed, size: frame.size + bleed * 2)
      }
      if bound.intersects(clip) {
        out.ops.append(Op(kind: .rect, node: i, paint: Int32(out.paint.count), opacity: a, frame: frame))
        out.paint.append(p)
      }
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
    if p.clipsChildren { out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: childClip)) }
  }

  private typealias Op = FrameSnapshot.Op
}
