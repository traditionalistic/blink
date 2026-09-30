/// Список по идентичности (спек §8): дети сопоставляются по id, а не по позиции. Элемент без ноды.
public struct ForEach<Data: RandomAccessCollection, ID: Hashable, Content: View>: PrimitiveView {
  public let data: Data
  let id: KeyPath<Data.Element, ID>
  let content: (Data.Element) -> Content

  public init(_ data: Data, id: KeyPath<Data.Element, ID>, @ViewBuilder content: @escaping (Data.Element) -> Content) {
    self.data = data; self.id = id; self.content = content
  }
  public init(_ data: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) where Data.Element: Identifiable, ID == Data.Element.ID {
    self.init(data, id: \.id, content: content)
  }
  public init(_ range: Range<Int>, @ViewBuilder content: @escaping (Int) -> Content) where Data == Range<Int>, ID == Int {
    self.init(range, id: \.self, content: content)
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.forEach(view) }
}

/// ids прошлого прохода и словарь для перестановок (без AnyHashable; removeAll(keepingCapacity:)).
final class ForEachBox<ID: Hashable>: ElementBox {
  var ids: [ID] = []
  var index: [ID: Int32] = [:]
  /// Токены @Observable-чтений content по id строки (решение 3 плана 24).
  var rows = RowTokens<ID>()
  override func willFree() { rows.kill() }
}
