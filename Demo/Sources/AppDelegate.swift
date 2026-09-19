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

/// Две сцены: дерево 2k нод с relayout (по умолчанию) и 20k rect напрямую в DisplayList. Двойной тап переключает.
final class DemoViewController: UIViewController {
  private var loop: FrameLoop?
  private var overlayTimer: Timer?
  private let stress = StressScene(count: 20_000)
  private let tree = TreeDemo(viewport: SIMD2(393, 852))
  private var useTree = true
  private let label = UILabel()

  isolated deinit {
    overlayTimer?.invalidate(); loop?.stop()
    let tree = tree
    Task { @UIActor in tree.stop() }
  }

  override func loadView() { view = BlinkHostView(frame: .zero) }

  override func viewDidLoad() {
    super.viewDidLoad()
    label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    label.textColor = .white; label.numberOfLines = 0
    label.backgroundColor = UIColor.black.withAlphaComponent(0.6)
    view.addSubview(label)
    let tap = UITapGestureRecognizer(target: self, action: #selector(toggleScene))
    tap.numberOfTapsRequired = 2
    view.addGestureRecognizer(tap)
    // Таймер тикает на main run loop, замыкание @Sendable — прыгаем обратно в изоляцию.
    overlayTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshOverlay() }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if loop == nil { attachScene() }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    label.frame = CGRect(x: 8, y: view.safeAreaInsets.top + 8, width: 270, height: 76)
    let vp = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
    stress.viewport = vp
    let tree = tree
    Task { @UIActor in tree.scene.viewport = vp }
  }

  @objc private func toggleScene() { useTree.toggle(); attachScene() }

  /// Новый FrameLoop на каждое переключение: FrameLoop не умеет start() после stop().
  private func attachScene() {
    loop?.stop()
    let tree = tree, useTree = useTree
    Task { @UIActor in if useTree { tree.start() } else { tree.stop() } }
    loop = try! (view as! BlinkHostView).attach(useTree ? tree.scene.source : stress)
  }

  private func refreshOverlay() {
    guard let r = loop?.stats else { return }
    let ms = { (s: Double) in s * 1000 }
    if useTree {
      let u = tree.scene.stats
      // fps — это min(частота commit'ов TreeDemo, vsync): FrameLoop считает кадр только на новом поколении.
      // encode — один renderer.encode: DisplayListBuilder и BatchBuilder отрабатывают внутри nextFrame, до
      // того как FrameLoop берёт t0, поэтому третьему числу бенчмарка (display list + batches) здесь пары нет.
      label.text = String(format: " tree 2k  fps %.0f\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          r.fps, ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
    } else {
      label.text = String(format: " stress 20k  fps %.0f\n encode avg %.2f ms  p99 %.2f ms", r.fps, ms(r.average(.encode)), ms(r.p99(.encode)))
    }
  }
}
