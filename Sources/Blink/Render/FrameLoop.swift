import Synchronization

/// Сон display link'а (решение 4 плана 23): после `idleCallbacks` пустых колбэков подряд render thread ставит паузу,
/// будит `wake()` с любого потока. Протокол без Metal и часов: FrameLoop исполняет его решения (`isPaused`), тесты
/// гоняют его напрямую.
///
/// Будильник не теряется. Будящий сначала публикует изменение, потом зовёт `wake()`: seqCst-инкремент `wakes`, затем
/// seqCst-чтение `asleep`. Render thread читает `wakes` в начале колбэка (`enter`), потом — состояние (nextFrame, покой),
/// и, решив спать, пишет `asleep = true` и перечитывает `wakes` (оба seqCst). Это пара Деккера: в едином порядке
/// seqCst-операций хотя бы одна сторона видит запись другой. Перечитывание видит инкремент — паузы нет. Будящий видит
/// `asleep` — ставит в run loop render thread'а снятие паузы; тред один, так что блок выполнится после текущего колбэка,
/// то есть после паузы. Инкремент, попавший уже в чтение `enter`, синхронизирует публикацию с колбэком (release/acquire
/// по `wakes`): его изменение колбэк увидел сам и от него не уснул бы. Оба увидели — лишнее снятие паузы безвредно.
///
/// Фон — барьер (M1 ревью Task 4): кадр уходит на GPU только внутри `submit` под замком `gate`, флаг `suspended` там же
/// перечитывается; `suspend()` пишет флаг и берёт замок. После возврата `suspend()` ни один кадр на GPU не уйдёт, а
/// кадр, который отдают в этот момент, уже отдан.
final class LinkNap: Sendable {
  static let idleCallbacks = 4
  private let wakes = Atomic<UInt64>(0)
  private let asleep = Atomic<Bool>(false)
  private let suspended = Atomic<Bool>(false)
  /// Пустых колбэков подряд — только render thread; атомик — ради Sendable.
  private let idleRun = Atomic<Int>(0)
  private let gate = Mutex(())

  /// Render thread, начало колбэка: счётчик будильников, от которого судить о покое; nil — цикл в фоне: поставить паузу,
  /// кадр не строить.
  func enter() -> UInt64? {
    suspended.load(ordering: .sequentiallyConsistent) ? nil : wakes.load(ordering: .sequentiallyConsistent)
  }

  /// Render thread, после `nextFrame`: `idle` — кадр не строился и источнику кадры не нужны; `seen` — из `enter`.
  /// true — поставить паузу.
  func leave(idle: Bool, seen: UInt64) -> Bool {
    guard idle else {
      idleRun.store(0, ordering: .relaxed)
      return false
    }
    let run = idleRun.load(ordering: .relaxed) + 1
    idleRun.store(run, ordering: .relaxed)
    guard run >= LinkNap.idleCallbacks else { return false }
    asleep.store(true, ordering: .sequentiallyConsistent)
    guard wakes.load(ordering: .sequentiallyConsistent) == seen else {   // будильник после начала колбэка
      asleep.store(false, ordering: .sequentiallyConsistent)
      idleRun.store(0, ordering: .relaxed)
      return false
    }
    return true
  }

  /// Любой поток, после публикации изменения. true — цикл спит: поставить `unpause` в run loop render thread'а.
  func wake() -> Bool {
    wakes.add(1, ordering: .sequentiallyConsistent)
    return asleep.load(ordering: .sequentiallyConsistent) && !suspended.load(ordering: .sequentiallyConsistent)
  }

  /// Render thread (блок будильника или возврата из фона). true — снять паузу; в фоне — нет.
  func unpause() -> Bool {
    guard !suspended.load(ordering: .sequentiallyConsistent) else { return false }
    idleRun.store(0, ordering: .relaxed)
    asleep.store(false, ordering: .sequentiallyConsistent)
    return true
  }

  /// Render thread: отдать кадр GPU (`body` — от command buffer'а до commit), если цикл не в фоне. false — в фоне: кадр
  /// не отдан.
  func submit(_ body: () -> Void) -> Bool {
    gate.withLock { _ in
      guard !suspended.load(ordering: .sequentiallyConsistent) else { return false }
      body()
      return true
    }
  }

  /// Фон и остановка: будильники не будят до `resume`, кадры на GPU не уходят. Ждёт кадр, который отдают сейчас, —
  /// не дольше записи одного кадра: `inflight.wait()` FrameLoop'а — до барьера, GPU вызывающий не ждёт.
  func suspend() {
    suspended.store(true, ordering: .sequentiallyConsistent)
    gate.withLock { _ in }
  }
  func resume() { suspended.store(false, ordering: .sequentiallyConsistent) }
}

#if canImport(UIKit)
import QuartzCore
import Metal

/// Владеет render thread. Delegate CAMetalDisplayLink вызывается на этом треде.
public final class FrameLoop: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
  private let layer: CAMetalLayer
  private let renderer: Renderer
  private let source: FrameSource
  private let inflight: DispatchSemaphore
  /// Одно замыкание на весь срок жизни: литеральное `addCompletedHandler { ... }` создавало бы контекст
  /// замыкания каждый кадр (мост в ObjC-блок остаётся в любом случае).
  private let signalInflight: MTLCommandBufferHandler
  /// `layer.contentsScale` пишет main thread, а читает render thread: битовый паттерн Float через атомик.
  /// Несинхронизированное чтение самого свойства могло бы дать промежуточное значение, а любое значение ≠
  /// текущего роняет атлас (сброс, новая эпоха, memset 16 МБ), а не просто портит uniforms одного кадра.
  private let scaleBits: Atomic<UInt32>
  private var frame = FrameBatches()                  // только render thread
  /// Время показа прошлого кадра и оценка периода (только render thread): время показа следующего кадра уходит в
  /// FrameContext.nextFrameTime — под него UIActor считает анимации (решение 6 плана 6).
  private var lastPresentation: Double = 0
  /// До первой измеренной разницы — 1/120 с; первая разница ставится как есть (иначе 60 Гц экран первые кадры считался
  /// бы на 8 мс раньше, пока EMA догоняет), дальше — EMA.
  private var frameInterval: Double = 1.0 / 120
  private var intervalMeasured = false
  private let statsBox: StatsBox
  private var link: CAMetalDisplayLink?
  let thread: RenderThread   // internal: тесты проверяют join после stop()
  /// Сон display link'а в покое и в фоне (решение 4 плана 23).
  private let nap = LinkNap()
  /// Link, поставленный на паузу, — для снятия её из блока будильника. Только render thread: `link` пишет main.
  private var pausedLink: CAMetalDisplayLink?
  /// Кадр собран, но не отдан: фон настал между `nextFrame` и отдачей (барьер `suspend`). На возврате его показывают
  /// заново из `frame` — источник уже счёл его нарисованным. Только render thread.
  private var unshown = false

  /// Процесс-уникальный счётчик FrameLoop (пункт 1 фикс-волны): не ObjectIdentifier — адрес освобождённого
  /// FrameLoop переиспользуется, и SnapshotSource обманулся бы, приняв новый loop за старый.
  private static let loopIDs = Atomic<UInt64>(0)
  private let loopID = FrameLoop.loopIDs.add(1, ordering: .relaxed).newValue

  /// Собирать нативные подтверждения показа (`displayedCount`, `lastDisplayedTime`, `lateCount`) и колбэки без
  /// timestamp (`unconfirmedCount`). Диагностика неполна: отсутствие подтверждения не доказывает невидимость.
  /// Обработчик — блок с контекстом на кадр, поэтому только по флагу (оверлей, бенч). Пишет кто угодно, читает render thread.
  /// На симуляторе не действует: в его SDK у `MTLDrawable` нет `addPresentedHandler`, эти метрики там всегда 0.
  public var measuresPresentation: Bool {
    get { presentationMeasured.load(ordering: .relaxed) }
    set { presentationMeasured.store(newValue, ordering: .relaxed) }
  }
  private let presentationMeasured = Atomic<Bool>(false)

  /// Устройство Metal: для `ResourceSampler(device:)`.
  public var device: MTLDevice { renderer.context.device }

  /// Снимок под Mutex. ponytail: копия делит буферы массивов с render thread, следующий record()
  /// делает COW (~4 аллокации на чтение; оверлей читает 4 раза в секунду). Убрать: fixed-size storage
  /// (InlineArray с iOS 26) или отдавать сводку-POD вместо всей структуры.
  public var stats: FrameStats { statsBox.lock.withLock { $0 } }

  /// Scale, с которым render thread соберёт следующий кадр (internal: это же читают тесты).
  var contentsScale: Float { Float(bitPattern: scaleBits.load(ordering: .relaxed)) }

  public init(layer: CAMetalLayer, renderer: Renderer, source: FrameSource) {
    self.layer = layer; self.renderer = renderer; self.source = source
    let inflight = DispatchSemaphore(value: 3)
    self.inflight = inflight
    let box = StatsBox(); statsBox = box   // обработчик держит только ящик со статистикой, не FrameLoop: цикла удержания нет
    signalInflight = { cb in
      box.lock.withLock { $0.record(.gpu, seconds: cb.gpuEndTime - cb.gpuStartTime) }
      inflight.signal()
    }
    scaleBits = Atomic(Float(layer.contentsScale).bitPattern)
    thread = RenderThread()
    super.init()
  }

  /// Только main thread, рядом с записью `layer.contentsScale` (`BlinkHostView.didMoveToWindow`/`layoutSubviews`):
  /// render thread сам это свойство не читает. Новый scale будит цикл.
  public func setContentsScale(_ s: CGFloat) {
    let bits = Float(s).bitPattern
    if scaleBits.exchange(bits, ordering: .relaxed) != bits { wake() }
  }

  /// Любой поток, после того как изменение опубликовано: уснувший цикл просыпается к следующему vsync'у (решение 4
  /// плана 23). Бодрому — два атомика, без аллокаций.
  public func wake() {
    guard nap.wake() else { return }
    // ponytail: CFRunLoopPerformBlock копирует блок в кучу — аллокация на пробуждение из сна, не на кадр.
    thread.perform { [weak self] in self?.unpause() }
  }

  /// Фон (`BlinkHostView` на didEnterBackground; attach в фоне): после возврата ни один кадр не уйдёт на GPU — кадр,
  /// который отдают сейчас, дожидаемся (не дольше его записи). Колбэк, заставший флаг, ставит паузу; будильники не будят
  /// до `resume()`. Любой поток, кроме render thread.
  public func suspend() { nap.suspend() }

  /// Возврат из фона: снять паузу — кадр со всем, что опубликовано за фон. Main thread, как start/stop.
  public func resume() {
    guard link != nil else { return }   // не стартовал или остановлен
    nap.resume()
    thread.perform { [weak self] in self?.unpause() }
  }

  /// Render thread: блок будильника.
  private func unpause() {
    if nap.unpause() { pausedLink?.isPaused = false }
  }

  /// Render thread. Время показа забываем: первая разница после сна (и короткого, < 0.1 с) — не период кадра, и EMA,
  /// по которой UIActor считает анимации, не должна её брать.
  private func pause(_ link: CAMetalDisplayLink) {
    pausedLink = link
    link.isPaused = true
    lastPresentation = 0
  }

  /// FrameLoop одноразовый: после stop() RenderThread не перезапустить, а сон остаётся в фоне (`suspended`).
  public func start() {
    guard link == nil else { return }   // повторный start() оставил бы висеть второй display link
    thread.start()
    let runLoop = thread.waitForRunLoop()
    // Будильник (решение 4 плана 23): источник зовёт его на каждое видимое изменение. Слот один — новый цикл забирает его
    // у прежнего; остановленный будильники игнорирует. Слабо: цикл сам держит источник.
    source.onWake { [weak self] in self?.wake() }
    let link = CAMetalDisplayLink(metalLayer: layer)
    link.delegate = self
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    link.add(to: runLoop, forMode: .default)
    self.link = link
  }

  public func stop() { teardown(join: true) }

  /// deinit может выполняться на render thread (weak delegate → strong temporary на время колбэка или блока будильника):
  /// join там = self-deadlock. И на любом треде, где зовут будильник (UIActor, main): `[weak self]` держит цикл сильно на
  /// время вызова. Замок барьера в deinit свободен: колбэк держит цикл сильно, пока его держит.
  deinit { teardown(join: false) }

  private func teardown(join: Bool) {
    guard let link else { return }              // не стартовали или уже остановлены
    nap.suspend()                               // будильники остановленному блоков не ставят, кадры не уходят
    link.remove(from: thread.waitForRunLoop(), forMode: .default)
    link.invalidate()
    self.link = nil
    thread.cancelAndStop(join: join)
  }

  public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    statsBox.lock.withLock { $0.callbackCount += 1 }
    guard let seen = nap.enter() else { return pause(link) }   // фон
    let presentation = update.targetPresentationTimestamp
    let d = presentation - lastPresentation
    if lastPresentation > 0, d > 0.002, d < 0.1 {
      frameInterval = intervalMeasured ? frameInterval + (d - frameInterval) * 0.2 : d
      intervalMeasured = true
    }
    lastPresentation = presentation
    var context = FrameContext(targetTime: update.targetTimestamp, scale: contentsScale, glyphs: renderer.glyphs,
                               images: renderer.images, loop: loopID, nextFrameTime: presentation + frameInterval,
                               presentationTime: presentation)
    context.stats = statsBox
    // Кадр, не отданный перед фоном (`unshown`), показывается заново: источник его уже счёл нарисованным.
    let built = source.nextFrame(into: &frame, context: context) || unshown
    // Покой (решение 4 плана 23): кадр не строился, источнику кадры не нужны, декодов в полёте нет.
    if nap.leave(idle: !built && source.isIdle && !renderer.images.isDecoding, seen: seen) { pause(link) }
    guard built else { return }
    inflight.wait()   // до барьера фона: suspend() ждёт не дольше записи кадра, GPU main не ждёт
    let submitted = nap.submit {
      let t0 = CACurrentMediaTime()
      guard let cb = renderer.context.queue.makeCommandBuffer() else { inflight.signal(); return }
      cb.addCompletedHandler(signalInflight)
      let scale = context.scale
      let tex = update.drawable.texture           // размер берём у drawable: layer.drawableSize пишет main thread
      let uniforms = Uniforms(viewport: SIMD2(Float(tex.width) / scale, Float(tex.height) / scale), scale: scale)
      Signposts.interval(.encode) {
        renderer.encode(frame, uniforms: uniforms, into: cb, target: tex, clear: source.clearColor)
      }
      #if !targetEnvironment(simulator)
      if measuresPresentation {
        let box = statsBox, interval = frameInterval
        update.drawable.addPresentedHandler { d in
          box.lock.withLock { $0.framePresented(at: d.presentedTime, target: presentation, interval: interval) }
        }
      }
      #endif
      cb.present(update.drawable)
      cb.commit()
      let t1 = CACurrentMediaTime()
      statsBox.lock.withLock { $0.record(.encode, seconds: t1 - t0); $0.frameCompleted(at: t1) }
    }
    unshown = !submitted
    if !submitted {   // фон настал после nextFrame: кадр не отдан, покажем на возврате
      inflight.signal()
      pause(link)
    }
  }
}

/// Тред с runloop для CAMetalDisplayLink. Владеет runLoop/cfLoop: пишет их до ready.signal(),
/// читатели идут через waitForRunLoop(). ponytail: без THREAD_TIME_CONSTRAINT_POLICY,
/// добавить через thread_policy_set, если QoS userInteractive окажется недостаточно.
final class RenderThread: Thread, @unchecked Sendable {
  private var runLoop: RunLoop?
  private let ready = DispatchSemaphore(value: 0)
  private let done = DispatchSemaphore(value: 0)
  private var cfLoop: CFRunLoop?

  override init() {
    super.init()
    name = "blink.render"
    qualityOfService = .userInteractive
  }

  override func main() {
    runLoop = RunLoop.current
    cfLoop = CFRunLoopGetCurrent()
    runLoop!.add(NSMachPort(), forMode: .default)   // иначе CFRunLoopRun сразу выходит
    ready.signal()
    // Крутим порциями: потерянный CFRunLoopStop (пришёл до входа в runloop) стоит одну секунду,
    // а не вечную парковку на порту.
    while !isCancelled { CFRunLoopRunInMode(.defaultMode, 1, false) }
    done.signal()
  }

  func waitForRunLoop() -> RunLoop {
    ready.wait(); ready.signal()
    return runLoop!
  }

  /// Любой поток: выполнить block на этом треде после текущего колбэка (будильник FrameLoop, решение 4 плана 23).
  func perform(_ block: @escaping @Sendable () -> Void) {
    _ = waitForRunLoop()   // happens-before для cfLoop
    CFRunLoopPerformBlock(cfLoop, CFRunLoopMode.defaultMode.rawValue, block)
    CFRunLoopWakeUp(cfLoop)
  }

  /// join == true: возвращается только после выхода треда из main(), ни один колбэк display link
  /// больше не выполняется. join == false — для вызывающих, которые сами могут быть на render thread.
  func cancelAndStop(join: Bool) {
    _ = waitForRunLoop()   // happens-before для cfLoop
    cancel()
    CFRunLoopStop(cfLoop!)
    if join { done.wait(); done.signal() }   // re-signal: повторный join проходит сразу
  }
}
#endif
