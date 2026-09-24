import Testing
@testable import Blink

private func close(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool { abs(a.x - b.x) < 1e-4 && abs(a.y - b.y) < 1e-4 }

@Test func affineAppliesComposesInvertsAndBounds() throws {
  let box = Rect(x: 10, y: 10, width: 20, height: 20)
  let a = Transform2D(scale: SIMD2(2, 2)).affine(in: box)                // вокруг центра (20, 20)
  #expect(a.apply(SIMD2(10, 10)) == SIMD2(0, 0) && a.apply(SIMD2(20, 20)) == SIMD2(20, 20))
  #expect(a.bounds(box) == Rect(x: 0, y: 0, width: 40, height: 40))
  let r = Transform2D(rotation: .pi / 2, anchor: .zero).affine(in: Rect(x: 0, y: 0, width: 10, height: 10))
  #expect(close(r.apply(SIMD2(10, 0)), SIMD2(0, 10)))                   // по часовой при оси y вниз
  let inv = try #require(a.inverted())
  #expect(close(inv.apply(a.apply(SIMD2(3, 7))), SIMD2(3, 7)))
  let both = r.concatenating(a)                                          // сначала масштаб, потом поворот
  #expect(close(both.apply(SIMD2(10, 10)), r.apply(a.apply(SIMD2(10, 10)))))
  #expect(Transform2D(scale: .zero).affine(in: box).inverted() == nil)
  #expect(Transform2D.identity.isIdentity && Transform2D(anchor: .zero).isIdentity && !Transform2D(rotation: 0.1).isIdentity)
}

@Test func transformAnimatesScaleAndRotationAndWritesAnchorAtOnce() {
  var t = RenderTree()
  let n = t.makeNode(.rect)
  #expect(t.transforms[Int(n)] == .identity)
  let target = Transform2D(scale: SIMD2(2, 2), rotation: 1, anchor: .zero)
  t.setTransform(n, target, animation: .linear(duration: 1), time: 0)
  #expect(t.transforms[Int(n)].anchor == .zero && t.transforms[Int(n)].scale == SIMD2(1, 1))   // едет от presentation
  #expect(t.modelTransform(n) == target && t.isAnimating)
  t.tickAnimations(at: 0.5)
  #expect(abs(t.transforms[Int(n)].scale.x - 1.5) < 1e-4 && abs(t.transforms[Int(n)].rotation - 0.5) < 1e-4)
  t.tickAnimations(at: 1)
  #expect(t.transforms[Int(n)] == target && !t.isAnimating)
  let g = t.paintGeneration
  t.setTransform(n, target)                                                // та же модель — no-op
  #expect(t.paintGeneration == g)
  t.setTransform(n, .identity)
  #expect(t.transforms[Int(n)] == .identity && t.paintGeneration == g + 1)
}

@Test func freedSlotStartsWithIdentityTransform() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let n = t.makeNode(.rect)
  t.appendChild(n, to: root)
  t.setTransform(n, Transform2D(rotation: 1), animation: .linear(duration: 1), time: 0)
  t.removeSubtree(n)
  #expect(!t.isAnimating)
  let m = t.makeNode(.rect)
  #expect(m == n && t.transforms[Int(m)] == .identity)
}
