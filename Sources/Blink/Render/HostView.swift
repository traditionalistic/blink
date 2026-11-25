#if canImport(UIKit)
import UIKit
import UIKit.UIGestureRecognizerSubclass
import QuartzCore
import Synchronization
import os   // Logger: интерполяция OSLogMessage требует импорта в файле вызова

/// Host view (спек §3): CAMetalLayer, куда рисует FrameLoop; для сцены — ещё и ввод (решения 8, 9): скрытые
/// UIScrollView по скроллам последнего snapshot'а и распознаватели tap / двойной tap / long press / pan / pinch / rotation с
/// hit-test'ом по snapshot'у.
/// Только main thread.
open class BlinkHostView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
  open override class var layerClass: AnyClass { CAMetalLayer.self }
  public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
  /// weak: владеет циклом вызывающий attach. Нужен, чтобы отдавать ему contentsScale с main thread —
  /// render thread не имеет права читать это свойство слоя сам.
  private weak var loop: FrameLoop?
  /// Сцена, чей ввод обслуживает view (attach(scene:)); nil — только рисуем (attach(_:)).
  public private(set) weak var scene: Scene?
  /// Зеркало скроллов (решение 9): UIScrollView по ScrollInfo.id.
  private(set) var scrollViews: [UInt32: BlinkScrollView] = [:]
  /// Остров зеркала (решение 7 плана 7): view и версия содержимого, с которой звали _updateView; restore — собственный
  /// isUserInteractionEnabled view, пока остров под `.allowsHitTesting(false)` (решение 8 плана 14), nil — не трогали:
  /// UILabel/UIImageView касаний не принимают сами, и включать их нельзя — остров съел бы тап строки под ним. width —
  /// ширина предложения при последнем измерении (−1 — не мерили), size — последний размер sizeThatFits, отправленный
  /// сцене, sent — отправляли ли его вообще (решение 3 плана 16): первый замер уходит и nil'ом — у сцены мог остаться
  /// размер прошлого host'а. maker — тип значения, создавшего view (план 25): teardown перед снятием зовётся им, когда
  /// значения в реестре уже нет.
  struct IslandSlot {
    let view: UIView
    let maker: any _Island.Type
    var version: UInt64 = 0
    var restore: Bool?
    var width: Float = -1
    var size: SIMD2<Float>?
    var sent = false
  }
  /// Острова по id; запись уходит вместе с view.
  private(set) var islandViews: [UInt32: IslandSlot] = [:]
  /// Обратная карта островов: view → id (hitTest по предкам без перебора islandViews; решение M5 финальной волны плана
  /// 14). Ведут syncIslands и detachScene вместе с islandViews.
  private var islandIDs: [ObjectIdentifier: UInt32] = [:]
  /// Скретч syncScrollViews (решение M5 финальной волны плана 14): id скроллов прохода и сколько зеркал уже встало у
  /// родителя (индекс parent + 1); ёмкость держится между синхронизациями.
  private var syncAlive = Set<UInt32>()
  private var syncRank: [Int] = []
  /// Цель текущего drag (0 — нет): берётся в точке касания, держится до конца жеста.
  private var dragTarget: UInt32 = 0
  /// Цель и точка признания текущего long press (решение 4 плана 16): продолжение перетаскиванием идёт ей же,
  /// translation — от этой точки.
  private var pressTarget: UInt32 = 0
  private var pressStart = SIMD2<Float>.zero
  /// Цель текущего pinch: берётся в центре касаний при начале.
  private var pinchTarget: UInt32 = 0
  private var rotationTarget: UInt32 = 0
  private var gesturesInstalled = false
  private var contextMenus: BlinkContextMenus?
  var nativeKeyboardShortcuts: [NativeKeyboardShortcut] = []
  var keyboardShortcutVersion: UInt64?
  weak var keyboardShortcutController: BlinkScreenController?
  var acceptsKeyboardShortcuts: Bool { window != nil && screenVisible && hostedPhase == .active && !isHidden }

  open override var keyCommands: [UIKeyCommand]? {
    guard acceptsKeyboardShortcuts, keyboardShortcutController == nil, !nativeKeyboardShortcuts.isEmpty else {
      return super.keyCommands
    }
    return (super.keyCommands ?? []) + nativeKeyboardShortcuts.map(\.command)
  }

  open override var canBecomeFirstResponder: Bool {
    super.canBecomeFirstResponder || (acceptsKeyboardShortcuts && !nativeKeyboardShortcuts.isEmpty)
  }
  /// Распознаватели host'а; private(set): тесты зовут delegate-методы напрямую с ними (реальные касания в XCTest не
  /// синтезируются).
  private(set) lazy var tap: UITapGestureRecognizer = {
    let t = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    t.delegate = self
    return t
  }()
  private(set) lazy var doubleTap: UITapGestureRecognizer = {
    let t = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
    t.numberOfTapsRequired = 2
    t.delegate = self
    return t
  }()
  private(set) lazy var pan: BlinkPanGestureRecognizer = {
    let p = BlinkPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    p.delegate = self
    return p
  }()
  private(set) lazy var longPress: UILongPressGestureRecognizer = {
    let p = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    p.delegate = self
    return p
  }()
  private(set) lazy var pinch: UIPinchGestureRecognizer = {
    let p = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    p.delegate = self
    return p
  }()
  private(set) lazy var rotation: UIRotationGestureRecognizer = {
    let recognizer = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))
    recognizer.delegate = self
    return recognizer
  }()
  /// Прыжок на main от наблюдателя зеркала уже заведён (решение 6 плана 7): с включённой accessibility или идущей
  /// анимацией острова commit зовёт наблюдателя каждый кадр — задача на main одна на пачку.
  private let mirrorPending = MirrorFlag()
  /// Accessibility (решение 5 плана 7): элементы верхнего уровня, объекты элементов по (нода, контейнер) — фокус
  /// VoiceOver держится за объект, — порядок прошлой пересборки (сменился — layoutChanged). Пишет rebuildAccessibility.
  var hostElements: [Any] = []
  var accessibilityCache: [AccessibilityKey: BlinkAccessibilityElement] = [:]
  var accessibilityOrder: [ObjectIdentifier] = []
  /// Узел последней модальной записи прошлой пересборки (решение 5 плана 18): сравнить со следующей, чтобы понять
  /// смену модальности — appeared/changed/removed постят `.screenChanged` одной проверкой. nil — модальных записей
  /// не было.
  var lastModalNode: Int32?
  /// Тестовый хук: аргумент `.screenChanged` перед реальной отправкой — как `AccessibilityNotification.willPost` у
  /// объявлений (в тестах VoiceOver выключен, но пост не зависит от него, как у layoutChanged). На host'е, не
  /// static: Swift Testing гоняет тесты параллельно, и общий на весь процесс хук подслушал бы посты чужого host'а.
  var willPostScreenChanged: ((AnyObject?) -> Void)?
  /// CACurrentMediaTime последней пересборки accessibility и флаг отложенной (throttle, решение 5 плана 7).
  private var accessibilityBuilt = -Double.infinity
  private var accessibilityDeferred = false
  /// Сколько точек снизу закрывает клавиатура (решение 6 плана 10); 0 — закрыта.
  private(set) var keyboardOverlap: CGFloat = 0
  /// Невидимый view, прибитый к keyboardLayoutGuide (решение 4 плана 20): раскладка host'а ставит ему рамку guide —
  /// и отстыкованной, и плавающей клавиатуры, — layoutSubviews её читает.
  private let keyboardTracker = UIView()
  /// Открытие поля ждёт кадра, разложенного с нынешней вставкой (второй проход revealFirstResponder).
  private var revealPending = false

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = true
    metalLayer.device = MTLCreateSystemDefaultDevice()
    metalLayer.pixelFormat = Renderer.colorFormat
    // Подложка (решение 3 плана 12) читает кадр: захват из drawable. ponytail: цена — drawable без framebufferOnly
    // (на части GPU без сжатия); апгрейд-путь (рекомендация 1 финальной волны плана 12) — для подложек слоя 0
    // не читать drawable вовсе, а повторно проиграть в текстуру захвата пакеты сегментов этого слоя, которые уже
    // нарисовали нужную область (origin = region, со сдвигом scissor'а): кадр остаётся одним проходом без
    // full-frame store/load, и framebufferOnly = true возвращается; цена — только повторная работа вершинного этапа.
    metalLayer.framebufferOnly = false
    metalLayer.maximumDrawableCount = 3
    metalLayer.presentsWithTransaction = false
    // Окружение корня: направление, Dynamic Type, тема, контраст и size classes — traits.
    // Reduce Motion — уведомление. Reduce Transparency (решение I1 финальной волны плана 12) и Differentiate Without
    // Color (Task 9 плана 21) — так же, отдельными уведомлениями.
    _ = registerForTraitChanges([UITraitLayoutDirection.self, UITraitPreferredContentSizeCategory.self,
                                 UITraitUserInterfaceStyle.self, UITraitHorizontalSizeClass.self,
                                 UITraitVerticalSizeClass.self, UITraitAccessibilityContrast.self],
                                action: #selector(environmentChanged))
    NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged),
                                           name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged),
                                           name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged),
                                           name: UIAccessibility.differentiateWithoutColorDidChangeNotification, object: nil)
    // Клавиатура (решение 6 плана 10): вставка сцены и открытие поля; селекторные наблюдатели снимаются сами.
    let nc = NotificationCenter.default
    nc.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    nc.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
    nc.addObserver(self, selector: #selector(editingDidBegin), name: UITextField.textDidBeginEditingNotification, object: nil)
    nc.addObserver(self, selector: #selector(editingDidBegin), name: UITextView.textDidBeginEditingNotification, object: nil)
    for name in Array(Self.windowPhases.keys) + Self.applicationPhases.keys {
      nc.addObserver(self, selector: #selector(lifecycleChanged(_:)), name: name, object: nil)
    }
    keyboardTracker.isHidden = true
    keyboardTracker.translatesAutoresizingMaskIntoConstraints = false
    addSubview(keyboardTracker)
    let guide = keyboardLayoutGuide
    guide.followsUndockedKeyboard = true
    guide.usesBottomSafeArea = false
    NSLayoutConstraint.activate([
      keyboardTracker.topAnchor.constraint(equalTo: guide.topAnchor),
      keyboardTracker.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
      keyboardTracker.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      keyboardTracker.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
    ])
  }

  public required init?(coder: NSCoder) { fatalError("BlinkHostView: только программно") }

  /// Проверка ключа 120 Гц уже была (решение 2 плана 23): одна на процесс.
  private static var highRateKeyChecked = false

  /// Решение 2 плана 23: iPhone с экраном выше 60 Гц без `CADisableMinimumFrameDurationOnPhone == true` в Info.plist
  /// режет display link до 60 Гц. `plistValue` — `Bundle.main.object(forInfoDictionaryKey:)` этого ключа.
  nonisolated static func lacksHighRateKey(idiom: UIUserInterfaceIdiom, maximumFramesPerSecond: Int, plistValue: Any?) -> Bool {
    idiom == .phone && maximumFramesPerSecond > 60 && plistValue as? Bool != true
  }

  open override func didMoveToWindow() {
    super.didMoveToWindow()
    syncLifecycle()
    syncKeyboardShortcuts()
    if let screen = window?.screen, !Self.highRateKeyChecked {
      Self.highRateKeyChecked = true
      if Self.lacksHighRateKey(idiom: traitCollection.userInterfaceIdiom, maximumFramesPerSecond: screen.maximumFramesPerSecond,
                               plistValue: Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone")) {
        Signposts.diagnostics.fault("Blink: без CADisableMinimumFrameDurationOnPhone в Info.plist iPhone ограничит кадры 60 Гц")
      }
    }
    if let scale = window?.screen.nativeScale { metalLayer.contentsScale = scale }
    loop?.setContentsScale(metalLayer.contentsScale)
    setNeedsLayout()
  }

  open override func layoutSubviews() {
    super.layoutSubviews()
    let s = metalLayer.contentsScale
    let size = CGSize(width: bounds.width * s, height: bounds.height * s)
    let resized = metalLayer.drawableSize != size
    metalLayer.drawableSize = size
    loop?.setContentsScale(s)
    if resized { loop?.wake() }   // новый drawable — уснувший цикл просыпается (решение 4 плана 23)
    keyboardGuideDidChange(keyboardTracker.frame)
  }

  private static let windowPhases: [Notification.Name: ScenePhase] = [
    UIScene.didActivateNotification: .active,
    UIScene.willDeactivateNotification: .inactive,
    UIScene.willEnterForegroundNotification: .inactive,
    UIScene.didEnterBackgroundNotification: .background,
    UIScene.didDisconnectNotification: .inactive,
  ]
  private static let applicationPhases: [Notification.Name: ScenePhase] = [
    UIApplication.didBecomeActiveNotification: .active,
    UIApplication.willResignActiveNotification: .inactive,
    UIApplication.willEnterForegroundNotification: .inactive,
    UIApplication.didEnterBackgroundNotification: .background,
  ]

  @objc private func lifecycleChanged(_ notification: Notification) {
    if let windowScene = window?.windowScene {
      guard (notification.object as? UIScene) === windowScene, let phase = Self.windowPhases[notification.name] else { return }
      applyLifecycle(phase, blocksRendering: phase == .background || notification.name == UIScene.didDisconnectNotification)
    } else if let phase = Self.applicationPhases[notification.name] {
      applyLifecycle(phase, blocksRendering: phase == .background)
    }
  }

  private func syncLifecycle() {
    if let windowScene = window?.windowScene {
      switch windowScene.activationState {
      case .foregroundActive: applyLifecycle(.active, blocksRendering: false)
      case .foregroundInactive: applyLifecycle(.inactive, blocksRendering: false)
      case .background: applyLifecycle(.background, blocksRendering: true)
      case .unattached: applyLifecycle(.inactive, blocksRendering: true)
      @unknown default: applyLifecycle(.inactive, blocksRendering: true)
      }
    } else {
      switch UIApplication.shared.applicationState {
      case .active: applyLifecycle(.active, blocksRendering: false)
      case .inactive: applyLifecycle(.inactive, blocksRendering: false)
      case .background: applyLifecycle(.background, blocksRendering: true)
      @unknown default: applyLifecycle(.inactive, blocksRendering: true)
      }
    }
  }

  private var hostedPhase = ScenePhase.inactive
  private var lifecycleBlocksRendering = false
  private var screenVisible = true

  private func applyLifecycle(_ phase: ScenePhase, blocksRendering: Bool) {
    if lifecycleBlocksRendering != blocksRendering {
      lifecycleBlocksRendering = blocksRendering
      syncRenderingVisibility()
    }
    let next = window == nil ? .inactive : phase
    guard next != hostedPhase else { return }
    hostedPhase = next
    scene?.dispatch(next)
    syncKeyboardShortcuts()
  }

  private func syncRenderingVisibility() {
    if screenVisible && !lifecycleBlocksRendering { loop?.resume() } else { loop?.suspend() }
  }

  func setScreenVisible(_ visible: Bool) {
    guard screenVisible != visible else { return }
    screenVisible = visible
    syncRenderingVisibility()
    syncKeyboardShortcuts()
  }

  /// Создаёт Renderer и FrameLoop, останавливает прежний цикл и запускает новый. Вызывающий держит FrameLoop.
  /// Ввод прошлой сцены отцепляется:
  /// её UIScrollView убираются (смещения остаются в ScrollOffsets и вернутся при следующем attach(scene:)).
  public func attach(_ source: FrameSource) throws -> FrameLoop {
    detachScene()
    guard let device = metalLayer.device else { throw MetalError.noDevice }
    let renderer = try Renderer(context: MetalContext(device: device))
    self.loop?.stop()
    metalLayer.presentsWithTransaction = false
    let loop = FrameLoop(layer: metalLayer, renderer: renderer, source: source)
    self.loop = loop
    syncLifecycle()
    if !screenVisible || lifecycleBlocksRendering { loop.suspend() }
    loop.start()
    return loop
  }

  /// Как attach(_:), плюс ввод сцены: скрытые UIScrollView по её скроллам и жесты с hit-test'ом.
  /// `scene` (свойство `self.scene`) host держит weak — сцену живой держит вызывающий; у Scene один слот
  /// наблюдателя зеркала (`observeMirror`), так что attach той же сцены во второй host перехватывает его
  /// у первого (первый host перестаёт узнавать о смене геометрии скроллов, хотя сам продолжает рисовать).
  public func attach(scene: Scene) throws -> FrameLoop {
    let loop = try attach(scene.source)
    self.scene = scene
    scene.dispatch(hostedPhase)
    let flag = mirrorPending
    // Слабая ссылка берётся здесь, на main: список захвата замыкания, созданного на UIActor, грузил бы self сильно
    // и отпускал там же — последняя ссылка освободила бы UIView и CAMetalLayer не с main.
    let sync: @MainActor () -> Void = { [weak self] in self?.syncMirror() }
    scene.observeMirror {
      guard !flag.pending.exchange(true, ordering: .acquiringAndReleasing) else { return }
      Task { @MainActor in
        flag.pending.store(false, ordering: .releasing)
        sync()
      }
    }
    installGestures()
    syncMirror()
    syncEnvironment()
    syncSafeArea()
    // Клавиатура уже открыта (сцену сменили при ней) — корень сразу укорочен на неё.
    let inset = Float(keyboardOverlap)
    Task { @UIActor in scene.setKeyboardInset(inset, duration: 0) }
    if UIAccessibility.isVoiceOverRunning { scene.enableAccessibility() }
    return loop
  }

  /// Отцепляет сцену: снимает наблюдатель зеркала, UIScrollView и острова зеркала (после teardown), элементы
  /// accessibility (были — layoutChanged), жесты перестают находить цели. FrameLoop не останавливает — им владеет
  /// вызывающий: рисование идёт, пока цикл не остановят или не attach'ат другой источник. Смещения скроллов остаются
  /// в ScrollOffsets сцены.
  public func detach() { detachScene() }

  private func detachScene() {
    // Вставки клавиатуры и safe area сцене даёт host: отцепленная отдаёт их, иначе вернётся укороченной без них.
    if let old = scene {
      old.dispatch(ScenePhase.inactive)
      Task { @UIActor in
        old.setKeyboardInset(0, duration: 0)
        old.setSafeArea(.zero)
      }
    }
    scene?.observeMirror(nil)
    scene = nil
    syncKeyboardShortcuts()
    syncContextMenus(enabled: false)
    revealPending = false
    dragTarget = 0
    pressTarget = 0
    pinchTarget = 0
    rotationTarget = 0
    // delegate = nil первым (пункт 5 фикс-волны): без этого декелерирующий убранный UIScrollView ещё дописывает
    // офсет через scrollViewDidScroll в (возможно уже чужую) ScrollOffsets — id скроллов не переиспользуются
    // в дереве, но стартуют заново с каждой сцены, так что id из старой сцены могут столкнуться с id новой.
    for (_, v) in scrollViews { v.delegate = nil; v.removeFromSuperview() }
    scrollViews.removeAll()
    let exposed = !hostElements.isEmpty
    hostElements = []
    for e in accessibilityCache.values { e.host = nil }        // id целей старой сцены могут совпасть с новыми
    accessibilityCache = [:]
    accessibilityOrder = []
    lastModalNode = nil
    accessibilityBuilt = -.infinity
    accessibilityDeferred = false
    for (_, slot) in islandViews {
      slot.maker._dismantleView(slot.view)
      slot.view.removeFromSuperview()
    }
    islandViews.removeAll()
    islandIDs.removeAll()
    if exposed { UIAccessibility.post(notification: .layoutChanged, argument: nil) }
  }

  // MARK: - Зеркало (решения 5, 6 плана 7)

  /// Main: привести UIKit-зеркало к последнему snapshot'у — скроллы, острова и (не чаще
  /// AccessibilityTuning.rebuildInterval, отложенная пересборка догоняет) accessibility. Snapshot читается один раз:
  /// индексы скроллов в записях accessibility и островов — из него же. internal: тесты зовут напрямую.
  func syncMirror() {
    guard let scene else { return }
    syncKeyboardShortcuts()
    syncContextMenus(enabled: scene.islands.hasContextMenus)
    let s = scene.source.snapshot
    if !metalLayer.presentsWithTransaction, s.islands.contains(where: { $0.container >= 0 }) {
      loop?.synchronizeUIKitPresentation()
    }
    syncScrollViews(s.scrolls)
    syncIslands(s)
    if revealPending, s.keyboardInset == Float(keyboardOverlap) { revealPending = false; revealFirstResponder() }
    guard scene.isAccessibilityEnabled else { return }
    let wait = accessibilityBuilt + AccessibilityTuning.rebuildInterval - CACurrentMediaTime()
    if wait > 0 {
      guard !accessibilityDeferred else { return }
      accessibilityDeferred = true
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(wait))
        self?.accessibilityDeferred = false
        self?.syncMirror()
      }
      return
    }
    accessibilityBuilt = CACurrentMediaTime()
    rebuildAccessibility(s)
  }

  private func syncContextMenus(enabled: Bool) {
    if enabled, contextMenus == nil {
      let menus = BlinkContextMenus(host: self)
      contextMenus = menus
      addInteraction(menus.interaction)
    } else if !enabled, let menus = contextMenus {
      menus.interaction.dismissMenu()
      removeInteraction(menus.interaction)
      contextMenus = nil
    }
  }

  /// Accessibility сцены (спек §11): элементы верхнего уровня и скроллы-контейнеры в порядке чтения. Запрос включает
  /// сборку accessibility у сцены (решение 3 плана 7): до первой пересборки список пуст, после неё host постит
  /// layoutChanged. Без сцены — как у UIView.
  open override var accessibilityElements: [Any]? {
    get {
      guard let scene else { return super.accessibilityElements }
      scene.enableAccessibility()
      return hostElements
    }
    set { super.accessibilityElements = newValue }
  }

  // MARK: - Окружение (решение 1 плана 10)

  @objc private func environmentChanged() { syncEnvironment() }

  /// Main: traits и настройки доступности UIKit →
  /// окружение корня сцены
  /// (прыжком на UIActor; не изменилось — сцена ничего не делает). internal: тесты зовут напрямую.
  func syncEnvironment() {
    guard let scene else { return }
    let direction: LayoutDirection = traitCollection.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    let size = DynamicTypeSize(traitCollection.preferredContentSizeCategory)
    let scheme: ColorScheme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
    let contrast: ColorSchemeContrast = traitCollection.accessibilityContrast == .high ? .increased : .standard
    let horizontal = UserInterfaceSizeClass(traitCollection.horizontalSizeClass)
    let vertical = UserInterfaceSizeClass(traitCollection.verticalSizeClass)
    let reduceMotion = UIAccessibility.isReduceMotionEnabled
    let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
    let withoutColor = UIAccessibility.shouldDifferentiateWithoutColor
    Task { @UIActor in
      scene.updateEnvironment { e in
        e.layoutDirection = direction
        e.horizontalSizeClass = horizontal
        e.verticalSizeClass = vertical
        e.dynamicTypeSize = size
        e.colorScheme = scheme
        e.colorSchemeContrast = contrast
        e.accessibilityReduceMotion = reduceMotion
        e.accessibilityReduceTransparency = reduceTransparency
        e.accessibilityDifferentiateWithoutColor = withoutColor
      }
    }
  }

  // MARK: - Safe area (решение 1 плана 14)

  open override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    syncSafeArea()
  }

  /// Main: safe area → сцене (решение 1 плана 14), физически: left → leading.
  private func syncSafeArea() {
    guard let scene else { return }
    let i = safeAreaInsets
    let insets = Insets(top: Float(i.top), leading: Float(i.left), bottom: Float(i.bottom), trailing: Float(i.right))
    Task { @UIActor in scene.setSafeArea(insets) }
  }

  // MARK: - Клавиатура (решение 6 плана 10)

  /// Отступ низа поля над клавиатурой.
  static let revealMargin: CGFloat = 16

  /// Перекрытие bounds клавиатурой по её рамке в координатах host'а (guide или кадр уведомления): низ bounds минус её
  /// верх, не больше высоты bounds; спрятана (пустая рамка или верх не выше низа bounds) — 0.
  /// ponytail: уже 90 % ширины host'а — плавающая клавиатура, перекрытие 0: эвристика ширины (флага «плавающая» у UIKit
  /// нет); плавающая над host'ом уже неё самой (Slide Over ~320) сочтётся отстыкованной — апгрейд: мерить от ширины экрана.
  static func keyboardInset(guide: CGRect, bounds: CGRect) -> CGFloat {
    guard !guide.isEmpty, guide.width >= bounds.width * 0.9 else { return 0 }
    return min(bounds.height, max(0, bounds.maxY - guide.minY))
  }

  /// На сколько прокрутить вниз, чтобы низ поля с отступом оказался над visibleBottom; уже над ним — 0.
  static func revealDelta(fieldMaxY: CGFloat, visibleBottom: CGFloat) -> CGFloat {
    max(0, fieldMaxY + revealMargin - visibleBottom)
  }

  /// Пристыкованная клавиатура: кривая и длительность — из уведомления. Кадр в нём — в координатах экрана: переводим из
  /// screen.coordinateSpace (сцена не во весь экран — Slide Over, Split View, Stage Manager; решение 4 плана 20), правило
  /// перекрытия — то же, что у guide (плавающая — 0). Без окна экрана нет — кадр как есть.
  /// Перекрытие обновляется и без сцены: сцену, прицепленную при открытой клавиатуре, attach(scene:) укорачивает сразу.
  @objc private func keyboardWillChange(_ n: Notification) {
    let info = n.userInfo ?? [:]
    if n.name == UIResponder.keyboardWillHideNotification {
      keyboardOverlap = 0
    } else if let end = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
      let local = window.map { convert(end, from: $0.screen.coordinateSpace) } ?? end
      keyboardOverlap = BlinkHostView.keyboardInset(guide: local, bounds: bounds)
    }
    guard let scene else { return }
    let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
    let inset = Float(keyboardOverlap)
    Task { @UIActor in scene.setKeyboardInset(inset, duration: duration) }
    revealPending = keyboardOverlap > 0
    revealFirstResponder()
  }

  /// Рамка keyboardLayoutGuide после раскладки (решение 4 плана 20): перекрытие по ней разошлось с нынешним на полточки и
  /// больше (дробное расхождение с кадром уведомления не толкает) — вставка сцене с длительностью объемлющего блока
  /// анимации. В блоке клавиатуры UIKit это её длительность, в каком порядке ни пришли бы раскладка и уведомление; вне
  /// блока (отстыкованную тащат, плавающая, интерактивное закрытие) — 0: идёт за пальцем, и отложенный второй проход
  /// открытия поля снимается — он прокрутил бы скролл под пальцем. Поле не открывает: это делает уведомление.
  /// internal: тесты зовут напрямую.
  func keyboardGuideDidChange(_ frame: CGRect) {
    let overlap = BlinkHostView.keyboardInset(guide: frame, bounds: bounds)
    guard abs(overlap - keyboardOverlap) >= 0.5 else { return }
    keyboardOverlap = overlap
    let duration = UIView.inheritedAnimationDuration
    if duration == 0 { revealPending = false }
    guard let scene else { return }
    let inset = Float(overlap)
    Task { @UIActor in scene.setKeyboardInset(inset, duration: duration) }
  }

  /// Фокус перешёл в другое поле, пока клавиатура открыта.
  @objc private func editingDidBegin() { revealFirstResponder() }

  /// Остров с фокусом ввода внутри UIScrollView зеркала не остаётся под клавиатурой: скролл едет так, чтобы низ поля с
  /// отступом revealMargin оказался над ней (и над низом самого скролла). Корень в это время ещё укорачивается — цель
  /// может быть дальше нынешнего предела смещения, UIScrollView программное смещение не зажимает. Два прохода: сразу по
  /// уведомлению — по кадрам до усадки корня (верно для скролла фиксированной высоты и для скролла до низа корня), и
  /// из syncMirror, когда опубликован кадр, разложенный с нынешней вставкой, — по настоящим кадрам: поле, которое
  /// закрыла полоса под скроллом, доезжает; видимое не двигается (dy 0). ponytail: второй проход ждёт синхронизации
  /// зеркала; не сменились на кадре последней вставки ни скроллы, ни острова — он придёт со следующей (безвредно:
  /// геометрия та же, dy 0).
  private func revealFirstResponder() {
    guard keyboardOverlap > 0, let (field, sv) = focusedIslandInScroll() else { return }
    let r = field.convert(field.bounds, to: self)
    let bottom = min(bounds.height - keyboardOverlap, sv.convert(sv.bounds, to: self).maxY)
    let dy = BlinkHostView.revealDelta(fieldMaxY: r.maxY, visibleBottom: bottom)
    guard dy > 0 else { return }
    sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: sv.contentOffset.y + dy), animated: true)
  }

  /// Остров, в котором первый ответчик (сам view или потомок), и ближайший вертикальный UIScrollView зеркала над ним:
  /// горизонтальная карусель программное смещение по y не зажимает — её контент уехал бы из clip'а.
  /// ponytail: едет только ближайший вертикальный скролл, даже если он сам под клавиатурой (вертикальный внутри
  /// вертикального); апгрейд — открывать в каждом вертикальном предке, внешний последним.
  private func focusedIslandInScroll() -> (UIView, BlinkScrollView)? {
    for (_, slot) in islandViews where slot.view.containsFirstResponder {
      var s = slot.view.superview
      while let v = s, v !== self {
        if let sv = v as? BlinkScrollView, sv.axis == .vertical { return (slot.view, sv) }
        s = v.superview
      }
    }
    return nil
  }

  // MARK: - Скроллы (решение 9)

  /// Привести UIScrollView к скроллам последнего snapshot'а: удалить исчезнувшие (первыми), создать недостающие (со
  /// смещением из ScrollOffsets, если скролл уже прокручивали), вложить во view родительского скролла, выставить frame,
  /// contentSize и bounce по оси. Смещения исчезнувших не трогаем: скролл мог выпасть из snapshot'а по culling'у; смещения
  /// удалённых из дерева убирает Scene. Родитель в snapshot'е всегда раньше ребёнка (pre-order).
  /// Порядок у родителя — порядок отрисовки (доводка M2 задачи 5 плана 14): k-й скролл этого прохода у родителя встаёт на
  /// индекс k его subviews (переезд — только если он ещё не там): поздний соседний скролл, нарисованный поверх раннего,
  /// выше и в UIKit — касание доходит до него. Все зеркала — в начале subviews, под островами, оверлеями host'а и
  /// индикаторами родителя (на этом держится `base` в syncIslands).
  ///
  /// Решение C1 финальной волны плана 13: UIScrollView в покое зажимает contentOffset, когда контент ужимается, рамка
  /// растёт или отступ сверху уменьшается, и сообщает о зажиме делегату. Поправка UIActor посчитана уже под новую
  /// геометрию — поверх зажима она легла бы дважды, а сам зажим ушёл бы UIActor'у со старой поправкой, как сдвиг
  /// пользователя (якорь пересчитан, прижатие к краю потеряно). Поэтому поправка свежего view — до геометрии, смещение
  /// живого запоминается до неё, делегат на время геометрии заглушён (`mirroring`), смещение пишется один раз и
  /// абсолютно (живой — прежнее плюс разница поправок, свежий — затравка), и сообщается один раз. Без поправки зажим
  /// остаётся и сообщается как сдвиг: у ScrollView он настоящий.
  func syncScrollViews(_ infos: ContiguousArray<FrameSnapshot.ScrollInfo>? = nil) {
    guard let scene else { return }
    let infos = infos ?? scene.source.scrolls
    // Исчезнувшие — первыми (решение M5 финальной волны плана 14): мёртвое зеркало в subviews сдвигало бы индексы живых
    // соседей, и каждый следующий переезжал бы заново.
    syncAlive.removeAll(keepingCapacity: true)
    var i = 0
    while i < infos.count { syncAlive.insert(infos[i].id); i += 1 }
    for (id, v) in scrollViews where !syncAlive.contains(id) {
      v.delegate = nil   // пункт 5 фикс-волны: без этого decelerating view дописывает офсет уже после ухода из зеркала
      v.removeFromSuperview()
      scrollViews[id] = nil
    }
    syncRank.removeAll(keepingCapacity: true)
    while syncRank.count <= infos.count { syncRank.append(0) }
    // subviews родителя — мостом раз на родителя подряд, а не на каждый скролл (O(n²) у соседей-каруселей); любая
    // вставка сбрасывает копию.
    var subs: [UIView] = []
    var subsOf: UIView?
    for info in infos {
      let v: BlinkScrollView
      let old = scrollViews[info.id]
      let fresh = old == nil
      if let old {
        v = old
      } else {
        v = BlinkScrollView(id: info.id)
        v.appliedShift = info.shift          // решение C1: до любой записи геометрии
        v.request = info.request
        v.jump = info.jump
        v.refreshEpoch = info.refreshEpoch
        v.delegate = self
        scrollViews[info.id] = v
      }
      let saved = fresh ? scene.scrollOffsets.offset(info.id, shift: info.shift) : nil
      let before = v.contentOffset
      v.mirroring = true
      let parent: UIView = info.parent >= 0 ? (scrollViews[infos[Int(info.parent)].id] ?? self) : self
      let k = syncRank[Int(info.parent) + 1]
      syncRank[Int(info.parent) + 1] = k + 1
      if v.superview === parent, subsOf !== parent { subs = parent.subviews; subsOf = parent }
      if v.superview !== parent || k >= subs.count || subs[k] !== v {
        parent.insertSubview(v, at: k)
        subsOf = nil
      }
      let f = CGRect(x: info.origin.x, y: info.origin.y, width: CGFloat(info.frame.size.x), height: CGFloat(info.frame.size.y))
      if v.frame != f { v.frame = f }
      let cs = CGSize(width: CGFloat(info.contentSize.x), height: CGFloat(info.contentSize.y))
      if v.contentSize != cs { v.contentSize = cs }
      // Отступ над нулём координат (решение 2 плана 13): строки List над origin и место под коротким контентом; плюс
      // отступы контента под бары (решение 4 плана 14) — верхний уже в leading, нижний и индикатор — из margins.
      let inset = UIEdgeInsets(top: CGFloat(info.leading), left: 0, bottom: CGFloat(info.margins.y), right: 0)
      if v.contentInset != inset { v.contentInset = inset }
      let indicatorInsets = UIEdgeInsets(top: CGFloat(info.margins.x), left: 0, bottom: CGFloat(info.margins.y), right: 0)
      if v.verticalScrollIndicatorInsets != indicatorInsets { v.verticalScrollIndicatorInsets = indicatorInsets }
      v.axis = info.axis
      // `.scrollBounceBehavior` (задача 6 подпроекта 21): `.basedOnSize` — резинка UIKit, только когда контент больше.
      let bounces = info.bounce != .basedOnSize
      v.alwaysBounceVertical = bounces && info.axis == .vertical
      v.alwaysBounceHorizontal = bounces && info.axis == .horizontal
      // Палец, дошедший при прокрутке до клавиатуры, дальше тянет её вниз и закрывает (вверх — отмена), как в Сообщениях.
      // Только вертикальный: горизонтальная карусель под полем ввода клавиатуру не трогает.
      v.keyboardDismissMode = info.axis == .vertical ? .interactive : .none
      // `.allowsHitTesting(false)` (решение 8 плана 14): UIKit пропускает зеркало, касание — тому, что под ним.
      if v.isUserInteractionEnabled != info.interactive { v.isUserInteractionEnabled = info.interactive }
      // Пейджинг, индикаторы, выключение прокрутки (решение 5 плана 16): `disabled` гасит только касания —
      // `isScrollEnabled == false` у UIScrollView уже не мешает программной прокрутке (ScrollController).
      if v.isPagingEnabled != info.paging { v.isPagingEnabled = info.paging }
      let showsIndicators = info.indicators != .hidden
      if v.showsHorizontalScrollIndicator != showsIndicators { v.showsHorizontalScrollIndicator = showsIndicators }
      if v.showsVerticalScrollIndicator != showsIndicators { v.showsVerticalScrollIndicator = showsIndicators }
      if v.isScrollEnabled != !info.disabled { v.isScrollEnabled = !info.disabled }
      var p = before
      var jumped = false
      if fresh {
        if let o = saved {
          p = CGPoint(x: o.x, y: o.y)
        } else if info.rightToLeft && info.axis == .horizontal {
          // RTL (решение 2 плана 10): контент отражён — начало у правого края, туда и встаёт свежий скролл.
          p = CGPoint(x: max(0, cs.width - f.width), y: 0)
        } else {
          // Смещение, под которое UIActor собрал кадр: прижатая к низу List открывается внизу (решение 3 плана 13).
          p = CGPoint(x: info.offset.x, y: info.offset.y)
        }
      } else {
        if info.rightToLeft != v.rightToLeft && info.axis == .horizontal {
          // Направление живого скролла сменилось: контент отразился — смещение тоже, видна та же его часть.
          // ponytail: отражаются только живые UIScrollView зеркала — скролл, выпавший по culling'у в момент смены,
          // вернётся с неотражённым смещением, а живой 1–2 кадра рисуется со старым. Апгрейд — отражать смещение в
          // ScrollOffsets на стороне UIActor, где у скролла меняется флаг RTL.
          p.x = max(0, cs.width - f.width - p.x)
        }
        // Поправка UIActor (решение 3 плана 13): разница накопленных поправок — в contentOffset.
        let d = info.shift - v.appliedShift
        v.appliedShift = info.shift
        if info.jump != v.jump {
          // Программная прокрутка без анимации (решение I2 финальной волны плана 13): встаём ровно в смещение, под
          // которое UIActor собрал кадр (не «прежнее плюс разница» — инерция успела бы увести прежнее), и
          // setContentOffset(animated: false) останавливает инерцию пальца и нашу анимацию.
          v.jump = info.jump
          v.requestAnimating = false
          jumped = true
          p = CGPoint(x: info.offset.x, y: info.offset.y)
        } else if !v.requestAnimating {
          p.x += CGFloat(d.x)
          p.y += CGFloat(d.y)
        }
        // Посреди нашей анимированной прокрутки поправка поглощается (решение I1 финальной волны плана 13): UIKit ведёт
        // анимацию абсолютной интерполяцией и затёр бы запись следующим кадром. Видимое на время быстрой прокрутки может
        // сдвинуться; далёкую цель перезапрашивает UIActor (RenderTree.reaimListRequest), к строке доводит конец.
      }
      if jumped { v.setContentOffset(p, animated: false) } else if p != before { v.contentOffset = p }
      v.mirroring = false
      report(v, scene)
      // Прыжок остановил инерцию и нашу анимацию, а их концов UIKit не шлёт (решение 2 плана 19): фаза — покой, если палец
      // не держит скролл.
      if jumped && !v.isDragging { setPhase(v, .idle, scene) }
      // Запрос, выпущенный до зеркала (onAppear → scrollTo(animated:)): ехать не от чего — доводка к строке сразу.
      if fresh && info.request != 0 { scene.scrollAnimationEnded(v.id) }
      // Анимированная прокрутка (решение 4 плана 13): новый запрос — едем к его цели. Палец держит скролл — не едем
      // (перезапрос UIActor'а мог разминуться со снятием строки «в ожидании» по началу перетаскивания).
      if info.request != v.request {
        v.request = info.request
        // Решение R4 доводки плана 13: перезапрос гасится перетаскиванием так же, как начало жеста (см.
        // scrollViewWillBeginDragging) — снимаем строку «в ожидании» и там, иначе она виснет до конца пальца и
        // получившееся зеркало прыгнет к устаревшей цели.
        if !v.isDragging { animateRequest(v, to: info.target, scene) } else { scene.scrollDragBegan(v.id) }
      }
      // Pull-to-refresh (решение 5 плана 13): спиннер UIKit на UIScrollView зеркала; конец действия — эпоха выросла.
      if info.refreshable, v.refreshControl == nil {
        let rc = UIRefreshControl()
        rc.addTarget(self, action: #selector(refreshTriggered(_:)), for: .valueChanged)
        v.refreshControl = rc
      } else if !info.refreshable, v.refreshControl != nil {
        v.refreshControl = nil
      }
      if info.refreshEpoch != v.refreshEpoch {
        v.refreshEpoch = info.refreshEpoch
        v.refreshControl?.endRefreshing()
      }
      v.rightToLeft = info.rightToLeft
      v.handoff = info.handoff
    }
  }

  /// Едем к цели запроса (решение 4 плана 13). Цель там же, где contentOffset (до 0.5 pt), — UIKit не поедет и конца не
  /// пришлёт: доводка сразу.
  private func animateRequest(_ v: BlinkScrollView, to target: SIMD2<Double>, _ scene: Scene) {
    let t = CGPoint(x: target.x, y: target.y)
    guard abs(t.x - v.contentOffset.x) >= 0.5 || abs(t.y - v.contentOffset.y) >= 0.5 else {
      v.requestAnimating = false
      scene.scrollAnimationEnded(v.id)
      return
    }
    // Решение R1 доводки плана 13: didEndScrollingAnimation прерванной (прежней) анимации приходит СИНХРОННО внутри
    // этого вызова setContentOffset(animated:) — делегат (ниже) увидел бы requestAnimating ещё поднятым от прежней
    // ноги и завершил бы прокрутку немедленно, не доехав до новой цели (было: посадка за 1200+ pt от строки). Флаг
    // снимаем заранее — синхронный конец прерванной ноги молча пропадает (guard там же не пройдёт).
    v.requestAnimating = false
    v.setContentOffset(t, animated: true)
    if abs(t.x - v.contentOffset.x) < 0.5 && abs(t.y - v.contentOffset.y) < 0.5 { scene.scrollAnimationEnded(v.id) }  // без окна — доехал синхронно, доводка сразу
    else { v.requestAnimating = true; setPhase(v, .animating, scene) }
  }

  /// Фаза скролла (решение 2 плана 19) → ScrollOffsets; сменилась — commit на UIActor (наблюдатели фазы).
  private func setPhase(_ v: BlinkScrollView, _ phase: ScrollPhase, _ scene: Scene) {
    if scene.scrollOffsets.setPhase(v.id, phase) { scene.scrollDidChange() }
  }

  /// Смещение UIScrollView с применённой им поправкой → ScrollOffsets; запись изменилась — commit на UIActor.
  private func report(_ v: BlinkScrollView, _ scene: Scene) {
    let o = SIMD2(Double(v.contentOffset.x), Double(v.contentOffset.y))
    if scene.scrollOffsets.set(v.id, o, shift: v.appliedShift) { scene.scrollDidChange() }
  }

  public func scrollViewDidScroll(_ v: UIScrollView) {
    guard let v = v as? BlinkScrollView, !v.mirroring, let scene else { return }
    report(v, scene)
  }

  public func scrollViewWillBeginDragging(_ v: UIScrollView) {
    guard let v = v as? BlinkScrollView else { return }
    v.requestAnimating = false   // палец перехватил прокрутку — доводки не будет…
    scene?.scrollDragBegan(v.id) // …и строки «в ожидании» тоже: свежее зеркало к ней не прыгнет
    if let scene { setPhase(v, .interacting, scene) }
  }

  /// Доводка (решение 2 плана 19): цель UIKit — по поведению скролла из реестра сцены, синхронно (UIKit ждёт). Записи
  /// нет (обычная инерция, пейджинг) или скролла нет в кадре — цель UIKit. UIKit даёт скорость в pt/мс, поведение — pt/с.
  /// Без скорости по оси UIKit к изменённой цели прыгает, а не едет: цель — где стоим, а к доводке едет наша анимация
  /// после отпускания (scrollViewDidEndDragging).
  public func scrollViewWillEndDragging(_ v: UIScrollView, withVelocity velocity: CGPoint,
                                        targetContentOffset t: UnsafeMutablePointer<CGPoint>) {
    guard let v = v as? BlinkScrollView, let scene, let entry = scene.scrollTargets.withLock({ $0[v.id] }),
          let info = scene.source.scrolls.first(where: { $0.id == v.id }) else { return }
    let m = Int(info.axis.rawValue)
    let proposed = SIMD2(Double(t.pointee.x), Double(t.pointee.y))
    let speed = SIMD2(Double(velocity.x), Double(velocity.y)) * 1000
    let r = ScrollTargetResolver.resolve(entry, info, proposed: proposed, velocity: speed)
    if speed[m] == 0 && abs(r[m] - proposed[m]) >= 0.5 {
      v.snapTarget = CGPoint(x: r.x, y: r.y)
      t.pointee = v.contentOffset
    } else {
      t.pointee = CGPoint(x: r.x, y: r.y)
    }
  }

  /// Отпустил: с инерцией — decelerating; без неё — покой, а отложенная доводка без скорости едет анимацией (фаза
  /// animating, конец — scrollViewDidEndScrollingAnimation; палец её перехватывает, как нашу анимированную прокрутку).
  public func scrollViewDidEndDragging(_ v: UIScrollView, willDecelerate: Bool) {
    guard let v = v as? BlinkScrollView, let scene else { return }
    let snap = v.snapTarget
    v.snapTarget = nil
    guard let snap, !willDecelerate else { setPhase(v, willDecelerate ? .decelerating : .idle, scene); return }
    v.setContentOffset(snap, animated: true)
    // Без окна UIKit доезжает синхронно и конца не шлёт — сразу покой.
    let arrived = abs(snap.x - v.contentOffset.x) < 0.5 && abs(snap.y - v.contentOffset.y) < 0.5
    setPhase(v, arrived ? .idle : .animating, scene)
  }

  /// Только из инерции: палец или наша анимация, её прервавшие, уже сменили фазу — поздний конец её не перебивает.
  public func scrollViewDidEndDecelerating(_ v: UIScrollView) {
    guard let v = v as? BlinkScrollView, let scene, scene.scrollOffsets.phase(v.id) == .decelerating else { return }
    setPhase(v, .idle, scene)
  }

  /// Конец анимации: фаза animating (наш запрос или доводка без скорости) → покой; конец нашего запроса — ещё и доводка
  /// UIActor'а к строке.
  public func scrollViewDidEndScrollingAnimation(_ v: UIScrollView) {
    guard let v = v as? BlinkScrollView, let scene else { return }
    if scene.scrollOffsets.phase(v.id) == .animating { setPhase(v, .idle, scene) }
    guard v.requestAnimating else { return }
    v.requestAnimating = false
    scene.scrollAnimationEnded(v.id)
  }

  @objc private func refreshTriggered(_ rc: UIRefreshControl) {
    guard let v = rc.superview as? BlinkScrollView, let scene else { return }
    scene.beginRefresh(v.id)
  }

  /// Контейнер записи зеркала (решения 3, 7 плана 7): host для −1, иначе UIScrollView скролла `s.scrolls[index]`;
  /// nil — этого скролла в зеркале нет (запись в координатах чужого контейнера, пропустить).
  func mirrorContainer(_ index: Int32, in s: FrameSnapshot) -> UIView? {
    index < 0 ? self : scrollViews[s.scrolls[Int(index)].id]
  }

  // MARK: - Острова (решение 7 плана 7)

  /// Острова snapshot'а s: view создаётся, когда остров впервые попал в кадр; _updateView — когда в реестре версия новее;
  /// после него и при смене предложенной ширины остров перемеряется sizeThatFits (решение 3 плана 16); view лежит в своём
  /// контейнере (host или UIScrollView скролла — прокрутка двигает его сама) по frame и прозрачности кадра. Ушедший из
  /// кадра (culling) прячется и хранит состояние; удалённый из реестра снимается после teardown (_dismantleView).
  /// Острова верхнего уровня — над UIScrollView зеркала, под остальными subview host'а (оверлеи), в порядке отрисовки
  /// snapshot'а (`s.islands` — pre-order): k-й остров верхнего уровня этого прохода переезжает на индекс `base + k`, где base —
  /// число ведущих UIScrollView; переезд — только если он ещё не там. subviews host'а — мостом раз на проход, как в
  /// syncScrollViews (аудит производительности плана 16: `firstIndex(of:)` на каждый остров — O(n²)); любая вставка или
  /// переезд view сбрасывает копию. ponytail: острова внутри одного скролла держат
  /// порядок первого появления (addSubview) — не порядок отрисовки; апгрейд — тот же insertSubview по индексу.
  /// ponytail: направление Blink UIKit-view острова не получает (semanticContentAttribute) — только traits host'а: под
  /// `.environment(\.layoutDirection, …)` рамка острова отражена, а UISwitch — нет (поля ввода плана 25 ставят его сами
  /// из своей настройки). Апгрейд — нести RTL-флаг ноды в IslandItem и ставить semanticContentAttribute.
  func syncIslands(_ s: FrameSnapshot) {
    guard let scene else { return }
    var seen = Set<UInt32>()
    var subs = subviews
    var subsFresh = true
    let base = subs.prefix { $0 is BlinkScrollView }.count
    var topIndex = 0
    for item in s.islands {
      guard let entry = scene.islands.entry(item.id) else { continue }
      guard let container = mirrorContainer(item.container, in: s) else { continue }
      var slot: IslandSlot
      if let old = islandViews[item.id] {
        slot = old
      } else {
        guard let v = entry.content._makeView() as? UIView else {
          preconditionFailure("\(type(of: entry.content)) вернул не UIView")
        }
        slot = IslandSlot(view: v, maker: type(of: entry.content))
        islandIDs[ObjectIdentifier(v)] = item.id
      }
      let width = item.proposal.isFinite ? item.proposal : Float(bounds.width)
      var remeasure = slot.width != width
      let updated = slot.version != entry.version
      let wasHidden = slot.view.isHidden
      let wasInteractive = slot.view.isUserInteractionEnabled
      if updated {
        if let input = slot.view as? NativeTextInput, let content = entry.content as? TextFieldContent {
          remeasure = input.receive(content) || remeasure
        } else {
          entry.content._updateView(slot.view)
          remeasure = true
        }
        slot.version = entry.version
      }
      if container === self {
        let want = base + topIndex
        if !subsFresh { subs = subviews; subsFresh = true }
        if want >= subs.count || subs[want] !== slot.view {
          insertSubview(slot.view, at: want)
          subsFresh = false
        }
        topIndex += 1
      } else if slot.view.superview !== container {
        container.addSubview(slot.view)   // мог уйти из subviews host'а
        subsFresh = false
      }
      let f = CGRect(x: item.origin.x, y: item.origin.y, width: CGFloat(item.size.x), height: CGFloat(item.size.y))
      if slot.view.frame != f { slot.view.frame = f }
      slot.view.alpha = CGFloat(item.opacity)
      slot.view.isHidden = false
      // ponytail: restore — значение до выключения; правки `_updateView` под выключением теряются (модель выключила view,
      // пока остров был под `.allowsHitTesting(false)`, — при включении вернётся прежнее, до следующей версии острова).
      // Апгрейд — при включении звать `_updateView` заново.
      if !item.interactive {
        if slot.restore == nil { slot.restore = slot.view.isUserInteractionEnabled }
        slot.view.isUserInteractionEnabled = false
      } else if let r = slot.restore {
        slot.view.isUserInteractionEnabled = r
        slot.restore = nil
      }
      if remeasure { measure(item.id, entry.content, &slot, width: width, scene: scene) }
      islandViews[item.id] = slot
      if updated || wasHidden || !wasInteractive && item.interactive {
        (slot.view as? NativeTextInput)?.refreshFocus()
      }
      seen.insert(item.id)
    }
    for (id, slot) in islandViews where !seen.contains(id) {
      if let entry = scene.islands.entry(id) {
        slot.view.isHidden = true
        if slot.version != entry.version, let input = slot.view as? NativeTextInput,
           let content = entry.content as? TextFieldContent {
          input.session.focus = content.focus
          input.refreshFocus()
        }
      } else {
        slot.maker._dismantleView(slot.view)
        slot.view.removeFromSuperview()
        islandViews[id] = nil
        islandIDs[ObjectIdentifier(slot.view)] = nil
      }
    }
  }

  /// Мера острова (решение 3 плана 16): предложение — (width, ∞), width — предложенная листу ширина (∞ — ширина host'а),
  /// не его рамка: ответ острова на предложение не влияет. Размер сменился или ещё не уходил — сцене прыжком на UIActor.
  /// Не конечный ответ — ошибка представления: не уходит (на UIActor он уронил бы сцену вдали от виновника), main пишет
  /// диагностику с типом острова.
  private func measure(_ id: UInt32, _ content: any _Island, _ slot: inout IslandSlot, width: Float, scene: Scene) {
    slot.width = width
    let s = content._sizeThatFits(SIMD2(width, .infinity), view: slot.view)
    if let v = s, !(v.x.isFinite && v.y.isFinite) {
      let name = String(describing: type(of: content)), size = String(describing: v)
      Signposts.diagnostics.error("\(name, privacy: .public).sizeThatFits: размер \(size, privacy: .public) не конечный — пропущен")
      return
    }
    guard !slot.sent || s != slot.size else { return }
    slot.sent = true
    slot.size = s
    Task { @UIActor in scene.setIslandSize(id, s) }
  }

  /// BlinkIsland.invalidateSize: остров, чей view — view или его предок до host'а, перемеряется по той же ширине.
  func invalidateIslandSize(_ view: UIView) {
    guard let scene else { return }
    var v: UIView? = view
    while let w = v, w !== self {
      if let id = islandIDs[ObjectIdentifier(w)] {
        guard var slot = islandViews[id], let entry = scene.islands.entry(id) else { return }
        measure(id, entry.content, &slot, width: slot.width, scene: scene)
        islandViews[id] = slot
        return
      }
      v = w.superview
    }
  }

  // MARK: - Жесты (решение 8)

  /// Модальная блокировка (решение 8 плана 14): UIKit нашёл UIScrollView зеркала или остров, а над ним нарисовано
  /// hit-testable — касание ближайшему незакрытому скроллу-предку (задача 6 подпроекта 21: вертикальный свайп с кнопки
  /// над каруселью едет лентой), а нет такого — host'у. Распознаватели host'а — предки обоих, цель найдут по
  /// snapshot'у; прокрутка и поле под заслоном молчат. Зеркала, которого в последнем snapshot'е уже нет (isCovered →
  /// nil: UIActor его убрал, main ещё не синхронизировал), касание тоже не получает (аудит concurrency финальной волны
  /// плана 14).
  open override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let v = super.hitTest(point, with: event)
    guard let scene, let v, v !== self else { return v }
    let q = SIMD2(Float(point.x), Float(point.y))
    var covered = false                                 // первый скролл/остров по пути вверх закрыт — ищем предка
    var u: UIView? = v
    while let w = u, w !== self {
      u = w.superview
      let open: Bool
      if let sv = w as? BlinkScrollView { open = scene.source.isCovered(scroll: sv.id, island: nil, at: q) == false }
      else if !covered, let id = islandIDs[ObjectIdentifier(w)] {
        open = scene.source.isCovered(scroll: nil, island: id, at: q) == false
      } else { continue }
      if open { return covered ? w : v }
      covered = true
    }
    return covered ? self : v
  }

  private func installGestures() {
    guard !gesturesInstalled else { return }
    gesturesInstalled = true
    addGestureRecognizer(tap)
    addGestureRecognizer(doubleTap)
    addGestureRecognizer(longPress)
    addGestureRecognizer(pan)
    addGestureRecognizer(pinch)
    addGestureRecognizer(rotation)
  }

  @objc private func handleTap(_ g: UITapGestureRecognizer) { deliver(.tap, at: g.location(in: self)) }

  @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) { deliver(.doubleTap, at: g.location(in: self)) }

  /// Long press и его продолжение перетаскиванием (решение 4 плана 16): цель и точка — при признании, дальше события
  /// идут ей же с translation от этой точки, до подъёма пальца. allowableMovement (10 pt) UIKit проверяет только до
  /// признания: после .began движение шлёт .changed и не отменяет жест. Отмена системой (.cancelled/.failed) — тот же
  /// конец с `isCancelled` (решение M4 финальной волны плана 16). internal: тесты зовут с заглушкой состояния.
  @objc func handleLongPress(_ g: UILongPressGestureRecognizer) {
    guard let scene else { return }
    let p = g.location(in: self)
    let q = SIMD2(Float(p.x), Float(p.y))
    switch g.state {
    case .began:
      pressTarget = scene.source.hitTest(q, mask: .longPress) ?? 0
      pressStart = q
      if pressTarget != 0 { scene.dispatch(GestureEvent(kind: .longPress, target: pressTarget, location: q)) }
    case .changed:
      guard pressTarget != 0 else { return }
      scene.dispatch(GestureEvent(kind: .longPressChanged, target: pressTarget, location: q,
                                  translation: q - pressStart))
    case .ended, .cancelled, .failed:
      guard pressTarget != 0 else { return }
      scene.dispatch(GestureEvent(kind: .longPressEnded, target: pressTarget, location: q, translation: q - pressStart,
                                  isCancelled: g.state != .ended))
      pressTarget = 0
    default:
      return
    }
  }

  /// Hit-test по последнему snapshot'у и текущим смещениям → событие на UIActor; false — цели нет. internal: тесты и
  /// активация элемента accessibility зовут напрямую.
  @discardableResult
  func deliver(_ kind: GestureEvent.Kind, at p: CGPoint) -> Bool {
    guard let id = target(kind.mask, at: p) else { return false }
    return activate(kind, target: id, at: p)
  }

  func activate(_ kind: GestureEvent.Kind, target id: UInt32, at p: CGPoint) -> Bool {
    guard let scene else { return false }
    if kind == .tap, let activation = scene.islands.submitActivation(id) {
      let match = scene.islands.focusTarget(activation.focus.id)
      if !match.ambiguous, let island = match.island, let input = islandViews[island]?.view as? NativeTextInput {
        input.activate(activation, gesture: id)
      }
    } else {
      scene.dispatch(GestureEvent(kind: kind, target: id, location: SIMD2(Float(p.x), Float(p.y))))
    }
    return true
  }

  /// id цели маски mask в точке p (координаты host'а) по последнему snapshot'у; nil — нет цели или сцены.
  private func target(_ mask: GestureMask, at p: CGPoint) -> UInt32? {
    scene?.source.hitTest(SIMD2(Float(p.x), Float(p.y)), mask: mask)
  }

  /// Есть ли цель маски mask в p (internal: BlinkScrollView и тесты).
  func hasTarget(_ mask: GestureMask, at p: CGPoint) -> Bool { target(mask, at: p) != nil }

  /// Гасит pan, long press и pinch, когда под пальцем нет цели (решение 8) — иначе распознаватель без цели всё равно
  /// начинается и не даёт UIScrollView получить тот же палец (long press признаётся через 0.5 с неподвижности,
  /// после чего UIKit проваливает scroll pan для этого касания). Pan: цель — в точке касания (`pan.start`), до начала
  /// движения; у цели с осью — только если сдвиг от точки касания больше по её оси (решение 4 плана 16):
  /// иначе pan проваливается, и прокрутка, ждавшая его провала, начинается. Long press: цель — под пальцем сейчас.
  /// Pinch и rotation берут цель в центре касаний. Без сцены long press, pinch и rotation не начинаются.
  /// UIView зовёт этот же метод и для чужих распознавателей: их отдаём super.
  open override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
    guard let scene else {
      return g === longPress || g === pinch || g === rotation ? false : super.gestureRecognizerShouldBegin(g)
    }
    if g === pan {
      // Точка касания — из touchesBegan: translation(in:) в этот момент UIKit отдаёт уже за вычетом порога сдвига
      // (на симуляторе — (0, 0) после 10 pt пути), и по нему ни точки касания, ни оси не восстановить.
      let p = pan.location(in: self), t = pan.translation(in: self)
      let s = pan.start ?? CGPoint(x: p.x - t.x, y: p.y - t.y)
      let hit = scene.source.hitTarget(SIMD2(Float(s.x), Float(s.y)), mask: .drag)
      let moved = CGPoint(x: p.x - s.x, y: p.y - s.y)
      dragTarget = hit.map { BlinkHostView.panShouldBegin(axis: $0.axis, translation: moved) ? $0.id : 0 } ?? 0
      return dragTarget != 0
    }
    if g === longPress { return hasTarget(.longPress, at: longPress.location(in: self)) }
    if g === pinch {
      pinchTarget = target(.pinch, at: pinch.location(in: self)) ?? 0
      return pinchTarget != 0
    }
    if g === rotation {
      rotationTarget = target(.rotation, at: rotation.location(in: self)) ?? 0
      return rotationTarget != 0
    }
    return super.gestureRecognizerShouldBegin(g)
  }

  /// Ось drag-цели (HitTarget.axis: 0 — любая, 1 — x, 2 — y) пускает первый сдвиг t: он больше по её оси.
  static func panShouldBegin(axis: UInt8, translation t: CGPoint) -> Bool {
    switch axis {
    case 1: abs(t.x) > abs(t.y)
    case 2: abs(t.y) > abs(t.x)
    default: true
    }
  }

  /// Касание внутри острова — его, а не сцены (решение 7 плана 7): иначе тап по UISwitch в строке с onTapGesture
  /// переключил бы и строку. Распознаватели host'а берут касания только самого host'а и UIScrollView зеркала.
  public func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    receives(g, on: touch.view, at: touch.location(in: self))
  }

  /// shouldReceive без UITouch (internal: тесты). Решение 4 плана 16: двойной тап берёт касание, только если под ним
  /// его цель, — без неё он не участвует, и одиночный тап его не ждёт. Long press берёт выдержку цели под касанием:
  /// UIKit заводит таймер в touchesBegan, после shouldReceive.
  func receives(_ g: UIGestureRecognizer, on v: UIView?, at p: CGPoint) -> Bool {
    guard ownsTouch(on: v) else { return false }
    if g === doubleTap { return hasTarget(.doubleTap, at: p) }
    if g === longPress, contextMenus != nil, hasTarget(.contextMenu, at: p) { return false }
    if g === longPress, let t = scene?.source.hitTarget(SIMD2(Float(p.x), Float(p.y)), mask: .longPress) {
      // 0 — выдержка UIKit по умолчанию, а не прошлой цели (поправка M2 ревью задачи 3).
      longPress.minimumPressDuration = t.duration > 0 ? TimeInterval(t.duration) : 0.5
    }
    return true
  }

  /// internal: тесты зовут без UITouch.
  func ownsTouch(on v: UIView?) -> Bool { v == nil || v === self || v is BlinkScrollView }

  /// Одиночный тап ждёт провала двойного, только если под пальцем цель двойного тапа (решение 4 плана 16): иначе тап
  /// без задержки. UIKit спрашивает зависимости после shouldReceive и touchesBegan нового касания (проверено на
  /// симуляторе): tap.location здесь — уже точка касания, как и `pan.start` ниже.
  public func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
    g === tap && other === doubleTap && hasTarget(.doubleTap, at: tap.location(in: self))
  }

  /// Прокрутка UIScrollView зеркала ждёт провала pan'а host'а, когда касание началось на drag-цели (решение 4 плана
  /// 16): свайп строки с осью — её, прокрутка с той же строки — скролла (pan цели проваливается по оси). Без цели
  /// внутри скролла зависимости нет — прокрутка без задержки.
  public func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
    guard g === pan, let sv = other.view as? BlinkScrollView, other === sv.panGestureRecognizer, let start = pan.start
    else { return false }
    // Только цель внутри этого скролла (поправка I1 ревью задачи 3): объемлющая скролл drag-цель (шторка, карточка с
    // ScrollView) прокрутку не держит — внутренний скролл первым, как в UIKit/SwiftUI.
    return scene?.source.dragTarget(SIMD2(Float(start.x), Float(start.y)), inside: sv.id) ?? false
  }

  /// Отдаёт ли скролл sv pan у края (`.scrollEdgeHandoff`, задача 6 подпроекта 21): палец сейчас в p, касание — в
  /// `pan.start` (translation(in:) UIKit к этому моменту уже за вычетом порога), drag-цель под касанием — объемлющая
  /// sv. internal: BlinkScrollView и тесты.
  func handsOff(_ sv: BlinkScrollView, at p: CGPoint) -> Bool {
    guard !sv.handoff.isEmpty, let scene, let s = pan.start else { return false }
    let q = SIMD2(Float(s.x), Float(s.y))
    let target = scene.source.hitTarget(q, mask: .drag)
    let enclosing = target != nil && !scene.source.dragTarget(q, inside: sv.id)
    let inset = sv.adjustedContentInset
    let vertical = sv.axis == .vertical
    let lower = vertical ? -inset.top : -inset.left
    let upper = max(lower, vertical ? sv.contentSize.height + inset.bottom - sv.bounds.height
                                    : sv.contentSize.width + inset.right - sv.bounds.width)
    return sv.handoff.handsOff(axis: sv.axis, rightToLeft: sv.rightToLeft,
                               offset: vertical ? sv.contentOffset.y : sv.contentOffset.x, lower: lower, upper: upper,
                               pull: vertical ? p.y - s.y : p.x - s.x, target: enclosing ? target?.axis : nil)
  }

  /// Drag, pinch and rotation can compose a single transform.
  public func gestureRecognizer(_ g: UIGestureRecognizer,
                                shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
    g !== other && (g === pinch || g === pan || g === rotation)
      && (other === pinch || other === pan || other === rotation)
  }

  /// Drag цели (решение 8): отмена системой — конец с `isCancelled` (решение M4 финальной волны плана 16); скорость —
  /// `velocity(in:)` (задача 6 подпроекта 21). internal: тесты зовут с заглушкой состояния.
  @objc func handlePan(_ g: UIPanGestureRecognizer) {
    guard let scene, dragTarget != 0 else { return }
    let kind: GestureEvent.Kind
    switch g.state {
    case .began, .changed: kind = .dragChanged
    case .ended, .cancelled, .failed: kind = .dragEnded
    default: return
    }
    let p = g.location(in: self), t = g.translation(in: self), v = g.velocity(in: self)
    let q = kind == .dragChanged ? (pan.predicted ?? p) : p
    scene.dispatch(GestureEvent(kind: kind, target: dragTarget, location: SIMD2(Float(p.x), Float(p.y)),
                                translation: SIMD2(Float(t.x), Float(t.y)), predicted: SIMD2(Float(q.x), Float(q.y)),
                                velocity: SIMD2(Float(v.x), Float(v.y)),
                                isCancelled: g.state == .cancelled || g.state == .failed))
    if kind == .dragEnded { dragTarget = 0 }
  }

  @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
    guard let scene, pinchTarget != 0 else { return }
    let kind: GestureEvent.Kind
    switch g.state {
    case .began, .changed: kind = .pinchChanged
    case .ended, .cancelled, .failed: kind = .pinchEnded
    default: return
    }
    let p = g.location(in: self)
    scene.dispatch(GestureEvent(kind: kind, target: pinchTarget, location: SIMD2(Float(p.x), Float(p.y)),
                                scale: Float(g.scale), isCancelled: g.state == .cancelled || g.state == .failed))
    if kind == .pinchEnded { pinchTarget = 0 }
  }

  @objc func handleRotation(_ recognizer: UIRotationGestureRecognizer) {
    guard let scene, rotationTarget != 0 else { return }
    let kind: GestureEvent.Kind
    switch recognizer.state {
    case .began, .changed: kind = .rotationChanged
    case .ended, .cancelled, .failed: kind = .rotationEnded
    default: return
    }
    let center = recognizer.location(in: self)
    scene.dispatch(GestureEvent(kind: kind, target: rotationTarget, location: SIMD2(Float(center.x), Float(center.y)),
                                rotation: Float(recognizer.rotation),
                                isCancelled: recognizer.state == .cancelled || recognizer.state == .failed))
    if kind == .rotationEnded { rotationTarget = 0 }
  }
}

/// Скрытый UIScrollView scroll-ноды (спек §7): прозрачный, без контента — только физика, bounce, индикаторы и жесты.
/// Смещение уходит в ScrollOffsets через делегата (BlinkHostView).
public final class BlinkScrollView: UIScrollView {
  public let id: UInt32
  /// Ось и направление скролла из последнего snapshot'а (syncScrollViews).
  var axis = Axis.vertical
  var rightToLeft = false
  /// Накопленная поправка UIActor, уже применённая к contentOffset (решение 3 плана 13).
  var appliedShift = SIMD2<Double>.zero
  /// Номер последнего исполненного запроса анимированной прокрутки и флаг «едем по нему» (решение 4 плана 13):
  /// конец чужой анимации (раскрытие поля над клавиатурой) доводку не запускает, перетаскивание её отменяет.
  var request: UInt32 = 0
  var requestAnimating = false
  /// Номер последней исполненной программной прокрутки без анимации (решение I2 финальной волны плана 13).
  var jump: UInt32 = 0
  /// Доводка, отложенная до отпускания пальца без скорости (решение 2 плана 19): едет анимацией в scrollViewDidEndDragging.
  var snapTarget: CGPoint?
  /// Зеркало меняет геометрию (решение C1 финальной волны плана 13): scrollViewDidScroll молчит — зажим UIKit уходит
  /// одним отчётом после записи смещения, с уже применённой поправкой.
  var mirroring = false
  /// Эпоха pull-to-refresh, снятая с последнего snapshot'а (решение 5 плана 13): сменилась — конец action, снять спиннер.
  var refreshEpoch: UInt32 = 0
  /// Края `.scrollEdgeHandoff` из последнего snapshot'а (задача 6 подпроекта 21).
  var handoff: Edge.Set = []

  init(id: UInt32) {
    self.id = id
    super.init(frame: .zero)
    backgroundColor = .clear
    isOpaque = false
    contentInsetAdjustmentBehavior = .never
    // Индикатор: отступы вертикального (бары и глубина ignoresSafeArea) приходят в margins — UIKit не добавляет к ним
    // safe area второй раз. ponytail: горизонтальный индикатор тоже без safe area (отступов у горизонтальных нет, решение
    // 4 плана 14); апгрейд — true у горизонтальных.
    automaticallyAdjustsScrollIndicatorInsets = false
  }

  required init?(coder: NSCoder) { fatalError("BlinkScrollView: только программно") }

  /// Два пальца на цели pinch или rotation получает host (решение 4 плана 16, поправка M1 ревью задачи 3): pan скролла
  /// уступает, а не ждёт pinch — ожидание заморозило бы пейджинг одним пальцем до его подъёма (pinch с одним пальцем не
  /// проваливается). Один палец — прокрутка, кроме края `.scrollEdgeHandoff`, тянущего наружу, над объемлющей
  /// drag-целью (задача 6 подпроекта 21): там свой pan не начинается, и признаётся pan host'а, который он гасил бы.
  /// ponytail: сдвинулся первый палец на порог (10 pt) до касания второго — страница уже едет, и pinch проигрывает
  /// (асимметричный pinch с неподвижным пальцем тоже может сдвинуть центр); апгрейд — отменять прокрутку, когда pinch
  /// всё же начался на цели.
  public override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
    guard super.gestureRecognizerShouldBegin(g) else { return false }
    guard g === panGestureRecognizer, let host = delegate as? BlinkHostView else { return true }
    if g.numberOfTouches >= 2 { return !host.hasTarget([.pinch, .rotation], at: g.location(in: host)) }
    return !host.handsOff(self, at: g.location(in: host))
  }
}

/// Pan host'а с прогнозом касания (спек §7, решение 7 плана 10): UIKit досчитывает, где палец будет к показу кадра, —
/// drag рисуется там, а не на кадр позади. ponytail: прогноз первого касания, не центроида многопальцевого pan;
/// апгрейд — центроид касаний, если понадобится многопальцевый drag.
final class BlinkPanGestureRecognizer: UIPanGestureRecognizer {
  /// Последний прогноз в координатах view; nil — прогноза нет (начало жеста, UIKit не дал).
  private(set) var predicted: CGPoint?
  /// Точка первого касания в координатах view (решение 4 плана 16): по ней host решает, ждать ли прокрутке провала
  /// этого pan'а; nil — касаний нет. internal var: тесты ставят её без касаний. ponytail: ось цели сравнивает центр
  /// нынешних касаний с первым пальцем — второй палец до начала pan'а добавляет в сдвиг половину разноса; апгрейд —
  /// держать первый UITouch и мерить его собственный сдвиг.
  var start: CGPoint?

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    predicted = nil
    if start == nil { start = touches.first?.location(in: view) }
    super.touchesBegan(touches, with: event)
  }

  override func reset() {
    super.reset()
    start = nil
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    predicted = touches.first.flatMap { event.predictedTouches(for: $0)?.last?.location(in: view) }
    super.touchesMoved(touches, with: event)
  }
}

/// Флаг «прыжок на main заведён» (решение 6 плана 7): отдельный объект, чтобы наблюдатель на UIActor держал только его и
/// замыкание со слабой ссылкой на view, созданное на main, — счётчик ссылок view UIActor не трогает, сильная ссылка
/// берётся и отпускается только на main. Порядок: сброс флага на main идёт до чтения snapshot'а, а полный порядок между
/// публикацией и чтением дают Mutex'ы `SnapshotSource.latest` и `IslandRegistry`; станет `latest` lock-free — пересмотреть,
/// как у `Scene.vsync`.
private final class MirrorFlag: Sendable {
  let pending = Atomic<Bool>(false)
}

private extension UserInterfaceSizeClass {
  init?(_ value: UIUserInterfaceSizeClass) {
    switch value {
    case .compact: self = .compact
    case .regular: self = .regular
    default: return nil
    }
  }
}

extension DynamicTypeSize {
  /// Настройка UIKit → шкала Blink; .unspecified (view без окна) — .large, как у системы по умолчанию.
  init(_ c: UIContentSizeCategory) {
    switch c {
    case .extraSmall: self = .xSmall
    case .small: self = .small
    case .medium: self = .medium
    case .extraLarge: self = .xLarge
    case .extraExtraLarge: self = .xxLarge
    case .extraExtraExtraLarge: self = .xxxLarge
    case .accessibilityMedium: self = .accessibility1
    case .accessibilityLarge: self = .accessibility2
    case .accessibilityExtraLarge: self = .accessibility3
    case .accessibilityExtraExtraLarge: self = .accessibility4
    case .accessibilityExtraExtraExtraLarge: self = .accessibility5
    default: self = .large
    }
  }
}

private extension UIView {
  var containsFirstResponder: Bool { isFirstResponder || subviews.contains { $0.containsFirstResponder } }
}
#endif
