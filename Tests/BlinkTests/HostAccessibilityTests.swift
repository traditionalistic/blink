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
        .accessibilityIdentifier("go")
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
  #expect(go.accessibilityIdentifier == "go")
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

/// Пузырь, центр которого закрыт чужой целью (сценарий ревью плана 14): тап в центре ушёл бы верхней цели.
private struct Covered: View {
  let bubble: TapLog
  let cover: TapLog
  var body: some View {
    ZStack {
      Rectangle(fill: .white).frame(width: 80, height: 40).onTapGesture { bubble.count += 1 }.accessibilityLabel("Bubble")
      Rectangle(fill: .black).frame(width: 20, height: 20).onTapGesture { cover.count += 1 }.accessibilityLabel("Link")
    }
  }
}

/// Адресная активация (решение 2 плана 18): двойной тап VoiceOver по элементу зовёт его цель, а не верхнюю в центре.
@MainActor
@Test func activationCallsTheElementsOwnTargetUnderACover() async throws {
  let bubble = TapLog(), cover = TapLog()
  let (view, scene, loop) = try await host(size: SIMD2(100, 100)) { $0.setContent(Covered(bubble: bubble, cover: cover)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }                 // host держит сцену weak
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 2 })
  let els = try #require(view.accessibilityElements as? [UIAccessibilityElement])
  #expect(els.map(\.accessibilityLabel) == ["Bubble", "Link"])
  #expect(els[0].accessibilityActivate())
  #expect(await eventually { bubble.count == 1 })
  #expect(els[1].accessibilityActivate())
  #expect(await eventually { cover.count == 1 && bubble.count == 1 })
}

/// Цель элемента исчезла после пересборки зеркала (I1 ревью задачи 1): активация не сообщает успех по устаревшей цели —
/// сверяется с последним snapshot'ом и уходит в тап по центру, где цели нет.
@MainActor
@Test func activationOfAVanishedTargetReportsFailure() async throws {
  let taps = TapLog()
  let (view, scene, loop) = try await host(size: SIMD2(100, 100)) {
    $0.setContent(Rectangle(fill: .white).frame(width: 60, height: 30).onTapGesture { taps.count += 1 }
      .accessibilityLabel("Go"))
  }
  defer { loop.stop() }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 1 })
  let go = try #require(view.accessibilityElements?.first as? UIAccessibilityElement)
  await Task { @UIActor in scene.setContent(Rectangle(fill: .white).frame(width: 60, height: 30)) }.value
  #expect(await eventuallyOnMain { scene.source.snapshot.hits.isEmpty })
  #expect(!go.accessibilityActivate())
  try await Task.sleep(for: .milliseconds(50))
  #expect(await Task { @UIActor in taps.count }.value == 0)
}

@MainActor private final class Spoken {
  var texts: [String] = []
}

/// Объявление (решение 6 плана 18): post() с любого потока доходит до main; VoiceOver в тесте выключен — хук видит
/// вызов до проверки `isVoiceOverRunning`.
@MainActor
@Test func announcementHopsToMain() async {
  let spoken = Spoken()
  AccessibilityNotification.willPost = { spoken.texts.append($0) }
  defer { AccessibilityNotification.willPost = nil }
  await Task.detached { AccessibilityNotification.Announcement("Новое сообщение: hi").post() }.value
  #expect(await eventuallyOnMain { spoken.texts == ["Новое сообщение: hi"] })
}
#endif
