/// Фокус нативного поля. Bool связывает одно поле, optional identity выбирает поле из группы.
@propertyWrapper public struct FocusState<Value: Hashable>: _DynamicProperty {
  @UIActor final class Ref: DynamicRef {
    let initial: Value
    var storage: Storage?

    init(_ initial: Value) { self.initial = initial }

    override func bind(_ b: inout PropertyBinder) {
      let box = b.box { Storage(initial) }
      let storage = box.value as! Storage
      storage.box = box
      self.storage = storage
    }
  }

  @UIActor final class Storage {
    struct WeakTarget { weak var value: FocusTarget? }
    weak var box: StateBox?
    let group = FocusTarget.issueID()
    let initial: Value
    var value: Value
    var owner: (field: UInt32, session: UInt64)?
    var revision: UInt64 = 0
    var links: [Value: WeakTarget] = [:]

    init(_ initial: Value) { self.initial = initial; value = initial }

    func request(_ value: Value) {
      guard value != self.value else { return }
      revision &+= 1
      owner = nil
      set(value)
    }

    func set(_ value: Value) {
      guard self.value != value else { return }
      self.value = value
      box?.set(self)
    }

    func target(_ expected: Value) -> FocusTarget {
      if let link = links[expected]?.value { return link }
      links = links.filter { $0.value.value != nil }
      let link = FocusTarget(group: group, state: { [weak self] in
        guard let self else { return (0, false) }
        return (revision, owner == nil && value == expected)
      }, update: { [weak self] field, session, focused, revision in
        guard let self, self.revision == revision, box?.element != nil,
              box?.element != ElementStore.none else { return }
        if focused, let session {
          owner = (field, session)
          set(expected)
        } else if owner?.field == field, session == nil || owner?.session == session, value == expected {
          owner = nil
          set(initial)
        }
      })
      links[expected] = WeakTarget(value: link)
      return link
    }
  }

  private let ref: Ref

  @UIActor public init() where Value == Bool { ref = Ref(false) }
  @UIActor public init<Identity>() where Value == Identity?, Identity: Hashable { ref = Ref(nil) }

  @UIActor public var wrappedValue: Value {
    get { ref.storage?.value ?? ref.initial }
    nonmutating set { ref.storage?.request(newValue) }
  }

  @UIActor public var _ref: DynamicRef { ref }
  @UIActor public var projectedValue: Binding { Binding(ref: ref) }

  public struct Binding {
    let ref: Ref
    @UIActor public var wrappedValue: Value {
      get { ref.storage?.value ?? ref.initial }
      nonmutating set { ref.storage?.request(newValue) }
    }

    @UIActor func target(_ value: Value) -> FocusTarget? { ref.storage?.target(value) }
  }
}

@UIActor final class FocusTarget: Equatable {
  private static var issued: UInt64 = 0
  static func issueID() -> UInt64 { issued &+= 1; return issued }
  nonisolated static func == (a: FocusTarget, b: FocusTarget) -> Bool { a === b }

  nonisolated let id: UInt64
  nonisolated let group: UInt64
  private let state: @UIActor () -> (revision: UInt64, wanted: Bool)
  let update: @UIActor (UInt32, UInt64?, Bool, UInt64) -> Void

  init(group: UInt64, state: @escaping @UIActor () -> (UInt64, Bool),
       update: @escaping @UIActor (UInt32, UInt64?, Bool, UInt64) -> Void) {
    id = Self.issueID()
    self.group = group
    self.state = state
    self.update = update
  }

  var request: FocusRequest {
    let (revision, wanted) = state()
    return FocusRequest(target: self, revision: revision, wanted: wanted)
  }
}

struct TextFocusEvent: Sendable {
  let field: UInt32
  let session: UInt64
  let focused: Bool
  let requests: [FocusRequest]
}

struct FocusRequest: Equatable, Sendable {
  let target: FocusTarget
  let revision: UInt64
  let wanted: Bool

  static func == (a: Self, b: Self) -> Bool {
    a.target === b.target && a.revision == b.revision && a.wanted == b.wanted
  }
}

enum FocusRequestsKey: EnvironmentKey { static let defaultValue: [FocusRequest] = [] }

public struct _FocusedModifier<Content: View>: PrimitiveView {
  let target: FocusTarget?
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { EnvironmentBox() }
    var values = r.store.environments[Int(r.env)]
    if let target = view.target {
      var requests = values[FocusRequestsKey.self]
      requests.append(target.request)
      values[FocusRequestsKey.self] = requests
    }
    r.environment(e, values, created: created, content: view.content)
  }
}

extension View {
  public func focused(_ binding: FocusState<Bool>.Binding) -> _FocusedModifier<Self> {
    _FocusedModifier(target: binding.target(true), content: self)
  }

  public func focused<Identity: Hashable>(_ binding: FocusState<Identity?>.Binding, equals value: Identity)
    -> _FocusedModifier<Self> {
    _FocusedModifier(target: binding.target(value), content: self)
  }
}
