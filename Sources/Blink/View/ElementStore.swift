import Synchronization
import Observation


/// Dirty-состояние элемента: тот же инвариант, что у NodeFlags — помечен ⇒ помечены все предки,
/// снимает флаги только Reconciler.
@frozen public struct ElementFlags: OptionSet, Sendable {
  public var rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let needsBuild    = ElementFlags(rawValue: 1)   // body этого элемента пересчитать
  public static let hasDirtyChild = ElementFlags(rawValue: 2)   // в поддереве есть needsBuild
  public static let branchB       = ElementFlags(rawValue: 8)   // _ConditionalContent: активна ветка else
  public static let dirty: ElementFlags = [.needsBuild, .hasDirtyChild]
}

/// Узел Element-дерева (спек §8): тип view (сопоставление по позиции), своя render-нода (или none у
/// структурных/composite), двусвязный список детей, dirty-флаги, окружение. 40 байт.
@frozen public struct Element: Sendable {
  public var typeID: ObjectIdentifier
  public var node: Int32
  public var parent: Int32 = ElementStore.none
  public var firstChild: Int32 = ElementStore.none
  public var lastChild: Int32 = ElementStore.none
  public var prevSibling: Int32 = ElementStore.none
  public var nextSibling: Int32 = ElementStore.none
  public var flags: ElementFlags = .needsBuild
  public var env: Int32
  public init(typeID: ObjectIdentifier, node: Int32, env: Int32) { self.typeID = typeID; self.node = node; self.env = env }
}

/// Класс на элемент есть только там, где нужно хранить значение view (composite: body и @State) или ids (ForEach).
/// Структурные view и примитивы боксов не имеют (кроме `Text` со ссылками — `TextLinksBox`).
@UIActor open class ElementBox {
  public nonisolated init() {}
  /// Пересобрать элемент по его сохранённому значению (после мутации @State). Реализует ViewBox (Reconciler.swift).
  func rebuild(_ r: inout Reconciler, element: Int32) { preconditionFailure("у элемента нет пересобираемого body") }
  /// Зовётся ElementStore.free перед тем, как бокс отпускается: слот элемента уходит во freeList и будет
  /// переиспользован, поэтому всё, что переживает бокс (StateBox в сбежавшем Binding), должно замолчать.
  func willFree() {}

  /// Токен @Observable-чтений элемента (решение 3 плана 24): его body (composite), содержимое TimelineView. Строки
  /// ForEach и поиск sticky-заголовка List — на своих токенах строк (RowTokens). Создаётся при первой подписке;
  /// ElementStore.free метит его мёртвым.
  var observation: ObservationToken?
  /// Сколько подписок поставлено за жизнь процесса (тесты и бенч: подписки не копятся на повторах содержимого).
  static var observationInstalls = 0

  /// onChange для withObservationTracking: Observation вычисляет его (и зовёт этот метод) только при чтениях, так что
  /// пересборка без чтений не аллоцирует. Вызов = подписка поставлена: токен взведён.
  func onObservableChange(_ owner: (any Invalidating)?, _ e: Int32) -> @Sendable () -> Void {
    if observation == nil { observation = ObservationToken(owner: owner, element: e) }
    return observation!.arm()
  }
}

/// Токен одной области подписки @Observable (решение 3 плана 24): StateBox без значения — запись в прочитанное свойство
/// идёт тем же путём, что запись @State (pending во время прохода, мёртвый слот), — и onChange, одно замыкание на весь
/// век токена. onChange идёт синхронно в willSet модели на пишущем потоке: на UIActor — сразу (withAnimation и
/// completion транзакции цепляются, как у @State), иначе — одной задачей на пачку записей (склейка по hopPending).
/// Поддерживаемый путь — модели, которые view читают на UIActor, пишутся на нём же. Запись с чужого потока — по
/// возможности: willSet приходит до сохранения значения, и commit, запущенный переходом, может прочесть старое;
/// поэтому переход просит у Scene ещё одну пересборку после ближайшего commit'а (Scene.recheck). Сохранение, которое
/// опоздает и на неё, потеряется до следующей записи.
@UIActor final class ObservationToken: Observable {
  nonisolated let box: StateBox
  private lazy var registrar = ObservationRegistrar()
  private var cancelling = false
  private lazy var onChange: @Sendable () -> Void = { @Sendable [weak self] in
    guard let self else { return }
    let token = self.box
    if UIActor.isCurrent {
      UIActor.assumeIsolated { if !self.cancelling { token.touch() } }
      return
    }
    guard !token.hopPending.exchange(true, ordering: .acquiringAndReleasing) else { return }
    Task { @UIActor in
      token.hopPending.store(false, ordering: .releasing)
      token.touch()
      (token.owner as? Scene)?.recheck(token)
    }
  }

  init(owner: (any Invalidating)?, element e: Int32) {
    box = StateBox((), element: e, owner: owner)
  }

  /// Своя наблюдаемая зависимость снимает предыдущую заменяемую подписку целиком, без инвалидации UI.
  /// Первая подписка поставлена до создания токена (нулевой путь без чтений): она живёт до записи модели.
  /// ponytail: не больше двух живых подписок на область — первая и текущая; прямой cancel API уберёт первую.
  func track<T>(_ apply: () -> T) -> T {
    cancelling = true
    registrar.withMutation(of: self, keyPath: \.cancelling) { cancelling = false }
    return withObservationTracking({
      registrar.access(self, keyPath: \.cancelling)
      return apply()
    }, onChange: arm())
  }

  /// Подписка поставлена: взвести токен.
  func arm() -> @Sendable () -> Void {
    box.armed = true
    ElementBox.observationInstalls += 1
    return onChange
  }
}

/// Токены строк по id (строки ForEach, чтения поиска sticky-заголовка List): у каждой строки одна область подписки,
/// поэтому «взведён» — про неё саму. Элемент токена — владелец (composite, List, TimelineView): запись в строку
/// пересобирает владельца, а при повторе без новых входов подписываются заново только строки со снятым токеном — одна
/// запись в строку ставит одну подписку, а не по одной на каждую строку окна. Пусто, пока строки ничего не читают.
@UIActor struct RowTokens<ID: Hashable> {
  private var tokens: [ID: ObservationToken] = [:]
  var isEmpty: Bool { tokens.isEmpty }
  func token(_ id: ID) -> ObservationToken? { tokens[id] }
  mutating func arm(_ id: ID, _ owner: (any Invalidating)?, _ e: Int32) -> @Sendable () -> Void {
    if let t = tokens[id] { return t.arm() }
    let t = ObservationToken(owner: owner, element: e)
    tokens[id] = t
    return t.arm()
  }
  /// id ушёл: его прежние подписки — мёртвый no-op, вернувшийся id подпишется новым токеном.
  mutating func drop(_ id: ID) { tokens.removeValue(forKey: id)?.box.markDead() }
  func kill() { for t in tokens.values { t.box.markDead() } }
}

/// Офсеты полей-обёрток (@State/@Environment) в значении view: одна запись на тип, заполняет
/// Reconciler.discover. Пустой список — динамических свойств нет.
struct PropertyLayout { var offsets: [Int] }

/// SoA-хранилище элементов. Живёт на UIActor (внутри Scene) и Sendable ровно по изоляции, а не по
/// содержимому: в boxes лежат классы (ViewBox со @State). Отсюда инвариант — ни одно хранимое свойство
/// не должно стать nonisolated: граф боксов обязан остаться на UIActor.
@UIActor public struct ElementStore {
  public nonisolated static let none: Int32 = -1

  public internal(set) var elements: ContiguousArray<Element> = []
  public internal(set) var boxes: ContiguousArray<ElementBox?> = []
  public internal(set) var environments: ContiguousArray<EnvironmentValues>   // 0 = по умолчанию
  public internal(set) var freeList: ContiguousArray<Int32> = []
  /// Слоты окружения удалённых модификаторов: pushEnvironment берёт оттуда, иначе таблица растёт вечно.
  var freeEnvironments: ContiguousArray<Int32> = []
  /// Офсеты полей-обёрток (@State/@Environment) в значении view: один Mirror на тип при первом bind,
  /// дальше Reconciler.bind читает DynamicRef по офсету. Пустой список — динамических свойств нет.
  var layouts: [ObjectIdentifier: PropertyLayout] = [:]
  /// Цели жестов по id (PaintProps.hitID, решение 7): Scene.handle находит обработчик. id не переиспользуются
  /// (UInt32 с переносом, 0 пропускается): событие, дошедшее до удалённой цели, просто теряется.
  var gestures: [UInt32: GestureBox] = [:]
  var nextGestureID: UInt32 = 0
  /// Владельцы полей ввода по id (план 25): правка из очереди сцены находит своего. id — из того же счётчика, что цели
  /// жестов, и тоже не переиспользуются: правка удалённого поля теряется, чужому полю не достаётся.
  var fields: [UInt32: TextFieldBox] = [:]

  public nonisolated init() { environments = [EnvironmentValues()] }
  /// Оболочка под swap в `Scene.withReconciler`: пустая таблица окружений не аллоцирует — проход build (пересборка по
  /// @State, кадр TimelineView) обходится без malloc. Реконсилировать в ней нельзя: слота окружения 0 нет.
  nonisolated init(shell: Void) { environments = [] }

  public var count: Int { elements.count - freeList.count }

  public mutating func make(typeID: ObjectIdentifier, node: Int32, box: ElementBox?, env: Int32) -> Int32 {
    let e = Element(typeID: typeID, node: node, env: env)
    if let slot = freeList.popLast() {
      elements[Int(slot)] = e; boxes[Int(slot)] = box
      return slot
    }
    elements.append(e); boxes.append(box)
    return Int32(elements.count - 1)
  }

  /// Вставка после prev (none → в начало). parent == none — корень, списка нет.
  /// В отличие от RenderTree.insertChild dirty-флаги вверх не идут: флаги элемента означают запрошенную
  /// пользователем пересборку (markNeedsBuild), а новый элемент реконсилируется тем же проходом и гасится
  /// Reconciler.finish — вместе с каждым предком, через который этот проход прошёл.
  public mutating func insertChild(_ child: Int32, into parent: Int32, after prev: Int32) {
    let c = Int(child)
    precondition(elements[c].parent == ElementStore.none, "элемент \(child) уже в дереве")
    precondition(child != parent, "элемент \(child) не может быть своим ребёнком")
    guard parent != ElementStore.none else { return }
    let p = Int(parent)
    elements[c].parent = parent
    elements[c].prevSibling = prev
    let next: Int32
    if prev == ElementStore.none {
      next = elements[p].firstChild
      elements[p].firstChild = child
    } else {
      next = elements[Int(prev)].nextSibling
      elements[Int(prev)].nextSibling = child
    }
    elements[c].nextSibling = next
    if next == ElementStore.none { elements[p].lastChild = child } else { elements[Int(next)].prevSibling = child }
  }

  /// Отцепить поддерево (слоты целы). O(1).
  public mutating func detach(_ i: Int32) {
    let n = Int(i)
    let parent = elements[n].parent
    guard parent != ElementStore.none else { return }
    let p = Int(parent)
    let prev = elements[n].prevSibling, next = elements[n].nextSibling
    if prev == ElementStore.none { elements[p].firstChild = next } else { elements[Int(prev)].nextSibling = next }
    if next == ElementStore.none { elements[p].lastChild = prev } else { elements[Int(next)].prevSibling = prev }
    elements[n].parent = ElementStore.none
    elements[n].prevSibling = ElementStore.none
    elements[n].nextSibling = ElementStore.none
  }

  /// Отцепить и освободить поддерево (дети раньше родителя, боксы отпускаются). Render-ноды — забота Reconciler.
  public mutating func remove(_ i: Int32) {
    detach(i)
    free(i)
  }

  private mutating func free(_ i: Int32) {
    let n = Int(i)
    var c = elements[n].firstChild
    while c != ElementStore.none { let next = elements[Int(c)].nextSibling; free(c); c = next }
    elements[n] = Element(typeID: ObjectIdentifier(Never.self), node: RenderTree.none, env: 0)
    elements[n].flags = []
    if let b = boxes[n] {
      b.observation?.box.markDead()
      b.willFree()
      // Динамические касты только здесь: удаление элемента — путь структурных изменений, не горячий.
      switch b {
      case let env as EnvironmentBox: freeEnvironments.append(env.slot)
      case let g as GestureBox: gestures[g.id] = nil
      case let t as TextLinksBox: for g in t.links { gestures[g.id] = nil }
      case let a as AccessibilityActionBox: for g in a.actions { gestures[g.id] = nil }
      case let f as TextFieldBox: fields[f.field] = nil
      default: break
      }
    }
    boxes[n] = nil
    freeList.append(i)
  }

  /// needsBuild на элементе, hasDirtyChild вверх; стоп на первом уже помеченном предке.
  public mutating func markNeedsBuild(_ i: Int32) {
    elements[Int(i)].flags.insert(.needsBuild)
    var p = elements[Int(i)].parent
    while p != ElementStore.none {
      let n = Int(p)
      if elements[n].flags.contains(.hasDirtyChild) { return }
      elements[n].flags.insert(.hasDirtyChild)
      p = elements[n].parent
    }
  }

  public func isDirty(_ i: Int32) -> Bool { !elements[Int(i)].flags.isDisjoint(with: .dirty) }

  /// Выдать боксу id цели и записать его в реестр (при создании элемента-модификатора жеста).
  mutating func register(_ g: GestureBox) {
    g.id = issueID()
    gestures[g.id] = g
  }

  /// Выдать владельцу поля id и записать его в реестр (при создании элемента поля ввода).
  mutating func register(_ f: TextFieldBox) {
    f.field = issueID()
    fields[f.field] = f
  }

  /// Следующий id счётчика целей (0 пропускается): цели жестов, боксы `.onLinkTap`, поля ввода.
  mutating func issueID() -> UInt32 {
    nextGestureID &+= 1
    if nextGestureID == 0 { nextGestureID = 1 }
    return nextGestureID
  }

  public mutating func pushEnvironment(_ v: EnvironmentValues) -> Int32 {
    if let slot = freeEnvironments.popLast() {
      environments[Int(slot)] = v
      return slot
    }
    environments.append(v)
    return Int32(environments.count - 1)
  }

  /// Не для горячего пути (аллоцирует).
  public func children(of i: Int32) -> [Int32] {
    var out: [Int32] = []
    var c = elements[Int(i)].firstChild
    while c != ElementStore.none { out.append(c); c = elements[Int(c)].nextSibling }
    return out
  }
}
