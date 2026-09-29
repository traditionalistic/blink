import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Строка 20 pt без перехода.
private struct Plain: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: 20) }
}

/// Строка 20 pt с `.transition(.opacity)` — самым внешним модификатором.
private struct Fade: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: 20).transition(.opacity) }
}

/// Строка 20 pt, приходит и уходит с края.
private struct Slide: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: 20).transition(.move(edge: .leading)) }
}

/// Строка 20 pt; раскрытая — 40 (вторая полоса вставляется под анимацией).
private struct Grow: View, Equatable {
  let id: Int
  let tall: Bool
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(height: 20)
      if tall { Rectangle(fill: .white).frame(height: 20) }
    }
  }
}

private struct Feed<R: View>: View {
  var ids: [Int]
  var bottom = false
  let row: (Int) -> R
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 20) { row($0) }.defaultScrollAnchor(bottom ? .bottom : .top)
  }
}

@UIActor private func scene(_ clock: Clock, reduceMotion: Bool = false) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  if reduceMotion { s.updateEnvironment { $0.accessibilityReduceMotion = true } }
  return s
}

/// Несколько commit'ов: окно и поправки сходятся за 1–3 прохода на commit.
@UIActor private func settle(_ s: Scene) { for _ in 0..<6 { s.commit() } }

@UIActor private func nodes(_ s: Scene) -> (scroll: Int32, list: Int32) {
  let scroll = s.tree.children(of: s.root)[0]
  return (scroll, s.tree.children(of: scroll)[0])
}

/// Живые строки окна по порядку: `rows[k]` — строка `first + k`.
@UIActor private func rows(_ s: Scene) -> [Int32] {
  s.tree.children(of: nodes(s).list).filter { !s.tree.nodes[Int($0)].flags.contains(.ghost) }
}

@UIActor private func ghosts(_ s: Scene) -> [Int32] {
  s.tree.children(of: nodes(s).list).filter { s.tree.nodes[Int($0)].flags.contains(.ghost) }
}

@UIActor private func dy(_ s: Scene, _ n: Int32) -> Float { s.tree.offsets[Int(n)].y }
@UIActor private func opacity(_ s: Scene, _ n: Int32) -> Float { s.tree.paint[Int(n)].opacity }

/// Пользователь прокрутил скролл до y (координаты UIScrollView): main, догнавший все поправки.
@UIActor private func userScroll(_ s: Scene, to y: Double) {
  let sp = s.tree.scroll(nodes(s).scroll)
  s.scrollOffsets.set(sp.id, SIMD2(0, y), shift: sp.shift)
  settle(s)
}

@Test @UIActor func middleInsertionSlidesRowsBelowAndFadesTheNewRowIn() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<10)) { Fade(id: $0) }); settle(s)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: [0, 1, 2, 3, 4, 99, 5, 6, 7, 8, 9]) { Fade(id: $0) }) }
  s.commit()
  var r = rows(s)
  #expect(s.tree.list(nodes(s).list).first == 0 && r.count == 11)
  #expect(r[0..<5].allSatisfy { dy(s, $0) == 0 } && r[6...].allSatisfy { dy(s, $0) == -20 })   // ниже — со старых мест
  #expect(dy(s, r[5]) == 0 && opacity(s, r[5]) == 0)                                           // новая проявляется
  clock.now = 0.5; s.commit()
  r = rows(s)
  #expect(r[6...].allSatisfy { dy(s, $0) == -10 } && abs(opacity(s, r[5]) - 0.5) < 1e-4)
  clock.now = 1.1; s.commit()
  r = rows(s)
  #expect(r.allSatisfy { dy(s, $0) == 0 && opacity(s, $0) == 1 } && !s.tree.isAnimating)
}

@Test @UIActor func middleRemovalLeavesAFadingGhostAndSlidesRowsBelowUp() throws {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<10)) { Fade(id: $0) }); settle(s)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: [0, 1, 2, 3, 4, 6, 7, 8, 9]) { Fade(id: $0) }) }
  s.commit()
  let list = nodes(s).list
  #expect(ghosts(s).count == 1)
  let g = try #require(ghosts(s).first)
  #expect(s.tree.nodes[Int(g)].parent == list)                                       // призрак — ребёнок .list
  #expect(s.tree.frames[Int(g)].origin.y == 100 && dy(s, g) == 0 && opacity(s, g) == 1)   // на своём месте
  var r = rows(s)
  #expect(r.count == 9 && r[0..<5].allSatisfy { dy(s, $0) == 0 } && r[5...].allSatisfy { dy(s, $0) == 20 })
  clock.now = 0.5; s.commit()
  r = rows(s)
  #expect(abs(opacity(s, g) - 0.5) < 1e-4 && r[5...].allSatisfy { dy(s, $0) == 10 })
  clock.now = 1.1; s.commit()
  #expect(ghosts(s).isEmpty && s.tree.nodes[Int(g)].kind == .free)             // освобождён после конца
  #expect(rows(s).allSatisfy { dy(s, $0) == 0 } && !s.tree.isAnimating)
}

@Test @UIActor func removalWithoutTransitionGoesAtOnceAndNeighboursSlide() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<10)) { Plain(id: $0) }); settle(s)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: [0, 1, 2, 3, 4, 6, 7, 8, 9]) { Plain(id: $0) }) }
  s.commit()
  let r = rows(s)
  #expect(ghosts(s).isEmpty && s.tree.children(of: nodes(s).list).count == 9)
  #expect(r[0..<5].allSatisfy { dy(s, $0) == 0 } && r[5...].allSatisfy { dy(s, $0) == 20 })
}

/// Прижатый к низу у низа: дописка сдвигает смещение на высоту новой строки — вся лента, включая новую, въезжает снизу.
@Test @UIActor func appendingWhilePinnedAtTheBottomSlidesEveryRowUp() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<10), bottom: true) { Plain(id: $0) }); settle(s)
  let (scroll, list) = nodes(s)
  #expect(s.tree.scroll(scroll).offset.y == 100)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: Array(0..<11), bottom: true) { Plain(id: $0) }) }
  s.commit()
  let l = s.tree.list(list)
  var r = rows(s)
  #expect(Int(l.first) + r.count == 11 && r.allSatisfy { dy(s, $0) == 20 })          // и новая, последняя
  #expect(l.edge == 1 && s.tree.scroll(scroll).offset.y == 120)                      // смещение — у низа
  clock.now = 0.5; s.commit()
  r = rows(s)
  #expect(r.allSatisfy { dy(s, $0) == 10 })
  clock.now = 1.1; s.commit()
  #expect(rows(s).allSatisfy { dy(s, $0) == 0 } && !s.tree.isAnimating)
}

/// Прижатый к низу у низа, удаление видимой строки: доводка −h, окно сползает на строку вверх (base − lead −20).
/// Призрак гаснет на месте экрана (спек §9.1, решение I3 финальной волны плана 19): frame сдвинут на доводку (y 680 в
/// UIScrollView — экран 0, как был), без езды; строки выше съезжают под него, строки ниже стоят.
@Test @UIActor func removalWhilePinnedAtTheBottomKeepsTheGhostInPlace() throws {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<40), bottom: true) { Fade(id: $0) }); settle(s)
  let (scroll, list) = nodes(s)
  #expect(s.tree.scroll(scroll).offset.y == 700 && s.tree.list(list).first == 30)
  var ids = Array(0..<40)
  ids.remove(at: 35)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: ids, bottom: true) { Fade(id: $0) }) }
  s.commit()
  #expect(s.tree.scroll(scroll).offset.y == 680 && s.tree.list(list).first == 29)
  let g = try #require(ghosts(s).first)
  #expect(s.tree.frames[Int(g)].origin.y == 100 && dy(s, g) == 0)
  for (k, n) in rows(s).enumerated() {
    #expect(dy(s, n) == (29 + k < 35 ? -20 : 0), "строка \(29 + k)")
  }
  clock.now = 0.5; s.commit()                                                        // гаснет, не съезжая
  #expect(s.tree.frames[Int(g)].origin.y == 100 && dy(s, g) == 0 && abs(opacity(s, g) - 0.5) < 1e-4)
}

/// Лента со строкой-заголовком 0 (красная, липкая), прижата к низу.
private struct Dated: View {
  var ids: [Int]
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 20) { i in
      Rectangle(fill: i == 0 ? RGBA(r: 1, g: 0, b: 0) : .white).frame(height: 20)
    }.stickyHeaders { $0 == 0 }.defaultScrollAnchor(.bottom)
  }
}

/// Липкий × FLIP (решение M5 финальной волны плана 19): прижатая к низу лента у низа с прилипшим заголовком, дописка под
/// анимацией — строки въезжают снизу, а заголовок стоит у верха: сдвиг FLIP — внутри его `top`, сдвиг липкого гасит его.
@Test @UIActor func stuckHeaderStaysPutDuringAnAnimatedAppend() {
  let clock = Clock()
  let s = scene(clock)
  func header() -> [Float] {
    var list = DisplayList()
    DisplayListBuilder.build(s.source.snapshot, into: &list)
    return list.rects.filter { $0.color0 == RGBA(r: 1, g: 0, b: 0).simd }.map(\.origin.y)
  }
  s.setContent(Dated(ids: Array(0..<20))); settle(s)
  #expect(s.tree.scroll(nodes(s).scroll).offset.y == 300 && header() == [0])
  withAnimation(.linear(duration: 1)) { s.setContent(Dated(ids: Array(0..<21))) }
  s.commit()
  #expect(s.tree.scroll(nodes(s).scroll).offset.y == 320 && rows(s).last.map { dy(s, $0) } == 20)
  #expect(header() == [0])
  clock.now = 0.5; s.commit()
  #expect(rows(s).last.map { dy(s, $0) } == 10 && header() == [0])
}

/// Удаление выше якоря: доводка смещения на −h. Строки выше съезжают вниз, строки ниже на экране стоят — их сдвиг по
/// координатам UIScrollView (+h) и доводка (−h) в сумме 0.
@Test @UIActor func removalAboveTheAnchorSlidesRowsAboveDownAndKeepsRowsBelow() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<40)) { Plain(id: $0) }); settle(s)
  userScroll(s, to: 300)                                                             // якорь — строка 15
  let (scroll, list) = nodes(s)
  #expect(s.tree.list(list).edge == 0 && s.tree.list(list).anchorRow == 15)
  var ids = Array(0..<40)
  ids.remove(at: 14)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: ids) { Plain(id: $0) }) }
  s.commit()
  #expect(s.tree.scroll(scroll).offset.y == 280)
  let first = Int(s.tree.list(list).first)
  let r = rows(s)
  #expect(first < 14)
  for (k, n) in r.enumerated() {
    #expect(dy(s, n) == (first + k < 14 ? -20 : 0), "строка \(first + k)")
  }
  clock.now = 1.1; s.commit()
  #expect(rows(s).allSatisfy { dy(s, $0) == 0 } && !s.tree.isAnimating)
}

/// Данные заменены целиком у прокрученного списка (фильтр, поиск): список встаёт к верху — доводка на −300, но новые строки
/// без записей едут не с ней (записанных живых соседей нет) — появляются на местах.
@Test @UIActor func replacingAllDataWhileScrolledDoesNotFlyNewRowsIn() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<40)) { Plain(id: $0) }); settle(s)
  userScroll(s, to: 300)
  let scroll = nodes(s).scroll
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: Array(100..<140)) { Plain(id: $0) }) }
  s.commit()
  #expect(s.tree.scroll(scroll).offset.y == 0)                                       // доводка −300 была
  #expect(!rows(s).isEmpty && rows(s).allSatisfy { dy(s, $0) == 0 } && !s.tree.isAnimating)
}

/// Замена части данных: две строки над якорем удалены (доводка −40), новая строка — сразу под уцелевшей строкой якоря.
/// Новая едет вместе с соседом-якорем (0), а не на доводку; строки выше съезжают вниз на доводку, ниже — вниз на её высоту.
@Test @UIActor func newRowNextToTheSurvivingAnchorMovesWithItsNeighbour() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<40)) { Plain(id: $0) }); settle(s)
  userScroll(s, to: 300)                                                             // якорь — строка 15
  let (scroll, list) = nodes(s)
  let ids = Array(0..<13) + [15, 100] + Array(16..<40)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: ids) { Plain(id: $0) }) }
  s.commit()
  #expect(s.tree.scroll(scroll).offset.y == 260)
  let first = Int(s.tree.list(list).first)
  for (k, n) in rows(s).enumerated() {
    let id = ids[first + k]
    #expect(dy(s, n) == (id == 15 || id == 100 ? 0 : first + k < 13 ? -40 : -20), "строка \(id)")
  }
}

/// Строка выросла (в ней появилась вторая полоса) — подъём записи от её столбца доходит до .list: строки ниже съезжают.
@Test @UIActor func rowGrowingUnderAnimationSlidesRowsBelow() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<10)) { Grow(id: $0, tall: false) }); settle(s)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: Array(0..<10)) { Grow(id: $0, tall: $0 == 3) }) }
  s.commit()
  let r = rows(s)
  #expect(s.tree.frames[Int(r[4])].origin.y == 100)
  #expect(r[0...3].allSatisfy { dy(s, $0) == 0 } && r[4...].allSatisfy { dy(s, $0) == -20 })
  clock.now = 0.5; s.commit()
  #expect(rows(s)[4...].allSatisfy { dy(s, $0) == -10 })
}

/// Лист строки 0 вырос сменой props под анимацией (список детей тот же) — FLIP пишется, как у `place`: строки ниже
/// едут от старых мест.
@UIActor private func leafGrowthSlidesRowsBelow<R: View>(_ row: @escaping (Int, Bool) -> R) {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<10)) { row($0, false) }); settle(s)
  let before = s.tree.frames[Int(rows(s)[1])].origin.y
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: Array(0..<10)) { row($0, $0 == 0) }) }
  s.commit()
  let r = rows(s)
  let grow = s.tree.frames[Int(r[1])].origin.y - before
  #expect(grow > 0 && r.count > 1)
  #expect(dy(s, r[0]) == 0 && r[1...].allSatisfy { abs(dy(s, $0) + grow) < 1e-3 }, "grow \(grow)")
  clock.now = 0.5; s.commit()
  #expect(rows(s)[1...].allSatisfy { abs(dy(s, $0) + grow / 2) < 1e-3 })
}

@Test @UIActor func textLineLimitLiftedUnderAnimationSlidesRowsBelow() {
  leafGrowthSlidesRowsBelow { _, open in
    Text("раз два три четыре пять шесть семь восемь девять десять").lineLimit(open ? 0 : 2)
  }
}

@Test @UIActor func symbolGrowingUnderAnimationSlidesRowsBelow() {
  leafGrowthSlidesRowsBelow { _, big in Image(systemName: "heart").font(.system(size: big ? 34 : 17)) }
}

/// Прокрутка под анимацией без смены данных: строки, пришедшие в окно и ушедшие из него, — без переходов и призраков.
@Test @UIActor func scrollingUnderAnimationRunsNoRowTransitions() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<60)) { Fade(id: $0) }); settle(s)
  let (scroll, list) = nodes(s)
  let before = s.tree.list(list).first
  let sp = s.tree.scroll(scroll)
  s.scrollOffsets.set(sp.id, SIMD2(0, 600), shift: sp.shift)
  s.syncScrolls()                                                                    // окно этого прохода — уже у 600
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: Array(0..<60)) { Fade(id: $0) }) }
  s.commit()
  #expect(s.tree.list(list).first != before)
  #expect(ghosts(s).isEmpty && !s.tree.nodes.contains { $0.flags.contains(.ghost) })
  #expect(rows(s).allSatisfy { opacity(s, $0) == 1 })
  #expect(!s.tree.animations.entries.contains { $0.property == .opacity })
}

@Test @UIActor func withoutAnimationRowsNeitherSlideNorLeaveGhosts() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Feed(ids: Array(0..<10)) { Fade(id: $0) }); settle(s)
  s.setContent(Feed(ids: [0, 1, 2, 3, 4, 99, 5, 6, 7, 8, 9]) { Fade(id: $0) }); s.commit()
  s.setContent(Feed(ids: [0, 1, 2, 3, 4, 5, 7, 8, 9]) { Fade(id: $0) }); s.commit()
  #expect(ghosts(s).isEmpty && rows(s).allSatisfy { dy(s, $0) == 0 && opacity(s, $0) == 1 })
  #expect(!s.tree.isAnimating && s.tree.flipParents.isEmpty && s.tree.listFlips.isEmpty)
}

/// Reduce Motion: FLIP нет — строки встают на места сразу; переход с края — растворение.
@Test @UIActor func reduceMotionDissolvesRowsWithoutSliding() throws {
  let clock = Clock()
  let s = scene(clock, reduceMotion: true)
  s.setContent(Feed(ids: Array(0..<10)) { Slide(id: $0) }); settle(s)
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: [0, 1, 2, 3, 4, 99, 5, 6, 7, 8, 9]) { Slide(id: $0) }) }
  s.commit()
  var r = rows(s)
  #expect(r.allSatisfy { dy(s, $0) == 0 } && opacity(s, r[5]) == 0)
  #expect(s.tree.transforms[Int(r[5])].translation == .zero)
  clock.now = 2; s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Feed(ids: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]) { Slide(id: $0) }) }
  s.commit()
  r = rows(s)
  #expect(ghosts(s).count == 1)
  let g = try #require(ghosts(s).first)
  #expect(s.tree.transforms[Int(g)].translation == .zero && r.allSatisfy { dy(s, $0) == 0 })
  clock.now = 2.5; s.commit()
  #expect(abs(opacity(s, g) - 0.5) < 1e-4)
}
