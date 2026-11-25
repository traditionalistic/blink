import Observation

/// Офсет i-го stored-свойства структуры — рантайм-вызов, которым пользуется сам Mirror
/// (swift_reflectionMirror_recursiveChildOffset, ABI-стабилен с Swift 5.0). Индекс совпадает с индексом ребёнка Mirror.
@_silgen_name("swift_reflectionMirror_recursiveChildOffset")
private func _childOffset(_ type: Any.Type, index: Int) -> Int

/// Один проход реконсиляции (спек §2, §8): чистая функция над (ElementStore, RenderTree) через inout.
/// Курсор элементов: parentElement — чьих детей сопоставляем, prevElement — последний сопоставленный,
/// cursor — следующий старый ребёнок для пробы по позиции. Курсор нод: parentNode — под какую render-ноду
/// ставим ноды, prevNode — после какой. Неизменённая нода, стоящая на месте, стоит O(1).
@UIActor public struct Reconciler {
  public var store: ElementStore
  public var tree = RenderTree()
  public internal(set) var rootElement: Int32 = ElementStore.none
  var rootNode: Int32 = RenderTree.none
  // Reading an unowned field can copy its enclosing struct. Keep the pass's owner in a small value.
  private struct OwnerRef {
    unowned let value: (any Invalidating)?
  }
  private let ownerRef: OwnerRef
  /// Кому StateBox шлёт invalidate (Scene). nil в тестах чистой реконсиляции.
  var owner: (any Invalidating)? { ownerRef.value }

  var parentElement: Int32 = ElementStore.none
  var prevElement: Int32 = ElementStore.none
  var cursor: Int32 = ElementStore.none
  var parentNode: Int32 = RenderTree.none
  var prevNode: Int32 = RenderTree.none
  var env: Int32 = 0
  /// > 0 — внутри области, чьё окружение изменилось в этом проходе: Equatable-пропуск запрещён.
  var envChanged = 0
  /// Анимация текущей транзакции (решение 7 плана 6): изменения анимируемых свойств существующих нод едут к новым
  /// значениям; новые ноды появляются сразу. nil — без анимации.
  var animation: Animation?
  /// Время старта анимаций этого прохода (часы Scene).
  var time: Double = 0
  /// Неприменённые транзакции элементов: своя animation (включая nil) и группа ожидающего completion.
  var transactions: [Int32: (animation: Animation?, group: UInt32)] = [:]
  /// Острова сцены (решение 7 плана 7). nil — реконсиляция без Scene: остров в ней — ошибка программиста.
  var islands: IslandRegistry?
  /// Очередь отложенных действий сцены (решение 1 плана 13). nil — реконсиляция без Scene: onAppear не зовутся.
  var hooks: SceneHooks?
  /// Элементы `_ListRow` строк окна, чьи id удалены из данных этим анимированным проходом (решение 1 плана 19): их ноды
  /// уходят переходом строки призраками. Заполняет reconcileList только на время своего ForEach (стеком: у вложенного
  /// List — свой хвост).
  var listGhosts: ContiguousArray<Int32> = []
  /// Элемент, которому пишутся @Observable-чтения замыканий, что реконсиляция детей зовёт после body (content ForEach,
  /// строки List, решение 3 плана 24): composite на время детей своего body, List — строк окна, TimelineView — своего
  /// содержимого. none — вне их: ForEach хранит свои входы и сам становится владельцем чтений content.
  /// Для точечной пересборки одной строки читайте модель в body composite-строки.
  var observing: Int32 = ElementStore.none
  /// Элемент, чей бокс пересобирается сам, без новых входов (ListBox.rebuild — сдвиг окна или срабатывание,
  /// TimelineBox.rebuild — кадр или срабатывание): его области со взведённым токеном не подписываются заново. У каждой
  /// области свой токен (элемента — body/содержимое, строк — RowTokens), так что взведён — ровно про неё, а
  /// сработавшая область подпишется снова. Прочие (composite, List и TimelineView от родителя) — всегда с подпиской.
  var quiet: Int32 = ElementStore.none

  public init(owner: (any Invalidating)? = nil) { self.init(owner: owner, store: ElementStore()) }
  /// store — например, `ElementStore(shell:)` под swap (Scene.withReconciler).
  init(owner: (any Invalidating)?, store: ElementStore) { ownerRef = OwnerRef(value: owner); self.store = store }

  // MARK: - Вход

  /// Ставит/обновляет корневую view под render-нодой node. Тот же тип → обновление значения; другой → замена.
  /// environmentChanged — окружение корня сменилось (Scene.updateEnvironment): Equatable-пропуск запрещён во всём дереве.
  public mutating func setRoot<V: View>(_ v: V, under node: Int32, environmentChanged: Bool = false) {
    rootNode = node
    parentElement = ElementStore.none; prevElement = ElementStore.none; cursor = rootElement
    parentNode = node; prevNode = RenderTree.none; env = 0
    envChanged = environmentChanged ? 1 : 0
    child(v)
    envChanged = 0
    rootElement = prevElement
    removeLeftovers()
  }

  /// Пересобирает только элементы с needsBuild (после мутаций @State); тела предков не пересчитываются.
  public mutating func rebuildDirty() {
    guard rootElement != ElementStore.none, store.isDirty(rootElement) else { return }
    if store.elements[Int(rootElement)].flags.contains(.needsBuild) {
      rebuildElement(rootElement)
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
        syncDirection(store.elements[Int(e)].node)
        return (e, false)
      }
      removeElement(e)
    }
    let n = kind.map { tree.makeNode($0) } ?? RenderTree.none
    syncDirection(n)
    let e = store.make(typeID: id, node: n, box: box(), env: env)
    // Слот мог достаться от удалённого элемента вместе с его транзакцией — в том числе от потомка, которого
    // ElementStore.free освободил пачкой, минуя removeElement. Новому элементу чужая анимация не положена.
    if !transactions.isEmpty { transactions.removeValue(forKey: e) }
    store.insertChild(e, into: parentElement, after: prevElement)
    prevElement = e
    return (e, true)
  }

  /// Направление окружения → флаг ноды (решение 2 плана 10); совпадает — ноду не трогаем. Флаг есть у всех нод, и у
  /// обёрток: их верхний левый угол в RTL — верхний правый.
  @inline(__always) mutating func syncDirection(_ n: Int32) {
    guard n != RenderTree.none else { return }
    let rtl = store.environments[Int(env)].layoutDirection == .rightToLeft
    if tree.nodes[Int(n)].flags.contains(.rightToLeft) != rtl { tree.setRightToLeft(n, rtl) }
  }

  /// Ставит ноду n под parentNode сразу после prevNode; переносит, только если она не там. Призраки уходящих нод
  /// (решение 2 плана 9) не в счёт: место n — после prevNode среди живых. Цикл — копия `RenderTree.live(_:)`
  /// намеренно: вызов `tree.live` отсюда утроил build в бенчмарке declarative 2k (0.097 → 0.291 мс, Release).
  mutating func place(_ n: Int32) {
    var expected = prevNode == RenderTree.none ? tree.nodes[Int(parentNode)].firstChild : tree.nodes[Int(prevNode)].nextSibling
    while expected != RenderTree.none && tree.nodes[Int(expected)].flags.contains(.ghost) {
      expected = tree.nodes[Int(expected)].nextSibling
    }
    if expected != n {
      // решение 5 плана 9; Reduce Motion (решение 5 плана 10) — соседи встают на места сразу
      if let animation, !store.environments[Int(env)].accessibilityReduceMotion {
        tree.recordLayoutAnimation(parentNode, animation: animation, time: time)
      }
      if tree.nodes[Int(n)].parent != RenderTree.none { tree.detachChild(n) }
      tree.insertChild(n, into: parentNode, after: prevNode)
    }
    prevNode = n
  }

  /// Лист сменил props, от которых зависит его размер (текст, размер символа), под анимацией прохода (задача 8 плана 21):
  /// FLIP его родителя, как в `place`, — соседи и строки List ниже едут от старых мест. Reduce Motion — встают сразу.
  /// Сам лист меняется скачком (число строк текста), как у SwiftUI без `.clipped()`.
  mutating func recordLeafResize() {
    if let animation, !store.environments[Int(env)].accessibilityReduceMotion {
      tree.recordLayoutAnimation(parentNode, animation: animation, time: time)
    }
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
  /// слоты элементов — во freeList. Транзакции удалённых здесь не трогаются: слот, который переиспользуют,
  /// чистит путь создания в match. Под анимацией прохода обёртка перехода уходит призраком (решение 3 плана 9).
  mutating func removeElement(_ e: Int32) {
    freeNodes(e)
    store.remove(e)
  }

  private mutating func freeNodes(_ e: Int32) {
    let n = store.elements[Int(e)].node
    if n != RenderTree.none {
      if let animation, tree.nodes[Int(n)].parent != RenderTree.none,
         !store.environments[Int(store.elements[Int(e)].env)].accessibilityReduceMotion {
        tree.recordLayoutAnimation(tree.nodes[Int(n)].parent, animation: animation, time: time)   // соседи съедут (FLIP)
      }
      // Уход с переходом (решение 3 плана 9): под анимацией прохода нода обёртки едет в removal и остаётся призраком;
      // строка List с удалённым id (решение 1 плана 19) — нода `_ListRow` с переходом строки. Приведение типа — только
      // под анимацией: окно List при прокрутке удаляет строки без неё.
      if let animation, let removal = (store.boxes[Int(e)] as? TransitionBox)?.transition.removal
           ?? (listGhosts.contains(e) ? rowTransition(e)?.removal : nil), !removal.isIdentity {
        applyTransition(n, removal, animation: animation)
        tree.beginRemoval(n)
      } else {
        tree.removeSubtree(n)
      }
      return
    }
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none { freeNodes(c); c = store.elements[Int(c)].nextSibling }
  }

  mutating func finish(_ e: Int32) { store.elements[Int(e)].flags.subtract(.dirty) }

  /// Применяет транзакцию элемента на время body (решение 7 плана 6, правило «ближайшая транзакция побеждает»):
  /// своя запись в transactions перекрывает animation, унаследованную из прохода; без своей записи — animation
  /// прохода как есть. Общий узел для rebuildElement (прямая пересборка по needsBuild) и composite (рекурсия
  /// изнутри body пересобираемого предка) — иначе транзакция ребёнка, до которого добрались через body
  /// родителя, а не напрямую, терялась бы. Применённая запись снимается: следующая пересборка того же элемента
  /// (setContent, затем мутация без withAnimation в том же ходе) идёт без неё.
  mutating func withTransaction(of e: Int32, _ body: (inout Reconciler) -> Void) {
    let saved = animation
    if !transactions.isEmpty, let t = transactions.removeValue(forKey: e) { animation = t.animation }
    body(&self)
    animation = saved
  }

  /// Пересобрать элемент через его бокс под анимацией его транзакции, если она была; вложенные — под ней же.
  mutating func rebuildElement(_ e: Int32) {
    withTransaction(of: e) { r in r.store.boxes[Int(e)]!.rebuild(&r, element: e) }
  }

  /// Props ноды: у только что созданной — сразу (появляется в конечном виде), у существующей — под анимацией прохода.
  mutating func setPaint(_ n: Int32, _ p: PaintProps, created: Bool) {
    tree.setPaint(n, p, animation: created ? nil : animation, time: time)
  }

  mutating func setLayout(_ n: Int32, _ l: LayoutProps, created: Bool) {
    tree.setLayout(n, l, animation: created ? nil : animation, time: time)
  }

  /// Состояние перехода на ноду обёртки (решение 3 плана 9): opacity — в paint, offset — смещение ноды, масштаб, якорь и
  /// сдвиг — её трансформ. animation nil — сразу. Состояние без масштаба якорь не трогает: уход `.opacity` посреди прихода
  /// `.scale(anchor: .topLeading)` иначе перенёс бы якорь доезжающего масштаба в центр — рамка прыгнула бы.
  mutating func applyTransition(_ n: Int32, _ s: TransitionState, animation: Animation?) {
    var p = tree.modelPaint(n)
    p.opacity = s.opacity
    tree.setPaint(n, p, animation: animation, time: time)
    tree.setOffset(n, s.offset, animation: animation, time: time)
    let anchor = s.scale == SIMD2(1, 1) ? tree.modelTransform(n).anchor : s.anchor
    tree.setTransform(n, Transform2D(scale: s.scale, anchor: anchor, translation: s.shift), animation: animation, time: time)
  }

  /// Переход строки List (решение 1 плана 19): бокс первого элемента с нодой вниз от `_ListRow` e (по первым детям сквозь
  /// элементы без нод) — самого внешнего модификатора содержимого строки; `.transition` глубже не в счёт, как правило
  /// внешнего модификатора плана 9. Уже под окружением строки (RTL, Reduce Motion — `_TransitionModifier`).
  func rowTransition(_ e: Int32) -> AnyTransition? {
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none {
      if store.elements[Int(c)].node != RenderTree.none { return (store.boxes[Int(c)] as? TransitionBox)?.transition }
      c = store.elements[Int(c)].firstChild
    }
    return nil
  }

  // MARK: - Примитивы

  /// Лист с нодой kind: props в ноду, нода на место. nil-props не пишутся вовсе — нода из makeNode
  /// уже создана со значениями по умолчанию, и запись была бы сравнением с самой собой.
  mutating func leaf<V: View>(_: V.Type, kind: NodeKind, layout: LayoutProps? = nil, paint: PaintProps? = nil) {
    let (e, created) = match(V.self, node: kind) { nil }
    let n = store.elements[Int(e)].node
    if let layout { setLayout(n, layout, created: created) }
    if let paint { setPaint(n, paint, created: created) }
    place(n)
    finish(e)
  }

  /// Paint с id градиента таблицы дерева (решение 4 плана 19): многоцветный или радиальный градиент view интернируется
  /// здесь — во время прохода дерево у Reconciler'а. nil — paint как есть (два цвета или без градиента).
  mutating func withGradient(_ p: PaintProps, _ gradient: _GradientEntry?) -> PaintProps {
    guard let gradient else { return p }
    var p = p
    p.gradient = tree.internGradient(gradient)
    return p
  }

  /// Контейнер с нодой kind: content ложится под неё.
  mutating func container<V: View, C: View>(_: V.Type, kind: NodeKind, layout: LayoutProps? = nil, paint: PaintProps? = nil, content: C) {
    let (e, created) = match(V.self, node: kind) { nil }
    let n = store.elements[Int(e)].node
    if let layout { setLayout(n, layout, created: created) }
    if let paint { setPaint(n, paint, created: created) }
    place(n)
    let saved = (parentNode, prevNode)
    parentNode = n; prevNode = RenderTree.none
    children(of: e) { $0.child(content) }
    (parentNode, prevNode) = saved
    finish(e)
  }

  /// Лист .text: props в side-массив (setText сравнивает и сбрасывает shaped), цвет — в paint.fill, ссылки спанов —
  /// цели жестов (textLinks, решение 5 плана 15; бокс только у текста со ссылками).
  mutating func text<V: View>(_: V.Type, _ props: TextProps, color: RGBA) {
    let (e, created) = match(V.self, node: .text) { nil }
    let n = store.elements[Int(e)].node
    let changed = tree.setText(n, props)
    if changed && !created { recordLeafResize() }
    if !props.spans.isEmpty || store.boxes[Int(e)] != nil { textLinks(e, n, props, walk: changed) }   // простой текст — мимо
    setPaint(n, PaintProps(fill: color), created: created)
    place(n)
    finish(e)
  }

  /// Лист .image: payload = id | fit | fill | animated | template | fade. Шаблон (решение 3 плана 21) — `tint` задан: тон
  /// квада в paint.fill, как цвет текста (смена анимируется). `size` — собственный размер (символ) в `maxSize`
  /// layout-props ноды; nil — прежние бесконечные: картинка заполняет constraints. `fade` > 0 — `fadeIn` (с, решение 4
  /// плана 21).
  mutating func image<V: View>(_: V.Type, id: ImageID, fit: Bool, fill: Bool = false, animated: Bool = false,
                               tint: RGBA? = nil, size: SIMD2<Float>? = nil, fade: Double = 0) {
    let (e, created) = match(V.self, node: .image) { nil }
    let n = store.elements[Int(e)].node
    tree.setImage(n, id, fit: fit, fill: fill, animated: animated, template: tint != nil, fade: Float(fade))
    if let tint { setPaint(n, PaintProps(fill: tint), created: created) }
    let maxSize = size ?? SIMD2(.infinity, .infinity)
    if !created && tree.layoutProps[Int(n)].maxSize != maxSize { recordLeafResize() }
    tree.setLayout(n, LayoutProps(maxSize: maxSize))   // равные — не пишутся
    place(n)
    finish(e)
  }

  // MARK: - Composite

  /// View с body: элемент без ноды, ViewBox хранит значение и StateBox'ы (Task 5).
  /// Не needsBuild и _isEqual → body не вызывается; dirty-потомки пересобираются точечно.
  /// envChanged перебивает пропуск: под изменившимся окружением @Environment-ссылки надо перепривязать,
  /// а листья — переставить с новыми props. Грубо (пересобирается вся область, не только её читатели),
  /// зато без учёта того, кто какой ключ читает.
  /// Своя транзакция элемента (если есть) перекрывает animation прохода и здесь: сюда попадают не только
  /// needsBuild-элементы, до которых дошла своя rebuildElement, но и дети, пересобираемые изнутри body
  /// пересобираемого предка (не-Equatable view, envChanged) — без этого их withAnimation терялся бы.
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
      withTransaction(of: e) { r in r.rebuild(box, e) }
      return
    }
    rebuild(box, e)
  }

  /// Область @Observable — только вычисление body: вложенная область Observation сливает свои чтения во внешнюю, так что
  /// обёртка вокруг реконсиляции детей отдала бы родителю чтения вложенных composite. Замыкания детей, зовущиеся позже
  /// (content ForEach), подписываются через `observing`.
  mutating func rebuild<V: View>(_ box: ViewBox<V>, _ e: Int32) {
    bind(box, e)
    let body = Self.observe(e, quiet: quiet, box: box, owner: owner) { box.view.body }
    let saved = observing
    observing = e
    children(of: e) { r in r.child(body) }
    observing = saved
    finish(e)
  }

  /// apply под withObservationTracking: запись в прочитанное в нём @Observable-свойство → needsBuild элементу e (его бокс
  /// пересобирается сам: composite, List, TimelineView). Без чтений Observation не создаёт список доступа и не вычисляет
  /// onChange — ни одной аллокации. Вложенных областей apply не содержит: иначе их чтения достались бы и e.
  /// `e == quiet` и область взведена — apply без подписки: прежняя стоит.
  /// Новые входы заменяют подписку через наблюдаемую зависимость самого токена (ObservationToken.track).
  /// ponytail: первая, поставленная до ленивого создания токена, остаётся до записи модели; живых подписок ≤ 2 на
  /// область. Quiet-повторы сохраняют прежний read set: ветка по времени/прокрутке не подписывает новое свойство,
  /// пока не сработает прежняя подписка или не придут новые входы родителя. Апгрейд — прямой cancel API.
  static func observe<T>(_ e: Int32, quiet: Int32, box: ElementBox, owner: (any Invalidating)?, _ apply: () -> T) -> T {
    observe(e, quiet: quiet, token: box.observation, arm: box.onObservableChange(owner, e), apply)
  }

  /// Область с токеном строки (RowTokens): arm вычисляется лениво; пустой RowTokens не ищет id.
  /// В arm передавайте локальный owner: захват self.owner копирует весь Reconciler с ARC на каждую строку.
  static func observe<T>(_ e: Int32, quiet: Int32, token: @autoclosure () -> ObservationToken?,
                         arm: @autoclosure () -> @Sendable () -> Void, _ apply: () -> T) -> T {
    guard e != ElementStore.none else { return apply() }
    if let token = token() {
      if e == quiet && token.box.armed { return apply() }
      return token.track(apply)
    }
    return withObservationTracking(apply, onChange: arm())
  }

  /// Привязка @State/@Environment к боксам элемента по офсетам полей (решение 11): Mirror — один раз на тип
  /// (discover), дальше — чтение DynamicRef по офсету и bind. Тип без обёрток помечается в боксе и не платит ничего.
  mutating func bind<V: View>(_ box: ViewBox<V>, _ e: Int32) {
    guard box.hasDynamicProperties else { return }
    let tid = store.elements[Int(e)].typeID
    let layout = store.layouts[tid] ?? discover(box.view, tid)
    if layout.offsets.isEmpty { box.hasDynamicProperties = false; return }
    var b = PropertyBinder(element: e, owner: owner, boxes: box.states,
                           environment: store.environments[Int(store.elements[Int(e)].env)])
    box.states = []            // буфер уникален у binder'а: append без COW
    withUnsafePointer(to: box.view) { p in
      let raw = UnsafeRawPointer(p)
      var i = 0
      while i < layout.offsets.count {
        raw.load(fromByteOffset: layout.offsets[i], as: DynamicRef.self).bind(&b)
        i += 1
      }
    }
    box.states = b.boxes
  }

  /// Один Mirror на тип: дети-обёртки → офсеты полей. Проверка тождества сравнивает сырое слово по офсету
  /// с адресом _ref обёртки БЕЗ ретейна (raw.load as: UnsafeRawPointer, не DynamicRef) — офсет может указывать
  /// не на объект вовсе, и load(as: DynamicRef.self) до проверки удержал бы мусор как объект. Это ловит
  /// обёртку, у которой DynamicRef не первое stored-свойство. Вложенные обёртки (внутри других структур)
  /// не находятся — как и раньше с Mirror.
  private mutating func discover<V: View>(_ v: V, _ tid: ObjectIdentifier) -> PropertyLayout {
    precondition(!(V.self is AnyObject.Type), "\(V.self): View-класс не поддерживается (офсеты полей считаются для структур)")
    var offsets: [Int] = []
    withUnsafePointer(to: v) { p in
      let raw = UnsafeRawPointer(p)
      for (i, child) in Mirror(reflecting: v).children.enumerated() {
        guard let dp = child.value as? any _DynamicProperty else { continue }
        let off = _childOffset(V.self, index: i)
        precondition(raw.load(fromByteOffset: off, as: UnsafeRawPointer.self) == Unmanaged.passUnretained(dp._ref).toOpaque(),
                     "\(V.self): DynamicRef должен быть первым stored-свойством обёртки")
        offsets.append(off)
      }
    }
    let layout = PropertyLayout(offsets: offsets)
    store.layouts[tid] = layout
    return layout
  }

  /// Спуск по hasDirtyChild: needsBuild-элементы пересобираются через свой бокс, остальные не трогаются.
  mutating func descendDirty(_ e: Int32) {
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none {
      let next = store.elements[Int(c)].nextSibling
      let f = store.elements[Int(c)].flags
      if f.contains(.needsBuild) { rebuildElement(c) }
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
    let standalone = observing == ElementStore.none
    let (e, _) = match(ForEach<D, ID, C>.self, node: nil) {
      standalone ? RootForEachBox(v) : ForEachBox<ID>()
    }
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: ForEachBox<ID>.self)
    if standalone {
      unsafeDowncast(box, to: RootForEachBox<D, ID, C>.self).view = v
      withTransaction(of: e) { r in r.reconcileForEach(v, box, e) }
    } else { reconcileForEach(v, box, e) }
  }

  mutating func reconcileForEach<D: RandomAccessCollection, ID: Hashable, C: View>(
    _ v: ForEach<D, ID, C>, _ box: ForEachBox<ID>, _ e: Int32
  ) {
    let saved = (parentElement, prevElement, cursor)
    parentElement = e; prevElement = ElementStore.none; cursor = store.elements[Int(e)].firstChild

    var same = box.ids.count == v.data.count
    if same {
      var i = 0
      same = v.visit(v.data) { row in
        defer { i += 1 }
        return box.ids[i] == row[keyPath: v.id]
      }
    }
    let o = observing == ElementStore.none ? e : observing, owner = owner, quiet = quiet
    if same {
      var i = 0
      _ = v.visit(v.data) { d in
        child(Self.observe(o, quiet: quiet, token: box.rows.isEmpty ? nil : box.rows.token(box.ids[i]),
                           arm: box.rows.arm(box.ids[i], owner, o)) {
          v.content(d)
        })
        i += 1
        return true
      }
    } else {
      box.index.removeAll(keepingCapacity: true)
      var c = cursor, i = 0
      while c != ElementStore.none {
        let next = store.elements[Int(c)].nextSibling
        if i < box.ids.count, box.index[box.ids[i]] == nil { box.index[box.ids[i]] = c } else { removeElement(c) }
        i += 1; c = next
      }
      box.ids.removeAll(keepingCapacity: true)
      _ = v.visit(v.data) { d in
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
        child(Self.observe(o, quiet: quiet, token: box.rows.isEmpty ? nil : box.rows.token(id),
                           arm: box.rows.arm(id, owner, o)) { v.content(d) })
        if wasNew { cursor = store.elements[Int(prevElement)].nextSibling }   // восстановить позиционный курсор после вставки
        return true
      }
      // Сортировка перед удалением, а не `for (_, old) in box.index`: порядок обхода Dictionary зависит от
      // раскладки по бакетам, а она — не только от набора ключей, но и от истории capacity конкретного
      // экземпляра (removeAll(keepingCapacity:) её не сбрасывает). Тем же данными, тем же скриптом два разных
      // Scene с нуля (спек §2, replay-тест) на этой строке расходились: свободный слот, который достаётся новой
      // строке, зависел от порядка удаления старых, а тот — от Dictionary. Сортировка по слоту убирает
      // зависимость от этой раскладки (элементы этого прохода к этому моменту уже стоят в одном и том же
      // порядке в обоих запусках).
      // ponytail: sorted() аллоцирует массив на каждый проход со сменой id — то есть на каждый сдвиг окна List;
      // апгрейд — переиспользуемый scratch-буфер в ForEachBox вместо временного массива здесь.
      for old in box.index.values.sorted() { removeElement(old) }
      if !box.rows.isEmpty { for id in box.index.keys { box.rows.drop(id) } }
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

  /// Последняя render-нода в поддереве элемента в порядке документа (none, если нод нет). Дети — с конца по prevSibling:
  /// первая найденная нода и есть последняя, ForEach без своей ноды отдаёт ноду последнего ребёнка за шаг.
  /// ponytail: поддерево целиком без нод (пустые ForEach, группы из пустых) — O(поддерево); кэшировать в Element,
  /// если такие соседи у точечных пересборок станут горячими.
  func lastNode(of e: Int32) -> Int32 {
    let n = store.elements[Int(e)].node
    if n != RenderTree.none { return n }
    var c = store.elements[Int(e)].lastChild
    while c != ElementStore.none {
      let m = lastNode(of: c)
      if m != RenderTree.none { return m }
      c = store.elements[Int(c)].prevSibling
    }
    return RenderTree.none
  }
}

/// Бокс composite-элемента: значение view для точечного rebuild и StateBox'ы (Task 5).
final class ViewBox<V: View>: ElementBox {
  var view: V
  var states: [StateBox] = []
  var hasDynamicProperties = true    // false, если layout типа уже известен и пуст — тогда bind выходит сразу, Mirror не зовётся вовсе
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
