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

@Test @UIActor func toggleUpdatesTheBindingAndExposesItsState() throws {
  let scene = Scene(viewport: SIMD2(180, 60))
  scene.enableAccessibility()
  var on = false
  let binding = Binding(get: { on }, set: { on = $0 })
  func install() -> FrameSnapshot.AccessibilityItem? {
    scene.setContent(Toggle("Bluetooth", isOn: binding))
    scene.commit()
    return FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility).first
  }
  let off = try #require(install())
  #expect(off.props.label == "Bluetooth")
  #expect(off.props.traits.contains([.button, .toggleButton]))
  #expect(off.props.value == "0")
  scene.handle(GestureEvent(kind: .tap, target: off.target, location: .zero))
  #expect(on)
  #expect(install()?.props.value == "1")
}

@Test @UIActor func sliderSnapsTouchAndAccessibilityToTheSameRange() throws {
  let scene = Scene(viewport: SIMD2(200, 44))
  scene.enableAccessibility()
  var value = 0.0
  let binding = Binding(get: { value }, set: { value = $0 })
  func install(_ direction: LayoutDirection) {
    scene.setContent(Slider("Scale", value: binding, in: 0...1, step: 0.3)
      .environment(\.layoutDirection, direction))
    scene.commit()
    scene.commit()
  }
  func tap(_ x: Float) throws {
    let point = SIMD2<Float>(x, 22)
    let id = try #require(scene.source.hitTest(point, mask: .tap))
    scene.handle(GestureEvent(kind: .tap, target: id, location: point))
  }

  install(.leftToRight)
  try tap(175)
  #expect(abs(value - 0.9) < 0.0001)
  let item = try #require(FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility).first)
  let increment = try #require(item.props.action(.increment))
  let decrement = try #require(item.props.action(.decrement))
  scene.handle(GestureEvent(kind: .accessibilityAction, target: increment.id, location: .zero))
  #expect(value == 1)
  scene.handle(GestureEvent(kind: .accessibilityAction, target: decrement.id, location: .zero))
  #expect(abs(value - 0.9) < 0.0001)

  install(.rightToLeft)
  try tap(180)
  #expect(value == 0)
}
