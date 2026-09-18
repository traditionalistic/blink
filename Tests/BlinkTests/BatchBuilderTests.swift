import Testing
@testable import Blink

private func rect(_ a: Float = 1, radius: Float = 0) -> RectInstance {
  RectInstance(origin: .zero, size: SIMD2(10, 10), radii: SIMD4(repeating: radius), color0: SIMD4(1, 0, 0, a))
}

@Test func opaqueRectsSortedFrontToBackTransparentKeepPainterOrder() {
  var list = DisplayList()
  list.addRect(rect())              // k0 opaque, задний
  list.addRect(rect(0.5))           // k1 transparent
  list.addRect(rect())              // k2 opaque, передний
  list.addRect(rect(1, radius: 4))  // k3 transparent (скругление требует AA)
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)

  #expect(out.opaque.count == 1)
  #expect(out.opaque[0] == Batch(kind: .rect, start: 0, count: 2, clip: 0))
  #expect(out.rects[0].depth < out.rects[1].depth)          // k2 раньше k0
  #expect(out.rects[0].depth == Float(4 - 2) / 5)
  #expect(out.transparent.count == 1)
  #expect(out.transparent[0] == Batch(kind: .rect, start: 2, count: 2, clip: 0))
  #expect(out.rects[2].depth == Float(4 - 1) / 5 && out.rects[3].depth == Float(4 - 3) / 5)
}

@Test func transparentBatchesBreakOnKindAndClip() {
  var list = DisplayList()
  list.addRect(rect(0.5))
  list.addQuad(QuadInstance(origin: .zero, size: SIMD2(1, 1), slot: 0))
  list.addQuad(QuadInstance(origin: .zero, size: SIMD2(1, 1), slot: 7))
  list.pushClip(ClipRect(x: 0, y: 0, width: 5, height: 5))
  list.addQuad(QuadInstance(origin: .zero, size: SIMD2(1, 1), slot: 0))
  list.popClip()
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)
  #expect(out.transparent.map(\.kind) == [.rect, .quad, .quad])
  #expect(out.transparent.map(\.count) == [1, 2, 1])
  #expect(out.transparent.map(\.clip) == [0, 0, 1])
}

@Test func itemsUnderEmptyClipAreCulled() {
  var list = DisplayList()
  list.pushClip(ClipRect(x: 0, y: 0, width: 0, height: 10))
  list.addRect(rect())
  list.popClip()
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)
  #expect(out.rects.isEmpty && out.opaque.isEmpty && out.transparent.isEmpty)
}

@Test func buildReusesCapacity() {
  var list = DisplayList()
  for _ in 0..<1000 { list.addRect(rect()) }
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)
  let rectsCap = out.rects.capacity, opaqueCap = out.opaque.capacity
  let keysCap = out.opaqueKeys.capacity, sortedCap = out.opaqueSorted.capacity, startsCap = out.clipStarts.capacity
  BatchBuilder.build(list, into: &out)
  #expect(out.rects.capacity == rectsCap && out.rects.count == 1000)
  #expect(out.opaque.capacity == opaqueCap)
  #expect(out.opaqueKeys.capacity == keysCap)
  #expect(out.opaqueSorted.capacity == sortedCap)
  #expect(out.clipStarts.capacity == startsCap)
}

@Test func opaqueBatchesGroupByClipFrontToBack() {
  var list = DisplayList()
  list.pushClip(ClipRect(x: 0, y: 0, width: 100, height: 100))   // clip 1
  list.addRect(rect())                                           // k0
  list.addRect(rect())                                           // k1
  list.popClip()
  list.pushClip(ClipRect(x: 0, y: 0, width: 50, height: 50))      // clip 2
  list.addRect(rect())                                           // k2
  list.popClip()
  list.addRect(rect())                                           // k3, clip 0
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)

  #expect(out.opaque.map(\.clip) == [0, 1, 2])
  #expect(out.opaque.map(\.count) == [1, 2, 1])
  let one = Int(out.opaque[1].start)
  #expect(out.rects[one].depth < out.rects[one + 1].depth)   // внутри clip: front-to-back
}

@Test func buildEmptyListProducesEmptyBatches() {
  var out = FrameBatches()
  BatchBuilder.build(DisplayList(), into: &out)
  #expect(out.rects.isEmpty && out.quads.isEmpty)
  #expect(out.opaque.isEmpty && out.transparent.isEmpty)
  #expect(out.clips == [.infinite])
}
