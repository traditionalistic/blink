import Testing
@testable import Blink

/// Вертикальный скролл на весь viewport 100×100, контент — 60 полос по 50 pt. Offset UIActor 1000: видимо
/// [1000, 1100), snapshot держит ±2 экрана → [800, 1300) → полосы 16…25.
@Test func scrollSnapshotCullsAroundUIActorOffsetWithOverscan() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  var bars: [Int32] = []
  for _ in 0..<60 {
    let b = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)), paint: PaintProps(fill: .white))
    t.appendChild(b, to: s); bars.append(b)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 1000))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.map(\.kind) == [.pushClip, .pushScroll] + Array(repeating: .rect, count: 10) + [.popScroll, .popClip])
  let rects = snap.ops.filter { $0.kind == .rect }
  #expect(rects.first!.node == bars[16] && rects.last!.node == bars[25])
  #expect(rects.first!.frame.origin == SIMD2(0, 800))                  // op-пространство ScrollView = контент (anchor 0)
  #expect(snap.ops[0].frame == Rect(x: 0, y: 0, width: 100, height: 100))
  let info = snap.scrolls[0]
  #expect(snap.scrolls.count == 1 && info.id == t.scroll(s).id && info.offset == SIMD2(0, 1000) && info.parent == -1)
  #expect(info.contentSize == SIMD2(100, 3000) && info.origin == .zero && info.anchor == .zero)
  #expect(info.delta(SIMD2(0, 1010)) == SIMD2(0, 1010))
}

/// List: строки 10..<13 по 30 pt, base 440; op-кадры строк — от base, anchor = base; offset UIActor 450.
@Test func listRowsAreSnapshottedRelativeToWindowBase() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  let l = t.makeList(count: 100_000, estimate: 44)
  t.appendChild(s, to: root); t.appendChild(l, to: s)
  for _ in 0..<3 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 30), maxSize: SIMD2(.infinity, 30)), paint: PaintProps(fill: .white))
    t.appendChild(r, to: l)
  }
  t.setListWindow(l, first: 10, built: 3)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 450))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.filter { $0.kind == .rect }.map(\.frame.origin.y) == [0, 30, 60])
  #expect(snap.scrolls[0].anchor == SIMD2(0, 440) && snap.scrolls[0].delta(SIMD2(0, 450)) == SIMD2(0, 10))
  #expect(snap.scrolls[0].contentSize.y == Float(4_400_000 - 44 * 3 + 90))
}

/// Горизонтальный скролл внутри вертикального: parent — индекс внешнего, origin — в координатах его контента.
@Test func nestedScrollReportsParentAndOriginInParentContent() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let outer = t.makeScroll(.vertical)
  let spacer = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 70), maxSize: SIMD2(100, 70)))
  let box = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 40), maxSize: SIMD2(.infinity, 40)))
  let inner = t.makeScroll(.horizontal)
  let wide = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(300, 40), maxSize: SIMD2(300, 40)), paint: PaintProps(fill: .white))
  t.appendChild(outer, to: root)
  t.appendChild(spacer, to: outer); t.appendChild(box, to: outer)
  t.appendChild(inner, to: box); t.appendChild(wide, to: inner)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(outer, SIMD2(0, 30))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.scrolls.count == 2 && snap.scrolls[1].parent == 0 && snap.scrolls[1].axis == .horizontal)
  #expect(snap.scrolls[1].origin == SIMD2(0, 70))                        // в контенте внешнего, не на экране (там 40)
  #expect(snap.scrolls[1].frame == Rect(x: 0, y: 70, width: 100, height: 40))
  #expect(snap.scrolls[1].contentSize == SIMD2(300, 40))
  #expect(snap.ops.map(\.kind) == [.pushClip, .pushScroll, .pushClip, .pushScroll, .rect, .popScroll, .popClip, .popScroll, .popClip])
}

@Test func hitTargetsBecomeHitOpsWithinClip() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let a = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(40, 40), maxSize: SIMD2(40, 40)),
                     paint: PaintProps(hitID: 7, hitMask: [.tap, .drag]))
  let gap = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 200), maxSize: SIMD2(10, 200)))
  let far = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 10), maxSize: SIMD2(10, 10)),
                       paint: PaintProps(hitID: 8, hitMask: .tap))
  t.appendChild(a, to: root); t.appendChild(gap, to: root); t.appendChild(far, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.map(\.kind) == [.hit])                                // без заливки — только hit-op; far вне экрана
  #expect(snap.hits == [FrameSnapshot.HitTarget(id: 7, mask: [.tap, .drag], end: 1)])   // end — сразу за своим hit-op'ом
  #expect(snap.ops[0].frame == Rect(x: 0, y: 0, width: 40, height: 40) && snap.ops[0].paint == 0)
  #expect(MemoryLayout<PaintProps>.stride == 144)   // trimFrom/trimTo (решение контроллера, план 17)
}

@Test func scrollGeometryIgnoresOffsetAndAnchor() {
  var a = FrameSnapshot.ScrollInfo(id: 1, axis: .vertical, parent: -1, frame: Rect(x: 0, y: 0, width: 10, height: 10),
                                   origin: .zero, contentSize: SIMD2(10, 100), anchor: .zero, offset: .zero)
  var b = a
  b.offset = SIMD2(0, 50); b.anchor = SIMD2(0, 40)
  #expect(a.sameGeometry(b) && FrameSnapshot.ScrollInfo.sameGeometry([a], [b]))
  a.contentSize.y = 120
  #expect(!a.sameGeometry(b) && !FrameSnapshot.ScrollInfo.sameGeometry([a], [b]) && !FrameSnapshot.ScrollInfo.sameGeometry([a], []))
}
