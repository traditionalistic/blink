import Testing
@testable import Blink

/// Столбец из трёх полос 100×20 с целями тапа 1…3.
private func column() -> (tree: RenderTree, root: Int32, bars: [Int32]) {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  var bars: [Int32] = []
  for k in 0..<3 {
    let b = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 20), maxSize: SIMD2(100, 20)),
                       paint: PaintProps(fill: .white, hitID: UInt32(k + 1), hitMask: .tap))
    t.appendChild(b, to: root); bars.append(b)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, bars)
}

private func snap(_ t: RenderTree, _ root: Int32) -> FrameSnapshot {
  var s = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), accessibility: true, into: &s)
  return s
}

@Test func ghostLeavesLayoutKeepsDrawingWithoutTargetsAndIsFreedWhenSettled() {
  let c = column()
  var t = c.tree
  var p = t.paint[Int(c.bars[1])]
  p.opacity = 0
  t.setPaint(c.bars[1], p, animation: .linear(duration: 1), time: 0)
  t.beginRemoval(c.bars[1])
  #expect(t.nodes[Int(c.bars[1])].flags.contains(.ghost))
  t.layout(root: c.root, constraints: .tight(SIMD2(100, 100)))
  #expect(t.frames[Int(c.bars[2])].origin.y == 20)                       // третья встала на место второй
  #expect(t.frames[Int(c.bars[1])].origin.y == 20)                       // призрак — на своём последнем месте
  t.tickAnimations(at: 0.5)
  let s = snap(t, c.root)
  #expect(s.ops.contains { $0.node == c.bars[1] && $0.kind == .rect && abs($0.opacity - 0.5) < 1e-4 })
  #expect(!s.ops.contains { $0.node == c.bars[1] && $0.kind == .hit })   // призрак не цель
  #expect(!s.accessibility.contains { $0.node == c.bars[1] })
  t.tickAnimations(at: 1)
  #expect(t.nodes[Int(c.bars[1])].kind == .free && t.children(of: c.root) == [c.bars[0], c.bars[2]])
}

@Test func removalWithoutAnimationsFreesAtOnce() {
  let c = column()
  var t = c.tree
  t.beginRemoval(c.bars[0])
  #expect(t.nodes[Int(c.bars[0])].kind == .free && t.children(of: c.root) == [c.bars[1], c.bars[2]])
}

/// Одиночный контейнер (padding) с призраком и живым ребёнком: раскладывается живой, assert о втором ребёнке молчит.
@Test func singleChildContainersIgnoreGhosts() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let pad = t.makeNode(.padding, layout: LayoutProps(padding: Insets(all: 5)))
  let old = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 10), maxSize: SIMD2(10, 10)))
  let new = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(30, 30), maxSize: SIMD2(30, 30)))
  t.appendChild(pad, to: root); t.appendChild(old, to: pad)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setOffset(old, SIMD2(0, 10), animation: .linear(duration: 1), time: 0)
  t.beginRemoval(old)
  t.insertChild(new, into: pad, after: RenderTree.none)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  #expect(t.frames[Int(pad)].size == SIMD2(40, 40) && t.frames[Int(new)].origin == SIMD2(5, 5))
}

/// Последняя полоса со своим потомком — целью тапа (id 9) и островом — уходит призраком: точку, которую покрывает
/// только призрак, никто не принимает, остров не попадает в snapshot.
@Test func ghostDescendantsAreNeitherHitTargetsNorIslands() {
  let c = column()
  var t = c.tree
  let inner = t.makeNode(.zstack, paint: PaintProps(hitID: 9, hitMask: .tap))
  t.appendChild(inner, to: c.bars[2])
  t.appendChild(t.makeIsland(id: 7), to: inner)
  t.layout(root: c.root, constraints: .tight(SIMD2(100, 100)))
  var s = snap(t, c.root)
  #expect(HitTester.hit(s, at: SIMD2(50, 50), mask: .tap) == 9 && s.islands.count == 1)
  var p = t.paint[Int(c.bars[2])]
  p.opacity = 0
  t.setPaint(c.bars[2], p, animation: .linear(duration: 1), time: 0)
  t.beginRemoval(c.bars[2])
  t.layout(root: c.root, constraints: .tight(SIMD2(100, 100)))
  t.tickAnimations(at: 0.5)
  s = snap(t, c.root)
  #expect(s.ops.contains { $0.node == c.bars[2] && $0.kind == .rect })   // рисуется
  #expect(HitTester.hit(s, at: SIMD2(50, 50), mask: .tap) == nil)
  #expect(s.islands.isEmpty)
}
