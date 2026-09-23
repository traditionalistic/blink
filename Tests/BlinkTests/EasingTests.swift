import Testing
import Foundation   // cos
@testable import Blink

private let families: [(in: Easing, out: Easing, inOut: Easing)] = [
  (.easeInSine, .easeOutSine, .easeInOutSine), (.easeInQuad, .easeOutQuad, .easeInOutQuad),
  (.easeInCubic, .easeOutCubic, .easeInOutCubic), (.easeInQuart, .easeOutQuart, .easeInOutQuart),
  (.easeInQuint, .easeOutQuint, .easeInOutQuint), (.easeInExpo, .easeOutExpo, .easeInOutExpo),
  (.easeInCirc, .easeOutCirc, .easeInOutCirc), (.easeInBack, .easeOutBack, .easeInOutBack),
  (.easeInElastic, .easeOutElastic, .easeInOutElastic), (.easeInBounce, .easeOutBounce, .easeInOutBounce),
]

/// Все 30 кривых: концы 0 → 0 и 1 → 1, inOut проходит середину в 0.5, out — зеркало in: out(x) = 1 − in(1 − x).
@Test func allThirtyEasingsFromEasingsNet() {
  #expect(Easing.allCases.count == 30 && families.count == 10)
  for e in Easing.allCases {
    #expect(abs(e.progress(0)) < 1e-9 && abs(e.progress(1) - 1) < 1e-9, "\(e)")
  }
  for f in families {
    #expect(abs(f.inOut.progress(0.5) - 0.5) < 1e-9, "\(f.inOut)")
    for k in 0...20 {
      let x = Double(k) / 20
      #expect(abs(f.out.progress(x) - (1 - f.in.progress(1 - x))) < 1e-9, "\(f.out) at \(x)")
    }
  }
}

/// Контрольные значения по формулам easings.net.
@Test func easingReferenceValues() {
  #expect(abs(Easing.easeInQuad.progress(0.5) - 0.25) < 1e-12)
  #expect(abs(Easing.easeOutCubic.progress(0.5) - 0.875) < 1e-12)
  #expect(abs(Easing.easeInOutQuart.progress(0.25) - 0.03125) < 1e-12)
  #expect(abs(Easing.easeInExpo.progress(0.5) - 0.03125) < 1e-12)                   // 2^−5
  #expect(abs(Easing.easeOutBounce.progress(1 / 2.75) - 1) < 1e-12)                  // первый удар об пол
  #expect(abs(Easing.easeInSine.progress(1.0 / 3) - (1 - cos(Double.pi / 6))) < 1e-12)
  #expect(abs(Easing.easeInOutCirc.progress(0.25) - (1 - (0.75).squareRoot()) / 2) < 1e-12)
  #expect(abs(Easing.easeInOutBack.progress(0.25) - (-0.09968184375)) < 1e-12)   // c2 = 1.70158 × 1.525
}

/// За [0, 1] выходят только Back (≈ 10 %) и Elastic — как на графиках сайта.
@Test func overshootOnlyForBackAndElastic() {
  func range(_ e: Easing) -> (lo: Double, hi: Double) {
    var lo = 0.0, hi = 1.0
    for k in 0...1000 {
      let p = e.progress(Double(k) / 1000)
      lo = min(lo, p); hi = max(hi, p)
    }
    return (lo, hi)
  }
  #expect(range(.easeInBack).lo < -0.09 && range(.easeOutBack).hi > 1.09)
  #expect(range(.easeInElastic).lo < -0.3 && range(.easeOutElastic).hi > 1.3)
  let overshooting: [Easing] = [.easeInBack, .easeOutBack, .easeInOutBack, .easeInElastic, .easeOutElastic, .easeInOutElastic]
  for e in Easing.allCases where !overshooting.contains(e) {
    let r = range(e)
    #expect(r.lo >= -1e-9 && r.hi <= 1 + 1e-9, "\(e)")
  }
}

@Test func easingAnimationRunsForItsDuration() {
  let a = Animation.easing(.easeOutCubic, duration: 2)
  let from = SIMD4<Float>.zero, to = SIMD4<Float>(8, 0, 0, 0)
  #expect(abs(a.value(from: from, to: to, velocity: SIMD4<Float>.zero, at: 1).x - 7) < 1e-4)   // 8 × 0.875
  #expect(a.value(from: from, to: to, velocity: SIMD4<Float>.zero, at: 3) == to)
  #expect(!a.isSettled(from: from, to: to, velocity: SIMD4<Float>.zero, at: 1.99))
  #expect(a.isSettled(from: from, to: to, velocity: SIMD4<Float>.zero, at: 2))
  #expect(a == .easing(.easeOutCubic, duration: 2) && a != .easing(.easeOutQuad, duration: 2))
  #expect(Animation.easing(.easeOutBack).value(from: from, to: to, velocity: SIMD4<Float>.zero, at: 0.2).x > 8)   // перелёт
}
