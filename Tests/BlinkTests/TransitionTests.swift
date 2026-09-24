import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Полоса 20×20 сверху и под ней — вторая (цель тапа) с переходом, пока show.
private struct Pair: View {
  var show: Bool
  var transition: AnyTransition = .opacity
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 20, height: 20)
      if show { Rectangle(fill: .white).frame(width: 20, height: 20).onTapGesture {}.transition(transition) }
    }
  }
}

@UIActor private func scene(_ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  return s
}

/// Нижняя полоса в snapshot'е: op rect'а с origin.y 20 (смещение и opacity уже учтены).
@UIActor private func lower(_ s: Scene) -> FrameSnapshot.Op? {
  s.source.snapshot.ops.first { $0.kind == .rect && $0.frame.origin.y == 20 }
}

@Test @UIActor func insertionAnimatesFromTheActiveState() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true)) }
  s.commit()
  #expect(lower(s) == nil)                                              // opacity 0 — не рисуется
  clock.now = 0.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  clock.now = 1.1; s.commit()
  #expect(lower(s)?.opacity == 1 && !s.tree.isAnimating)
}

@Test @UIActor func removalLeavesAGhostThatFadesWithoutTargets() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: true)); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: false)) }
  s.commit()
  #expect(s.tree.count == nodes && s.tree.nodes.contains { $0.flags.contains(.ghost) })   // элемента нет, нода осталась
  clock.now = 0.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  #expect(!s.source.snapshot.ops.contains { $0.kind == .hit })          // призрак не цель
  clock.now = 1.1; s.commit()
  #expect(lower(s) == nil && s.tree.count == nodes - 4 && !s.tree.isAnimating)   // обёртка, жест, frame, rect
}

@Test @UIActor func withoutAnimationTransitionsDoNothing() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false)); s.commit()
  let nodes = s.tree.count
  s.setContent(Pair(show: true)); s.commit()
  #expect(lower(s)?.opacity == 1)
  s.setContent(Pair(show: false)); s.commit()
  #expect(s.tree.count == nodes && lower(s) == nil)
}

/// .move(edge: .leading): при вставке — на свою ширину (20) левее, к тождеству. Screen-преобразование берём из snapshot'а.
@Test @UIActor func moveEdgeUsesTheNodesOwnSize() throws {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false, transition: .move(edge: .leading))); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true, transition: .move(edge: .leading))) }
  s.commit()
  clock.now = 0.5; s.commit()
  let snap = s.source.snapshot
  let op = try #require(snap.ops.first { $0.kind == .rect && $0.transform != 0 })
  var screen = ContiguousArray<Affine2D>(), shifts = ContiguousArray<SIMD2<Float>>()
  snap.screenTransforms(deltas: [], into: &screen, shifts: &shifts)
  #expect(screen[Int(op.transform)].bounds(op.frame) == Rect(x: -10, y: 20, width: 20, height: 20))
}

@Test func transitionCombinatorsComposeStates() {
  let t = AnyTransition.move(edge: .top).combined(with: .opacity)
  #expect(t.insertion == TransitionState(opacity: 0, shift: SIMD2(0, -1)) && t.removal == t.insertion)
  let a = AnyTransition.asymmetric(insertion: .opacity, removal: .scale(scale: 0.5, anchor: .top))
  #expect(a.insertion == TransitionState(opacity: 0))
  #expect(a.removal == TransitionState(scale: SIMD2(0.5, 0.5), anchor: SIMD2(0.5, 0)))
  #expect(AnyTransition.slide.insertion.shift == SIMD2(-1, 0) && AnyTransition.slide.removal.shift == SIMD2(1, 0))
  #expect(AnyTransition.identity.insertion.isIdentity && !AnyTransition.scale.removal.isIdentity)
}

/// Быстро убрать и вернуть: призрак доигрывает, новая нода встаёт на место живых — рядом с ним.
@Test @UIActor func reinsertionDuringRemovalPlacesTheNewNodeAmongLiveOnes() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: true)); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: false)) }
  s.commit()
  clock.now = 0.2
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true)) }
  s.commit()
  #expect(s.tree.count == nodes + 4)                                    // призрак + новая
  clock.now = 3; s.commit()
  #expect(s.tree.count == nodes && lower(s)?.opacity == 1)
}

/// List или полоса — по флагу, обе с переходом opacity.
private struct Swap: View {
  var list: Bool
  var body: some View {
    ZStack {
      if list {
        List(0..<100) { _ in Rectangle(fill: .white).frame(height: 44) }.transition(.opacity)
      } else {
        Rectangle(fill: .black).transition(.opacity)
      }
    }
  }
}

/// Призрачный List, чей слот элемента-владельца достался новому листу без бокса: сдвиг его скролла (инерция UIScrollView
/// во время ухода) не должен метить чужой элемент на пересборку. Скролл призрака — уже не цель: в snapshot его нет.
@Test @UIActor func ghostListScrollDoesNotRebuildAReusedOwnerSlot() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 400))
  s.clock = { clock.now }
  s.setContent(Swap(list: true)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Swap(list: false)) }
  s.commit()
  let scroll = s.tree.scrolls.first { $0.node != RenderTree.none }!
  #expect(s.tree.nodes[Int(s.tree.nodes[Int(scroll.node)].parent)].flags.contains(.ghost))
  #expect(!s.tree.lists.isEmpty && s.tree.lists.allSatisfy { $0.owner == -1 })   // снят — не полагаясь на LIFO слотов
  clock.now = 0.1; s.commit()
  let snap = s.source.snapshot
  #expect(snap.scrolls.isEmpty && !snap.ops.contains { $0.kind == .pushScroll })   // не цель прокрутки
  #expect(snap.ops.contains { $0.kind == .rect && $0.frame.origin.y == 44 && abs($0.opacity - 0.9) < 1e-4 })   // строки гаснут
  clock.now = 0.2
  s.scrollOffsets.set(scroll.id, SIMD2(0, 3000))
  s.commit()                                                            // падал: nil-бокс в rebuildElement
  clock.now = 1.1; s.commit()
  #expect(!s.tree.isAnimating && !s.tree.scrolls.contains { $0.node != RenderTree.none })
}

/// Экранная рамка op'а с учётом трансформов snapshot'а.
private func screenBounds(_ snap: FrameSnapshot, _ op: FrameSnapshot.Op) -> Rect {
  var screen = ContiguousArray<Affine2D>(), shifts = ContiguousArray<SIMD2<Float>>()
  snap.screenTransforms(deltas: [], into: &screen, shifts: &shifts)
  return screen[Int(op.transform)].bounds(op.frame)
}

/// Внешний переход (opacity) вставляет поддерево, внутри которого чёрная полоса со своим переходом (scale).
private struct NestedReveal: View {
  var show: Bool
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 20, height: 20)
      if show {
        VStack(spacing: 0) {
          Rectangle(fill: .white).frame(width: 20, height: 20)
          Rectangle(fill: .black).frame(width: 20, height: 20).transition(.scale)
        }
        .transition(.opacity)
      }
    }
  }
}

/// Как у SwiftUI: анимируется переход только вставленной view, вложенный в неё — нет (его родитель не был разложен).
@Test @UIActor func nestedTransitionInsideAnInsertedSubtreeDoesNotAnimate() throws {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(NestedReveal(show: false)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(NestedReveal(show: true)) }
  s.commit()
  clock.now = 0.5; s.commit()
  let snap = s.source.snapshot
  let black = try #require(snap.paint.firstIndex { $0.fill == .black })
  let op = try #require(snap.ops.first { $0.kind == .rect && Int($0.paint) == black })
  #expect(abs(op.opacity - 0.5) < 1e-4 && op.transform == 0)           // внешний гаснет, внутренний не масштабирован
}

@Test @UIActor func animatedFirstMountDoesNotRunInsertionTransitions() {
  let clock = Clock()
  let s = scene(clock)
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true)) }
  s.commit()
  #expect(lower(s)?.opacity == 1 && !s.tree.isAnimating)
}

/// Приход с масштабом от левого верхнего угла: на полпути — 10×10 у угла.
@Test @UIActor func scaleInsertionGrowsFromItsAnchor() throws {
  let clock = Clock()
  let s = scene(clock)
  let t = AnyTransition.scale(scale: 0, anchor: .topLeading)
  s.setContent(Pair(show: false, transition: t)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true, transition: t)) }
  s.commit()
  clock.now = 0.5; s.commit()
  let op = try #require(s.source.snapshot.ops.first { $0.kind == .rect && $0.transform != 0 })
  #expect(screenBounds(s.source.snapshot, op) == Rect(x: 0, y: 20, width: 10, height: 10))
}

/// Уход без масштаба (opacity) посреди прихода `.scale(anchor: .topLeading)`: масштаб доезжает, якорь остаётся в углу.
@Test @UIActor func removalWithoutScaleKeepsTheInsertionAnchor() throws {
  let clock = Clock()
  let s = scene(clock)
  let t = AnyTransition.asymmetric(insertion: .scale(scale: 0, anchor: .topLeading), removal: .opacity)
  s.setContent(Pair(show: false, transition: t)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true, transition: t)) }
  s.commit()
  clock.now = 0.5; s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: false, transition: t)) }
  s.commit()
  var op = try #require(s.source.snapshot.ops.first { $0.kind == .rect && $0.transform != 0 })
  #expect(screenBounds(s.source.snapshot, op) == Rect(x: 0, y: 20, width: 10, height: 10))   // без скачка к центру
  clock.now = 0.75; s.commit()                                          // масштаб доезжает по кривой прихода
  op = try #require(s.source.snapshot.ops.first { $0.kind == .rect && $0.transform != 0 })
  #expect(screenBounds(s.source.snapshot, op) == Rect(x: 0, y: 20, width: 15, height: 15))
}

/// Полоса с переходом внутри composite-view — элемент ForEach без своей ноды.
private struct FadingBar: View {
  var body: some View { Rectangle(fill: .white).frame(width: 20, height: 20).transition(.opacity) }
}

private struct Bars: View {
  var items: [Int]
  var body: some View { VStack(spacing: 0) { ForEach(items, id: \.self) { _ in FadingBar() } } }
}

@Test @UIActor func removalThroughACompositeInForEachLeavesAGhost() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Bars(items: [0, 1])); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(Bars(items: [0])) }
  s.commit()
  #expect(s.tree.count == nodes && s.tree.nodes.contains { $0.flags.contains(.ghost) })
  clock.now = 0.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  clock.now = 1.1; s.commit()
  #expect(s.tree.count == nodes - 3 && !s.tree.isAnimating)             // обёртка, frame, rect
}

/// Своё @State: вставка и удаление идут точечной пересборкой элемента, не через setContent.
private struct StatefulReveal: View {
  @State fileprivate var show = false
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 20, height: 20)
      if show { Rectangle(fill: .white).frame(width: 20, height: 20).transition(.opacity) }
    }
  }
}

@Test @UIActor func stateChangeInsideWithAnimationRunsTransitions() {
  let clock = Clock()
  let s = scene(clock)
  let v = StatefulReveal()
  s.setContent(v); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { v.show = true }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  clock.now = 2; s.commit()
  withAnimation(.linear(duration: 1)) { v.show = false }
  s.commit()
  #expect(s.tree.nodes.contains { $0.flags.contains(.ghost) })
  clock.now = 2.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  clock.now = 3.1; s.commit()
  #expect(s.tree.count == nodes && lower(s) == nil && !s.tree.isAnimating)
}

@Test @UIActor func identityRemovalUnderAnimationFreesAtOnce() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: true, transition: .identity)); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: false, transition: .identity)) }
  s.commit()
  #expect(s.tree.count == nodes - 4 && !s.tree.nodes.contains { $0.flags.contains(.ghost) } && lower(s) == nil)
}

/// Внешний блок с переходом, внутри — полоса со своим переходом.
private struct NestedGhosts: View {
  var outer: Bool
  var inner: Bool
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 20, height: 20)
      if outer {
        VStack(spacing: 0) {
          Rectangle(fill: .white).frame(width: 20, height: 20)
          if inner { Rectangle(fill: .white).frame(width: 20, height: 20).transition(.opacity) }
        }
        .transition(.opacity)
      }
    }
  }
}

/// Внутренний призрак внутри внешнего: оба оседают одним tick'ом, и ни одна нода не утекает.
@Test @UIActor func nestedGhostsSettleTogether() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(NestedGhosts(outer: false, inner: false)); s.commit()
  let base = s.tree.count
  s.setContent(NestedGhosts(outer: true, inner: true)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(NestedGhosts(outer: true, inner: false)) }
  s.commit()
  clock.now = 0.5
  withAnimation(.linear(duration: 0.5)) { s.setContent(NestedGhosts(outer: false, inner: false)) }
  s.commit()
  clock.now = 0.9; s.commit()
  #expect(s.tree.nodes.filter { $0.flags.contains(.ghost) }.count == 2)
  clock.now = 1; s.commit()
  #expect(s.tree.count == base && !s.tree.isAnimating && !s.tree.nodes.contains { $0.flags.contains(.ghost) })
}

/// Стек со spacing 8: призрак средней полосы не занимает ни места, ни промежутка.
private struct SpacedRows: View {
  var items: [Int]
  var body: some View {
    VStack(spacing: 8) {
      ForEach(items, id: \.self) { _ in Rectangle(fill: .white).frame(width: 20, height: 20).transition(.opacity) }
    }
  }
}

@Test @UIActor func ghostTakesNoSpacingInAStack() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(SpacedRows(items: [0, 1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(SpacedRows(items: [0, 2])) }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(s.source.snapshot.ops.filter { $0.kind == .rect && $0.opacity > 0.99 }.map(\.frame.origin.y).sorted() == [0, 42])
  clock.now = 0.9; s.commit()
  #expect(s.source.snapshot.ops.contains { $0.kind == .rect && $0.frame.origin.y == 28 && $0.opacity < 0.99 })   // призрак ещё тут
  clock.now = 1; s.commit()
  #expect(s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame.origin.y).sorted() == [0, 28])
}

/// Строки с переходом opacity без `.animation(_:value:)`.
private struct FadeRows: View {
  var items: [Int]
  var body: some View {
    VStack(spacing: 0) {
      ForEach(items, id: \.self) { _ in Rectangle(fill: .white).frame(width: 20, height: 20).transition(.opacity) }
    }
  }
}

@UIActor private func solid(_ s: Scene) -> [Float] {
  s.source.snapshot.ops.filter { $0.kind == .rect && $0.opacity > 0.99 }.map(\.frame.origin.y).sorted()
}

/// Удаление, вставка и перестановка одним проходом, затем возврат id, чей призрак ещё жив, и удаление вставки посреди
/// прихода: всё оседает с точным числом нод.
@Test @UIActor func mixedCommitSettlesWithExactNodeCounts() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(FadeRows(items: [0, 1, 2, 3])); s.commit()
  let base = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(FadeRows(items: [3, 1, 4])) }
  s.commit()
  #expect(s.tree.nodes.filter { $0.flags.contains(.ghost) }.count == 2)
  clock.now = 0.3
  withAnimation(.linear(duration: 1)) { s.setContent(FadeRows(items: [0, 3])) }
  s.commit()
  clock.now = 5; s.commit()
  #expect(s.tree.count == base - 6 && solid(s) == [0, 20] && !s.tree.isAnimating)
}

/// Вставка и удаление до commit'а: нода ни разу не разложена, её призрак всё равно освобождается.
@Test @UIActor func insertThenRemoveBeforeLayoutFreesTheGhost() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(FadeRows(items: [0])); s.commit()
  let base = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(FadeRows(items: [0, 1])) }
  withAnimation(.linear(duration: 1)) { s.setContent(FadeRows(items: [0])) }
  s.commit()
  clock.now = 2; s.commit()
  #expect(s.tree.count == base && !s.tree.isAnimating)
}
