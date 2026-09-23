/// Виртуализированный вертикальный список (спек §7, решение 5): элементы строятся только для окна строк вокруг
/// видимой части плюс prefetch по направлению прокрутки; высоты всех строк — в кэше (RowHeights), ещё не
/// построенные — по оценке. Строки окна сопоставляются по id, как в ForEach; ушедшая из окна строка удаляется вместе
/// со своим @State. Строкам лучше быть Equatable: сдвиг окна проходит по всем строкам окна.
public struct List<Data: RandomAccessCollection, ID: Hashable, Content: View>: PrimitiveView {
  public let data: Data
  let id: KeyPath<Data.Element, ID>
  let estimatedRowHeight: Float
  let row: (Data.Element) -> Content

  public init(_ data: Data, id: KeyPath<Data.Element, ID>, estimatedRowHeight: Float = 44,
              @ViewBuilder row: @escaping (Data.Element) -> Content) {
    self.data = data; self.id = id; self.estimatedRowHeight = estimatedRowHeight; self.row = row
  }
  public init(_ data: Data, estimatedRowHeight: Float = 44, @ViewBuilder row: @escaping (Data.Element) -> Content)
    where Data.Element: Identifiable, ID == Data.Element.ID {
    self.init(data, id: \.id, estimatedRowHeight: estimatedRowHeight, row: row)
  }
  public init(_ range: Range<Int>, estimatedRowHeight: Float = 44, @ViewBuilder row: @escaping (Int) -> Content)
    where Data == Range<Int>, ID == Int {
    self.init(range, id: \.self, estimatedRowHeight: estimatedRowHeight, row: row)
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .scroll) { ListBox(view) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: ListBox<Data, ID, Content>.self)
    box.view = view
    r.reconcileList(box, e)
  }
}

/// Обёртка строки: ровно одна нода на строку (.zstack, прижата к левому верхнему углу) — layout .list меряет и ставит
/// строки по нодам-детям, а view строки может дать и ноль, и несколько нод.
public struct _ListRow<Content: View>: PrimitiveView {
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .zstack, content: view.content)
  }
}

/// Бокс элемента List: значение view (для пересборки окна без родителя) и его .list-нода.
final class ListBox<Data: RandomAccessCollection, ID: Hashable, Content: View>: ElementBox {
  var view: List<Data, ID, Content>
  var list: Int32 = RenderTree.none
  init(_ v: List<Data, ID, Content>) { view = v }

  /// Scene помечает элемент, когда нужное окно строк разошлось с построенным (скролл, замер высот).
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    let saved = (r.parentNode, r.prevNode, r.env)
    r.parentNode = r.nearestNode(above: e)
    r.prevNode = r.nodeBefore(e)
    r.env = r.store.elements[Int(e)].env
    r.reconcileList(self, e)
    (r.parentNode, r.prevNode, r.env) = saved
  }
}

extension Reconciler {
  /// Тело List: scroll-нода элемента, под ней .list-нода, окно строк по tree.listRange, строки — ForEach по срезу
  /// данных в обёртках _ListRow.
  mutating func reconcileList<D: RandomAccessCollection, ID: Hashable, C: View>(_ box: ListBox<D, ID, C>, _ e: Int32) {
    let v = box.view
    let scroll = store.elements[Int(e)].node
    tree.setScroll(scroll, axis: .vertical)
    tree.setLayout(scroll, LayoutProps(flexGrow: 1))
    place(scroll)
    if box.list == RenderTree.none {
      box.list = tree.makeList(count: v.data.count, estimate: v.estimatedRowHeight)
      tree.appendChild(box.list, to: scroll)
    }
    tree.setListCount(box.list, v.data.count)
    let rows = tree.listRange(box.list)
    let lo = v.data.index(v.data.startIndex, offsetBy: rows.lowerBound)
    let hi = v.data.index(lo, offsetBy: rows.count)
    let row = v.row
    let saved = (parentNode, prevNode)
    parentNode = box.list; prevNode = RenderTree.none
    children(of: e) { r in r.child(ForEach(v.data[lo..<hi], id: v.id) { _ListRow(content: row($0)) }) }
    (parentNode, prevNode) = saved
    tree.setListWindow(box.list, first: rows.lowerBound, built: rows.count, owner: e)
    finish(e)
  }
}
