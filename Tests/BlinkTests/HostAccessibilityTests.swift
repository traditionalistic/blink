#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@UIActor private final class TapLog {
  var count = 0
  nonisolated init() {}
}

private struct Panel: View {
  let taps: TapLog
  var body: some View {
    VStack {
      Text("Title").accessibilityAddTraits(.header)
      Rectangle(fill: .white).frame(width: 60, height: 30).onTapGesture { taps.count += 1 }.accessibilityLabel("Go")
      ScrollView { ForEach(0..<30) { i in Text("row \(i)").frame(height: 20) } }.frame(height: 40)
    }
  }
}

@MainActor
@Test func hostExposesSceneElementsAfterTheFirstQuery() async throws {
  let taps = TapLog()
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Panel(taps: taps)) }
  defer { loop.stop() }
  #expect(view.accessibilityElements?.isEmpty == true)                  // первый запрос включает сборку…
  #expect(scene.isAccessibilityEnabled)
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 3 })   // …и после commit'а элементы есть
  let els = view.accessibilityElements ?? []
  let title = try #require(els[0] as? UIAccessibilityElement)
  #expect(title.accessibilityLabel == "Title" && title.accessibilityTraits == .header)
  let go = try #require(els[1] as? UIAccessibilityElement)
  #expect(go.accessibilityLabel == "Go" && go.accessibilityTraits == .button)
  #expect(go.accessibilityFrameInContainerSpace.size == CGSize(width: 60, height: 30))
  let sv = try #require(els[2] as? BlinkScrollView)
  let rows = sv.accessibilityElements ?? []
  #expect(rows.count >= 2 && (rows[0] as? UIAccessibilityElement)?.accessibilityLabel == "row 0")
  let second = try #require((rows[1] as? UIAccessibilityElement)?.accessibilityFrameInContainerSpace)
  #expect(second.minY >= 20 && second.minY < 40)                       // координаты контента скролла
  #expect(go.accessibilityActivate())                                  // двойной тап VoiceOver — тап сцены
  #expect(await eventually { taps.count == 1 })
}

@MainActor
@Test func elementObjectsSurviveRebuilds() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Text("One")) }
  defer { loop.stop() }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { (view.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "One" })
  let first = view.accessibilityElements?.first as AnyObject?
  await Task { @UIActor in scene.setContent(Text("Two")) }.value
  #expect(await eventuallyOnMain { (view.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "Two" })
  #expect(view.accessibilityElements?.first as AnyObject? === first)   // тот же объект: фокус VoiceOver не прыгает
}
#endif
