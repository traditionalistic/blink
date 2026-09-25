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
#endif
