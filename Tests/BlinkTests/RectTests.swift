import Testing
@testable import Blink

@Test func rectIntersectionAndEmptiness() {
  let a = Rect(x: 0, y: 0, width: 10, height: 10)
  #expect(a.intersection(Rect(x: 5, y: 5, width: 10, height: 10)) == Rect(x: 5, y: 5, width: 5, height: 5))
  #expect(a.intersection(Rect(x: 20, y: 20, width: 1, height: 1)).isEmpty)
  #expect(a.intersects(Rect(x: 9, y: 9, width: 1, height: 1)))
  #expect(!a.intersects(Rect(x: 10, y: 0, width: 1, height: 1)))   // касание ребром — не пересечение
  #expect(!a.intersects(Rect(x: 5, y: 5, width: 0, height: 5)))    // нулевая ширина
  #expect(a.intersection(.infinite) == a)
}

@Test func rectOffsetAndAccessors() {
  let r = Rect(x: 1, y: 2, width: 3, height: 4).offset(by: SIMD2(10, 20))
  #expect(r == Rect(origin: SIMD2(11, 22), size: SIMD2(3, 4)))
  #expect(r.maxX == 14 && r.maxY == 26 && r.width == 3 && r.height == 4 && r.x == 11 && r.y == 22)
  #expect(Rect.zero.isEmpty)
}
