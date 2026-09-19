import Testing
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), blue = RGBA(r: 0, g: 0, b: 1)

private struct Screen: View {
  var body: some View {
    HStack(alignment: .bottom, spacing: 4) {
      Rectangle(fill: red).frame(width: 10, height: 10)
      Spacer()
      ZStack(alignment: .topLeading) { Rectangle(fill: blue) }
        .padding(3).opacity(0.5).clipped().flexGrow(2)
    }
  }
}

@Test @UIActor func primitivesMapToNodesAndProps() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  let h = r.tree.children(of: root)[0]
  #expect(r.tree.nodes[Int(h)].kind == .hstack && r.tree.layoutProps[Int(h)].spacing == 4 && r.tree.layoutProps[Int(h)].alignment == SIMD2(0, 1))
  let kids = r.tree.children(of: h)
  #expect(kids.map { r.tree.nodes[Int($0)].kind } == [.frame, .spacer, .frame])
  #expect(r.tree.layoutProps[Int(kids[0])].minSize == SIMD2(10, 10) && r.tree.layoutProps[Int(kids[0])].maxSize == SIMD2(10, 10))
  #expect(r.tree.nodes[Int(r.tree.children(of: kids[0])[0])].kind == .rect)
  #expect(r.tree.layoutProps[Int(kids[1])].flexGrow == 1)
  #expect(r.tree.layoutProps[Int(kids[2])].flexGrow == 2)
  // модификаторы снаружи внутрь: frame(flexGrow) → zstack(clipped) → zstack(opacity) → padding → zstack(alignment) → rect
  let clip = r.tree.children(of: kids[2])[0]
  #expect(r.tree.nodes[Int(clip)].kind == .zstack && r.tree.paint[Int(clip)].clipsChildren)
  let op = r.tree.children(of: clip)[0]
  #expect(r.tree.paint[Int(op)].opacity == 0.5 && !r.tree.paint[Int(op)].isVisible)
  let pad = r.tree.children(of: op)[0]
  #expect(r.tree.nodes[Int(pad)].kind == .padding && r.tree.layoutProps[Int(pad)].padding == Insets(all: 3))
  let z = r.tree.children(of: pad)[0]
  #expect(r.tree.nodes[Int(z)].kind == .zstack && r.tree.layoutProps[Int(z)].alignment == .zero)
  #expect(r.tree.paint[Int(r.tree.children(of: z)[0])].fill == blue)
  // и раскладывается: spacing 4 × 2 = 8, frame 10 → свободно 82, spacer 1 : frame 2
  r.tree.layout(root: root, constraints: .tight(SIMD2(100, 50)))
  #expect(r.tree.frames[Int(kids[0])].size == SIMD2(10, 10))
  #expect(abs(r.tree.frames[Int(kids[1])].size.x + r.tree.frames[Int(kids[2])].size.x - 82) < 0.001)
  #expect(abs(r.tree.frames[Int(kids[2])].size.x - Float(82) * 2 / 3) < 0.001)
  #expect(r.tree.frames[Int(kids[0])].origin.y == 40)     // bottom alignment: 50 - 10
}

@Test @UIActor func zstackAlignmentAndFrameBounds() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  // ZStack под loose-constraints корня ужимается до объединения детей (Flutter/SwiftUI): большой rect задаёт
  // размер 100×100, маленький встаёт по .bottomTrailing в (80, 80); frame(min/max) ограничивает ребёнка.
  r.setRoot(ZStack(alignment: .bottomTrailing) {
    Rectangle(fill: red).frame(width: 100, height: 100)
    Rectangle(fill: blue).frame(minWidth: 5, maxWidth: 20, minHeight: 5, maxHeight: 20)
  }, under: root)
  let z = r.tree.children(of: root)[0]
  #expect(r.tree.layoutProps[Int(z)].alignment == SIMD2(1, 1))
  let kids = r.tree.children(of: z)
  #expect(r.tree.layoutProps[Int(kids[1])].minSize == SIMD2(5, 5) && r.tree.layoutProps[Int(kids[1])].maxSize == SIMD2(20, 20))
  r.tree.layout(root: root, constraints: .tight(SIMD2(200, 200)))
  #expect(r.tree.frames[Int(z)].size == SIMD2(100, 100))
  #expect(r.tree.frames[Int(kids[1])].size == SIMD2(20, 20) && r.tree.frames[Int(kids[1])].origin == SIMD2(80, 80))
}
