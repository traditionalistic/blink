#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@Test func contentSizeCategoriesMapToDynamicTypeSizes() {
  #expect(DynamicTypeSize(.extraSmall) == .xSmall && DynamicTypeSize(.large) == .large && DynamicTypeSize(.unspecified) == .large)
  #expect(DynamicTypeSize(.extraExtraExtraLarge) == .xxxLarge && DynamicTypeSize(.accessibilityMedium) == .accessibility1)
  #expect(DynamicTypeSize(.accessibilityExtraExtraExtraLarge) == .accessibility5)
}

@MainActor
@Test func hostPushesTraitsIntoSceneEnvironment() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Rectangle(fill: .white)) }
  defer { loop.stop() }
  let reduce = UIAccessibility.isReduceMotionEnabled
  #expect(await eventually { scene.environment.accessibilityReduceMotion == reduce })
  view.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
  view.traitOverrides.layoutDirection = .rightToLeft
  view.updateTraitsIfNeeded()
  #expect(await eventually { scene.environment.dynamicTypeSize == .accessibility5 && scene.environment.layoutDirection == .rightToLeft })
}

@MainActor
@Test func hostPushesUserInterfaceStyleIntoSceneEnvironment() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Rectangle(fill: .white)) }
  defer { loop.stop() }
  view.overrideUserInterfaceStyle = .dark
  view.updateTraitsIfNeeded()
  #expect(await eventually { scene.environment.colorScheme == .dark })
  view.overrideUserInterfaceStyle = .light
  view.updateTraitsIfNeeded()
  #expect(await eventually { scene.environment.colorScheme == .light })
}

@MainActor
@Test func hostRestylesAnExistingSceneWhenContrastChanges() async throws {
  let color = Color(light: .white, dark: .white, highContrastLight: .black, highContrastDark: .black)
  let (view, scene, loop) = try await host { $0.setContent(Circle().fill(color)) }
  defer { loop.stop() }
  view.traitOverrides.accessibilityContrast = .high
  view.updateTraitsIfNeeded()
  #expect(await eventually {
    scene.environment.colorSchemeContrast == .increased && scene.source.snapshot.paint.contains { $0.fill == .black }
  })
  view.traitOverrides.accessibilityContrast = .normal
  view.updateTraitsIfNeeded()
  #expect(await eventually {
    scene.environment.colorSchemeContrast == .standard && scene.source.snapshot.paint.contains { $0.fill == .white }
  })
}

@MainActor
@Test func hostUpdatesSizeClassesWhenTraitsChange() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Rectangle(fill: .white)) }
  defer { loop.stop() }
  view.traitOverrides.horizontalSizeClass = .compact
  view.traitOverrides.verticalSizeClass = .regular
  view.updateTraitsIfNeeded()
  #expect(await eventually {
    scene.environment.horizontalSizeClass == .compact && scene.environment.verticalSizeClass == .regular
  })
  view.traitOverrides.horizontalSizeClass = .regular
  view.traitOverrides.verticalSizeClass = .compact
  view.updateTraitsIfNeeded()
  #expect(await eventually {
    scene.environment.horizontalSizeClass == .regular && scene.environment.verticalSizeClass == .compact
  })
}

@UIActor private final class PhaseChanges {
  var values: [ScenePhase] = []
}

private struct PhaseRecordingView: View {
  @Environment(\.scenePhase) private var phase
  let changes: PhaseChanges

  var body: some View {
    Rectangle(fill: .white).onChange(of: phase) { _, phase in changes.values.append(phase) }
  }
}

@MainActor
@Test func windowPublishesLifecycleChangesInOrder() async throws {
  let changes = await Task { @UIActor in PhaseChanges() }.value
  let (view, scene, loop) = try await host { $0.setContent(PhaseRecordingView(changes: changes)) }
  defer { loop.stop() }
  #expect(await eventually { scene.environment.scenePhase == .inactive })
  let window = UIWindow(frame: view.frame)
  window.addSubview(view)
  let owner = window.windowScene
  let object = owner.map { $0 as AnyObject } ?? UIApplication.shared
  let notifications: (active: Notification.Name, inactive: Notification.Name,
                      background: Notification.Name, foreground: Notification.Name) = if owner == nil {
    (UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
     UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification)
  } else {
    (UIScene.didActivateNotification, UIScene.willDeactivateNotification,
     UIScene.didEnterBackgroundNotification, UIScene.willEnterForegroundNotification)
  }

  let center = NotificationCenter.default
  center.post(name: notifications.active, object: object)
  #expect(await eventually { changes.values.last == .active })
  let count = await Task { @UIActor in changes.values.count }.value
  if owner != nil {
    center.post(name: UIApplication.didEnterBackgroundNotification, object: UIApplication.shared)
    center.post(name: UIScene.didEnterBackgroundNotification, object: nil)
  }
  center.post(name: notifications.inactive, object: object)
  center.post(name: notifications.background, object: object)
  center.post(name: notifications.foreground, object: object)
  center.post(name: notifications.active, object: object)
  #expect(await eventually { Array(changes.values.dropFirst(count)) == [.inactive, .background, .inactive, .active] })

  view.detach()
  #expect(await eventually { scene.environment.scenePhase == .inactive && changes.values.last == .inactive })
}

/// Differentiate Without Color (Task 9 плана 21): host переписывает окружение корня системной настройкой.
@MainActor
@Test func hostPushesDifferentiateWithoutColorIntoSceneEnvironment() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Rectangle(fill: .white)) }
  defer { loop.stop() }
  let system = UIAccessibility.shouldDifferentiateWithoutColor
  await Task { @UIActor in scene.updateEnvironment { $0.accessibilityDifferentiateWithoutColor = !system } }.value
  view.syncEnvironment()
  #expect(await eventually { scene.environment.accessibilityDifferentiateWithoutColor == system })
}

private struct RightToLeftStrip: View {
  var body: some View {
    ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }
      .environment(\.layoutDirection, .rightToLeft)
  }
}

@MainActor
@Test func freshRightToLeftHorizontalScrollStartsAtItsEnd() async throws {
  let (view, _, loop) = try await host { $0.setContent(RightToLeftStrip()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(sv.contentSize.width == 300 && sv.contentOffset.x == 200)
}

private struct Strip: View {
  var body: some View { ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) } }
}

/// Направление живого горизонтального скролла сменилось: смещение отражается — видна та же часть контента.
@MainActor
@Test func liveHorizontalScrollMirrorsItsOffsetWhenDirectionFlips() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Strip()) }
  defer { withExtendedLifetime(scene) {}; loop.stop() }   // host держит сцену слабо
  let sv = try #require(view.scrollViews.values.first)
  sv.contentOffset = CGPoint(x: 30, y: 0)
  view.traitOverrides.layoutDirection = .rightToLeft
  view.updateTraitsIfNeeded()
  #expect(await eventuallyOnMain { sv.contentOffset.x == 170 })       // 300 − 100 − 30
  view.traitOverrides.layoutDirection = .leftToRight
  view.updateTraitsIfNeeded()
  #expect(await eventuallyOnMain { sv.contentOffset.x == 30 })
}
#endif
