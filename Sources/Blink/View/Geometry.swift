/// Геометрия view для `.onGeometryChange` (решение 7 плана 14): размер и рамка в координатах сцены (экрана host'а).
public struct GeometryProxy: Equatable, Sendable {
  public var frame: Rect
  public var size: SIMD2<Float> { frame.size }
  public init(frame: Rect) { self.frame = frame }
}

@UIActor class AnyGeometryObserver: PendingObserver {
  func evaluate(_ g: GeometryProxy) -> Bool { false }
}

/// Наблюдатель со значением T: первое значение — действие с old == new, дальше — на каждой смене.
@UIActor final class GeometryObserver<T: Equatable>: AnyGeometryObserver {
  var of: @UIActor (GeometryProxy) -> T
  var action: @UIActor (T, T) -> Void
  private var last: T?
  private var change: (T, T)?
  init(of: @escaping @UIActor (GeometryProxy) -> T, action: @escaping @UIActor (T, T) -> Void) { self.of = of; self.action = action }
  override func evaluate(_ g: GeometryProxy) -> Bool {
    let v = of(g)
    defer { last = v }
    if let old = last {
      guard old != v else { return false }
      change = (old, v)
    } else {
      change = (v, v)
    }
    return true
  }
  override func fire() {
    guard let (old, new) = change else { return }
    change = nil
    action(old, new)
  }
}

/// Бокс `.onGeometryChange`: наблюдатель и регистрация по ноде в SceneHooks; отписывается при удалении элемента.
@UIActor final class GeometryBox: ElementBox {
  var node: Int32 = RenderTree.none
  var observer: AnyGeometryObserver?
  weak var hooks: SceneHooks?
  override func willFree() { hooks?.geometry[node] = nil }
}

/// Нода .zstack с флагом watchesGeometry вокруг content (как обёртка жеста).
public struct _GeometryModifier<Content: View, T: Equatable>: PrimitiveView {
  let of: @UIActor (GeometryProxy) -> T
  let action: @UIActor (T, T) -> Void
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { GeometryBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: GeometryBox.self)
    let n = r.store.elements[Int(e)].node
    if let o = box.observer as? GeometryObserver<T> { o.of = view.of; o.action = view.action }
    else { box.observer = GeometryObserver(of: view.of, action: view.action) }
    if created {
      box.node = n
      box.hooks = r.hooks
      r.hooks?.geometry[n] = box
      r.tree.setWatchesGeometry(n, true)
    }
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Как `.onGeometryChange(for:of:action:)` у SwiftUI: of — выжимка из геометрии, action(old, new) — на первом значении
  /// (old == new) и на каждой смене, после commit'а. Рамка — в координатах сцены с учётом прокрутки. Действие, пишущее
  /// @State на каждом кадре прокрутки, пересобирает view каждый кадр — частые значения держите вне @State (класс в @State).
  public func onGeometryChange<T: Equatable>(for _: T.Type, of: @escaping @UIActor (GeometryProxy) -> T,
                                             action: @escaping @UIActor (T, T) -> Void) -> _GeometryModifier<Self, T> {
    .init(of: of, action: action, content: self)
  }
  public func onGeometryChange<T: Equatable>(for type: T.Type, of: @escaping @UIActor (GeometryProxy) -> T,
                                             action: @escaping @UIActor (T) -> Void) -> _GeometryModifier<Self, T> {
    onGeometryChange(for: type, of: of) { _, new in action(new) }
  }
}
