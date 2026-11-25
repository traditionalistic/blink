#if canImport(UIKit)
import UIKit
import os

/// A UIKit screen backed by a Blink scene. The scene must have only one attached host.
open class BlinkScreenController: UIViewController {
  public let scene: Scene
  public let hostView = BlinkHostView(frame: .zero)
  public private(set) var renderingError: (any Error)?
  private var loop: FrameLoop?
  private var viewport: SIMD2<Float> = .zero
  private var viewportUpdate: Task<Void, Never>?

  public init(scene: Scene) {
    self.scene = scene
    super.init(nibName: nil, bundle: nil)
    hostView.setScreenVisible(false)
  }

  public required init?(coder: NSCoder) { fatalError("BlinkScreenController requires a Scene") }

  deinit {
    viewportUpdate?.cancel()
    guard let loop else { return }
    Task { @MainActor [hostView] in
      loop.stop()
      hostView.detach()
    }
  }

  open override func loadView() { view = hostView }

  open override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if loop == nil {
      do {
        loop = try hostView.attach(scene: scene)
        renderingError = nil
      } catch {
        renderingError = error
        Signposts.diagnostics.error("Blink screen attach failed: \(String(describing: error), privacy: .public)")
      }
    }
    hostView.setScreenVisible(true)
  }

  open override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    hostView.setScreenVisible(false)
  }

  @objc func handleKeyboardShortcut(_ command: UIKeyCommand) {
    hostView.handleKeyboardShortcut(command)
  }

  open override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let size = SIMD2(Float(hostView.bounds.width), Float(hostView.bounds.height))
    guard size != viewport, size.x > 0, size.y > 0 else { return }
    viewport = size
    viewportUpdate?.cancel()
    viewportUpdate = Task { @UIActor [scene] in
      guard !Task.isCancelled else { return }
      scene.viewport = size
    }
  }
}

/// A route-driven UIKit navigation stack. Each simultaneous stack entry needs its own
/// controller. Use `setPath` to change routes. The controller uses its delegate to
/// observe UIKit's Back button and interactive pop.
public final class BlinkNavigationController<Route: Hashable>: UINavigationController, UINavigationControllerDelegate {
  private struct Entry {
    let route: Route
    let controller: UIViewController
  }

  private let root: UIViewController
  private let destination: (Route) -> UIViewController
  private var entries: [Entry] = []
  private var pending: (path: [Route], animated: Bool)?
  private var settingStack = false
  private var transitionID: UInt64 = 0
  private var waitingForTransition: UInt64?

  /// The committed route path. The root controller is outside the path.
  public private(set) var path: [Route] = []
  public var onPathChange: (([Route]) -> Void)?

  public init(root: UIViewController, destination: @escaping (Route) -> UIViewController) {
    self.root = root
    self.destination = destination
    super.init(nibName: nil, bundle: nil)
    setViewControllers([root], animated: false)
    delegate = self
  }

  public required init?(coder: NSCoder) { fatalError("BlinkNavigationController requires a route factory") }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
  }

  /// Reuses the common prefix. During a UIKit transition the latest request wins.
  public func setPath(_ path: [Route], animated: Bool = true) {
    pending = (path, animated)
    applyPendingPath()
  }

  public func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController,
                                   animated: Bool) {
    guard !settingStack else { return }
    commitVisiblePath()
    applyPendingPath()
  }

  private func applyPendingPath() {
    guard !settingStack, waitingForTransition == nil, let request = pending else { return }
    if let coordinator = transitionCoordinator {
      transitionID &+= 1
      let id = transitionID
      waitingForTransition = id
      let enqueued = coordinator.animate(alongsideTransition: nil) { [weak self] _ in
        Task { @MainActor in
          guard let self, self.waitingForTransition == id else { return }
          self.waitingForTransition = nil
          self.commitVisiblePath()
          self.applyPendingPath()
        }
      }
      if enqueued { return }
      waitingForTransition = nil
    }
    pending = nil
    let shared = zip(entries, request.path).prefix { $0.route == $1 }.count
    settingStack = true
    entries.removeSubrange(shared...)
    entries += request.path.dropFirst(shared).map { Entry(route: $0, controller: destination($0)) }
    let animated = request.animated && viewIfLoaded?.window != nil
    let stack = [root] + entries.map(\.controller)
    if !viewControllers.elementsEqual(stack, by: { $0 === $1 }) {
      setViewControllers(stack, animated: animated)
    }
    settingStack = false
    if !animated || transitionCoordinator == nil { commitVisiblePath() }
    applyPendingPath()
  }

  private func commitVisiblePath() {
    // UIKit restores viewControllers when an interactive pop is cancelled.
    let shown = zip(entries, viewControllers.dropFirst()).prefix { $0.controller === $1 }.count
    entries.removeSubrange(shown...)
    let committed = entries.map(\.route)
    guard path != committed else { return }
    path = committed
    onPathChange?(committed)
  }
}

/// A native sheet with a navigation bar and one dismissal callback.
public final class BlinkSheetController: UINavigationController, UIAdaptivePresentationControllerDelegate {
  private let onDismiss: (() -> Void)?
  private var reportedDismissal = false

  public init(root: UIViewController, detents: [UISheetPresentationController.Detent] = [.medium(), .large()],
              onDismiss: (() -> Void)? = nil) {
    self.onDismiss = onDismiss
    super.init(nibName: nil, bundle: nil)
    setViewControllers([root], animated: false)
    modalPresentationStyle = .pageSheet
    sheetPresentationController?.detents = detents
    sheetPresentationController?.prefersGrabberVisible = true
    presentationController?.delegate = self
  }

  public required init?(coder: NSCoder) { fatalError("BlinkSheetController requires a root controller") }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
  }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    reportedDismissal = false
  }

  public override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // The adaptive presentation delegate only reports interactive dismissal.
    if isBeingDismissed { reportDismissal() }
  }

  public override func dismiss(animated: Bool, completion: (() -> Void)? = nil) {
    let dismissingSheet = presentingViewController != nil && presentedViewController == nil
    super.dismiss(animated: animated) {
      if dismissingSheet { self.reportDismissal() }
      completion?()
    }
  }

  public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    reportDismissal()
  }

  private func reportDismissal() {
    guard !reportedDismissal else { return }
    reportedDismissal = true
    if let onDismiss { Task { @MainActor in onDismiss() } }
  }
}
#endif
