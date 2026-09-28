import Testing
@testable import Blink

@Test func makeNodeAndAppendChildLinkSiblings() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let a = t.makeNode(.rect), b = t.makeNode(.rect), c = t.makeNode(.rect)
  t.appendChild(a, to: root); t.appendChild(b, to: root); t.appendChild(c, to: root)
  #expect(t.children(of: root) == [a, b, c])
  #expect(t.nodes[Int(root)].firstChild == a && t.nodes[Int(root)].lastChild == c)
  #expect(t.nodes[Int(b)].parent == root && t.nodes[Int(c)].nextSibling == RenderTree.none)
  #expect(t.count == 4)
  #expect(t.isDirty(root) && t.isDirty(a))   // новые ноды и их предки грязные
}

@Test func removeSubtreeFreesSlotsAndReusesThem() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let a = t.makeNode(.rect), mid = t.makeNode(.hstack), c = t.makeNode(.rect)
  let inner = t.makeNode(.rect)
  t.appendChild(a, to: root); t.appendChild(mid, to: root); t.appendChild(c, to: root)
  t.appendChild(inner, to: mid)
  t.removeSubtree(mid)
  #expect(t.children(of: root) == [a, c])
  #expect(t.nodes[Int(root)].lastChild == c)
  #expect(t.nodes[Int(mid)].kind == .free && t.nodes[Int(inner)].kind == .free)
  #expect(t.freeList == [inner, mid] && t.count == 3)   // дети освобождаются раньше родителя
  let reused = t.makeNode(.rect)
  #expect(reused == mid && t.freeList == [inner])         // LIFO
  #expect(t.nodes[Int(reused)] == Node(kind: .rect))
  t.removeSubtree(c)                                       // удаление последнего ребёнка двигает lastChild назад
  #expect(t.nodes[Int(root)].lastChild == a && t.children(of: root) == [a])
}

@Test func markNeedsLayoutPropagatesAndStopsAtMarkedAncestor() {
  var t = RenderTree()
  let root = t.makeNode(.vstack), mid = t.makeNode(.hstack), leaf = t.makeNode(.rect), other = t.makeNode(.rect)
  t.appendChild(mid, to: root); t.appendChild(leaf, to: mid); t.appendChild(other, to: root)
  for i in [root, mid, leaf, other] { t.nodes[Int(i)].flags = .laidOut }   // как после layout
  t.markNeedsLayout(leaf)
  #expect(t.nodes[Int(leaf)].flags == [.laidOut, .needsLayout])
  #expect(t.nodes[Int(mid)].flags == [.laidOut, .hasDirtyDescendant])
  #expect(t.nodes[Int(root)].flags == [.laidOut, .hasDirtyDescendant])
  #expect(t.nodes[Int(other)].flags == .laidOut)
  #expect(t.isDirty(root) && !t.isDirty(other))
  // Ранняя остановка: предок с hasDirtyDescendant уже обеспечил путь до корня.
  t.nodes[Int(root)].flags = .laidOut
  t.markNeedsLayout(leaf)
  #expect(t.nodes[Int(root)].flags == .laidOut)
}

@Test func setLayoutAndSetPaintOnlyDirtyOnChange() {
  var t = RenderTree()
  let n = t.makeNode(.rect, layout: LayoutProps(flexGrow: 1), paint: PaintProps(fill: .white))
  t.nodes[Int(n)].flags = .laidOut
  t.setLayout(n, LayoutProps(flexGrow: 1))
  #expect(!t.isDirty(n))
  t.setLayout(n, LayoutProps(flexGrow: 2))
  #expect(t.isDirty(n) && t.layoutProps[Int(n)].flexGrow == 2)

  t.nodes[Int(n)].flags = .laidOut
  let g = t.paintGeneration
  t.setPaint(n, PaintProps(fill: .white))
  #expect(t.paintGeneration == g)
  t.setPaint(n, PaintProps(fill: .black))
  #expect(t.paintGeneration == g + 1 && t.paint[Int(n)].fill == .black)
  #expect(!t.isDirty(n))   // paint не трогает layout-флаги
}

@Test func insertChildAtFrontMiddleEnd() {
  var t = RenderTree()
  let root = t.makeNode(.hstack)
  let a = t.makeNode(.rect), b = t.makeNode(.rect), c = t.makeNode(.rect), d = t.makeNode(.rect)
  t.insertChild(b, into: root, after: RenderTree.none)      // [b]
  t.insertChild(a, into: root, after: RenderTree.none)      // [a b]
  t.insertChild(d, into: root, after: b)                    // [a b d]  (после последнего → lastChild)
  t.insertChild(c, into: root, after: b)                    // [a b c d]
  #expect(t.children(of: root) == [a, b, c, d])
  #expect(t.nodes[Int(root)].firstChild == a && t.nodes[Int(root)].lastChild == d)
  #expect(t.nodes[Int(c)].parent == root && t.isDirty(c))
}

@Test func detachKeepsSubtreeAndReattaches() {
  var t = RenderTree()
  let root = t.makeNode(.hstack), other = t.makeNode(.vstack)
  t.appendChild(other, to: root)
  let a = t.makeNode(.rect), b = t.makeNode(.frame), inner = t.makeNode(.rect), c = t.makeNode(.rect)
  t.appendChild(a, to: root); t.appendChild(b, to: root); t.appendChild(inner, to: b); t.appendChild(c, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.detachChild(b)
  #expect(t.children(of: root) == [other, a, c])
  #expect(t.nodes[Int(b)].parent == RenderTree.none && t.nodes[Int(b)].nextSibling == RenderTree.none)
  #expect(t.children(of: b) == [inner] && t.freeList.isEmpty)   // поддерево цело, ничего не освобождено
  #expect(t.isDirty(root))
  t.insertChild(b, into: other, after: RenderTree.none)
  #expect(t.children(of: other) == [b] && t.nodes[Int(b)].parent == other)
  t.detachChild(a); t.insertChild(a, into: root, after: c)      // перенос в конец
  #expect(t.children(of: root) == [other, c, a] && t.nodes[Int(root)].lastChild == a)
}

@Test func detachFirstAndOnlyChild() {
  // Первый ребёнок среди нескольких: в цикле detachChild s == i на самой первой итерации, prev остаётся none.
  var t = RenderTree()
  let root = t.makeNode(.hstack)
  let a = t.makeNode(.rect), b = t.makeNode(.rect), c = t.makeNode(.rect)
  t.appendChild(a, to: root); t.appendChild(b, to: root); t.appendChild(c, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(30, 30)))
  #expect(!t.isDirty(root))
  t.detachChild(a)
  #expect(t.children(of: root) == [b, c])
  #expect(t.nodes[Int(root)].firstChild == b && t.nodes[Int(root)].lastChild == c)   // firstChild сдвинулся, lastChild не тронут
  #expect(t.nodes[Int(a)].parent == RenderTree.none && t.nodes[Int(a)].nextSibling == RenderTree.none)
  #expect(t.isDirty(root))

  // Единственный ребёнок: prev остаётся none и после цикла next тоже none — firstChild и lastChild гаснут оба.
  var solo = RenderTree()
  let onlyParent = solo.makeNode(.frame), onlyChild = solo.makeNode(.rect)
  solo.appendChild(onlyChild, to: onlyParent)
  solo.layout(root: onlyParent, constraints: .tight(SIMD2(10, 10)))
  #expect(!solo.isDirty(onlyParent))
  solo.detachChild(onlyChild)
  #expect(solo.children(of: onlyParent) == [])
  #expect(solo.nodes[Int(onlyParent)].firstChild == RenderTree.none && solo.nodes[Int(onlyParent)].lastChild == RenderTree.none)
  #expect(solo.nodes[Int(onlyChild)].parent == RenderTree.none && solo.nodes[Int(onlyChild)].nextSibling == RenderTree.none)
  #expect(solo.isDirty(onlyParent))
}

@Test func boxConstraintsAndPaintHelpers() {
  let c = BoxConstraints(min: SIMD2(10, 0), max: SIMD2(100, .infinity))
  #expect(c.constrain(SIMD2(5, 5)) == SIMD2(10, 5))
  #expect(c.constrain(SIMD2(500, 500)) == SIMD2(100, 500))
  #expect(c.biggest == SIMD2(100, 0))
  #expect(c.hasBoundedWidth && !c.hasBoundedHeight)
  #expect(c.enforcing(min: SIMD2(50, 20), max: SIMD2(200, 30)) == BoxConstraints(min: SIMD2(50, 20), max: SIMD2(100, 30)))
  #expect(c.enforcing(min: .zero, max: SIMD2(.infinity, .infinity)) == c)
  #expect(BoxConstraints.tight(SIMD2(3, 4)) == BoxConstraints(min: SIMD2(3, 4), max: SIMD2(3, 4)))
  #expect(BoxConstraints.loose(SIMD2(3, 4)) == BoxConstraints(min: .zero, max: SIMD2(3, 4)))
  #expect(Insets(top: 1, leading: 2, bottom: 3, trailing: 4).horizontal == 6 && Insets(all: 2).vertical == 4)
  #expect(!PaintProps().isVisible && PaintProps(fill: .white).isVisible)
  #expect(PaintProps(fill2: .white, gradientAxis: 1).hasFill && !PaintProps(fill2: .white).hasFill)
  #expect(PaintProps(borderColor: .white, borderWidth: 1).hasFill && !PaintProps(borderColor: .white).hasFill)
  #expect(PaintProps(shadowColor: .black, shadowBlur: 2).hasShadow && !PaintProps(shadowColor: .black).hasShadow)
}

/// prev/next согласованы вдоль всего списка детей, first/last совпадают с концами.
private func linksConsistent(_ t: RenderTree, _ parent: Int32) -> Bool {
  var prev = RenderTree.none, c = t.nodes[Int(parent)].firstChild
  while c != RenderTree.none {
    let n = t.nodes[Int(c)]
    if n.parent != parent || n.prevSibling != prev { return false }
    prev = c; c = n.nextSibling
  }
  return t.nodes[Int(parent)].lastChild == prev
}

@Test func siblingLinksStayConsistent() {
  var t = RenderTree()
  let root = t.makeNode(.hstack)
  let a = t.makeNode(.rect), b = t.makeNode(.rect), c = t.makeNode(.rect), d = t.makeNode(.rect)
  t.appendChild(a, to: root); t.appendChild(b, to: root); t.appendChild(c, to: root)
  t.insertChild(d, into: root, after: a)                      // [a d b c]
  #expect(t.children(of: root) == [a, d, b, c] && linksConsistent(t, root))
  t.detachChild(d)                                            // середина
  #expect(t.children(of: root) == [a, b, c] && linksConsistent(t, root))
  #expect(t.nodes[Int(d)].prevSibling == RenderTree.none && t.nodes[Int(d)].nextSibling == RenderTree.none)
  t.detachChild(a)                                            // голова
  #expect(t.children(of: root) == [b, c] && linksConsistent(t, root))
  t.detachChild(c)                                            // хвост
  #expect(t.children(of: root) == [b] && linksConsistent(t, root) && t.nodes[Int(root)].lastChild == b)
  t.insertChild(c, into: root, after: RenderTree.none)        // снова в голову: [c b]
  #expect(t.children(of: root) == [c, b] && linksConsistent(t, root))
  t.removeSubtree(b)
  #expect(t.children(of: root) == [c] && linksConsistent(t, root))
  #expect(t.nodes[Int(b)].prevSibling == RenderTree.none && t.nodes[Int(b)].payload == RenderTree.none)
  #expect(MemoryLayout<Node>.size == 28 && MemoryLayout<Node>.stride == 28)
}
