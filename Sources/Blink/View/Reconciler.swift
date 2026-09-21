/// Один проход реконсиляции (спек §2, §8): чистая функция над (ElementStore, RenderTree) через inout.
/// Курсор элементов: parentElement — чьих детей сопоставляем, prevElement — последний сопоставленный,
/// cursor — следующий старый ребёнок для пробы по позиции. Курсор нод: parentNode — под какую render-ноду
/// ставим ноды, prevNode — после какой. Неизменённая нода, стоящая на месте, стоит O(1).
@UIActor public struct Reconciler {
  public var store = ElementStore()
  public var tree = RenderTree()
  public internal(set) var rootElement: Int32 = ElementStore.none
  var rootNode: Int32 = RenderTree.none
  /// Кому StateBox шлёт invalidate (Scene). nil в тестах чистой реконсиляции.
  unowned let owner: (any Invalidating)?

  var parentElement: Int32 = ElementStore.none
  var prevElement: Int32 = ElementStore.none
  var cursor: Int32 = ElementStore.none
  var parentNode: Int32 = RenderTree.none
  var prevNode: Int32 = RenderTree.none
  var env: Int32 = 0
  /// > 0 — внутри области, чьё окружение изменилось в этом проходе: Equatable-пропуск запрещён.
  var envChanged = 0

  public init(owner: (any Invalidating)? = nil) { self.owner = owner }

  // MARK: - Вход

  /// Ставит/обновляет корневую view под render-нодой node. Тот же тип → обновление значения; другой → замена.
  public mutating func setRoot<V: View>(_ v: V, under node: Int32) {
    rootNode = node
    parentElement = ElementStore.none; prevElement = ElementStore.none; cursor = rootElement
    parentNode = node; prevNode = RenderTree.none; env = 0
    child(v)
    rootElement = prevElement
    removeLeftovers()
  }

  /// Пересобирает только элементы с needsBuild (после мутаций @State); тела предков не пересчитываются.
  public mutating func rebuildDirty() {
    guard rootElement != ElementStore.none, store.isDirty(rootElement) else { return }
    if store.elements[Int(rootElement)].flags.contains(.needsBuild) {
      store.boxes[Int(rootElement)]!.rebuild(&self, element: rootElement)
    } else {
      descendDirty(rootElement)
    }
  }

  // MARK: - Диспатч и сопоставление

  @inlinable public mutating func child<V: View>(_ v: V) { V._reconcile(v, &self) }

  /// Сопоставление по позиции и типу: на курсоре тот же тип → переиспользуем; иначе старый удаляем,
  /// новый создаём (с нодой kind, если задан) и вставляем после prevElement. Курсор сдвигается.
  mutating func match<V: View>(_: V.Type, node kind: NodeKind?, box: () -> ElementBox?) -> (element: Int32, created: Bool) {
    let id = ObjectIdentifier(V.self)
    if cursor != ElementStore.none {
      let e = cursor
      cursor = store.elements[Int(e)].nextSibling
      if store.elements[Int(e)].typeID == id {
        prevElement = e
        store.elements[Int(e)].env = env
        return (e, false)
      }
      removeElement(e)
    }
    let n = kind.map { tree.makeNode($0) } ?? RenderTree.none
    let e = store.make(typeID: id, node: n, box: box(), env: env)
    store.insertChild(e, into: parentElement, after: prevElement)
    prevElement = e
    return (e, true)
  }

  /// Ставит ноду n под parentNode сразу после prevNode; переносит, только если она не там.
  mutating func place(_ n: Int32) {
    let expected = prevNode == RenderTree.none ? tree.nodes[Int(parentNode)].firstChild : tree.nodes[Int(prevNode)].nextSibling
    if expected != n {
      if tree.nodes[Int(n)].parent != RenderTree.none { tree.detachChild(n) }
      tree.insertChild(n, into: parentNode, after: prevNode)
    }
    prevNode = n
  }

  /// Ставит на курсор все верхние render-ноды поддерева элемента (пропущенное поддерево могло переехать —
  /// ForEach переставляет элементы, а ноды двигает только place). Нода, уже стоящая на месте, стоит O(1).
  mutating func placeNodes(of e: Int32) {
    let n = store.elements[Int(e)].node
    if n != RenderTree.none { place(n); return }
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none { placeNodes(of: c); c = store.elements[Int(c)].nextSibling }
  }

  /// Дети элемента e: сохранить курсор, обойти body, удалить несопоставленных старых, восстановить курсор.
  mutating func children(of e: Int32, _ body: (inout Reconciler) -> Void) {
    let saved = (parentElement, prevElement, cursor)
    parentElement = e; prevElement = ElementStore.none; cursor = store.elements[Int(e)].firstChild
    body(&self)
    removeLeftovers()
    (parentElement, prevElement, cursor) = saved
  }

  mutating func removeLeftovers() {
    while cursor != ElementStore.none {
      let next = store.elements[Int(cursor)].nextSibling
      removeElement(cursor)
      cursor = next
    }
  }

  mutating func removeChildren(of e: Int32) {
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none { let next = store.elements[Int(c)].nextSibling; removeElement(c); c = next }
  }

  /// Удаляет элемент с поддеревом: верхние render-ноды поддерева — removeSubtree (родитель → needsLayout),
  /// слоты элементов — во freeList.
  mutating func removeElement(_ e: Int32) {
    freeNodes(e)
    store.remove(e)
  }

  private mutating func freeNodes(_ e: Int32) {
    let n = store.elements[Int(e)].node
    if n != RenderTree.none { tree.removeSubtree(n); return }
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none { freeNodes(c); c = store.elements[Int(c)].nextSibling }
  }

  mutating func finish(_ e: Int32) { store.elements[Int(e)].flags.subtract(.dirty) }

  // MARK: - Примитивы

  /// Лист с нодой kind: props в ноду, нода на место. nil-props не пишутся вовсе — нода из makeNode
  /// уже создана со значениями по умолчанию, и запись была бы сравнением с самой собой.
  mutating func leaf<V: View>(_: V.Type, kind: NodeKind, layout: LayoutProps? = nil, paint: PaintProps? = nil) {
    let (e, _) = match(V.self, node: kind) { nil }
    let n = store.elements[Int(e)].node
    if let layout { tree.setLayout(n, layout) }
    if let paint { tree.setPaint(n, paint) }
    place(n)
    finish(e)
  }

  /// Контейнер с нодой kind: content ложится под неё.
  mutating func container<V: View, C: View>(_: V.Type, kind: NodeKind, layout: LayoutProps? = nil, paint: PaintProps? = nil, content: C) {
    let (e, _) = match(V.self, node: kind) { nil }
    let n = store.elements[Int(e)].node
    if let layout { tree.setLayout(n, layout) }
    if let paint { tree.setPaint(n, paint) }
    place(n)
    let saved = (parentNode, prevNode)
    parentNode = n; prevNode = RenderTree.none
    children(of: e) { $0.child(content) }
    (parentNode, prevNode) = saved
    finish(e)
  }

  // MARK: - Composite

  /// View с body: элемент без ноды, ViewBox хранит значение и StateBox'ы (Task 5).
  /// Не needsBuild и _isEqual → body не вызывается; dirty-потомки пересобираются точечно.
  /// envChanged перебивает пропуск: под изменившимся окружением @Environment-ссылки надо перепривязать,
  /// а листья — переставить с новыми props. Грубо (пересобирается вся область, не только её читатели),
  /// зато без учёта того, кто какой ключ читает.
  public mutating func composite<V: View>(_ v: V) {
    let (e, created) = match(V.self, node: nil) { ViewBox(v) }
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: ViewBox<V>.self)
    if !created {
      let flags = store.elements[Int(e)].flags
      if !flags.contains(.needsBuild) && envChanged == 0 && V._isEqual(box.view, v) {
        if flags.contains(.hasDirtyChild) { descendDirty(e) }
        placeNodes(of: e)
        return
      }
      box.view = v
    }
    rebuild(box, e)
  }

  mutating func rebuild<V: View>(_ box: ViewBox<V>, _ e: Int32) {
    bind(box, e)
    children(of: e) { r in r.child(box.view.body) }
    finish(e)
  }

  /// Привязка @State/@Environment к боксам элемента через Mirror (решение 3). Тип без динамических
  /// свойств после первого прохода помечается, и Mirror для него больше не создаётся — сначала по боксу,
  /// затем по типу: новый бокс известного «пустого» типа Mirror не платит вовсе.
  mutating func bind<V: View>(_ box: ViewBox<V>, _ e: Int32) {
    guard box.hasDynamicProperties else { return }
    let tid = store.elements[Int(e)].typeID
    if store.reflects[tid] == false { box.hasDynamicProperties = false; return }
    var b = PropertyBinder(element: e, owner: owner, boxes: box.states,
                           environment: store.environments[Int(store.elements[Int(e)].env)])
    box.states = []            // буфер уникален у binder'а: append без COW
    var found = false
    for child in Mirror(reflecting: box.view).children {
      if let dp = child.value as? any _DynamicProperty { dp._bind(&b); found = true }
    }
    box.states = b.boxes
    box.hasDynamicProperties = found
    store.reflects[tid] = found
  }

  /// Спуск по hasDirtyChild: needsBuild-элементы пересобираются через свой бокс, остальные не трогаются.
  mutating func descendDirty(_ e: Int32) {
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none {
      let next = store.elements[Int(c)].nextSibling
      let f = store.elements[Int(c)].flags
      if f.contains(.needsBuild) { store.boxes[Int(c)]!.rebuild(&self, element: c) }
      else if f.contains(.hasDirtyChild) { descendDirty(c) }
      c = next
    }
    store.elements[Int(e)].flags.subtract(.hasDirtyChild)
  }

  // MARK: - ForEach

  /// Та же последовательность id → сопоставление по позиции без словаря. Иначе: словарь старых id → элемент,
  /// каждый существующий элемент переставляется на позицию курсора, новые создаются, не встретившиеся удаляются.
  /// Инвариант: `box.ids` — id актуальных детей элемента, по порядку; дубликаты и лишние старые дети,
  /// не попавшие в этот список, вычищаются при построении словаря.
  mutating func forEach<D: RandomAccessCollection, ID: Hashable, C: View>(_ v: ForEach<D, ID, C>) {
    let (e, _) = match(ForEach<D, ID, C>.self, node: nil) { ForEachBox<ID>() }
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: ForEachBox<ID>.self)
    let saved = (parentElement, prevElement, cursor)
    parentElement = e; prevElement = ElementStore.none; cursor = store.elements[Int(e)].firstChild

    var same = box.ids.count == v.data.count
    if same {
      var i = 0
      for d in v.data { if box.ids[i] != d[keyPath: v.id] { same = false; break }; i += 1 }
    }
    if same {
      for d in v.data { child(v.content(d)) }
    } else {
      box.index.removeAll(keepingCapacity: true)
      var c = cursor, i = 0
      while c != ElementStore.none {
        let next = store.elements[Int(c)].nextSibling
        if i < box.ids.count, box.index[box.ids[i]] == nil { box.index[box.ids[i]] = c } else { removeElement(c) }
        i += 1; c = next
      }
      box.ids.removeAll(keepingCapacity: true)
      for d in v.data {
        let id = d[keyPath: v.id]
        box.ids.append(id)
        var wasNew = false
        if let old = box.index.removeValue(forKey: id) {
          if old != cursor {                       // переставить старый элемент на позицию курсора
            store.detach(old)
            store.insertChild(old, into: e, after: prevElement)
          }
          cursor = old
        } else {
          cursor = ElementStore.none               // нового id не было: match создаст элемент после prevElement
          wasNew = true
        }
        child(v.content(d))
        if wasNew { cursor = store.elements[Int(prevElement)].nextSibling }   // восстановить позиционный курсор после вставки
      }
      for (_, old) in box.index { removeElement(old) }
      box.index.removeAll(keepingCapacity: true)
      cursor = ElementStore.none
    }
    removeLeftovers()
    (parentElement, prevElement, cursor) = saved
    finish(e)
  }

  // MARK: - Навигация по нодам (для точечного rebuild и пропусков)

  /// Ближайшая render-нода над элементом (или корневая).
  func nearestNode(above e: Int32) -> Int32 {
    var p = store.elements[Int(e)].parent
    while p != ElementStore.none {
      let n = store.elements[Int(p)].node
      if n != RenderTree.none { return n }
      p = store.elements[Int(p)].parent
    }
    return rootNode
  }

  /// Последняя render-нода перед элементом e под его parentNode (none — e первый). Идёт назад по prevSibling:
  /// обычно первый же сосед даёт ноду (O(1)); пустые соседи (EmptyView, ForEach без детей) — по шагу на каждого.
  func nodeBefore(_ e: Int32) -> Int32 {
    var x = e
    while true {
      var s = store.elements[Int(x)].prevSibling
      while s != ElementStore.none {
        let n = lastNode(of: s)
        if n != RenderTree.none { return n }
        s = store.elements[Int(s)].prevSibling
      }
      let p = store.elements[Int(x)].parent
      if p == ElementStore.none || store.elements[Int(p)].node != RenderTree.none { return RenderTree.none }
      x = p
    }
  }

  /// Последняя render-нода в поддереве элемента (none, если нод нет).
  /// ponytail: O(поддерево); кэшировать в Element, если пропуски Equatable-поддеревьев подорожают.
  func lastNode(of e: Int32) -> Int32 {
    let n = store.elements[Int(e)].node
    if n != RenderTree.none { return n }
    var last = RenderTree.none
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none {
      let m = lastNode(of: c)
      if m != RenderTree.none { last = m }
      c = store.elements[Int(c)].nextSibling
    }
    return last
  }
}

/// Бокс composite-элемента: значение view для точечного rebuild и StateBox'ы (Task 5).
final class ViewBox<V: View>: ElementBox {
  var view: V
  var states: [StateBox] = []
  var hasDynamicProperties = true    // после первого Mirror-прохода без динамических свойств → false, Mirror не зовём
  init(_ v: V) { view = v }
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    // env — такой же курсор прохода, как parentNode/prevNode: без него точечная пересборка
    // проштампует всё поддерево слотом 0, потеряв окружение .environment(...) над элементом.
    let saved = (r.parentNode, r.prevNode, r.env)
    r.parentNode = r.nearestNode(above: e)
    r.prevNode = r.nodeBefore(e)
    r.env = r.store.elements[Int(e)].env
    r.rebuild(self, e)
    (r.parentNode, r.prevNode, r.env) = saved
  }
  override func willFree() { for s in states { s.markDead() } }
}
