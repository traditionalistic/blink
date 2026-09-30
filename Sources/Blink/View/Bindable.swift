import Observation

/// `@Bindable var model` → `$model.field` даёт `Binding` на поле `@Observable`-модели (решение 1 плана 24). Не
/// `_DynamicProperty`: это ссылка на объект, хранить боксу нечего; подписка — само чтение поля в body.
@propertyWrapper @dynamicMemberLookup
public struct Bindable<Value: AnyObject & Observable> {
  public var wrappedValue: Value
  public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
  public init(_ wrappedValue: Value) { self.wrappedValue = wrappedValue }
  public var projectedValue: Bindable<Value> { self }
  @UIActor public subscript<T>(dynamicMember kp: ReferenceWritableKeyPath<Value, T>) -> Binding<T> {
    let object = wrappedValue
    return Binding(get: { object[keyPath: kp] }, set: { object[keyPath: kp] = $0 })
  }
}
