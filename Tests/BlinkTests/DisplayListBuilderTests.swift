import Testing
@testable import Blink

private func snapshot(_ paint: PaintProps, opacity: Float = 1,
                      frame: Rect = Rect(x: 1, y: 2, width: 30, height: 40)) -> FrameSnapshot {
  var s = FrameSnapshot()
  s.paint.append(paint)
  s.ops.append(.init(kind: .rect, node: 0, paint: 0, opacity: opacity, frame: frame))
  return s
}

@Test func rectOpBecomesFillInstanceWithOpacityApplied() {
  let s = snapshot(PaintProps(fill: RGBA(r: 1, g: 0, b: 0, a: 0.8), radii: SIMD4(repeating: 4),
                              borderColor: .white, borderWidth: 2), opacity: 0.5)
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 1 && list.items.count == 1)
  let r = list.rects[0]
  #expect(r.origin == SIMD2(1, 2) && r.size == SIMD2(30, 40) && r.radii == SIMD4(repeating: 4))
  #expect(r.color0 == SIMD4(1, 0, 0, 0.4) && r.color1 == r.color0 && r.gradientAxis == 0)
  #expect(r.borderColor == SIMD4(1, 1, 1, 0.5) && r.borderWidth == 2 && r.blur == 0)
}

@Test func shadowIsEmittedBeforeFillAndGradientMapsAxis() {
  let s = snapshot(PaintProps(fill: .white, fill2: .black, gradientAxis: 2,
                              shadowColor: RGBA(r: 0, g: 0, b: 0, a: 0.5), shadowBlur: 3, shadowOffset: SIMD2(0, 2)))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 2)
  #expect(list.rects[0].blur == 3 && list.rects[0].origin == SIMD2(1, 4) && list.rects[0].color0 == SIMD4(0, 0, 0, 0.5))
  #expect(list.rects[1].blur == 0 && list.rects[1].gradientAxis == 2 && list.rects[1].color1 == SIMD4(0, 0, 0, 1))
}

@Test func invisibleFillWithShadowOnlyEmitsShadow() {
  let s = snapshot(PaintProps(shadowColor: .black, shadowBlur: 2))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 1 && list.rects[0].blur == 2)
}

@Test func clipOpsMapToDisplayListClipStack() {
  var s = FrameSnapshot()
  s.paint.append(PaintProps(fill: .white))
  let clip = Rect(x: 10, y: 10, width: 20, height: 20)
  s.ops.append(.init(kind: .pushClip, node: 0, paint: -1, opacity: 1, frame: clip))
  s.ops.append(.init(kind: .rect, node: 1, paint: 0, opacity: 1, frame: Rect(x: 0, y: 0, width: 50, height: 50)))
  s.ops.append(.init(kind: .popClip, node: 0, paint: -1, opacity: 1, frame: clip))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.clips == [.infinite, clip] && list.items[0].clip == 1 && list.currentClip == .infinite)
}

@Test func buildReusesDisplayListCapacity() {
  let s = snapshot(PaintProps(fill: .white))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  let cap = list.rects.capacity
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.capacity == cap && list.rects.count == 1)
}

@Test func snapshotSourceSkipsUnchangedGeneration() {
  let src = SnapshotSource(clearColor: .white)
  var frame = FrameBatches()
  #expect(src.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) == false)   // generation 0 == начальный lastGeneration
  var s = snapshot(PaintProps(fill: .white)); s.generation = 1
  src.publish(s)
  #expect(src.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) == true && frame.rects.count == 1)
  #expect(src.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) == false)
  s.generation = 2; src.publish(s)
  #expect(src.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) == true)
  #expect(src.clearColor == .white)
}
