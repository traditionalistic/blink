#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@UIActor private final class ShortcutCalls {
  var values: [String] = []
}

private struct ShortcutScreen: View {
  let calls: ShortcutCalls
  let value: String
  var key: KeyboardShortcut.Key = .character("k")
  var disabled = false

  var body: some View {
    VStack {
      Button("Refresh") { calls.values.append(value) }
        .keyboardShortcut(KeyboardShortcut(key, modifiers: [.command, .shift]))
        .disabled(disabled)
      Text("Secondary action")
        .keyboardShortcut(KeyboardShortcut(.character("k"), modifiers: [.command, .shift]), title: "Secondary") {
          calls.values.append("secondary")
        }
    }
  }
}

@MainActor
@Test func hardwareCommandsFollowTheCurrentEnabledViewAndDiscardStaleCommands() async throws {
  let scene = Scene(viewport: SIMD2(200, 200))
  let calls = await Task { @UIActor in ShortcutCalls() }.value
  await Task { @UIActor in scene.setContent(ShortcutScreen(calls: calls, value: "old")) }.value
  let controller = BlinkScreenController(scene: scene)
  let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
  window.rootViewController = controller
  window.makeKeyAndVisible()
  defer { window.isHidden = true }

  #expect(await eventuallyOnMain { controller.keyCommands?.filter { $0.input == "k" }.count == 1 })
  let first = try #require(controller.keyCommands?.first { $0.input == "k" })
  #expect(first.discoverabilityTitle == "Refresh")
  #expect(first.modifierFlags == [.command, .shift] && !first.wantsPriorityOverSystemBehavior)

  await Task { @UIActor in scene.setContent(ShortcutScreen(calls: calls, value: "updated")) }.value
  controller.handleKeyboardShortcut(first)
  #expect(await eventually { calls.values == ["updated"] })

  await Task { @UIActor in scene.setContent(ShortcutScreen(calls: calls, value: "remapped", key: .character("r"))) }.value
  #expect(await eventuallyOnMain { controller.keyCommands?.contains { $0.input == "r" } == true })
  let remapped = try #require(controller.keyCommands?.first { $0.input == "r" })
  controller.handleKeyboardShortcut(first)
  controller.handleKeyboardShortcut(remapped)
  #expect(await eventually { calls.values == ["updated", "remapped"] })

  await Task { @UIActor in
    scene.setContent(ShortcutScreen(calls: calls, value: "disabled", key: .character("r"), disabled: true))
  }.value
  #expect(await eventuallyOnMain { controller.keyCommands?.filter { $0.input == "r" }.isEmpty == true })
  let secondary = try #require(controller.keyCommands?.first { $0.input == "k" })
  controller.handleKeyboardShortcut(remapped)
  controller.handleKeyboardShortcut(secondary)
  #expect(await eventually { calls.values == ["updated", "remapped", "secondary"] })

  controller.hostView.detach()
  #expect(controller.keyCommands?.contains { $0.input == "k" } != true)
}
#endif
