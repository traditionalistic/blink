/// Кому StateBox сообщает о мутации. Scene (Task 8) реализует: needsBuild на элемент + планирование commit.
/// Передаётся бокс, а не индекс: индекс — это слот, который тот же проход реконсиляции может освободить
/// и отдать другому элементу, а бокс о своей смерти знает сам (markDead → element == none).
@UIActor public protocol Invalidating: AnyObject {
  func invalidate(_ box: StateBox)
}

/// Персистентное хранилище одного динамического свойства элемента (спек §8: «handle в текущий store»).
/// Живёт в ViewBox.states в порядке объявления свойств. ponytail: value: Any — бокс на запись;
/// типизированный StateBox<T>, когда бенч покажет.
@UIActor public final class StateBox {
  var value: Any
  /// none — элемент удалён: слот уже во freeList и мог достаться чужому элементу, звать invalidate по нему нельзя.
  public private(set) var element: Int32
  /// weak, не unowned: сбежавший Binding переживает Scene, а при её освобождении elements рушится целиком
  /// и willFree() не зовётся — бокс остаётся «живым» (element != none), и unowned дал бы trap на записи.
  weak var owner: (any Invalidating)?
  init(_ value: Any, element: Int32, owner: (any Invalidating)?) {
    self.value = value; self.element = element; self.owner = owner
  }
  func markDead() { element = ElementStore.none }
  func set(_ v: Any) {
    value = v
    guard element != ElementStore.none else { return }
    owner?.invalidate(self)
  }
}

/// Свойство view, которому нужен бокс или окружение: @State, @Environment (Task 7).
public protocol _DynamicProperty {
  @UIActor func _bind(_ b: inout PropertyBinder)
}

/// Контекст привязки: выдаёт боксы по порядку объявления, создавая недостающие при первом проходе.
@UIActor public struct PropertyBinder {
  let element: Int32
  unowned let owner: (any Invalidating)?
  var boxes: [StateBox]
  var next = 0
  public internal(set) var environment: EnvironmentValues
  mutating func box(initial: () -> Any) -> StateBox {
    if next == boxes.count { boxes.append(StateBox(initial(), element: element, owner: owner)) }
    defer { next += 1 }
    return boxes[next]
  }
}

/// Состояние view. Обёртка держит Ref (класс), который реконсиляция привязывает к StateBox элемента
/// перед каждым body. До привязки чтение даёт initial, запись игнорируется (view ещё не в иерархии).
@propertyWrapper public struct State<Value>: _DynamicProperty {
  @UIActor final class Ref {
    var box: StateBox?
    let initial: Value
    init(_ v: Value) { initial = v }
  }
  let ref: Ref

  @UIActor public init(wrappedValue: Value) { ref = Ref(wrappedValue) }

  @UIActor public var wrappedValue: Value {
    get {
      if let b = ref.box { return b.value as! Value }
      return ref.initial
    }
    nonmutating set {
      if let b = ref.box { b.set(newValue) }
    }
  }

  @UIActor public var projectedValue: Binding<Value> {
    Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 })
  }

  @UIActor public func _bind(_ b: inout PropertyBinder) {
    ref.box = b.box { ref.initial }
  }
}

/// Ссылка на чужое состояние ($state). Замыкания — не горячий путь.
@propertyWrapper public struct Binding<Value> {
  let getter: @UIActor () -> Value
  let setter: @UIActor (Value) -> Void
  public init(get: @escaping @UIActor () -> Value, set: @escaping @UIActor (Value) -> Void) { getter = get; setter = set }
  @UIActor public var wrappedValue: Value {
    get { getter() }
    nonmutating set { setter(newValue) }
  }
  public var projectedValue: Binding<Value> { self }
}
