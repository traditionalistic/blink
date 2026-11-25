import UIKit
import Blink
import Metal

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  var window: UIWindow?
  func application(_ app: UIApplication, didFinishLaunchingWithOptions opts: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    let w = UIWindow(frame: UIScreen.main.bounds)
    // Хост XCTest (BlinkBenchmarksDevice): демо-сцена по умолчанию (tree) тикает общий UIActor каждые 4 мс и рисует 2k
    // нод, что искажает замеры бенчмарков в хосте. Под тестами окно остаётся пустым.
    let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    if testing {
      w.rootViewController = UIViewController()
    } else if UserDefaults.standard.string(forKey: "BlinkScene") == "inbox" {
      w.rootViewController = ChatNavigationDemo.make()
    } else {
      w.rootViewController = DemoViewController()
    }
    w.makeKeyAndVisible()
    window = w
    return true
  }
}

/// Одиннадцать сцен по тапу двумя пальцами (одиночный тап принадлежит сцене): дерево 2k нод (императивно), та же сетка
/// через View (4081 нод), 2k текстовых лейблов, список 100k строк, анимации (192 плитки, тап, drag), форма с островами
/// UIKit (UITextField, UISwitch) и accessibility, переходы (вставка, удаление, сдвиг соседей), эффекты (compositingGroup,
/// blur, материал подложки), чат (лента прижата к низу, подгрузка старых, входящие, «↓», композер-остров), лента по
/// образцу Stratoapp (сторис, посты с медиа, pull-to-refresh), 20k rect в DisplayList.
final class DemoViewController: UIViewController {
  private enum Mode: String, CaseIterable { case tree, declarative, text, list, anim, form, transitions, effects, chat, feed, stress }
  private var loop: FrameLoop?
  private var overlayTimer: Timer?
  private let stress = StressScene(count: 20_000)
  private let tree = TreeDemo(viewport: SIMD2(393, 852))
  private let decl = DeclarativeDemo(viewport: SIMD2(393, 852))
  private let text = TextDemo(viewport: SIMD2(393, 852))
  private let list = ListDemo(viewport: SIMD2(393, 852))
  private let anim = AnimDemo(viewport: SIMD2(393, 852))
  private let form = FormDemo(viewport: SIMD2(393, 852))
  private let transitions = TransitionsDemo(viewport: SIMD2(393, 852))
  private let effects = EffectsDemo(viewport: SIMD2(393, 852))
  private lazy var chat = ChatDemo(viewport: SIMD2(393, 852), navigation: .init(openInbox: { [weak self] in
    self?.showChatInbox()
  }))
  private lazy var feed = FeedDemo(viewport: SIMD2(393, 852)) { [weak self] caption in
    guard let self, mode == .feed, let source = viewIfLoaded else { return }
    BlinkShareSheet.present([.text(caption)], from: self, sourceView: source)
  }
  /// Стартовая сцена — аргумент запуска `-BlinkScene list` (UserDefaults читает его сам): профилирование и
  /// UI-автоматизация (Maestro не умеет тап двумя пальцами). Без аргумента — tree.
  private var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "BlinkScene") ?? "") ?? .tree
  private let label = UILabel()
  /// Строка ресурсов под таблицей: 62 знака, в 12 pt не влезают в ширину экрана — шрифт мельче.
  private let resourceLabel = UILabel()
  /// Один на жизнь контроллера; пересоздаётся, только если устройство нового FrameLoop другое.
  private var sampler = ResourceSampler()
  private var samplerDevice: MTLDevice?
  /// Подтверждения показа, пропуски и подтверждённые поздние кадры: счётчики на начало секунды и частоты за прошлую.
  /// Оверлей тикает 4 раза в секунду, и разность за четверть давала бы шаг 4/с.
  private var rateMark = (displayed: 0, missed: 0, late: 0, time: 0.0)
  private var rates = (displayed: 0.0, missed: 0.0, late: 0.0)

  isolated deinit {
    overlayTimer?.invalidate(); loop?.stop()
    let tree = tree, decl = decl, text = text, list = list, anim = anim, form = form, transitions = transitions, effects = effects, chat = chat, feed = feed
    Task { @UIActor in tree.stop(); decl.stop(); text.stop(); list.stop(); anim.stop(); form.stop(); transitions.stop(); effects.stop(); chat.stop(); feed.stop() }
  }

  override func loadView() { view = BlinkHostView(frame: .zero) }

  override func viewDidLoad() {
    super.viewDidLoad()
    label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    label.textColor = .white; label.numberOfLines = 0
    label.backgroundColor = UIColor.black.withAlphaComponent(0.6)
    view.addSubview(label)
    resourceLabel.font = .monospacedSystemFont(ofSize: 9, weight: .medium)
    resourceLabel.textColor = .white
    resourceLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
    view.addSubview(resourceLabel)
    let tap = UITapGestureRecognizer(target: self, action: #selector(toggleScene))
    tap.numberOfTouchesRequired = 2
    view.addGestureRecognizer(tap)
    // Таймер тикает на main run loop, замыкание @Sendable — прыгаем обратно в изоляцию.
    // Режим .common, а не .default: пока UIScrollView тянут и он доезжает по инерции, main run loop стоит в
    // tracking-режиме, и таймер в .default замер бы — оверлей показывал бы цифры до флинга.
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshOverlay() }
    }
    RunLoop.main.add(timer, forMode: .common)
    overlayTimer = timer
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if let loop { loop.resume() } else { attachScene() }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    loop?.suspend()
  }

  private func showChatInbox() {
    guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
    let inbox = ChatNavigationDemo.make(closable: true)
    inbox.modalPresentationStyle = .fullScreen
    present(inbox, animated: true)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // В чате — под шапкой, иначе HUD закрывал её (финальная волна плана 15): выросла на строку колец сторис
    // (решение 5 плана 17) — офсет вслед за ней (было 64 под старые две строки).
    // В ленте — внизу: сверху навбар и сторис.
    let hudY = mode == .feed ? view.bounds.height - view.safeAreaInsets.bottom - 130 : view.safeAreaInsets.top + (mode == .chat ? 112 : 8)
    label.frame = CGRect(x: 8, y: hudY, width: min(view.bounds.width - 16, 380), height: 106)
    resourceLabel.frame = CGRect(x: 8, y: hudY + 106, width: min(view.bounds.width - 16, 380), height: 14)
    let vp = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
    stress.viewport = vp
    let tree = tree, decl = decl, text = text, list = list, anim = anim, form = form, transitions = transitions, effects = effects, chat = chat, feed = feed
    Task { @UIActor in
      tree.scene.viewport = vp; decl.scene.viewport = vp; text.scene.viewport = vp; list.scene.viewport = vp
      anim.scene.viewport = vp; form.scene.viewport = vp; transitions.scene.viewport = vp; effects.scene.viewport = vp
      chat.scene.viewport = vp; feed.scene.viewport = vp
    }
  }

  @objc private func toggleScene() {
    let all = Mode.allCases
    mode = all[(all.firstIndex(of: mode)! + 1) % all.count]
    attachScene()
  }

  /// Новый FrameLoop на каждое переключение: FrameLoop не умеет start() после stop(). list, anim, form, transitions,
  /// effects, chat и feed подключаются с вводом (скрытые UIScrollView, жесты, острова, accessibility), остальные сцены —
  /// только рендер.
  private func attachScene() {
    loop?.stop()
    view.setNeedsLayout()   // позиция HUD зависит от сцены (viewDidLayoutSubviews)
    let tree = tree, decl = decl, text = text, list = list, anim = anim, form = form, transitions = transitions, effects = effects, chat = chat, feed = feed, mode = mode
    Task { @UIActor in
      if mode == .tree { tree.start() } else { tree.stop() }
      if mode == .declarative { decl.start() } else { decl.stop() }
      if mode == .text { text.start() } else { text.stop() }
      if mode == .list { list.start() }
      if mode == .anim { anim.start() } else { anim.stop() }
      if mode == .form { form.start() }
      if mode == .transitions { transitions.start() }
      if mode == .effects { effects.start() }
      if mode == .chat { chat.start() } else { chat.stop() }
      if mode == .feed { feed.start() } else { feed.stop() }
    }
    let host = view as! BlinkHostView
    switch mode {
    case .tree: loop = try! host.attach(tree.scene.source)
    case .declarative: loop = try! host.attach(decl.scene.source)
    case .text: loop = try! host.attach(text.scene.source)
    case .list: loop = try! host.attach(scene: list.scene)
    case .anim: loop = try! host.attach(scene: anim.scene)
    case .form: loop = try! host.attach(scene: form.scene)
    case .transitions: loop = try! host.attach(scene: transitions.scene)
    case .effects: loop = try! host.attach(scene: effects.scene)
    case .chat: loop = try! host.attach(scene: chat.scene)
    case .feed: loop = try! host.attach(scene: feed.scene)
    case .stress: loop = try! host.attach(stress)
    }
    loop?.measuresPresentation = true   // нативные подтверждения fps и late в оверлее: presented-обработчик на каждый кадр
    rateMark = (0, 0, 0, CACurrentMediaTime())   // у нового FrameLoop счётчики с нуля
    rates = (0, 0, 0)
  }

  private func refreshOverlay() {
    guard let loop, case let r = loop.stats else { return }
    if samplerDevice !== loop.device { samplerDevice = loop.device; sampler = ResourceSampler(device: loop.device) }
    let ms = { (s: Double) in s * 1000 }
    // fps — нативные подтверждения за прошлую секунду (неполные при недоступных timestamp).
    // Ноль подтверждений не доказывает замерший экран; симулятор показывает скользящую частоту отдачи.
    // encode — один renderer.encode: DisplayListBuilder и BatchBuilder отрабатывают внутри nextFrame до t0.
    // Debug собирается без -cross-module-optimization и медленнее Release в 4–5 раз: бюджет устройства
    // судим только по Release-сборке, поэтому Debug честно подписан в первой строке оверлея.
    #if DEBUG
    let cfg = " [debug]"
    #else
    let cfg = ""
    #endif
    let now = CACurrentMediaTime(), dt = now - rateMark.time
    if dt >= 1 {
      rates = (Double(r.displayedCount - rateMark.displayed) / dt,
               Double(r.missedCount - rateMark.missed) / dt, Double(r.lateCount - rateMark.late) / dt)
      rateMark = (r.displayedCount, r.missedCount, r.lateCount, now)
    }
    #if targetEnvironment(simulator)
    let late = "n/a"   // в SDK симулятора нет presented-обработчика drawable'а: FrameLoop поздние не считает
    let fps = r.fps, fpsLabel = "submission fps"
    let head = String(format: "%@ %.0f  missed %.0f/s late %@", fpsLabel, fps, rates.missed, late) + cfg
    #else
    let late = String(format: "%.0f/s", rates.late)
    let fps = rates.displayed, fpsLabel = "native-confirmed fps"
    let head = String(format: "%@ %.0f%@\n incomplete; missed %.0f/s late %@", fpsLabel, fps, cfg, rates.missed, late)
    #endif
    switch mode {
    case .tree:
      let u = tree.scene.stats
      label.text = String(format: " tree 2k  \(head)\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
    case .declarative:
      let u = decl.scene.stats
      label.text = String(format: " view 4k  \(head)\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.build)), ms(u.p99(.build)), ms(u.average(.layout)), ms(u.p99(.layout)),
                          ms(u.average(.snapshot)), ms(u.p99(.snapshot)), ms(r.average(.encode)), ms(r.p99(.encode)))
    case .text:
      let u = text.scene.stats
      label.text = String(format: " text 2k  \(head)\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.build)), ms(u.p99(.build)), ms(u.average(.layout)), ms(u.p99(.layout)),
                          ms(u.average(.snapshot)), ms(u.p99(.snapshot)), ms(r.average(.encode)), ms(r.p99(.encode)))
    case .list:
      let u = list.scene.stats
      label.text = String(format: " list 100k  \(head)\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.build)), ms(u.p99(.build)), ms(u.average(.layout)), ms(u.p99(.layout)),
                          ms(u.average(.snapshot)), ms(u.p99(.snapshot)), ms(r.average(.encode)), ms(r.p99(.encode)))
    case .anim:
      let u = anim.scene.stats
      label.text = String(format: " anim \(anim.easing)  \(head)\n animate  avg %.2f  p99 %.2f ms\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.animate)), ms(u.p99(.animate)), ms(u.average(.build)), ms(u.p99(.build)),
                          ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
    case .form:
      let u = form.scene.stats
      label.text = String(format: " form  \(head)\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.build)), ms(u.p99(.build)), ms(u.average(.layout)), ms(u.p99(.layout)),
                          ms(u.average(.snapshot)), ms(u.p99(.snapshot)), ms(r.average(.encode)), ms(r.p99(.encode)))
    case .transitions:
      let u = transitions.scene.stats
      label.text = String(format: " transitions  \(head)\n animate  avg %.2f  p99 %.2f ms\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.animate)), ms(u.p99(.animate)), ms(u.average(.build)), ms(u.p99(.build)),
                          ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
    case .effects:
      let u = effects.scene.stats
      label.text = String(format: " effects  \(head)\n animate  avg %.2f  p99 %.2f ms\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.animate)), ms(u.p99(.animate)), ms(u.average(.build)), ms(u.p99(.build)),
                          ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
    case .chat:
      let u = chat.scene.stats
      label.text = String(format: " chat  \(head)\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.build)), ms(u.p99(.build)), ms(u.average(.layout)), ms(u.p99(.layout)),
                          ms(u.average(.snapshot)), ms(u.p99(.snapshot)), ms(r.average(.encode)), ms(r.p99(.encode)))
    case .feed:
      let u = feed.scene.stats
      label.text = String(format: " feed  \(head)\n animate  avg %.2f  p99 %.2f ms\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          ms(u.average(.animate)), ms(u.p99(.animate)), ms(u.average(.build)), ms(u.p99(.build)),
                          ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
    case .stress:
      label.text = String(format: " stress 20k  \(head)\n encode avg %.2f ms  p99 %.2f ms", ms(r.average(.encode)), ms(r.p99(.encode)))
    }
    let u = sampler.sample()
    let free = u.availableBytes > 0 ? String(format: " (free %.1f GB)", Double(u.availableBytes) / 1_073_741_824) : ""
    resourceLabel.text = String(format: " cpu %.0f%%  mem %.0f MB%@  gpu %.2f ms %.0f%%  vram %.0f MB", u.cpuPercent,
                                Double(u.footprintBytes) / 1_048_576, free, ms(r.average(.gpu)), r.gpuLoad * 100,
                                Double(u.gpuAllocatedBytes) / 1_048_576)
  }
}
