import QuartzCore
import Synchronization

/// Наблюдатель зеркала — полем структуры, а не значением `Mutex` напрямую (задача 11a): `Mutex<(() -> Void)?>`
/// на каждом `withLock { $0 }` переабстрагирует замыкание в обобщённое хранилище и обратно и пишет его назад в двух
/// новых thunk'ах — вызов уходил на +2 кадра стека за каждое прошлое чтение, и минуты прокрутки переполняли стек.
/// Поле структуры хранится в своей конкретной абстракции: структура проходит через `inout` как есть. Читать — целиком,
/// `withLock { $0 }.call`: замыкание, возвращённое из `withLock` само (`{ $0.call }`), идёт через обобщённый
/// результат и в Release аллоцирует thunk на каждое чтение.
private struct MirrorObserver { var call: (@Sendable () -> Void)? }

/// UIKit events use one ordered queue so handlers see changes from earlier events.
enum SceneEvent: Sendable {
  case gesture(GestureEvent)
  case edit(TextEdit)
  case focus(TextFocusEvent)
  case submit(TextSubmission)
  case contextMenu(ContextMenuEvent)
  case scenePhase(ScenePhase)
  case keyboardShortcut(KeyboardShortcutRegistration)
}

private struct SceneInbox {
  var events: [SceneEvent?] = []
  var head = 0
  var draining = false

  mutating func pop() -> SceneEvent? {
    guard head < events.count else { draining = false; return nil }
    let event = events[head]
    events[head] = nil
    head += 1
    if head == events.count {
      events.removeAll(keepingCapacity: true)
      head = 0
    } else if head >= 64, head >= events.count / 2 {
      // Тапы и правки не сдвигают хвост по одному. Длинный drain освобождает пройденный префикс пачками.
      events.removeFirst(head)
      head = 0
    }
    return event
  }
}

/// Владелец дерева на UIActor. commit() — кадр UI-стадий: tick анимаций → build dirty-элементов → layout грязного →
/// snapshot → publish в SnapshotSource. Ничего не изменилось → commit() ничего не делает, и render thread не рисует.
/// Пока анимации идут, commit'ы просит и render thread — на каждом vsync'е, под время показа следующего кадра.
@UIActor public final class Scene: Invalidating {
  public var tree: RenderTree
  public let root: Int32
  public var viewport: SIMD2<Float> {
    didSet {
      guard viewport != oldValue else { return }
      // Смена viewport приходит хопом с main thread (см. демо) и внутрь синхронного commit'а попасть не может.
      // Если попала — tree сейчас выменяно в Reconciler и пустое, markNeedsLayout(root) ушёл бы за границы.
      precondition(!committing, "viewport меняют во время реконсиляции: дерево выменяно в Reconciler")
      tree.markNeedsLayout(root)
      schedule()   // иначе статичная сцена (List) держит старый layout после resize/rotation до прихода ввода (п. 2)
    }
  }
  public nonisolated let source: SnapshotSource

  /// Element-дерево декларативного слоя (пусто до setContent). Императивный доступ к tree остаётся.
  public internal(set) var elements = ElementStore()
  public internal(set) var rootElement: Int32 = ElementStore.none
  /// Внутри прохода реконсиляции: elements/tree выменяны в Reconciler, трогать их нельзя. Чтение internal — для
  /// preconditions API прокрутки в других файлах (решение Task 4 финальной волны плана 13).
  private(set) var committing = false
  /// Запланированный commit (nil — не запланирован); держит self до своего хода. internal: тесты его ждут.
  var commitTask: Task<Void, Never>?
  /// Боксы, чей элемент надо пересобрать, но invalidate пришёл во время body (применяется после прохода).
  private var pending: ContiguousArray<StateBox> = []
  /// Токены @Observable, чей переход пришёл с чужого потока: ещё одна пересборка после ближайшего commit'а — он мог
  /// прочесть значение до того, как пишущий поток его сохранил (willSet раньше записи).
  private var rechecks: ContiguousArray<StateBox> = []
  /// Неприменённые транзакции по элементам: animation и completion-group (в том числе при animation nil).
  /// Забираются проходом, который пересобирает элемент; отсечка цикла не завершает их completion раньше UI.
  private var transactions: [Int32: (animation: Animation?, group: UInt32)] = [:]
  /// Completion транзакций, чьи изменения получила сцена (задача 8 плана 21): отпускаются в commit'е, когда записей их
  /// группы в дереве не осталось.
  private var completions: ContiguousArray<AnimationCompletion> = []
  /// Сколько commit'ов подряд запланировано из pending: body, пишущая своё состояние без условия, даёт
  /// бесконечную пересборку. Сбрасывается любой инвалидацией извне прохода.
  private var pendingStreak = 0
  /// Корневая реконсиляция последним значением setContent со сменившимся окружением (решение 1 плана 10).
  /// ponytail: контекст замыкания выделяется на каждый setContent (declarative 2k: 83 → 84 аллокации на пересборку), и
  /// последнее значение корня живёт до следующего setContent. Апгрейд, если одно из двух станет заметно: заводить
  /// замыкание, только когда сменился тип корня, / держать значение в ViewBox корня.
  private var reroot: ((inout Reconciler) -> Void)?

  // ponytail: два snapshot'а по очереди — Mutex в source всегда держит другой, запись идёт в уникальный буфер
  // без COW. Если render thread ещё держит свою копию (nextFrame дольше кадра UIActor), будет одна COW-копия, не гонка.
  private var front = FrameSnapshot()
  private var back = FrameSnapshot()
  private var generation: UInt64 = 0
  private var publishedPaint: UInt64 = .max   // paintGeneration дерева на момент последнего commit
  private nonisolated let statsLock = Mutex(FrameStats())

  /// Версия ScrollOffsets, уже перенесённая в дерево.
  private var syncedScrollVersion: UInt64 = 0
  /// Реестр доводки скроллов по id (решение 2 плана 19): UIActor пишет при смене поведения и точек `.viewAligned`, main
  /// читает в scrollViewWillEndDragging. Записи нет — обычная инерция или пейджинг (он — флаг зеркала).
  nonisolated let scrollTargets = Mutex<[UInt32: ScrollTargetEntry]>([:])
  /// Точки `.viewAligned`, уже записанные в реестр, по id скролла: после layout — сверка с рамками детей.
  private var alignedStops: [UInt32: ContiguousArray<Double>] = [:]
  /// `.viewAligned` включили — точки сверяются и без нового layout.
  private var alignedStale = false
  private var stopsScratch = ContiguousArray<Double>()
  /// Геометрия скроллов, о которой уже сообщили наблюдателю зеркала (решение 9 плана 5, решение 6 плана 7).
  private var notifiedScrolls = ContiguousArray<FrameSnapshot.ScrollInfo>()
  private nonisolated let mirrorObserver = Mutex(MirrorObserver())
  /// Острова сцены (решение 7 плана 7): реконсиляция пишет, host на main читает.
  public nonisolated let islands = IslandRegistry()
  /// Логические владельцы нативных полей. Реестр остаётся на UIActor, пока Reconciler выменивает ElementStore.
  var textFields: [UInt32: TextFieldBox] = [:]
  /// Отложенные действия (onAppear/onDisappear, действия наблюдателей скролла) и реестры наблюдателей и refresh
  /// (решения 1, 5 плана 13): commit разбирает очередь после публикации, вне реконсиляции.
  let hooks = SceneHooks()
  /// Острова кадра и версия реестра, о которых уже сообщили наблюдателю зеркала.
  private var notifiedIslands = ContiguousArray<FrameSnapshot.IslandItem>()
  private var notifiedIslandsVersion: UInt64 = 0
  /// Accessibility нужна (решение 3 плана 7): host включает на первом запросе дерева accessibility. Выключена — snapshot
  /// её не собирает, и сцена без ассистивных технологий не платит ничего. ponytail: не выключается.
  private nonisolated let accessibilityWanted = Atomic<Bool>(false)
  /// С accessibility ли собран опубликованный snapshot.
  private var publishedAccessibility = false
  /// Недоставленные события жестов и правки полей (решение 8 плана 6, план 25): main дописывает, UIActor разбирает по
  /// одному. dragChanged той же цели, что последнее событие в очереди, заменяет его — между ходами UIActor от пачки
  /// доходит последний, порядок событий сохраняется; правки не коалесцируются. Разборщик один: задача заводится, только
  /// когда предыдущий уже закончил.
  private nonisolated let inbox = Mutex(SceneInbox())
  /// main уже завёл Task с commit'ом по сдвигу скролла, и тот ещё не начался.
  private nonisolated let scrollCommitPending = Atomic<Bool>(false)

  /// Часы анимаций в секундах на шкале CACurrentMediaTime — той же, что у CAMetalDisplayLink (решение 6 плана 6).
  /// Тесты подставляют свои.
  public var clock: @UIActor () -> Double = { CACurrentMediaTime() }
  /// Время показа кадра, под который vsync попросил этот commit; nil — commit не от vsync, время — clock().
  private var frameTime: Double?
  /// Время последнего tick'а. Время анимаций не идёт назад: presentation в дереве посчитан на lastTick, и tick или старт
  /// раньше него откатил бы кадр (commit по clock() после vsync-кадра, чьё время впереди часов).
  private var lastTick = -Double.infinity
  /// Клавиатура (решение 6 плана 10): откуда и куда едет нижняя вставка, когда начала и за сколько.
  private var keyboard = (from: Float(0), to: Float(0), start: 0.0, duration: 0.0)
  /// Нижняя вставка, в которую корень не заходит (клавиатура), — значение на время последнего commit'а.
  public private(set) var keyboardInset: Float = 0
  /// Safe area host'а (решение 1 плана 14): физические вставки (leading — левый край). Корень раскладывается без них.
  public private(set) var safeArea = Insets.zero
  /// Скретч отступов скроллов для settleSafeArea (без аллокаций после прогрева).
  private var safeAreaMargins = ContiguousArray<SIMD2<Float>>()
  /// Потребитель vsync'ов (решение 3 плана 23) и то, что render thread ему передаёт, — под одним замком.
  private struct VsyncWake {
    /// Время последнего vsync'а, заказавшего кадр: коалесцированные только переписывают его.
    var time = 0.0
    /// Когда vsync, разбудивший потребителя, позвали на render thread (CACurrentMediaTime): отсюда хоп `.hop`.
    var hopStart = 0.0
    /// Разбудили, а потребитель время ещё не забрал.
    var woken = false
    /// Потребитель спит здесь (true при пробуждении — он спал); nil — работает, ещё не запущен или вышел.
    var parked: UnsafeContinuation<Bool, Never>?
    /// Задача потребителя; nil — ещё не запущена (запускает первый vsync).
    var consumer: Task<Void, Never>?
  }
  private nonisolated let wake = Mutex(VsyncWake())
  /// Когда vsync будит UIActor (биты Double; пишет конец commit'а): −∞ — анимации, клавиатура или TimelineView без
  /// minimumInterval, commit на каждом vsync'е; t — только TimelineView с minimumInterval, будить с t (допуск 1 мс
  /// заложен); 0 — кадров сцена не просит (render thread хук не зовёт).
  private nonisolated let wakeDue = Atomic<UInt64>(0)

  /// Снимок статистики (про COW при чтении см. FrameLoop.stats).
  public nonisolated var stats: FrameStats { statsLock.withLock { $0 } }

  public nonisolated init(viewport: SIMD2<Float>, clearColor: RGBA = .black, root kind: NodeKind = .zstack) {
    source = SnapshotSource(clearColor: clearColor)
    var t = RenderTree()
    let r = t.makeNode(kind)
    tree = t
    root = r
    self.viewport = viewport   // после tree/root: didSet в init не зовётся, но порядок держим честным
    // Слабая ссылка: хук зовёт render thread, и временная сильная ссылка из `self?.vsync` может оказаться последней —
    // тогда сцена освобождается на blink.render (как и на main через слабые пути BlinkHostView). Deinit трогает только
    // замок `wake`, так что это безопасно; `isolated deinit`, который пригнал бы освобождение на UIActor, требует
    // iOS 18.4.
    source.onFrame { [weak self] t in self?.vsync(t) ?? false }
  }

  /// Неизолированный: будит спящего потребителя vsync'ов — он увидит пустую слабую ссылку и выйдет, а не висит
  /// приостановленным навсегда. Задача планового commit'а захватывает self сильно, поэтому пока commitTask != nil,
  /// сцена жива; к моменту deinit тело задачи уже отработало и обнулило commitTask — отменять нечего. `isolated deinit`
  /// (чтобы всё же дотянуться до commitTask) требует macOS 15.4/iOS 18.4, а пакет собирается с macOS 15.0/iOS 18.0.
  /// Кому нужно снять плановый commit досрочно — commitTask?.cancel(): задача проверяет Task.isCancelled перед
  /// commit().
  deinit { wake.withLock { $0.parked.take() }?.resume(returning: true) }

  /// Корневая view. Тот же тип → обновление значения (rebuild), другой → замена. Планирует commit.
  /// Реконсиляция идёт здесь, а не в commit'е (он увидит уже чистое дерево), поэтому и стадию .build
  /// записываем здесь: иначе полная пересборка не попадала бы в статистику вообще, и оверлей показывал бы 0.
  public func setContent<V: View>(_ v: V) {
    pendingStreak = 0
    claimCompletion()
    let root = root
    reroot = { $0.setRoot(v, under: root, environmentChanged: true) }
    measure(.build) { withReconciler(time: animationStartTime(), animation: Transaction.animation) { $0.setRoot(v, under: root) } }
    schedule()
  }

  /// Окружение корня (решение 1 плана 10): значения по умолчанию для всего дерева.
  public var environment: EnvironmentValues {
    precondition(!committing, "окружение читают во время реконсиляции: store выменян в Reconciler")
    return elements.environments[0]
  }

  /// Меняет окружение корня. Изменилось — дерево пересобирается целиком без Equatable-пропусков (@Environment перепривязываются,
  /// листья переставляются с новыми props) и планируется commit; не изменилось — ничего. До setContent — просто
  /// запоминается: первая сборка возьмёт его. BlinkHostView синхронизирует traits и настройки доступности UIKit.
  /// Локальные значения для поддерева задаёт `.environment(…)`.
  public func updateEnvironment(_ body: (inout EnvironmentValues) -> Void) {
    precondition(!committing, "окружение меняют во время реконсиляции: store выменян в Reconciler")
    var e = elements.environments[0]
    body(&e)
    guard e != elements.environments[0] else { return }
    elements.environments[0] = e
    tree.setRightToLeft(root, e.layoutDirection == .rightToLeft)   // корень создан не match'ем
    pendingStreak = 0
    if let reroot { measure(.build) { withReconciler(time: animationStartTime(), animation: nil, reroot) } }
    schedule()
  }

  /// От StateBox: его элемент пересобрать на следующем commit. Несколько мутаций за ход актора → один commit.
  /// Запись во время body → pending, применяется после прохода (ещё один commit, не цикл внутри этого) — без
  /// транзакции: такой элемент пересобирается без анимации, даже если body шла внутри withAnimation.
  public func invalidate(_ box: StateBox) {
    guard box.element != ElementStore.none else { return }   // бокс пережил свой элемент: метить нечего
    claimCompletion()
    if committing { pending.append(box); return }
    pendingStreak = 0
    elements.markNeedsBuild(box.element)
    recordTransaction(for: box.element)
    schedule()
  }

  /// Переход токена с чужого потока (ElementBox.onObservableChange): ещё раз пересобрать после ближайшего commit'а.
  func recheck(_ box: StateBox) { rechecks.append(box) }

  private func recheckNow() {
    for b in rechecks { b.touch() }
    rechecks.removeAll(keepingCapacity: true)
  }

  /// Ручная пометка элемента (императивный доступ к элементам, тесты). Внутри прохода запрещена:
  /// слоты в нём переезжают, и индекс, взятый до прохода, укажет не туда.
  public func invalidate(element: Int32) {
    precondition(!committing, "invalidate(element:) во время реконсиляции: слот мог переехать")
    pendingStreak = 0
    claimCompletion()
    elements.markNeedsBuild(element)
    recordTransaction(for: element)
    schedule()
  }

  /// Запоминаем транзакцию владельца до пересборки; обычные записи его State сохраняют ранее заданную анимацию.
  private func recordTransaction(for element: Int32) {
    if Transaction.animation != nil || Transaction.completion != nil {
      transactions[element] = (Transaction.animation, Transaction.completion?.group ?? 0)
    }
  }

  /// Сцена ведёт completion текущей транзакции (задача 8 плана 21): её изменения придут ближайшим commit'ом.
  private func claimCompletion() {
    guard let c = Transaction.completion, !completions.contains(where: { $0 === c }) else { return }
    c.scenes += 1
    c.claimed = true
    completions.append(c)
  }

  /// После tick'а, реконсиляции и FLIP commit'а (задача 8 плана 21): completion, у группы которого в дереве не осталось
  /// незаконченных записей, сцена отпускает; последняя отпустившая ставит действие в очередь hooks — оно идёт после
  /// публикации. Без аллокаций, пока действие не поставлено.
  private func settleCompletions(at now: Double) {
    var i = 0
    while i < completions.count {
      let c = completions[i]
      // ponytail: pending-группу ищем линейно; счётчик по group, если массовые completion станут горячими.
      if transactions.values.contains(where: { $0.group == c.group })
        || tree.animations.isPending(group: c.group, removed: c.removed, at: now) { i += 1; continue }
      completions.remove(at: i)
      c.scenes -= 1
      if c.scenes == 0 { hooks.enqueue(c.action) }
    }
  }

  /// Запланировать commit (прокрутка контроллером, конец refresh — решения 4, 5 плана 13).
  func setNeedsCommit() { schedule() }

  private func schedule() {
    guard commitTask == nil else { return }
    commitTask = Task { @UIActor [self] in
      commitTask = nil
      guard !Task.isCancelled else { return }
      commit()
    }
  }

  /// Забирает elements/tree/transactions в реконсилятор через swap (без COW) и возвращает. time — старт анимаций прохода,
  /// animation — анимация всего прохода (setContent внутри withAnimation).
  private func withReconciler(time: Double, animation: Animation?, deferPending: Bool = false,
                              _ body: (inout Reconciler) -> Void) {
    // Внутри прохода self.elements/tree пустые: вложенный setContent/commit реконсилировал бы пустой store,
    // а его `committing = false` погасил бы флаг внешнего прохода.
    precondition(!committing, "реентерантная реконсиляция: setContent/commit из body")
    var r = Reconciler(owner: self, store: ElementStore(shell: ()))   // оболочка без аллокации: store придёт swap'ом
    swap(&r.store, &elements)
    swap(&r.tree, &tree)
    swap(&r.transactions, &transactions)
    r.rootElement = rootElement
    r.rootNode = root
    r.time = time
    r.animation = animation
    r.islands = islands
    r.hooks = hooks
    committing = true
    body(&r)
    committing = false
    swap(&r.store, &elements)
    swap(&r.tree, &tree)
    swap(&r.transactions, &transactions)
    rootElement = r.rootElement
    if !deferPending { applyPending() }
  }

  /// Записи body меняют значения сразу, но их инвалидация ждёт следующего commit'а. В цикле onChange держим pending
  /// до конца всех проходов, чтобы dirty-root не втянул их в текущую публикацию.
  private func applyPending() {
    if !pending.isEmpty {
      // Бокс мог умереть тем же проходом (его элемент удалён) — слот уже во freeList, метить его нельзя.
      for b in pending where b.element != ElementStore.none { elements.markNeedsBuild(b.element) }
      pending.removeAll(keepingCapacity: true)
      pendingStreak += 1
      assert(pendingStreak < 64, "body пишет своё состояние без условия — бесконечная пересборка")
      schedule()
    }
  }

  /// Смещения скроллов (решение 2): пишет host view с main, читают render thread и commit.
  public nonisolated var scrollOffsets: ScrollOffsets { source.scrollOffsets }

  /// Кого звать, когда устарело то, что main зеркалит UIKit'ом (решение 6 плана 7): геометрия скроллов (появились,
  /// исчезли, переехали, сменили размер контента), острова, а пока accessibility включена — любой новый snapshot.
  /// Зовётся на UIActor из commit; прыжок на main и его коалесцирование — забота наблюдателя.
  public nonisolated func observeMirror(_ f: (@Sendable () -> Void)?) { mirrorObserver.withLock { $0.call = f } }

  public nonisolated var isAccessibilityEnabled: Bool { accessibilityWanted.load(ordering: .relaxed) }

  /// С любого потока (host на main, решение 3 плана 7): собирать accessibility в snapshot. Первый вызов планирует
  /// commit — он пересоберёт snapshot, даже если дерево не менялось.
  public nonisolated func enableAccessibility() {
    guard !accessibilityWanted.exchange(true, ordering: .relaxed) else { return }
    Task { @UIActor [self] in commit() }
  }

  /// Main thread: UIScrollView сдвинулся, ScrollOffsets уже записан. Commit на UIActor пересоберёт culling и окно
  /// List. Пока предыдущий запрос не дошёл до актора, новые Task не заводятся (main зовёт это на каждом кадре скролла).
  /// Пока commit идёт на каждом vsync'е, Task не заводится вовсе (решение 3 плана 23): vsync-commit начинается с
  /// syncScrolls, а смещение, записанное после syncScrolls commit'а, погасившего кадры, добирает он сам
  /// (`publishFrameDemand`).
  public nonisolated func scrollDidChange() {
    // seqCst — пара Деккера с publishFrameDemand.
    guard Double(bitPattern: wakeDue.load(ordering: .sequentiallyConsistent)) != -.infinity,
          !scrollCommitPending.exchange(true, ordering: .acquiringAndReleasing) else { return }
    Task { @UIActor [self] in
      scrollCommitPending.store(false, ordering: .releasing)
      commit()
    }
  }

  /// Render thread (SnapshotSource.onFrame), пока сцена просит кадры: пересобрать snapshot под время показа следующего
  /// кадра. true — кадр заказан; false — до t сцене нечего менять (только TimelineView с minimumInterval, срок не
  /// пришёл): UIActor не будим, и пропуском кадра это не считается. Коалесцируется: пока потребитель не забрал время,
  /// vsync только переписывает его — commit идёт под последнее.
  ///
  /// Будит одного долгоживущего потребителя (решение 3 плана 23), а не заводит Task на кадр: resume continuation'а
  /// ставит уже живую задачу в очередь UIActor. Пробуждения не теряются: `woken` и `parked` меняются только под замком
  /// `wake`. vsync ставит `woken` и забирает `parked`, если потребитель спит; не спит — он работает (или ещё не начал)
  /// и перед парковкой под тем же замком увидит `woken` — и не заснёт. Потребитель сбрасывает `woken` и забирает время
  /// одним взятием замка: vsync до этого коалесцирован, и его время заберётся; после — увидит `woken == false` и
  /// разбудит снова.
  ///
  /// `wakeDue` — relaxed: хук зовут, только прочитав `animating == true` с acquire, а конец commit'а пишет `wakeDue`
  /// до releasing-записи `animating`, так что vsync после включения кадров видит срок, опубликованный вместе с ним, или
  /// новее, и первый кадр анимации не отсекается старым сроком. Смена срока, пока кадры не выключались (TimelineView с
  /// minimumInterval → анимация), доходит без этой пары — по когерентности, в худшем случае на vsync позже.
  @discardableResult
  nonisolated func vsync(_ t: Double) -> Bool {
    guard t >= Double(bitPattern: wakeDue.load(ordering: .relaxed)) else { return false }
    let sleeper = wake.withLock { w -> UnsafeContinuation<Bool, Never>? in
      w.time = t
      guard !w.woken else { return nil }
      w.woken = true
      w.hopStart = CACurrentMediaTime()   // заводящего vsync'а, не последнего: коалесцированный — тот же долгий хоп
      if w.consumer == nil {
        // Цикл потребителя: спать до vsync'а, commit, снова спать. Сцену держит сильно только на время commit'а, между
        // кадрами — слабо: сцена освобождается, её deinit будит спящего, и цикл выходит. Не уснул (vsync пришёл, пока
        // шёл commit: кадр уже опоздал) — продолжение идёт тут же, без новой постановки в очередь, и при commit'ах
        // дольше кадра потребитель держал бы UIActor подряд: жесты, ввод host'а, задачи приложения голодали бы. Поэтому
        // сперва уступить очередь; на кадре вовремя (спал, разбудил vsync) задача и так встаёт в её конец.
        w.consumer = Task { @UIActor [weak self] in
          while true {
            let slept = await withUnsafeContinuation { c in
              guard let self, self.park(c) else { return c.resume(returning: false) }
            }
            if !slept { await Task.yield() }
            guard let self else { return }
            vsyncCommit()
          }
        }
      }
      return w.parked.take()
    }
    sleeper?.resume(returning: true)
    return true
  }

  /// Задача потребителя vsync'ов (internal: тест ждёт её конца после освобождения сцены).
  nonisolated var vsyncConsumer: Task<Void, Never>? { wake.withLock { $0.consumer } }

  /// Потребитель спит (internal: окно счёта бенча хопа — до его новой парковки).
  nonisolated var isVsyncConsumerParked: Bool { wake.withLock { $0.parked != nil } }

  /// Потребитель: уснуть в `parked`. false — уже разбудили (vsync пришёл, пока шёл commit): спать нельзя.
  private nonisolated func park(_ c: UnsafeContinuation<Bool, Never>) -> Bool {
    wake.withLock { w in
      if w.woken { return false }
      w.parked = c
      return true
    }
  }

  /// Потребитель разбужен: хоп — от вызова хука до сюда; commit под время последнего vsync'а.
  private func vsyncCommit() {
    let now = CACurrentMediaTime()
    let (t, start) = wake.withLock { w in
      w.woken = false
      return (w.time, w.hopStart)
    }
    record(.hop, now - start)
    frameTime = t
    commit()
  }

  /// Время старта анимаций вне commit'а (setContent) и то, что передают `time` в императивные сеттеры с анимацией
  /// (`tree.setPaint(n, p, animation: a, time: scene.animationStartTime())`): не раньше последнего tick'а. `clock()`
  /// вместо него во время vsync-анимации отстаёт от последнего tick'а на 1–2 кадра (tick идёт на время показа
  /// следующего кадра) — анимация стартовала бы в прошлом и прыгнула на первом кадре.
  public func animationStartTime() -> Double { max(clock(), lastTick) }

  /// Host (main → UIActor): клавиатура закрывает снизу inset точек. Корень раскладывается в viewport без них — прижатые
  /// к низу view поднимаются над клавиатурой, ScrollView укорачиваются (как safe area клавиатуры у SwiftUI).
  /// duration > 0 — вставка едет за это время кривой клавиатуры, 0 — сразу.
  public func setKeyboardInset(_ inset: Float, duration: Double) {
    let inset = max(0, inset)
    guard inset != keyboard.to else { return }
    keyboard = (keyboardInset, inset, animationStartTime(), duration)
    schedule()
  }

  /// Host (main → UIActor): безопасная область экрана. Та же — ничего.
  public func setSafeArea(_ insets: Insets) {
    guard insets != safeArea else { return }
    precondition(!committing, "safe area меняют во время реконсиляции: дерево выменяно в Reconciler")
    safeArea = insets
    tree.markNeedsLayout(root)
    schedule()
  }

  /// Host (main → UIActor): размер острова id от его sizeThatFits (решение 3 плана 16); nil — лист заполняет
  /// constraints. Тот же размер или острова уже нет — дерево не меняется, commit не планируется (host шлёт первый замер
  /// каждого острова, и nil тоже).
  public func setIslandSize(_ id: UInt32, _ size: SIMD2<Float>?) {
    precondition(!committing, "размер острова меняют во время реконсиляции: дерево выменяно в Reconciler")
    if tree.setIslandSize(id: id, size: size) { schedule() }
  }

  /// Вставки кадра (низ — safe area или клавиатура, что выше).
  private var frameInsets: Insets {
    Insets(top: safeArea.top, leading: safeArea.leading, bottom: max(safeArea.bottom, keyboardInset), trailing: safeArea.trailing)
  }

  /// Вставка на время t. ponytail: кривая клавиатуры UIKit (curve 7) приближена Безье (0.38, 0.7, 0.125, 1) на
  /// длительности из уведомления; разойдётся с клавиатурой на устройстве — подобрать точки.
  private func keyboardValue(at t: Double) -> Float {
    let k = keyboard
    let x = k.duration > 0 ? (t - k.start) / k.duration : 1
    if x >= 1 { return k.to }
    return k.from + (k.to - k.from) * Float(Animation.bezier(0.38, 0.7, 0.125, 1, at: max(0, x)))
  }

  /// ScrollOffsets → payload'ы дерева (culling, окно List) с поправками, которых main ещё не применил (решение 3
  /// плана 13); сдвиг пользователя пересчитывает якорь List. Версия не менялась — ничего; без аллокаций. internal:
  /// программная прокрутка сперва берёт последнее смещение main'а — иначе commit принял бы его за сдвиг пользователя
  /// и перебил её якорь (решение 4 плана 13).
  func syncScrolls() {
    let v = scrollOffsets.version
    guard v != syncedScrollVersion else { return }
    syncedScrollVersion = v
    var i = 0
    while i < tree.scrolls.count {
      let s = tree.scrolls[i]
      i += 1
      guard s.node != RenderTree.none, let main = scrollOffsets.offsetAndPhase(s.id, shift: s.shift) else { continue }
      // Фаза (решение 2 плана 19) — независимо от смещения: палец взял скролл, ещё не сдвинув его.
      if main.phase != s.phase { tree.setScrollPhase(s.node, main.phase) }
      // Сдвиг пользователя — только от 0.01 pt: смещение main'а плюс не применённая поправка расходится с деревом на ulp,
      // когда main применил её к contentOffset, — это не сдвиг, и якорь пересчитывать нельзя.
      let o = main.offset
      guard abs(o.x - s.offset.x) >= 0.01 || abs(o.y - s.offset.y) >= 0.01 else { continue }
      tree.setScrollOffset(s.node, o)
      // Пользователь сдвинул скролл — якорь List считается заново от нового смещения (решение 3 плана 13).
      let c = tree.nodes[Int(s.node)].firstChild
      if c != RenderTree.none, tree.nodes[Int(c)].kind == .list { tree.updateListAnchor(c) }
    }
  }

  /// Смещения удалённых скроллов больше не нужны (решение 2): id в дереве не переиспользуются.
  private func dropFreedScrolls() {
    guard !tree.freedScrollIDs.isEmpty else { return }
    var i = 0
    while i < tree.freedScrollIDs.count {
      scrollOffsets.remove(tree.freedScrollIDs[i])
      i += 1
    }
    tree.freedScrollIDs.removeAll(keepingCapacity: true)
  }

  /// Зеркало на main устарело (решение 6 плана 7) — позвать наблюдателя вне замка: сменилось содержимое островов
  /// (реестр; это бывает и без нового snapshot'а), а если snapshot опубликован — ещё геометрия скроллов, острова кадра
  /// или accessibility включена. Копии — не делить буфер с `back`, иначе следующий reset аллоцирует.
  private func notifyMirror(published: Bool) {
    let version = islands.version
    var changed = version != notifiedIslandsVersion
    notifiedIslandsVersion = version
    if published {
      if publishedAccessibility { changed = true }
      if !FrameSnapshot.ScrollInfo.sameGeometry(back.scrolls, notifiedScrolls) {
        notifiedScrolls.removeAll(keepingCapacity: true)
        notifiedScrolls.append(contentsOf: back.scrolls)
        changed = true
      }
      if !FrameSnapshot.IslandItem.sameMirror(back.islands, notifiedIslands) {
        notifiedIslands.removeAll(keepingCapacity: true)
        notifiedIslands.append(contentsOf: back.islands)
        changed = true
      }
    }
    if changed { mirrorObserver.withLock { $0 }.call?() }
  }

  /// true, если snapshot пересобран и опубликован.
  /// Обязана остаться синхронной: точка приостановки между сборкой snapshot'а в `back` и `swap` ломает
  /// ping-pong — два commit'а «в полёте» писали бы в один и тот же буфер.
  /// Любая мутация уже, возможно, опубликованного snapshot'а идёт только через mutating-метод самого
  /// FrameSnapshot, который делает COW-проверку; сырых записей в буферы `back` быть не должно.
  /// Сначала переносит смещения скроллов из ScrollOffsets в дерево (решение 2): сдвиг скролла — изменение,
  /// которое пересобирает snapshot без layout. На выходе — отложенные действия сцены (onAppear/onDisappear, наблюдатели
  /// скролла), затем флаг анимаций для render thread: defer'ы идут в обратном порядке.
  @discardableResult
  public func commit() -> Bool {
    defer { if !rechecks.isEmpty { recheckNow() } }   // последним: после publish и у тихого commit'а
    defer { publishFrameDemand() }
    defer { hooks.drain() }   // решение 1 плана 13: действия — после commit'а, вне реконсиляции
    let accessibility = accessibilityWanted.load(ordering: .relaxed)
    let previous = lastTick
    let now = max(frameTime ?? clock(), previous)
    defer { source.markCommitted(now) }   // решение 1 плана 23: и тихий commit, и с публикацией — после publish
    lastTick = now
    frameTime = nil
    syncScrolls()
    // Tick до пересборки и layout (решение 5 плана 6): layout должен увидеть анимированные layout-свойства, а пересборка
    // этого прохода — перенаправлять анимации от свежего presentation. Время не сдвинулось — tick переписал бы те же
    // значения и поднял paintGeneration: commit опубликовал бы тот же snapshot вместо того, чтобы остаться тихим.
    if tree.isAnimating && now > previous { measure(.animate) { tree.tickAnimations(at: now) } }
    // TimelineView (решение 3 плана 22): кадр сдвинул время — активные пересобираются этим же проходом build.
    if now > previous && !hooks.timelines.isEmpty { markTimelines(at: now) }
    // Клавиатура (решение 6 плана 10): вставка на время кадра; сдвинулась — корень перераскладывается.
    if keyboardInset != keyboard.to {
      let v = keyboardValue(at: now)
      if v != keyboardInset { keyboardInset = v; tree.markNeedsLayout(root) }
    }
    // Проходы build → onChange → layout (до 4: окна List, safe area и записи onChange), пока окна List не сойдутся
    // с нужными, а отступы safe area — с рамками: окно считается по размеру скролла и высотам строк, отступ — по рамке ноды в сцене, а их знает только
    // layout. Маунт — 2+ прохода (окно неизвестно до первого layout); чистый скролл — 2. Корень — в viewport без
    // вставок кадра (решение 1 плана 14): safe area и клавиатуры.
    var laidOut = false, built = false
    var buildTime = 0.0, layoutTime = 0.0
    var pass = 0
    while true {
      if rootElement != ElementStore.none && elements.isDirty(rootElement) {
        buildTime += timed(.build) { withReconciler(time: now, animation: nil, deferPending: true) { $0.rebuildDirty() } }
        built = true
      }
      hooks.drainChanges()
      var passLaidOut = false
      if tree.isDirty(root) {
        let i = frameInsets
        let size = SIMD2(max(0, viewport.x - i.leading - i.trailing), max(0, viewport.y - i.top - i.bottom))
        layoutTime += timed(.layout) { tree.layout(root: root, constraints: .tight(size), origin: SIMD2(i.leading, i.top)) }
        laidOut = true
        passLaidOut = true
      }
      // Safe area (решения 2, 5 плана 14): отступы по свежим рамкам; сменился отступ — ещё проход.
      if passLaidOut, tree.hasSafeAreaWork {
        tree.settleSafeArea(viewport: viewport, safe: safeArea, keyboard: keyboardInset, margins: &safeAreaMargins)
      }
      settleLists()   // якорь List после layout (решение 3 плана 13): доводка меняет окно — пройдёт в следующем проходе
      pass += 1
      guard markListsNeedingRows() || tree.isDirty(root)
        || (rootElement != ElementStore.none && elements.isDirty(rootElement)) || !hooks.changes.isEmpty else { break }
      // Не сошлось за 4 прохода (окна List, safe area, onChange) — дособерём следующим commit'ом.
      if pass == 4 { schedule(); break }
    }
    applyPending()
    // Точки `.viewAligned` (решение 2 плана 19) — по свежим рамкам детей.
    if (laidOut || alignedStale) && !alignedStops.isEmpty { updateAlignedStops() }
    alignedStale = false
    // Анимация раскладки (решение 5 плана 9): после последнего layout сдвинувшиеся дети едут со старых мест.
    if tree.hasLayoutAnimations { tree.applyLayoutAnimations() }
    // Применённые записи снимает withTransaction, переиспользованный слот — match. Неприменённые живые
    // needsBuild держим до следующего commit'а; удалённые/уже чистые — отбрасываем до оценки completion.
    if !transactions.isEmpty {
      for e in transactions.keys where !elements.elements[Int(e)].flags.contains(.needsBuild) {
        transactions.removeValue(forKey: e)
      }
    }
    // Completion — по оставшимся транзакциям и записям после tick'а, пересборки и FLIP, и у тихого commit'а.
    if !completions.isEmpty { settleCompletions(at: now) }
    if built { record(.build, buildTime) }
    if laidOut { record(.layout, layoutTime) }
    guard laidOut || tree.paintGeneration != publishedPaint || accessibility != publishedAccessibility else {
      notifyMirror(published: false)
      return false
    }
    measure(.snapshot) {
      SnapshotBuilder.build(tree, root: root, viewport: viewport, safeArea: frameInsets, accessibility: accessibility,
                            into: &back)
      generation &+= 1
      back.generation = generation
      back.keyboardInset = keyboardInset
    }
    publishedPaint = tree.paintGeneration
    publishedAccessibility = accessibility
    source.publish(back)
    // После publish, не раньше: пока опубликованный snapshot ещё ссылается на скролл, render thread вправе
    // упасть на его старое смещение из ScrollOffsets при смене version; после publish — уже не ссылается.
    dropFreedScrolls()
    notifyMirror(published: true)
    evaluateScrollWatchers()
    evaluateGeometryWatchers()
    if laidOut { evaluateTruncationWatchers() }
    // ponytail: окно, в котором render thread внутри nextFrame ещё держит буфер, куда UI сейчас начнёт писать, —
    // одна COW-копия за кадр. Лечится третьим буфером или publish(inout), возвращающим предыдущий snapshot.
    swap(&front, &back)
    return true
  }

  /// Конец commit'а: кадры render thread'у, пока идут анимации или в дереве активная TimelineView (решение 6 плана 6,
  /// 2 плана 22), и когда vsync будит UIActor (решение 3 плана 23). Commit, погасивший кадры на каждом vsync'е,
  /// добирает скролл, записанный main'ом после его syncScrolls: scrollDidChange тогда commit не заводил. Это пара
  /// Деккера: здесь запись `wakeDue`, потом чтение version; у main запись version, потом чтение `wakeDue`. Порядок
  /// несут seqCst-доступы к `wakeDue` (здесь exchange, в scrollDidChange load): ни одна сторона не читает раньше своей
  /// записи, и хотя бы одна видит запись другой — либо здесь видна его version, либо main видит новый `wakeDue` и
  /// заводит commit сам. `wakeDue` пишется до releasing-записи `animating` (см. vsync).
  private func publishFrameDemand() {
    let every = tree.isAnimating || keyboardInset != keyboard.to
    let due = every ? -Double.infinity : hooks.timelines.isEmpty ? 0 : timelineDue()
    let was = Double(bitPattern: wakeDue.exchange(due.bitPattern, ordering: .sequentiallyConsistent))
    source.setAnimating(every || !hooks.timelines.isEmpty)
    if was == -.infinity && due != -.infinity && scrollOffsets.version != syncedScrollVersion { schedule() }
  }

  /// Самый ранний срок кадровой пересборки активных TimelineView (как в markTimelines, с допуском 1 мс); −∞ — есть без
  /// minimumInterval: на каждом кадре. Без аллокаций.
  private func timelineDue() -> Double {
    var due = Double.infinity
    for b in hooks.timelines.values {
      guard b.interval > 0 else { return -.infinity }
      due = min(due, b.last + b.interval - 0.001)
    }
    return due
  }

  /// needsBuild активным TimelineView (решение 2 плана 22) напрямую: `invalidate` во время прохода отложил бы пометку в
  /// pending. Собранные на этом же времени (родителем, setContent) и не выждавшие minimumInterval (допуск 1 мс) — мимо.
  private func markTimelines(at now: Double) {
    for (e, b) in hooks.timelines where now > b.last && now - b.last >= b.interval - 0.001 {
      elements.markNeedsBuild(e)
    }
  }

  /// Время body в секундах, под signpost'ом стадии. Запись в статистику — отдельно: commit копит время проходов.
  private func timed(_ stage: FrameStats.Stage, _ body: () -> Void) -> Double {
    let t0 = ContinuousClock.now
    Signposts.interval(stage, body)
    let d = (ContinuousClock.now - t0).components
    return Double(d.seconds) + Double(d.attoseconds) / 1e18
  }

  private func record(_ stage: FrameStats.Stage, _ seconds: Double) {
    statsLock.withLock { $0.record(stage, seconds: seconds) }
  }

  private func measure(_ stage: FrameStats.Stage, _ body: () -> Void) { record(stage, timed(stage, body)) }

  /// С любого потока (host view на main): доставить событие жеста на UIActor. Цель могла исчезнуть, пока событие
  /// шло, — тогда оно теряется. dragChanged (и longPressChanged, pinchChanged — решение 4 плана 16) коалесцируются
  /// (решение 8 плана 6): если последнее в очереди — того же вида и цели, оно просто заменяется — пальцу важна
  /// последняя точка, а задача на каждое событие копила бы очередь, пока UIActor занят кадром.
  public nonisolated func dispatch(_ e: GestureEvent) { enqueue(.gesture(e)) }

  /// Main (TextFieldSession, план 25): правка поля — в ту же очередь, что жесты. Строка снята на main до постановки.
  nonisolated func dispatch(_ e: TextEdit) { enqueue(.edit(e)) }
  nonisolated func dispatch(_ e: TextFocusEvent) { enqueue(.focus(e)) }
  nonisolated func dispatch(_ e: TextSubmission) { enqueue(.submit(e)) }
  nonisolated func dispatch(_ e: ContextMenuEvent) { enqueue(.contextMenu(e)) }
  nonisolated func dispatch(_ phase: ScenePhase) { enqueue(.scenePhase(phase)) }
  nonisolated func dispatch(_ shortcut: KeyboardShortcutRegistration) { enqueue(.keyboardShortcut(shortcut)) }

  private nonisolated func enqueue(_ e: SceneEvent) {
    let spawn = inbox.withLock { s -> Bool in
      // ponytail: сравнивается только последнее — pinchChanged и dragChanged одной цели вперемешку (зум с перемещением)
      // не коалесцируются: пара лишних вызовов обработчиков на застрявший кадр (разбор — за один ход UIActor). Апгрейд —
      // искать назад по хвосту коалесцируемых событий пару (kind, target).
      if case .gesture(let g) = e, g.kind.coalesces, case .gesture(let last)? = s.events.last ?? nil, last.kind == g.kind,
         last.target == g.target {
        s.events[s.events.count - 1] = e
      } else {
        s.events.append(e)
      }
      if s.draining { return false }
      s.draining = true
      return true
    }
    if spawn { Task { @UIActor [self] in drain() } }
  }

  /// UIActor: доставить очередь по порядку; события, пришедшие во время разбора, достаются этому же проходу.
  /// Поэтому обработчик, который всегда шлёт новое событие (dispatch из handle), крутит этот цикл внутри одного хода
  /// UIActor без commit'ов. Правка удалённого поля теряется, как жест удалённой цели.
  private func drain() {
    while let e = inbox.withLock({ $0.pop() }) {
      switch e {
      case .gesture(let g): handle(g)
      case .edit(let t): textFields[t.field]?.edited(t, in: self)
      case .focus(let f): textFields[f.field]?.focused(f)
      case .submit(let s): textFields[s.field]?.submit(s, in: self)
      case .contextMenu(let m):
        if let item = islands.contextMenu(m.target)?.item(m.item), case .handler(let action) = item.action { action() }
      case .scenePhase(let phase): updateEnvironment { $0.scenePhase = phase }
      case .keyboardShortcut(let registration):
        if environment.scenePhase == .active { islands.keyboardShortcut(registration)?.action() }
      }
    }
  }

  /// UIActor: обработчик цели e.target (internal — тесты зовут без прыжка). Обработчик пишет @State → invalidate →
  /// commit по обычному расписанию.
  func handle(_ e: GestureEvent) { elements.gestures[e.target]?.handle(e) }

  /// После layout (решение 5): List, чьё построенное окно не совпадает с нужным под текущий offset и размер скролла,
  /// помечается на пересборку. true — пометил хотя бы один. Без аллокаций.
  private func markListsNeedingRows() -> Bool {
    var marked = false
    var i = 0
    while i < tree.lists.count {
      let l = tree.lists[i]
      i += 1
      guard l.node != RenderTree.none, l.owner != ElementStore.none else { continue }
      let want = tree.listRange(l.node)
      // Верх видимой части ушёл за строки, при которых верен текущий липкий заголовок (решение 3 плана 19).
      let sticky = l.stickyRows != 0..<Int32.max && !l.stickyRows.contains(Int32(tree.listTopRow(l.node)))
      if want.lowerBound != Int(l.first) || want.count != Int(l.built) || sticky {
        elements.markNeedsBuild(l.owner)
        marked = true
      }
    }
    return marked
  }

  /// После layout (решение 3 плана 13): каждая List — к своему якорю или краю; у анимированной прокрутки к строке —
  /// перезапрос, если её цель по замерам ушла дальше четверти экрана (решение I1 финальной волны плана 13). Без аллокаций.
  private func settleLists() {
    var i = 0
    while i < tree.lists.count {
      let l = tree.lists[i]
      i += 1
      guard l.node != RenderTree.none, tree.nodes[Int(l.node)].parent != RenderTree.none else { continue }
      _ = tree.settleList(l.node)
      if l.pendingRow >= 0 { tree.reaimListRequest(l.node) }
    }
  }

  /// Доводка скролла id (решение 2 плана 19) — в реестр; nil — записи нет. Зовёт ScrollBox, только когда поведение
  /// сменилось; точки `.viewAligned` досчитает ближайший commit.
  func setScrollTarget(_ id: UInt32, _ b: (any ScrollTargetBehavior)?) {
    if b is ViewAlignedScrollTargetBehavior { alignedStops[id] = []; alignedStale = true } else { alignedStops[id] = nil }
    scrollTargets.withLock { $0[id] = b.map { ScrollTargetEntry(behavior: $0) } }
  }

  /// После layout (решение 2 плана 19): точки `.viewAligned` по рамкам детей; сменились — в реестр. Без смены — без записи
  /// и без аллокаций. ponytail: смена точек копирует словарь посреди обхода (одна аллокация на смену раскладки).
  private func updateAlignedStops() {
    for (id, old) in alignedStops {
      guard let s = tree.scrollNode(id: id) else { continue }
      tree.scrollStops(s, into: &stopsScratch)
      guard stopsScratch != old else { continue }
      let stops = stopsScratch
      alignedStops[id] = stops
      scrollTargets.withLock { $0[id]?.stops = stops }
    }
  }

  /// После publish (решение 5 плана 13): наблюдатели считают значения по геометрии своих скроллов; сменилось — действие
  /// в очередь (её разбирает конец commit'а). Без наблюдателей — ничего.
  private func evaluateScrollWatchers() {
    guard !hooks.watchers.isEmpty else { return }
    for w in hooks.watchers.values { w.evaluate(tree.scrollGeometry(w.watchedScroll), into: hooks) }
  }

  /// После publish (решение 7 плана 14): наблюдатели рамок по записям кадра; сменилось — действие в очередь. Без
  /// наблюдателей — ничего; без аллокаций (словарь по ноде).
  private func evaluateGeometryWatchers() {
    guard !hooks.geometry.isEmpty else { return }
    var i = 0
    while i < back.geometry.count {
      let g = back.geometry[i]
      i += 1
      if let b = hooks.geometry[g.node], let o = b.observer,
         o.evaluate(GeometryProxy(frame: g.frame, visible: g.visible)) {
        hooks.pendingObservers.append(o)
      }
    }
  }

  /// После layout (решение 7 плана 21): флаг усечения текстов под наблюдателем; сменился — действие в очередь. Текст без
  /// шейпинга (layout не сошёлся за 4 прохода) ждёт следующего commit'а. Без наблюдателей — ничего; без аллокаций.
  private func evaluateTruncationWatchers() {
    guard !hooks.truncation.isEmpty else { return }
    for (n, b) in hooks.truncation {
      let p = tree.nodes[Int(n)].payload
      guard p != RenderTree.none, let s = tree.texts[Int(p)].shaped, s.truncated != b.observer.truncated
      else { continue }
      b.observer.truncated = s.truncated
      hooks.pendingObservers.append(b.observer)
    }
  }

  /// Main (UIRefreshControl, решение 5 плана 13): пользователь потянул скролл с id.
  public nonisolated func beginRefresh(_ id: UInt32) { Task { @UIActor [self] in _ = startRefresh(id) } }

  /// Действие refresh скролла; по его концу эпоха refresh растёт — host снимает спиннер. nil — действия нет или прежнее
  /// ещё идёт (второй триггер пропускается). Задача — в `hooks.refreshTasks`: удаление скролла её отменяет
  /// (ScrollBox.willFree); сцену она держит слабо — уход сцены не ждёт конца действия.
  @discardableResult func startRefresh(_ id: UInt32) -> Task<Void, Never>? {
    guard hooks.refreshTasks[id] == nil, let action = hooks.refreshers[id] else { return nil }
    let t = Task { @UIActor [weak self] in
      await action()
      guard let self else { return }
      hooks.refreshTasks[id] = nil
      tree.bumpRefreshEpoch(scrollID: id)   // скролла уже нет — ничего
      schedule()
    }
    hooks.refreshTasks[id] = t
    return t
  }
}
