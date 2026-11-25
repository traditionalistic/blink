/// Виртуализированный вертикальный список (спек §7, решение 5): элементы строятся только для окна строк вокруг
/// видимой части плюс prefetch по направлению прокрутки; высоты всех строк — в кэше (RowHeights), ещё не
/// построенные — по оценке. Строки окна сопоставляются по id, как в ForEach; ушедшая из окна строка удаляется вместе
/// со своим @State. id должны быть уникальны, как в ForEach. Строкам лучше быть Equatable: сдвиг окна проходит по всем строкам окна.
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
  var bounce = ScrollBounceBehavior.automatic
  var handoff: Edge.Set = []
  var isHeader: ((Data.Element) -> Bool)? = nil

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

  /// Как `.scrollBounceBehavior(_:)` у SwiftUI (задача 6 подпроекта 21): резинка по оси самого скролла — `.basedOnSize`
  /// только когда контент больше контейнера. Звать прямо на List.
  public func scrollBounceBehavior(_ behavior: ScrollBounceBehavior) -> List {
    var l = self
    l.bounce = behavior
    return l
  }

  /// Отдача жеста у края (задача 6 подпроекта 21): у краёв `edges` (leading/trailing — логические), когда смещение у
  /// края (до 0.5 pt) и палец тянет наружу, прокрутка не начинается, если под пальцем есть объемлющая drag-цель
  /// (`.onDrag`) с осью скролла или без оси, — жест получает она: закрытие просмотра свайпом с первой страницы
  /// карусели, шторка у верха списка. Звать прямо на List.
  public func scrollEdgeHandoff(_ edges: Edge.Set = .all) -> List {
    var l = self
    l.handoff = edges
    return l
  }

  /// Липкие заголовки (решение 3 плана 19): строки, для которых header — true, прилипают к верху видимой части под
  /// барами, пока их обычное место выше; следующая выталкивает предыдущую. Текущий заголовок — последняя строка-заголовок
  /// не ниже строки у верха видимой части — List строит всегда, и вне окна строк. Звать прямо на List. Заголовок без
  /// своей цели пропускает касания к строкам под ним — добавьте `.contentShape()` (решение I2 финальной волны плана 19).
  public func stickyHeaders(where header: @escaping (Data.Element) -> Bool) -> List {
    var l = self
    l.isHeader = header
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
/// `sticky` — строка-заголовок `stickyHeaders(where:)` (решение 3 плана 19): флаг sticky на этой ноде.
public struct _ListRow<Content: View>: PrimitiveView {
  let content: Content
  let inserted: Bool
  let sticky: Bool
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setSticky(n, view.sticky)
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

/// Данные ForEach строк List со `stickyHeaders(where:)`: строки окна и перед ними — текущий липкий заголовок выше окна
/// (решение 3 плана 19). Один тип с заголовком и без: смена типа данных ForEach пересоздала бы все строки.
/// ponytail: ListBox.rebuild — метод дженерик-класса, ForEach в нём обходит данные неспециализированным кодом: элемент
/// ListWindow (как и Slice) стоит 3 malloc против 1 у SubSequence данных — +2 на строку окна при каждой пересборке окна.
/// Апгрейд — специализированный замыканием из List._reconcile путь пересборки (тогда 0 на строку у обоих).
struct ListWindow<Base: RandomAccessCollection>: RandomAccessCollection {
  let base: Base
  let sticky: Base.Index?
  let first: Base.Index
  let endIndex: Int
  var startIndex: Int { 0 }
  init(_ base: Base, sticky: Base.Index?, rows: Range<Base.Index>) {
    self.base = base; self.sticky = sticky; first = rows.lowerBound
    endIndex = (sticky == nil ? 0 : 1) + base.distance(from: rows.lowerBound, to: rows.upperBound)
  }
  subscript(i: Int) -> Base.Element {
    guard let sticky else { return base[base.index(first, offsetBy: i)] }
    return i == 0 ? base[sticky] : base[base.index(first, offsetBy: i - 1)]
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
  /// Токены чтений поиска sticky-заголовка по id строки (решение 3 плана 24).
  /// ponytail: токены всех когда-либо просмотренных/просканированных id живут до удаления List, включая далёкие и
  /// удалённые из data. Для фиксированных N — O(N), при churn id растут; модели не удерживаются. Апгрейд — очистка
  /// removed из syncRows и политика вытеснения дальних id, сохраняющая наблюдение поиска заголовков.
  var headers = RowTokens<ID>()
  override func willFree() { super.willFree(); headers.kill() }

  /// Без родителя: окно сдвинулось или сработала подписка строк — взведённые строки не подписываются заново
  /// (Reconciler.quiet).
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    let saved = (r.parentNode, r.prevNode, r.env, r.quiet)
    r.parentNode = r.nearestNode(above: e)
    r.prevNode = r.nodeBefore(e)
    r.env = r.store.elements[Int(e)].env
    r.quiet = e
    r.reconcileList(self, e)
    (r.parentNode, r.prevNode, r.env, r.quiet) = saved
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
                  behavior: v.targetBehavior, indicators: v.indicatorVisibility, disabled: v.disabled,
                  bounce: v.bounce, handoff: v.handoff)
    let rows = tree.listRange(box.list)
    let lo = v.data.index(v.data.startIndex, offsetBy: rows.lowerBound)
    let hi = v.data.index(lo, offsetBy: rows.count)
    // Текущий липкий заголовок (решение 3 плана 19): последняя строка-заголовок не ниже строки у верха видимой части; выше
    // окна — строится первой. Верен, пока верх — от него до следующего заголовка окна (stickyRows).
    // ponytail: поиск назад — O(длина секции) вызовов header на смену окна, до первого заголовка — O(строки у верха).
    // Апгрейд — кэш заголовков по версии данных.
    var sticky: D.Index? = nil
    var stickyRow = -1, stickyRows = 0..<Int32.max
    if let isHeader = v.isHeader, !rows.isEmpty {
      let owner = owner, quiet = quiet
      // Чтение строки — своя область с токеном id: вновь прочитанные (набор зависит от прокрутки) и сработавшие
      // строки подписываются, взведённые — нет.
      func header(_ k: D.Index) -> Bool {
        Self.observe(e, quiet: quiet, token: box.headers.isEmpty ? nil : box.headers.token(v.data[k][keyPath: v.id]),
                     arm: box.headers.arm(v.data[k][keyPath: v.id], owner, e)) { isHeader(v.data[k]) }
      }
      let top = min(tree.listTopRow(box.list), rows.upperBound - 1)
      let at = v.data.index(v.data.startIndex, offsetBy: top)
      var r = top, i = at
      while r >= 0 && !header(i) {
        r -= 1
        if r >= 0 { i = v.data.index(before: i) }
      }
      var next = top + 1, j = at
      while next < rows.upperBound {
        j = v.data.index(after: j)
        if header(j) { break }
        next += 1
      }
      stickyRows = Int32(max(r, 0))..<(next < rows.upperBound ? Int32(next) : .max)
      if r >= 0 && r < rows.lowerBound { sticky = i; stickyRow = r }
    }
    let row = v.row, key = v.id, inserted = changes?.inserted, isHeader = v.isHeader
    let ghosts = listGhosts.count
    if let removed = changes?.removed, !removed.isEmpty { collectListGhosts(e, removed) }
    let saved = (parentNode, prevNode, observing)
    parentNode = box.list; prevNode = RenderTree.none; observing = e      // строки окна подписывают List: окно сдвигается без родителя
    // Без `stickyHeaders(where:)` — прежний срез данных: ListWindow в неспециализированном ListBox.rebuild дороже (+2
    // malloc на строку окна). Смена наличия заголовков пересоздаёт строки, как смена типа view.
    children(of: e) { r in
      if let isHeader {
        r.child(ForEach(ListWindow(v.data, sticky: sticky, rows: lo..<hi), id: key) {
          _ListRow(content: row($0), inserted: inserted?.contains($0[keyPath: key]) == true, sticky: isHeader($0))
        })
      } else {
        r.child(ForEach(v.data[lo..<hi], id: key) {
          _ListRow(content: row($0), inserted: inserted?.contains($0[keyPath: key]) == true, sticky: false)
        })
      }
    }
    (parentNode, prevNode, observing) = saved
    if listGhosts.count > ghosts { listGhosts.removeLast(listGhosts.count - ghosts) }
    tree.setListWindow(box.list, first: rows.lowerBound, built: rows.count, owner: e, sticky: stickyRow,
                       stickyRows: stickyRows)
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
    if m == n {
      if n == 0 { return nil }
      if flip == nil {
        if data[data.startIndex][keyPath: key] == old[0],
           data[data.index(data.startIndex, offsetBy: n - 1)][keyPath: key] == old[n - 1] { return nil }
      } else {
        // Под анимацией — целиком, но без массива id (решение M4 финальной волны плана 19): пересборка тела с теми же
        // данными не аллоцирует.
        var d = data.startIndex, j = 0
        while j < n && data[d][keyPath: key] == old[j] { d = data.index(after: d); j += 1 }
        if j == n { return nil }
      }
    }
    let ids: ContiguousArray<ID>
    if D.self == [ID].self, key == (\ID.self as AnyKeyPath), let array = data as? [ID] {
      // Array already contains these IDs in order. Reuse its native storage.
      ids = ContiguousArray(array)
    } else {
      var projected = ContiguousArray<ID>()
      projected.reserveCapacity(n)
      for row in data { projected.append(row[keyPath: key]) }
      ids = projected
    }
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
