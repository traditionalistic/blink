import Testing
@testable import Blink

/// outer (80×80, tap + long press) содержит inner (40×40 в левом верхнем углу, только tap).
@Test func innermostTargetWinsAndMaskFilters() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let outer = t.makeNode(.zstack, paint: PaintProps(hitID: 1, hitMask: [.tap, .longPress]))
  let pad = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(80, 80), maxSize: SIMD2(80, 80)))
  let inner = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(40, 40), maxSize: SIMD2(40, 40)),
                         paint: PaintProps(hitID: 2, hitMask: .tap))
  t.appendChild(outer, to: root); t.appendChild(pad, to: outer); t.appendChild(inner, to: outer)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(HitTester.hit(snap, at: SIMD2(10, 10), mask: .tap) == 2)       // внутренняя цель
  #expect(HitTester.hit(snap, at: SIMD2(10, 10), mask: .longPress) == 1) // у внутренней нет long press
  #expect(HitTester.hit(snap, at: SIMD2(60, 60), mask: .tap) == 1)
  #expect(HitTester.hit(snap, at: SIMD2(90, 90), mask: .tap) == nil)     // вне outer
  #expect(HitTester.hit(snap, at: SIMD2(10, 10), mask: .drag) == nil)
}

/// Шапка 20 pt и скролл на остаток (80 pt) со строками по 30 pt, у строки k — цель 10 + k.
private func listScene() -> (RenderTree, root: Int32, scroll: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  t.appendChild(t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 20), maxSize: SIMD2(100, 20))), to: root)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  for k in 0..<10 {
    t.appendChild(t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 30), maxSize: SIMD2(100, 30)),
                             paint: PaintProps(hitID: UInt32(10 + k), hitMask: .tap)), to: s)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, s)
}

@Test func hitTestFollowsScrollDeltasAndClip() {
  let (t, root, _) = listScene()
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(HitTester.hit(snap, at: SIMD2(50, 25), mask: .tap) == 10)
  #expect(HitTester.hit(snap, deltas: [SIMD2(0, 45)], at: SIMD2(50, 25), mask: .tap) == 11)  // контент y 50 → строка 1
  #expect(HitTester.hit(snap, deltas: [SIMD2(0, 45)], at: SIMD2(50, 10), mask: .tap) == nil) // шапка: строку режет clip
}

@Test @UIActor func sourceHitTestUsesCurrentOffsets() {
  let scene = Scene(viewport: SIMD2(100, 100), root: .vstack)
  scene.tree.appendChild(scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 20), maxSize: SIMD2(100, 20))), to: scene.root)
  let s = scene.tree.makeScroll(.vertical)
  scene.tree.appendChild(s, to: scene.root)
  for k in 0..<10 {
    scene.tree.appendChild(scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 30), maxSize: SIMD2(100, 30)),
                                               paint: PaintProps(hitID: UInt32(10 + k), hitMask: .tap)), to: s)
  }
  scene.commit()
  #expect(scene.source.hitTest(SIMD2(50, 25), mask: .tap) == 10)
  scene.source.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 45))
  #expect(scene.source.hitTest(SIMD2(50, 25), mask: .tap) == 11)
}
