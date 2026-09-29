import Testing
import Synchronization
@testable import Blink

private struct Feed: View {
  var count: Int
  var body: some View {
    ScrollView {
      ForEach(0..<count) { _ in Rectangle(fill: .white).frame(height: 50) }
    }
  }
}

private final class Counter: Sendable {
  private let value = Mutex(0)
  func bump() { value.withLock { $0 += 1 } }
  var count: Int { value.withLock { $0 } }
}

@UIActor private func scrollNode(_ scene: Scene) -> Int32 { scene.tree.children(of: scene.root)[0] }

@Test @UIActor func scrollViewBuildsScrollNodeWithStackedContent() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 60))
  #expect(scene.commit())
  let s = scrollNode(scene)
  #expect(scene.tree.nodes[Int(s)].kind == .scroll && scene.tree.scroll(s).contentSize == SIMD2(100, 3000))
  #expect(scene.tree.layoutProps[Int(s)].flexGrow == 1)
  #expect(scene.source.scrolls.count == 1 && scene.source.scrolls[0].contentSize == SIMD2(100, 3000))
  #expect(!scene.commit())
}

@Test @UIActor func commitPicksUpScrollOffsetsAndRecullsSnapshot() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 60))
  scene.commit()
  let s = scrollNode(scene)
  var frame = FrameBatches()
  let ctx = FrameContext(targetTime: 0)
  _ = scene.source.nextFrame(into: &frame, context: ctx)
  #expect(frame.rects.count == 6)                                       // [−200, 300): полосы 0…5
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 1000))
  #expect(scene.commit())                                               // только смещение: layout нет, snapshot новый
  #expect(scene.tree.scroll(s).offset == SIMD2(0, 1000) && scene.source.scrolls[0].offset == SIMD2(0, 1000))
  _ = scene.source.nextFrame(into: &frame, context: ctx)
  #expect(frame.rects.count == 10)                                      // [800, 1300)
  #expect(!scene.commit())
}

@Test @UIActor func scrollObserverFiresOnGeometryChangesOnly() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let calls = Counter()
  scene.observeMirror { calls.bump() }
  scene.setContent(Feed(count: 60)); scene.commit()
  #expect(calls.count == 1)                                             // скролл появился
  scene.scrollOffsets.set(scene.tree.scroll(scrollNode(scene)).id, SIMD2(0, 500)); scene.commit()
  #expect(calls.count == 1)                                             // смещение — не геометрия
  scene.setContent(Feed(count: 10)); scene.commit()
  #expect(calls.count == 2)                                             // контент теперь 500 pt
  scene.setContent(Rectangle(fill: .white)); scene.commit()
  #expect(calls.count == 3 && scene.source.scrolls.isEmpty)
}

@Test @UIActor func removedScrollDropsItsOffset() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 60)); scene.commit()
  let id = scene.tree.scroll(scrollNode(scene)).id
  scene.scrollOffsets.set(id, SIMD2(0, 300)); scene.commit()
  scene.setContent(Rectangle(fill: .white)); scene.commit()
  #expect(scene.scrollOffsets.offset(id) == nil && scene.tree.freedScrollIDs.isEmpty)
}

@Test @UIActor func scrollDidChangeCommitsOnUIActor() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 60))
  // Дождаться запланированного commit'а setContent (не звать commit() вручную): иначе он остаётся висеть в
  // commitTask и сам отработает на первом await ниже, подхватив offset через syncScrolls — тест прошёл бы
  // и с пустым scrollDidChange.
  await scene.commitTask?.value
  let s = scrollNode(scene)
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 700))
  scene.scrollDidChange(); scene.scrollDidChange()                      // второй вызов коалесцируется
  var seen = false
  for _ in 0..<200 where !seen {
    try? await Task.sleep(for: .milliseconds(5))
    seen = scene.tree.scroll(s).offset == SIMD2(0, 700)
  }
  #expect(seen)
}

/// Горизонтальная лента ячеек 72×100 (как лента сторис демо-ленты).
@UIActor private func rail() -> some View {
  ScrollView(.horizontal) {
    HStack(spacing: 8) { ForEach(0..<6) { _ in Rectangle(fill: .white).frame(width: 72, height: 100) } }
  }
}

/// Размер первой горизонтальной scroll-ноды дерева.
@UIActor private func railSize(_ scene: Scene) -> SIMD2<Float>? {
  let t = scene.tree
  return t.nodes.indices.first { t.nodes[$0].kind == .scroll && t.scroll(Int32($0)).axis == .horizontal }
    .map { t.frames[$0].size }
}

@Test @UIActor func horizontalScrollInListRowHugsContentHeight() {
  let scene = Scene(viewport: SIMD2(300, 600))
  scene.setContent(List(0..<1, estimatedRowHeight: 20) { _ in rail() })
  scene.commit()
  #expect(railSize(scene) == SIMD2(300, 100))
}

@Test @UIActor func horizontalScrollInVerticalScrollHugsContentHeightUnlessFramed() {
  let scene = Scene(viewport: SIMD2(300, 600))
  scene.setContent(ScrollView { VStack { rail(); Rectangle(fill: .white).frame(height: 50) } })
  scene.commit()
  #expect(railSize(scene) == SIMD2(300, 100))
  #expect(scene.tree.scroll(scrollNode(scene)).contentSize == SIMD2(300, 150))
  #expect(scene.tree.frames[Int(scrollNode(scene))].size == SIMD2(300, 600))   // вертикальный на весь экран — как был
  scene.setContent(ScrollView { VStack { rail().frame(height: 60) } })
  scene.commit()
  #expect(railSize(scene) == SIMD2(300, 60))
}
