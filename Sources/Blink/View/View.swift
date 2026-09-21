/// Декларативный слой (спек §8). View изолированы на UIActor (решение 1): body, ViewBuilder и обёртки
/// свойств выполняются на акторе, task-local контекст не нужен.
@UIActor public protocol View {
  associatedtype Body: View
  @ViewBuilder var body: Body { get }
  /// Точка реконсиляции — не для пользователей. Примитивы и структурные view переопределяют;
  /// composite-view (с body) получают реализацию по умолчанию: элемент без ноды, body → дети.
  static func _reconcile(_ view: Self, _ r: inout Reconciler)
  /// Equatable-view, равная старой и не помеченная needsBuild, пропускает поддерево (спек §8).
  static func _isEqual(_ a: Self, _ b: Self) -> Bool
}

extension View {
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.composite(view) }
  public static func _isEqual(_ a: Self, _ b: Self) -> Bool { false }
}
extension View where Self: Equatable {
  public static func _isEqual(_ a: Self, _ b: Self) -> Bool { a == b }
}

extension Never: View {
  public var body: Never { fatalError("Never.body") }
}

/// Примитив или структурная view: тела нет, всё в _reconcile.
public protocol PrimitiveView: View where Body == Never {}
extension PrimitiveView {
  public var body: Never { fatalError("\(Self.self): примитив без body") }
}

/// Пустой блок builder'а. Занимает позицию элементом без ноды, чтобы сопоставление соседей не сдвигалось.
public struct EmptyView: PrimitiveView {
  public nonisolated init() {}
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: nil) { nil }
    r.finish(e)
  }
}

/// Несколько детей в блоке builder'а. Элемент без ноды; дети сопоставляются по позиции.
public struct TupleView<each T: View>: PrimitiveView {
  public let value: (repeat each T)
  public init(_ value: (repeat each T)) { self.value = value }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: nil) { nil }
    r.children(of: e) { r in
      for child in repeat each view.value { r.child(child) }
    }
    r.finish(e)
  }
}

/// if/else в builder'е. Смена ветки — новая идентичность поддерева (как в SwiftUI), даже если типы веток совпадают.
public struct _ConditionalContent<A: View, B: View>: PrimitiveView {
  enum Storage { case first(A), second(B) }
  let storage: Storage
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { nil }
    let isB: Bool
    if case .second = view.storage { isB = true } else { isB = false }
    if !created && r.store.elements[Int(e)].flags.contains(.branchB) != isB {
      r.removeChildren(of: e)
    }
    if isB { r.store.elements[Int(e)].flags.insert(.branchB) } else { r.store.elements[Int(e)].flags.remove(.branchB) }
    r.children(of: e) { r in
      switch view.storage {
      case .first(let a): r.child(a)
      case .second(let b): r.child(b)
      }
    }
    r.finish(e)
  }
}

/// `if` без else. nil → детей нет, старый ребёнок уходит как leftover.
extension Optional: View where Wrapped: View {
  public var body: Never { fatalError("Optional.body") }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: nil) { nil }
    r.children(of: e) { r in if let v = view { r.child(v) } }
    r.finish(e)
  }
}

@UIActor @resultBuilder public enum ViewBuilder {
  public static func buildBlock() -> EmptyView { EmptyView() }
  public static func buildBlock<V: View>(_ v: V) -> V { v }
  public static func buildBlock<each C: View>(_ c: repeat each C) -> TupleView<repeat each C> { TupleView((repeat each c)) }
  public static func buildEither<A: View, B: View>(first: A) -> _ConditionalContent<A, B> { .init(storage: .first(first)) }
  public static func buildEither<A: View, B: View>(second: B) -> _ConditionalContent<A, B> { .init(storage: .second(second)) }
  public static func buildOptional<V: View>(_ v: V?) -> V? { v }
  /// `if #available(...)` в блоке: ветка отдаётся как есть, идентичность поддерева не меняется.
  public static func buildLimitedAvailability<V: View>(_ v: V) -> V { v }
  public static func buildExpression<V: View>(_ v: V) -> V { v }
}
