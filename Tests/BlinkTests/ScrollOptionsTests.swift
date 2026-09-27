import Testing
@testable import Blink

/// Задача 4 плана 16: `.scrollTargetBehavior(.paging)`, `.scrollIndicators(_:)`, `.scrollDisabled(_:)` доходят до
/// `ScrollPayload` (RenderTree) и `FrameSnapshot.ScrollInfo` (snapshot) — то, что зеркало UIScrollView на main
/// (`HostScrollTests`, iOS) ставит `isPagingEnabled`/`showsHorizontalScrollIndicator`/`isScrollEnabled` по.

@UIActor private func scrollNode(_ scene: Scene) -> Int32 { scene.tree.children(of: scene.root)[0] }

private struct Plain: View {
  var body: some View { ScrollView { Rectangle(fill: .white).frame(height: 300) } }
}

@Test @UIActor func scrollOptionsDefaultToNoPagingAutomaticIndicatorsAndEnabled() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Plain())
  #expect(scene.commit())
  let s = scrollNode(scene)
  #expect(!scene.tree.scroll(s).paging && scene.tree.scroll(s).indicators == .automatic && !scene.tree.scroll(s).disabled)
  let info = scene.source.scrolls[0]
  #expect(!info.paging && info.indicators == .automatic && !info.disabled)
}

private struct Paged: View {
  var body: some View {
    ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }
      .scrollTargetBehavior(.paging).scrollIndicators(.hidden).scrollDisabled(true)
  }
}

@Test @UIActor func scrollViewOptionsReachThePayloadAndTheSnapshot() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Paged())
  #expect(scene.commit())
  let s = scrollNode(scene)
  #expect(scene.tree.scroll(s).paging && scene.tree.scroll(s).indicators == .hidden && scene.tree.scroll(s).disabled)
  let info = scene.source.scrolls[0]
  #expect(info.paging && info.indicators == .hidden && info.disabled)
}

private struct VisibleList: View {
  var body: some View {
    List(0..<5, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .scrollTargetBehavior(.paging).scrollIndicators(.visible)
  }
}

@Test @UIActor func listOptionsReachThePayloadAndTheSnapshot() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(VisibleList())
  #expect(scene.commit())
  let s = scrollNode(scene)
  #expect(scene.tree.scroll(s).paging && scene.tree.scroll(s).indicators == .visible && !scene.tree.scroll(s).disabled)
  let info = scene.source.scrolls[0]
  #expect(info.paging && info.indicators == .visible && !info.disabled)
}

private struct Togglable: View {
  var paged: Bool
  var body: some View {
    var s = ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }
    if paged { s = s.scrollTargetBehavior(.paging).scrollIndicators(.hidden).scrollDisabled(true) }
    return s
  }
}

/// Смена флагов на пересборке доходит без пересоздания скролла (тот же id) и снова даёт снятое значение.
@Test @UIActor func scrollOptionsCanBeToggledAcrossRebuilds() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Togglable(paged: true))
  #expect(scene.commit())
  let s = scrollNode(scene)
  let id = scene.tree.scroll(s).id
  #expect(scene.tree.scroll(s).paging && scene.tree.scroll(s).indicators == .hidden && scene.tree.scroll(s).disabled)
  scene.setContent(Togglable(paged: false))
  #expect(scene.commit())
  let s2 = scrollNode(scene)
  #expect(scene.tree.scroll(s2).id == id)
  #expect(!scene.tree.scroll(s2).paging && scene.tree.scroll(s2).indicators == .automatic && !scene.tree.scroll(s2).disabled)
}

@Test func scrollInfoSameGeometryDiffersWhenOptionsChange() {
  var a = FrameSnapshot.ScrollInfo(id: 1, axis: .vertical, parent: -1, frame: Rect(x: 0, y: 0, width: 10, height: 10),
                                   origin: .zero, contentSize: SIMD2(10, 100), anchor: .zero, offset: .zero)
  let b = a
  #expect(a.sameGeometry(b))
  a.paging = true
  #expect(!a.sameGeometry(b))
  a = b; a.indicators = .hidden
  #expect(!a.sameGeometry(b))
  a = b; a.disabled = true
  #expect(!a.sameGeometry(b))
}
