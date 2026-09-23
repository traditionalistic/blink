import Testing
@testable import Blink

/// Группа (zstack) с квадратом 20×20 внутри; у квадрата — цель тапа.
private func tree() -> (RenderTree, root: Int32, group: Int32, square: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let g = t.makeNode(.zstack)
  let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 20), maxSize: SIMD2(20, 20)),
                     paint: PaintProps(fill: .white, hitID: 4, hitMask: .tap))
  t.appendChild(g, to: root); t.appendChild(r, to: g)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, g, r)
}

@Test func offsetMovesNodeAndSubtreeWithoutLayout() {
  var (t, root, g, _) = tree()
  t.setOffset(g, SIMD2(30, 40))
  #expect(!t.isDirty(root))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.filter { $0.kind == .rect }.map(\.frame) == [Rect(x: 30, y: 40, width: 20, height: 20)])
  #expect(snap.ops.filter { $0.kind == .hit }.map(\.frame) == [Rect(x: 30, y: 40, width: 20, height: 20)])
  #expect(HitTester.hit(snap, at: SIMD2(35, 45), mask: .tap) == 4)
  #expect(HitTester.hit(snap, at: SIMD2(5, 5), mask: .tap) == nil)
}

@Test func offsetParticipatesInCulling() {
  var (t, root, _, r) = tree()
  t.setOffset(r, SIMD2(200, 0))                                   // за правым краем viewport
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.isEmpty)
}
