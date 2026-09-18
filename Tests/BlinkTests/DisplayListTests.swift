import Testing
@testable import Blink

@Test func clipIntersectionAndEmpty() {
  let a = ClipRect(x: 0, y: 0, width: 10, height: 10)
  let b = ClipRect(x: 5, y: 5, width: 10, height: 10)
  #expect(a.intersection(b) == ClipRect(x: 5, y: 5, width: 5, height: 5))
  #expect(a.intersection(ClipRect(x: 20, y: 20, width: 1, height: 1)).isEmpty)
  #expect(a.intersection(.infinite) == a)
}

@Test func displayListRecordsItemsInPainterOrderWithClipIndex() {
  var list = DisplayList()
  list.addRect(RectInstance(origin: .zero, size: SIMD2(1, 1), color0: SIMD4(1, 0, 0, 1)))
  list.pushClip(ClipRect(x: 0, y: 0, width: 10, height: 10))
  list.pushClip(ClipRect(x: 5, y: 5, width: 10, height: 10))
  list.addQuad(QuadInstance(origin: .zero, size: SIMD2(1, 1), slot: 3))
  list.popClip()
  list.addRect(RectInstance(origin: .zero, size: SIMD2(2, 2), color0: SIMD4(0, 1, 0, 1)))
  list.popClip()

  #expect(list.items.map(\.kind) == [.rect, .quad, .rect])
  #expect(list.items.map(\.index) == [0, 0, 1])
  #expect(list.items.map(\.clip) == [0, 2, 1])
  #expect(list.clips[0] == .infinite)
  #expect(list.clips[2] == ClipRect(x: 5, y: 5, width: 5, height: 5))
  #expect(list.currentClip == .infinite)
}

@Test func displayListResetKeepsCapacity() {
  var list = DisplayList()
  for _ in 0..<100 { list.addRect(RectInstance(origin: .zero, size: .zero, color0: .zero)) }
  let cap = list.rects.capacity
  list.reset()
  #expect(list.rects.isEmpty && list.items.isEmpty && list.clips.count == 1)
  #expect(list.rects.capacity == cap)
}
