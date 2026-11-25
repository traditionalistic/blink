import Testing
@testable import Blink

@UIActor private final class MenuLog {
  var actions: [String] = []
}

@MainActor @Test func contextMenuUsesCurrentActionsAndDiscardsRemovedTargets() async throws {
  let scene = Scene(viewport: SIMD2(200, 120))
  let log = await Task { @UIActor in MenuLog() }.value
  let install: @UIActor @Sendable (String) -> Void = { title in
    scene.setContent(Text("A message").frame(width: 100, height: 40).contextMenu([
      ContextMenuItem(title, id: "reply") { log.actions.append(title) },
      ContextMenuItem("Duplicate", id: "reply") { log.actions.append("duplicate") },
      ContextMenuItem("Unavailable", enabled: false) { log.actions.append("unavailable") },
    ], preview: "A message"))
    scene.commit()
  }
  await Task { @UIActor in install("Old") }.value
  let target = try #require(scene.source.contextMenuTarget(at: SIMD2(50, 20)))
  #expect(target.bounds.size == SIMD2(100, 40))
  #expect(scene.islands.contextMenu(target.id)?.items.count == 2)
  #expect(scene.islands.hasContextMenus)
  await Task { @UIActor in install("New") }.value
  #expect(scene.source.contextMenuTarget(at: SIMD2(50, 20))?.id == target.id)
  scene.dispatch(ContextMenuEvent(target: target.id, item: "reply"))
  scene.dispatch(ContextMenuEvent(target: target.id, item: "Unavailable"))
  let first = await Task { @UIActor in
    let actions = log.actions
    scene.setContent(EmptyView())
    scene.commit()
    return actions
  }.value
  #expect(first == ["New"])
  scene.dispatch(ContextMenuEvent(target: target.id, item: "reply"))
  #expect(await Task { @UIActor in log.actions }.value == ["New"])
  #expect(!scene.islands.hasContextMenus)
  #expect(scene.islands.contextMenu(target.id) == nil)
}

@UIActor @Test func sensoryFeedbackOnlyEvaluatesOnTriggerChanges() {
  let scene = Scene(viewport: SIMD2(100, 100))
  var observed: [Int] = []
  for trigger in [0, 0, 1, 1, 2] {
    scene.setContent(Text("Trigger").sensoryFeedback(trigger: trigger) { old, new in
      observed.append(new - old)
      return nil
    })
    scene.commit()
  }
  #expect(observed == [1, 1])
}

#if canImport(UIKit)
import UIKit

@MainActor @Test func contextMenuInstallsAndExposesAccessibleCopyAndSelection() async throws {
  let text = "Message 😀 to copy"
  let (view, scene, loop) = try await host { scene in
    scene.setContent(ZStack {
      Text(text).frame(width: 95, height: 40).contextMenu([
        .copyText(text, title: "Copy"),
        .selectText(text, title: "Select text"),
        ContextMenuItem("Unavailable", enabled: false) { },
      ], preview: text).accessibilityLabel("Message")
      Text("Overlay").frame(width: 95, height: 40).accessibilityLabel("Overlay")
    })
  }
  let controller = UIViewController()
  let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
  window.rootViewController = controller
  controller.view.addSubview(view)
  window.isHidden = false
  defer { loop.stop(); view.detach(); window.isHidden = true }
  #expect(view.interactions.contains { $0 is UIContextMenuInteraction })
  func element(_ label: String) -> BlinkAccessibilityElement? {
    view.accessibilityElements?.compactMap { $0 as? BlinkAccessibilityElement }
      .first { $0.accessibilityLabel == label }
  }
  try #require(await eventuallyOnMain { element("Message") != nil && element("Overlay") != nil })
  #expect(element("Overlay")?.accessibilityCustomActions == nil)
  let actions = try #require(element("Message")?.accessibilityCustomActions)
  #expect(actions.map(\.name) == ["Copy", "Select text"])
  let target = try #require(scene.source.snapshot.hits.first { $0.mask.contains(.contextMenu) }).id
  let clipboard = UIPasteboard.general
  // Чтение содержимого в XCTest без активного приложения может ждать системного запроса на вставку.
  let beforeCopy = clipboard.changeCount
  #expect(actions[0].actionHandler?(actions[0]) == true)
  #expect(await eventuallyOnMain { clipboard.changeCount > beforeCopy })
  #expect(actions[1].actionHandler?(actions[1]) == true)
  let reader = try #require(controller.presentedViewController as? UINavigationController)
  let document = try #require(reader.topViewController?.view as? UITextView)
  #expect(document.isSelectable && !document.isEditable && document.text == text)
  document.selectedRange = NSRange(location: 8, length: 2)
  #expect(document.selectedRange == NSRange(location: 8, length: 2))
  let beforePartialCopy = clipboard.changeCount
  document.copy(nil)
  #expect(await eventuallyOnMain { clipboard.changeCount > beforePartialCopy })
  view.detach()
  #expect(!view.interactions.contains { $0 is UIContextMenuInteraction })
  #expect(!view.performContextAction("Copy", target: target, scene: scene))
}
#endif
