import Testing
@testable import Blink

private func opaque(_ r: Float, _ g: Float, _ b: Float) -> PaintProps { PaintProps(fill: RGBA(r: r, g: g, b: b)) }

/// root (vstack, opacity 0.5) 100x100:
///   a  — frame 100x30, красный
///   bf — frame 100x30, синий, clipsChildren
///     b — vstack без paint
///       c — frame 100x60, зелёный (торчит за bf вниз на 30)
private func makeTree() -> (t: RenderTree, root: Int32, a: Int32, bf: Int32, c: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.vstack, paint: PaintProps(opacity: 0.5))
  let a = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 30), maxSize: SIMD2(100, 30)), paint: opaque(1, 0, 0))
  let bf = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 30), maxSize: SIMD2(100, 30)),
                      paint: PaintProps(fill: RGBA(r: 0, g: 0, b: 1), clipsChildren: true))
  let b = t.makeNode(.vstack)
  let c = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 60), maxSize: SIMD2(100, 60)), paint: opaque(0, 1, 0))
  t.appendChild(a, to: root); t.appendChild(bf, to: root); t.appendChild(b, to: bf); t.appendChild(c, to: b)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, a, bf, c)
}

@Test func snapshotEmitsVisibleRectsInPainterOrderWithAbsoluteFrames() {
  let m = makeTree()
  var s = FrameSnapshot()
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.map(\.kind) == [.rect, .rect, .pushClip, .rect, .popClip])
  #expect(s.ops.map(\.node) == [m.a, m.bf, m.bf, m.c, m.bf])
  #expect(s.ops[0].frame == Rect(x: 0, y: 0, width: 100, height: 30))
  #expect(s.ops[2].frame == Rect(x: 0, y: 30, width: 100, height: 30))
  #expect(s.ops[3].frame == Rect(x: 0, y: 30, width: 100, height: 60))    // c торчит за bf: обрежет scissor на render thread
  #expect(s.ops.map(\.opacity) == [0.5, 0.5, 0.5, 0.5, 0.5])
  #expect(s.paint.count == 3 && s.paint[Int(s.ops[3].paint)].fill == RGBA(r: 0, g: 1, b: 0))
  #expect(s.ops[2].paint == -1 && s.ops[4].paint == -1 && s.viewport == SIMD2(100, 100))
}

@Test func snapshotCullsOutsideViewportAndEmptyClips() {
  let m = makeTree()
  var s = FrameSnapshot()
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 20), into: &s)   // виден только верх a
  #expect(s.ops.map(\.node) == [m.a])   // bf вне viewport → clip пуст → поддерево пропущено, push/pop нет
}

@Test func snapshotSkipsZeroOpacitySubtreeAndMultipliesOpacity() {
  var m = makeTree()
  var s = FrameSnapshot()
  m.t.setPaint(m.bf, PaintProps(opacity: 0, clipsChildren: true))
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.map(\.node) == [m.a])

  m.t.setPaint(m.root, PaintProps(opacity: 0.25))
  m.t.setPaint(m.bf, PaintProps(fill: RGBA(r: 0, g: 0, b: 1, a: 0.5), opacity: 0.5))   // без clip → без push/pop
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.map(\.node) == [m.a, m.bf, m.c])
  #expect(s.ops.map(\.opacity) == [0.25, 0.125, 0.125])
}

/// outer (zstack, clipsChildren) 50x50, viewport 100x100:
///   inner — frame 40x40, clipsChildren, смещён alignment×3 в (30,30): торчит за outer вправо-вниз на 20
///     leaf — rect, непрозрачный, заполняет inner
private func makeNestedClipTree() -> (t: RenderTree, outer: Int32, inner: Int32, leaf: Int32) {
  var t = RenderTree()
  let outer = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(3, 3)), paint: PaintProps(clipsChildren: true))
  let inner = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(40, 40), maxSize: SIMD2(40, 40)),
                         paint: PaintProps(clipsChildren: true))
  let leaf = t.makeNode(.rect, paint: opaque(0, 1, 1))
  t.appendChild(leaf, to: inner); t.appendChild(inner, to: outer)
  t.layout(root: outer, constraints: .tight(SIMD2(50, 50)))
  return (t, outer, inner, leaf)
}

@Test func snapshotNestedClipPushesIntersectedRectNotOwnFrame() {
  let m = makeNestedClipTree()
  var s = FrameSnapshot()
  SnapshotBuilder.build(m.t, root: m.outer, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.map(\.kind) == [.pushClip, .pushClip, .rect, .popClip, .popClip])
  #expect(s.ops.map(\.node) == [m.outer, m.inner, m.leaf, m.inner, m.outer])
  #expect(s.ops[0].frame == Rect(x: 0, y: 0, width: 50, height: 50))     // outer frame ∩ viewport
  #expect(s.ops[1].frame == Rect(x: 30, y: 30, width: 20, height: 20))   // outer clip ∩ inner frame(30,30,40,40), не сам frame ноды
}

/// root (zstack) 100x100, alignment×10.5 выносит лист 90x90 в (105,105) — целиком за viewport, на 5 pt.
private func makeOffscreenLeafTree(_ paint: PaintProps) -> (t: RenderTree, root: Int32, leaf: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(10.5, 10.5)))
  let leaf = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(90, 90), maxSize: SIMD2(90, 90)), paint: paint)
  t.appendChild(leaf, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, leaf)
}

@Test func snapshotKeepsOffscreenNodeWhoseShadowBleedsIntoClip() {
  var s = FrameSnapshot()
  let shadowed = makeOffscreenLeafTree(PaintProps(fill: RGBA(r: 1, g: 0, b: 0), shadowColor: .black,
                                                  shadowBlur: 3, shadowOffset: SIMD2(-4, -4)))
  SnapshotBuilder.build(shadowed.t, root: shadowed.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.map(\.node) == [shadowed.leaf])   // blur 3 + |offset| 4 = 7 > 5 pt зазора
  // frame op'а голый, раздутие только для culling. map, а не ops[0]: пустой массив должен дать падение, а не крэш.
  #expect(s.ops.map(\.frame) == [Rect(x: 105, y: 105, width: 90, height: 90)])

  let plain = makeOffscreenLeafTree(PaintProps(fill: RGBA(r: 1, g: 0, b: 0)))
  SnapshotBuilder.build(plain.t, root: plain.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.isEmpty)   // тот же лист без тени — culling
}

@Test func snapshotBuildKeepsCapacity() {
  let m = makeTree()
  var s = FrameSnapshot()
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  let opsCap = s.ops.capacity, paintCap = s.paint.capacity
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.capacity == opsCap && s.paint.capacity == paintCap && s.ops.count == 5)
}

@Test func snapshotEmitsTextRunsAndSkipsInvisibleText() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let a = t.makeText(TextProps("hi"), paint: PaintProps(fill: .white)); t.appendChild(a, to: root)
  let b = t.makeText(TextProps("hidden"), paint: PaintProps(fill: .clear)); t.appendChild(b, to: root)
  let c = t.makeText(TextProps("far"), paint: PaintProps(fill: .white)); t.appendChild(c, to: root)
  t.appendChild(t.makeNode(.image), to: root)                   // без payload — не эмитит op, как .text без payload
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.frames[Int(c)].origin = SIMD2(500, 500)                    // за viewport'ом — culling
  var s = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.count == 1 && s.ops[0].kind == .text)
  #expect(s.texts.count == 1 && s.texts[0].shaped === t.texts[Int(t.nodes[Int(a)].payload)].shaped && s.texts[0].color == .white)
  #expect(s.ops[0].paint == 0)
  #expect(s.paint.isEmpty)                                            // текст и картинка не рисуют свой rect
}

/// Выравнивание в рамке шире блока (решение 3 плана 15): `.center` сдвигает op `.text` на (frame.size.x − W)/2,
/// как прежний RTL-сдвиг (случай k = 1) — обобщённая формула `k` из `TextProps.alignment`/`.rightToLeft`.
@Test func centerAlignedTextIsCenteredInsideAWiderFrame() throws {
  var t = RenderTree()
  let text = t.makeText(TextProps("hi", alignment: .center))
  t.layout(root: text, constraints: .tight(SIMD2(200, 100)))
  var s = FrameSnapshot()
  SnapshotBuilder.build(t, root: text, viewport: SIMD2(200, 100), into: &s)
  let op = try #require(s.ops.first { $0.kind == .text })
  let shaped = s.texts[Int(op.paint)].shaped
  #expect(shaped.size.x < 200)                                        // блок уже рамки — сдвиг применим
  #expect(abs(op.frame.origin.x - (200 - shaped.size.x) / 2) <= 0.5)
}
