import Testing
import Foundation
@testable import Blink

private struct Label: View, Equatable {
  var body: some View { Text("x") }
}

@Test @UIActor func textNodeGetsEnvironmentFontAndColorAndLineLimit() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Text("hi").lineLimit(2).font(Font(size: 30, weight: 700)).foregroundColor(RGBA(r: 1, g: 0, b: 0)), under: root)
  let n = r.tree.children(of: root)[0]
  #expect(r.tree.nodes[Int(n)].kind == .text)
  let t = r.tree.texts[Int(r.tree.nodes[Int(n)].payload)].props
  #expect(t.string == "hi" && t.font == Font(size: 30, weight: 700) && t.maxLines == 2)
  #expect(r.tree.paint[Int(n)].fill == RGBA(r: 1, g: 0, b: 0) && r.tree.count == 2)   // Text — одна нода, модификаторы — без нод
}

@Test @UIActor func defaultTextUsesEnvironmentDefaults() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Text("a"), under: root)
  let n = r.tree.children(of: root)[0]
  #expect(r.tree.texts[Int(r.tree.nodes[Int(n)].payload)].props == TextProps("a") && r.tree.paint[Int(n)].fill == .white)
}

@Test @UIActor func fontChangeUpdatesTextUnderEquatableScope() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Label().font(Font(size: 10)), under: root)
  let n = r.tree.children(of: root)[0]
  r.tree.layout(root: root, constraints: .loose(SIMD2(100, 100)))
  let small = r.tree.frames[Int(n)].size
  r.setRoot(Label().font(Font(size: 20)), under: root)                    // Label равен старому, но окружение изменилось
  #expect(r.tree.children(of: root)[0] == n && r.tree.isDirty(n))
  #expect(r.tree.texts[Int(r.tree.nodes[Int(n)].payload)].props.font == Font(size: 20))
  r.tree.layout(root: root, constraints: .loose(SIMD2(100, 100)))
  #expect(r.tree.frames[Int(n)].size.y > small.y)
  r.setRoot(Label().font(Font(size: 20)), under: root)                    // то же окружение → ничего не грязнится
  #expect(!r.tree.isDirty(n))
}

@Test @UIActor func stringChangeReplacesPropsInPlace() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Text("a"), under: root)
  let n = r.tree.children(of: root)[0]
  r.setRoot(Text("b"), under: root)
  #expect(r.tree.children(of: root)[0] == n && r.tree.texts[Int(r.tree.nodes[Int(n)].payload)].props.string == "b" && r.tree.count == 2)
}

@Test @UIActor func imageViewCreatesImageNodeWithPayload() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Image(data: Data([1, 2, 3])).scaledToFit().frame(width: 10, height: 10), under: root)
  let frame = r.tree.children(of: root)[0]
  let n = r.tree.children(of: frame)[0]
  #expect(r.tree.nodes[Int(n)].kind == .image)
  let (id, fit) = ImagePayload.decode(r.tree.nodes[Int(n)].payload)
  #expect(fit && ImageRegistry.shared.source(id) == .data(Data([1, 2, 3])))
  r.setRoot(Image(data: Data([1, 2, 3])).frame(width: 10, height: 10), under: root)
  #expect(ImagePayload.decode(r.tree.nodes[Int(n)].payload) == (id, false))
}

@Test @UIActor func sceneCommitPublishesGlyphQuads() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  let scene = Scene(viewport: SIMD2(200, 100))
  scene.setContent(VStack { Text("Hello"); Rectangle(fill: .white).frame(width: 10, height: 10) })
  #expect(scene.commit())
  var frame = FrameBatches()
  #expect(scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, scale: 2, glyphs: atlas)))
  #expect(frame.quads.count == 5 && frame.rects.count == 1 && frame.quads.allSatisfy { $0.slot == atlas.slot })
}
