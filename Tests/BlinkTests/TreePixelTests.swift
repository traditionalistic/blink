import Testing
@testable import Blink

/// Дерево → layout → snapshot → DisplayList → Renderer. box 8x8 красный по центру 16x16 с clipsChildren;
/// внутри padding(top 4) → vstack → зелёный frame 8x8, который торчит вниз за box и обрезается.
@Test func treeRendersThroughSnapshotPipeline() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let box = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(8, 8), maxSize: SIMD2(8, 8)),
                       paint: PaintProps(fill: RGBA(r: 1, g: 0, b: 0), clipsChildren: true))
  let pad = t.makeNode(.padding, layout: LayoutProps(padding: Insets(top: 4)))
  let vs = t.makeNode(.vstack)
  let green = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(8, 8), maxSize: SIMD2(8, 8)),
                         paint: PaintProps(fill: RGBA(r: 0, g: 1, b: 0)))
  t.appendChild(box, to: root); t.appendChild(pad, to: box); t.appendChild(vs, to: pad); t.appendChild(green, to: vs)
  t.layout(root: root, constraints: .tight(SIMD2(16, 16)))
  #expect(t.frames[Int(box)].origin == SIMD2(4, 4))

  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(16, 16), into: &snap)
  let px = try PixelHarness.render(size: (16, 16)) { list in DisplayListBuilder.build(snap, into: &list) }
  #expect(near(px[2, 2], 0, 0, 0))
  #expect(near(px[5, 5], 255, 0, 0))
  #expect(near(px[5, 10], 0, 255, 0))
  #expect(near(px[5, 13], 0, 0, 0))     // зелёный торчит вниз, но обрезан clip'ом box
  #expect(near(px[13, 13], 0, 0, 0))
}
