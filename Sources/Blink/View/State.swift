import Synchronization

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
  /// Только у токена @Observable (ElementBox.observation): подписка элемента стоит и ещё не срабатывала — повтор
  /// содержимого без новых входов (кадр TimelineView, сдвиг окна List) подписку не ставит заново.
  var armed = false
  /// Только у токена: переход с чужого потока уже заказан — записи пачкой дают одну задачу (склейка).
  nonisolated let hopPending = Atomic<Bool>(false)
  /// weak, не unowned: сбежавший Binding переживает Scene, а при её освобождении elements рушится целиком
  /// и willFree() не зовётся — бокс остаётся «живым» (element != none), и unowned дал бы trap на записи.
  weak var owner: (any Invalidating)?
  init(_ value: Any, element: Int32, owner: (any Invalidating)?) {
    self.value = value; self.element = element; self.owner = owner
  }
  func markDead() { element = ElementStore.none }
  /// Инвалидация без записи значения: токен @Observable-чтений элемента (ElementBox.observation).
  func touch() {
    armed = false
    guard element != ElementStore.none else { return }
    owner?.invalidate(self)
  }
  func set(_ v: Any) {
    value = v
    guard element != ElementStore.none else { return }
    owner?.invalidate(self)
  }
}

/// Ссылка динамического свойства (@State, @Environment). Обёртка обязана хранить её ПЕРВЫМ stored-свойством:
/// Reconciler.bind читает ссылку по офсету поля view без Mirror (решение 11) — как объект базового класса.
@UIActor public class DynamicRef {
  nonisolated init() {}
  /// Привязать к боксам/окружению элемента перед body.
  func bind(_ b: inout PropertyBinder) {}
}

/// Свойство view, которому нужен бокс или окружение. Требование используется только при обнаружении
/// (проверка, что по офсету лежит именно эта ссылка); горячий путь идёт через DynamicRef.bind.
public protocol _DynamicProperty {
  @UIActor var _ref: DynamicRef { get }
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
  @UIActor final class Ref: DynamicRef {
    var box: StateBox?
    let initial: Value
    init(_ v: Value) { initial = v }
    var value: Value {
      get {
        if let box { return box.value as! Value }
        return initial
      }
      set { box?.set(newValue) }
    }
    override func bind(_ b: inout PropertyBinder) { box = b.box { initial } }
  }
  let ref: Ref

  @UIActor public init(wrappedValue: Value) { ref = Ref(wrappedValue) }

  @UIActor public var wrappedValue: Value {
    get { ref.value }
    nonmutating set { ref.value = newValue }
  }

  @UIActor public var projectedValue: Binding<Value> { Binding(state: ref) }

  @UIActor public var _ref: DynamicRef { ref }
}

/// Ссылка на чужое состояние ($state).
@propertyWrapper @dynamicMemberLookup public struct Binding<Value> {
  private enum Storage {
    // State already owns the reference needed for both reads and writes.
    case state(State<Value>.Ref)
    case closures(get: @UIActor () -> Value, set: @UIActor (Value) -> Void)
  }

  private let storage: Storage

  fileprivate init(state: State<Value>.Ref) { storage = .state(state) }

  public init(get: @escaping @UIActor () -> Value, set: @escaping @UIActor (Value) -> Void) {
    storage = .closures(get: get, set: set)
  }

  @UIActor public var wrappedValue: Value {
    get {
      switch storage {
      case .state(let ref): return ref.value
      case .closures(let get, _): return get()
      }
    }
    nonmutating set {
      switch storage {
      case .state(let ref): ref.value = newValue
      case .closures(_, let set): set(newValue)
      }
    }
  }
  public var projectedValue: Binding<Value> { self }
  /// Значение, запись в которое игнорируется. Не `@UIActor`, как в SwiftUI; `sending` — замыкания живут на UIActor.
  /// Non-Sendable значение передаёт владение: его нельзя продолжать использовать в прежней области изоляции.
  public static func constant(_ value: sending Value) -> Binding<Value> { Binding(get: { value }, set: { _ in }) }
  /// `$state.title`: Binding на поле значения; запись пишет поле через родительский Binding.
  @UIActor public subscript<T>(dynamicMember kp: WritableKeyPath<Value, T>) -> Binding<T> {
    let parent = self
    return Binding<T>(get: { parent.wrappedValue[keyPath: kp] }, set: { parent.wrappedValue[keyPath: kp] = $0 })
  }
}
