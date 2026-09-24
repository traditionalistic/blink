import Testing
@testable import Blink

/// Корень 100×100 выравнивает по центру: цель 20×20 (40…60) с hitID 5 и белой заливкой.
private func centered(_ transform: Transform2D) -> (tree: RenderTree, root: Int32, target: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let target = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 20), maxSize: SIMD2(20, 20)),
                          paint: PaintProps(fill: .white, hitID: 5, hitMask: .tap))
  t.appendChild(target, to: root)
  t.setTransform(target, transform)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, target)
}

private func snap(_ t: RenderTree, _ root: Int32, accessibility: Bool = false) -> FrameSnapshot {
  var s = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), accessibility: accessibility, into: &s)
  return s
}

@Test func transformedNodeKeepsItsFrameAndCarriesTheAffine() throws {
  let c = centered(Transform2D(scale: SIMD2(2, 2)))
  let s = snap(c.tree, c.root, accessibility: true)
  let rect = try #require(s.ops.first { $0.kind == .rect })
  #expect(rect.node == c.target && rect.frame == Rect(x: 40, y: 40, width: 20, height: 20) && rect.transform == 1)
  #expect(s.transforms.count == 2 && s.transforms[0] == .identity)
  #expect(s.transforms[1].bounds(rect.frame) == Rect(x: 30, y: 30, width: 40, height: 40))
  #expect(s.ops.first { $0.kind == .hit }?.transform == 1)
  let element = try #require(s.accessibility.first)                    // accessibility — по образу
  #expect(element.origin == SIMD2(30, 30) && element.size == SIMD2(40, 40))
  #expect(snap(centered(.identity).tree, centered(.identity).root).transforms == [.identity])
}

@Test func hitTestInvertsTheTransform() {
  let scaled = centered(Transform2D(scale: SIMD2(2, 2)))
  let s = snap(scaled.tree, scaled.root)
  #expect(HitTester.hit(s, at: SIMD2(33, 33), mask: .tap) == 5)        // вне исходных 40…60, внутри образа 30…70
  #expect(HitTester.hit(s, at: SIMD2(28, 50), mask: .tap) == nil)
  let rotated = centered(Transform2D(rotation: .pi / 4))
  let r = snap(rotated.tree, rotated.root)
  #expect(HitTester.hit(r, at: SIMD2(50, 37), mask: .tap) == 5)        // верх ромба: |dx| + |dy| = 13 < 14.1
  #expect(HitTester.hit(r, at: SIMD2(41, 41), mask: .tap) == nil)      // угол исходного квадрата — вне ромба
  let zero = centered(Transform2D(scale: .zero))
  let z = snap(zero.tree, zero.root)
  #expect(z.ops.isEmpty && HitTester.hit(z, at: SIMD2(50, 50), mask: .tap) == nil)   // вырожденный: ни op'ов, ни цели
}

/// Обёртка (zstack по размеру ребёнка) и ребёнок, оба ×2 вокруг общего центра (50, 50): вместе ×4.
@Test func nestedTransformsCompose() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let wrap = t.makeNode(.zstack)
  let leaf = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 20), maxSize: SIMD2(20, 20)), paint: PaintProps(fill: .white))
  t.appendChild(wrap, to: root); t.appendChild(leaf, to: wrap)
  t.setTransform(wrap, Transform2D(scale: SIMD2(2, 2)))
  t.setTransform(leaf, Transform2D(scale: SIMD2(2, 2)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  let s = snap(t, root)
  let rect = try #require(s.ops.first { $0.kind == .rect })
  #expect(s.transforms.count == 3 && rect.transform == 2)
  #expect(s.transforms[2].bounds(rect.frame) == Rect(x: 10, y: 10, width: 80, height: 80))
}

/// Скролл 100×100, строки по 50 pt с целями 1…10; строка 3 (op-пространство 150…200) сжата вдвое вокруг центра (50, 175):
/// образ 25…75 × 162.5…187.5; при смещении 150 на экране — 25…75 × 12.5…37.5.
@Test func scrollShiftComesBeforeTheInverse() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  var rows: [Int32] = []
  for k in 0..<10 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                       paint: PaintProps(fill: .white, hitID: UInt32(k + 1), hitMask: .tap))
    t.appendChild(r, to: s); rows.append(r)
  }
  t.setTransform(rows[3], Transform2D(scale: SIMD2(0.5, 0.5)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 150))
  let snap = snap(t, root)
  #expect(HitTester.hit(snap, at: SIMD2(50, 25), mask: .tap) == 4)
  #expect(HitTester.hit(snap, at: SIMD2(10, 25), mask: .tap) == nil)  // в исходной рамке строки 3, но вне её образа
  #expect(HitTester.hit(snap, at: SIMD2(50, 75), mask: .tap) == 5)    // соседняя строка не тронута
}
