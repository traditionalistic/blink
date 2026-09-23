import Testing
@testable import Blink

private let gray = RGBA(r: 0.5, g: 0.5, b: 0.5)

/// Корень и одна rect-нода с чёрной заливкой.
private func scene() -> (RenderTree, root: Int32, node: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let n = t.makeNode(.rect, paint: PaintProps(fill: .black))
  t.appendChild(n, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, n)
}

@Test func animatedPaintKeepsPresentationAndTicksToTarget() {
  var (t, _, n) = scene()
  t.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 10)
  #expect(t.paint[Int(n)].fill == .black && t.modelPaint(n).fill == .white)
  #expect(t.isAnimating && t.nodes[Int(n)].flags.contains(.animating))
  let g = t.paintGeneration
  t.tickAnimations(at: 10.5)
  #expect(t.paint[Int(n)].fill == gray && t.paintGeneration == g + 1)
  t.tickAnimations(at: 11)
  #expect(t.paint[Int(n)].fill == .white && !t.isAnimating && !t.nodes[Int(n)].flags.contains(.animating))
}

@Test func sameTargetDoesNotRestartAndRetargetStartsFromCurrent() {
  var (t, _, n) = scene()
  t.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  t.tickAnimations(at: 0.5)
  t.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0.5)   // та же цель — no-op
  t.tickAnimations(at: 1)
  #expect(t.paint[Int(n)].fill == .white && !t.isAnimating)                          // закончилась по старому графику
  t.setPaint(n, PaintProps(fill: .black), animation: .linear(duration: 1), time: 2)
  t.tickAnimations(at: 2.5)
  #expect(t.paint[Int(n)].fill == gray)
  t.setPaint(n, PaintProps(fill: RGBA(r: 1, g: 0, b: 0)), animation: .linear(duration: 1), time: 2.5)   // новая цель
  t.tickAnimations(at: 3)
  #expect(t.paint[Int(n)].fill == RGBA(r: 0.75, g: 0.25, b: 0.25))                 // от серого, а не от чёрного
}

@Test func writeWithoutAnimationCancelsAndKeepsOtherFields() {
  var (t, _, n) = scene()
  t.setPaint(n, PaintProps(fill: .white, opacity: 0.5), animation: .linear(duration: 1), time: 0)
  t.setPaint(n, PaintProps(fill: RGBA(r: 1, g: 0, b: 0), opacity: 0.5, hitID: 3, hitMask: .tap))
  #expect(t.paint[Int(n)].fill == RGBA(r: 1, g: 0, b: 0) && t.paint[Int(n)].hitID == 3)
  #expect(t.animations.count == 1 && t.modelPaint(n).opacity == 0.5)                 // opacity ещё едет
  t.tickAnimations(at: 1)
  #expect(!t.isAnimating && t.paint[Int(n)] == PaintProps(fill: RGBA(r: 1, g: 0, b: 0), opacity: 0.5, hitID: 3, hitMask: .tap))
}

@Test func layoutAnimationMarksLayoutOnTick() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let f = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 10), maxSize: SIMD2(10, 10)))
  t.appendChild(f, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setLayout(f, LayoutProps(minSize: SIMD2(50, 10), maxSize: SIMD2(50, 10)), animation: .linear(duration: 1), time: 0)
  #expect(t.layoutProps[Int(f)].minSize.x == 10)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  #expect(!t.isDirty(root))
  t.tickAnimations(at: 0.5)
  #expect(t.layoutProps[Int(f)].minSize == SIMD2(30, 10) && t.isDirty(root))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  #expect(t.frames[Int(f)].size == SIMD2(30, 10))
}

/// Меняется ∞-компонента — анимации нет, значение сразу. Меняется конечная при равных ∞ — едет, ∞ не портится.
@Test func infiniteComponentsJumpOrPassThrough() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let f = t.makeNode(.frame)
  t.appendChild(f, to: root)
  t.setLayout(f, LayoutProps(maxSize: SIMD2(50, .infinity)), animation: .linear(duration: 1), time: 0)
  #expect(t.layoutProps[Int(f)].maxSize.x == 50 && !t.isAnimating)
  t.setLayout(f, LayoutProps(maxSize: SIMD2(150, .infinity)), animation: .linear(duration: 1), time: 0)
  t.tickAnimations(at: 0.5)
  #expect(t.layoutProps[Int(f)].maxSize == SIMD2(100, .infinity))
}

@Test func freeingNodeDropsItsAnimations() {
  var (t, root, n) = scene()
  t.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  t.setOffset(n, SIMD2(5, 0))                                                          // чтобы offsets[m] == .zero ниже что-то проверял
  t.removeSubtree(n)
  #expect(!t.isAnimating)
  let m = t.makeNode(.rect, paint: PaintProps(fill: .black))                          // тот же слот
  t.appendChild(m, to: root)
  #expect(m == n && !t.nodes[Int(m)].flags.contains(.animating) && t.offsets[Int(m)] == .zero)
  t.tickAnimations(at: 0.5)
  #expect(t.paint[Int(m)].fill == .black)
}

@Test func offsetSetterAndAnimation() {
  var (t, root, n) = scene()
  let g = t.paintGeneration
  t.setOffset(n, SIMD2(10, 0))
  #expect(t.offsets[Int(n)] == SIMD2(10, 0) && t.paintGeneration == g + 1 && !t.isDirty(root))
  t.setOffset(n, SIMD2(30, 0), animation: .linear(duration: 1), time: 0)
  #expect(t.offsets[Int(n)] == SIMD2(10, 0) && t.modelOffset(n) == SIMD2(30, 0))
  t.tickAnimations(at: 0.5)
  #expect(t.offsets[Int(n)] == SIMD2(20, 0) && !t.isDirty(root))
}

/// Перенаправление пружины сохраняет скорость: сразу после смены цели значение ещё продолжает двигаться вперёд.
@Test func springRetargetKeepsVelocity() {
  var (t, _, n) = scene()
  let s = Animation.spring(response: 0.5, dampingFraction: 1)
  t.setOffset(n, SIMD2(100, 0), animation: s, time: 0)
  t.tickAnimations(at: 0.1)
  let x = t.offsets[Int(n)].x
  #expect(x > 0 && x < 100)
  t.setOffset(n, .zero, animation: s, time: 0.1)
  t.tickAnimations(at: 0.11)
  #expect(t.offsets[Int(n)].x > x)
}

/// Инвариант swap-remove в removeEntry: когда РАНЬШЕ добавленная запись (A) заканчивается первой и её слот в entries
/// занимает ПОЗЖЕ добавленная (B, ещё едущая), tickAnimations не должен ни пропустить B, ни обработать её дважды.
@Test func swapRemoveKeepsLaterEntryRunning() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let a = t.makeNode(.rect, paint: PaintProps(fill: .black))
  let b = t.makeNode(.rect, paint: PaintProps(fill: .black))
  t.appendChild(a, to: root)
  t.appendChild(b, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setOffset(a, SIMD2(10, 0), animation: .linear(duration: 0.5), time: 0)             // добавлена первой, кончится раньше
  t.setPaint(b, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)    // добавлена второй, едет дальше
  t.tickAnimations(at: 0.6)                                                            // A закончилась, снята — B встала на её место в entries
  #expect(!t.nodes[Int(a)].flags.contains(.animating))
  #expect(t.nodes[Int(b)].flags.contains(.animating))
  #expect(t.animations.target(b, .fill) == RGBA.white.simd)
  #expect(t.paint[Int(b)].fill == RGBA(r: 0.6, g: 0.6, b: 0.6))
  t.tickAnimations(at: 1)
  #expect(t.paint[Int(b)].fill == .white && !t.nodes[Int(b)].flags.contains(.animating) && !t.isAnimating)
}

/// Тот же инвариант, но A снимается не на tick'е, а освобождением ноды (free → removeAll → cancel → removeEntry).
@Test func swapRemoveDuringFreeKeepsLaterEntryRunning() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let a = t.makeNode(.rect, paint: PaintProps(fill: .black))
  let b = t.makeNode(.rect, paint: PaintProps(fill: .black))
  t.appendChild(a, to: root)
  t.appendChild(b, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setOffset(a, SIMD2(10, 0), animation: .linear(duration: 1), time: 0)               // добавлена первой
  t.setPaint(b, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)    // добавлена второй
  t.removeSubtree(a)                                                                   // снимает запись A — B встаёт на её место
  #expect(t.animations.count == 1 && t.nodes[Int(b)].flags.contains(.animating))
  t.tickAnimations(at: 0.6)
  #expect(t.paint[Int(b)].fill == RGBA(r: 0.6, g: 0.6, b: 0.6))
  t.tickAnimations(at: 1)
  #expect(t.paint[Int(b)].fill == .white && !t.isAnimating)
}

@Test func setLayoutWithoutAnimationCancelsRunningEntry() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let f = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 10)))
  t.appendChild(f, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setLayout(f, LayoutProps(minSize: SIMD2(50, 10)), animation: .linear(duration: 1), time: 0)
  t.setLayout(f, LayoutProps(minSize: SIMD2(80, 10)))                       // animation: nil — пишет сразу, снимает запись
  #expect(t.layoutProps[Int(f)].minSize == SIMD2(80, 10))
  #expect(t.animations.count == 0 && !t.isAnimating && !t.nodes[Int(f)].flags.contains(.animating))
}

@Test func setOffsetWithoutAnimationCancelsRunningEntry() {
  var (t, _, n) = scene()
  t.setOffset(n, SIMD2(30, 0), animation: .linear(duration: 1), time: 0)
  t.setOffset(n, SIMD2(80, 0))                                              // animation: nil — пишет сразу, снимает запись
  #expect(t.offsets[Int(n)] == SIMD2(80, 0))
  #expect(t.animations.count == 0 && !t.isAnimating && !t.nodes[Int(n)].flags.contains(.animating))
}

/// Перенаправление едущей maxSize.x с конечной цели на ∞: start() отказывает (решение 2), вызывающий сразу пишет ∞
/// и снимает запись — а не оставляет ноду анимирующейся к недостижимой цели.
@Test func retargetToInfiniteCancelsRunningAnimation() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let f = t.makeNode(.frame, layout: LayoutProps(maxSize: SIMD2(50, .infinity)))
  t.appendChild(f, to: root)
  t.setLayout(f, LayoutProps(maxSize: SIMD2(150, .infinity)), animation: .linear(duration: 1), time: 0)     // едет 50 → 150
  #expect(t.animations.count == 1 && t.nodes[Int(f)].flags.contains(.animating))
  t.setLayout(f, LayoutProps(maxSize: SIMD2(.infinity, .infinity)), animation: .linear(duration: 1), time: 0.2)   // 150 → ∞
  #expect(t.layoutProps[Int(f)].maxSize == SIMD2(.infinity, .infinity))
  #expect(t.animations.count == 0 && !t.isAnimating && !t.nodes[Int(f)].flags.contains(.animating))
}
