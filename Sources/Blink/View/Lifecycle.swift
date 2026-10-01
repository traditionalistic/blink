/// Отложенные действия сцены (решение 1 плана 13): onAppear/onDisappear и действия наблюдателей скролла зовутся не
/// посреди реконсиляции (дерево выменяно в Reconciler, запись @State оттуда ушла бы в pending), а в конце commit'а —
/// Scene.commit разбирает очередь после публикации. Только UIActor.
@UIActor final class SceneHooks {
  private var queue: [@UIActor () -> Void] = []
  /// Буфер разбираемой очереди (решение M2 финальной волны плана 13): очередь и он меняются местами — без нового
  /// массива на каждый разбор; действия, поставленные во время разбора, ждут следующего commit'а.
  private var spare: [@UIActor () -> Void] = []
  /// Разбор идёт: commit, позванный из действия, очередь заново не разбирает — она разберётся следующим.
  private var draining = false
  /// onChange разбирается внутри проходов commit'а, отдельно от действий после публикации.
  var changes: [@UIActor () -> Void] = []
  private var spareChanges: [@UIActor () -> Void] = []
  private var drainingChanges = false
  /// Наблюдатели, чьё значение сменилось на оценке этого commit'а (аудит производительности финальной волны плана 13):
  /// разбор зовёт их действие с old/new, запомненными самим наблюдателем, — без замыкания на каждую смену.
  var pendingObservers: ContiguousArray<PendingObserver> = []
  /// Наблюдатели геометрии скроллов по боксу-владельцу (решение 5 плана 13).
  var watchers: [ObjectIdentifier: ScrollWatcher] = [:]
  /// Наблюдатели рамок по ноде (решение 7 плана 14).
  var geometry: [Int32: GeometryBox] = [:]
  /// Наблюдатели усечения по ноде текста (решение 7 плана 21).
  var truncation: [Int32: TruncationBox] = [:]
  /// Активные (не paused) TimelineView по элементу (решение 3 плана 22): Scene.commit метит их на кадре, пока реестр не
  /// пуст — просит кадры.
  var timelines: [Int32: AnyTimelineBox] = [:]
  /// Действия pull-to-refresh по id скролла.
  var refreshers: [UInt32: @UIActor () async -> Void] = [:]
  /// Идущие refresh по id скролла (Task 5 финальной волны плана 13): второй триггер пропускается, удаление скролла
  /// отменяет задачу.
  var refreshTasks: [UInt32: Task<Void, Never>] = [:]

  /// nonisolated: Scene заводит очередь в своём nonisolated init.
  nonisolated init() {}

  func enqueue(_ f: @escaping @UIActor () -> Void) { queue.append(f) }

  var isEmpty: Bool { queue.isEmpty }

  /// Одна пачка: действия, поставленные самим разбором, ждут следующего прохода (предел Scene — четыре).
  func drainChanges() {
    guard !drainingChanges, !changes.isEmpty else { return }
    drainingChanges = true
    swap(&changes, &spareChanges)
    for action in spareChanges { action() }
    spareChanges.removeAll(keepingCapacity: true)
    drainingChanges = false
  }

  /// Выполнить накопленное по порядку, затем действия сменившихся наблюдателей. Действие, пишущее @State, планирует
  /// следующий commit обычным путём.
  /// ponytail: прямой `scene.commit()`, позванный из действия этой очереди, не разберёт очередь, которую сам же
  /// пополнил, — `draining` уже true, разбор ждёт следующего commit'а, а у статичной сцены (без @State) его может не
  /// быть вовсе. Апгрейд, если понадобится: действиям — писать @State или звать `setNeedsCommit()`, не `commit()`.
  func drain() {
    guard !draining, !queue.isEmpty || !pendingObservers.isEmpty else { return }
    draining = true
    swap(&queue, &spare)
    var i = 0
    while i < spare.count { spare[i](); i += 1 }
    spare.removeAll(keepingCapacity: true)
    i = 0
    while i < pendingObservers.count { pendingObservers[i].fire(); i += 1 }
    pendingObservers.removeAll(keepingCapacity: true)
    draining = false
  }
}

/// Жизненный цикл (решение 1 плана 13): элемент без ноды вокруг content. onAppear — после commit'а, в котором элемент
/// создан (view впервые в дереве; строка List — вошла в построенное окно: видимое плюс prefetch), onDisappear — после
/// commit'а, в котором элемент удалён.
public struct _AppearModifier<Content: View>: PrimitiveView {
  let appear: (@UIActor () -> Void)?
  let disappear: (@UIActor () -> Void)?
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { AppearBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: AppearBox.self)
    box.disappear = view.disappear
    if created {
      box.hooks = r.hooks
      if let a = view.appear { r.hooks?.enqueue(a) }
    }
    r.children(of: e) { $0.child(view.content) }
    r.finish(e)
  }
}

/// Бокс жизненного цикла: onDisappear текущего значения view и очередь сцены.
final class AppearBox: ElementBox {
  var disappear: (@UIActor () -> Void)?
  weak var hooks: SceneHooks?
  override func willFree() { if let d = disappear { hooks?.enqueue(d) } }
}

extension View {
  /// Как `.onAppear` у SwiftUI: после commit'а, в котором view появилась в дереве. У строки List — когда строка вошла в
  /// построенное окно (видимая часть плюс prefetch в 0.5–1.5 экрана), а не в видимую часть.
  public func onAppear(perform action: @escaping @UIActor () -> Void) -> _AppearModifier<Self> {
    .init(appear: action, disappear: nil, content: self)
  }

  /// Как `.onDisappear` у SwiftUI: после commit'а, в котором view ушла из дерева (строка List — из построенного окна).
  public func onDisappear(perform action: @escaping @UIActor () -> Void) -> _AppearModifier<Self> {
    .init(appear: nil, disappear: action, content: self)
  }
}


/// Наблюдение значения: элемент без render-ноды, предыдущее значение живёт в боксе.
public struct _ChangeModifier<Content: View, Value: Equatable>: PrimitiveView {
  let value: Value
  let initial: Bool
  let action: @UIActor (Value, Value) -> Void
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { ChangeBox(view.value) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: ChangeBox<Value>.self)
    let old = box.value
    if created ? view.initial : old != view.value {
      r.hooks?.changes.append { view.action(old, view.value) }
    }
    box.value = view.value
    r.children(of: e) { $0.child(view.content) }
    r.finish(e)
  }
}

final class ChangeBox<Value: Equatable>: ElementBox {
  var value: Value
  init(_ value: Value) { self.value = value }
}

/// Асинхронное действие элемента; запуск — после commit'а, смена id/удаление — кооперативная отмена.
public struct _TaskModifier<Content: View, ID: Equatable>: PrimitiveView {
  let id: ID
  let priority: TaskPriority?
  let action: @UIActor () async -> Void
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { TaskBox(view.id) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: TaskBox<ID>.self)
    if created || box.id != view.id {
      box.id = view.id
      box.restart(priority: view.priority, action: view.action, hooks: r.hooks)
    }
    r.children(of: e) { $0.child(view.content) }
    r.finish(e)
  }
}

final class TaskBox<ID: Equatable>: ElementBox {
  var id: ID
  private var revision: UInt64 = 0
  private var alive = true
  private var task: Task<Void, Never>?
  init(_ id: ID) { self.id = id }

  /// Sendable-хэндл доступен в неизолированном deinit: уход всей Scene не зовёт willFree её элементов.
  deinit { task?.cancel() }

  func restart(priority: TaskPriority?, action: @escaping @UIActor () async -> Void, hooks: SceneHooks?) {
    task?.cancel()
    task = nil
    revision &+= 1
    let revision = revision
    hooks?.enqueue { [weak self] in
      guard let self, alive, self.revision == revision else { return }
      task = Task(priority: priority) { @UIActor in
        guard !Task.isCancelled else { return }
        await action()
      }
    }
  }

  override func willFree() {
    alive = false
    task?.cancel()
    task = nil
  }
}

extension View {
  /// Смена значения вызывает действие внутри commit'а; его записи состояния входят в ту же публикацию.
  /// initial вызывает действие при появлении с одинаковыми old/new. Цикл ограничен четырьмя проходами за commit.
  public func onChange<Value: Equatable>(of value: Value, initial: Bool = false,
                                        _ action: @escaping @UIActor (Value, Value) -> Void) -> _ChangeModifier<Self, Value> {
    .init(value: value, initial: initial, action: action, content: self)
  }

  /// Наблюдение значения без аргументов действия.
  public func onChange<Value: Equatable>(of value: Value, initial: Bool = false,
                                        _ action: @escaping @UIActor () -> Void) -> _ChangeModifier<Self, Value> {
    onChange(of: value, initial: initial) { _, _ in action() }
  }

  /// Запускает действие на UIActor после появления. Удаление (у строки List — уход из построенного окна, включая
  /// prefetch) отменяет его кооперативно: действие должно проверять cancellation или ждать отменяемую операцию.
  public func task(priority: TaskPriority? = nil, _ action: @escaping @UIActor () async -> Void) -> _TaskModifier<Self, Bool> {
    task(id: false, priority: priority, action)
  }

  /// Смена id сразу отменяет прежнюю задачу и запускает новую после commit'а. Устаревшие отложенные запуски пропускаются.
  /// Отмена кооперативна: действие, игнорирующее её, может продолжиться после старта нового.
  public func task<ID: Equatable>(id: ID, priority: TaskPriority? = nil,
                                  _ action: @escaping @UIActor () async -> Void) -> _TaskModifier<Self, ID> {
    .init(id: id, priority: priority, action: action, content: self)
  }
}
