import Testing
@testable import Blink

private let white = SIMD4<Float>(1, 1, 1, 1)
private func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> RectInstance {
  RectInstance(origin: SIMD2(x, y), size: SIMD2(w, h), color0: white)
}

@Test func groupCollectsItsContentIntoAPixelAlignedLayer() {
  var list = DisplayList()
  list.addRect(rect(0, 0, 100, 100))
  list.pushGroup(opacity: 0.5, blur: 0)
  list.addRect(rect(10.3, 20, 30, 40))
  list.popGroup(scale: 2)
  #expect(list.layers.count == 2 && list.currentLayer == 0)
  // Рамка содержимого (10.3, 20, 30, 40) с запасом 1 pt под AA, по целым пикселям scale 2.
  #expect(list.layers[1].rect == Rect(x: 9, y: 19, width: 32.5, height: 42))
  #expect(list.layers[1].parent == 0 && !list.layers[1].backdrop && list.layers[1].item == 1)
  #expect(list.items.map(\.layer) == [0, 0, 1] && list.items[1].kind == .layer)
  let q = list.quads[Int(list.items[1].index)]
  #expect(q.slot == 1 && q.tint.w == 0.5 && q.origin == SIMD2(9, 19) && q.size == SIMD2(32.5, 42))
}

@Test func blurredGroupPadsItsLayerAndWidensItsClip() {
  var list = DisplayList()
  list.pushClip(Rect(x: 0, y: 0, width: 100, height: 100))
  list.pushGroup(opacity: 1, blur: 4)
  #expect(list.currentClip == Rect(x: -12, y: -12, width: 124, height: 124) && list.currentShape == 0)
  list.addRect(rect(80, 80, 40, 40))
  list.popGroup(scale: 1)
  list.popClip()
  // Содержимое (79, 79)…(112, 112) под раздутым clip'ом, + 3σ = 12, внутри clip'а на push + 12.
  #expect(list.layers[1].rect == Rect(x: 67, y: 67, width: 45, height: 45) && list.layers[1].blur == 4)
}

@Test func nestedGroupGrowsItsParentLayer() {
  var list = DisplayList()
  list.pushGroup(opacity: 1, blur: 0)
  list.pushGroup(opacity: 0.5, blur: 0)
  list.addRect(rect(10, 10, 10, 10))
  list.popGroup(scale: 1)
  list.popGroup(scale: 1)
  #expect(list.layers.map(\.parent) == [-1, 0, 1])
  #expect(list.layers[2].rect == Rect(x: 9, y: 9, width: 12, height: 12) && list.layers[1].rect == list.layers[2].rect)
  #expect(list.items.map(\.layer) == [0, 1, 2])
}

@Test func emptyGroupHasAnEmptyLayer() {
  var list = DisplayList()
  list.pushGroup(opacity: 1, blur: 0)
  list.popGroup(scale: 1)
  #expect(list.layers[1].rect.isEmpty)
}

@Test func groupRestartsTheShapeButKeepsTheScissor() {
  var list = DisplayList()
  let r = Rect(x: 0, y: 0, width: 50, height: 50)
  list.pushClip(r, shape: ShapeClip(frame: r, radii: SIMD4(repeating: 10), screen: .identity))
  list.pushGroup(opacity: 1, blur: 0)
  #expect(list.currentShape == 0 && list.currentClip == r)
  list.addRect(rect(0, 0, 50, 50))
  list.popGroup(scale: 1)
  #expect(list.currentShape == 1)
  #expect(list.quads[Int(list.items[0].index)].shape == 1 && list.rects[0].shape == 0)   // форму несёт композит
  list.popClip()
}

@Test func backdropAddsACaptureLayerAndAComposite() {
  var list = DisplayList()
  list.addRect(rect(0, 0, 100, 100))
  list.addBackdrop(Rect(x: 10, y: 10, width: 20, height: 20), shape: nil, blur: 2, saturation: 1.5, opacity: 0.8, scale: 1)
  #expect(list.layers[1] == DisplayList.Layer(rect: Rect(x: 4, y: 4, width: 32, height: 32), blur: 2, saturation: 1.5,
                                              parent: 0, backdrop: true, item: 1))
  let q = list.quads[Int(list.items[1].index)]
  #expect(q.slot == 1 && q.tint.w == 0.8 && q.origin == SIMD2(10, 10) && q.size == SIMD2(20, 20))
  #expect(q.uv0 == SIMD2(repeating: 0.1875) && q.uv1 == SIMD2(repeating: 0.8125) && q.shape == 0)
  let box = Rect(x: 10, y: 10, width: 20, height: 20)
  list.addBackdrop(box, shape: ShapeClip(frame: box, radii: SIMD4(repeating: 6), screen: .identity),
                   blur: 2, saturation: 1, opacity: 1, scale: 1)
  #expect(list.shapes.count == 2 && list.quads[Int(list.items[2].index)].shape == 1 && list.shapes[1].parent == 0)
  list.pushClip(Rect(x: 0, y: 0, width: 5, height: 5))
  list.addBackdrop(Rect(x: 10, y: 10, width: 5, height: 5), shape: nil, blur: 2, saturation: 1, opacity: 1, scale: 1)
  #expect(list.layers.count == 3)   // вне clip'а — ничего
  list.popClip()
}

@Test func backdropRegionIsBoundedByTheClipAndTheScreen() {
  var list = DisplayList()
  list.pushClip(Rect(x: 0, y: 0, width: 100, height: 100))
  list.addBackdrop(Rect(x: 0, y: -5000, width: 100, height: 20000), shape: nil, blur: 2, saturation: 1, opacity: 1, scale: 1)
  list.popClip()
  #expect(list.layers[1].rect == Rect(x: -6, y: -6, width: 112, height: 112))
  list.screen = Rect(x: 0, y: 0, width: 50, height: 50)
  list.addBackdrop(Rect(x: 0, y: 0, width: 1000, height: 1000), shape: nil, blur: 0, saturation: 1, opacity: 1, scale: 1)
  #expect(list.layers[2].rect == Rect(x: 0, y: 0, width: 50, height: 50))
}

@Test func groupLayerIsBoundedByTheScreen() {
  var list = DisplayList()
  list.screen = Rect(x: 0, y: 0, width: 50, height: 50)
  list.pushGroup(opacity: 0.5, blur: 0)
  list.addRect(RectInstance(origin: .zero, size: SIMD2(500, 500), color0: SIMD4(1, 1, 1, 1)))
  list.popGroup(scale: 1)
  #expect(list.layers[1].rect == Rect(x: 0, y: 0, width: 50, height: 50))
}
