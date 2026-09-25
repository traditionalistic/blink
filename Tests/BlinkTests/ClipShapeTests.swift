import Testing
@testable import Blink

private struct Card: View {
  var shape: ClipShape
  var angle: Float = 0
  var body: some View {
    ZStack(alignment: .topLeading) {
      Rectangle(fill: .white).frame(width: 40, height: 40)
    }
    .frame(width: 40, height: 40)
    .clipShape(shape)
    .rotationEffect(.degrees(angle))
    .offset(x: 10, y: 10)
  }
}

@UIActor private func snapshot(_ v: some View) -> FrameSnapshot {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

@Test @UIActor func roundedClipCarriesItsShapeIntoTheSnapshot() {
  let snap = snapshot(Card(shape: .roundedRect(cornerRadius: 8)))
  let push = snap.ops.first { $0.kind == .pushClip }!
  #expect(push.paint == 0 && snap.clipShapes.count == 1)
  #expect(snap.clipShapes[0].radii == SIMD4(repeating: 8) && snap.clipShapes[0].frame == Rect(x: 10, y: 10, width: 40, height: 40))
}

@Test @UIActor func plainClipHasNoShapeButARotatedOneDoes() {
  #expect(snapshot(Card(shape: .rect)).ops.first { $0.kind == .pushClip }!.paint == -1)
  let rotated = snapshot(Card(shape: .rect, angle: 30))
  let push = rotated.ops.first { $0.kind == .pushClip }!
  #expect(push.paint == 0 && rotated.clipShapes[0].radii == .zero && rotated.clipShapes[0].transform != 0)
}

@Test @UIActor func displayListStampsTheShapeAndInvertsTheScreenTransform() {
  var list = DisplayList()
  DisplayListBuilder.build(snapshot(Card(shape: .roundedRect(cornerRadius: 8))), into: &list)
  #expect(list.shapes.count == 2 && list.rects.allSatisfy { $0.shape == 1 })   // белый квадрат касается углов формы
  #expect(list.shapes[1].inverse.apply(SIMD2(11, 11)) == SIMD2(1, 1) && list.shapes[1].size == SIMD2(40, 40))
  var plain = DisplayList()
  DisplayListBuilder.build(snapshot(Card(shape: .rect)), into: &plain)
  #expect(plain.shapes.count == 1 && plain.rects.allSatisfy { $0.shape == 0 })
}

@Test @UIActor func capsuleAndCornerRadiusMapToRadii() {
  #expect(ClipShape.capsule.radii == SIMD4(repeating: 1e5) && ClipShape.rect.radii == .zero)
  let snap = snapshot(Rectangle(fill: .white).frame(width: 20, height: 20).cornerRadius(6))
  #expect(snap.clipShapes.first?.radii == SIMD4(repeating: 6))
}

@Test @UIActor func roundedClipRendersRoundCorners() throws {
  let snap = snapshot(Card(shape: .roundedRect(cornerRadius: 20)))
  let p = try PixelHarness.render(size: (100, 100)) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(p[11, 11].r < 10 && p[30, 30].r > 245 && p[30, 11].r > 200)   // угол срезан, центр и середина стороны — белые
}
