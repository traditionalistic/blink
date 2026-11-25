import Synchronization

/// Мост UIActor → render thread. Два замка: `latest` — передача snapshot'а (publish кладёт, nextFrame забирает
/// копию, retain буферов), `render` — скретч render-стороны (DisplayList и номер уже отрисованного кадра).
/// Раздельно, потому что сборка кадра под `latest` держала бы UIActor на publish.
/// Тот же generation без свежего декода → кадр пропускается (спек §3); но кадр также пересобирается, если
/// `ImageStore.drain()` забрал что-то из inbox (готовое или неудачное) — декод, пришедший на статичной сцене
/// (Scene.commit публикует новую generation только когда дерево грязное), обязан попасть на экран и без
/// изменений дерева. Пересборка от того же retained snapshot безопасна: `build` чистая функция.
/// Кадр также пересобирается, когда сменилась версия ScrollOffsets: main сдвинул скролл, а UIActor ещё не
/// пересобрал snapshot (решение 2). И когда сменился `FrameContext.loop`: новый FrameLoop (re-attach) не разделяет
/// "уже нарисовано" со старым — без этого статичная сцена, к которой вернулись, не рисовала бы ничего до входа (п. 1).
/// Обратная сторона того же `loop`-чека: если на один источник смотрят два FrameLoop одновременно (см. precondition
/// выше — само по себе уже нарушение), их id чередуются в `r.loop` на каждый вызов `nextFrame`, и каждый кадр
/// пересобирается заново у обоих, даже когда снимок и скроллы не менялись — пиксели корректны, но батарея тратится
/// вхолостую на статичной сцене. Держать на источник не больше одного активного FrameLoop.
/// Ещё кадр пересобирается, когда время показа строящегося кадра (`context.presentationTime`) дошло до смены кадра
/// анимированной картинки, видимой в прошлом DisplayList (`nextImageFrame`, решение 3 плана 17): GIF тикает без UIActor;
/// нет таких в кадре — тишина, как раньше. И когда у видео, видимого в прошлом DisplayList (`videos`, решение 4), есть
/// новый кадр к времени показа: играющее видео перестраивает кадр по своей частоте, на паузе — нет.
/// `nextFrame` зовёт render thread; его собственный стейт под `render`, но он же ведёт ресурсы `Renderer`
/// (`ImageStore.states`, `entries` атласа в `DisplayListBuilder.build`) — несинхронизированные словари. Отсюда
/// предусловие: ресурсы одного `Renderer` ведёт не больше одного `FrameSource` одновременно, и его `nextFrame`
/// не зовут параллельно с чужого треда. Порядок замков: `render` → `scrollOffsets`, `render` → `VideoRegistry.state`
/// (VideoStore опрашивает реестр в `hasNewFrame` и сборке кадра) и `hit` → `scrollOffsets`, обратного нет: реестр под
/// своим замком чужих не берёт. `latest` и `frameHook` берутся по одному (после `latest`, до `render`) и отпускаются
/// сразу; сам хук зовётся вне всех замков. Замок счётчиков FrameLoop (`FrameContext.stats`) — тоже один, до `latest`.
/// Будильник FrameLoop'а (`wake`, решение 4 плана 23) — так же: берётся один и зовётся вне замков.
public final class SnapshotSource: FrameSource, Sendable {
  private struct Render {
    var list = DisplayList(); var last: UInt64 = 0
    var scrollVersion: UInt64 = 0
    var deltas = ContiguousArray<SIMD2<Float>>()
    /// Последний FrameLoop, отрисовавший этот snapshot (пункт 1 фикс-волны). Новый loop (re-attach — новый
    /// FrameLoop с пустым состоянием на месте старого) обязан перерисовать кадр, даже без изменений generation
    /// или версии скроллов, иначе на экране остаётся drawable чужого FrameLoop, а этот выглядит уже нарисованным.
    var loop: UInt64 = 0
  }

  private let latest = Mutex(FrameSnapshot())
  private let render = Mutex(Render())
  public let clearColor: RGBA
  /// Смещения скроллов, которые пишет main (решение 2).
  public let scrollOffsets: ScrollOffsets
  /// Анимации (решение 6 плана 6): пока сцена анимирует, render thread на каждом nextFrame зовёт onFrame со временем
  /// показа следующего кадра, и UIActor пересобирает snapshot под него. Флаг — Atomic: читается каждый vsync без замка.
  private let animating = Atomic<Bool>(false)
  /// Хук — полем структуры, а не значением `Mutex` напрямую: иначе каждое чтение оборачивало бы его в thunk'и
  /// (задача 11a, см. `MirrorObserver` в Scene.swift).
  private struct FrameHook { var call: (@Sendable (Double) -> Bool)? }
  private let frameHook = Mutex(FrameHook())
  /// Будильник FrameLoop'а (решение 4 плана 23): publish и включение анимаций; тот же — у `scrollOffsets`.
  private struct Wake { var call: (@Sendable () -> Void)? }
  private let wake = Mutex(Wake())
  /// Решение 1 плана 23 (биты Double): `committed` — время кадра последнего commit'а сцены, тихого или с публикацией
  /// (пишет UIActor); `ordered` — под какое время хук заказал кадр на прошлом `nextFrame`, 0 — не заказывал (только
  /// render thread). Заказ под t, а к следующему колбэку `committed < t` — пропуск.
  private let committed = Atomic<UInt64>(0)
  private let ordered = Atomic<UInt64>(0)
  /// Скретч и память hit-test'ов main'а (hitTest, isCovered; решение M5 финальной волны плана 14, решения 3 и 5
  /// финальной волны плана 16): ёмкости держатся между касаниями. Под ним — только `scrollOffsets` (как под `render`);
  /// `latest` к этому моменту уже отпущен.
  private let hit = Mutex(HitMemo())

  /// Одно касание UIKit спрашивает host 7–9 раз (hitTest, shouldReceive каждого распознавателя, зависимости, shouldBegin),
  /// почти всегда в точке касания. Память — верхний hit-op и цели по маскам для последнего ключа (generation
  /// snapshot'а, версия ScrollOffsets, точка): это весь вход чистого `HitTester.target`, так что ответ из памяти равен
  /// пересчёту. generation уникален на каждый publish (его ставит только `Scene.commit`, растёт монотонно — на этом
  /// же стоит пропуск кадров render thread'а), версия растёт на каждой записи смещений. Новое касание в другой точке,
  /// новый snapshot или сдвиг скролла — ключ другой, память пересчитывается. Snapshot память не держит — только
  /// индексы и записи целей (копия держала бы буферы, и следующий commit UIActor'а копировал бы их при записи).
  private struct HitMemo {
    var deltas = ContiguousArray<SIMD2<Float>>()
    var scratch = HitTester.Scratch()
    var generation: UInt64 = 0, version: UInt64 = 0
    var point = SIMD2<Float>(repeating: .nan)          // NaN ни с чем не равен: до первого запроса памяти нет
    var top: Int?
    var targets = ContiguousArray<(mask: GestureMask, target: FrameSnapshot.HitTarget?)>()

    /// Верхний hit-op в p по s и нынешним смещениям — из памяти, если ключ тот же.
    mutating func topmost(_ s: FrameSnapshot, _ offsets: ScrollOffsets, _ p: SIMD2<Float>) -> Int? {
      let v = offsets.deltas(for: s.scrolls, into: &deltas)
      if s.generation == generation, v == version, p == point { return top }
      generation = s.generation; version = v; point = p
      targets.removeAll(keepingCapacity: true)
      top = HitTester.topmost(s, deltas: deltas, at: p, scratch: &scratch)
      return top
    }

    mutating func target(_ s: FrameSnapshot, _ offsets: ScrollOffsets, _ p: SIMD2<Float>,
                         _ mask: GestureMask) -> FrameSnapshot.HitTarget? {
      guard let top = topmost(s, offsets, p) else { return nil }
      var i = 0
      while i < targets.count {
        if targets[i].mask == mask { return targets[i].target }
        i += 1
      }
      let t = HitTester.target(s, top: top, mask: mask)
      targets.append((mask, t))
      return t
    }
  }

  public init(clearColor: RGBA = .black, scrollOffsets: ScrollOffsets = ScrollOffsets()) {
    self.clearColor = clearColor
    self.scrollOffsets = scrollOffsets
  }

  /// Публикует только `Scene.commit()`: generation обязан расти монотонно, иначе render thread либо пропустит
  /// кадр, либо нарисует snapshot, которого в дереве не было.
  func publish(_ s: FrameSnapshot) {
    latest.withLock { $0 = s }
    wakeLoop()
  }

  public func onWake(_ f: @escaping @Sendable () -> Void) {
    wake.withLock { $0.call = f }
    scrollOffsets.onChange(f)
  }

  private func wakeLoop() { wake.withLock { $0 }.call?() }

  /// Кого звать на vsync, пока setAnimating(true): Scene ставит себя в init. Зовётся только с известным временем
  /// (`FrameContext.nextFrameTime > 0`; 0 — headless). Возвращает, заказан ли кадр: false (сцене до этого времени
  /// нечего менять) пропуском на следующем колбэке не считается. Пока сцена не подключена к FrameLoop, vsync'ов нет:
  /// presentation замирает и догоняет одним шагом при re-attach или на любом commit'е по часам. internal: слот один, и
  /// чужой подписчик молча отключил бы анимации сцены.
  func onFrame(_ f: (@Sendable (Double) -> Bool)?) { frameHook.withLock { $0.call = f } }

  /// UIActor (Scene.commit): идут ли анимации. Releasing: всё, что сцена опубликовала до этого (срок пробуждения
  /// vsync'а), видно render thread'у, прочитавшему флаг в nextFrame (acquiring). Включение будит цикл (решение 4
  /// плана 23): уснувший не звал бы хук кадра.
  func setAnimating(_ on: Bool) {
    if !animating.exchange(on, ordering: .releasing) && on { wakeLoop() }
  }

  /// Просит ли сцена кадры (тесты).
  var isAnimating: Bool { animating.load(ordering: .relaxed) }

  /// UIActor (конец `Scene.commit`): commit под время кадра t закончен.
  func markCommitted(_ t: Double) { committed.store(t.bitPattern, ordering: .releasing) }

  /// Время кадра последнего commit'а сцены.
  var committedFrameTime: Double { Double(bitPattern: committed.load(ordering: .acquiring)) }

  /// Render thread (решение 4 плана 23): анимаций нет, в прошлом DisplayList нет видео и тикающих картинок (GIF,
  /// затухание) — остальное (publish, анимации, скроллы) будит цикл само.
  /// ponytail: видимое видео держит цикл бодрым и на паузе плеера (апгрейд — KVO `timeControlStatus`), активная
  /// `TimelineView` с `minimumInterval` — колбэками на каждом vsync (апгрейд — адаптивная частота display link'а).
  public var isIdle: Bool {
    !animating.load(ordering: .acquiring)
      && render.withLock { $0.list.videos.isEmpty && $0.list.nextImageFrame == .infinity }
  }

  public func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool {
    // Пропуск — до нового заказа: судим, успел ли commit к этому колбэку, а не к концу вызова хука.
    let asked = Double(bitPattern: ordered.load(ordering: .relaxed))
    if asked > 0, committedFrameTime < asked { context.stats?.lock.withLock { $0.missedCount += 1 } }
    // Сначала snapshot, потом хук: commit, который хук заводит, считает кадр под время следующего vsync'а. Успей он
    // опубликовать до чтения latest, этот кадр показал бы содержимое на кадр раньше срока, а следующий — то же ещё раз.
    let s = latest.withLock { $0 }
    var order = 0.0
    if context.nextFrameTime > 0, animating.load(ordering: .acquiring), let f = frameHook.withLock({ $0 }).call,
       f(context.nextFrameTime) {
      order = context.nextFrameTime
    }
    ordered.store(order.bitPattern, ordering: .relaxed)
    return render.withLock { r in
      let drained = context.images?.drain() ?? false
      let version = scrollOffsets.deltas(for: s.scrolls, into: &r.deltas)
      guard s.generation != r.last || drained || version != r.scrollVersion || context.loop != r.loop
              || context.presentationTime >= r.list.nextImageFrame
              || !r.list.videos.isEmpty && context.images?.videos.hasNewFrame(r.list.videos, at: context.presentationTime) == true
      else { return false }
      r.last = s.generation
      r.scrollVersion = version
      r.loop = context.loop
      context.images?.beginFrame()      // номер кадра, возврат слотов, вытеснение — только когда кадр строится
      DisplayListBuilder.build(s, scale: context.scale, glyphs: context.glyphs, images: context.images,
                               time: context.presentationTime, scrollDeltas: r.deltas, into: &r.list)
      BatchBuilder.build(r.list, into: &frame)
      return true
    }
  }

  /// Main thread (host view): id цели жеста в точке p по последнему snapshot'у и текущим смещениям скроллов.
  public func hitTest(_ p: SIMD2<Float>, mask: GestureMask) -> UInt32? { hitTarget(p, mask: mask)?.id }

  /// Main: запись цели жеста в p — с осью drag и выдержкой long press (решение 4 плана 16).
  public func hitTarget(_ p: SIMD2<Float>, mask: GestureMask) -> FrameSnapshot.HitTarget? {
    let s = latest.withLock { $0 }
    return hit.withLock { $0.target(s, scrollOffsets, p, mask) }
  }

  /// Main (решение 2 плана 18, I1 ревью задачи 1): цель тапа id в последнем snapshot'е — живая, в кадре и не под
  /// `.allowsHitTesting(false)` (такие hit-op'ов не дают). Адресная активация VoiceOver сверяется с ним: зеркало
  /// accessibility отстаёт до `AccessibilityTuning.rebuildInterval`.
  public func hasTapTarget(_ id: UInt32) -> Bool {
    hasTarget(id, mask: .tap)
  }

  func hasTarget(_ id: UInt32, mask: GestureMask) -> Bool {
    let s = latest.withLock { $0 }
    return s.hits.contains { $0.id == id && $0.mask.contains(mask) }
  }

  func contextMenuTarget(at point: SIMD2<Float>) -> (id: UInt32, bounds: Rect)? {
    let s = latest.withLock { $0 }
    return hit.withLock { h in
      guard let t = h.target(s, scrollOffsets, point, .contextMenu),
            let bounds = HitTester.bounds(s, deltas: h.deltas, of: t.id, scratch: &h.scratch),
            !bounds.isEmpty else { return nil }
      return (t.id, bounds)
    }
  }

  /// Main (решение 4 плана 16, поправка I1 ревью задачи 3): drag-цель в p лежит внутри скролла `scroll` — её поддерево
  /// между его pushScroll и popScroll. Цель, объемлющая скролл (шторка с ScrollView), — нет: прокрутка её не ждёт.
  public func dragTarget(_ p: SIMD2<Float>, inside scroll: UInt32) -> Bool {
    let s = latest.withLock { $0 }
    guard let k = s.scrolls.firstIndex(where: { $0.id == scroll }),
          let push = s.ops.firstIndex(where: { $0.kind == .pushScroll && $0.paint == Int32(k) }),
          let pop = s.ops[push...].firstIndex(where: { $0.kind == .popScroll && $0.paint == Int32(k) }),
          let t = hit.withLock({ $0.target(s, scrollOffsets, p, .drag) }) else { return false }
    return Int32(push) < t.end && t.end <= Int32(pop)
  }

  /// Main (host hitTest, решение 8 плана 14): нарисовано ли hit-testable над UIScrollView скролла `scroll` (после его
  /// popScroll) или над островом `island` (op'ы с индексом ≥ его order) в точке p — тогда касание host'у. nil — такого
  /// id в последнем snapshot'е нет: UIKit нашёл отставшее зеркало того, что UIActor уже убрал, — касание тоже host'у
  /// (аудит concurrency финальной волны плана 14).
  public func isCovered(scroll: UInt32?, island: UInt32?, at p: SIMD2<Float>) -> Bool? {
    let s = latest.withLock { $0 }
    let below: Int                                     // op'ы с индексом больше — нарисованы над зеркалом
    if let island {
      guard let item = s.islands.first(where: { $0.id == island }) else { return nil }
      below = Int(item.order) - 1
    } else {
      guard let scroll, let k = s.scrolls.firstIndex(where: { $0.id == scroll }),
            let pop = s.ops.firstIndex(where: { $0.kind == .popScroll && $0.paint == Int32(k) }) else { return nil }
      below = pop
    }
    guard let top = hit.withLock({ $0.topmost(s, scrollOffsets, p) }) else { return false }
    return top > below
  }

  /// Скроллы последнего snapshot'а (main: зеркало UIScrollView).
  public var scrolls: ContiguousArray<FrameSnapshot.ScrollInfo> { latest.withLock { $0.scrolls } }

  /// Последний опубликованный snapshot (main: зеркало островов и accessibility, решения 5–7 плана 7). Копия — retain буферов.
  public var snapshot: FrameSnapshot { latest.withLock { $0 } }
}
