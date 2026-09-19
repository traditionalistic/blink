extension RenderTree {
  /// Раскладывает поддерево `root` под `constraints`: пишет frames (в координатах родителя), layoutCache,
  /// снимает dirty-флаги. Чистая: результат зависит только от дерева и constraints. Нода без dirty-флагов
  /// и с теми же constraints пропускается вместе с поддеревом (кэш, спек §5). Origin корня — (0,0).
  public mutating func layout(root: Int32, constraints: BoxConstraints) {
    _ = layoutNode(root, constraints)
    frames[Int(root)].origin = .zero
  }

  /// Возвращает размер и пишет frames[i].size; origin ноды ставит родитель после возврата.
  mutating func layoutNode(_ i: Int32, _ c: BoxConstraints) -> SIMD2<Float> {
    let n = Int(i)
    let flags = nodes[n].flags
    if flags.contains(.laidOut), flags.isDisjoint(with: .dirty), layoutCache[n] == c {
      return frames[n].size
    }
    let size: SIMD2<Float>
    switch nodes[n].kind {
    case .rect: size = c.biggest
    case .spacer: size = c.min                       // в стеке растёт через flexGrow, см. layoutStack
    case .padding: size = layoutPadding(n, c)
    case .frame: size = layoutFrame(n, c)
    case .zstack: size = layoutZStack(n, c)
    case .hstack: size = layoutStack(n, c, main: 0)
    case .vstack: size = layoutStack(n, c, main: 1)
    case .free: preconditionFailure("layout свободного слота \(i)")
    }
    assert(size.x.isFinite && size.y.isFinite, "layout дал не-конечный размер у ноды \(i)")   // NaN/inf ломают clip и culling
    frames[n].size = size
    layoutCache[n] = c
    nodes[n].flags.subtract(.dirty)
    nodes[n].flags.insert(.laidOut)
    return size
  }

  private mutating func layoutPadding(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let p = layout[n].padding
    let inset = SIMD2(p.horizontal, p.vertical)
    let child = nodes[n].firstChild
    guard child != RenderTree.none else { return c.constrain(inset) }
    assert(nodes[Int(child)].nextSibling == RenderTree.none, "у \(nodes[n].kind) ноды \(n) больше одного ребёнка")
    let cc = BoxConstraints(min: pointwiseMax(c.min - inset, .zero), max: pointwiseMax(c.max - inset, .zero))
    let cs = layoutNode(child, cc)
    frames[Int(child)].origin = SIMD2(p.leading, p.top)
    return c.constrain(cs + inset)
  }

  private mutating func layoutFrame(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let cc = c.enforcing(min: layout[n].minSize, max: layout[n].maxSize)
    let child = nodes[n].firstChild
    guard child != RenderTree.none else { return cc.biggest }
    assert(nodes[Int(child)].nextSibling == RenderTree.none, "у \(nodes[n].kind) ноды \(n) больше одного ребёнка")
    let cs = layoutNode(child, cc)
    frames[Int(child)].origin = .zero
    return cc.constrain(cs)
  }

  private mutating func layoutZStack(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let loose = BoxConstraints(min: .zero, max: c.max)
    var size = c.min
    var child = nodes[n].firstChild
    while child != RenderTree.none {
      size = pointwiseMax(size, layoutNode(child, loose))
      child = nodes[Int(child)].nextSibling
    }
    size = c.constrain(size)
    let align = layout[n].alignment
    child = nodes[n].firstChild
    while child != RenderTree.none {
      let k = Int(child)
      frames[k].origin = (size - frames[k].size) * align
      child = nodes[k].nextSibling
    }
    return size
  }

  // Task 4 заменит заглушку на flex-алгоритм.
  private mutating func layoutStack(_ n: Int, _ c: BoxConstraints, main: Int) -> SIMD2<Float> { c.min }
}
