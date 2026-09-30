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
