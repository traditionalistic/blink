import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Столбец полос 20×20 по id.
private struct Rows: View {
  var items: [Int]
  var body: some View {
    VStack(spacing: 0) { ForEach(items, id: \.self) { _ in Rectangle(fill: .white).frame(width: 20, height: 20) } }
  }
}

@UIActor private func scene(_ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  return s
}

/// y нарисованных полос (frame + смещение) по порядку.
@UIActor private func drawn(_ s: Scene) -> [Float] {
  s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame.origin.y).sorted()
}

@Test @UIActor func removalSlidesTheRestIntoPlace() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1, 2])) }
  s.commit()
  #expect(drawn(s) == [20, 40])                                         // остались, где были
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [10, 30])
  clock.now = 1.1; s.commit()
  #expect(drawn(s) == [0, 20] && !s.tree.isAnimating)
}

@Test @UIActor func insertionPushesSiblingsSmoothly() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [0, 1, 2])) }
  s.commit()
  #expect(drawn(s) == [0, 0, 20])                                       // новая сразу на месте, соседи — ещё на старых
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [0, 10, 30])
}

@Test @UIActor func reorderSwapsSmoothly() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1, 0])) }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [10, 10])                                         // встречаются посередине
}

@Test @UIActor func withoutAnimationNothingSlides() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1, 2])); s.commit()
  s.setContent(Rows(items: [1, 2])); s.commit()
  #expect(drawn(s) == [0, 20] && !s.tree.isAnimating && !s.tree.hasLayoutAnimations && s.tree.flipParents.isEmpty)
}

/// Первая полоса в пустой, но разложенный столбец: запись без сдвигов не должна оставлять родителя в flipParents —
/// иначе следующая вставка в тот же столбец больше не едет.
@Test @UIActor func firstItemIntoAnEmptyColumnKeepsLaterInsertionsSliding() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1])) }
  s.commit()
  #expect(s.tree.flipParents.isEmpty && !s.tree.hasLayoutAnimations)
  clock.now = 2; s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [0, 1])) }
  s.commit()
  clock.now = 2.5; s.commit()
  #expect(drawn(s) == [0, 10])
}

/// Первый setContent под withAnimation: новым контейнерам не от чего ехать — они не записываются и не мешают потом.
@Test @UIActor func animatedFirstMountRecordsNothingAndLaterRemovalsSlide() {
  let clock = Clock()
  let s = scene(clock)
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [0, 1, 2])) }
  #expect(s.tree.flipParents.isEmpty)
  s.commit()
  clock.now = 2; s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1, 2])) }
  s.commit()
  clock.now = 2.5; s.commit()
  #expect(drawn(s) == [10, 30])
}

/// Столбец карточек как в демо: переходы на карточках, `.animation(_:value:)` на столбце.
private struct DemoColumn: View {
  var items: [Int]
  var body: some View {
    VStack(spacing: 8) {
      ForEach(items, id: \.self) { _ in
        Rectangle(fill: .white).frame(width: 20, height: 20)
          .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                  removal: .scale.combined(with: .opacity)))
      }
    }
    .animation(.linear(duration: 1), value: items)
  }
}

/// Демо: «Удалить» ×3, «Добавить», «Добавить» — вторая вставка сдвигает первую карточку плавно.
@Test @UIActor func demoSequenceDeleteAllThenAddTwiceSlides() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(DemoColumn(items: [0, 1, 2])); s.commit()
  for items in [[0, 1], [0], [], [3]] {
    s.setContent(DemoColumn(items: items)); s.commit()
    clock.now += 2; s.commit()
  }
  s.setContent(DemoColumn(items: [4, 3])); s.commit()
  clock.now += 0.5; s.commit()
  let solid = s.source.snapshot.ops.filter { $0.kind == .rect && $0.opacity > 0.99 }.map(\.frame.origin.y)
  #expect(solid == [14])                                                // карточка 3 на полпути 0 → 28; 4 ещё проявляется
}

/// Карточка раскрывается внутри своего VStack, следующая карточка — сосед карточки, не деталей («дядя»).
private struct Expandable: View {
  var expanded: Bool
  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        Rectangle(fill: .white).frame(width: 20, height: 20)
        if expanded { Rectangle(fill: .white).frame(width: 20, height: 20) }
      }
      Rectangle(fill: .black).frame(width: 20, height: 20)
    }
  }
}

@UIActor private func blackY(_ s: Scene) -> Float? {
  let snap = s.source.snapshot
  let black = snap.paint.firstIndex { $0.fill == .black }
  return snap.ops.first { $0.kind == .rect && Int($0.paint) == black }?.frame.origin.y
}

@Test @UIActor func expandAndCollapseSlideTheNextCard() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Expandable(expanded: false)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Expandable(expanded: true)) }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(blackY(s) == 30)                                              // 20 → 40
  clock.now = 2; s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Expandable(expanded: false)) }
  s.commit()
  clock.now = 2.5; s.commit()
  #expect(blackY(s) == 30)                                              // 40 → 20
  clock.now = 4; s.commit()
  #expect(blackY(s) == 20 && !s.tree.isAnimating)
}

/// Полосы 20×20 с переходом opacity.
private struct FadeRows: View {
  var items: [Int]
  var body: some View {
    VStack(spacing: 0) {
      ForEach(items, id: \.self) { _ in Rectangle(fill: .white).frame(width: 20, height: 20).transition(.opacity) }
    }
  }
}

/// Полосы 20×20 со своим `.offset(y: 5)` — его нода и есть ребёнок столбца, которого двигает FLIP.
private struct OffsetRows: View {
  var items: [Int]
  var body: some View {
    VStack(spacing: 0) { ForEach(items, id: \.self) { _ in Rectangle(fill: .white).frame(width: 20, height: 20).offset(y: 5) } }
  }
}

/// Средняя из трёх уходит призраком: третья едет вверх, пока призрак гаснет на своём месте.
@Test @UIActor func neighbourSlidesPastAFadingGhost() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(FadeRows(items: [0, 1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(FadeRows(items: [0, 2])) }
  s.commit()
  #expect(drawn(s) == [0, 20, 40])                                      // ничего не прыгнуло
  clock.now = 0.5; s.commit()
  let ops = s.source.snapshot.ops.filter { $0.kind == .rect }
  #expect(ops.filter { $0.opacity > 0.99 }.map(\.frame.origin.y).sorted() == [0, 30])
  #expect(ops.contains { $0.frame.origin.y == 20 && abs($0.opacity - 0.5) < 1e-4 })   // призрак
}

/// Пользовательское смещение 5 на съезжающей полосе: FLIP едет к модели смещения, а не к нулю.
@Test @UIActor func slideSettlesBackToTheUserOffset() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(OffsetRows(items: [0, 1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(OffsetRows(items: [1, 2])) }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [15, 35])
  clock.now = 2; s.commit()
  #expect(drawn(s) == [5, 25] && !s.tree.isAnimating)
}

/// Вторая перестановка посреди первой: продолжает с текущего положения и оседает на новой модели.
@Test @UIActor func secondReorderMidSlideRetargetsWithoutAJump() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1, 0])) }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [10, 10])
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [0, 1])) }
  s.commit()
  #expect(drawn(s) == [10, 10])                                         // без скачка
  clock.now = 1; s.commit()
  #expect(drawn(s) == [5, 15])
  clock.now = 2; s.commit()
  #expect(drawn(s) == [0, 20] && !s.tree.isAnimating)
}

/// Строки List под `.animation(_:value:)` (решение 1 плана 19): FLIP окна — в координатах UIScrollView плюс доводка
/// смещения скролла.
private struct AnimatedList: View {
  var items: [Int]
  var body: some View {
    List(items, id: \.self) { _ in Rectangle(fill: .white).frame(height: 20) }
      .animation(.linear(duration: 1), value: items)
  }
}

/// Вставка в начало у верха: прежние строки съезжают вниз со старых мест экрана, новая приходит сверху. op-пространство
/// строк здесь совпадает с экраном: base − lead и смещение скролла — оба −20 (новая строка ушла в отступ над origin).
@Test @UIActor func listPrependAtTheTopSlidesRowsDown() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(AnimatedList(items: [0, 1, 2])); s.commit()
  s.setContent(AnimatedList(items: [9, 0, 1, 2])); s.commit()
  #expect(drawn(s) == [-20, 0, 20, 40])
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [-10, 10, 30, 50])
  clock.now = 1.1; s.commit()
  #expect(drawn(s) == [0, 20, 40, 60] && !s.tree.isAnimating && s.tree.flipParents.isEmpty)
}
