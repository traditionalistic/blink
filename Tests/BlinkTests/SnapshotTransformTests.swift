import Testing
@testable import Blink

/// Корень 100×100 выравнивает по центру: цель 20×20 (40…60) с hitID 5 и белой заливкой.
private func centered(_ transform: Transform2D) -> (tree: RenderTree, root: Int32, target: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let target = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 20), maxSize: SIMD2(20, 20)),
                          paint: PaintProps(fill: .white, hitID: 5, hitMask: .tap))
  t.appendChild(target, to: root)
  t.setTransform(target, transform)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, target)
}

private func snap(_ t: RenderTree, _ root: Int32, accessibility: Bool = false) -> FrameSnapshot {
  var s = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), accessibility: accessibility, into: &s)
  return s
}

@Test func transformedNodeKeepsItsFrameAndCarriesTheAffine() throws {
  let c = centered(Transform2D(scale: SIMD2(2, 2)))
  let s = snap(c.tree, c.root, accessibility: true)
  let rect = try #require(s.ops.first { $0.kind == .rect })
  #expect(rect.node == c.target && rect.frame == Rect(x: 40, y: 40, width: 20, height: 20) && rect.transform == 1)
  #expect(s.transforms.count == 2 && s.transforms[0] == .root)
  #expect(s.transforms[1].cull.bounds(rect.frame) == Rect(x: 30, y: 30, width: 40, height: 40))
  #expect(s.ops.first { $0.kind == .hit }?.transform == 1)
  let element = try #require(s.accessibility.first)                    // accessibility — по образу
  #expect(element.origin == SIMD2(30, 30) && element.size == SIMD2(40, 40))
  #expect(snap(centered(.identity).tree, centered(.identity).root).transforms == [.root])
}

@Test func hitTestInvertsTheTransform() {
  let scaled = centered(Transform2D(scale: SIMD2(2, 2)))
  let s = snap(scaled.tree, scaled.root)
  #expect(HitTester.hit(s, at: SIMD2(33, 33), mask: .tap) == 5)        // вне исходных 40…60, внутри образа 30…70
  #expect(HitTester.hit(s, at: SIMD2(28, 50), mask: .tap) == nil)
  let rotated = centered(Transform2D(rotation: .pi / 4))
  let r = snap(rotated.tree, rotated.root)
  #expect(HitTester.hit(r, at: SIMD2(50, 37), mask: .tap) == 5)        // верх ромба: |dx| + |dy| = 13 < 14.1
  #expect(HitTester.hit(r, at: SIMD2(41, 41), mask: .tap) == nil)      // угол исходного квадрата — вне ромба
  let zero = centered(Transform2D(scale: .zero))
  let z = snap(zero.tree, zero.root)
  #expect(z.ops.isEmpty && HitTester.hit(z, at: SIMD2(50, 50), mask: .tap) == nil)   // вырожденный: ни op'ов, ни цели
}

/// Обёртка (zstack по размеру ребёнка) и ребёнок, оба ×2 вокруг общего центра (50, 50): вместе ×4.
@Test func nestedTransformsCompose() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let wrap = t.makeNode(.zstack)
  let leaf = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 20), maxSize: SIMD2(20, 20)), paint: PaintProps(fill: .white))
  t.appendChild(wrap, to: root); t.appendChild(leaf, to: wrap)
  t.setTransform(wrap, Transform2D(scale: SIMD2(2, 2)))
  t.setTransform(leaf, Transform2D(scale: SIMD2(2, 2)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  let s = snap(t, root)
  let rect = try #require(s.ops.first { $0.kind == .rect })
  #expect(s.transforms.count == 3 && rect.transform == 2)
  #expect(s.transforms[2].cull.bounds(rect.frame) == Rect(x: 10, y: 10, width: 80, height: 80))
}

/// Скролл 100×100, строки по 50 pt с целями 1…10; строка 3 (op-пространство 150…200) сжата вдвое вокруг центра (50, 175):
/// образ 25…75 × 162.5…187.5; при смещении 150 на экране — 25…75 × 12.5…37.5.
@Test func scrollShiftComesBeforeTheInverse() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  var rows: [Int32] = []
  for k in 0..<10 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                       paint: PaintProps(fill: .white, hitID: UInt32(k + 1), hitMask: .tap))
    t.appendChild(r, to: s); rows.append(r)
  }
  t.setTransform(rows[3], Transform2D(scale: SIMD2(0.5, 0.5)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 150))
  let snap = snap(t, root)
  #expect(HitTester.hit(snap, at: SIMD2(50, 25), mask: .tap) == 4)
  #expect(HitTester.hit(snap, at: SIMD2(10, 25), mask: .tap) == nil)  // в исходной рамке строки 3, но вне её образа
  #expect(HitTester.hit(snap, at: SIMD2(50, 75), mask: .tap) == 5)    // соседняя строка не тронута
}

/// Ревью, раунд 1: трансформ ПРЕДКА скролла не участвует в culling-композиции строк (граница скролла — решение 3),
/// но экранное преобразование строки на hit-test'е учитывает сдвиг скролла между ней и трансформом (screenTransforms).
/// Обёртка (.frame 100×100) ×2 вокруг своего центра (50, 50); внутри — скролл 100×100 (заполняет обёртку целиком) с
/// 10 строками по 50 pt (id 1…10, op-пространство y 0…500); смещение скролла (0, 150).
/// Обратное преобразование обёртки (вне скролла, сдвиг на неё не действует): screen → ((px + 50) / 2, (py + 50) / 2);
/// плюс сдвиг скролла (0, 150): contentY(py) = py / 2 + 175. py ∈ [0, 100] (видимая часть экрана) даёт contentY
/// ∈ [175, 225] — строки 3 (150…200) и 4 (200…250), граница при py = 50.
/// py = 75 → contentY = 212.5 → строка 4 (id 5). py = 25 → contentY = 187.5 → строка 3 (id 4).
/// Старая (плоская) реализация путала точки скролла и предка и отдавала для py = 75 строку 2 (id 3).
@Test func transformAboveAScrolledScrollHitsTheRightRow() {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let wrap = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 100), maxSize: SIMD2(100, 100)))
  let s = t.makeScroll(.vertical)
  t.appendChild(wrap, to: root); t.appendChild(s, to: wrap)
  t.setTransform(wrap, Transform2D(scale: SIMD2(2, 2)))
  for k in 0..<10 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                       paint: PaintProps(fill: .white, hitID: UInt32(k + 1), hitMask: .tap))
    t.appendChild(r, to: s)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 150))
  let snap = snap(t, root)
  #expect(HitTester.hit(snap, at: SIMD2(50, 75), mask: .tap) == 5)
  #expect(HitTester.hit(snap, at: SIMD2(50, 25), mask: .tap) == 4)
}

/// Трансформ снаружи скролла и трансформ строки внутри него композируются на render-стороне (решение 4 плана 8):
/// G_child = G_wrapper ∘ T(−δ) ∘ local_row ∘ T(δ), δ — сдвиг скролла (статически, на build snapshot'а, их не собрать —
/// сдвиг известен только в момент кадра). Обёртка (.frame 100×100) ×2 вокруг (50, 50); строка 2 (id 3, op-пространство
/// y 100…150, центр (50, 125)) ×0.5 вокруг своего центра; δ = (0, 150).
/// local_row.apply(p) = 0.5p + (25, 62.5); T(−δ)∘local_row∘T(δ) даёт тот же масштаб (0.5) и t = local_row.t +
/// local_row.linear(δ) − δ = (25, 62.5) + (0, 75) − (0, 150) = (25, −12.5).
/// G_wrapper = local_wrapper (обёртка вне скролла — сдвиг на неё не действует): apply(p) = 2p − (50, 50).
/// Композиция: линейная часть 2 · 0.5 = 1 (сокращается), t = G_wrapper.apply((25, −12.5)) = (0, −75) — чистый сдвиг.
/// Инстанс-точка (0, −50) — верхний левый угол строки (0, 100) минус δ: G_child(0, −50) = (0, −50) + (0, −75) = (0, −125).
@Test func nestedTransformAcrossAScrollComposesAtRenderTime() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let wrap = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 100), maxSize: SIMD2(100, 100)))
  let s = t.makeScroll(.vertical)
  t.appendChild(wrap, to: root); t.appendChild(s, to: wrap)
  t.setTransform(wrap, Transform2D(scale: SIMD2(2, 2)))
  var rows: [Int32] = []
  for k in 0..<10 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                       paint: PaintProps(fill: .white, hitID: UInt32(k + 1), hitMask: .tap))
    t.appendChild(r, to: s); rows.append(r)
  }
  t.setTransform(rows[2], Transform2D(scale: SIMD2(0.5, 0.5)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 150))
  let snap = snap(t, root)
  let rowOp = try #require(snap.ops.first { $0.node == rows[2] && $0.kind == .rect })
  #expect(rowOp.transform == 2)
  var screen: ContiguousArray<Affine2D> = [], shifts: ContiguousArray<SIMD2<Float>> = []
  snap.screenTransforms(deltas: [], into: &screen, shifts: &shifts)
  #expect(screen[Int(rowOp.transform)].apply(SIMD2(0, -50)) == SIMD2(0, -125))
}

/// Обёртка (.frame 100×100) ×2 вокруг (50, 50) → скролл 100×100 (заполняет обёртку) → строка 0 (100×40, без
/// заливки — просто занимает место) → строка 1 (100×40, clipsChildren, op-пространство y 40…80) с целью (id 2) того же
/// размера, но смещённой на (0, −20): цель — y 20…60, её верхняя половина вылезает за clip строки. Смещение скролла — 0.
private func clippedRowUnderAnOuterScale() -> (tree: RenderTree, root: Int32, row: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let wrap = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 100), maxSize: SIMD2(100, 100)))
  let s = t.makeScroll(.vertical)
  t.appendChild(wrap, to: root); t.appendChild(s, to: wrap)
  t.setTransform(wrap, Transform2D(scale: SIMD2(2, 2)))
  let row0 = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 40), maxSize: SIMD2(100, 40)))
  let row1 = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 40), maxSize: SIMD2(100, 40)),
                        paint: PaintProps(clipsChildren: true))
  let target1 = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 40), maxSize: SIMD2(100, 40)),
                           paint: PaintProps(fill: .white, hitID: 2, hitMask: .tap))
  t.appendChild(row0, to: s); t.appendChild(row1, to: s); t.appendChild(target1, to: row1)
  t.setOffset(target1, SIMD2(0, -20))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, row1)
}

/// Ревью, раунд 2 (Important): clip внутри скролла под внешним трансформом остаётся в "прежних" координатах —
/// hit-test обязан прикладывать к нему ту же внешнюю часть цепочки (`Transform.outer`/`Op.transform`), что и к
/// цели, иначе он проверяется как экранный rect напрямую (регрессия относительно 2eda585).
/// Строка 1 вне скролла её трансформ (обёртки) не сложен в cull (решение 3, разные скроллы: −1 снаружи против индекса
/// скролла внутри) — pushClip несёт "прежний" (0, 40, 100, 40) и индекс обёртки (запись из внешнего скролла).
/// На hit-test'е screen[1] = local обёртки (она вне скроллов, сдвиг на неё не действует): p ↦ 2p − (50, 50), обратное
/// — ((px + 50) / 2, (py + 50) / 2). Экранный clip строки 1 — screen[1].bounds((0, 40, 100, 40)) = (−50, 30, 200, 80)
/// ∩ viewport скролла (0, 0, 100, 100) = (0, 30, 100, 70): образ строки 1 на экране (30…110), обрезанный скроллом.
/// Тап (50, 35): внутри экранного clip (y = 35 ∈ 30…100); G⁻¹(50, 35) = (50, 42.5) — внутри цели (y 20…60), id 2.
/// Clip, проверенный по "прежней" рамке (y 40…80) как по экранной, этот тап отбросил бы.
/// Тап (50, 10): G⁻¹(50, 10) = (50, 30) — внутри вылезающей за строку части цели (y 20…40), и внутри viewport
/// скролла, но вне экранного clip строки 1 (y = 10 ∉ 30…100) — nil. Без clip'а строки попал бы в цель.
@Test func clipInsideAScrollUnderAnOuterTransformIsScreenCorrect() throws {
  let c = clippedRowUnderAnOuterScale()
  let snap = snap(c.tree, c.root)
  let clipOp = try #require(snap.ops.first { $0.kind == .pushClip && $0.node == c.row })
  #expect(clipOp.frame == Rect(x: 0, y: 40, width: 100, height: 40) && clipOp.transform == 1)
  #expect(HitTester.hit(snap, at: SIMD2(50, 35), mask: .tap) == 2)
  #expect(HitTester.hit(snap, at: SIMD2(50, 10), mask: .tap) == nil)
}

/// Та же сцена на render-стороне: scissor строки 1 — тот же экранный прямоугольник, что берёт hit-test.
/// clips[1] — viewport скролла (0, 0, 100, 100) (трансформ обёртки уже в его box, op несёт 0); clips[2] —
/// list.transforms[1].bounds((0, 40, 100, 40)) = (2·0 − 50, 2·40 − 50) … (2·100 − 50, 2·80 − 50) = (−50, 30, 200, 80),
/// ∩ clips[1] = (0, 30, 100, 70). Единственный инстанс (заливка цели) — под clips[2].
@Test func clipInsideAScrollUnderAnOuterTransformScissorsOnScreen() {
  let c = clippedRowUnderAnOuterScale()
  let snap = snap(c.tree, c.root)
  var list = DisplayList()
  DisplayListBuilder.build(snap, into: &list)
  #expect(list.clips == [.infinite, Rect(x: 0, y: 0, width: 100, height: 100), Rect(x: 0, y: 30, width: 100, height: 70)])
  #expect(list.rects.count == 1 && list.items[0].clip == 2 && list.rects[0].transform == 1)
}

/// Аудит PA5: круг под трансформом культится по образу своего квадрата, а не всей рамки. Рамка 20×90 по центру
/// (центр (50, 50)), поворот 90° и сдвиг −70 по x: образ рамки задевает экран, квадрат круга (20×20 по центру) — нет.
@Test func transformedCircleIsCulledByItsSquareNotItsFrame() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let leaf = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 90), maxSize: SIMD2(20, 90)),
                        paint: PaintProps(fill: .white, radii: ClipShape.capsule.radii, isCircle: true))
  t.appendChild(leaf, to: root)
  t.setTransform(leaf, Transform2D(rotation: .pi / 2, translation: SIMD2(-3.5, 0)))   // доли рамки: −70 pt
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  let s = snap(t, root)
  let f = t.frames[Int(leaf)]
  let square = Rect(origin: f.origin + (f.size - SIMD2(20, 20)) * 0.5, size: SIMD2(20, 20))
  let screen = Rect(x: 0, y: 0, width: 100, height: 100)
  #expect(s.transforms.count == 2 && s.transforms[1].cull.bounds(f).intersects(screen))    // рамка — в кадре
  #expect(!s.transforms[1].cull.bounds(square).intersects(screen))                         // квадрат — нет
  #expect(!s.ops.contains { $0.kind == .rect })
}
