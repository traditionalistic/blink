import Testing
import Synchronization
@testable import Blink

private final class Calls: Sendable {
  private let n = Mutex(0)
  func bump() { n.withLock { $0 += 1 } }
  var count: Int { n.withLock { $0 } }
}

private struct Profile: View {
  var name: String
  var body: some View {
    VStack {
      Text("Profile").accessibilityAddTraits(.header)
      HStack { Text(name); Text("online") }.accessibilityElement()
      Text("debug").accessibilityHidden()
      Text("visible").accessibilityHidden(false)
      Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}
        .accessibilityLabel("Close").accessibilityHint("Closes profile")
    }
  }
}

@UIActor private func resolved(_ scene: Scene) -> [AccessibilityProps] {
  FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility).map(\.props)
}

@Test @UIActor func modifiersDescribeElementsOnceAccessibilityIsEnabled() {
  let scene = Scene(viewport: SIMD2(200, 400))
  scene.setContent(Profile(name: "Ann"))
  scene.commit()
  #expect(scene.source.snapshot.accessibility.isEmpty && !scene.isAccessibilityEnabled)
  scene.enableAccessibility()
  #expect(scene.isAccessibilityEnabled)
  #expect(scene.commit())                                    // дерево то же, snapshot пересобран уже с accessibility
  #expect(resolved(scene) == [
    AccessibilityProps(label: "Profile", traits: .header),
    AccessibilityProps(label: "Ann, online"),
    AccessibilityProps(label: "visible", traits: .staticText),
    AccessibilityProps(label: "Close", hint: "Closes profile", traits: .button),
  ])
  #expect(!scene.commit())                                   // включение одноразовое: тихий commit тих
  scene.setContent(Profile(name: "Bob"))
  scene.commit()
  #expect(resolved(scene)[1].label == "Bob, online")
}

@Test @UIActor func enablingAccessibilitySchedulesACommit() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Text("Hi"))
  scene.commit()
  scene.enableAccessibility()
  for _ in 0..<200 where scene.source.snapshot.accessibility.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
  #expect(resolved(scene) == [AccessibilityProps(label: "Hi", traits: .staticText)])
}

@Test @UIActor func mirrorObserverFiresOnEveryPublishWhileAccessibilityIsOn() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let calls = Calls()
  scene.observeMirror { calls.bump() }
  scene.setContent(Text("a")); scene.commit()
  #expect(calls.count == 0)                                  // ни скроллов, ни accessibility
  scene.enableAccessibility(); scene.commit()
  #expect(calls.count == 1)
  scene.setContent(Text("b")); scene.commit()
  #expect(calls.count == 2)
  #expect(!scene.commit() && calls.count == 2)               // тихий commit наблюдателя не зовёт
}
