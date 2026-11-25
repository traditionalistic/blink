import Testing
@testable import Blink

@Test @UIActor func disabledButtonInheritsAvailabilityAndKeepsItsLabel() throws {
  let scene = Scene(viewport: SIMD2(160, 120))
  scene.enableAccessibility()
  var taps = 0
  func install(disabled: Bool) {
    scene.setContent(Button(action: { taps += 1 }) {
      Label("Send", systemImage: "paperplane").frame(width: 120, height: 48)
    }
    .disabled(false)
    .disabled(disabled))
    scene.commit()
  }

  install(disabled: true)
  var item = try #require(FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility).first)
  #expect(item.props.label == "Send")
  #expect(item.props.traits.contains([.button, .notEnabled]))
  scene.handle(GestureEvent(kind: .tap, target: item.target, location: .zero))
  #expect(taps == 0)

  install(disabled: false)
  item = try #require(FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility).first)
  #expect(item.props.label == "Send")
  #expect(item.props.traits == .button)
  scene.handle(GestureEvent(kind: .tap, target: item.target, location: .zero))
  #expect(taps == 1)
}

@Test @UIActor func progressReportsClampedValuesAndPausesForReduceMotion() throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.enableAccessibility()
  func install(_ view: ProgressView, reduceMotion: Bool = false) {
    scene.setContent(view.frame(width: 100, height: 44).environment(\.accessibilityReduceMotion, reduceMotion))
    scene.commit()
  }
  func value() -> String? {
    FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility).first?.props.value
  }
  install(ProgressView("Upload", value: 2, total: 4))
  #expect(value() == "50 %")
  install(ProgressView("Upload", value: 9, total: 4))
  #expect(value() == "100 %")
  install(ProgressView("Upload", value: .nan, total: 4))
  #expect(value() == "0 %")
  install(ProgressView("Upload"))
  #expect(value() == "In progress")
  #expect(scene.hooks.timelines.count == 1)
  install(ProgressView("Upload"), reduceMotion: true)
  #expect(scene.hooks.timelines.isEmpty)
}
