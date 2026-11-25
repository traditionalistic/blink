/// Список по идентичности (спек §8): дети сопоставляются по id, а не по позиции. Элемент без ноды.
/// id должны быть уникальны в коллекции: одинаковые id не имеют независимой идентичности, состояния и подписок.
public struct ForEach<Data: RandomAccessCollection, ID: Hashable, Content: View>: PrimitiveView {
  public let data: Data
  @usableFromInline let id: KeyPath<Data.Element, ID>
  @usableFromInline let content: (Data.Element) -> Content

  // Specialize the traversal where the caller knows Data. Swift can allocate on each generic subscript read.
  @usableFromInline let visit: (Data, (Data.Element) -> Bool) -> Bool

  @inlinable public init(_ data: Data, id: KeyPath<Data.Element, ID>, @ViewBuilder content: @escaping (Data.Element) -> Content) {
    self.data = data; self.id = id; self.content = content
    visit = { data, next in data.allSatisfy(next) }
  }
  @inlinable public init(_ data: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) where Data.Element: Identifiable, ID == Data.Element.ID {
    self.init(data, id: \.id, content: content)
  }
  @inlinable public init(_ range: Range<Int>, @ViewBuilder content: @escaping (Int) -> Content) where Data == Range<Int>, ID == Int {
    self.init(range, id: \.self, content: content)
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.forEach(view) }
}

/// ids прошлого прохода и словарь для перестановок (без AnyHashable; removeAll(keepingCapacity:)).
class ForEachBox<ID: Hashable>: ElementBox {
  var ids: [ID] = []
  var index: [ID: Int32] = [:]
  /// Токены @Observable-чтений content по id строки (решение 3 плана 24).
  var rows = RowTokens<ID>()
  override func willFree() { rows.kill() }
}

/// Без composite/List/Timeline-владельца ForEach хранит собственные входы для пересборки по модели.
final class RootForEachBox<D: RandomAccessCollection, ID: Hashable, C: View>: ForEachBox<ID> {
  var view: ForEach<D, ID, C>
  init(_ view: ForEach<D, ID, C>) { self.view = view }
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    let saved = (r.parentNode, r.prevNode, r.env, r.quiet)
    r.parentNode = r.nearestNode(above: e)
    r.prevNode = r.nodeBefore(e)
    r.env = r.store.elements[Int(e)].env
    r.quiet = e
    r.reconcileForEach(view, self, e)
    (r.parentNode, r.prevNode, r.env, r.quiet) = saved
  }
}
