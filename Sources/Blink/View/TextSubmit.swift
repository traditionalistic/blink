/// Подпись клавиши ввода. Не меняет тип события submit.
public enum SubmitLabel: Int, Sendable {
  case `return` = 0, go = 1, join = 3, next = 4, route = 5, search = 6, send = 7, done = 9, `continue` = 11
}

public struct SubmitTriggers: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let text = Self(rawValue: 1 << 0)
  public static let search = Self(rawValue: 1 << 1)
}

final class SubmitBox: EnvironmentBox, Equatable {
  var triggers: SubmitTriggers = .text
  var action: (@UIActor () -> Void)?
  nonisolated static func == (a: SubmitBox, b: SubmitBox) -> Bool { a === b }
  override func willFree() { action = nil }
}

enum SubmitHandlersKey: EnvironmentKey { static let defaultValue: [SubmitBox] = [] }

public struct _SubmitModifier<Content: View>: PrimitiveView {
  let triggers: SubmitTriggers
  let action: @UIActor () -> Void
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { SubmitBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: SubmitBox.self)
    box.triggers = view.triggers
    box.action = view.action
    var values = r.store.environments[Int(r.env)]
    var handlers = values[SubmitHandlersKey.self]
    handlers.append(box)
    values[SubmitHandlersKey.self] = handlers
    r.environment(e, values, created: created, content: view.content)
  }
}

public struct _SubmitScopeModifier<Content: View>: PrimitiveView {
  let blocking: Bool
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { EnvironmentBox() }
    var values = r.store.environments[Int(r.env)]
    if view.blocking { values[SubmitHandlersKey.self] = [] }
    r.environment(e, values, created: created, content: view.content)
  }
}

extension View {
  public func onSubmit(of triggers: SubmitTriggers = .text, _ action: @escaping @UIActor () -> Void)
    -> _SubmitModifier<Self> {
    _SubmitModifier(triggers: triggers, action: action, content: self)
  }

  public func submitScope(_ isBlocking: Bool = true) -> _SubmitScopeModifier<Self> {
    _SubmitScopeModifier(blocking: isBlocking, content: self)
  }

  /// Blink Send: передаёт текущий документ. При clearingText поле сразу готово для следующего черновика.
  public func onTapGesture(submitting binding: FocusState<Bool>.Binding, clearingText: Bool,
                           perform action: @escaping @UIActor (String) -> Void) -> _SubmitTapModifier<Self> {
    submitting(binding.target(true), clearingText: clearingText, action: action)
  }

  public func onTapGesture<Identity: Hashable>(submitting binding: FocusState<Identity?>.Binding,
                                              equals value: Identity, clearingText: Bool,
                                              perform action: @escaping @UIActor (String) -> Void)
    -> _SubmitTapModifier<Self> {
    submitting(binding.target(value), clearingText: clearingText, action: action)
  }

  private func submitting(_ target: FocusTarget?, clearingText: Bool, action: @escaping @UIActor (String) -> Void)
    -> _SubmitTapModifier<Self> {
    let activation = target.map { SubmitActivation(focus: $0, clears: clearingText) }
    return _SubmitTapModifier(activation: activation, action: action, content: self)
  }
}

final class SubmitGestureBox: GestureBox {
  let islands: IslandRegistry?
  private(set) var activation: SubmitActivation?
  var action: (@UIActor (String) -> Void)?

  init(_ islands: IslandRegistry?) { self.islands = islands }

  func update(_ activation: SubmitActivation?) {
    guard self.activation != activation else { return }
    self.activation = activation
    islands?.setSubmitActivation(activation, for: id)
  }

  override func willFree() { islands?.setSubmitActivation(nil, for: id) }
}

public struct _SubmitTapModifier<Content: View>: PrimitiveView {
  let activation: SubmitActivation?
  let action: @UIActor (String) -> Void
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let islands = r.islands
    let (e, created) = r.match(Self.self, node: .zstack) { SubmitGestureBox(islands) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: SubmitGestureBox.self)
    if created { r.store.register(box) }
    box.update(view.activation)
    box.action = view.action
    r.gestureTarget(e, id: box.id, mask: .tap, content: view.content, created: created)
  }
}

struct SubmitActivation: Equatable, Sendable {
  let focus: FocusTarget
  let clears: Bool
}

struct TextSubmission: Sendable {
  var field: UInt32
  var activation: Activation?

  struct Activation: Sendable {
    let gesture: UInt32
    let descriptor: SubmitActivation
    let session: UInt64
    let epoch: UInt64
    let seq: UInt64
    let basis: UInt64
  }
}
