/// Снимок кадра для render thread: только видимое, абсолютные координаты, painter's order.
/// Value-тип с массивами: передача в другой тред — retain буферов (спек §3).
public struct FrameSnapshot: Sendable {
  @frozen public enum OpKind: UInt8, Sendable { case rect, pushClip, popClip, text, image, pushScroll, popScroll, hit }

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
    /// поколения дерева, из которого снят snapshot; вне UIActor — непрозрачный токен. Hit-test адресует цели по
    /// PaintProps.hitID, а не по node.
    public var node: Int32
    /// .rect: индекс в paint; .text: индекс в texts; .image: payload ноды (ImageID | fit); .pushScroll/.popScroll:
    /// индекс в scrolls; .hit: индекс в hits; иначе -1
    public var paint: Int32
    public var opacity: Float     // произведение opacity по пути от корня
    public var frame: Rect        // абсолютный frame; для clip — область scissor
    public init(kind: OpKind, node: Int32, paint: Int32, opacity: Float, frame: Rect) {
      self.kind = kind; self.node = node; self.paint = paint; self.opacity = opacity; self.frame = frame
    }
  }

  /// Скролл кадра (решение 3). frame — в op-пространстве объемлющего контекста; op'ы между pushScroll и popScroll —
  /// в op-пространстве этого скролла: экран = op − Σ(offset − anchor) по всем объемлющим скроллам.
  public struct ScrollInfo: Equatable, Sendable {
    public var id: UInt32
    public var axis: Axis
    public var parent: Int32                 // индекс объемлющего скролла в scrolls, -1 — нет
    public var frame: Rect
    /// Левый верхний угол в координатах superview UIScrollView: сцены (parent -1) или контента родительского скролла.
    public var origin: SIMD2<Double>
    public var contentSize: SIMD2<Float>
    /// Content-координата, от которой отсчитаны op'ы внутри: 0 у ScrollView, base окна у List.
    public var anchor: SIMD2<Double>
    /// Смещение, под которое UIActor делал culling (render thread без свежего смещения берёт его).
    public var offset: SIMD2<Double>

    /// Сдвиг op-пространства при смещении o: экран = op − delta. Разность в Double — и o, и anchor бывают ~10^6.
    public func delta(_ o: SIMD2<Double>) -> SIMD2<Float> { SIMD2<Float>(o - anchor) }

    /// То, что нужно зеркалу UIScrollView на main (решение 9): всё, кроме offset и anchor — они меняются на каждом
    /// кадре прокрутки, и main не должен дёргаться от них.
    public func sameGeometry(_ o: ScrollInfo) -> Bool {
      id == o.id && axis == o.axis && parent == o.parent && origin == o.origin && frame.size == o.frame.size
        && contentSize == o.contentSize
    }

    public static func sameGeometry(_ a: ContiguousArray<ScrollInfo>, _ b: ContiguousArray<ScrollInfo>) -> Bool {
      guard a.count == b.count else { return false }
      var i = 0
      while i < a.count {
        if !a[i].sameGeometry(b[i]) { return false }
        i += 1
      }
      return true
    }
  }

  /// Цель hit-test'а (решение 7): op .hit ссылается сюда через paint.
  public struct HitTarget: Equatable, Sendable {
    public var id: UInt32
    public var mask: GestureMask
  }

  public var generation: UInt64 = 0
  public var viewport: SIMD2<Float> = .zero
  public internal(set) var ops: ContiguousArray<Op> = []
  public internal(set) var paint: ContiguousArray<PaintProps> = []
  public internal(set) var texts: ContiguousArray<TextRun> = []
  public internal(set) var scrolls: ContiguousArray<ScrollInfo> = []
  public internal(set) var hits: ContiguousArray<HitTarget> = []

  public init() {}

  public mutating func reset() {
    ops.removeAll(keepingCapacity: true)
    paint.removeAll(keepingCapacity: true)
    texts.removeAll(keepingCapacity: true)
    scrolls.removeAll(keepingCapacity: true)
    hits.removeAll(keepingCapacity: true)
  }
}

public enum SnapshotBuilder {
  /// Чистая: `out` определяется деревом, root и viewport. Нода перед детьми, дети по nextSibling.
  /// Culling: rect вне текущего clip не попадает (с тенью — по frame, раздутому на blur + |offset|);
  /// поддерево ноды с clipsChildren и пустым clip пропускается целиком;
  /// эффективная opacity 0 пропускает поддерево; text/image — по frame, без rect'а.
  /// Скролл: clip по своему frame, op'ы детей — в его op-пространстве, culling — по видимой части под offset
  /// UIActor плюс snapshotOverscan экранов (решения 3, 4). Нода с hitID даёт .hit-op перед своими op'ами.
  /// Смещение ноды (`RenderTree.offsets`) сдвигает её frame и поддерево.
  /// `generation` не трогает — её ставит владелец.
  public static func build(_ tree: RenderTree, root: Int32, viewport: SIMD2<Float>, into out: inout FrameSnapshot) {
    out.reset()
    out.viewport = viewport
    visit(tree, root, origin: .zero, opacity: 1, clip: Rect(origin: .zero, size: viewport), scroll: -1, into: &out)
  }

  private static func visit(_ tree: RenderTree, _ i: Int32, origin: SIMD2<Float>, opacity: Float, clip: Rect,
                            scroll: Int32, into out: inout FrameSnapshot) {
    let n = Int(i)
    let p = tree.paint[n]
    let a = opacity * p.opacity
    if a <= 0 { return }
    // Смещение ноды (решение 3 плана 6): сдвигает её frame и через origin детей — всё поддерево; layout его не видит.
    let frame = tree.frames[n].offset(by: origin + tree.offsets[n])
    if p.hitID != 0, !p.hitMask.isEmpty, frame.intersects(clip) {
      out.ops.append(Op(kind: .hit, node: i, paint: Int32(out.hits.count), opacity: a, frame: frame))
      out.hits.append(FrameSnapshot.HitTarget(id: p.hitID, mask: p.hitMask))
    }
    switch tree.nodes[n].kind {
    case .text:
      // Лист без собственного rect'а: fill — цвет текста (решение 6 плана 4). Culling по frame.
      if tree.nodes[n].payload != RenderTree.none, let s = tree.texts[Int(tree.nodes[n].payload)].shaped,
         p.fill.a > 0, frame.intersects(clip) {
        out.ops.append(Op(kind: .text, node: i, paint: Int32(out.texts.count), opacity: a, frame: frame))
        out.texts.append(FrameSnapshot.TextRun(shaped: s, color: p.fill))
      }
      return
    case .image:
      // Квад на весь frame; слот/декод — render thread (решение 8 плана 4). Свой rect не рисует.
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
    if tree.nodes[n].kind == .scroll {
      visitScroll(tree, i, frame: frame, opacity: a, clip: clip, parent: scroll, into: &out)
      return
    }
    var childClip = clip
    if p.clipsChildren {
      childClip = clip.intersection(frame)
      if childClip.isEmpty { return }
      out.ops.append(Op(kind: .pushClip, node: i, paint: -1, opacity: a, frame: childClip))
    }
    var c = tree.nodes[n].firstChild
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: a, clip: childClip, scroll: scroll, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    if p.clipsChildren { out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: childClip)) }
  }

  /// Scroll (решения 3, 4): clip по своему frame (всегда, флаг clipsChildren не нужен), pushScroll, дети — в
  /// op-пространстве скролла; culling — по видимой части контента под offset UIActor плюс snapshotOverscan экранов
  /// по main-оси. У List (единственный ребёнок .list) обходятся сразу строки: их frames — от base, он же anchor.
  private static func visitScroll(_ tree: RenderTree, _ i: Int32, frame: Rect, opacity a: Float, clip: Rect,
                                  parent: Int32, into out: inout FrameSnapshot) {
    let n = Int(i)
    let viewport = clip.intersection(frame)
    if viewport.isEmpty { return }
    let sp = tree.scrolls[Int(tree.nodes[n].payload)]
    let m = Int(sp.axis.rawValue)
    let first = tree.nodes[n].firstChild
    let list = first != RenderTree.none && tree.nodes[Int(first)].kind == .list ? first : RenderTree.none
    var anchor = SIMD2<Double>.zero
    if list != RenderTree.none { anchor[m] = tree.lists[Int(tree.nodes[Int(list)].payload)].base }
    // ponytail: frame уже включает смещения предков, и origin вместе с ним. Анимируемое смещение вокруг ScrollView
    // меняет геометрию скролла каждый кадр — наблюдатель скроллов (зеркало UIScrollView на main) зовётся на каждом.
    // Апгрейд-путь: смещение предков в отдельном поле ScrollInfo вне sameGeometry, а зеркало двигать transform'ом.
    let origin: SIMD2<Double>
    if parent < 0 {
      origin = SIMD2<Double>(frame.origin)
    } else {
      let ps = out.scrolls[Int(parent)]
      origin = SIMD2<Double>(frame.origin - ps.frame.origin) + ps.anchor
    }
    let index = Int32(out.scrolls.count)
    out.scrolls.append(FrameSnapshot.ScrollInfo(id: sp.id, axis: sp.axis, parent: parent, frame: frame, origin: origin,
                                                contentSize: sp.contentSize, anchor: anchor, offset: sp.offset))
    out.ops.append(Op(kind: .pushClip, node: i, paint: -1, opacity: a, frame: viewport))
    out.ops.append(Op(kind: .pushScroll, node: i, paint: index, opacity: a, frame: frame))
    var visible = viewport.offset(by: SIMD2<Float>(sp.offset - anchor))
    let pad = frame.size[m] * ScrollTuning.snapshotOverscan
    visible.origin[m] -= pad
    visible.size[m] += 2 * pad
    var c = list != RenderTree.none ? tree.nodes[Int(list)].firstChild : first
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: a, clip: visible, scroll: index, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    out.ops.append(Op(kind: .popScroll, node: i, paint: index, opacity: a, frame: frame))
    out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: viewport))
  }

  private typealias Op = FrameSnapshot.Op
}
