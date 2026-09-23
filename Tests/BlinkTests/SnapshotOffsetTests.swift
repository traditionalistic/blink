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

/// Смещение предка ScrollView (P5) двигает и clip скролла, и его контент: ScrollInfo.frame и origin, pushClip,
/// pushScroll и кадры op'ов внутри — всё на одну и ту же величину.
@Test func offsetOnScrollAncestorMovesClipAndContent() {
  var t = RenderTree()
  let root = t.makeNode(.zstack), g = t.makeNode(.zstack)
  let box = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(50, 50), maxSize: SIMD2(50, 50)))   // скролл 50×50
  let s = t.makeScroll(.vertical)
  let bar = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(50, 20), maxSize: SIMD2(50, 20)), paint: PaintProps(fill: .white))
  t.appendChild(g, to: root); t.appendChild(box, to: g); t.appendChild(s, to: box); t.appendChild(bar, to: s)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  var a = FrameSnapshot(), b = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &a)
  let d = SIMD2<Float>(20, 10)
  t.setOffset(g, d)
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &b)
  #expect(a.ops.map(\.kind) == [.pushClip, .pushScroll, .rect, .popScroll, .popClip] && b.ops.map(\.kind) == a.ops.map(\.kind))
  #expect(b.ops.map(\.frame) == a.ops.map { $0.frame.offset(by: d) })
  #expect(a.scrolls[0].frame.size == SIMD2(50, 50) && b.scrolls[0].frame == a.scrolls[0].frame.offset(by: d))
  #expect(b.scrolls[0].origin == a.scrolls[0].origin + SIMD2<Double>(d))
}
