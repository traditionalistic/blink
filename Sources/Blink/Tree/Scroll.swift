/// Ось прокрутки; rawValue — индекс main-оси в SIMD2 (как `main` в layoutStack).
@frozen public enum Axis: UInt8, Sendable { case horizontal = 0, vertical = 1 }

/// Фаза скролла (решение 2 плана 19), как у SwiftUI: палец держит скролл, инерция после пальца, наша анимированная
/// прокрутка (`ScrollController` с анимацией), покой. Пишет main (делегат UIScrollView) в ScrollOffsets.
public enum ScrollPhase: Sendable, Equatable {
  case idle, interacting, decelerating, animating
  public var isScrolling: Bool { self != .idle }
}

/// Куда доедет скролл, отпущенный пальцем (решение 2 плана 19), как у SwiftUI. main зовёт updateTarget синхронно в
/// scrollViewWillEndDragging: это чистая функция цели и контекста — без состояния, без UIActor, быстрая (UIKit ждёт её
/// ответа). Цель потом зажимается в допустимое смещение. Встроенные — `.paging` и `.viewAligned`.
public protocol ScrollTargetBehavior: Sendable {
  func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext)
}

/// Цель доводки: смещение в координатах `ScrollGeometry.contentOffset` (у List — от верха строки 0, у ScrollView — как у
/// UIScrollView).
public struct ScrollTarget: Sendable, Equatable {
  public var offset: SIMD2<Double>
  public init(offset: SIMD2<Double>) { self.offset = offset }
}

/// Что знает доводка (решение 2 плана 19), в координатах `ScrollGeometry`: цель UIKit, скорость пальца (pt/с, знак — как у
/// смещения), размеры контента и контейнера, отступы контента (x — сверху, y — снизу) и ось.
public struct ScrollTargetBehaviorContext: Sendable {
  public var originalTarget: ScrollTarget
  public var velocity: SIMD2<Double>
  public var contentSize: SIMD2<Double>
  public var containerSize: SIMD2<Double>
  public var contentInsets: SIMD2<Double>
  public var axis: Axis
  /// Точки `.viewAligned`: начала детей контента по оси (у List — пусто).
  var stops: ContiguousArray<Double> = []
}

/// `.paging` (решение 5 плана 16): страницы — `UIScrollView.isPagingEnabled` зеркала, страница — размер самого скролла;
/// updateTarget ничего не делает.
public struct PagingScrollTargetBehavior: ScrollTargetBehavior, Equatable {
  public init() {}
  public func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext) {}
}

/// `.viewAligned` (решение 2 плана 19): у верха видимой части (под верхним отступом) встаёт начало ребёнка контента —
/// по скорости следующее в её сторону, без скорости ближайшее; в сторону скорости начал нет — цель UIKit. Только у
/// ScrollView. Дети — у первой ноды с ≥ 2 живыми детьми вниз от скролла через обёртки с одним живым ребёнком (padding,
/// frame, стеки): `ScrollView { VStack { ForEach … } }` встаёт по карточкам стека, а не по самому стеку. Начало дальше
/// длины видимой части от цели UIKit не берётся — цель UIKit (высокая карточка не отбрасывает к своему началу). ponytail:
/// у List ничего не делает — строк за окном UIActor не знает; апгрейд — точки из RowHeights (prefix) на main.
public struct ViewAlignedScrollTargetBehavior: ScrollTargetBehavior, Equatable {
  public init() {}
  public func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext) {
    let m = Int(context.axis.rawValue)
    let vertical = context.axis == .vertical
    let inset = vertical ? context.contentInsets.x : 0
    let extent = context.containerSize[m] - (vertical ? context.contentInsets.x + context.contentInsets.y : 0)
    let p = target.offset[m] + inset, v = context.velocity[m]
    var best: Double?
    for s in context.stops {
      if v > 0 { if s >= p, s < (best ?? .infinity) { best = s } }
      else if v < 0 { if s <= p, s > (best ?? -.infinity) { best = s } }
      else if abs(s - p) < abs((best ?? .infinity) - p) { best = s }
    }
    if let best, abs(best - p) <= extent { target.offset[m] = best - inset }
  }
}

extension ScrollTargetBehavior where Self == PagingScrollTargetBehavior {
  public static var paging: Self { .init() }
}

extension ScrollTargetBehavior where Self == ViewAlignedScrollTargetBehavior {
  public static var viewAligned: Self { .init() }
}

/// Запись реестра доводки `Scene.scrollTargets` (решение 2 плана 19): поведение скролла и точки `.viewAligned`.
struct ScrollTargetEntry: Sendable {
  var behavior: any ScrollTargetBehavior
  var stops: ContiguousArray<Double> = []

  /// Та же ли доводка: Equatable-поведения — по значению, прочие — никогда. ponytail: не-Equatable своё поведение
  /// переписывает реестр на каждой настройке скролла (замок и запись, без аллокаций); апгрейд — сделать его Equatable.
  static func same(_ a: (any ScrollTargetBehavior)?, _ b: (any ScrollTargetBehavior)?) -> Bool {
    guard let a, let b else { return a == nil && b == nil }
    guard let e = a as? any Equatable else { return false }
    return equal(e, b)
  }

  private static func equal<E: Equatable>(_ a: E, _ b: any ScrollTargetBehavior) -> Bool { (b as? E) == a }
}

/// Доводка на main (решение 2 плана 19): scrollViewWillEndDragging зовёт синхронно. Чистая функция записи реестра,
/// скролла кадра, цели UIKit proposed (координаты UIScrollView) и скорости (pt/с): переводит в координаты
/// ScrollGeometry (у List — плюс lead), зовёт поведение, переводит обратно и зажимает по оси в допустимое смещение
/// UIScrollView (с отступами контента). Поперёк оси — цель UIKit.
enum ScrollTargetResolver {
  static func resolve(_ entry: ScrollTargetEntry, _ info: FrameSnapshot.ScrollInfo, proposed: SIMD2<Double>,
                      velocity: SIMD2<Double>) -> SIMD2<Double> {
    let m = Int(info.axis.rawValue)
    let vertical = info.axis == .vertical
    var lead = SIMD2<Double>.zero
    lead[m] = info.lead
    let original = ScrollTarget(offset: proposed + lead)
    let context = ScrollTargetBehaviorContext(originalTarget: original, velocity: velocity,
                                              contentSize: SIMD2<Double>(info.contentSize) + lead,
                                              containerSize: SIMD2<Double>(info.frame.size),
                                              contentInsets: SIMD2<Double>(info.margins), axis: info.axis, stops: entry.stops)
    var target = original
    entry.behavior.updateTarget(&target, context: context)
    let lo = vertical ? -info.leading : 0
    let hi = max(lo, Double(info.contentSize[m]) + (vertical ? Double(info.margins.y) : 0) - Double(info.frame.size[m]))
    var out = proposed
    out[m] = min(max(target.offset[m] - lead[m], lo), hi)
    return out
  }
}

/// Видимость индикаторов прокрутки (решение 5 плана 16): `.automatic` — поведение UIKit по умолчанию (видимые).
public enum ScrollIndicatorVisibility: Sendable, Equatable { case automatic, visible, hidden }

/// Резинка по оси самого скролла (как `ScrollBounceBehavior` SwiftUI, задача 6 подпроекта 21): `.automatic` и `.always`
/// — всегда (`alwaysBounce…` зеркала), `.basedOnSize` — только когда контент больше контейнера. `.never` пока нет
/// (отложено планом подпроекта 21).
public enum ScrollBounceBehavior: Sendable, Equatable { case automatic, always, basedOnSize }

extension Edge.Set {
  /// Отдаёт ли скролл жест объемлющей drag-цели у края (`.scrollEdgeHandoff`, задача 6 подпроекта 21): палец тянет
  /// наружу у края из набора, смещение у края (допуск 0.5 pt), под пальцем — объемлющая drag-цель с осью скролла или
  /// без оси. `offset` — смещение по оси скролла в пределах `lower…upper`; `pull` — сдвиг пальца от точки касания по
  /// той же оси (> 0 — вправо/вниз, наружу за `lower`); `target` — `HitTarget.axis` цели (0 — любая, 1 — x, 2 — y), nil
  /// — цели нет или она внутри скролла. leading/trailing — логические: в RTL контент отражён, leading — у `upper`.
  func handsOff(axis: Axis, rightToLeft: Bool, offset: Double, lower: Double, upper: Double, pull: Double,
                target: UInt8?) -> Bool {
    guard let target, target == 0 || target == axis.rawValue + 1, pull != 0 else { return false }
    let start = pull > 0
    guard start ? offset <= lower + 0.5 : offset >= upper - 0.5 else { return false }
    let edge: Edge.Set = axis == .vertical ? (start ? .top : .bottom) : (start != rightToLeft ? .leading : .trailing)
    return contains(edge)
  }
}

/// Запасы вокруг видимой части скролла, в долях его размера по main-оси (решения 4, 5).
public enum ScrollTuning {
  /// List держит построенными строки на столько экранов вперёд по направлению последнего сдвига — prefetch:
  /// шейпинг, растеризация глифов, декод картинок успевают до появления строки на экране…
  public static let ahead: Double = 1.5
  /// …и на столько назад. В покое (сдвигов ещё не было) — по экрану в обе стороны.
  public static let behind: Double = 0.5
  /// Snapshot держит контент скролла в пределах стольких экранов с каждой стороны видимого: render thread
  /// дорисует сдвиг, пока UIActor не пересобрал snapshot. Обязан быть ≥ ahead: иначе prefetch-строки не попадут
  /// в snapshot и render thread их не подготовит.
  public static let snapshotOverscan: Float = 2
}

/// Геометрия скролла для наблюдателей (решение 5 плана 13). У List координаты — от верха строки 0 (с учётом строк над
/// origin; у короткого прижатого к низу контента смещение отрицательное); у ScrollView — как у UIScrollView.
/// `distanceToBottom`, `isAtTop`, `isAtBottom` — только по вертикали: у горизонтального ScrollView их не смотреть.
public struct ScrollGeometry: Equatable, Sendable {
  /// Верхний левый угол видимой части в координатах контента.
  public var contentOffset: SIMD2<Double>
  public var contentSize: SIMD2<Double>
  public var containerSize: SIMD2<Double>
  /// List — строки, пересекающие видимую часть под барами `[верх + contentInsets.x, низ − contentInsets.y]` (строки под
  /// полупрозрачным баром не считаются — «прочитано», решение M3 финальной волны плана 14); ScrollView — пусто.
  public var visibleRows: Range<Int>
  /// Отступы контента (бары, safe area; решение 4 плана 14): x — сверху, y — снизу, как contentInset UIScrollView.
  public var contentInsets: SIMD2<Double>
  /// Фаза прокрутки (решение 2 плана 19).
  public var phase: ScrollPhase
  public init(contentOffset: SIMD2<Double>, contentSize: SIMD2<Double>, containerSize: SIMD2<Double>, visibleRows: Range<Int>,
              contentInsets: SIMD2<Double> = .zero, phase: ScrollPhase = .idle) {
    self.contentOffset = contentOffset; self.contentSize = contentSize; self.containerSize = containerSize
    self.visibleRows = visibleRows; self.contentInsets = contentInsets; self.phase = phase
  }
  /// Сколько контента ниже видимой части над нижним отступом (по вертикали).
  public var distanceToBottom: Double { contentSize.y + contentInsets.y - containerSize.y - contentOffset.y }
  /// У верха под верхним отступом (по вертикали, до 1 pt).
  public var isAtTop: Bool { contentOffset.y <= -contentInsets.x + 1 }
  /// У низа (по вертикали, до 1 pt).
  public var isAtBottom: Bool { distanceToBottom <= 1 }
}

/// Side-массив scroll-нод (решение 1). `id` стабилен на время жизни ноды и не переиспользуется в дереве: ключ
/// ScrollOffsets и UIScrollView на main. `offset` — последнее смещение, которое видел UIActor (culling snapshot'а,
/// окно List); правда о смещении — ScrollOffsets (решение 2).
public struct ScrollPayload: Sendable {
  public internal(set) var node: Int32                  // none — слот свободен
  public internal(set) var id: UInt32
  public internal(set) var axis: Axis
  public internal(set) var contentSize: SIMD2<Float> = .zero   // пишет layout
  public internal(set) var offset: SIMD2<Double> = .zero
  public internal(set) var direction: Int8 = 0          // знак последнего сдвига по main-оси: куда List делает prefetch
  /// Накопленная поправка смещения от UIActor (решение 3 плана 13): доводки к якорю List и мгновенные прокрутки. Main
  /// применяет её разницей к contentOffset; пока не применил — render thread и UIActor прибавляют недостающее.
  public internal(set) var shift: SIMD2<Double> = .zero
  /// Анимированная прокрутка (решение 4 плана 13): номер запроса и цель в координатах UIScrollView; main едет к цели,
  /// когда номер сменился.
  public internal(set) var request: UInt32 = 0
  public internal(set) var target: SIMD2<Double> = .zero
  /// Номер программной прокрутки без анимации (решение I2 финальной волны плана 13): сменился — main ставит смещение
  /// snapshot'а через setContentOffset(animated: false), который останавливает инерцию пальца и нашу анимацию.
  public internal(set) var jump: UInt32 = 0
  /// Pull-to-refresh (решение 5 плана 13): есть ли действие и сколько раз оно закончилось (main снимает спиннер).
  public internal(set) var refreshable = false
  public internal(set) var refreshEpoch: UInt32 = 0
  /// Отступы контента по вертикали (решение 4 плана 14): x — сверху, y — снизу; пишет settleSafeArea. Видимая часть под
  /// барами — [верх + x, низ − y].
  public internal(set) var margins: SIMD2<Float> = .zero
  /// Пейджинг, видимость индикаторов и выключение прокрутки (решение 5 плана 16): `.scrollTargetBehavior(.paging)`,
  /// `.scrollIndicators(_:)`, `.scrollDisabled(_:)`. `disabled` гасит только касания — программная прокрутка
  /// (`ScrollController`) работает и так (`UIScrollView.isScrollEnabled == false` уже себя так ведёт).
  public internal(set) var paging = false
  public internal(set) var indicators: ScrollIndicatorVisibility = .automatic
  public internal(set) var disabled = false
  /// `.scrollBounceBehavior(_:)` и `.scrollEdgeHandoff(_:)` (задача 6 подпроекта 21): зеркало ставит `alwaysBounce…` по
  /// оси и отдаёт pan у этих краёв объемлющей drag-цели.
  public internal(set) var bounce: ScrollBounceBehavior = .automatic
  public internal(set) var handoff: Edge.Set = []
  /// Фаза прокрутки (решение 2 плана 19): Scene переносит её из ScrollOffsets в начале commit.
  public internal(set) var phase: ScrollPhase = .idle
}

/// Side-массив .list-нод (решение 5). Дети ноды — строки first..<first+built по порядку; их frames отсчитаны от
/// base = prefix(first), а не от начала контента: у 100k строк по 44 pt y доходит до 4.4M, где шаг Float — 0.5 pt.
public struct ListPayload: Sendable {
  public internal(set) var node: Int32
  public internal(set) var heights: RowHeights
  public internal(set) var first: Int32 = 0
  public internal(set) var built: Int32 = 0
  /// Элемент List, который строит окно: Scene помечает его needsBuild, когда нужное окно разошлось с построенным.
  /// -1 — дерево собрано императивно, окно ведёт вызывающий.
  public internal(set) var owner: Int32 = -1
  public internal(set) var base: Double = 0             // content-y верха окна, пишет layout
  /// `base − lead` прошлого layout (решение 1 плана 19): сменился — frames призраков строк сдвигаются на разницу, и они
  /// стоят на месте в координатах UIScrollView.
  public internal(set) var ghostAnchor: Double = 0
  /// Строка, чей верх — ноль координат UIScrollView (решение 2 плана 13): строки выше лежат в отступе над контентом
  /// (lead, contentInset.top), и вставки и замеры выше неё не двигают смещение.
  public internal(set) var origin: Int32 = 0
  /// Якорь видимой части (решение 3 плана 13): строка под верхом видимой части и сдвиг в ней (координаты от строки 0).
  /// У края (`edge ≠ 0`) `anchorDelta` — сдвиг от цели края: резинка за край.
  public internal(set) var anchorRow: Int32 = 0
  public internal(set) var anchorDelta: Double = 0
  /// Доля экрана, где стоит та же доля строки якоря (решение 4 плана 13): 0 — верх строки у верха видимой части
  /// (якорь пользователя), 1 — низ строки у низа, 0.5 — середина у середины. Замеры строки якоря её не сдвигают.
  public internal(set) var anchorUnit: Float = 0
  /// Прижатие: +1 — к низу, −1 — к верху, 0 — держится за якорь.
  public internal(set) var edge: Int8 = 0
  /// `.defaultScrollAnchor(.bottom)`: открывается внизу, у низа остаётся у низа.
  public internal(set) var bottomAnchored = false
  /// Строка, к которой едет анимированная прокрутка (решение 4 плана 13): по окончании — доводка к ней по замерам. −1 — нет.
  public internal(set) var pendingRow: Int32 = -1
  public internal(set) var pendingAnchor: Float = 0
  /// Анимированная прокрутка к краю: +1 — к последней строке, −1 — к первой, 0 — к pendingRow. Край решается по числу
  /// строк на конец анимации: дописанные по дороге строки не остаются под краем, прижатая к низу снова прижата.
  public internal(set) var pendingEdge: Int8 = 0
  /// Якорь снят с позиции вне допустимого (резинка за край, pull-to-refresh): доводка его не зажимает. Иначе цель зажата
  /// в допустимое — удалённые или ужавшиеся строки ниже якоря не оставляют пустоту за концом контента.
  public internal(set) var anchorFree = false
  /// Текущий липкий заголовок вне окна (решение 3 плана 19): строка, построенная первым ребёнком .list перед строками
  /// окна; −1 — нет.
  public internal(set) var stickyRow: Int32 = -1
  /// Строки у верха видимой части, при которых выбор текущего заголовка (решение 3 плана 19) верен: от него (или 0 —
  /// заголовков выше нет) до следующего заголовка окна (Int32.max — в окне ниже нет: уход за окно пересоберёт само окно).
  /// Верх ушёл за них — Scene пересобирает окно. `0..<Int32.max` — проверки нет (и у List без `stickyHeaders(where:)`).
  public internal(set) var stickyRows: Range<Int32> = 0..<Int32.max
  /// Высота строк над origin — отступ над нулём координат UIScrollView.
  public var lead: Double { heights.prefix(Int(origin)) }
}

/// Высоты строк List с префиксными суммами (дерево Фенвика) в Double: 100k строк × 44 pt в Float теряют 0.5 pt.
/// set / prefix / index(at:) — O(log n), resize — O(n). До первого layout строки её высота — оценка (решение 6).
public struct RowHeights: Sendable {
  public private(set) var heights: ContiguousArray<Float> = []
  private var tree: ContiguousArray<Double> = [0]       // 1-based; tree[0] не используется
  public private(set) var estimate: Float = 44

  public init() {}
  public init(count: Int, estimate: Float) {
    self.estimate = estimate
    resize(count)
  }

  public var count: Int { heights.count }
  public var total: Double { prefix(heights.count) }

  /// Новые строки получают оценку, лишние отрезаются с конца; дерево строится заново за O(n).
  public mutating func resize(_ n: Int) {
    if n < heights.count { heights.removeLast(heights.count - n) }
    else { heights.append(contentsOf: repeatElement(estimate, count: n - heights.count)) }
    rebuild()
  }

  /// Дерево Фенвика заново по текущим `heights`. O(n).
  private mutating func rebuild() {
    let n = heights.count
    tree = ContiguousArray(repeating: 0, count: n + 1)
    var i = 1
    while i <= n {
      tree[i] += Double(heights[i - 1])
      let j = i + (i & -i)
      if j <= n { tree[j] += tree[i] }
      i += 1
    }
  }

  /// k новых строк с оценкой в начало (подгрузка сверху, решение 2 плана 13): прежние строки сдвигаются на k вместе со
  /// своими высотами. O(n).
  public mutating func insertFront(_ k: Int) {
    guard k > 0 else { return }
    heights.insert(contentsOf: repeatElement(estimate, count: k), at: 0)
    rebuild()
  }

  /// Высоты целиком (перестановка по id, решение 2 плана 13). O(n).
  public mutating func replace(_ h: ContiguousArray<Float>) {
    heights = h
    rebuild()
  }

  public mutating func set(_ row: Int, _ h: Float) {
    let d = Double(h) - Double(heights[row])
    guard d != 0 else { return }
    heights[row] = h
    var k = row + 1
    while k < tree.count { tree[k] += d; k += k & -k }
  }

  /// Сумма высот строк [0, row).
  public func prefix(_ row: Int) -> Double {
    var s = 0.0, k = row
    while k > 0 { s += tree[k]; k -= k & -k }
    return s
  }

  /// Строка, которой принадлежит content-y: последняя с prefix ≤ y; y < 0 → 0, y за концом → последняя.
  public func index(at y: Double) -> Int {
    let n = heights.count
    guard n > 0 else { return 0 }
    var pos = 0, rem = y, step = 1
    while step * 2 <= n { step *= 2 }
    while step > 0 {
      if pos + step <= n && tree[pos + step] <= rem { pos += step; rem -= tree[pos] }
      step /= 2
    }
    return min(pos, n - 1)
  }
}

extension RenderTree {
  /// Scroll-нода. flexGrow 1 по умолчанию: в стеке скролл забирает свободное место, а не схлопывается до нуля
  /// (своего размера по main-оси у него нет).
  public mutating func makeScroll(_ axis: Axis, layout l: LayoutProps = LayoutProps(flexGrow: 1), paint p: PaintProps = PaintProps()) -> Int32 {
    let n = makeNode(.scroll, layout: l, paint: p)
    setScroll(n, axis: axis)
    return n
  }

  /// Свежей scroll-ноде (payload none) выделяет payload с новым id; у существующей меняет ось (→ needsLayout).
  public mutating func setScroll(_ i: Int32, axis: Axis) {
    precondition(nodes[Int(i)].kind == .scroll, "setScroll на ноде \(nodes[Int(i)].kind)")
    let p = nodes[Int(i)].payload
    if p == RenderTree.none {
      nextScrollID &+= 1
      let s = ScrollPayload(node: i, id: nextScrollID, axis: axis)
      if let slot = freeScrolls.popLast() { scrolls[Int(slot)] = s; nodes[Int(i)].payload = slot }
      else { scrolls.append(s); nodes[Int(i)].payload = Int32(scrolls.count - 1) }
      markNeedsLayout(i)
    } else if scrolls[Int(p)].axis != axis {
      scrolls[Int(p)].axis = axis
      scrolls[Int(p)].direction = 0
      markNeedsLayout(i)
    }
  }

  public func scroll(_ i: Int32) -> ScrollPayload { scrolls[Int(nodes[Int(i)].payload)] }

  /// Смещение, которое видит UIActor (Scene переносит его из ScrollOffsets в начале commit). Layout не трогает;
  /// culling snapshot'а — трогает, отсюда paintGeneration.
  public mutating func setScrollOffset(_ i: Int32, _ o: SIMD2<Double>) {
    let p = Int(nodes[Int(i)].payload)
    let old = scrolls[p].offset
    guard old != o else { return }
    let m = Int(scrolls[p].axis.rawValue)
    if o[m] != old[m] { scrolls[p].direction = o[m] > old[m] ? 1 : -1 }
    scrolls[p].offset = o
    paintGeneration &+= 1
  }

  /// Отступы контента скролла s (решение 4 плана 14). ScrollView у верха остаётся у верха — смещение едет поправкой
  /// (shift) на разницу верхних отступов, контент не уходит под бар; оттянутый за верх (резинка) сохраняет оттяжку. List
  /// доводит settleList по якорю и краю.
  public mutating func setScrollMargins(_ s: Int32, _ m: SIMD2<Float>) {
    let p = Int(nodes[Int(s)].payload)
    let old = scrolls[p].margins
    guard old != m else { return }
    scrolls[p].margins = m
    let c = nodes[Int(s)].firstChild
    let isList = c != RenderTree.none && nodes[Int(c)].kind == .list
    if !isList, scrolls[p].axis == .vertical, scrolls[p].offset.y <= -Double(old.x) + 0.5 {
      let d = Double(old.x) - Double(m.x)
      if abs(d) >= 0.01 { scrolls[p].offset.y += d; scrolls[p].shift.y += d }
    }
    paintGeneration &+= 1
  }

  /// Видимая часть List под барами (решение 4 плана 14): высота без отступов и верхний отступ. Координаты y' = y + top —
  /// от верха видимой части; края и якорь считаются в них, как раньше без отступов.
  private func listViewport(_ i: Int32) -> (extent: Double, top: Double) {
    let s = nodes[Int(i)].parent
    let m = scrolls[Int(nodes[Int(s)].payload)].margins
    return (Double(frames[Int(s)].size.y) - Double(m.x) - Double(m.y), Double(m.x))
  }

  /// .list-нода — строки List (решение 5). Должна быть единственным ребёнком вертикальной .scroll.
  public mutating func makeList(count: Int = 0, estimate: Float = 44) -> Int32 {
    let n = makeNode(.list)
    let l = ListPayload(node: n, heights: RowHeights(count: count, estimate: estimate))
    if let slot = freeLists.popLast() { lists[Int(slot)] = l; nodes[Int(n)].payload = slot }
    else { lists.append(l); nodes[Int(n)].payload = Int32(lists.count - 1) }
    return n
  }

  public func list(_ i: Int32) -> ListPayload { lists[Int(nodes[Int(i)].payload)] }

  /// Число строк: новые получают оценку, лишние отрезаются с конца (решение 6). Не изменилось — ничего.
  public mutating func setListCount(_ i: Int32, _ count: Int) {
    let p = Int(nodes[Int(i)].payload)
    guard lists[p].heights.count != count else { return }
    lists[p].heights.resize(count)
    lists[p].origin = min(lists[p].origin, Int32(count))
    lists[p].anchorRow = min(lists[p].anchorRow, Int32(count))
    markNeedsLayout(i)
  }

  /// Окно построенных строк: дети ноды — строки first..<first+built по порядку, перед ними — строка sticky (решение 3
  /// плана 19; −1 — нет), когда она выше окна. stickyRows — см. `ListPayload.stickyRows`. Смена окна → needsLayout (base).
  public mutating func setListWindow(_ i: Int32, first: Int, built: Int, owner: Int32 = -1, sticky: Int = -1,
                                     stickyRows: Range<Int32> = 0..<Int32.max) {
    let p = Int(nodes[Int(i)].payload)
    lists[p].owner = owner
    lists[p].stickyRows = stickyRows
    guard lists[p].first != Int32(first) || lists[p].built != Int32(built) || lists[p].stickyRow != Int32(sticky)
    else { return }
    lists[p].first = Int32(first)
    lists[p].built = Int32(built)
    lists[p].stickyRow = Int32(sticky)
    markNeedsLayout(i)
  }

  /// Строки List по id (решение 2 плана 13): высоты целиком (строки, что были, — со своими замерами; новые — с оценкой);
  /// индексы строк (origin) — через remap: старая строка → её новое место. Смещение скролла не меняется.
  public mutating func setListRows(_ i: Int32, heights h: ContiguousArray<Float>, remap: (Int32) -> Int32) {
    let p = Int(nodes[Int(i)].payload)
    lists[p].heights.replace(h)
    lists[p].origin = remap(lists[p].origin)
    lists[p].anchorRow = remap(lists[p].anchorRow)
    if lists[p].pendingRow >= 0 { lists[p].pendingRow = remap(lists[p].pendingRow) }
    markNeedsLayout(i)
  }

  /// k строк сверху (подгрузка старых, решение 2 плана 13): оценки в начало, origin — на k вниз, за своей строкой.
  public mutating func insertListRowsFront(_ i: Int32, count k: Int) {
    let p = Int(nodes[Int(i)].payload)
    lists[p].heights.insertFront(k)
    lists[p].origin += Int32(k)
    lists[p].anchorRow += Int32(k)
    if lists[p].pendingRow >= 0 { lists[p].pendingRow += Int32(k) }
    markNeedsLayout(i)
  }

  /// Прижатие к низу (решение 3 плана 13). fresh — List только что создан: открывается у своего края.
  public mutating func setListAnchoring(_ i: Int32, bottom: Bool, fresh: Bool) {
    let p = Int(nodes[Int(i)].payload)
    if lists[p].bottomAnchored != bottom { lists[p].bottomAnchored = bottom; markNeedsLayout(i) }
    if fresh { lists[p].edge = bottom ? 1 : -1; lists[p].anchorDelta = 0; lists[p].anchorFree = false }   // у края
  }

  /// Якорь по нынешнему смещению (решение 3 плана 13): пользователь сдвинул скролл. У края (низ — у прижатой к низу,
  /// верх — у остальных) — край и сдвиг от него, иначе строка под верхом видимой части и сдвиг в ней. Позиция вне
  /// допустимого (резинка за краем, pull-to-refresh) запоминается как есть — доводка её не отбивает (`anchorFree`).
  public mutating func updateListAnchor(_ i: Int32) {
    let p = Int(nodes[Int(i)].payload)
    let l = lists[p]
    let s = nodes[Int(i)].parent
    let (extent, top) = listViewport(i)
    let total = l.heights.total
    let lo = l.bottomAnchored ? min(0, total - extent) : 0, hi = max(lo, total - extent)
    let y = scrolls[Int(nodes[Int(s)].payload)].offset.y + l.lead + top
    if l.bottomAnchored && y + extent >= total - 1 {
      lists[p].edge = 1
      lists[p].anchorDelta = y - hi
    } else if !l.bottomAnchored && y <= lo + 0.5 {
      lists[p].edge = -1
      lists[p].anchorDelta = y - lo
    } else {
      let row = l.heights.index(at: y)
      lists[p].edge = 0
      lists[p].anchorRow = Int32(row)
      lists[p].anchorUnit = 0
      lists[p].anchorDelta = y - l.heights.prefix(row)
      lists[p].anchorFree = y < lo || y > hi
    }
  }

  /// Довести смещение до якоря после layout (решение 3 плана 13): у края — к краю (плюс резинка пользователя), иначе
  /// строка якоря — туда же, где была. Разница — в смещение скролла и в его поправку `shift`. Резинку за краем и
  /// pull-to-refresh не отбивает (сдвиг от края, `anchorFree`); прочие цели зажаты в допустимое — удалённые строки
  /// ниже якоря не оставляют пустоты за концом. Прижатая к низу с контентом меньше экрана стоит внизу (смещение
  /// отрицательное, отступ снапшот даёт). true — сдвинул.
  public mutating func settleList(_ i: Int32) -> Bool {
    let p = Int(nodes[Int(i)].payload)
    let l = lists[p]
    let s = nodes[Int(i)].parent
    let sp = Int(nodes[Int(s)].payload)
    let (extent, top) = listViewport(i)
    let total = l.heights.total
    let lo = l.bottomAnchored ? min(0, total - extent) : 0, hi = max(lo, total - extent)
    let want: Double
    switch l.edge {
    case 1: want = hi + l.anchorDelta
    case -1: want = lo + l.anchorDelta
    default:
      let row = min(Int(l.anchorRow), l.heights.count)
      let h = row < l.heights.count ? Double(l.heights.heights[row]) : 0
      let raw = l.heights.prefix(row) + (h - extent) * Double(l.anchorUnit) + l.anchorDelta
      want = l.anchorFree ? raw : min(max(raw, lo), hi)
    }
    let d = want - (scrolls[sp].offset.y + l.lead + top)
    guard abs(d) >= 0.01 else { return false }
    scrolls[sp].offset.y += d
    scrolls[sp].shift.y += d
    paintGeneration &+= 1
    return true
  }

  /// y верха рамки скролла (координаты от строки 0), при котором строка row стоит в доле anchorY экрана (0 — верх строки у
  /// верха, 1 — низ строки у низа, 0.5 — посередине), зажатый в допустимое (решение 4 плана 13). Экран — видимая часть
  /// под барами (решение 4 плана 14): её верх ниже рамки на верхний отступ.
  public func listTarget(_ i: Int32, row: Int, anchorY: Float) -> Double {
    let l = lists[Int(nodes[Int(i)].payload)]
    let (extent, top) = listViewport(i)
    let total = l.heights.total
    let y = l.heights.prefix(row) - (extent - Double(l.heights.heights[row])) * Double(anchorY)
    let lo = l.bottomAnchored ? min(0, total - extent) : 0
    return min(max(y, lo), max(lo, total - extent)) - top
  }

  /// Якорь на строку (решение 4 плана 13): доля anchorY строки — в той же доле экрана (при любых замерах этой строки и
  /// строк выше); цель у края — край. Смещение доведёт settleList.
  public mutating func setListAnchor(_ i: Int32, row: Int, anchorY: Float) {
    let p = Int(nodes[Int(i)].payload)
    let l = lists[p]
    let (extent, top) = listViewport(i)
    let total = l.heights.total
    let lo = l.bottomAnchored ? min(0, total - extent) : 0, hi = max(lo, total - extent)
    let y = listTarget(i, row: row, anchorY: anchorY) + top
    lists[p].anchorRow = Int32(row)
    lists[p].anchorUnit = anchorY
    lists[p].anchorFree = false                                   // программный якорь: цель зажата в допустимое
    if l.bottomAnchored && y >= hi - 1 { lists[p].edge = 1; lists[p].anchorDelta = y - hi }
    else if !l.bottomAnchored && y <= lo + 0.5 { lists[p].edge = -1; lists[p].anchorDelta = y - lo }
    else { lists[p].edge = 0; lists[p].anchorDelta = 0 }
  }

  public mutating func setListPending(_ i: Int32, row: Int32, anchorY: Float, edge: Int8 = 0) {
    let p = Int(nodes[Int(i)].payload)
    lists[p].pendingRow = row
    lists[p].pendingAnchor = anchorY
    lists[p].pendingEdge = row < 0 ? 0 : edge
  }

  /// Анимированная прокрутка к target (координаты UIScrollView, решение 4 плана 13): новый номер запроса.
  public mutating func requestScroll(_ s: Int32, to target: SIMD2<Double>) {
    let p = Int(nodes[Int(s)].payload)
    scrolls[p].request &+= 1
    scrolls[p].target = target
    paintGeneration &+= 1
  }

  /// Мгновенная прокрутка к target через поправку (решение 4 плана 13): смещение и shift — на разницу; это прыжок
  /// (решение I2 финальной волны плана 13) — даже на месте он останавливает инерцию.
  public mutating func shiftScroll(_ s: Int32, to target: SIMD2<Double>) {
    let p = Int(nodes[Int(s)].payload)
    scrolls[p].shift += target - scrolls[p].offset
    scrolls[p].offset = target
    markScrollJump(s)
  }

  /// Программная прокрутка без анимации (решение I2 финальной волны плана 13): новый номер прыжка — main встанет в
  /// смещение snapshot'а и остановит инерцию.
  public mutating func markScrollJump(_ s: Int32) {
    scrolls[Int(nodes[Int(s)].payload)].jump &+= 1
    paintGeneration &+= 1
  }

  /// Анимированная прокрутка к строке (решение I1 финальной волны плана 13): цель по нынешним замерам разошлась с
  /// запрошенной больше чем на четверть экрана — новый запрос к новой цели. Мелкие расхождения доводит конец анимации:
  /// перезапуск анимации UIKit на каждом замере копил бы ошибку цели и сбивал её кривую. Без аллокаций.
  public mutating func reaimListRequest(_ i: Int32) {
    let l = lists[Int(nodes[Int(i)].payload)]
    let n = l.heights.count
    guard l.pendingRow >= 0, n > 0 else { return }
    let s = nodes[Int(i)].parent
    let extent = listViewport(i).extent
    let row = l.pendingEdge > 0 ? n - 1 : l.pendingEdge < 0 ? 0 : Int(l.pendingRow)
    guard extent > 0, row < n else { return }
    let y = listTarget(i, row: row, anchorY: l.pendingAnchor) - l.lead
    let sp = scrolls[Int(nodes[Int(s)].payload)]
    guard abs(y - sp.target.y) > extent / 4 else { return }
    requestScroll(s, to: SIMD2(sp.offset.x, y))
  }

  /// Scroll-нода по id payload'а (id не переиспользуются); nil — скролла нет.
  public func scrollNode(id: UInt32) -> Int32? {
    var i = 0
    while i < scrolls.count {
      if scrolls[i].node != RenderTree.none, scrolls[i].id == id { return scrolls[i].node }
      i += 1
    }
    return nil
  }

  /// Геометрия скролла s (решение 5 плана 13).
  public func scrollGeometry(_ s: Int32) -> ScrollGeometry {
    let sp = scroll(s)
    let size = frames[Int(s)].size
    let container = SIMD2(Double(size.x), Double(size.y))
    let insets = SIMD2(Double(sp.margins.x), Double(sp.margins.y))
    let c = nodes[Int(s)].firstChild
    if c != RenderTree.none, nodes[Int(c)].kind == .list {
      let l = list(c)
      let y = sp.offset.y + l.lead
      let top = y + insets.x, bottom = y + container.y - insets.y
      var rows = 0..<0
      if l.heights.count > 0, bottom > top {
        rows = l.heights.index(at: max(0, top))..<(l.heights.index(at: max(0, bottom - 0.001)) + 1)
      }
      return ScrollGeometry(contentOffset: SIMD2(sp.offset.x, y), contentSize: SIMD2(container.x, l.heights.total),
                            containerSize: container, visibleRows: rows, contentInsets: insets, phase: sp.phase)
    }
    return ScrollGeometry(contentOffset: sp.offset, contentSize: SIMD2(Double(sp.contentSize.x), Double(sp.contentSize.y)),
                          containerSize: container, visibleRows: 0..<0, contentInsets: insets, phase: sp.phase)
  }

  /// Фаза скролла s (решение 2 плана 19): наблюдатели её видят — отсюда paintGeneration (commit опубликует).
  public mutating func setScrollPhase(_ s: Int32, _ phase: ScrollPhase) {
    let p = Int(nodes[Int(s)].payload)
    guard scrolls[p].phase != phase else { return }
    scrolls[p].phase = phase
    paintGeneration &+= 1
  }

  /// Допустимое смещение скролла s по его оси в координатах `ScrollGeometry.contentOffset` (решение 2 плана 19): у List —
  /// как у доводки к якорю (короткая прижатая к низу — у низа), у ScrollView — как у UIScrollView с отступами контента.
  public func scrollLimits(_ s: Int32) -> ClosedRange<Double> {
    let c = nodes[Int(s)].firstChild
    if c != RenderTree.none, nodes[Int(c)].kind == .list {
      let l = list(c)
      let (extent, top) = listViewport(c)
      let total = l.heights.total
      let lo = l.bottomAnchored ? min(0, total - extent) : 0
      return (lo - top)...(max(lo, total - extent) - top)
    }
    let sp = scroll(s)
    let m = Int(sp.axis.rawValue)
    let vertical = sp.axis == .vertical
    let top = vertical ? Double(sp.margins.x) : 0, bottom = vertical ? Double(sp.margins.y) : 0
    return -top...max(-top, Double(sp.contentSize[m]) - Double(frames[Int(s)].size[m]) + bottom)
  }

  /// Точки `.viewAligned` (решение 2 плана 19): от скролла s вниз через обёртки с одним живым ребёнком (padding, frame,
  /// стеки) до первой ноды с ≥ 2 живыми детьми (скролл сам — стек) — начала её живых детей по оси скролла в координатах
  /// контента. zstack накладки/подложки (`.overlay {}`/`.background {}`) — обёртка вокруг своей базы (`base`), его
  /// второй ребёнок точек не даёт. Такой ноды нет (один лист, List) — пусто. Без аллокаций, если у `out` хватает capacity.
  func scrollStops(_ s: Int32, into out: inout ContiguousArray<Double>) {
    out.removeAll(keepingCapacity: true)
    let m = Int(scroll(s).axis.rawValue)
    var n = s, base = 0.0
    while true {
      var only = RenderTree.none, live = 0
      if nodes[Int(n)].kind == .zstack && layoutProps[Int(n)].frameFlags != 0 {
        only = self.base(Int(n)); live = only == RenderTree.none ? 0 : 1
      } else {
        var c = nodes[Int(n)].firstChild
        while c != RenderTree.none && live < 2 {
          if !nodes[Int(c)].flags.contains(.ghost) { only = c; live += 1 }
          c = nodes[Int(c)].nextSibling
        }
      }
      if live >= 2 { break }
      guard live == 1 else { return }
      switch nodes[Int(only)].kind {
      case .padding, .frame, .zstack, .hstack, .vstack, .effect: break
      default: return
      }
      base += Double(frames[Int(only)].origin[m])
      n = only
    }
    var c = nodes[Int(n)].firstChild
    while c != RenderTree.none {
      if !nodes[Int(c)].flags.contains(.ghost) { out.append(base + Double(frames[Int(c)].origin[m])) }
      c = nodes[Int(c)].nextSibling
    }
  }

  public mutating func setScrollRefreshable(_ s: Int32, _ on: Bool) {
    let p = Int(nodes[Int(s)].payload)
    guard scrolls[p].refreshable != on else { return }
    scrolls[p].refreshable = on
    paintGeneration &+= 1
  }

  /// `.scrollTargetBehavior(.paging)` (решение 5 плана 16): зеркало ставит `isPagingEnabled`.
  public mutating func setScrollPaging(_ s: Int32, _ on: Bool) {
    let p = Int(nodes[Int(s)].payload)
    guard scrolls[p].paging != on else { return }
    scrolls[p].paging = on
    paintGeneration &+= 1
  }

  /// `.scrollIndicators(_:)` (решение 5 плана 16): `.automatic` — поведение UIKit по умолчанию (видимые).
  public mutating func setScrollIndicators(_ s: Int32, _ v: ScrollIndicatorVisibility) {
    let p = Int(nodes[Int(s)].payload)
    guard scrolls[p].indicators != v else { return }
    scrolls[p].indicators = v
    paintGeneration &+= 1
  }

  /// `.scrollDisabled(_:)` (решение 5 плана 16): выключает только касания — `ScrollController` работает и под ним.
  public mutating func setScrollDisabled(_ s: Int32, _ on: Bool) {
    let p = Int(nodes[Int(s)].payload)
    guard scrolls[p].disabled != on else { return }
    scrolls[p].disabled = on
    paintGeneration &+= 1
  }

  /// `.scrollBounceBehavior(_:)` и `.scrollEdgeHandoff(_:)` (задача 6 подпроекта 21).
  public mutating func setScrollEdges(_ s: Int32, bounce: ScrollBounceBehavior, handoff: Edge.Set) {
    let p = Int(nodes[Int(s)].payload)
    guard scrolls[p].bounce != bounce || scrolls[p].handoff != handoff else { return }
    scrolls[p].bounce = bounce
    scrolls[p].handoff = handoff
    paintGeneration &+= 1
  }

  /// Refresh скролла с id кончился (решение 5 плана 13).
  public mutating func bumpRefreshEpoch(scrollID id: UInt32) {
    guard let s = scrollNode(id: id) else { return }
    let p = Int(nodes[Int(s)].payload)
    scrolls[p].refreshEpoch &+= 1
    paintGeneration &+= 1
  }

  /// Строка у верха видимой части под барами (решение 3 плана 19) — `ScrollGeometry.visibleRows.lowerBound`.
  func listTopRow(_ i: Int32) -> Int {
    let l = lists[Int(nodes[Int(i)].payload)]
    let sp = scrolls[Int(nodes[Int(nodes[Int(i)].parent)].payload)]
    return l.heights.index(at: max(0, sp.offset.y + l.lead + Double(sp.margins.x)))
  }

  /// Строки, которые должны быть построены (решение 5): под смещением скролла-родителя [offset − before,
  /// offset + размер + after], где по направлению последнего сдвига запас ahead экранов, против — behind, в покое —
  /// по экрану. До первого layout размер скролла 0: окно — одна строка под offset, у прижатой к низу — последняя (Scene
  /// достроит после layout).
  public func listRange(_ i: Int32) -> Range<Int> {
    let l = lists[Int(nodes[Int(i)].payload)]
    let n = l.heights.count
    guard n > 0 else { return 0..<0 }
    let s = nodes[Int(i)].parent
    precondition(s != RenderTree.none && nodes[Int(s)].kind == .scroll, ".list \(i) — не ребёнок .scroll")
    let sp = scrolls[Int(nodes[Int(s)].payload)]
    precondition(sp.axis == .vertical, "List только вертикальный")
    let extent = Double(frames[Int(s)].size.y)
    // Прижатая к низу до первого layout (решение 3 плана 13): окно — у конца. Строка 0 не строится зря: её
    // onAppear/onDisappear — триггер подгрузки ленты.
    let o = extent == 0 && l.edge == 1 ? l.heights.total : sp.offset.y + l.lead
    let before = extent * (sp.direction < 0 ? ScrollTuning.ahead : sp.direction > 0 ? ScrollTuning.behind : 1)
    let after = extent * (sp.direction > 0 ? ScrollTuning.ahead : sp.direction < 0 ? ScrollTuning.behind : 1)
    let lo = l.heights.index(at: o - before)
    var hi = min(n, l.heights.index(at: o + extent + after) + 1)
    // ponytail: строки высотой < 1pt всё ещё дают широкое окно (несколько строк на пункт диапазона) — здесь
    // только потолок «не больше одной строки на пункт», не честная минимальная высота при windowing.
    // Апгрейд — минимальная высота строки, учитываемая в index(at:)/windowing.
    hi = min(hi, lo + Int((extent + before + after).rounded(.up)) + 1)
    return lo..<hi
  }
}
