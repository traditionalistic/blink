import Observation

public enum LayoutDirection: UInt8, Sendable { case leftToRight, rightToLeft }
public enum UserInterfaceSizeClass: UInt8, Sendable { case compact, regular }

/// Тема (решение 6 плана 14): host пишет из `userInterfaceStyle`; материалы берут тонировку по ней.
public enum ColorScheme: UInt8, Sendable { case light, dark }

public enum ColorSchemeContrast: UInt8, Sendable { case standard, increased }

/// The activity of the window that hosts a Blink scene.
public enum ScenePhase: UInt8, Sendable {
  case inactive
  case active
  case background
}

/// Размер текста по настройке системы (Dynamic Type, решение 4 плана 10) — шкала UIContentSizeCategory.
public enum DynamicTypeSize: UInt8, CaseIterable, Comparable, Sendable {
  case xSmall, small, medium, large, xLarge, xxLarge, xxxLarge
  case accessibility1, accessibility2, accessibility3, accessibility4, accessibility5
  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
  public var isAccessibilitySize: Bool { self >= .accessibility1 }
}

/// Окружение (спек §8). Слот 0 в ElementStore.environments — окружение корня: значения по умолчанию, поверх которых
/// host пишет направление, Dynamic Type, Reduce Motion, Reduce Transparency, Differentiate Without Color и тему
/// (Scene.updateEnvironment, решение 1 плана 10, решение I1 финальной волны плана 12, решение 6 плана 14, Task 9 плана 21).
public struct EnvironmentValues: Equatable, Sendable {
  public var font = Font.body
  private var fixedForegroundColor = RGBA.white
  /// Направление раскладки (решение 2 плана 10): в .rightToLeft стеки, выравнивания и отступы зеркальны, текст — справа.
  public var layoutDirection = LayoutDirection.leftToRight
  /// Dynamic Type (решение 4 плана 10): шрифты с текстовым стилем масштабируются по нему.
  public var dynamicTypeSize = DynamicTypeSize.large
  /// Reduce Motion (решение 5 плана 10): переходы растворяются вместо движения, соседи не съезжают (FLIP выключен).
  public var accessibilityReduceMotion = false
  /// Reduce Transparency (решение I1 финальной волны плана 12): материалы — непрозрачная тонировка без подложки.
  public var accessibilityReduceTransparency = false
  /// Differentiate Without Color (Task 9 плана 21): различать не только цветом — например, штрихом
  /// (`StrokeStyle(dash:)`) у просмотренных сегментов кольца. Host пишет из `UIAccessibility`.
  public var accessibilityDifferentiateWithoutColor = false
  /// Тема (решение 6 плана 14): host пишет из `userInterfaceStyle`; материалы берут тонировку по ней.
  public var colorScheme = ColorScheme.light
  /// Выравнивание строк текста (решение 6 плана 15): `Text._reconcile` кладёт в `TextProps.alignment`.
  public var textAlignment = TextAlignment.leading
  /// Межстрочный интервал (решение 6 плана 15): `Text._reconcile` кладёт в `TextProps.lineSpacing`.
  public var lineSpacing: Float = 0
  /// Открытие ссылки (решение 5 плана 15): ближайший `.onLinkTap` над текстом — тап по ссылке зовёт его обработчик с
  /// целью ссылки. По умолчанию обработчика нет — ссылка для касаний обычный текст (тап уходит предку). Внутреннее:
  /// снаружи — только `.onLinkTap`; публичное `openURL(x)` (с `callAsFunction`) — когда понадобится вызов из кода.
  var openURL = OpenURLAction()
  // Use the padding before extras to preserve the existing field layout.
  public var horizontalSizeClass: UserInterfaceSizeClass?
  public var verticalSizeClass: UserInterfaceSizeClass?
  /// The display contrast used to resolve adaptive colors and styles.
  public var colorSchemeContrast = ColorSchemeContrast.standard
  /// A scene without a window host starts inactive.
  public var scenePhase = ScenePhase.inactive
  /// Свои ключи и объекты окружения — одним неизменяемым боксом: два ContiguousArray в полях сделали бы каждую копию
  /// `EnvironmentValues` (`match`, `Text._reconcile`) двумя retain/release. nil — не используется; каждая запись — новый бокс.
  var extras: EnvironmentExtras?
  public nonisolated init() {}

  public var foregroundColor: RGBA {
    get { adaptiveForegroundColor?.resolve(in: self) ?? fixedForegroundColor }
    set {
      fixedForegroundColor = newValue
      if adaptiveForegroundColor != nil { adaptiveForegroundColor = nil }
    }
  }

  var adaptiveForegroundColor: Color? {
    get { self[AdaptiveForegroundKey.self] }
    set { self[AdaptiveForegroundKey.self] = newValue }
  }

  public var tintColor: Color? {
    get { self[TintColorKey.self] }
    set { self[TintColorKey.self] = newValue }
  }

  var resolvedTintColor: RGBA? { tintColor?.resolve(in: self) }

  public subscript<K: EnvironmentKey>(_ key: K.Type) -> K.Value {
    get {
      let id = ObjectIdentifier(key)
      if let c = extras?.custom { for e in c where e.key == id { return e.value as! K.Value } }
      return K.defaultValue
    }
    set {
      let id = ObjectIdentifier(key)
      var c = extras?.custom ?? []
      let o = extras?.objects ?? []
      if let i = c.firstIndex(where: { $0.key == id }) { c[i].value = newValue }
      else { c.append(CustomEntry(key: id, value: newValue)) }
      extras = EnvironmentExtras(custom: c, objects: o)
    }
  }

  /// Объект окружения типа `T` (`.environment(model)`); тот же тип во вложенном модификаторе перекрывает.
  mutating func setObject<T: AnyObject & Sendable>(_ object: T) {
    let id = ObjectIdentifier(T.self)
    let c = extras?.custom ?? []
    var o = extras?.objects ?? []
    if let i = o.firstIndex(where: { $0.key == id }) { o[i].object = object }
    else { o.append(ObjectEntry(key: id, object: object)) }
    extras = EnvironmentExtras(custom: c, objects: o)
  }

  func object(_ id: ObjectIdentifier) -> (any AnyObject & Sendable)? {
    extras?.objects.first { $0.key == id }?.object
  }
}

private enum AdaptiveForegroundKey: EnvironmentKey { static let defaultValue: Color? = nil }
private enum TintColorKey: EnvironmentKey { static let defaultValue: Color? = nil }

/// Неизменяемое хранилище своих ключей и объектов (`let` — `Sendable` без `@unchecked`). Равенство: тот же бокс — сразу
/// равны; иначе по содержимому (свои ключи — через `CustomEntry`, объекты — по типу и `===`).
/// ponytail: линейный поиск по записям, апгрейд — словарь, если у поддерева их больше ~8.
final class EnvironmentExtras: Equatable, Sendable {
  let custom: ContiguousArray<CustomEntry>
  let objects: ContiguousArray<ObjectEntry>
  init(custom: ContiguousArray<CustomEntry>, objects: ContiguousArray<ObjectEntry>) {
    self.custom = custom
    self.objects = objects
  }
  static func == (a: EnvironmentExtras, b: EnvironmentExtras) -> Bool {
    a === b || (a.custom == b.custom && a.objects == b.objects)
  }
}

/// Объект окружения; равенство — тот же тип и тот же экземпляр (`===`).
struct ObjectEntry: Equatable, Sendable {
  var key: ObjectIdentifier
  var object: any AnyObject & Sendable
  static func == (a: Self, b: Self) -> Bool { a.key == b.key && a.object === b.object }
}

/// Свой ключ окружения: `extension EnvironmentValues { var my: T { get { self[MyKey.self] } set { self[MyKey.self] =
/// newValue } } }` — дальше работают `.environment(\.my, v)` и `@Environment(\.my)`. Значение `Sendable`:
/// `EnvironmentValues` остаётся `Sendable`.
public protocol EnvironmentKey {
  associatedtype Value: Sendable
  static var defaultValue: Value { get }
}

/// Значение своего ключа. Равенство — через открытие `any Equatable`; не-Equatable значение всегда «изменилось»
/// (поддерево пересобирается, как при любом новом окружении).
struct CustomEntry: Equatable, Sendable {
  var key: ObjectIdentifier
  var value: any Sendable
  static func == (a: Self, b: Self) -> Bool {
    guard a.key == b.key, let x = a.value as? any Equatable else { return false }
    return isEqual(x, b.value)
  }
}

private func isEqual<T: Equatable>(_ a: T, _ b: Any) -> Bool { (b as? T) == a }

/// Действие открытия ссылки (решение 5 плана 15) — ссылка на ближайший `.onLinkTap`: его элемент и id бокса (слот
/// элемента переиспользуется — id сверяется). Обработчик — в боксе (`LinkTapBox`), не здесь: замыкание сделало бы
/// `EnvironmentValues` нетривиально копируемым — каждая его копия (`match`, `Text._reconcile`) стала бы retain/release,
/// +12% к `text 2k` build. Равенство — по полям: id постоянен на весь век элемента, так что пересборка родителя с новым
/// замыканием окружение не меняет и поддерево целиком не пересобирает. id 0 — по умолчанию, ничего.
struct OpenURLAction: Equatable, Sendable {
  var element: Int32 = ElementStore.none
  var id: UInt32 = 0
}

/// Слот окружения, который модификатор выдал своим детям. Живёт в боксе, а не в Element.env: match при
/// переиспользовании элемента пишет туда окружение родителя, и читать «свой» слот из этого поля нельзя.
class EnvironmentBox: ElementBox {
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
    var values = r.store.environments[Int(r.env)]
    values[keyPath: view.key] = view.value
    r.environment(e, values, created: created, content: view.content)
  }
}

extension Reconciler {
  /// Поддерево content элемента e под окружением values: слот — в EnvironmentBox элемента, при rebuild перезаписывается
  /// на месте.
  mutating func environment<C: View>(_ e: Int32, _ values: EnvironmentValues, created: Bool, content: C) {
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: EnvironmentBox.self)
    // Значения изменились → поддерево обязано пересобраться целиком, даже если его Equatable-view равны:
    // иначе @Environment-ссылки не перепривязываются (см. Reconciler.envChanged).
    let changed = !created && store.environments[Int(box.slot)] != values
    if created { box.slot = store.pushEnvironment(values) }
    else { store.environments[Int(box.slot)] = values }
    let saved = env
    env = box.slot
    if changed { envChanged += 1 }
    children(of: e) { $0.child(content) }
    if changed { envChanged -= 1 }
    env = saved
    finish(e)
  }
}

/// Бокс `.onLinkTap` (решение 5 плана 15): слот окружения, id на весь век элемента и обработчик из последнего rebuild.
final class LinkTapBox: EnvironmentBox {
  var id: UInt32 = 0
  var handler: @UIActor (String) -> Void = { _ in }
}

/// `.onLinkTap(perform:)`: `openURL` окружения — ссылка на свой бокс; значение окружения постоянно между пересборками,
/// новое замыкание пишется в бокс.
public struct _LinkTapModifier<Content: View>: PrimitiveView {
  let perform: @UIActor (String) -> Void
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { LinkTapBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: LinkTapBox.self)
    if created { box.id = r.store.issueID() }
    box.handler = view.perform
    var values = r.store.environments[Int(r.env)]
    values.openURL = OpenURLAction(element: e, id: box.id)
    r.environment(e, values, created: created, content: view.content)
  }
}

/// `.environment(model)`: объект окружения для поддерева. Как `_EnvironmentModifier`, но пишет в `objects`; другой
/// экземпляр пересобирает поддерево, тот же — нет (равенство — `===`).
public struct _EnvironmentObjectModifier<Content: View, T: AnyObject & Observable & Sendable>: PrimitiveView {
  let object: T
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { EnvironmentBox() }
    var values = r.store.environments[Int(r.env)]
    values.setObject(view.object)
    r.environment(e, values, created: created, content: view.content)
  }
}

extension View {
  public func environment<T: AnyObject & Observable & Sendable>(_ object: T) -> _EnvironmentObjectModifier<Self, T> {
    .init(object: object, content: self)
  }
  public func environment<T>(_ key: WritableKeyPath<EnvironmentValues, T>, _ value: T) -> _EnvironmentModifier<Self, T> {
    .init(key: key, value: value, content: self)
  }
  /// Тап по ссылке `Text` в поддереве зовёт action с целью ссылки (решение 5 плана 15); ближайший к ссылке побеждает.
  /// Без него ссылки для касаний — обычный текст. Не `.onOpenURL` SwiftUI (там — ссылки, открытые В приложение);
  /// аналог SwiftUI — `.environment(\.openURL, OpenURLAction { … })`, у которого обработчик получает `URL`, а не строку.
  public func onLinkTap(perform action: @escaping @UIActor (String) -> Void) -> _LinkTapModifier<Self> {
    .init(perform: action, content: self)
  }
}

/// Чтение окружения в body. Привязывается вместе с @State (снимок значений элемента на момент rebuild).
@propertyWrapper public struct Environment<Value>: _DynamicProperty {
  @UIActor final class Ref: DynamicRef {
    var values = EnvironmentValues()
    override func bind(_ b: inout PropertyBinder) { values = b.environment }
  }
  let ref = Ref()                        // первым: bind читает ссылку по офсету поля (решение 11)
  let key: KeyPath<EnvironmentValues, Value>?
  let object: ObjectIdentifier?          // не nil — объект окружения по типу (`Environment(Model.self)`)
  @UIActor public init(_ key: KeyPath<EnvironmentValues, Value>) { self.key = key; object = nil }
  @UIActor init(objectID: ObjectIdentifier) { key = nil; object = objectID }
  @UIActor public var wrappedValue: Value {
    if let key { return ref.values[keyPath: key] }
    if let o = ref.values.object(object!) { return o as! Value }
    if let none = Optional<AnyObject>.none as? Value { return none }
    preconditionFailure("Blink: нет объекта \(Value.self) в окружении — добавьте .environment(model) выше")
  }
  @UIActor public var _ref: DynamicRef { ref }
}

extension Environment {
  /// `@Environment(Model.self) var m: Model` — нет объекта в окружении: preconditionFailure.
  @UIActor public init(_ type: Value.Type) where Value: AnyObject & Observable & Sendable {
    self.init(objectID: ObjectIdentifier(type))
  }
  /// `@Environment(Model.self) var m: Model?` — нет объекта: nil.
  @UIActor public init<T: AnyObject & Observable & Sendable>(_ type: T.Type) where Value == T? {
    self.init(objectID: ObjectIdentifier(type))
  }
}
