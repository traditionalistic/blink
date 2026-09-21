public enum LayoutDirection: UInt8, Sendable { case leftToRight, rightToLeft }

/// Шрифт v1: размер и вес. Shaping и метрики — подпроект 4.
public struct Font: Equatable, Sendable {
  public var size: Float
  public var weight: Float
  public init(size: Float = 17, weight: Float = 400) { self.size = size; self.weight = weight }
}

/// Окружение (спек §8, v1). Слот 0 в ElementStore.environments — значения по умолчанию.
/// ponytail: layoutDirection только переносится; зеркалирование layout — подпроекты 5/7.
public struct EnvironmentValues: Equatable, Sendable {
  public var font = Font()
  public var foregroundColor = RGBA.white
  public var layoutDirection = LayoutDirection.leftToRight
  public nonisolated init() {}
}

/// Переопределяет одно значение окружения для поддерева. Элемент без ноды; свой слот в environments,
/// при rebuild перезаписывается на месте. ponytail: слоты удалённых модификаторов не переиспользуются.
public struct _EnvironmentModifier<Content: View, T>: PrimitiveView {
  let key: WritableKeyPath<EnvironmentValues, T>
  let value: T
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { nil }
    var values = r.store.environments[Int(r.env)]
    values[keyPath: view.key] = view.value
    let slot: Int32
    if created { slot = r.store.pushEnvironment(values) }
    else { slot = r.store.elements[Int(e)].env; r.store.environments[Int(slot)] = values }
    r.store.elements[Int(e)].env = slot          // у модификатора env = слот для детей
    let saved = r.env
    r.env = slot
    r.children(of: e) { $0.child(view.content) }
    r.env = saved
    r.finish(e)
  }
}

extension View {
  public func environment<T>(_ key: WritableKeyPath<EnvironmentValues, T>, _ value: T) -> _EnvironmentModifier<Self, T> {
    .init(key: key, value: value, content: self)
  }
}

/// Чтение окружения в body. Привязывается вместе с @State (снимок значений элемента на момент rebuild).
@propertyWrapper public struct Environment<Value>: _DynamicProperty {
  @UIActor final class Ref { var values = EnvironmentValues() }
  let key: KeyPath<EnvironmentValues, Value>
  let ref = Ref()
  @UIActor public init(_ key: KeyPath<EnvironmentValues, Value>) { self.key = key }
  @UIActor public var wrappedValue: Value { ref.values[keyPath: key] }
  @UIActor public func _bind(_ b: inout PropertyBinder) { ref.values = b.environment }
}
