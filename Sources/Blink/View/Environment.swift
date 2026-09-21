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

/// Слот окружения, который модификатор выдал своим детям. Живёт в боксе, а не в Element.env: match при
/// переиспользовании элемента пишет туда окружение родителя, и читать «свой» слот из этого поля нельзя.
final class EnvironmentBox: ElementBox {
  var slot: Int32 = ElementStore.none
}

/// Переопределяет одно значение окружения для поддерева. Элемент без ноды; свой слот — в EnvironmentBox
/// (Element.env для этого элемента — окружение родителя, как для любого элемента), при rebuild
/// перезаписывается на месте.
public struct _EnvironmentModifier<Content: View, T>: PrimitiveView {
  let key: WritableKeyPath<EnvironmentValues, T>
  let value: T
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { EnvironmentBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: EnvironmentBox.self)
    var values = r.store.environments[Int(r.env)]
    values[keyPath: view.key] = view.value
    // Значения изменились → поддерево обязано пересобраться целиком, даже если его Equatable-view равны:
    // иначе @Environment-ссылки не перепривязываются (см. Reconciler.envChanged).
    let changed = !created && r.store.environments[Int(box.slot)] != values
    if created { box.slot = r.store.pushEnvironment(values) }
    else { r.store.environments[Int(box.slot)] = values }
    let saved = r.env
    r.env = box.slot
    if changed { r.envChanged += 1 }
    r.children(of: e) { $0.child(view.content) }
    if changed { r.envChanged -= 1 }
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
  @UIActor final class Ref: DynamicRef {
    var values = EnvironmentValues()
    override func bind(_ b: inout PropertyBinder) { values = b.environment }
  }
  let ref = Ref()                        // первым: bind читает ссылку по офсету поля (решение 11)
  let key: KeyPath<EnvironmentValues, Value>
  @UIActor public init(_ key: KeyPath<EnvironmentValues, Value>) { self.key = key }
  @UIActor public var wrappedValue: Value { ref.values[keyPath: key] }
  @UIActor public var _ref: DynamicRef { ref }
}
