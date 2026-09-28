import Testing
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), blue = RGBA(r: 0, g: 0, b: 1)

/// ScrollView 100×200 с верхним отступом 30 (бар): полоса 100 (цель 1), заголовок h1 20 (красный, цель 7), полоса 300
/// (цель 1), заголовок h2 20 (синий, цель 8), полоса 1000. Контент: h1 — [100, 120), h2 — [420, 440); предел h1 —
/// 420 − 20 − 100 = 300. scaled — полоса h1 в масштабе 2 вокруг центра.
private func headers(offset: Double, scaled: Bool = false) -> FrameSnapshot {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  func band(_ h: Float, _ fill: RGBA, hit: UInt32 = 0) -> Int32 {
    t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, h), maxSize: SIMD2(100, h)),
               paint: PaintProps(fill: fill, hitID: hit, hitMask: hit == 0 ? [] : .tap))
  }
  func header(_ fill: RGBA, hit: UInt32) -> Int32 {
    let h = t.makeNode(.zstack)
    let b = band(20, fill, hit: hit)
    if scaled && hit == 7 { t.setTransform(b, Transform2D(scale: SIMD2(2, 2))) }
    t.appendChild(b, to: h)
    t.setSticky(h, true)
    return h
  }
  let children = [band(100, .white, hit: 1), header(red, hit: 7), band(300, .white, hit: 1), header(blue, hit: 8),
                  band(1000, .white)]
  for c in children { t.appendChild(c, to: s) }
  t.layout(root: root, constraints: .tight(SIMD2(100, 200)))
  t.setScrollMargins(s, SIMD2(30, 0))
  t.setScrollOffset(s, SIMD2(0, offset))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 200), into: &snap)
  return snap
}

/// y на экране rect'ов цвета c в display list'е снимка под сдвигами deltas (пусто — под смещением UIActor).
private func ys(_ snap: FrameSnapshot, _ c: RGBA, deltas: ContiguousArray<SIMD2<Float>> = []) -> [Float] {
  var list = DisplayList()
  DisplayListBuilder.build(snap, scrollDeltas: deltas, into: &list)
  return list.rects.filter { $0.color0 == c.simd }.map(\.origin.y)
}

/// Смещение 50: место h1 на экране — 50, ниже бара (30), — стоит на месте. Смещение 150: место — −50, прилип к верху
/// видимой части под баром.
@Test func stickyHeaderSticksUnderTheTopMarginOnceItsPlaceScrollsAbove() {
  #expect(ys(headers(offset: 50), red) == [50])
  #expect(ys(headers(offset: 150), red) == [30])
}

/// Смещение 380: h2 на своём месте (420 − 380 → экран 40), h1 выталкивается им — низ h1 у верха h2 (экран 20).
/// Смещение 1000: секция h1 [100, 420) вне culling'а (видимо [600, 1600)) — h1 нет; h2 прилип, хотя его место [420, 440)
/// тоже вне culling'а — культится по своей секции.
@Test func nextStickyHeaderPushesThePreviousOneOut() {
  let pushed = headers(offset: 380)
  #expect(ys(pushed, red) == [20] && ys(pushed, blue) == [40])
  let far = headers(offset: 1000)
  #expect(ys(far, red) == [] && ys(far, blue) == [30])
}

/// Снимок под смещением 150, render thread — со свежими сдвигами без нового снимка: прилипший стоит (160), ушёл вниз
/// на своё место (60), выталкивается следующим (380).
@Test func displayListMovesTheStuckHeaderWithFreshScrollDeltas() {
  let snap = headers(offset: 150)
  #expect(ys(snap, red, deltas: [SIMD2(0, 160)]) == [30])
  #expect(ys(snap, .white, deltas: [SIMD2(0, 160)]) == [-160, -40, 280])
  #expect(ys(snap, red, deltas: [SIMD2(0, 60)]) == [40])
  #expect(ys(snap, red, deltas: [SIMD2(0, 380)]) == [20] && ys(snap, blue, deltas: [SIMD2(0, 380)]) == [40])
}

/// Трансформ внутри прилипшего (screenTransforms): центр полосы h1 в масштабе 2 — центр прилипшего заголовка (50, 40).
@Test func transformInsideTheStuckHeaderPivotsAtItsStuckPlace() {
  var list = DisplayList()
  DisplayListBuilder.build(headers(offset: 150, scaled: true), into: &list)
  let r = list.rects.first { $0.color0 == red.simd }!
  #expect(list.transforms[Int(r.transform)].apply(r.origin + r.size / 2) == SIMD2(50, 40))
}

/// Hit-test видит прилипший: под смещением UIActor 150 и под свежим сдвигом 160 тап в (50, 40) — цель h1 поверх полосы;
/// в (50, 25) под баром — полоса.
@Test func hitTestFindsTheStuckHeader() {
  let snap = headers(offset: 150)
  #expect(HitTester.hit(snap, at: SIMD2(50, 40), mask: .tap) == 7)
  #expect(HitTester.hit(snap, deltas: [SIMD2(0, 160)], at: SIMD2(50, 40), mask: .tap) == 7)
  #expect(HitTester.hit(snap, deltas: [SIMD2(0, 160)], at: SIMD2(50, 25), mask: .tap) == 1)
}

private struct TapUnderHeader: View {
  let shaped: Bool
  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        Rectangle(fill: .white).frame(width: 100, height: 100)
        if shaped {
          Rectangle(fill: red).frame(width: 100, height: 20).contentShape().stickyHeader()
        } else {
          Rectangle(fill: red).frame(width: 100, height: 20).stickyHeader()
        }
        Rectangle(fill: .white).frame(width: 100, height: 1000).onTapGesture {}
      }
    }
  }
}

/// Прилипший заголовок над строкой с тапом (решение I2 финальной волны плана 19): без своей цели он касаний не держит —
/// тап в (50, 10) уходит строке под ним; с `.contentShape()` — заслон, цели нет. Прокрутка не заслонена (`isCovered`
/// смотрит только op'ы после popScroll).
@Test @UIActor func stuckHeaderOccludesTheRowUnderItOnlyWithContentShape() {
  for shaped in [false, true] {
    let scene = Scene(viewport: SIMD2(100, 200))
    scene.setContent(TapUnderHeader(shaped: shaped))
    scene.commit()
    let s = scene.tree.scrolls.first { $0.node != RenderTree.none }!
    scene.scrollOffsets.set(s.id, SIMD2(0, 150))
    scene.commit()
    let snap = scene.source.snapshot
    #expect(ys(snap, red) == [0])
    #expect((HitTester.hit(snap, at: SIMD2(50, 10), mask: .tap) == nil) == shaped)
    #expect(HitTester.hit(snap, at: SIMD2(50, 30), mask: .tap) != nil)
  }
}

/// Липкие поддеревья — после остальных детей скролла, внутри pushScroll/popScroll, каждое в pushSticky/popSticky.
@Test func stickyHeadersAreDrawnAfterTheRows() {
  #expect(headers(offset: 150).ops.map(\.kind) == [
    .pushClip, .pushScroll, .hit, .rect, .hit, .rect, .rect,
    .pushSticky, .hit, .rect, .popSticky, .pushSticky, .hit, .rect, .popSticky,
    .popScroll, .popClip,
  ])
}

private struct Page: View {
  let axis: Axis?
  var body: some View {
    let content = VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 100, height: 100)
      Rectangle(fill: red).frame(width: 100, height: 20).stickyHeader()
      Rectangle(fill: .white).frame(width: 100, height: 1000)
    }
    if let axis { ScrollView(axis) { content } } else { content }
  }
}

/// `.stickyHeader()` липнет только в вертикальном скролле; в горизонтальном и вне скролла — обычная нода.
@Test @UIActor func stickyHeaderModifierSticksOnlyInAVerticalScroll() {
  let scene = Scene(viewport: SIMD2(100, 200))
  scene.setContent(Page(axis: .vertical))
  scene.commit()
  let s = scene.tree.scrolls.first { $0.node != RenderTree.none }!
  scene.scrollOffsets.set(s.id, SIMD2(0, 150))
  scene.commit()
  #expect(ys(scene.source.snapshot, red) == [0])
  for axis in [Axis.horizontal, nil] {
    let other = Scene(viewport: SIMD2(100, 200))
    other.setContent(Page(axis: axis))
    other.commit()
    #expect(!other.source.snapshot.ops.contains { $0.kind == .pushSticky })
  }
}

/// 1000 строк по 20, заголовок — каждая сотая (красная). Смещение 9000 (строка 450 у верха): окно [445, 476) без
/// строки 400 — она построена первым ребёнком .list и прилипла к верху. 9990: строка 500 (экран 10) выталкивает 400
/// (экран −10). Назад к 8100: строка 400 вернулась в окно той же нодой — без дубля.
@Test @UIActor func listBuildsTheCurrentHeaderRowOutsideTheWindow() throws {
  let scene = Scene(viewport: SIMD2(100, 200))
  scene.setContent(List(0..<1000, estimatedRowHeight: 20) { i in
    Rectangle(fill: i % 100 == 0 ? red : .white).frame(height: 20)
  }.stickyHeaders { $0 % 100 == 0 })
  scene.commit()
  let s = scene.tree.children(of: scene.root)[0]
  let l = scene.tree.children(of: s)[0]
  let id = scene.tree.scroll(s).id
  func scroll(_ y: Double) { scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit() }
  scroll(9000)
  let list = scene.tree.list(l)
  #expect(list.stickyRow == 400 && list.first == 445)
  let header = scene.tree.children(of: l)[0]
  #expect(scene.tree.children(of: l).count == Int(list.built) + 1)
  #expect(Double(scene.tree.frames[Int(header)].origin.y) == 8000 - list.base)
  #expect(ys(scene.source.snapshot, red) == [0])
  scroll(9990)
  #expect(scene.tree.list(l).stickyRow == 400 && ys(scene.source.snapshot, red) == [-10, 10])
  scroll(8100)
  #expect(scene.tree.list(l).stickyRow == -1)
  try #require(scene.tree.list(l).first <= 400)
  let rows = scene.tree.children(of: l)
  #expect(rows.count == Int(scene.tree.list(l).built))
  #expect(rows[400 - Int(scene.tree.list(l).first)] == header)
}

/// Верх видимой части переходит заголовок без смены окна: отступ сверху 10 сносит строку у верха на полстроки от границ
/// окна. Смещение (main'а 10005/9995; ScrollOffsets прибавляет поправку −10 — отступ появился у верха) вверх с 9995 на
/// 9985: окно [484, 515) то же, строка у верха 500 → 499 — строка 400 строится заголовком.
@Test @UIActor func listRebuildsWhenTheTopCrossesAHeaderInsideTheSameWindow() {
  let scene = Scene(viewport: SIMD2(100, 200))
  scene.setContent(List(0..<1000, estimatedRowHeight: 20) { i in
    Rectangle(fill: i % 100 == 0 ? red : .white).frame(height: 20)
  }.stickyHeaders { $0 % 100 == 0 }.safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: 10) })
  for _ in 0..<3 { scene.commit() }
  let s = scene.tree.scrolls.first { $0.node != RenderTree.none }!.node
  let l = scene.tree.children(of: s)[0]
  #expect(scene.tree.scroll(s).margins.x == 10)
  func scroll(_ y: Double) { scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, y)); scene.commit() }
  scroll(10200)
  scroll(10005)
  let window = (scene.tree.list(l).first, scene.tree.list(l).built)
  #expect(scene.tree.scroll(s).offset.y == 9995 && scene.tree.list(l).stickyRow == -1)
  scroll(9995)
  #expect(scene.tree.list(l).first == window.0 && scene.tree.list(l).built == window.1)
  #expect(scene.tree.list(l).stickyRow == 400)
}
