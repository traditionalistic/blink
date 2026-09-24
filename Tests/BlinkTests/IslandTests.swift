import Testing
import Synchronization
@testable import Blink

/// Остров без UIKit: на Mac его view — простой объект; реконсиляция и snapshot от UIKit не зависят.
private struct Probe: _Island {
  let tag: Int
  @MainActor func _makeView() -> AnyObject { ProbeView(tag) }
  @MainActor func _updateView(_ view: AnyObject) { (view as! ProbeView).tag = tag }
}

@MainActor private final class ProbeView {
  var tag: Int
  init(_ t: Int) { tag = t }
}

private final class Calls: Sendable {
  private let n = Mutex(0)
  func bump() { n.withLock { $0 += 1 } }
  var count: Int { n.withLock { $0 } }
}

private struct Screen: View {
  var tag: Int
  var show = true
  var body: some View {
    VStack {
      Rectangle(fill: .white).frame(height: 30)
      if show { Probe(tag: tag).frame(width: 50, height: 20) }
    }
  }
}

private struct Feed: View {
  var body: some View { ScrollView { ForEach(0..<50) { i in Probe(tag: i).frame(height: 40) } } }
}

@Test @UIActor func islandLeafRegistersContentAndLandsInSnapshot() throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Screen(tag: 1))
  scene.commit()
  let s = scene.source.snapshot
  #expect(s.islands.count == 1)
  let item = s.islands[0]
  #expect(item.container == -1 && item.size == SIMD2(50, 20) && item.origin.y == 30 && item.opacity == 1)
  let node = try #require(scene.tree.nodes.firstIndex { $0.kind == .island })
  #expect(UInt32(bitPattern: scene.tree.nodes[node].payload) == item.id)
  #expect((scene.islands.entry(item.id)?.content as? Probe)?.tag == 1)
  #expect(!s.ops.contains { $0.node == Int32(node) })                  // Metal остров не рисует
}

@Test @UIActor func contentUpdateNotifiesTheMirrorWithoutANewSnapshot() throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  let calls = Calls()
  scene.observeMirror { calls.bump() }
  scene.setContent(Screen(tag: 1)); scene.commit()
  #expect(calls.count == 1)                                             // остров появился
  let id = scene.source.snapshot.islands[0].id
  let v1 = try #require(scene.islands.entry(id)).version
  scene.setContent(Screen(tag: 2))
  #expect(!scene.commit())                                              // дерево то же — snapshot не пересобран…
  #expect(calls.count == 2)                                             // …но main обязан позвать _updateView
  let e = try #require(scene.islands.entry(id))
  #expect(e.version > v1 && (e.content as? Probe)?.tag == 2)
  #expect(!scene.commit() && calls.count == 2)
}

@Test @UIActor func removingTheIslandDropsItFromTheRegistry() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Screen(tag: 1)); scene.commit()
  let id = scene.source.snapshot.islands[0].id
  scene.setContent(Screen(tag: 1, show: false)); scene.commit()
  #expect(scene.islands.entry(id) == nil && scene.source.snapshot.islands.isEmpty)
}

/// Видимо [0, 100) плюс по 2 экрана запаса: [−200, 300) — строки 0…7; при смещении 1000 — [800, 1300), строки 20…32.
/// Наблюдатель зеркала зовётся, когда прокрутка меняет острова кадра; смещение 10 их не меняет (координаты контента,
/// те же строки 0…7) — и не зовёт.
@Test @UIActor func islandsInsideAScrollUseContentCoordinatesAndAreCulled() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let calls = Calls()
  scene.observeMirror { calls.bump() }
  scene.setContent(Feed()); scene.commit()
  #expect(calls.count == 1)
  let s = scene.source.snapshot
  #expect(s.islands.count == 8 && s.islands.allSatisfy { $0.container == 0 })
  #expect(s.islands.map(\.origin.y) == (0..<8).map { Double($0 * 40) })
  let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
  scene.scrollOffsets.set(id, SIMD2(0, 10))
  #expect(scene.commit() && calls.count == 1)
  scene.scrollOffsets.set(id, SIMD2(0, 1000))
  #expect(scene.commit() && calls.count == 2)
  let t = scene.source.snapshot
  #expect(t.islands.count == 13 && t.islands.first?.origin.y == 800)
}

@Test @UIActor func islandTakesItsPlaceInAccessibilityOrder() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.enableAccessibility()
  scene.setContent(VStack { Text("Name"); Probe(tag: 1).frame(width: 50, height: 20) })
  scene.commit()
  let s = scene.source.snapshot
  let r = FrameSnapshot.AccessibilityItem.resolve(s.accessibility)
  #expect(r.map(\.kind) == [.element, .island])
  #expect(UInt32(bitPattern: r[1].index) == s.islands[0].id && r[1].origin == s.islands[0].origin)
}
