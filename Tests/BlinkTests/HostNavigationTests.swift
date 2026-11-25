#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@MainActor @Test func navigationKeepsCommonRouteControllersAndPublishesUIKitBack() async throws {
  let root = UIViewController()
  let navigator = BlinkNavigationController<Int>(root: root) { route in
    let controller = UIViewController()
    controller.title = String(route)
    return controller
  }
  let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
  window.rootViewController = navigator
  window.isHidden = false
  defer { window.isHidden = true }
  try #require(await eventuallyOnMain { root.viewIfLoaded?.window != nil })
  var published: [[Int]] = []
  navigator.onPathChange = { published.append($0) }

  navigator.setPath([1, 1], animated: false)
  let first = try #require(navigator.viewControllers.dropFirst().first)
  #expect(first !== navigator.viewControllers[2])
  navigator.setPath([1, 2], animated: false)
  #expect(first === navigator.viewControllers[1])
  navigator.setPath([1, 2], animated: false)
  #expect(navigator.popViewController(animated: false)?.title == "2")
  #expect(await eventuallyOnMain { navigator.path == [1] })
  #expect(published == [[1, 1], [1, 2], [1]])
}

@MainActor @Test func navigationAppliesTheLatestRequestedPathAfterAnAnimatedPush() async throws {
  let root = UIViewController()
  let navigator = BlinkNavigationController<Int>(root: root) { _ in UIViewController() }
  let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
  window.rootViewController = navigator
  window.isHidden = false
  defer { window.isHidden = true }
  try #require(await eventuallyOnMain { root.viewIfLoaded?.window != nil })

  navigator.setPath([1])
  let first = try #require(navigator.viewControllers.dropFirst().first)
  navigator.setPath([1, 2])
  navigator.setPath([1, 3], animated: false)
  try #require(await eventuallyOnMain { navigator.path == [1, 3] })
  #expect(navigator.viewControllers.count == 3)
  #expect(navigator.viewControllers[1] === first)
}

@MainActor @Test func nativeSheetReportsDismissalOnce() async throws {
  var dismissals = 0
  let sheet = BlinkSheetController(root: UIViewController()) { dismissals += 1 }
  let presentation = try #require(sheet.sheetPresentationController)
  #expect(presentation.detents.map(\.identifier) == [.medium, .large])
  #expect(dismissals == 0)

  sheet.presentationControllerDidDismiss(presentation)
  sheet.presentationControllerDidDismiss(presentation)
  try #require(await eventuallyOnMain { dismissals > 0 })
  #expect(dismissals == 1)
}
#endif
