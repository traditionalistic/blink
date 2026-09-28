import Testing
@testable import Blink

private func v(_ x: Float) -> SIMD4<Float> { SIMD4(x, 0, 0, 0) }

@Test func linearAndEasingCurves() {
  let lin = Animation.linear(duration: 1)
  #expect(lin.value(from: v(0), to: v(10), velocity: .zero, at: 0) == v(0))
  #expect(abs(lin.value(from: v(0), to: v(10), velocity: .zero, at: 0.5).x - 5) < 1e-4)
  #expect(lin.value(from: v(0), to: v(10), velocity: .zero, at: 2) == v(10))
  let io = Animation.easeInOut(duration: 1)
  #expect(abs(io.value(from: v(0), to: v(10), velocity: .zero, at: 0.5).x - 5) < 1e-3)   // симметрична
  #expect(io.value(from: v(0), to: v(10), velocity: .zero, at: 0.25).x < 2.5)             // медленный старт
  var last: Float = -1
  for k in 0...20 {
    let x = io.value(from: v(0), to: v(10), velocity: .zero, at: Double(k) / 20).x
    #expect(x >= last)
    last = x
  }
  #expect(Animation.easeIn(duration: 1).value(from: v(0), to: v(10), velocity: .zero, at: 0.5).x < 5)
  #expect(Animation.easeOut(duration: 1).value(from: v(0), to: v(10), velocity: .zero, at: 0.5).x > 5)
  #expect(!io.isSettled(from: v(0), to: v(10), velocity: .zero, at: 0.99))
  #expect(io.isSettled(from: v(0), to: v(10), velocity: .zero, at: 1))
}

@Test func criticallyDampedSpringApproachesWithoutOvershootAndSettles() {
  let s = Animation.spring(response: 0.5, dampingFraction: 1)
  var t = 0.0
  var settledAt: Double?
  while t < 3 {
    #expect(s.value(from: v(0), to: v(1), velocity: .zero, at: t).x <= 1 + 1e-5)
    if settledAt == nil, s.isSettled(from: v(0), to: v(1), velocity: .zero, at: t) { settledAt = t }
    t += 1.0 / 120
  }
  #expect(settledAt != nil && settledAt! < 2)
  #expect(!s.isSettled(from: v(0), to: v(1), velocity: .zero, at: 0))
}

/// ζ = 0.3: пик перерегулирования e^{−πζ/√(1−ζ²)} ≈ 0.37.
@Test func underdampedSpringOvershoots() {
  let s = Animation.spring(response: 0.5, dampingFraction: 0.3)
  var peak: Float = 0
  for k in 0..<240 { peak = max(peak, s.value(from: v(0), to: v(1), velocity: .zero, at: Double(k) / 120).x) }
  #expect(peak > 1.2)
}

@Test func overdampedSpringIsMonotonicAndSettles() {
  let s = Animation.spring(response: 0.5, dampingFraction: 2)
  var last: Float = -1
  for k in 0..<600 {
    let x = s.value(from: v(0), to: v(1), velocity: .zero, at: Double(k) / 120).x
    #expect(x >= last && x <= 1 + 1e-5)
    last = x
  }
  #expect(s.isSettled(from: v(0), to: v(1), velocity: .zero, at: 5))
}

@Test func springStartsWithGivenVelocityAndVelocityMatchesDerivative() {
  let s = Animation.spring(response: 0.5, dampingFraction: 0.8)
  #expect(abs(s.velocity(from: v(0), to: v(1), velocity: v(5), at: 0).x - 5) < 0.2)
  let t = 0.1, h = 1e-4
  let num = (s.value(from: v(0), to: v(1), velocity: .zero, at: t + h).x
             - s.value(from: v(0), to: v(1), velocity: .zero, at: t - h).x) / Float(2 * h)
  #expect(abs(s.velocity(from: v(0), to: v(1), velocity: .zero, at: t).x - num) < 0.05 * abs(num))
}

/// Равные компоненты (две ∞ у maxSize) проходят как есть: без NaN, и пружина всё равно успокаивается.
@Test func equalComponentsPassThroughEvenIfInfinite() {
  let from = SIMD4<Float>(100, .infinity, 0, 0), to = SIMD4<Float>(200, .infinity, 0, 0)
  for a in [Animation.linear(duration: 1), Animation.spring()] {
    let x = a.value(from: from, to: to, velocity: .zero, at: 0.3)
    #expect(x.y == .infinity && x.x > 100 && x.x < 250)
  }
  #expect(Animation.spring().isSettled(from: from, to: to, velocity: .zero, at: 5))
}

/// Импульс на равных компонентах (D3): перенаправление ровно в текущий presentation даёт from == to, но скорость
/// прежней анимации остаётся — пружина отходит от цели и возвращается, а не замирает на месте.
@Test func springKeepsMomentumWhenFromEqualsTo() {
  let s = Animation.spring()
  #expect(s.value(from: v(0), to: v(0), velocity: v(5), at: 0.05).x > 0.1)
  #expect(s.velocity(from: v(0), to: v(0), velocity: v(5), at: 0).x > 1)
  #expect(!s.isSettled(from: v(0), to: v(0), velocity: v(5), at: 0.05))
  #expect(s.isSettled(from: v(0), to: v(0), velocity: v(5), at: 3))
  #expect(abs(s.value(from: v(0), to: v(0), velocity: v(5), at: 3).x) < 1e-3)
}

/// Без зажима t < 0 в velocity() t0 и t1 совпадали бы при t == -derivativeStep (оба 0) — деление 0/0 давало NaN.
@Test func velocityAtNegativeTimeIsFinite() {
  let s = Animation.spring(response: 0.5, dampingFraction: 0.8)
  let vel = s.velocity(from: v(0), to: v(1), velocity: .zero, at: -Animation.derivativeStep)
  #expect(vel.x.isFinite)
}

@Test func animatablePropertiesRoundTrip() {
  let comps: [AnimatableProperty: Int] = [.fill: 4, .fill2: 4, .borderColor: 4, .shadowColor: 4, .radii: 4, .shadowOffset: 2,
                                          .borderWidth: 1, .shadowBlur: 1, .opacity: 1, .minSize: 2, .maxSize: 2, .padding: 4,
                                          .spacing: 1, .alignment: 2, .flexGrow: 1, .blur: 1, .trimTo: 1]
  // Вне paint и layout: offset, transform, translation, effect (решение 2 плана 20).
  #expect(AnimatableProperty.paintCases.count + AnimatableProperty.layoutCases.count + 4 == Int(AnimatableProperty.count))
  let x = SIMD4<Float>(1, 2, 3, 4)
  for (prop, n) in comps {
    var want = SIMD4<Float>.zero
    for k in 0..<n { want[k] = x[k] }
    if prop.isLayout {
      var l = LayoutProps()
      prop.set(&l, x)
      #expect(prop.get(l) == want, "\(prop)")
    } else {
      var p = PaintProps()
      prop.set(&p, x)
      #expect(prop.get(p) == want, "\(prop)")
    }
  }
  #expect(AnimatableProperty.minSize.isLayout && !AnimatableProperty.fill.isLayout && !AnimatableProperty.offset.isLayout)
}
