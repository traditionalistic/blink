import UIKit
import Blink

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  var window: UIWindow?
  func application(_ app: UIApplication, didFinishLaunchingWithOptions opts: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    let w = UIWindow(frame: UIScreen.main.bounds)
    w.rootViewController = DemoViewController()
    w.makeKeyAndVisible()
    window = w
    return true
  }
}

final class DemoViewController: UIViewController {
  private var loop: FrameLoop?
  private var overlayTimer: Timer?
  private let scene = StressScene(count: 20_000)
  private let label = UILabel()

  isolated deinit { overlayTimer?.invalidate(); loop?.stop() }

  override func loadView() { view = BlinkHostView(frame: .zero) }

  override func viewDidLoad() {
    super.viewDidLoad()
    label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    label.textColor = .white; label.numberOfLines = 0
    label.backgroundColor = UIColor.black.withAlphaComponent(0.6)
    view.addSubview(label)
    // Таймер тикает на main run loop, замыкание @Sendable — прыгаем обратно в изоляцию.
    overlayTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshOverlay() }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if loop == nil { loop = try! (view as! BlinkHostView).attach(scene) }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    label.frame = CGRect(x: 8, y: view.safeAreaInsets.top + 8, width: 220, height: 60)
    scene.viewport = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
  }

  private func refreshOverlay() {
    guard let s = loop?.stats else { return }
    label.text = String(format: " fps %.0f\n encode avg %.2f ms  p99 %.2f ms", s.fps, s.average(.encode) * 1000, s.p99(.encode) * 1000)
  }
}
