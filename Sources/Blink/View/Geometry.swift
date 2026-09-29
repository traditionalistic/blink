/// Геометрия view для `.onGeometryChange` (решение 7 плана 14): размер и рамка в координатах сцены (экрана host'а).
public struct GeometryProxy: Equatable, Sendable {
  public var frame: Rect
  public var size: SIMD2<Float> { frame.size }
  /// Видимая часть ближайшего скролла в координатах сцены (решение 7 плана 21, `GeometryItem.visible`).
  var visible = Rect.infinite
  public init(frame: Rect) { self.frame = frame }
  init(frame: Rect, visible: Rect) { self.frame = frame; self.visible = visible }

  /// Доля рамки в `visible`; по оси нулевого размера — 1, если рамка на отрезке видимой части, иначе 0.
  var visibleFraction: Float {
    let lo = pointwiseMax(frame.origin, visible.origin)
    let hi = pointwiseMin(frame.origin + frame.size, visible.origin + visible.size)
    var f: Float = 1
    for a in 0..<2 { f *= frame.size[a] > 0 ? max(0, hi[a] - lo[a]) / frame.size[a] : (hi[a] >= lo[a] ? 1 : 0) }
    return f
  }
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

  /// Как `.onScrollVisibilityChange(threshold:_:)` у SwiftUI iOS 18 (решение 7 плана 21): видна — доля рамки в видимой
  /// части ближайшего скролла (под объемлющими скроллами и экраном; вне скролла — в экране) не меньше threshold, при
  /// threshold ≤ 0 — больше нуля. Считается после publish, как `.onGeometryChange`: action — на смену; первый вызов —
  /// только когда видна; удаление view вызова не даёт. Строке List годится для автоплея: `.onAppear` у неё — за экран.
  /// ponytail: view, не дошедшая до snapshot (поддерево с opacity 0 или под пустым clip'ом дальше overscan в 2 экрана —
  /// строки окна List сюда не попадают), не пересчитывается и держит прежнее значение: прыжок ScrollView с обрезанной
  /// строкой на 2+ экрана false не даст. Апгрейд — считать наблюдателей без записи в кадре невидимыми.
  public func onScrollVisibilityChange(threshold: Double = 0.5,
                                       _ action: @escaping @UIActor (Bool) -> Void) -> _GeometryModifier<Self, Bool> {
    let t = Float(threshold)
    return onGeometryChange(for: Bool.self, of: { g in
      let f = g.visibleFraction
      return t > 0 ? f >= t : f > 0
    }) { old, new in if old != new || new { action(new) } }   // первое значение (old == new) — только true
  }
}

/// Наблюдатель усечения текста (решение 7 плана 21): значение пишет Scene после layout, действие — при разборе очереди.
@UIActor final class TruncationObserver: PendingObserver {
  var action: @UIActor (Bool) -> Void = { _ in }
  /// Последнее сообщённое значение; до первого — false: первым вызовом приходит только true.
  var truncated = false
  override func fire() { action(truncated) }
}

/// Бокс `.onTruncationChange`: элемент без ноды вокруг Text, наблюдатель — по ноде текста в SceneHooks; отписывается
/// при удалении элемента.
@UIActor final class TruncationBox: ElementBox {
  var node: Int32 = RenderTree.none
  let observer = TruncationObserver()
  weak var hooks: SceneHooks?
  override func willFree() { hooks?.truncation[node] = nil }
}

public struct _TruncationModifier: PrimitiveView {
  let action: @UIActor (Bool) -> Void
  let content: Text
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { TruncationBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: TruncationBox.self)
    box.observer.action = view.action
    r.children(of: e) { $0.child(view.content) }
    if created {
      box.node = r.store.elements[Int(r.store.elements[Int(e)].firstChild)].node   // нода Text — на всю жизнь элемента
      box.hooks = r.hooks
      r.hooks?.truncation[box.node] = box
    }
    r.finish(e)
  }
}

extension Text {
  /// Текст упёрся в `lineLimit` (решение 7 плана 21; у SwiftUI аналога нет): action(true/false) после commit'а, в
  /// котором сменилось; первый вызов — только true. Для кнопки «ещё» под свёрнутым описанием.
  public func onTruncationChange(_ action: @escaping @UIActor (Bool) -> Void) -> _TruncationModifier {
    .init(action: action, content: self)
  }
}
