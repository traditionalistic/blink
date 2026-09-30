#if canImport(UIKit)
import QuartzCore
import Metal
import Synchronization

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

  /// Процесс-уникальный счётчик FrameLoop (пункт 1 фикс-волны): не ObjectIdentifier — адрес освобождённого
  /// FrameLoop переиспользуется, и SnapshotSource обманулся бы, приняв новый loop за старый.
  private static let loopIDs = Atomic<UInt64>(0)
  private let loopID = FrameLoop.loopIDs.add(1, ordering: .relaxed).newValue

  /// Считать ли поздние кадры (`FrameStats.lateCount`, решение 1 плана 23): presented-обработчик drawable'а —
  /// блок с контекстом на каждый кадр, поэтому только по флагу (оверлей, бенч). Пишет кто угодно, читает render thread.
  /// На симуляторе не действует: в его SDK у `MTLDrawable` нет `addPresentedHandler`, `lateCount` там всегда 0.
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
  /// render thread сам это свойство не читает.
  public func setContentsScale(_ s: CGFloat) { scaleBits.store(Float(s).bitPattern, ordering: .relaxed) }

  public func start() {
    guard link == nil else { return }   // повторный start() оставил бы висеть второй display link
    thread.start()
    let runLoop = thread.waitForRunLoop()
    let link = CAMetalDisplayLink(metalLayer: layer)
    link.delegate = self
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    link.add(to: runLoop, forMode: .default)
    self.link = link
  }

  public func stop() { teardown(join: true) }

  /// deinit может выполняться на render thread (weak delegate → strong temporary на время колбэка):
  /// join там = self-deadlock.
  deinit { teardown(join: false) }

  private func teardown(join: Bool) {
    guard let link else { return }              // не стартовали или уже остановлены
    link.remove(from: thread.waitForRunLoop(), forMode: .default)
    self.link = nil
    thread.cancelAndStop(join: join)
  }

  public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    statsBox.lock.withLock { $0.callbackCount += 1 }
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
    guard source.nextFrame(into: &frame, context: context) else { return }
    inflight.wait()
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
