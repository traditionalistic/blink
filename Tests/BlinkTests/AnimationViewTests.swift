import Testing
@testable import Blink

private let gray = RGBA(r: 0.5, g: 0.5, b: 0.5)

/// Часы, которые двигает тест (класс, а не захваченная var: UIActor-замыкание в Swift 6 — Sendable).
@UIActor private final class Clock { var now = 0.0 }

private struct Swatch: View {
  @State fileprivate var on = false
  var body: some View { Rectangle(fill: on ? .white : .black).frame(width: on ? 80 : 40, height: 20) }
}

private struct Mover: View {
  var x: Float
  var body: some View { Rectangle(fill: .white).frame(width: 10, height: 10).offset(x: x) }
}

private struct Appear: View {
  var show: Bool
  var body: some View { VStack { if show { Rectangle(fill: .white).frame(height: 10) } } }
}

@UIActor private func scene<V: View>(_ v: V, _ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(v)
  s.commit()
  return s
}

@Test @UIActor func withAnimationAnimatesStateChangeOfExistingNodes() {
  let clock = Clock(), swatch = Swatch()
  let s = scene(swatch, clock)
  let frame = s.tree.children(of: s.root)[0], rect = s.tree.children(of: frame)[0]
  withAnimation(.linear(duration: 1)) { swatch.on = true }         // запись через общий StateBox → invalidate
  s.commit()                                                        // пересборка в t = 0: анимации стартовали
  #expect(s.tree.paint[Int(rect)].fill == .black && s.tree.isAnimating)
  clock.now = 0.5
  s.commit()
  #expect(s.tree.paint[Int(rect)].fill == gray && s.tree.frames[Int(frame)].size == SIMD2(60, 20))
  clock.now = 1
  s.commit()
  #expect(s.tree.paint[Int(rect)].fill == .white && s.tree.frames[Int(frame)].size == SIMD2(80, 20))
  #expect(!s.tree.isAnimating)
}

@Test @UIActor func changeWithoutAnimationJumps() {
  let swatch = Swatch()
  let s = scene(swatch, Clock())
  let rect = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  swatch.on = true
  s.commit()
  #expect(s.tree.paint[Int(rect)].fill == .white && !s.tree.isAnimating)
}

@Test @UIActor func withAnimationNilInsideDisablesAnimation() {
  let swatch = Swatch()
  let s = scene(swatch, Clock())
  let rect = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  withAnimation(.linear(duration: 1)) { withAnimation(nil) { swatch.on = true } }
  #expect(Transaction.animation == nil)
  s.commit()
  #expect(s.tree.paint[Int(rect)].fill == .white && !s.tree.isAnimating)
}

@Test @UIActor func setContentUnderWithAnimationAnimatesOffset() {
  let clock = Clock()
  let s = scene(Mover(x: 0), clock)
  let group = s.tree.children(of: s.root)[0]
  func rectX() -> Float {
    var snap = FrameSnapshot()
    SnapshotBuilder.build(s.tree, root: s.root, viewport: s.viewport, into: &snap)
    return snap.ops.first { $0.kind == .rect }!.frame.origin.x
  }
  let x0 = rectX()                                                  // выравнивание корня — не забота теста
  withAnimation(.linear(duration: 1)) { s.setContent(Mover(x: 100)) }
  clock.now = 0.5
  s.commit()
  #expect(s.tree.offsets[Int(group)] == SIMD2(50, 0))
  #expect(rectX() == x0 + 50)
}

@Test @UIActor func newNodesAppearWithoutAnimation() {
  let s = scene(Appear(show: false), Clock())
  withAnimation(.linear(duration: 1)) { s.setContent(Appear(show: true)) }
  #expect(!s.tree.isAnimating)
  let vstack = s.tree.children(of: s.root)[0]
  let rect = s.tree.children(of: s.tree.children(of: vstack)[0])[0]
  #expect(s.tree.paint[Int(rect)].fill == .white)
}
