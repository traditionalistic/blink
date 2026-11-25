import Testing
@testable import Blink

@UIActor @Test func pagerPreservesIdentityAcrossScrollResizeAndReorder() async throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  var selected: Int? = 30
  let binding = Binding(get: { selected }, set: { selected = $0 })
  func install(_ ids: [Int], width: Float = 100, direction: LayoutDirection = .leftToRight) {
    scene.viewport = SIMD2(width, 100)
    scene.setContent(PagedScrollView(ids: ids, pageSize: SIMD2(width, 100), selection: binding) { _ in
      Rectangle(fill: .white)
    }.environment(\.layoutDirection, direction))
    scene.commit()
  }
  func offsetIs(_ expected: Double) async -> Bool {
    for _ in 0..<20 {
      scene.commit()
      if scene.source.snapshot.scrolls.first?.offset.x == expected { return true }
      await Task.yield()
    }
    return false
  }

  install([10, 20, 30, 40])
  try #require(await offsetIs(200))
  let scroll = try #require(scene.source.snapshot.scrolls.first)
  let node = try #require(scene.tree.scrollNode(id: scroll.id))
  scene.scrollOffset(node, to: 100, animated: false)
  scene.commit()
  #expect(selected == 20)

  install([40, 10, 20, 30], width: 150, direction: .rightToLeft)
  try #require(await offsetIs(150))
  #expect(selected == 20)

  selected = 10
  install([40, 10, 20, 30], width: 150, direction: .rightToLeft)
  try #require(await offsetIs(300))
  #expect(selected == 10)
}
