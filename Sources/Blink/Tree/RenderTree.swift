import Synchronization

@frozen public enum NodeKind: UInt8, Sendable {
  case free                    // слот во freeList
  case rect, spacer            // листья
  case text, image             // листья с payload: texts[payload] / ImageID (Task 6)
  case padding, frame          // один ребёнок (firstChild)
  case zstack, hstack, vstack  // контейнеры
  case scroll                  // стек по своей оси с прокруткой, payload → scrolls (Scroll.swift)
  case list                    // строки List: единственный ребёнок .scroll, payload → lists
  case island                  // лист: UIView поверх Metal (решение 7 плана 7), payload → id острова
  /// Эффект слоя (решение 2 плана 20): один ребёнок, раскладка как у .zstack, payload → effects. Последним: rawValue
  /// прежних случаев не сдвигаются.
  case effect
}

/// Dirty-состояние ноды. Инвариант: помечена нода ⇒ помечен каждый её предок — на нём стоит ранний выход
/// `markNeedsLayout`, поэтому снимать флаги имеет право только `layoutNode`, руками их не чистят.
/// `hasDirtyDescendant` значит и «свой layout этой ноды прогоняется заново» (layoutNode не берёт кэш ни при
/// одном из dirty-флагов), и «обойти детей обязательно».
/// `layout(root:constraints:)` на не-корне снимает флаги только в своём поддереве: предки остаются помеченными,
/// и следующий layout от корня пройдёт по ним — инвариант этим не ломается.
@frozen public struct NodeFlags: OptionSet, Sendable {
  public var rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }
  public static let needsLayout        = NodeFlags(rawValue: 1)
  public static let hasDirtyDescendant = NodeFlags(rawValue: 2)
  public static let laidOut            = NodeFlags(rawValue: 4)   // layoutCache и frames валидны
  /// У ноды есть записи в AnimationTable: presentation в массивах ≠ модели (решение 1). Сеттеры без этого флага и без
  /// анимации идут прежним быстрым путём.
  public static let animating          = NodeFlags(rawValue: 8)
  /// Уходящая нода (решение 2 плана 9): элемента уже нет, render-поддерево доигрывает переход ухода. Layout её
  /// пропускает, snapshot рисует без целей, accessibility и островов; осевшая — освобождается tick'ом.
  /// ponytail: раскладка призрака заморожена — его поддерево больше не раскладывается: анимации layout-свойств внутри
  /// призрака его не двигают (едут только paint, смещение и трансформ), а dirty-флаги под ним не снимаются и
  /// останавливают markNeedsLayout на самом призраке (инвариант флагов под ним не держится; живых потомков у призрака не
  /// бывает, так что layout туда не ходит). Апгрейд — раскладывать призрака по его последним constraints, если уходу
  /// понадобится анимировать размер.
  public static let ghost              = NodeFlags(rawValue: 16)
  /// Зеркальная раскладка детей (решение 2 плана 10): layout ставит их слева направо и отражает по ширине ноды.
  public static let rightToLeft        = NodeFlags(rawValue: 32)
  /// SnapshotBuilder пишет рамку ноды в `geometry` (решение 7 плана 14).
  public static let watchesGeometry    = NodeFlags(rawValue: 64)
  /// `.allowsHitTesting(false)` (решение 8 плана 14): поддерево без hit-op'ов, острова и скроллы без касаний.
  public static let noHits             = NodeFlags(rawValue: 128)
  /// Липкий заголовок (решение 3 плана 19): в ближайшем вертикальном скролле snapshot обходит поддерево после остальных
  /// детей скролла и сдвигает к верху видимой части под барами (`FrameSnapshot.StickyInfo`); в другом месте — обычная нода.
  public static let sticky             = NodeFlags(rawValue: 256)
  static let linkTarget                = NodeFlags(rawValue: 512)
  public static let dirty: NodeFlags = [.needsLayout, .hasDirtyDescendant]
}

/// 28 байт (flags — UInt16 в паре байт за kind). Дети — двусвязный список по индексам: lastChild даёт O(1) append,
/// prevSibling — O(1) detach.
@frozen public struct Node: Equatable, Sendable {
  public var kind: NodeKind
  public var flags: NodeFlags
  public var parent: Int32 = RenderTree.none
  public var firstChild: Int32 = RenderTree.none
  public var lastChild: Int32 = RenderTree.none
  public var prevSibling: Int32 = RenderTree.none
  public var nextSibling: Int32 = RenderTree.none
  /// Данные ноды вне SoA-массивов: .text → индекс в tree.texts, .image → ImageID с флагом fit (Task 4/6), .scroll/.list →
  /// scrolls/lists, .zstack → accessibility модификатора (решение 1 плана 7), .island → id острова
  /// (`Int32(bitPattern:)`), .padding → safeAreas (запись safe area, решение 2 плана 14), .effect → effects (решение 2
  /// плана 20); иначе none.
  public var payload: Int32 = RenderTree.none
  public init(kind: NodeKind, flags: NodeFlags = .needsLayout) { self.kind = kind; self.flags = flags }
}

/// SoA-дерево (спек §4): индекс ноды — Int32, один и тот же во всех массивах. Классов на ноду нет.
/// Мутации только через методы: они поддерживают dirty-флаги и paintGeneration.
/// ponytail: freeList без compaction.
public struct RenderTree: Sendable {
  public static let none: Int32 = -1

  public internal(set) var nodes: ContiguousArray<Node> = []
  /// Layout-свойства по ноде — presentation (решение 1): у анимирующейся ноды тут может быть смесь того, что едет,
  /// и того, что уже приехало, а не последнее переданное в setLayout. Read-modify-write одного поля («поменять только
  /// X») должен идти через modelLayout(_:) — иначе поля, которые тут ещё не доехали (взяты как presentation, а не
  /// цель), уйдут в setLayout как «изменившиеся» и их идущие анимации молча снимутся.
  public internal(set) var layoutProps: ContiguousArray<LayoutProps> = []
  /// Paint-свойства по ноде — presentation, как у layoutProps: read-modify-write одного поля идёт через modelPaint(_:)
  /// по той же причине.
  public internal(set) var paint: ContiguousArray<PaintProps> = []
  public internal(set) var frames: ContiguousArray<Rect> = []                 // результат layout, в координатах родителя
  public internal(set) var layoutCache: ContiguousArray<BoxConstraints> = []  // constraints последнего layout, валидно при .laidOut
  public internal(set) var freeList: ContiguousArray<Int32> = []
  /// Растёт при каждом изменении paint-свойств, смещения ноды (setOffset), трансформа (setTransform) и на каждом
  /// tickAnimations, где едет paint-, offset- или transform-свойство: Scene по нему решает, пересобирать ли snapshot.
  public internal(set) var paintGeneration: UInt64 = 0
  /// Смещение ноды и её поддерева (решение 3): не влияет на layout, SnapshotBuilder сдвигает frame. По ноде.
  public internal(set) var offsets: ContiguousArray<SIMD2<Float>> = []
  /// Трансформ ноды и её поддерева (решение 1 плана 8): масштаб и поворот вокруг якоря; layout не видит. По ноде.
  public internal(set) var transforms: ContiguousArray<Transform2D> = []
  /// Идущие анимации (решение 1): цели и параметры; presentation — в самих массивах дерева.
  public internal(set) var animations = AnimationTable()
  var settledGhosts: ContiguousArray<Int32> = []   // tick: осевшие призраки, освобождаются после цикла
  /// Запись анимации раскладки (решение 5 плана 9): origin ребёнка до layout и анимация, с которой ему ехать.
  struct LayoutFlip: Sendable {
    var node: Int32
    var parent: Int32
    var origin: SIMD2<Float>
    var animation: Animation
    var time: Double
  }
  /// Записи FLIP текущего прохода и их родители (раз на родителя). Живут от реконсиляции до applyLayoutAnimations.
  var flips: ContiguousArray<LayoutFlip> = []
  var flipParents: ContiguousArray<Int32> = []
  /// Запись FLIP строк List (решение 1 плана 19): .list-нода, поправка смещения её скролла (`ScrollPayload.shift.y`) на
  /// момент записи и анимация, с которой едут строки без своей записи. L — приращение поправки к applyLayoutAnimations:
  /// доводки UIActor за commit (якорь, край). Не приращение самого смещения: сдвиг пальца, пришедший между записью
  /// (setContent) и commit'ом (syncScrolls), — не доводка, строки едут с контентом.
  struct ListFlip: Sendable {
    var list: Int32
    var shift: Double
    var animation: Animation
    var time: Double
  }
  var listFlips: ContiguousArray<ListFlip> = []

  /// По родителям, не по записям: проход, записавший родителя без разложенных детей (первая нода в пустой контейнер),
  /// тоже должен дойти до applyLayoutAnimations — иначе родитель остаётся в flipParents, и следующие записи в нём
  /// молча пропускаются.
  public var hasLayoutAnimations: Bool { !flipParents.isEmpty }

  /// Side-массив text-нод (решение 6): нода .text ссылается через Node.payload. shaped пишет layout.
  public struct TextPayload: Sendable {
    public var props: TextProps
    public internal(set) var shaped: ShapedText?
    /// id целей ссылок (решение 5 плана 15): `linkIDs[k]` — цель `shaped.linkTargets[k]`; пусто — ссылок нет.
    public internal(set) var linkIDs: ContiguousArray<UInt32> = []
    /// Те же ссылки как действия accessibility (решение 4 плана 18): «Ссылка: <видимый текст>» и id; готовы с
    /// reconcile — snapshot их только копирует (без аллокаций на кадр).
    public internal(set) var linkActions: ContiguousArray<AccessibilityActionRef> = []
  }
  public internal(set) var texts: ContiguousArray<TextPayload> = []
  var freeTexts: ContiguousArray<Int32> = []
  var textCache = TextCache()

  /// Side-массив accessibility модификаторов (решение 1 плана 7): нода .zstack ссылается через Node.payload.
  public internal(set) var accessibility: ContiguousArray<AccessibilityProps> = []
  var freeAccessibility: ContiguousArray<Int32> = []

  /// Side-массивы scroll- и list-нод (Scroll.swift): нода ссылается через Node.payload, слоты — со своими free list.
  public internal(set) var scrolls: ContiguousArray<ScrollPayload> = []
  var freeScrolls: ContiguousArray<Int32> = []
  var nextScrollID: UInt32 = 0
  /// id скроллов, освобождённых с прошлого commit: Scene убирает их смещения из ScrollOffsets (решение 2).
  public internal(set) var freedScrollIDs: ContiguousArray<UInt32> = []
  public internal(set) var lists: ContiguousArray<ListPayload> = []
  var freeLists: ContiguousArray<Int32> = []

  /// Side-массив записей safe area (SafeArea.swift, решение 2 плана 14): нода .padding ссылается через Node.payload.
  public internal(set) var safeAreas: ContiguousArray<SafeAreaPayload> = []
  var freeSafeAreas: ContiguousArray<Int32> = []

  /// Эффект слоя ноды .effect (решение 2 плана 20): функция — id в `effectFunctions` (с 1), параметры — presentation
  /// (анимируются, `AnimatableProperty.effect`), запас выборки в points ноды.
  public struct EffectPayload: Equatable, Sendable {
    public var function: Int32 = 0
    public var parameters: SIMD4<Float> = .zero
    public var maxSampleOffset: SIMD2<Float> = .zero
    /// `LayerEffect.identityAtZero`: при `parameters.x ≤ 0` snapshot слоя не заводит.
    public var identityAtZero = false
    /// Размытая копия слоя (`.contentShadow`, Task 10 плана 21): σ и сдвиг, points ноды.
    public var blur: Float = 0
    public var offset: SIMD2<Float> = .zero
  }
  /// Side-массив эффектов (решение 2 плана 20): нода .effect ссылается через Node.payload.
  public internal(set) var effects: ContiguousArray<EffectPayload> = []
  var freeEffects: ContiguousArray<Int32> = []
  /// Функции эффектов (решение 2 плана 20; с бандлом — Task 10 плана 21): id — индекс + 1. Snapshot берёт таблицу ссылкой
  /// (COW), Renderer по имени и бандлу находит pipeline. ponytail: только растёт — функции ушедших эффектов живут, пока
  /// живо дерево (их единицы).
  public internal(set) var effectFunctions: ContiguousArray<EffectFunction> = []
  var effectFunctionIDs: [EffectFunction: Int32] = [:]

  /// Острова по id (решение 3 плана 16): нода листа (ведёт setIsland) и размер от sizeThatFits (setIslandSize). Ключ — id,
  /// а не нода: host знает только id. Словари, а не side-массив по payload: payload острова — сам id (его читают
  /// snapshot и accessibility), id растут без переиспользования, а островов в сцене единицы. Поиск в словаре без
  /// аллокаций; вставка — только при появлении острова. free снимает обе записи.
  /// ponytail: до первого размера лист заполняет constraints — самоизмеряемый остров в ограниченном контейнере первый кадр
  /// стоит во всю высоту (кадр задержки решения 3). Апгрейд — признак «меряет себя» у типа острова: такой лист до размера 0.
  var islandNodes: [UInt32: Int32] = [:]
  var islandSizes: [UInt32: SIMD2<Float>] = [:]

  /// Таблица градиентов (решение 4 плана 19): заголовок и стопы каждого градиента подряд (`GradientStop`); id — индекс
  /// заголовка + 1 (`PaintProps.gradient`). Snapshot берёт её ссылкой (COW), шейдер — буфером стопов.
  /// ponytail: таблица только растёт — каждый различный градиент живёт, пока живо дерево, градиенты ушедших нод не
  /// освобождаются, а новая запись под snapshot'ом копирует таблицу (COW) и даёт новый буфер стопов на render thread.
  /// Не для стопов/радиусов, меняющихся на каждом кадре (shimmer) — для этого двухцветный градиент (анимируется, в
  /// таблицу не идёт). Апгрейд, если поток разных градиентов упрётся в память: счёт ссылок по id в
  /// setPaint/removeSubtree и сжатие с перенумерацией paint.
  public internal(set) var gradients: ContiguousArray<GradientStop> = []
  var gradientIDs: [_GradientEntry: Int32] = [:]
  /// Версия таблицы (решение I1 финальной волны плана 19): новая на каждую новую запись и уникальна на процесс — та же
  /// версия значит ту же таблицу (таблица только растёт) и у разных деревьев; Renderer сравнивает её, а не байты.
  /// 0 — пустая таблица.
  public internal(set) var gradientsVersion: UInt64 = 0
  private static let gradientVersions = Atomic<UInt64>(0)
  /// Длительность `fadeIn` (с) нод .image с битом затухания в payload (решение 4 плана 21): боковая таблица, как стопы
  /// градиента, — у PaintProps и Node места нет. Пишет setImage/makeImage вместе с битом; без бита запись не читается,
  /// поэтому при освобождении ноды не снимается (записей не больше слотов нод).
  public internal(set) var imageFades: [Int32: Float] = [:]

  public init() {}

  /// Живых нод.
  public var count: Int { nodes.count - freeList.count }

  public mutating func makeNode(_ kind: NodeKind, layout l: LayoutProps = LayoutProps(), paint p: PaintProps = PaintProps()) -> Int32 {
    precondition(kind != .free)
    if let slot = freeList.popLast() {
      let i = Int(slot)
      nodes[i] = Node(kind: kind); layoutProps[i] = l; paint[i] = p; frames[i] = .zero; layoutCache[i] = .unbounded
      offsets[i] = .zero
      transforms[i] = .identity
      return slot
    }
    nodes.append(Node(kind: kind)); layoutProps.append(l); paint.append(p); frames.append(.zero); layoutCache.append(.unbounded)
    offsets.append(.zero)
    transforms.append(.identity)
    return Int32(nodes.count - 1)
  }

  /// Нода .text. Цвет текста — paint.fill (по умолчанию белый).
  public mutating func makeText(_ props: TextProps, paint p: PaintProps = PaintProps(fill: .white)) -> Int32 {
    let n = makeNode(.text, paint: p)
    setText(n, props)
    return n
  }

  /// Пишет только если изменилось: shaped сбрасывается, нода → needsLayout. У свежей ноды (payload none)
  /// выделяет слот в texts. true — props записаны (свежая нода или изменились): reconcile ссылок обходит спаны только
  /// тогда (аудит производительности плана 15).
  @discardableResult
  public mutating func setText(_ i: Int32, _ p: TextProps) -> Bool {
    precondition(nodes[Int(i)].kind == .text, "setText на ноде \(nodes[Int(i)].kind)")
    var t = nodes[Int(i)].payload
    if t == RenderTree.none {
      if let slot = freeTexts.popLast() { t = slot } else { texts.append(TextPayload(props: p, shaped: nil)); t = Int32(texts.count - 1) }
      nodes[Int(i)].payload = t
    } else if sameProps(Int(t), p) {
      return false
    }
    texts[Int(t)].props = p          // по полям: linkIDs переживают смену props
    texts[Int(t)].shaped = nil
    markNeedsLayout(i)
    return true
  }

  /// id целей ссылок текста (решение 5 плана 15) и их действия accessibility (решение 4 плана 18), после setText.
  /// Пишет только если изменилось; меняет snapshot (hit-op'ы ссылок, paintGeneration), не layout.
  public mutating func setTextLinks(_ i: Int32, _ ids: ContiguousArray<UInt32>,
                                    actions: ContiguousArray<AccessibilityActionRef>) {
    precondition(nodes[Int(i)].kind == .text && nodes[Int(i)].payload != RenderTree.none, "setTextLinks до setText")
    let t = Int(nodes[Int(i)].payload)
    guard texts[t].linkIDs != ids || texts[t].linkActions != actions else { return }
    texts[t].linkIDs = ids
    texts[t].linkActions = actions
    paintGeneration &+= 1
  }

  /// `texts[t].props == p` по полям, на месте. Целиком `==` копирует props из элемента (retain/release хранилища
  /// spans) — +10 µs на `text 2k` build (M1 ревью Task 1 плана 15). Новое поле TextProps — добавь сюда.
  @inline(__always) private func sameProps(_ t: Int, _ p: TextProps) -> Bool {
    texts[t].props.string == p.string && texts[t].props.font == p.font && texts[t].props.maxLines == p.maxLines
      && texts[t].props.rightToLeft == p.rightToLeft && texts[t].props.spans == p.spans
      && texts[t].props.alignment == p.alignment && texts[t].props.lineSpacing == p.lineSpacing
      && texts[t].props.trailingReserve == p.trailingReserve
  }

  /// Нода .image: payload = ImageID | fit | fill | animated | video | template | fade (ImagePayload). Без intrinsic size —
  /// заполняет constraints (решение 8); свой размер (символ, решение 3 плана 21) — конечный `LayoutProps.maxSize` ноды.
  /// video — id из VideoRegistry (решение 4 плана 17). template — тон квада из `paint.fill` (решение 3 плана 21).
  /// fade > 0 — `fadeIn` (с, решение 4): бит в payload, длительность — в `imageFades`.
  public mutating func makeImage(_ id: ImageID, fit: Bool = false, fill: Bool = false, animated: Bool = false,
                                 video: Bool = false, template: Bool = false, fade: Float = 0,
                                 paint p: PaintProps = PaintProps()) -> Int32 {
    if !video { RenderTree.checkImage(id) }
    let n = makeNode(.image, paint: p)
    nodes[Int(n)].payload = ImagePayload.encode(id: id, fit: fit, fill: fill, animated: animated, video: video, template: template,
                                                fade: fade > 0)
    if fade > 0 { imageFades[n] = fade }
    return n
  }

  /// Смена картинки/режима не меняет layout — только paintGeneration.
  public mutating func setImage(_ i: Int32, _ id: ImageID, fit: Bool = false, fill: Bool = false, animated: Bool = false,
                                video: Bool = false, template: Bool = false, fade: Float = 0) {
    precondition(nodes[Int(i)].kind == .image, "setImage на ноде \(nodes[Int(i)].kind)")
    if !video { RenderTree.checkImage(id) }
    let p = ImagePayload.encode(id: id, fit: fit, fill: fill, animated: animated, video: video, template: template,
                                fade: fade > 0)
    guard nodes[Int(i)].payload != p || fade > 0 && imageFades[i] != fade else { return }
    nodes[Int(i)].payload = p
    if fade > 0 { imageFades[i] = fade }
    paintGeneration &+= 1
  }

  /// Чужой ImageID иначе падал бы позже и на render thread, внутри `ImageRegistry.source`. Только в Debug:
  /// проверка берёт Mutex реестра, а `setImage` зовёт реконсиляция на каждый rebuild Image-view.
  private static func checkImage(_ id: ImageID) {
    #if DEBUG
    precondition(ImageRegistry.shared.isRegistered(id), "ImageID \(id) не выдан ImageRegistry")
    #endif
  }

  /// Accessibility модификатора (решение 1 плана 7) у ноды .zstack: слот в `accessibility` по payload, nil — снять (нода
  /// прозрачна). Пишет только если изменилось; меняет snapshot (paintGeneration), не layout.
  public mutating func setAccessibility(_ i: Int32, _ p: AccessibilityProps?) {
    let n = Int(i)
    precondition(nodes[n].kind == .zstack, "setAccessibility на ноде \(nodes[n].kind)")
    let slot = nodes[n].payload
    if let p {
      if slot == RenderTree.none {
        if let s = freeAccessibility.popLast() { accessibility[Int(s)] = p; nodes[n].payload = s }
        else { accessibility.append(p); nodes[n].payload = Int32(accessibility.count - 1) }
      } else {
        guard accessibility[Int(slot)] != p else { return }
        accessibility[Int(slot)] = p
      }
    } else {
      guard slot != RenderTree.none else { return }
      accessibility[Int(slot)] = AccessibilityProps()          // слот во free list не держит строки
      freeAccessibility.append(slot)
      nodes[n].payload = RenderTree.none
    }
    paintGeneration &+= 1
  }

  /// Лист-остров (решение 7 плана 7): payload — id в IslandRegistry сцены. Без размера (setIslandSize) заполняет
  /// constraints, как .image.
  public mutating func makeIsland(id: UInt32) -> Int32 {
    let n = makeNode(.island)
    setIsland(n, id: id)
    return n
  }

  /// Смена id — только snapshot (paintGeneration); размер прежнего id снимается.
  public mutating func setIsland(_ i: Int32, id: UInt32) {
    precondition(nodes[Int(i)].kind == .island, "setIsland на ноде \(nodes[Int(i)].kind)")
    let p = Int32(bitPattern: id)
    let old = nodes[Int(i)].payload
    guard old != p else { return }
    if old != RenderTree.none { dropIsland(old) }
    nodes[Int(i)].payload = p
    islandNodes[id] = i
    paintGeneration &+= 1
  }

  /// Размер острова id от его sizeThatFits (решение 3 плана 16): лист встаёт в него, зажатый constraints; nil — заполняет.
  /// Острова уже нет (размер шёл с main, пока его удаляли) или размер тот же — ничего (false); сменился — лист
  /// перераскладывается (true).
  @discardableResult
  public mutating func setIslandSize(id: UInt32, size: SIMD2<Float>?) -> Bool {
    if let s = size { precondition(s.x.isFinite && s.y.isFinite, "размер острова \(id) не конечный: \(s)") }
    guard let n = islandNodes[id], islandSizes[id] != size else { return false }
    islandSizes[id] = size
    markNeedsLayout(n)
    return true
  }

  private mutating func dropIsland(_ payload: Int32) {
    let id = UInt32(bitPattern: payload)
    islandNodes[id] = nil
    islandSizes[id] = nil
  }

  /// Направление раскладки детей ноды (решение 2 плана 10). Сменилось — перераскладка.
  public mutating func setRightToLeft(_ i: Int32, _ on: Bool) {
    guard nodes[Int(i)].flags.contains(.rightToLeft) != on else { return }
    if on { nodes[Int(i)].flags.insert(.rightToLeft) } else { nodes[Int(i)].flags.remove(.rightToLeft) }
    markNeedsLayout(i)
  }

  /// `.onGeometryChange` на ноде (решение 7 плана 14): SnapshotBuilder пишет её рамку в `FrameSnapshot.geometry`.
  /// Сменилось — пересборка snapshot'а, раскладку флаг не трогает.
  public mutating func setWatchesGeometry(_ i: Int32, _ on: Bool) {
    guard nodes[Int(i)].flags.contains(.watchesGeometry) != on else { return }
    if on { nodes[Int(i)].flags.insert(.watchesGeometry) } else { nodes[Int(i)].flags.remove(.watchesGeometry) }
    paintGeneration &+= 1
  }

  /// `.allowsHitTesting(_:)` на ноде (решение 8 плана 14): false — флаг noHits. Сменилось — пересборка snapshot'а.
  public mutating func setHitTesting(_ i: Int32, _ enabled: Bool) {
    guard nodes[Int(i)].flags.contains(.noHits) == enabled else { return }
    if enabled { nodes[Int(i)].flags.remove(.noHits) } else { nodes[Int(i)].flags.insert(.noHits) }
    paintGeneration &+= 1
  }

  /// `.stickyHeader()` и строка-заголовок List (решение 3 плана 19): флаг sticky. Сменился — пересборка snapshot'а.
  public mutating func setSticky(_ i: Int32, _ on: Bool) {
    guard nodes[Int(i)].flags.contains(.sticky) != on else { return }
    if on { nodes[Int(i)].flags.insert(.sticky) } else { nodes[Int(i)].flags.remove(.sticky) }
    paintGeneration &+= 1
  }

  /// Добавляет в конец списка детей. Ребёнок грязный с рождения; предки получают hasDirtyDescendant.
  public mutating func appendChild(_ child: Int32, to parent: Int32) {
    insertChild(child, into: parent, after: nodes[Int(parent)].lastChild)
  }

  /// Вставляет child под parent сразу после prev (prev == none → в начало). Ребёнок не должен быть в дереве.
  public mutating func insertChild(_ child: Int32, into parent: Int32, after prev: Int32) {
    let c = Int(child), p = Int(parent)
    precondition(nodes[c].parent == RenderTree.none, "нода \(child) уже в дереве")
    precondition(child != parent, "нода \(child) не может быть своим ребёнком")
    nodes[c].parent = parent
    nodes[c].prevSibling = prev
    let next: Int32
    if prev == RenderTree.none {
      next = nodes[p].firstChild
      nodes[p].firstChild = child
    } else {
      next = nodes[Int(prev)].nextSibling
      nodes[Int(prev)].nextSibling = child
    }
    nodes[c].nextSibling = next
    if next == RenderTree.none { nodes[p].lastChild = child } else { nodes[Int(next)].prevSibling = child }
    markNeedsLayout(child)
  }

  /// Отцепляет поддерево от родителя, не освобождая слоты (перенос в другое место). O(1). Родитель перекладывается.
  public mutating func detachChild(_ i: Int32) {
    let n = Int(i)
    let parent = nodes[n].parent
    precondition(parent != RenderTree.none, "нода \(i) не в дереве")
    let p = Int(parent)
    let prev = nodes[n].prevSibling, next = nodes[n].nextSibling
    if prev == RenderTree.none { nodes[p].firstChild = next } else { nodes[Int(prev)].nextSibling = next }
    if next == RenderTree.none { nodes[p].lastChild = prev } else { nodes[Int(next)].prevSibling = prev }
    nodes[n].parent = RenderTree.none
    nodes[n].prevSibling = RenderTree.none
    nodes[n].nextSibling = RenderTree.none
    markNeedsLayout(parent)
  }

  /// Отцепляет поддерево и возвращает его слоты во freeList (дети раньше родителя). Родитель перекладывается.
  public mutating func removeSubtree(_ i: Int32) {
    if nodes[Int(i)].parent != RenderTree.none { detachChild(i) }
    free(i)
  }

  /// Уход с переходом (решение 2 плана 9): нода с идущими анимациями становится призраком — соседи раскладываются без
  /// неё, а она доигрывает анимации и освобождается tick'ом; без анимаций (переход ничего не меняет) — освобождается
  /// сразу.
  public mutating func beginRemoval(_ i: Int32) {
    let n = Int(i)
    if nodes[n].flags.contains(.animating) { dropForeverAnimations(i) }   // иначе призрак не осел бы никогда (решение 9 плана 14)
    guard nodes[n].flags.contains(.animating) else { removeSubtree(i); return }
    nodes[n].flags.insert(.ghost)
    releaseListOwners(i)
    if nodes[n].parent != RenderTree.none { markNeedsLayout(nodes[n].parent) }
  }

  /// Элементы List в уходящем поддереве уже освобождены, и их слоты достаются новым элементам: окно призрачного List
  /// больше не пересобирается (owner −1 Scene пропускает) — строки доигрывают переход как есть.
  private mutating func releaseListOwners(_ i: Int32) {
    if nodes[Int(i)].kind == .list { lists[Int(nodes[Int(i)].payload)].owner = -1 }
    var c = nodes[Int(i)].firstChild
    while c != RenderTree.none { releaseListOwners(c); c = nodes[Int(c)].nextSibling }
  }

  /// Список детей parent меняется под анимацией (решение 5 плана 9): запомнить origin'ы разложенных живых детей parent
  /// и каждого его предка — раз за проход: сосед раскрывающейся карточки («дядя») и перецентрованный контейнер тоже едут.
  /// Подъём стоит на корне, на уже записанном предке (выше него всё записано тем же подъёмом), на ноде без layout
  /// (новому контейнеру не от чего ехать) и на .list — её строки записываются по-своему (recordList), выше подъём не идёт.
  // ponytail: flipParents.contains — линейный поиск на шаг подъёма, O(P²) на P контейнеров за проход; Set<Int32> или
  // флаг «записан» в ноде, если это станет заметно.
  // ponytail: подъём не знает границ `.animation(_:value:)` — едут и соседи вне его поддерева (SwiftUI их бы
  // перенёс сразу), а дети соседнего контейнера, перецентрованные внутри него, прыгают (их родитель не записан).
  public mutating func recordLayoutAnimation(_ parent: Int32, animation: Animation, time: Double) {
    var p = parent
    while p != RenderTree.none {
      let n = Int(p)
      guard nodes[n].flags.contains(.laidOut), !flipParents.contains(p) else { return }
      flipParents.append(p)
      if nodes[n].kind == .list { recordList(p, animation: animation, time: time); return }
      var c = nodes[n].firstChild
      while c != RenderTree.none {
        let k = Int(c)
        if nodes[k].flags.contains(.laidOut), !nodes[k].flags.contains(.ghost) {
          flips.append(LayoutFlip(node: c, parent: p, origin: frames[k].origin, animation: animation, time: time))
        }
        c = nodes[k].nextSibling
      }
      p = nodes[n].parent
    }
  }

  /// Строки List (решение 1 плана 19): каждый разложенный ребёнок с origin.y в координатах
  /// UIScrollView (`base + frame.y − lead`: frames строк отсчитаны от base окна, который едет при прокрутке), и запись
  /// списка с поправкой смещения его скролла.
  // ponytail: origin.y — Float в координатах UIScrollView: у 100k строк (y до 4.4M) шаг 0.5 pt, сдвиг строки может
  // начаться с ошибкой до полпункта. Апгрейд — y записи от base − lead записи, а его — Double в ListFlip.
  private mutating func recordList(_ i: Int32, animation: Animation, time: Double) {
    let l = lists[Int(nodes[Int(i)].payload)]
    let anchor = l.base - l.lead
    let s = scrolls[Int(nodes[Int(nodes[Int(i)].parent)].payload)]
    listFlips.append(ListFlip(list: i, shift: s.shift.y, animation: animation, time: time))
    var c = nodes[Int(i)].firstChild
    while c != RenderTree.none {
      let k = Int(c)
      if nodes[k].flags.contains(.laidOut) {
        let origin = SIMD2(frames[k].origin.x, Float(anchor + Double(frames[k].origin.y)))
        flips.append(LayoutFlip(node: c, parent: i, origin: origin, animation: animation, time: time))
      }
      c = nodes[k].nextSibling
    }
  }

  /// После layout (решение 5 плана 9): ребёнок, чей origin сдвинулся, получает смещение на разницу — presentation
  /// остаётся на старом месте — и едет к модели смещения. Строки List — по записям списков (applyListFlip). Без
  /// аллокаций при сохранённых ёмкостях.
  public mutating func applyLayoutAnimations() {
    var i = 0
    while i < flips.count {
      let f = flips[i]
      i += 1
      let n = Int(f.node)
      guard nodes[n].kind != .free, nodes[n].parent == f.parent, nodes[Int(f.parent)].kind != .list,
            !nodes[n].flags.contains(.ghost) else { continue }
      slide(f.node, by: f.origin - frames[n].origin, animation: f.animation, time: f.time)
    }
    i = 0
    while i < listFlips.count { applyListFlip(listFlips[i]); i += 1 }
    flips.removeAll(keepingCapacity: true)
    flipParents.removeAll(keepingCapacity: true)
    listFlips.removeAll(keepingCapacity: true)
  }

  /// FLIP строк List (решение 1 плана 19): L — доводка смещения скролла за commit (приращение поправки shift); живой
  /// ребёнок с записью едет с (usOld − usNew) + L. Без записи (новые строки, пришедшие в окно) — со сдвигом
  /// ближайшего записанного живого соседа (предыдущего, иначе следующего), нет такого — стоит: L бывает и прыжком, а не
  /// доводкой (данные заменены у прокрученного списка — список встаёт к краю), и новая строка летела бы через экран.
  /// Призрак гаснет на месте экрана (спек §9.1, решение I3 финальной волны плана 19): его frame сдвигается на L, без
  /// езды — layout держит его в координатах UIScrollView (ghostAnchor), смещение сдвинулось на L.
  // ponytail: запись ребёнка ищется перебором всех записей прохода — O(окно × записи); индекс записей по ноде, если окна
  // вырастут до сотен строк.
  // ponytail: L едет смещением каждой строки окна (десятки анимаций за вставку); апгрейд — анимируемый сдвиг anchor
  // скролла в snapshot'е.
  private mutating func applyListFlip(_ f: ListFlip) {
    let i = Int(f.list)
    guard nodes[i].kind == .list, nodes[i].parent != RenderTree.none else { return }
    let l = lists[Int(nodes[i].payload)]
    let anchor = l.base - l.lead
    let lift = Float(scrolls[Int(nodes[Int(nodes[i].parent)].payload)].shift.y - f.shift)
    var near: SIMD2<Float>? = nil        // сдвиг последнего записанного живого (или следующего — у ведущих без записи)
    var ahead = false                    // следующего уже искали
    var c = nodes[i].firstChild
    while c != RenderTree.none {
      let k = Int(c)
      if nodes[k].flags.contains(.ghost) {
        frames[k].origin.y += lift
        c = nodes[k].nextSibling
        continue
      }
      var delta = listDelta(c, f.list, anchor: anchor, lift: lift)
      if delta != nil {
        near = delta
      } else {
        if near == nil && !ahead {
          ahead = true
          var d = nodes[k].nextSibling
          while d != RenderTree.none && near == nil {
            if !nodes[Int(d)].flags.contains(.ghost) { near = listDelta(d, f.list, anchor: anchor, lift: lift) }
            d = nodes[Int(d)].nextSibling
          }
        }
        delta = near
      }
      slide(c, by: delta ?? .zero, animation: f.animation, time: f.time)
      c = nodes[k].nextSibling
    }
  }

  /// Сдвиг ребёнка c списка по его записи: (usOld − usNew) + lift; записи нет — nil.
  private func listDelta(_ c: Int32, _ list: Int32, anchor: Double, lift: Float) -> SIMD2<Float>? {
    var j = 0
    while j < flips.count {
      if flips[j].node == c && flips[j].parent == list {
        let k = Int(c)
        return flips[j].origin - SIMD2(frames[k].origin.x, Float(anchor + Double(frames[k].origin.y))) + SIMD2(0, lift)
      }
      j += 1
    }
    return nil
  }

  /// Сдвиг FLIP: presentation смещения — на delta от места, анимация — к модели смещения. Обёртка `.keyframeAnimator` с
  /// идущими дорожками смещения (запись с таймлайном, план 20) не едет: встаёт на новое место сразу, дорожки идут дальше
  /// — иначе сдвиг заменил бы вечный цикл конечной кривой навсегда (перезапуск — только по trigger).
  // ponytail: FLIP делит канал смещения с пользовательским `.offset` и переходами: неанимированная смена `.offset`
  // снимает идущий сдвиг (нода прыгает на место), а FLIP заменяет идущую кривую пользовательского смещения своей
  // (к той же модели). Апгрейд — своё анимируемое свойство сдвига раскладки, которое snapshot складывает с offset.
  private mutating func slide(_ i: Int32, by delta: SIMD2<Float>, animation: Animation, time: Double) {
    guard delta != .zero, animations.entry(i, .offset)?.timeline == nil else { return }
    let n = Int(i)
    let model = modelOffset(i)   // до сдвига: у неанимирующейся ноды модель — сами offsets
    offsets[n] += delta
    if animations.start(i, .offset, current: present(i, .offset), to: SIMD4(model.x, model.y, 0, 0),
                        animation: animation, time: time) {
      nodes[n].flags.insert(.animating)
    } else {
      offsets[n] = model
    }
    paintGeneration &+= 1
  }

  private mutating func free(_ i: Int32) {
    let n = Int(i)
    var c = nodes[n].firstChild
    while c != RenderTree.none { let next = nodes[Int(c)].nextSibling; free(c); c = next }
    let payload = nodes[n].payload
    if payload != RenderTree.none {
      switch nodes[n].kind {
      case .text:
        texts[Int(payload)] = TextPayload(props: TextProps(""), shaped: nil)   // слот во free list не держит строку и ссылки
        freeTexts.append(payload)
      case .scroll:
        freedScrollIDs.append(scrolls[Int(payload)].id)
        scrolls[Int(payload)].node = RenderTree.none
        freeScrolls.append(payload)
      case .list:
        lists[Int(payload)] = ListPayload(node: RenderTree.none, heights: RowHeights())   // отпустить высоты
        freeLists.append(payload)
      case .zstack:
        accessibility[Int(payload)] = AccessibilityProps()
        freeAccessibility.append(payload)
      case .padding:
        safeAreas[Int(payload)].node = RenderTree.none
        freeSafeAreas.append(payload)
      case .island:
        dropIsland(payload)
      case .effect:
        effects[Int(payload)] = EffectPayload()
        freeEffects.append(payload)
      default: break
      }
    }
    if nodes[n].flags.contains(.animating) { animations.removeAll(node: i) }
    // Слот уйдёт новой ноде — её чужие origin'ы и запись родителем не касаются.
    // ponytail: O(освобождённые × записи) за проход; индекс записей по родителю, если перестановки с удалениями
    // одним проходом станут большими.
    if !flips.isEmpty { flips.removeAll { $0.node == i } }
    if !flipParents.isEmpty { flipParents.removeAll { $0 == i } }
    if !listFlips.isEmpty { listFlips.removeAll { $0.list == i } }
    nodes[n] = Node(kind: .free, flags: [])
    freeList.append(i)
  }

  /// needsLayout на ноде, hasDirtyDescendant вверх до корня. Останавливается на первом уже помеченном предке:
  /// его путь до корня уже помечен.
  public mutating func markNeedsLayout(_ i: Int32) {
    nodes[Int(i)].flags.insert(.needsLayout)
    var p = nodes[Int(i)].parent
    while p != RenderTree.none {
      let n = Int(p)
      if nodes[n].flags.contains(.hasDirtyDescendant) { return }
      nodes[n].flags.insert(.hasDirtyDescendant)
      p = nodes[n].parent
    }
  }

  public func isDirty(_ i: Int32) -> Bool { !nodes[Int(i)].flags.isDisjoint(with: .dirty) }

  /// Без анимации: пишет сразу, идущие анимации изменённых свойств снимаются. Равные модели props — no-op.
  public mutating func setLayout(_ i: Int32, _ p: LayoutProps) { setLayout(i, p, animation: nil, time: 0) }

  /// Пишет только если изменилось относительно модели (презентация с целями идущих анимаций, решение 1): равные props
  /// не делают ноду грязной, та же цель не перезапускает анимацию. animation != nil — изменённые свойства едут от
  /// текущего presentation (анимации в tickAnimations), nil — пишутся сразу, идущие анимации изменённых свойств снимаются.
  /// `time` — момент старта на часах, которыми потом зовут tickAnimations(at:). У дерева сцены это
  /// `Scene.animationStartTime()`, не `scene.clock()`: во время vsync-анимации часы отстают от последнего tick'а.
  public mutating func setLayout(_ i: Int32, _ p: LayoutProps, animation: Animation?, time: Double) {
    let n = Int(i)
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard layoutProps[n] != p else { return }
      layoutProps[n] = p
      markNeedsLayout(i)
      return
    }
    let model = modelLayout(i)
    guard model != p else { return }
    var present = layoutProps[n]
    // Флаги рамки неанимируемые — сразу. Снятая граница (бит ушёл) — и minSize/maxSize сразу, их анимации снимаются:
    // ось без флага принуждала бы ребёнка едущим min (Flutter), и рамка прыгала бы (M1 ревью плана 16).
    let dropped = present.frameFlags & ~p.frameFlags != 0
    present.frameFlags = p.frameFlags
    present.aspectRatio = p.aspectRatio; present.layoutPriority = p.layoutPriority   // тоже неанимируемые (план 21)
    var k = 0
    while k < AnimatableProperty.layoutCases.count {
      let prop = AnimatableProperty.layoutCases[k]
      k += 1
      let target = prop.get(p)
      if dropped && (prop == .minSize || prop == .maxSize) {
        animations.cancel(i, prop)
        prop.set(&present, target)
        continue
      }
      guard target != prop.get(model) else { continue }
      if let animation, animations.start(i, prop, current: prop.get(present), to: target, animation: animation, time: time) {
        nodes[n].flags.insert(.animating)
      } else {
        animations.cancel(i, prop)
        prop.set(&present, target)
      }
    }
    layoutProps[n] = present
    refreshAnimatingFlag(i)
    markNeedsLayout(i)
  }

  /// id градиента в таблице (решение 4 плана 19): тот же градиент — тот же id; новый — заголовок и стопы (premultiplied)
  /// в конец. id — биты 8–31 `RectInstance.style`.
  public mutating func internGradient(_ g: _GradientEntry) -> Int32 {
    if let id = gradientIDs[g] { return id }
    precondition(gradients.count + g.stops.count < 1 << 24, "таблица градиентов: id не влезает в 24 бита style")
    let id = Int32(gradients.count + 1)
    gradients.append(GradientStop(color: g.header, location: Float(g.stops.count), dash: g.dash.x, gap: g.dash.y,
                                  phase: g.dash.z))
    var k = 0
    while k < g.stops.count {
      let c = g.stops[k].color
      gradients.append(GradientStop(color: SIMD4(c.r * c.a, c.g * c.a, c.b * c.a, c.a), location: g.stops[k].location))
      k += 1
    }
    gradientIDs[g] = id
    gradientsVersion = RenderTree.gradientVersions.add(1, ordering: .relaxed).newValue
    return id
  }

  /// Без анимации: как setLayout(_:_:).
  public mutating func setPaint(_ i: Int32, _ p: PaintProps) { setPaint(i, p, animation: nil, time: 0) }

  /// Paint не трогает layout-флаги: Scene пересобирает snapshot по paintGeneration. Сравнение, анимация и `time`
  /// (часы tickAnimations, у сцены — `Scene.animationStartTime()`) — как у setLayout; неанимируемые поля
  /// (gradientAxis, clipsChildren, safeAreaEdges, hit*, compositingGroup, backdropBlur, backdropSaturation, isCircle,
  /// trimFrom, centeredStroke, gradient, gradientFlags, glass) пишутся сразу (решение 2).
  public mutating func setPaint(_ i: Int32, _ p: PaintProps, animation: Animation?, time: Double) {
    let n = Int(i)
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard paint[n] != p else { return }
      paint[n] = p
      paintGeneration &+= 1
      return
    }
    let model = modelPaint(i)
    guard model != p else { return }
    var present = paint[n]
    var k = 0
    while k < AnimatableProperty.paintCases.count {
      let prop = AnimatableProperty.paintCases[k]
      k += 1
      let target = prop.get(p)
      guard target != prop.get(model) else { continue }
      if let animation, animations.start(i, prop, current: prop.get(present), to: target, animation: animation, time: time) {
        nodes[n].flags.insert(.animating)
      } else {
        animations.cancel(i, prop)
        prop.set(&present, target)
      }
    }
    present.gradientAxis = p.gradientAxis
    present.clipsChildren = p.clipsChildren
    present.safeAreaEdges = p.safeAreaEdges
    present.hitID = p.hitID
    present.hitMask = p.hitMask
    present.hitAxis = p.hitAxis
    present.hitDuration = p.hitDuration
    present.compositingGroup = p.compositingGroup
    present.backdropBlur = p.backdropBlur
    present.backdropSaturation = p.backdropSaturation
    present.isCircle = p.isCircle
    present.trimFrom = p.trimFrom
    present.centeredStroke = p.centeredStroke
    present.gradient = p.gradient
    present.gradientFlags = p.gradientFlags
    present.glass = p.glass
    paint[n] = present
    refreshAnimatingFlag(i)
    paintGeneration &+= 1
  }

  /// Без анимации: как setLayout(_:_:).
  public mutating func setOffset(_ i: Int32, _ o: SIMD2<Float>) { setOffset(i, o, animation: nil, time: 0) }

  /// Смещение ноды (решение 3): layout не трогает, snapshot пересобирается по paintGeneration. `time` — как у
  /// setLayout: часы tickAnimations, у сцены — `Scene.animationStartTime()`.
  public mutating func setOffset(_ i: Int32, _ o: SIMD2<Float>, animation: Animation?, time: Double) {
    let n = Int(i)
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard offsets[n] != o else { return }
      offsets[n] = o
      paintGeneration &+= 1
      return
    }
    guard modelOffset(i) != o else { return }
    let target = SIMD4<Float>(o.x, o.y, 0, 0)
    if let animation, animations.start(i, .offset, current: present(i, .offset), to: target, animation: animation, time: time) {
      nodes[n].flags.insert(.animating)
    } else {
      animations.cancel(i, .offset)
      offsets[n] = o
    }
    refreshAnimatingFlag(i)
    paintGeneration &+= 1
  }

  /// Эффект слоя ноды .effect (решение 2 плана 20): функция (id в `effectFunctions`) и запас — сразу, параметры — как
  /// смещение у setOffset: без анимации сразу, с ней — от presentation к модели (`AnimatableProperty.effect`). У свежей
  /// ноды выделяет слот в effects. Пишет только если изменилось; меняет snapshot (paintGeneration), не layout.
  public mutating func setEffect(_ i: Int32, _ e: LayerEffect, animation: Animation?, time: Double) {
    let n = Int(i)
    precondition(nodes[n].kind == .effect, "setEffect на ноде \(nodes[n].kind)")
    if nodes[n].payload == RenderTree.none {
      if let s = freeEffects.popLast() { nodes[n].payload = s }
      else { effects.append(EffectPayload()); nodes[n].payload = Int32(effects.count - 1) }
      paint[n].compositingGroup = true   // признак эффекта для SnapshotBuilder.visit (см. там)
    }
    let k = Int(nodes[n].payload)
    let old = effects[k].function
    let f = EffectFunction(name: e.function, bundle: e.bundle)
    let function = old > 0 && effectFunctions[Int(old) - 1] == f ? old : internEffectFunction(f)
    if function != old || effects[k].maxSampleOffset != e.maxSampleOffset || effects[k].identityAtZero != e.identityAtZero
      || effects[k].blur != e.blur || effects[k].offset != e.offset {
      effects[k].function = function
      effects[k].maxSampleOffset = e.maxSampleOffset
      effects[k].identityAtZero = e.identityAtZero
      effects[k].blur = e.blur
      effects[k].offset = e.offset
      paintGeneration &+= 1
    }
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard effects[k].parameters != e.parameters else { return }
      effects[k].parameters = e.parameters
      paintGeneration &+= 1
      return
    }
    guard (animations.target(i, .effect) ?? effects[k].parameters) != e.parameters else { return }
    if let animation, animations.start(i, .effect, current: effects[k].parameters, to: e.parameters, animation: animation,
                                       time: time) {
      nodes[n].flags.insert(.animating)
    } else {
      animations.cancel(i, .effect)
      effects[k].parameters = e.parameters
    }
    refreshAnimatingFlag(i)
    paintGeneration &+= 1
  }

  /// id функции эффекта (решение 2 плана 20): та же (имя и бандл) — тот же id, новая — в конец таблицы.
  mutating func internEffectFunction(_ f: EffectFunction) -> Int32 {
    if let id = effectFunctionIDs[f] { return id }
    effectFunctions.append(f)
    effectFunctionIDs[f] = Int32(effectFunctions.count)
    return Int32(effectFunctions.count)
  }

  /// Без анимации: как setLayout(_:_:).
  public mutating func setTransform(_ i: Int32, _ t: Transform2D) { setTransform(i, t, animation: nil, time: 0) }

  /// Трансформ ноды (решение 6 плана 8): layout не трогает, snapshot пересобирается по paintGeneration. Масштаб с
  /// поворотом и сдвиг в долях frame (решение 1 плана 9) — два независимых анимируемых свойства, якорь пишется сразу.
  /// `time` — как у setLayout: часы tickAnimations, у сцены — `Scene.animationStartTime()`.
  public mutating func setTransform(_ i: Int32, _ t: Transform2D, animation: Animation?, time: Double) {
    let n = Int(i)
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard transforms[n] != t else { return }
      transforms[n] = t
      paintGeneration &+= 1
      return
    }
    let model = modelTransform(i)
    guard model != t else { return }
    transforms[n].anchor = t.anchor
    setTransformPart(i, .transform, from: model, to: t, animation: animation, time: time)
    setTransformPart(i, .translation, from: model, to: t, animation: animation, time: time)
    refreshAnimatingFlag(i)
    paintGeneration &+= 1
  }

  /// Одна часть трансформа (решение 1 плана 9): цель равна модели — ничего; иначе анимация от presentation или запись
  /// сразу со снятием идущей.
  private mutating func setTransformPart(_ i: Int32, _ p: AnimatableProperty, from model: Transform2D, to t: Transform2D,
                                         animation: Animation?, time: Double) {
    let target = p.get(t)
    guard target != p.get(model) else { return }
    if let animation, animations.start(i, p, current: present(i, p), to: target, animation: animation, time: time) {
      nodes[Int(i)].flags.insert(.animating)
    } else {
      animations.cancel(i, p)
      write(i, p, target)
    }
  }

  /// Не для горячего пути (аллоцирует массив). Горячие циклы идут по firstChild/nextSibling напрямую.
  public func children(of i: Int32) -> [Int32] {
    var out: [Int32] = []
    var c = nodes[Int(i)].firstChild
    while c != RenderTree.none { out.append(c); c = nodes[Int(c)].nextSibling }
    return out
  }
}
