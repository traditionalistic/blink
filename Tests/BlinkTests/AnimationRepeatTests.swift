import Testing
@testable import Blink

private let from = SIMD4<Float>(0, 0, 0, 0), to = SIMD4<Float>(10, 0, 0, 0)

@Test func delayHoldsTheStartValue() {
  let a = Animation.linear(duration: 1).delay(0.5)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 0.25) == from)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 1).x == 5)
  #expect(!a.isSettled(from: from, to: to, velocity: .zero, at: 1.4))
  #expect(a.isSettled(from: from, to: to, velocity: .zero, at: 1.5))
}

@Test func repeatCountAutoreversesAndSettlesAfterAllCycles() {
  let a = Animation.linear(duration: 1).repeatCount(3, autoreverses: true)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 0.25).x == 2.5)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 1.25).x == 7.5)    // обратный ход
  #expect(a.value(from: from, to: to, velocity: .zero, at: 2.25).x == 2.5)
  #expect(!a.isSettled(from: from, to: to, velocity: .zero, at: 2.9))
  #expect(a.isSettled(from: from, to: to, velocity: .zero, at: 3))
}

@Test func repeatWithoutAutoreverseRestartsFromTheStart() {
  let a = Animation.linear(duration: 1).repeatCount(2, autoreverses: false)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 1.25).x == 2.5)
}

/// Fix round 1, I1: окно центральной разности вокруг скачка немirror-повтора (t == k·d) не даёт всплеск ~(to−from)/
/// derivativeStep — односторонняя разность внутри своего прохода держит скорость около истинной 10/с.
@Test func velocityNearANonAutoreverseResetStaysFiniteInsteadOfSpiking() {
  let a = Animation.linear(duration: 1).repeatCount(3, autoreverses: false)
  #expect(abs(a.velocity(from: from, to: to, velocity: .zero, at: 1.0 - 0.0005).x - 10) < 1)
  #expect(abs(a.velocity(from: from, to: to, velocity: .zero, at: 1.0 + 0.0005).x - 10) < 1)
}

/// Решение M1 финальной волны плана 14: у пружины с задержкой скорость бралась в t − 2·delay — критическая оседала на
/// delay позже. Теперь — в пределах кадра (1/120 с) от той же пружины без задержки, сдвинутой на delay.
@Test func aDelayedSpringSettlesWhenTheSameSpringWithoutDelayWouldPlusTheDelay() {
  func settle(_ a: Animation) -> Double {
    var k = 0
    while !a.isSettled(from: from, to: to, velocity: .zero, at: Double(k) / 120) { k += 1 }
    return Double(k) / 120
  }
  let spring = Animation.spring(response: 0.5, dampingFraction: 1)
  #expect(abs(settle(spring.delay(0.3)) - (settle(spring) + 0.3)) <= 1.0 / 120 + 1e-9)
}

@Test func repeatForeverNeverSettlesAndItsVelocityFlipsOnTheWayBack() {
  let a = Animation.linear(duration: 1).repeatForever()
  #expect(a.repeatsForever && !a.isSettled(from: from, to: to, velocity: .zero, at: 1000))
  #expect(a.velocity(from: from, to: to, velocity: .zero, at: 0.5).x > 0)
  #expect(a.velocity(from: from, to: to, velocity: .zero, at: 1.5).x < 0)
}

@Test @UIActor func aForeverAnimationKeepsTheTreeAnimatingUntilReplaced() {
  var t = RenderTree()
  let n = t.makeNode(.rect, paint: PaintProps(fill: .white))
  t.setPaint(n, PaintProps(fill: .white, opacity: 0.2), animation: .linear(duration: 0.5).repeatForever(), time: 0)
  t.tickAnimations(at: 100)
  #expect(t.isAnimating)
  t.setPaint(n, PaintProps(fill: .white, opacity: 1), animation: nil, time: 100)
  #expect(!t.isAnimating)
}

@Test @UIActor func aGhostDropsItsForeverAnimationsAndLeaves() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let n = t.makeNode(.rect, paint: PaintProps(fill: .white))
  t.insertChild(n, into: root, after: RenderTree.none)
  t.setPaint(n, PaintProps(fill: .white, opacity: 0.2), animation: .linear(duration: 0.5).repeatForever(), time: 0)
  t.beginRemoval(n)
  #expect(t.nodes[Int(n)].kind == .free)            // вечная запись снята — ждать нечего, нода ушла сразу
}
