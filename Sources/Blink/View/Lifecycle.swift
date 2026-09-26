/// Отложенные действия сцены (решение 1 плана 13): onAppear/onDisappear и действия наблюдателей скролла зовутся не
/// посреди реконсиляции (дерево выменяно в Reconciler, запись @State оттуда ушла бы в pending), а в конце commit'а —
/// Scene.commit разбирает очередь последним шагом. Только UIActor.
@UIActor final class SceneHooks {
  private var queue: [@UIActor () -> Void] = []
  /// Наблюдатели геометрии скроллов по боксу-владельцу (решение 5 плана 13).
  var watchers: [ObjectIdentifier: ScrollWatcher] = [:]
  /// Действия pull-to-refresh по id скролла.
  var refreshers: [UInt32: @UIActor () async -> Void] = [:]

  /// nonisolated: Scene заводит очередь в своём nonisolated init.
  nonisolated init() {}

  func enqueue(_ f: @escaping @UIActor () -> Void) { queue.append(f) }

  var isEmpty: Bool { queue.isEmpty }

  /// Выполнить накопленное по порядку. Действие, пишущее @State, планирует следующий commit обычным путём.
  func drain() {
    guard !queue.isEmpty else { return }
    let q = queue
    queue.removeAll(keepingCapacity: true)
    var i = 0
    while i < q.count { q[i](); i += 1 }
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
