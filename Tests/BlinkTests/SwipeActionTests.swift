import Testing
@testable import Blink

@Test @UIActor func swipeActionsRevealOneRowAndExposeNamedActions() throws {
  let scene = Scene(viewport: SIMD2(320, 200))
  scene.enableAccessibility()
  var open: Int?
  var performed: [Int] = []
  let binding = Binding(get: { open }, set: { open = $0 })
  scene.setContent(List(0..<2, estimatedRowHeight: 64) { row in
    Text("Row \(row)").frame(height: 64)
      .accessibilityIdentifier("row.\(row)")
      .swipeActions(id: row, openRow: binding, allowsFullSwipe: false, actions: [
        SwipeAction("Pin", tint: .black) { performed.append(row) },
      ])
  })
  scene.commit()
  scene.commit()

  func swipe(_ y: Float, by dx: Float, cancelled: Bool = false) throws {
    let point = SIMD2<Float>(200, y)
    let id = try #require(scene.source.hitTest(point, mask: .drag))
    let end = point + SIMD2(dx, 0)
    scene.handle(GestureEvent(kind: .dragChanged, target: id, location: end, translation: SIMD2(dx, 0)))
    scene.handle(GestureEvent(kind: .dragEnded, target: id, location: end, translation: SIMD2(dx, 0),
                              isCancelled: cancelled))
    scene.commit()
  }

  try swipe(32, by: 100)
  #expect(open == nil)
  try swipe(32, by: -100)
  #expect(open == 0)
  try swipe(96, by: -100)
  #expect(open == 1)
  try swipe(96, by: 100, cancelled: true)
  #expect(open == 1)
  #expect(performed.isEmpty)

  let items = FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility)
  let row = try #require(items.first { $0.props.identifier == "row.1" })
  let action = try #require(row.props.action(.named("Pin")))
  scene.handle(GestureEvent(kind: .accessibilityAction, target: action.id, location: .zero))
  #expect(open == nil)
  #expect(performed == [1])
}
