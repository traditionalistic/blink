import Testing
@testable import Blink

/// Решение 2 плана 19: доводка к цели — реестр сцены (`Scene.scrollTargets`) и чистая функция
/// `ScrollTargetResolver.resolve`, которую main зовёт в scrollViewWillEndDragging (вызов делегата — HostScrollTests).

/// Своя доводка: к 0 или к 180 по вертикали (координаты ScrollGeometry), что ближе.
private struct Snap: ScrollTargetBehavior, Equatable {
  func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext) {
    target.offset.y = target.offset.y < 90 ? 0 : 180
  }
}

private struct Snapped: View {
  var height: Float = 1000
  var body: some View { ScrollView { Rectangle(fill: .white).frame(height: height) }.scrollTargetBehavior(Snap()) }
}

@UIActor private func resolve(_ s: Scene, _ proposed: SIMD2<Double>, velocity: Double = 0) throws -> SIMD2<Double> {
  let info = s.source.snapshot.scrolls[0]
  let entry = try #require(s.scrollTargets.withLock { $0[info.id] })
  return ScrollTargetResolver.resolve(entry, info, proposed: proposed, velocity: SIMD2(0, velocity))
}

@Test @UIActor func customBehaviorMovesTheTargetAndItIsClamped() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Snapped()); s.commit()
  #expect(try resolve(s, SIMD2(0, 120)) == SIMD2(0, 180))
  #expect(try resolve(s, SIMD2(0, 50)) == SIMD2(0, 0))
  s.setContent(Snapped(height: 250)); s.commit()                  // предел 150
  #expect(try resolve(s, SIMD2(0, 120)) == SIMD2(0, 150))
}

/// Карточки по height pt; aligned — `.viewAligned`, иначе без доводки.
private struct Cards: View {
  var height: Float = 100
  var aligned = true
  var body: some View {
    let s = ScrollView { ForEach(0..<10) { _ in Rectangle(fill: .white).frame(height: height) } }
    return aligned ? s.scrollTargetBehavior(.viewAligned) : s
  }
}

/// `.viewAligned`: по скорости — следующее начало карточки в её сторону, без скорости — ближайшее. Точки следуют за
/// раскладкой и появляются, когда поведение включили без смены раскладки.
@Test @UIActor func viewAlignedStopsAtAChildEdgeByVelocity() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Cards()); s.commit()
  #expect(try resolve(s, SIMD2(0, 130), velocity: 500) == SIMD2(0, 200))
  #expect(try resolve(s, SIMD2(0, 130), velocity: -500) == SIMD2(0, 100))
  #expect(try resolve(s, SIMD2(0, 130)) == SIMD2(0, 100))
  #expect(try resolve(s, SIMD2(0, 170)) == SIMD2(0, 200))
  s.setContent(Cards(height: 60)); s.commit()
  #expect(try resolve(s, SIMD2(0, 130), velocity: 500) == SIMD2(0, 180))
  let late = Scene(viewport: SIMD2(100, 100))
  late.setContent(Cards(aligned: false)); late.commit()
  late.setContent(Cards(aligned: true)); late.commit()
  #expect(try resolve(late, SIMD2(0, 130), velocity: 500) == SIMD2(0, 200))
}

/// Карточки 100 pt в `VStack(spacing: 8)` под `.padding(20)` — контент одной обёрткой.
private struct Stacked: View {
  var body: some View {
    ScrollView { VStack(spacing: 8) { ForEach(0..<10) { _ in Rectangle(fill: .white).frame(height: 100) } }.padding(20) }
      .scrollTargetBehavior(.viewAligned)
  }
}

/// Контент — один высокий лист; или высокая карточка между короткими.
private struct Tall: View {
  var single: Bool
  var body: some View {
    let s = ScrollView {
      if single {
        Rectangle(fill: .white).frame(height: 3000)
      } else {
        VStack(spacing: 0) {
          Rectangle(fill: .white).frame(height: 100)
          Rectangle(fill: .white).frame(height: 3000)
          Rectangle(fill: .white).frame(height: 100)
        }
      }
    }
    return s.scrollTargetBehavior(.viewAligned)
  }
}

/// Ревью задачи 2, Important 1: точки — дети первой ноды с ≥ 2 живыми детьми под обёртками (VStack под padding), в
/// координатах контента; начало дальше экрана от цели UIKit не берётся — высокий контент не отбрасывает к началу.
@Test @UIActor func viewAlignedLooksThroughWrappersAndSkipsFarEdges() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Stacked()); s.commit()                                           // начала 20, 128, 236, 344…
  #expect(try resolve(s, SIMD2(0, 300), velocity: 500) == SIMD2(0, 344))
  #expect(try resolve(s, SIMD2(0, 300), velocity: -500) == SIMD2(0, 236))
  #expect(try resolve(s, SIMD2(0, 300)) == SIMD2(0, 344))
  for single in [true, false] {
    let t = Scene(viewport: SIMD2(100, 100))
    t.setContent(Tall(single: single)); t.commit()
    #expect(try resolve(t, SIMD2(0, 1500)) == SIMD2(0, 1500))
    #expect(try resolve(t, SIMD2(0, 1500), velocity: 500) == SIMD2(0, 1500))
  }
}

private struct SnappedList: View {
  var ids: [Int]
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.scrollTargetBehavior(Snap())
  }
}

/// У List цель — в координатах ScrollGeometry (от верха строки 0): resolve переводит из координат UIScrollView и обратно
/// через lead. `.viewAligned` у List ничего не делает.
@Test @UIActor func listTargetsAreInGeometryCoordinates() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(SnappedList(ids: Array(0..<100))); s.commit(); s.commit()
  s.setContent(SnappedList(ids: Array(-50..<100))); s.commit(); s.commit()   // lead 1000
  #expect(s.source.snapshot.scrolls[0].lead == 1000)
  #expect(try resolve(s, SIMD2(0, -900)) == SIMD2(0, -820))                    // 100 от строки 0 → 180
  let a = Scene(viewport: SIMD2(100, 100))
  a.setContent(List(0..<100, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
    .scrollTargetBehavior(.viewAligned))
  a.commit()
  #expect(try resolve(a, SIMD2(0, 130), velocity: 500) == SIMD2(0, 130))
}

private struct Switching: View {
  var mode: Int
  var body: some View {
    let s = ScrollView { Rectangle(fill: .white).frame(height: 1000) }
    switch mode {
    case 0: return s.scrollTargetBehavior(Snap())
    case 1: return s.scrollTargetBehavior(.paging)
    default: return s
    }
  }
}

/// Реестр держит только доводку не-пейджинга и только пока жив скролл; пейджинг — флаг зеркала, как раньше.
@Test @UIActor func registryHoldsNonPagingBehaviorsWhileTheScrollLives() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Switching(mode: 0)); s.commit()
  let scroll = s.tree.children(of: s.root)[0]
  let id = s.tree.scroll(scroll).id
  #expect(s.scrollTargets.withLock { $0[id] } != nil && !s.tree.scroll(scroll).paging)
  s.setContent(Switching(mode: 1)); s.commit()
  #expect(s.scrollTargets.withLock { $0[id] } == nil && s.tree.scroll(scroll).paging)
  s.setContent(Switching(mode: 2)); s.commit()
  #expect(s.scrollTargets.withLock { $0[id] } == nil && !s.tree.scroll(scroll).paging)
  s.setContent(Switching(mode: 0)); s.commit()
  s.setContent(Rectangle(fill: .white)); s.commit()
  #expect(s.scrollTargets.withLock { $0.isEmpty })
}

/// Лента карточек 100 pt в `HStack(spacing: 10)` с подложкой (или накладкой) — zstack с frameFlags над стеком.
private struct Rail: View {
  var overlay: Bool
  var body: some View {
    let cards = HStack(spacing: 10) { ForEach(0..<10) { _ in Rectangle(fill: .white).frame(width: 100) } }
    return ScrollView(.horizontal) {
      if overlay { cards.overlay { Rectangle(fill: .black) }.padding(20) }
      else { cards.background { Rectangle(fill: .black) }.padding(20) }
    }
    .scrollTargetBehavior(.viewAligned)
  }
}

/// Финальное ревью плана 21, FIX-NOW 1: `.background {}`/`.overlay {}` у контента не подменяют точки — обход шагает в
/// базу zstack и берёт начала карточек стека (20, 130, 240…), а не базы с подложкой.
@Test @UIActor func viewAlignedLooksThroughBackgroundAndOverlay() throws {
  for overlay in [false, true] {
    let s = Scene(viewport: SIMD2(100, 100))
    s.setContent(Rail(overlay: overlay)); s.commit()
    let info = s.source.snapshot.scrolls[0]
    let entry = try #require(s.scrollTargets.withLock { $0[info.id] })
    #expect(ScrollTargetResolver.resolve(entry, info, proposed: SIMD2(150, 0), velocity: .zero) == SIMD2(130, 0))
    #expect(ScrollTargetResolver.resolve(entry, info, proposed: SIMD2(150, 0), velocity: SIMD2(500, 0)) == SIMD2(240, 0))
  }
}
