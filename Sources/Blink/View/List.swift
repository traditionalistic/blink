/// Виртуализированный вертикальный список (спек §7, решение 5): элементы строятся только для окна строк вокруг
/// видимой части плюс prefetch по направлению прокрутки; высоты всех строк — в кэше (RowHeights), ещё не
/// построенные — по оценке. Строки окна сопоставляются по id, как в ForEach; ушедшая из окна строка удаляется вместе
/// со своим @State. Строкам лучше быть Equatable: сдвиг окна проходит по всем строкам окна.
public struct List<Data: RandomAccessCollection, ID: Hashable, Content: View>: PrimitiveView {
  public let data: Data
  let id: KeyPath<Data.Element, ID>
  let estimatedRowHeight: Float
  let row: (Data.Element) -> Content
  var bottomAnchored = false
  var controller: ScrollController? = nil
  var watches: [_ScrollWatch] = []
  var refresh: (@UIActor () async -> Void)? = nil
  var targetBehavior: (any ScrollTargetBehavior)? = nil
  var indicatorVisibility: ScrollIndicatorVisibility = .automatic
  var disabled = false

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

  /// Как `.defaultScrollAnchor(.bottom)` у SwiftUI (решение 3 плана 13): список открывается внизу и остаётся прижатым к
  /// низу, пока пользователь у низа, — новые строки снизу сразу видны, клавиатура и растущий композер не закрывают
  /// последнюю; короткий контент — у низа экрана. Не у низа — видимые строки стоят на месте при любых вставках и
  /// замерах. Прочие значения — верх (как по умолчанию). Звать прямо на List.
  public func defaultScrollAnchor(_ anchor: UnitPoint) -> List {
    var l = self
    l.bottomAnchored = anchor.y >= 1
    return l
  }

  /// Программная прокрутка этого списка (решение 4 плана 13). Звать прямо на List.
  public func scrollController(_ c: ScrollController) -> List {
    var l = self
    l.controller = c
    return l
  }

  /// Как `.onScrollGeometryChange(for:of:action:)` у SwiftUI (решение 5 плана 13): of — выжимка из геометрии скролла,
  /// action(old, new) — после commit'а, в котором она сменилась (первое значение — точка отсчёта). Звать прямо на List.
  public func onScrollGeometryChange<T: Equatable>(for _: T.Type, of: @escaping @UIActor (ScrollGeometry) -> T,
                                                   action: @escaping @UIActor (T, T) -> Void) -> List {
    var l = self
    l.watches.append(.make(of, action))
    return l
  }

  /// Pull-to-refresh (как `.refreshable` у SwiftUI, решение 5 плана 13): спиннер UIRefreshControl, пока идёт action.
  public func refreshable(action: @escaping @UIActor () async -> Void) -> List {
    var l = self
    l.refresh = action
    return l
  }

  /// Как `.onScrollPhaseChange` у SwiftUI (решение 2 плана 19): action(old, new) — после commit'а, в котором фаза
  /// сменилась (первая — точка отсчёта). Звать прямо на List.
  public func onScrollPhaseChange(_ action: @escaping @UIActor (ScrollPhase, ScrollPhase) -> Void) -> List {
    onScrollGeometryChange(for: ScrollPhase.self, of: { $0.phase }, action: action)
  }

  /// Как `.scrollTargetBehavior(_:)` у SwiftUI (решение 2 плана 19): куда доедет список, отпущенный пальцем. `.paging`
  /// (решение 5 плана 16) — `isPagingEnabled` на всё зеркало: страница — высота своего видимого окна (viewport), а не
  /// строка — своего понятия `scrollTargetLayout`/якоря на элемент List не заводит (ревью задачи 4 плана 16, Important
  /// 1); кому нужен постраничный список «одна строка — одна страница», тому нужны строки высотой с viewport целиком.
  /// `.viewAligned` у List ничего не делает; свой тип — цель в координатах от верха строки 0. Звать прямо на List.
  public func scrollTargetBehavior(_ behavior: some ScrollTargetBehavior) -> List {
    var l = self
    l.targetBehavior = behavior
    return l
  }

  /// Как `.scrollIndicators(_:)` у SwiftUI (решение 5 плана 16): `.automatic` — поведение UIKit по умолчанию (видимые).
  /// Звать прямо на List.
  public func scrollIndicators(_ visibility: ScrollIndicatorVisibility) -> List {
    var l = self
    l.indicatorVisibility = visibility
    return l
  }

  /// Как `.scrollDisabled(_:)` у SwiftUI (решение 5 плана 16): выключает только прокрутку пальцем — программная
  /// (`ScrollController`) работает и под ним. Звать прямо на List.
  public func scrollDisabled(_ disabled: Bool) -> List {
    var l = self
    l.disabled = disabled
    return l
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .scroll) { ListBox(view) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: ListBox<Data, ID, Content>.self)
    box.view = view
    r.reconcileList(box, e)
  }
}

/// Обёртка строки: ровно одна нода на строку (.zstack, прижата к левому верхнему углу) — layout .list меряет и ставит
/// строки по нодам-детям, а view строки может дать и ноль, и несколько нод. Переход строки (решение 1 плана 19) едет на
/// этой ноде: `inserted` — id строки вставлен этим анимированным проходом; уход — Reconciler.freeNodes по listGhosts.
public struct _ListRow<Content: View>: PrimitiveView {
  let content: Content
  let inserted: Bool
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    // Внутренний _TransitionModifier свежей строки не срабатывает (её нода не разложена) — приход едет здесь.
    if created, view.inserted, let animation = r.animation, let t = r.rowTransition(e), !t.insertion.isIdentity {
      r.applyTransition(n, t.insertion, animation: nil)
      r.applyTransition(n, TransitionState(anchor: t.insertion.anchor), animation: animation)
    }
    r.finish(e)
  }
}

/// Бокс элемента List: значение view (для пересборки окна без родителя) и его .list-нода.
final class ListBox<Data: RandomAccessCollection, ID: Hashable, Content: View>: ScrollBox {
  var view: List<Data, ID, Content>
  var list: Int32 = RenderTree.none
  /// id всех строк на прошлой реконсиляции (решение 2 плана 13); пусто до первой.
  var ids: ContiguousArray<ID> = []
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
    var fresh = false
    if box.list == RenderTree.none {
      box.list = tree.makeList(count: 0, estimate: v.estimatedRowHeight)   // строки даёт syncRows первой сборки
      tree.appendChild(box.list, to: scroll)
      fresh = true
    }
    tree.setListAnchoring(box.list, bottom: v.bottomAnchored, fresh: fresh)
    let changes = syncRows(box)
    if let c = v.controller {
      let sid = tree.scroll(scroll).id
      if !c.isBound(to: box, scrollID: sid) {
        c.bind(scene: owner as? Scene, scrollID: sid, owner: box) { [weak box] id in
          guard let box, let id = id.base as? ID else { return nil }
          return box.ids.firstIndex(of: id)
        }
      }
    }
    box.configure(&self, scroll: scroll, watches: v.watches, refresh: v.refresh,
                  behavior: v.targetBehavior, indicators: v.indicatorVisibility, disabled: v.disabled)
    let rows = tree.listRange(box.list)
    let lo = v.data.index(v.data.startIndex, offsetBy: rows.lowerBound)
    let hi = v.data.index(lo, offsetBy: rows.count)
    let row = v.row, key = v.id, inserted = changes?.inserted
    let ghosts = listGhosts.count
    if let removed = changes?.removed, !removed.isEmpty { collectListGhosts(e, removed) }
    let saved = (parentNode, prevNode)
    parentNode = box.list; prevNode = RenderTree.none
    children(of: e) { r in
      r.child(ForEach(v.data[lo..<hi], id: key) {
        _ListRow(content: row($0), inserted: inserted?.contains($0[keyPath: key]) == true)
      })
    }
    (parentNode, prevNode) = saved
    if listGhosts.count > ghosts { listGhosts.removeLast(listGhosts.count - ghosts) }
    tree.setListWindow(box.list, first: rows.lowerBound, built: rows.count, owner: e)
    finish(e)
  }

  /// Элементы строк окна с удалёнными id → listGhosts (решение 1 плана 19): дети элемента ForEach идут по порядку его ids.
  private mutating func collectListGhosts<ID: Hashable>(_ e: Int32, _ removed: Set<ID>) {
    let f = store.elements[Int(e)].firstChild
    guard f != ElementStore.none, let box = store.boxes[Int(f)] as? ForEachBox<ID> else { return }
    var c = store.elements[Int(f)].firstChild, i = 0
    while c != ElementStore.none && i < box.ids.count {
      if removed.contains(box.ids[i]) { listGhosts.append(c) }
      c = store.elements[Int(c)].nextSibling
      i += 1
    }
  }

  /// Высоты строк за их id (решение 2 плана 13). Те же число, первый и последний id — данные прежние (ponytail:
  /// перестановка внутри при тех же краях и числе не замечается — высоты остаются по местам; апгрейд — версия данных от
  /// вызывающего). Иначе: подгрузка сверху (прежние данные — хвост новых) — k оценок в начало, origin — вниз на k;
  /// дописка снизу (прежние — голова новых) — оценки в хвост; прочее — высоты по словарю id, origin — за своей строкой
  /// (удалена — ближайшая следующая уцелевшая; не уцелело ни одной — данные заменены целиком, origin и якорь — строка 0,
  /// решение M5 финальной волны плана 13; решение R3 доводки плана 13 добавляет: строка «в ожидании» анимированной
  /// прокрутки снимается — целилась в прежние id, которых больше нет, — и список снова открывается у своего края, как
  /// свежий).
  /// Под анимацией у разложенного List (решение 1 плана 19) id сравниваются целиком — без короткого пути «те же число и
  /// края», дописка и подгрузка — тоже целиком; до смены строк записывается FLIP окна (не под Reduce Motion), а в ответе —
  /// вставленные и удалённые id: дописка снизу — новый хвост, подгрузка сверху — новая голова, прочее — по словарям. nil —
  /// без анимации или данные те же.
  mutating func syncRows<D: RandomAccessCollection, ID: Hashable, C: View>(
    _ box: ListBox<D, ID, C>
  ) -> (inserted: Set<ID>, removed: Set<ID>)? {
    let data = box.view.data, key = box.view.id
    let n = data.count, old = box.ids, m = old.count
    let flip = tree.nodes[Int(box.list)].flags.contains(.laidOut) ? animation : nil
    if m == n && flip == nil {
      if n == 0 { return nil }
      if data[data.startIndex][keyPath: key] == old[0],
         data[data.index(data.startIndex, offsetBy: n - 1)][keyPath: key] == old[n - 1] { return nil }
    }
    var ids = ContiguousArray<ID>()
    ids.reserveCapacity(n)
    for d in data { ids.append(d[keyPath: key]) }
    if flip != nil && ids == old { return nil }
    box.ids = ids
    if let flip, !store.environments[Int(env)].accessibilityReduceMotion {
      tree.recordLayoutAnimation(box.list, animation: flip, time: time)      // origin'ы строк — до смены высот и origin
    }
    let animated = flip != nil
    if m == 0 {                                                               // первая сборка
      tree.setListCount(box.list, n)
      return animated ? (Set(ids), []) : nil
    }
    if n > m, ids[n - m] == old[0], ids[n - 1] == old[m - 1], !animated || ids[(n - m)...].elementsEqual(old) {
      tree.insertListRowsFront(box.list, count: n - m)                        // подгрузка сверху
      return animated ? (Set(ids[..<(n - m)]), []) : nil
    }
    if n > m, ids[0] == old[0], ids[m - 1] == old[m - 1], !animated || ids[..<m].elementsEqual(old) {
      tree.setListCount(box.list, n)                                          // дописка снизу
      return animated ? (Set(ids[m...]), []) : nil
    }
    var oldIndex = [ID: Int](minimumCapacity: m), newIndex = [ID: Int](minimumCapacity: n)
    var j = 0
    while j < m { oldIndex[old[j]] = j; j += 1 }
    j = 0
    while j < n { newIndex[ids[j]] = j; j += 1 }
    let prev = tree.list(box.list).heights
    var h = ContiguousArray<Float>(repeating: prev.estimate, count: n)
    var survived = false
    var inserted = Set<ID>(), removed = Set<ID>()
    j = 0
    while j < n {
      if let k = oldIndex[ids[j]] {
        h[j] = prev.heights[k]; survived = true
      } else if animated {
        inserted.insert(ids[j])
      }
      j += 1
    }
    j = 0
    while animated && j < m {
      if newIndex[old[j]] == nil { removed.insert(old[j]) }
      j += 1
    }
    tree.setListRows(box.list, heights: h) { row in
      guard survived else { return 0 }
      var k = Int(row)
      while k < m {
        if let to = newIndex[old[k]] { return Int32(to) }
        k += 1
      }
      return Int32(n)
    }
    if !survived {
      // Решение R3 доводки плана 13: ни один старый id не уцелел (origin/anchorRow уже 0 — remap выше вернул его
      // всем). Оставшаяся анимированная прокрутка целилась в прежнюю строку — её больше нет, снимаем без перезапроса
      // к строке 0; открываемся у своего края, как только что созданный список (fresh: true у setListAnchoring не
      // про «создан», а про «встать к краю» — тот же путь, что и у первой сборки).
      tree.setListPending(box.list, row: -1, anchorY: 0)
      tree.setListAnchoring(box.list, bottom: box.view.bottomAnchored, fresh: true)
    }
    return animated ? (inserted, removed) : nil
  }
}
