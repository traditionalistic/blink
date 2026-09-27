public enum LayoutDirection: UInt8, Sendable { case leftToRight, rightToLeft }

/// Тема (решение 6 плана 14): host пишет из `userInterfaceStyle`; материалы берут тонировку по ней.
public enum ColorScheme: UInt8, Sendable { case light, dark }

/// Размер текста по настройке системы (Dynamic Type, решение 4 плана 10) — шкала UIContentSizeCategory.
public enum DynamicTypeSize: UInt8, CaseIterable, Comparable, Sendable {
  case xSmall, small, medium, large, xLarge, xxLarge, xxxLarge
  case accessibility1, accessibility2, accessibility3, accessibility4, accessibility5
  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
  public var isAccessibilitySize: Bool { self >= .accessibility1 }
}

/// Окружение (спек §8). Слот 0 в ElementStore.environments — окружение корня: значения по умолчанию, поверх которых
/// host пишет направление, Dynamic Type, Reduce Motion, Reduce Transparency и тему (Scene.updateEnvironment, решение 1
/// плана 10, решение I1 финальной волны плана 12, решение 6 плана 14).
public struct EnvironmentValues: Equatable, Sendable {
  public var font = Font.body
  public var foregroundColor = RGBA.white
  /// Направление раскладки (решение 2 плана 10): в .rightToLeft стеки, выравнивания и отступы зеркальны, текст — справа.
  public var layoutDirection = LayoutDirection.leftToRight
  /// Dynamic Type (решение 4 плана 10): шрифты с текстовым стилем масштабируются по нему.
  public var dynamicTypeSize = DynamicTypeSize.large
  /// Reduce Motion (решение 5 плана 10): переходы растворяются вместо движения, соседи не съезжают (FLIP выключен).
  public var accessibilityReduceMotion = false
  /// Reduce Transparency (решение I1 финальной волны плана 12): материалы — непрозрачная тонировка без подложки.
  public var accessibilityReduceTransparency = false
  /// Тема (решение 6 плана 14): host пишет из `userInterfaceStyle`; материалы берут тонировку по ней.
  public var colorScheme = ColorScheme.light
  /// Выравнивание строк текста (решение 6 плана 15): `Text._reconcile` кладёт в `TextProps.alignment`.
  public var textAlignment = TextAlignment.leading
  /// Межстрочный интервал (решение 6 плана 15): `Text._reconcile` кладёт в `TextProps.lineSpacing`.
  public var lineSpacing: Float = 0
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
