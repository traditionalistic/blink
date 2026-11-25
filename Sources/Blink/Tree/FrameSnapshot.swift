/// Снимок кадра для render thread: только видимое, абсолютные координаты, painter's order.
/// Value-тип с массивами: передача в другой тред — retain буферов (спек §3).
public struct FrameSnapshot: Sendable {
  @frozen public enum OpKind: UInt8, Sendable {
    case rect, pushClip, popClip, text, image, pushScroll, popScroll, hit, pushGroup, popGroup, backdrop
    /// Липкое поддерево (решение 3 плана 19): между ними op'ы сдвинуты вниз на `stickyShift` записи `paint`.
    case pushSticky, popSticky
  }

  /// Текстовый op: шейпинг (разделяемый класс) и цвет. Глифы в квады превращает render thread (DisplayListBuilder).
  public struct TextRun: Sendable {
    public var shaped: ShapedText
    public var color: RGBA
    public init(shaped: ShapedText, color: RGBA) { self.shaped = shaped; self.color = color }
  }

  @frozen public struct Op: Equatable, Sendable {
    public var kind: OpKind
    /// Переиспользуемый слот ноды в RenderTree, а не стабильный id: removeSubtree кладёт индекс во freeList,
    /// и следующий makeNode отдаёт его другой ноде. Разыменовывать только на UIActor и только против того
    /// поколения дерева, из которого снят snapshot; вне UIActor — непрозрачный токен. Hit-test адресует цели по
    /// PaintProps.hitID, а не по node.
    public var node: Int32
    /// .rect: индекс в paint; .text: индекс в texts; .image: payload ноды (ImagePayload); .pushScroll/.popScroll:
    /// индекс в scrolls; .hit: индекс в hits; .pushClip — индекс в clipShapes или −1 (решение 4 плана 11); иначе -1.
    /// .pushGroup/.backdrop — индекс в effects (решения 5, 6 плана 12); .pushSticky/.popSticky — индекс в stickies.
    public var paint: Int32
    public var opacity: Float     // произведение opacity по пути от корня
    public var frame: Rect        // абсолютный frame; для clip — область scissor
    /// Индекс записи в `transforms` (решение 2 плана 8): преобразование, приложенное к frame; 0 — тождество.
    /// У .pushClip/.popClip — внешняя часть цепочки, не сложенная в frame (решение 3): `outer` записи ноды, когда запись
    /// на уровне скролла clip'а (её часть уже в frame через `cull`), и сама запись, когда она из внешнего скролла.
    /// Экранное преобразование — `screenTransforms`/`HitTester`, со сдвигами скроллов на момент кадра.
    public var transform: Int32
    public init(kind: OpKind, node: Int32, paint: Int32, opacity: Float, frame: Rect, transform: Int32 = 0) {
      self.kind = kind; self.node = node; self.paint = paint; self.opacity = opacity; self.frame = frame
      self.transform = transform
    }
  }

  /// Скролл кадра (решение 3). frame — в op-пространстве объемлющего контекста; op'ы между pushScroll и popScroll —
  /// в op-пространстве этого скролла: экран = op − Σ(offset − anchor) по всем объемлющим скроллам.
  public struct ScrollInfo: Equatable, Sendable {
    public var id: UInt32
    public var axis: Axis
    public var parent: Int32                 // индекс объемлющего скролла в scrolls, -1 — нет
    public var frame: Rect
    /// Левый верхний угол в координатах superview UIScrollView: сцены (parent -1) или контента родительского скролла.
    public var origin: SIMD2<Double>
    public var contentSize: SIMD2<Float>
    /// Координата, от которой отсчитаны op'ы внутри, — в координатах UIScrollView: 0 у ScrollView; у List — base окна
    /// минус lead (ноль — верх строки-origin, решение 2 плана 13).
    public var anchor: SIMD2<Double>
    /// Смещение, под которое UIActor делал culling (render thread без свежего смещения берёт его).
    public var offset: SIMD2<Double>
    /// Скролл в RTL (решение 2 плана 10): свежий горизонтальный UIScrollView встаёт в конец контента.
    public var rightToLeft = false
    /// Отступ над нулём координат UIScrollView (решение 2 плана 13): у List — высота строк над origin, верхний отступ
    /// контента и место под коротким прижатым к низу контентом; у ScrollView — верхний отступ (contentInset.top).
    public var leading: Double = 0
    /// Высота строк List над origin (у ScrollView — 0): координаты ScrollGeometry — координаты UIScrollView плюс lead по оси
    /// (решение 2 плана 19, доводка на main).
    public var lead: Double = 0
    /// Отступы контента по вертикали (решение 4 плана 14): x — сверху, y — снизу (contentInset.bottom, индикатор).
    public var margins: SIMD2<Float> = .zero
    /// Накопленная поправка смещения (решение 3 плана 13): ScrollOffsets прибавляет к смещению main'а то, что main ещё
    /// не применил; main применяет разницу к contentOffset.
    public var shift: SIMD2<Double> = .zero
    /// Анимированная прокрутка: номер и цель в координатах UIScrollView (решение 4 плана 13).
    public var request: UInt32 = 0
    public var target: SIMD2<Double> = .zero
    /// Номер программной прокрутки без анимации (решение I2 финальной волны плана 13): сменился — main ставит `offset`
    /// через setContentOffset(animated: false) и останавливает инерцию.
    public var jump: UInt32 = 0
    /// pull-to-refresh (решение 5 плана 13).
    public var refreshable = false
    public var refreshEpoch: UInt32 = 0
    /// UIScrollView зеркала принимает касания (решение 8 плана 14): false — скролл под `.allowsHitTesting(false)`.
    public var interactive = true
    /// Пейджинг, видимость индикаторов и выключение прокрутки (решение 5 плана 16): зеркало ставит `isPagingEnabled`,
    /// `showsVertical/HorizontalScrollIndicator`, `isScrollEnabled`.
    public var paging = false
    public var indicators: ScrollIndicatorVisibility = .automatic
    public var disabled = false
    /// Резинка и края отдачи жеста (задача 6 подпроекта 21): зеркало ставит `alwaysBounce…` и
    /// `BlinkScrollView.handoff`.
    public var bounce: ScrollBounceBehavior = .automatic
    public var handoff: Edge.Set = []

    /// Сдвиг op-пространства при смещении o: экран = op − delta. Разность в Double — и o, и anchor бывают ~10^6.
    public func delta(_ o: SIMD2<Double>) -> SIMD2<Float> { SIMD2<Float>(o - anchor) }

    /// То, что нужно зеркалу UIScrollView на main (решение 9): всё, кроме offset и anchor — они меняются на каждом
    /// кадре прокрутки, и main не должен дёргаться от них.
    public func sameGeometry(_ o: ScrollInfo) -> Bool {
      id == o.id && axis == o.axis && parent == o.parent && origin == o.origin && frame.size == o.frame.size
        && contentSize == o.contentSize && rightToLeft == o.rightToLeft && leading == o.leading && margins == o.margins
        && shift == o.shift && request == o.request && jump == o.jump && refreshable == o.refreshable
        && refreshEpoch == o.refreshEpoch && interactive == o.interactive && paging == o.paging
        && indicators == o.indicators && disabled == o.disabled && bounce == o.bounce && handoff == o.handoff
    }

    public static func sameGeometry(_ a: ContiguousArray<ScrollInfo>, _ b: ContiguousArray<ScrollInfo>) -> Bool {
      guard a.count == b.count else { return false }
      var i = 0
      while i < a.count {
        if !a[i].sameGeometry(b[i]) { return false }
        i += 1
      }
      return true
    }
  }

  /// Цель hit-test'а (решение 7): op .hit ссылается сюда через paint.
  public struct HitTarget: Equatable, Sendable {
    public var id: UInt32
    public var mask: GestureMask
    /// Ось drag-цели и выдержка long press (PaintProps.hitAxis/hitDuration, решение 4 плана 16): main решает по ним,
    /// начинать ли pan и сколько ждать long press. axis — рядом с mask, в padding'е: stride 16.
    public var axis: UInt8 = 0
    /// Индекс op'а сразу за поддеревом цели: hit-op'ы с индексом в (свой, end) — её потомки (решение 8 плана 14).
    public var end: Int32
    public var duration: Float = 0
    /// id заслона `.contentShape()` (решение 8 плана 14): обработчика нет, цели ниже он закрывает.
    public static let occluder: UInt32 = .max
  }

  /// Остров кадра (решение 7 плана 7): видимый лист .island. Main кладёт его UIView в контейнер (сцена или контент
  /// UIScrollView скролла `container`) по origin/size с прозрачностью opacity.
  public struct IslandItem: Equatable, Sendable {
    public var id: UInt32
    public var container: Int32
    public var origin: SIMD2<Double>
    public var size: SIMD2<Float>
    public var opacity: Float
    /// Число op'ов кадра до острова (решение 8 плана 14): hit-op с индексом ≥ order нарисован над ним.
    public var order: Int32
    /// UIView острова принимает касания (решение 8 плана 14): false — остров под `.allowsHitTesting(false)`.
    public var interactive: Bool
    /// Предложенная листу ширина (решение 3 плана 16, поправка I2 ревью задачи 2) — `c.max.x` его последнего layout;
    /// host меряет sizeThatFits по ней (∞ — по ширине host'а). Меняется вместе с constraints листа, не с его размером.
    public var proposal: Float = .infinity

    /// То, что нужно зеркалу островов на main: всё, кроме order — он сдвигается, когда соседний List при прокрутке
    /// меняет число op'ов перед островом, а host читает его из свежего snapshot'а (`SnapshotSource.isCovered`).
    public static func sameMirror(_ a: ContiguousArray<IslandItem>, _ b: ContiguousArray<IslandItem>) -> Bool {
      guard a.count == b.count else { return false }
      var i = 0
      while i < a.count {
        var x = a[i]
        x.order = b[i].order
        if x != b[i] { return false }
        i += 1
      }
      return true
    }
  }

  /// Форма clip'а кадра (решение 4 плана 11): рамка ноды в op-пространстве её скролла, радиусы и ПОЛНЫЙ индекс её
  /// преобразования (у op'а clip'а — только внешняя часть цепочки). Render thread строит по ней ShapeClip под сдвиги
  /// скроллов. `pushClip.paint` — индекс сюда; −1 — формы нет (хватает scissor'а).
  public struct ClipShapeInfo: Equatable, Sendable {
    public var frame: Rect
    public var radii: SIMD4<Float>
    public var transform: Int32
  }

  /// Эффект кадра (решения 5, 6 плана 12): у .pushGroup — blur (σ в points ноды; 0 — только композит), у .backdrop —
  /// радиусы и насыщенность подложки, σ. Рамка ноды — у самого `Op` (`op.frame`), здесь её не дублируем (решение M6
  /// финальной волны плана 12: DisplayListBuilder всегда берёт рамку из op'а, поле было мёртвым). `Op.paint` — индекс сюда.
  /// Эффект слоя (решение 2 плана 20) — у .pushGroup: функция (id в `effectFunctions`, 0 — нет), параметры и запас выборки
  /// в points ноды (`inset`): слой — рамка ноды, раздутая на него. Стекло (решение 3 плана 20) — у .backdrop: `parameters.x` —
  /// сила преломления, `.y` — яркость кромки; нули — материал.
  public struct EffectInfo: Equatable, Sendable {
    public var radii: SIMD4<Float>
    public var blur: Float
    public var saturation: Float
    public var function: Int32 = 0
    public var parameters: SIMD4<Float> = .zero
    public var inset: SIMD2<Float> = .zero
    /// Сдвиг размытой копии слоя эффекта (`.contentShadow`, Task 10 плана 21; её σ — `blur`), points ноды.
    public var offset: SIMD2<Float> = .zero
  }

  /// Липкий заголовок кадра (решение 3 плана 19). Всё — по y в op-пространстве скролла `scroll` при смещении UIActor:
  /// `top` — верх обычного места заголовка, `viewportTop` — верх видимой части под барами (рамка скролла + `margins.x`),
  /// `limit` — наибольший сдвиг: верх следующего липкого того же скролла минус своя высота минус top (не меньше 0; у
  /// последнего — +∞). Сдвиг вниз при сдвигах скроллов на момент кадра —
  /// `clamp(viewportTop − top + (delta_scroll − delta_UIActor).y, 0, limit)` (`FrameSnapshot.stickyShift`): под смещением
  /// UIActor — `clamp(viewportTop − top, 0, limit)`.
  public struct StickyInfo: Equatable, Sendable {
    public var scroll: Int32
    public var top: Float
    public var viewportTop: Float
    public var limit: Float
  }

  /// Рамка наблюдаемой ноды (решение 7 плана 14): в координатах сцены под смещениями UIActor.
  public struct GeometryItem: Equatable, Sendable {
    public var node: Int32
    public var frame: Rect
    /// Видимая часть ближайшего скролла в координатах сцены (решение 7 плана 21): его рамка под рамками объемлющих
    /// скроллов и экраном; вне скролла — экран.
    public var visible: Rect
  }

  /// Преобразование кадра (решение 2 плана 8): своё преобразование ноды в op-пространстве её скролла, запись предка и
  /// скролл, в чьём op-пространстве лежит нода. Экранное преобразование зависит от сдвигов скроллов и считается на
  /// render thread и в hit-test'е (`screenTransforms`); статическую композицию через границу скролла не собрать — сдвиг
  /// скролла между ними известен только в момент кадра.
  public struct Transform: Equatable, Sendable {
    /// T(c)·R·S·T(−c) в op-пространстве скролла `scroll`.
    public var local: Affine2D
    /// Индекс записи ближайшего трансформированного предка; 0 — нет.
    public var parent: Int32
    /// Индекс в `scrolls` скролла, в op-пространстве которого лежит нода; −1 — сцена.
    public var scroll: Int32
    /// Композиция с предками из того же скролла (решение 3): culling и box в op-пространстве этого скролла.
    public var cull: Affine2D
    /// Индекс записи ближайшего предка из ДРУГОГО скролла (решение 3): часть цепочки, не сложенная в `cull`. Её несёт
    /// clip-op (`Op.transform`), когда запись ноды на уровне скролла clip'а; clip ноды из вложенного скролла несёт саму
    /// запись. 0 — нет (цепочка не выходит за свой скролл).
    public var outer: Int32
    /// Индекс в `stickies` липкого заголовка скролла `scroll`, внутри которого нода (решение 3 плана 19); −1 — нет.
    public var sticky: Int32 = -1
    public static let root = Transform(local: .identity, parent: 0, scroll: -1, cull: .identity, outer: 0)
  }

  public var generation: UInt64 = 0
  public var viewport: SIMD2<Float> = .zero
  /// Нижняя вставка (клавиатура), с которой разложен корень этого кадра (решение 6 плана 10): host по ней понимает,
  /// что раскладка догнала клавиатуру.
  public var keyboardInset: Float = 0
  /// Вставки кадра (решение 1 плана 14): физические (leading — левый край), низ — safe area или клавиатура, что выше.
  /// По ним фон тянется до края экрана (решение 3).
  public var safeArea = Insets.zero
  public internal(set) var ops: ContiguousArray<Op> = []
  public internal(set) var paint: ContiguousArray<PaintProps> = []
  public internal(set) var texts: ContiguousArray<TextRun> = []
  /// Тон шаблонных картинок (решение 3 плана 21): по одному на `.image`-op с битом шаблона, в порядке op'ов —
  /// DisplayListBuilder идёт по ним подряд. `paint.fill` ноды.
  public internal(set) var imageTints: ContiguousArray<RGBA> = []
  /// Длительность `fadeIn` картинок (решение 4 плана 21): по одной на `.image`-op с битом затухания, в порядке op'ов —
  /// как `imageTints`. Из `RenderTree.imageFades`.
  public internal(set) var imageFades: ContiguousArray<Float> = []
  public internal(set) var scrolls: ContiguousArray<ScrollInfo> = []
  public internal(set) var hits: ContiguousArray<HitTarget> = []
  /// Accessibility кадра (решения 2–4 плана 7): пусто, пока сцене не включили accessibility.
  public internal(set) var accessibility: ContiguousArray<AccessibilityItem> = []
  /// Острова кадра (решение 7 плана 7): видимые листья .island. Metal их не рисует — main кладёт их UIView сам.
  public internal(set) var islands: ContiguousArray<IslandItem> = []
  /// Формы clip'ов кадра (решение 4 плана 11): `Op.pushClip.paint` — индекс сюда, −1 — формы нет.
  public internal(set) var clipShapes: ContiguousArray<ClipShapeInfo> = []
  /// Эффекты кадра (решения 5, 6 плана 12): `Op.pushGroup/.backdrop.paint` — индекс сюда.
  public internal(set) var effects: ContiguousArray<EffectInfo> = []
  /// Преобразования кадра (решение 2 плана 8) — дерево: op.transform — индекс сюда; 0 — тождество (`.root`), есть всегда.
  public internal(set) var transforms: ContiguousArray<Transform> = [.root]
  /// Рамки нод с `.onGeometryChange` (решение 7 плана 14): узел и его рамка в координатах сцены.
  public internal(set) var geometry: ContiguousArray<GeometryItem> = []
  /// Липкие заголовки кадра (решение 3 плана 19): `Op.pushSticky.paint` — индекс сюда.
  public internal(set) var stickies: ContiguousArray<StickyInfo> = []
  /// Таблица градиентов дерева (решение 4 плана 19, `RenderTree.gradients`): ссылка на её буфер (COW), не копия;
  /// `PaintProps.gradient` — id в ней.
  public internal(set) var gradients: ContiguousArray<GradientStop> = []
  /// `RenderTree.gradientsVersion` (решение I1 финальной волны плана 19).
  public internal(set) var gradientsVersion: UInt64 = 0
  /// Функции эффектов слоя (решение 2 плана 20, `RenderTree.effectFunctions`): ссылка (COW); `EffectInfo.function` —
  /// id в ней (с 1).
  public internal(set) var effectFunctions: ContiguousArray<EffectFunction> = []
  /// Скретч SnapshotBuilder (решение 3 плана 19): липкие, отложенные до конца детей своего скролла, — аргументы visit и
  /// рамка ноды. Стек по скроллам; вне build пуст. Без липких не трогается (ни одной аллокации).
  struct PendingSticky: Sendable {
    var node: Int32
    var frame: Rect
    var origin: SIMD2<Float>
    var opacity: Float, absolute: Float
    var xform: Int32, access: Int32
    var muted: Bool, interactive: Bool
  }
  var pendingStickies: ContiguousArray<PendingSticky> = []

  public init() {}

  public mutating func reset() {
    ops.removeAll(keepingCapacity: true)
    paint.removeAll(keepingCapacity: true)
    texts.removeAll(keepingCapacity: true)
    imageTints.removeAll(keepingCapacity: true)
    imageFades.removeAll(keepingCapacity: true)
    scrolls.removeAll(keepingCapacity: true)
    hits.removeAll(keepingCapacity: true)
    accessibility.removeAll(keepingCapacity: true)
    islands.removeAll(keepingCapacity: true)
    clipShapes.removeAll(keepingCapacity: true)
    effects.removeAll(keepingCapacity: true)
    transforms.removeAll(keepingCapacity: true)
    transforms.append(.root)
    geometry.removeAll(keepingCapacity: true)
    stickies.removeAll(keepingCapacity: true)
  }
}

extension FrameSnapshot {
  /// Экранные преобразования инстансов (решение 4 плана 8): out[k] переводит координаты инстанса — op-пространство минус
  /// суммарный сдвиг объемлющих скроллов — в экран: G_k = G_parent ∘ T(−c_k) ∘ local_k ∘ T(c_k), c_k — суммарный сдвиг
  /// скролла ноды и его предков. deltas — сдвиги скроллов (ScrollOffsets.deltas); пусто — под offset UIActor. shifts —
  /// скретч. Без аллокаций при сохранённых ёмкостях.
  func screenTransforms(deltas: ContiguousArray<SIMD2<Float>>, into out: inout ContiguousArray<Affine2D>,
                        shifts: inout ContiguousArray<SIMD2<Float>>) {
    shifts.removeAll(keepingCapacity: true)
    var i = 0
    while i < scrolls.count {
      let d = i < deltas.count ? deltas[i] : scrolls[i].delta(scrolls[i].offset)
      let p = Int(scrolls[i].parent)
      shifts.append(p < 0 ? d : shifts[p] + d)          // родитель в scrolls всегда раньше ребёнка
      i += 1
    }
    out.removeAll(keepingCapacity: true)
    out.append(.identity)
    var k = 1
    while k < transforms.count {
      let e = transforms[k]
      var c = e.scroll < 0 ? SIMD2<Float>.zero : shifts[Int(e.scroll)]
      if e.sticky >= 0 { c.y -= stickyShift(Int(e.sticky), deltas: deltas) }   // липкий сдвигает вниз: экран = op − c
      var g = e.local
      g.t += e.local.linear(c) - c                        // T(−c) ∘ local ∘ T(c)
      let screen = out[Int(e.parent)].concatenating(g)
      out.append(screen)
      k += 1
    }
  }
}

extension FrameSnapshot {
  /// Сдвиг вниз липкого `k` (решение 3 плана 19) при сдвигах скроллов deltas (ScrollOffsets.deltas; пусто — под offset
  /// UIActor): `clamp(viewportTop − top + (delta − delta_UIActor).y, 0, limit)` — см. `StickyInfo`.
  func stickyShift(_ k: Int, deltas: ContiguousArray<SIMD2<Float>>) -> Float {
    let st = stickies[k]
    let s = Int(st.scroll)
    let d = s < deltas.count ? deltas[s].y - scrolls[s].delta(scrolls[s].offset).y : 0
    return min(max(st.viewportTop - st.top + d, 0), st.limit)
  }
}

public enum SnapshotBuilder {
  /// Чистая: `out` определяется деревом, root, viewport и safeArea. Нода перед детьми, дети по nextSibling.
  /// Culling: rect вне текущего clip не попадает (с тенью — по прямоугольнику, раздутому на blur + |offset|);
  /// поддерево ноды с clipsChildren и пустым clip пропускается целиком;
  /// эффективная opacity 0 пропускает поддерево; text/image — без rect'а. Все проверки — по ограничивающему
  /// прямоугольнику образа в op-пространстве текущего скролла (`cull`; без трансформа — сам frame).
  /// Скролл: clip по своему frame, op'ы детей — в его op-пространстве, culling — по видимой части под offset
  /// UIActor плюс snapshotOverscan экранов (решения 3, 4). Нода с hitID даёт .hit-op перед своими op'ами.
  /// Смещение ноды (`RenderTree.offsets`) сдвигает её frame и поддерево.
  /// `accessibility` — собрать записи accessibility (решение 3 плана 7); выключено — ни записей, ни поиска.
  /// Лист .island — запись в `islands`, не op.
  /// `generation` не трогает — её ставит владелец. `safeArea` — вставки кадра (решение 1 плана 14): фон с
  /// `safeAreaEdges` вне скролла и без трансформа тянется до края экрана на краях, которых касается (решение 3).
  /// Трансформ ноды (решение 2 плана 8): op'ы ноды и поддерева несут индекс преобразования в `transforms`, frames —
  /// в прежних координатах; culling, clip, accessibility и острова — по ограничивающему прямоугольнику образа.
  /// Группа (решение 5 плана 12) — .pushGroup/.popGroup вокруг поддерева, op'ы внутри — с opacity относительно
  /// группы; подложка — .backdrop перед группой и rect'ом ноды. Эффект слоя (решение 2 плана 20) — та же группа с функцией.
  /// Липкий заголовок (решение 3 плана 19) — после остальных детей своего вертикального скролла, в .pushSticky/.popSticky.
  public static func build(_ tree: RenderTree, root: Int32, viewport: SIMD2<Float>, safeArea: Insets = .zero,
                           accessibility: Bool = false, into out: inout FrameSnapshot) {
    out.reset()
    out.viewport = viewport
    out.safeArea = safeArea
    out.gradients = tree.gradients
    out.gradientsVersion = tree.gradientsVersion
    out.effectFunctions = tree.effectFunctions
    visit(tree, root, origin: .zero, opacity: 1, absolute: 1, clip: Rect(origin: .zero, size: viewport), scroll: -1,
          xform: 0, access: accessibility ? -1 : noAccess, muted: false, live: true, interactive: true, sticky: -1,
          into: &out)
  }

  /// `access` у visit: −1 — записи accessibility свободны (элемент верхнего уровня), ≥ 0 — индекс владельца (части),
  /// noAccess — не писать (accessibility выключена или поддерево скрыто). `muted` — поддерево ноды со своей подписью
  /// (решение 2 плана 7): подписи внутри не нужны, тексты не пишутся. `interactive` — поддерево принимает касания
  /// (решение 8 плана 14): под `.allowsHitTesting(false)` ни hit-op'ов, острова и скроллы без касаний. `sticky` — индекс
  /// в `stickies` липкого заголовка скролла `scroll`, внутри которого поддерево (решение 3 плана 19); −1 — нет: липкая
  /// нода откладывается до конца детей скролла (visitStickies), внутри липкого — обычная.
  private static let noAccess: Int32 = -2

  private static func visit(_ tree: RenderTree, _ i: Int32, origin: SIMD2<Float>, opacity: Float, absolute: Float,
                            clip: Rect, scroll: Int32, xform: Int32, access: Int32, muted: Bool, live: Bool,
                            interactive: Bool, sticky: Int32, into out: inout FrameSnapshot) {
    let n = Int(i)
    let p = tree.paint[n]
    // opacity — в пространстве объемлющей группы (решение 5 плана 12: opacity группы — у её композита), absolute — от
    // корня: острова (UIView) в текстуру группы не входят.
    let a = opacity * p.opacity
    let total = absolute * p.opacity
    if total <= 0 { return }
    // Смещение ноды (решение 3 плана 6): сдвигает её frame и через origin детей — всё поддерево; layout его не видит.
    let frame = tree.frames[n].offset(by: origin + tree.offsets[n])
    // Липкий заголовок (решение 3 плана 19) ближайшего вертикального скролла — после остальных детей скролла.
    if sticky < 0, scroll >= 0, live, tree.nodes[n].flags.contains(.sticky), !tree.nodes[n].flags.contains(.ghost),
       out.scrolls[Int(scroll)].axis == .vertical {
      out.pendingStickies.append(FrameSnapshot.PendingSticky(node: i, frame: frame, origin: origin, opacity: opacity,
                                                             absolute: absolute, xform: xform, access: access,
                                                             muted: muted, interactive: interactive))
      return
    }
    // Призрак (решение 2 плана 9): рисуется, но без целей жестов, accessibility и островов — вместе с поддеревом.
    let live = live && !tree.nodes[n].flags.contains(.ghost)
    let interactive = interactive && !tree.nodes[n].flags.contains(.noHits)
    // Трансформ (решение 2 плана 8): op'ы ноды и поддерева — в прежних координатах плюс индекс преобразования;
    // экранное преобразование считается позже, со сдвигами скроллов на момент кадра (screenTransforms/HitTester).
    var xform = xform
    let tf = tree.transforms[n]
    if !tf.isIdentity {
      let local = tf.affine(in: frame)
      let parent = out.transforms[Int(xform)]
      let sameScroll = xform != 0 && parent.scroll == scroll
      let cull = sameScroll ? parent.cull.concatenating(local) : local
      let outer = sameScroll ? parent.outer : xform
      out.transforms.append(FrameSnapshot.Transform(local: local, parent: xform, scroll: scroll, cull: cull, outer: outer,
                                                    sticky: sticky))
      xform = Int32(out.transforms.count - 1)
    }
    // Culling — в op-пространстве текущего скролла: предки из внешних скроллов на него не влияют (решение 3).
    let entry = out.transforms[Int(xform)]
    let transformedHere = xform != 0 && entry.scroll == scroll
    let box = transformedHere ? entry.cull.bounds(frame) : frame
    // Clip несёт индекс внешней части цепочки, не сложенной в box (решение 3): рамка clip'а уже учитывает трансформы
    // того же скролла, остаток — на render thread/hit-test'е (screenTransforms), как у .hit (решение 5).
    let clipXform: Int32 = transformedHere ? entry.outer : xform
    // Геометрия (решение 7 плана 14): рамка (под трансформом — образ в своём скролле) минус сдвиги объемлющих скроллов.
    // ponytail: под трансформом — ограничивающий прямоугольник образа в своём скролле (box), не экранная рамка: поворот
    // её раздувает, трансформ предка из внешнего скролла не учтён. Апгрейд — экранное преобразование (screenTransforms)
    // или точные углы образа.
    // Видимая часть (решение 7 плана 21) — пересечение рамок скроллов цепочки, каждая сдвинута в координаты своего
    // родителя, и экрана. ponytail: рамка скролла целиком — полосы под барами (`margins`, safeAreaInset) считаются
    // видимыми; апгрейд — сузить рамку на margins, если автоплей под полупрозрачным баром помешает.
    if live, tree.nodes[n].flags.contains(.watchesGeometry) {
      var f = box, v = Rect.infinite
      var k = scroll
      while k >= 0 {
        let s = out.scrolls[Int(k)], d = s.delta(s.offset)
        f.origin -= d
        v = v.offset(by: -d).intersection(s.frame)
        k = s.parent
      }
      if sticky >= 0 { f.origin.y += out.stickyShift(Int(sticky), deltas: []) }
      out.geometry.append(FrameSnapshot.GeometryItem(node: i, frame: f,
                                                     visible: v.intersection(Rect(origin: .zero, size: out.viewport))))
    }
    var hitIndex = -1
    var menuStart = -1
    if live, interactive, p.hitID != 0, !p.hitMask.isEmpty, box.intersects(clip) {
      out.ops.append(Op(kind: .hit, node: i, paint: Int32(out.hits.count), opacity: a, frame: frame, transform: xform))
      out.hits.append(FrameSnapshot.HitTarget(id: p.hitID, mask: p.hitMask, axis: p.hitAxis, end: 0,
                                              duration: p.hitDuration))
      hitIndex = out.hits.count - 1
      if access != noAccess, p.hitMask.contains(.contextMenu) { menuStart = out.accessibility.count }
    }
    // Конец поддерева цели (решение 8 плана 14). На уровне функции, ДО defer'а группы: defer'ы — LIFO, этот отработает
    // последним — после детей и popGroup (defer внутри if отработал бы сразу на выходе из блока).
    defer {
      if hitIndex >= 0 { out.hits[hitIndex].end = Int32(out.ops.count) }
      if menuStart >= 0 { associateContextMenu(p.hitID, from: menuStart, owner: access, into: &out) }
    }
    // Accessibility (решение 2 плана 7): нода, ставшая элементом, — владелец записей своих детей.
    var muted = muted
    var idFrom: Int32 = -1
    var record: Int32 = -1
    let access = access == noAccess || !live ? noAccess
      : accessibility(tree, i, frame: box, clip: clip, scroll: scroll, access: access, interactive: interactive,
                      muted: &muted, idFrom: &idFrom, record: &record, into: &out)
    // Конец поддерева записи ноды (решения 3, 5 плана 18) — после детей, как у цели жеста.
    defer { if record >= 0 { finishRecord(Int(record), into: &out) } }
    // Нода только с `.accessibilityIdentifier` (решение C2 ревью задачи 1 плана 18): после поддерева — её id элементам
    // без своего. Вложенная такая нода отработала раньше — ближайшая побеждает.
    defer { if idFrom >= 0 { inheritIdentifier(tree.accessibility[Int(tree.nodes[n].payload)].identifier, from: idFrom,
                                               into: &out) } }
    // Фон до края экрана (решение 3 плана 14): вне скролла и без трансформа, на краях, которых нода касается.
    var paintFrame = frame
    if p.safeAreaEdges.rawValue != 0, scroll < 0, xform == 0 {
      paintFrame = frame.extendedToScreen(p.safeAreaEdges, rtl: tree.nodes[n].flags.contains(.rightToLeft),
                                          safe: out.safeArea, viewport: out.viewport)
    }
    // Круг (решение 1 плана 17, PaintProps.isCircle): paint-frame ужимается в центрированный квадрат по меньшей
    // стороне — иначе прямоугольная нода дала бы капсулу (SDF клэмпит одинаковый радиус в половину меньшей стороны
    // независимо от формы рамки). Hit-test (frame, выше) формы не видит — только рамку ноды целиком.
    if p.isCircle {
      let side = min(paintFrame.size.x, paintFrame.size.y)
      paintFrame = Rect(origin: paintFrame.origin + (paintFrame.size - SIMD2(side, side)) * 0.5, size: SIMD2(side, side))
    }
    // Обводка по центру контура (PaintProps.centeredStroke, решение M6 ревью Task 2 плана 17): paint-frame — после
    // квадрата круга — раздувается на половину линии; радиусы — ниже, у копии paint в снимке. Culling — по нему же.
    let outset: Float = p.centeredStroke ? p.borderWidth * 0.5 : 0
    if outset > 0 { paintFrame = paintFrame.insetBy(-outset) }
    // Подложка (решение 6 плана 12): перед группой и своим rect'ом — размывает нарисованное под нодой раньше.
    // Стекло (решение 3 плана 20, `PaintProps.glass`): преломление (сила 1) и кромка — в `parameters`. Код — здесь, не в
    // @inline(never)-функции: вынос (с paint или полями аргументами) стоил `anim 2k transform` UIActor +6 %.
    if p.backdropBlur > 0, box.intersects(clip) {
      out.ops.append(Op(kind: .backdrop, node: i, paint: Int32(out.effects.count), opacity: a, frame: paintFrame,
                        transform: xform))
      out.effects.append(FrameSnapshot.EffectInfo(radii: p.radii, blur: p.backdropBlur, saturation: p.backdropSaturation,
                                                  parameters: p.glass == 0 ? .zero : SIMD4(1, Float(p.glass - 1) / 100, 0, 0)))
    }
    // Группа (решение 5 плана 12): поддерево — в свою текстуру; op'ы внутри — с opacity относительно группы, её opacity —
    // у .pushGroup. Размытое поддерево культится по clip'у, раздутому на 3σ: содержимое за краем попадает в размытие.
    // compositingGroup без размытия реально заводит группу только при a < 1 (решение M5 финальной волны плана 12):
    // при composite-opacity == 1 результат пиксель-в-пиксель совпадает с прямым рисованием (блендов у Blink нет) —
    // офскрин-проход не стоит своей цены, а переключение при анимации к 1/от 1 незаметно (M3/M4 — соседние потолки).
    // Эффект слоя (решение 2 плана 20): группа с функцией (effectGroup), её opacity — у содержимого. Нода .effect несёт
    // compositingGroup в paint (setEffect) — по нему visit и смотрит на эффект: проверка вида на каждой ноде стоила
    // ≈ 2 ns (snapshot `declarative 2k` +7 %). fx — индекс эффекта; −2 — тождественный (слоя нет вовсе); −1 — не эффект.
    let fx = p.compositingGroup ? activeEffect(tree, n) : -1
    let group = (p.compositingGroup && a < 1 && fx == -1) || p.blur > 0 || fx >= 0
    let inner: Float = group && fx < 0 ? 1 : a
    // ponytail (M3 финальной волны плана 12): запас 3σ — в points ноды, до масштаба; под scaleEffect > 1 контент в
    // масштабированной полосе у края всё равно культится, хотя после масштаба он растёкся бы размытием в кадр.
    // Апгрейд-путь: масштабировать запас на √|det| entry.cull (тот же множитель, что уже считает DisplayListBuilder
    // для σ в экранных points).
    // ponytail (M4 финальной волны плана 12): у `.blur(radius:).opacity(<1)` с перекрывающимися детьми в конце анимации
    // размытия к нулю группа снимается вместе с σ (`p.blur > 0` становится false) — нода одним кадром переключается с
    // opacity композита на поэлементную, и перекрытие детей проступает не постепенно, а рывком. Апгрейд-путь: держать
    // группу, пока размытие анимируется (не только пока σ > 0).
    // ponytail (остаток re-review финальной волны плана 12): материал внутри `.compositingGroup()` при a < 1 видит только
    // содержимое группы (голая тонировка), а при a == 1 группы нет — и он захватывает настоящий фон. Затухание панели с
    // материалом через `.compositingGroup().opacity(x)` в конце анимации к 1 переключает подложку рывком. Апгрейд-путь:
    // держать группу, пока opacity анимируется, или захватывать подложку группы из цели родителя.
    let drawClip = fx >= 0 ? effectGroup(tree, fx, node: i, frame: frame, xform: xform, clip: clip, into: &out)
      : group ? clip.insetBy(-3 * p.blur) : clip
    if group && fx < 0 {
      out.ops.append(Op(kind: .pushGroup, node: i, paint: Int32(out.effects.count), opacity: a, frame: frame, transform: xform))
      out.effects.append(FrameSnapshot.EffectInfo(radii: .zero, blur: p.blur, saturation: 1))
    }
    defer {
      if group { out.ops.append(Op(kind: .popGroup, node: i, paint: -1, opacity: a, frame: frame, transform: xform)) }
    }
    switch tree.nodes[n].kind {
    case .text:
      // Лист без собственного rect'а: fill — цвет текста (решение 6 плана 4). Culling по образу (box) в op-пространстве
      // текущего скролла. Прозрачный цвет окружения не прячет спаны со своим видимым цветом (палитра, решение 2 плана
      // 15; [0] — заглушка): глифы индекса 0 берут прозрачный fill и не видны, остальные — свой цвет.
      if tree.nodes[n].payload != RenderTree.none, let s = tree.texts[Int(tree.nodes[n].payload)].shaped,
         p.fill.a > 0 || s.hasVisiblePalette, box.intersects(drawClip) {
        // Блок глифов сдвигается в рамке по выравниванию (решение 3 плана 15), когда она шире текста (flexGrow,
        // жёсткие constraints): k — доля свободного места слева. Прежний RTL-сдвиг (решение 3 плана 10) — случай k = 1
        // (rightToLeft, alignment по умолчанию .leading). Поля props читаются на месте и только здесь: копия props на
        // каждый текст — retain строки и спанов (аудит производительности плана 15).
        var frame = frame
        if frame.size.x > s.size.x {
          let t = Int(tree.nodes[n].payload)
          let k: Float = switch (tree.texts[t].props.alignment, tree.texts[t].props.rightToLeft) {
          case (.leading, false), (.trailing, true): 0
          case (.center, _): 0.5
          default: 1
          }
          frame.origin.x += (frame.size.x - s.size.x) * k
        }
        out.ops.append(Op(kind: .text, node: i, paint: Int32(out.texts.count), opacity: inner, frame: frame, transform: xform))
        // Ссылки (решение 5 плана 15): hit-op'ы поверх текста, по рамке глифов после сдвига; общего hit-op'а у текста
        // нет. Не нарисованный текст (прозрачный, вне clip'а) ссылок не даёт. До TextRun: он — последний пользователь s
        // и забирает его без лишнего retain/release на каждый текст (+4 µs на snapshot `text 2k` иначе).
        if !s.links.isEmpty, live, interactive {
          linkHits(s, tree.texts[Int(tree.nodes[n].payload)].linkIDs, node: i, origin: frame.origin, opacity: a,
                   xform: xform, into: &out)
        }
        out.texts.append(FrameSnapshot.TextRun(shaped: s, color: p.fill))
      }
      return
    case .image:
      // Квад на весь frame; слот/декод — render thread (решение 8 плана 4). Свой rect не рисует.
      if tree.nodes[n].payload != RenderTree.none, box.intersects(drawClip) {
        out.ops.append(Op(kind: .image, node: i, paint: tree.nodes[n].payload, opacity: inner, frame: frame, transform: xform))
        if ImagePayload.isTemplate(tree.nodes[n].payload) { out.imageTints.append(p.fill) }
        if ImagePayload.isFading(tree.nodes[n].payload) { out.imageFades.append(tree.imageFades[i] ?? 0) }
      }
      return
    case .island:
      if live { visitIsland(tree, i, box: box, clip: clip, scroll: scroll, opacity: total, access: access,
                            interactive: interactive, into: &out) }
      return
    default: break
    }
    // Рамка контейнера — поверх детей, как `.border` у SwiftUI (overlay, решение F1 финального ревью): до детей — тень
    // и заливка, рамка — своим op'ом после них, иначе непрозрачное содержимое (картинка, `.background`) её закроет.
    // У листа детей нет — один op, как раньше. Скролл рисует детей в visitScroll — там рамка по-прежнему под ними.
    let overlay = p.borderWidth > 0 && p.borderColor.a > 0 && tree.nodes[n].firstChild != RenderTree.none
      && tree.nodes[n].kind != .scroll
    var drawn = false
    if p.isVisible {
      // Тень выходит за frame: blur размывает во все стороны, offset сдвигает. Культим по раздутому
      // прямоугольнику, иначе нода чуть за clip теряет тень, которая ещё видна. Обводка по центру выходит за frame
      // на половину линии — культим по paint-frame. В op идёт paint-frame.
      var bound = paintFrame
      if p.hasShadow {
        let bleed = SIMD2(p.shadowBlur + abs(p.shadowOffset.x), p.shadowBlur + abs(p.shadowOffset.y))
        bound = Rect(origin: bound.origin - bleed, size: bound.size + bleed * 2)
      }
      // Под трансформом — образ того, что рисуется (тень, раздутая обводка, квадрат круга — аудит PA5), а не всей рамки.
      if transformedHere { bound = bound == frame ? box : entry.cull.bounds(bound) }
      drawn = bound.intersects(drawClip)
      // У overlay до детей — только тень и заливка (градиент рамки — угловой, линейный обводки — уходит с ней); нечего —
      // op'а нет.
      if drawn, !overlay || p.hasShadow || p.fill.a > 0
        || p.gradientAxis != 0 && !p.gradientIsBorder && (p.fill2.a > 0 || p.gradient != 0) {
        out.ops.append(Op(kind: .rect, node: i, paint: Int32(out.paint.count), opacity: inner, frame: paintFrame,
                          transform: xform))
        out.paint.append(p)
        if overlay {                                 // рамка — после детей (правка на месте: без копии paint)
          out.paint[out.paint.count - 1].borderWidth = 0
          if p.gradientIsBorder {
            out.paint[out.paint.count - 1].gradientAxis = 0; out.paint[out.paint.count - 1].gradient = 0
          }
        }
        // Радиусы раздутой обводки: ненулевые — на половину линии (скругление смещённого контура), нулевые остаются
        // острыми (miter у SwiftUI). Рамка — внутрь от раздутого края на полную ширину: внутренний край — на месте
        // прежнего контура минус половина линии.
        if outset > 0 {
          out.paint[out.paint.count - 1].radii += SIMD4<Float>(repeating: 0).replacing(with: outset, where: p.radii .> 0)
        }
      }
    }
    if tree.nodes[n].kind == .scroll {
      visitScroll(tree, i, frame: frame, box: box, transformedHere: transformedHere, opacity: inner, absolute: total,
                  clip: drawClip, parent: scroll, xform: xform, clipXform: clipXform, access: access, muted: muted, live: live,
                  interactive: interactive, sticky: sticky, into: &out)
      return
    }
    var childClip = drawClip
    var clipped = false
    if p.clipsChildren {
      // ponytail: clip под поворотом и со скруглением режет форма (решение 4 плана 11); scissor — по ограничивающему
      // прямоугольнику образа; hit-test — по нему же (ponytail решения 5).
      childClip = drawClip.intersection(box)
      if childClip.isEmpty {
        // Пустая обёртка (остров без размера под `.cornerRadius`/`.clipped()`, решение I1 ревью задачи 2): с углом в
        // clip'е — спуск без pushClip. Пустой clip детей пересекает только пустые острова (visitIsland), всё прочее
        // культится, как раньше.
        guard box.isEmpty, drawClip.touches(box.origin) else { return }
      } else {
        clipped = true
        var shape: Int32 = -1
        if p.radii != .zero || xform != 0 {
          shape = Int32(out.clipShapes.count)
          out.clipShapes.append(FrameSnapshot.ClipShapeInfo(frame: frame, radii: p.radii, transform: xform))
        }
        out.ops.append(Op(kind: .pushClip, node: i, paint: shape, opacity: inner, frame: childClip, transform: clipXform))
      }
    }
    var c = tree.nodes[n].firstChild
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: inner, absolute: total, clip: childClip, scroll: scroll, xform: xform,
            access: access, muted: muted, live: live, interactive: interactive, sticky: sticky, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    if clipped {
      out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: inner, frame: childClip, transform: clipXform))
    }
    if overlay, drawn {
      var b = p                                      // только рамка: заливка и тень уже нарисованы под детьми
      b.fill = .clear; b.shadowColor = .clear; b.shadowBlur = 0
      if !b.gradientIsBorder { b.gradientAxis = 0; b.fill2 = .clear; b.gradient = 0 }
      if outset > 0 { b.radii += SIMD4<Float>(repeating: 0).replacing(with: outset, where: p.radii .> 0) }
      out.ops.append(Op(kind: .rect, node: i, paint: Int32(out.paint.count), opacity: inner, frame: paintFrame,
                        transform: xform))
      out.paint.append(b)
    }
  }

  /// Эффект слоя ноды n с compositingGroup (решение 2 плана 20): индекс в `tree.effects`; −1 — нода не .effect (обычная
  /// группа); −2 — эффект тождественный (встроенное растворение при progress ≤ 0, `identityAtZero`): слой не заводится.
  /// Отдельно и не inline — visit горячий, а эффекты редки.
  @inline(never)
  private static func activeEffect(_ tree: RenderTree, _ n: Int) -> Int {
    guard tree.nodes[n].kind == .effect else { return -1 }
    let k = tree.nodes[n].payload
    guard k != RenderTree.none else { return -2 }
    let e = tree.effects[Int(k)]
    return e.identityAtZero && e.parameters.x <= 0 ? -2 : Int(k)
  }

  /// Группа эффекта слоя (решение 2 плана 20): .pushGroup с функцией, параметрами и запасом в `effects` → clip поддерева,
  /// раздутый на запас выборки: частицы долетают в кадр из-за его края. Композит — opacity 1: у фрагментной функции
  /// эффекта нет tint'а, opacity — у содержимого (visit отдаёт детям свою `a`).
  @inline(never)
  private static func effectGroup(_ tree: RenderTree, _ fx: Int, node i: Int32, frame: Rect, xform: Int32, clip: Rect,
                                  into out: inout FrameSnapshot) -> Rect {
    let e = tree.effects[fx]
    out.ops.append(Op(kind: .pushGroup, node: i, paint: Int32(out.effects.count), opacity: 1, frame: frame, transform: xform))
    out.effects.append(FrameSnapshot.EffectInfo(radii: .zero, blur: e.blur, saturation: 1, function: e.function,
                                                parameters: e.parameters, inset: e.maxSampleOffset, offset: e.offset))
    return clip.insetBy(-e.maxSampleOffset)
  }

  /// Hit-op на каждый кусок ссылки текста (`ShapedText.links` — в координатах блока глифов, его верх-лево — origin) с id её
  /// цели (`linkIDs[link]`), маска .tap. `end` — сразу за своим op'ом: поддерева у ссылки нет. ids пусты — обработчика
  /// нет, hit-op'ов нет. Иначе reconcile (`textLinks`) и шейпер (`linkTargets`) считают цели одинаково — assert держит
  /// это в Debug (решение M6 финальной волны плана 15), проверка индекса ниже — страховка Release. Отдельная функция:
  /// visit не раздувается редким циклом.
  @inline(never)
  private static func linkHits(_ s: ShapedText, _ ids: ContiguousArray<UInt32>, node i: Int32, origin: SIMD2<Float>,
                               opacity: Float, xform: Int32, into out: inout FrameSnapshot) {
    assert(ids.isEmpty || ids.count == s.linkTargets.count, "linkIDs текста разошлись с ShapedText.linkTargets")
    var j = 0
    while j < s.links.count {
      let l = s.links[j]
      if Int(l.link) < ids.count {
        out.ops.append(Op(kind: .hit, node: i, paint: Int32(out.hits.count), opacity: opacity,
                          frame: Rect(origin: origin + l.rect.origin, size: l.rect.size), transform: xform))
        out.hits.append(FrameSnapshot.HitTarget(id: ids[Int(l.link)], mask: .tap, end: Int32(out.ops.count)))
      }
      j += 1
    }
  }

  /// Запись accessibility ноды i (решение 2 плана 7) → `access` для её детей. Элемент — текст, цель тапа, нода
  /// модификатора; внутри элемента (access ≥ 0) они же — части владельца: текст без traits, цель тапа — `button` или `link` и
  /// свой hitID в `target` (решение 2 плана 18), модификатор — свои поля. Скрытая нода гасит поддерево. Скролл и остров пишут visitScroll и ветка .island.
  /// Индекс своей записи — в `record` (её `end` ставит visit после поддерева).
  /// Нода-контейнер (`AccessibilityProps.container`): вне элемента id ставит `idFrom` (индекс первой записи
  /// поддерева, id раздаёт visit после него), escape / magic tap и/или трейт `.isModal` (решения 3, 5 плана 18) —
  /// запись `.container`, дети остаются элементами; внутри — id владельцу без своего, действия и трейты — частью
  /// владельца. Без clip'а: запись — диапазон, не геометрия.
  /// Текст со ссылками под `.onLinkTap` (решение 4 плана 18) несёт их действия (`TextPayload.linkActions`), и под
  /// явной подписью владельца — частью без подписи; под `.allowsHitTesting(false)` ссылок нет, как у пальца.
  /// Записанная нода со своей подписью ставит `muted` поддереву: явная подпись заменяет подписи всего внутри — тексты
  /// не пишутся (кроме подписи им нечего дать), у вложенных модификаторов подпись снята, traits/value/hint остаются.
  /// Culling — как у hit-op: запись только при пересечении frame с clip, иначе дети остаются при прежнем владельце.
  private static func accessibility(_ tree: RenderTree, _ i: Int32, frame: Rect, clip: Rect, scroll: Int32,
                                    access: Int32, interactive: Bool, muted: inout Bool, idFrom: inout Int32,
                                    record: inout Int32, into out: inout FrameSnapshot) -> Int32 {
    let n = Int(i)
    let node = tree.nodes[n]
    var props = AccessibilityProps()
    var target: UInt32 = 0
    var links: ContiguousArray<AccessibilityActionRef> = []
    switch node.kind {
    case .text:
      guard node.payload != RenderTree.none else { return access }
      let t = Int(node.payload)
      if interactive, !tree.texts[t].linkActions.isEmpty, let s = tree.texts[t].shaped {
        links = visibleLinks(tree.texts[t].linkActions, s)
      }
      if !muted { props.label = tree.texts[t].props.string }
      if props.label.isEmpty && links.isEmpty { return access }
      if access < 0 { props.traits = .staticText }
    case .zstack where node.payload != RenderTree.none:
      props = tree.accessibility[Int(node.payload)]
      if props.hidden { return noAccess }
      if props.container {
        if access < 0 {
          if !props.identifier.isEmpty { idFrom = Int32(out.accessibility.count) }
        } else if out.accessibility[Int(access)].props.identifier.isEmpty {
          out.accessibility[Int(access)].props.identifier = props.identifier
        }
        // Запись контейнера пишется, когда у него есть действия (escape/magic tap) или трейт `.isModal` (решение 5
        // плана 18) — иначе у диапазона `(k, end)` нет читателя: действиям он нужен для наследования в resolve,
        // модальности — для диапазона host'а (modalRange). У одинокого идентификатора записи как не было.
        guard !props.actions.isEmpty || props.traits.contains(.isModal) else { return access }
        record = Int32(out.accessibility.count)
        out.accessibility.append(FrameSnapshot.AccessibilityItem(
          kind: access < 0 ? .container : .part, node: i, owner: access < 0 ? -1 : access, container: scroll,
          origin: containerOrigin(frame, scroll < 0 ? nil : out.scrolls[Int(scroll)]), size: frame.size, index: -1,
          props: props))
        return access
      }
      if muted { props.label = "" }
    case .scroll, .list, .island:
      return access
    default:
      let p = tree.paint[n]
      // Под `.allowsHitTesting(false)` (решение 8 плана 14) цель тапа — не кнопка и не цель адресной активации
      // (решение 2 плана 18): VoiceOver не должен звать то, чего не может палец.
      guard p.hitID != 0, p.hitMask.contains(.tap), interactive else { return access }
      props.traits = node.flags.contains(.linkTarget) ? .link : .button
      target = p.hitID
    }
    guard frame.intersects(clip) else { return access }
    let item = FrameSnapshot.AccessibilityItem(kind: access < 0 ? .element : .part, node: i, owner: access < 0 ? -1 : access,
                                              container: scroll,
                                              origin: containerOrigin(frame, scroll < 0 ? nil : out.scrolls[Int(scroll)]),
                                              size: frame.size, index: -1, props: props, target: target, links: links)
    record = Int32(out.accessibility.count)
    out.accessibility.append(item)
    if !props.label.isEmpty { muted = true }
    return access < 0 ? Int32(out.accessibility.count - 1) : access
  }

  /// Действия ссылок, от которых после усечения по maxLines остался хоть один кусок (`ShapedText.links`; I1 ревью
  /// задачи 2 плана 18): срезанную ссылку палец не нажмёт — hit-op'а у неё нет, и VoiceOver её не предлагает.
  /// `actions[k]` — ссылка `linkTargets[k]`, как `linkIDs[k]`. Все на месте — тот же массив, без копии.
  @inline(never)
  private static func visibleLinks(_ actions: ContiguousArray<AccessibilityActionRef>,
                                   _ s: ShapedText) -> ContiguousArray<AccessibilityActionRef> {
    func shown(_ k: Int) -> Bool { s.links.contains { Int($0.link) == k } }
    guard !actions.indices.allSatisfy(shown) else { return actions }
    return ContiguousArray(actions.indices.lazy.filter(shown).map { actions[$0] })
  }

  /// Связывает меню с элементами его поддерева после обхода, когда уже обработаны вложенные меню.
  @inline(never)
  private static func associateContextMenu(_ id: UInt32, from start: Int, owner: Int32,
                                           into out: inout FrameSnapshot) {
    for k in start..<out.accessibility.count where out.accessibility[k].contextMenuTarget == 0 {
      if out.accessibility[k].kind == .element || out.accessibility[k].kind == .part {
        out.accessibility[k].contextMenuTarget = id
      }
    }
    // Явная подпись владельца подавляет записи текста, а меню остаётся действием владельца.
    if owner >= 0, out.accessibility[Int(owner)].contextMenuTarget == 0 {
      out.accessibility[Int(owner)].contextMenuTarget = id
    }
  }

  /// id ноды только с `.accessibilityIdentifier` (решение C2 ревью задачи 1 плана 18) — записям-элементам, скроллам и
  /// островам её поддерева (с индекса from) без своего id. Скролл и остров — граница (F5 финального ревью, как в
  /// SwiftUI): id — на контейнере, строки скролла его не получают (обход прыгает на `end`), в UIKit-поддерево острова он
  /// не идёт. Части не трогает: их id сливается во владельца в `resolve`.
  @inline(never)
  private static func inheritIdentifier(_ id: String, from: Int32, into out: inout FrameSnapshot) {
    var k = Int(from)
    while k < out.accessibility.count {
      let kind = out.accessibility[k].kind
      if kind == .element || kind == .scroll || kind == .island, out.accessibility[k].props.identifier.isEmpty {
        out.accessibility[k].props.identifier = id
      }
      k = kind == .scroll ? Int(out.accessibility[k].end) : k + 1
    }
  }

  /// Остров (решение 7 плана 7): Metal его не рисует — main кладёт UIView поверх. Culling по образу (box) в
  /// op-пространстве текущего скролла, но по исходному clip'у, не по drawClip (решение M2 финальной волны плана 12):
  /// drawClip раздут на 3σ для размытого поддерева Metal-содержимого, а остров в размытую текстуру вообще не попадает —
  /// раздутый clip пропустил бы его там, где реальный (неразмытый) clip уже отрезал.
  /// ponytail: UIView острова не трансформируется. На уровне своего трансформа (тот же скролл) он встаёт в
  /// ограничивающий прямоугольник образа: поворот делает его выше, масштаб перекладывает содержимое вместо
  /// масштабирования; через границу скролла (трансформ снаружи) — в нетрансформированную рамку. Апгрейд-путь:
  /// передавать аффинное преобразование на main и ставить UIView.transform.
  /// Пустой остров (лист без размера в стеке: высота 0 по main-оси без границы) — в кадре, когда его угол в clip'е или на
  /// его краю (решение 3 плана 16, I1 ревью задачи 2): иначе main не создал бы его view и не измерил бы sizeThatFits
  /// никогда. В accessibility пустой не идёт — элемент без площади. Отдельно и не inline: visit — горячая рекурсия по
  /// всем нодам, а острова редки.
  /// ponytail: List, чьи строки — одни самоизмеряемые острова, при первом показе отдаёт в кадр сотни пустых островов
  /// (окно строк нулевой высоты упирается в потолок «строка на point»), и main создаёт и меряет их все одним sync'ом.
  /// Апгрейд — минимальная высота строки в окне List.
  @inline(never)
  private static func visitIsland(_ tree: RenderTree, _ i: Int32, box: Rect, clip: Rect, scroll: Int32, opacity: Float,
                                  access: Int32, interactive: Bool, into out: inout FrameSnapshot) {
    let payload = tree.nodes[Int(i)].payload
    guard payload != RenderTree.none, box.intersects(clip) || box.isEmpty && clip.touches(box.origin) else { return }
    let origin = containerOrigin(box, scroll < 0 ? nil : out.scrolls[Int(scroll)])
    out.islands.append(FrameSnapshot.IslandItem(id: UInt32(bitPattern: payload), container: scroll, origin: origin,
                                                size: box.size, opacity: opacity, order: Int32(out.ops.count),
                                                interactive: interactive, proposal: tree.layoutCache[Int(i)].max.x))
    if access == -1, !box.isEmpty {
      out.accessibility.append(FrameSnapshot.AccessibilityItem(kind: .island, node: i, owner: -1, container: scroll,
                                                                origin: origin, size: box.size, index: payload,
                                                                props: AccessibilityProps(),
                                                                end: Int32(out.accessibility.count + 1)))
    } else if access >= 0, !box.isEmpty {
      // Остров в элементе модификатора (`.accessibilityLabel` на поле ввода, план 25) — кандидат: владелец станет
      // записью острова (finishRecord), если рядом в нём ничего не окажется. Второй остров — отказ: id 0 не бывает.
      let k = Int(access)
      let owner = out.accessibility[k]
      guard owner.kind == .element, owner.target == 0, owner.links.isEmpty, owner.props.actions.isEmpty else { return }
      out.accessibility[k].index = owner.index == -1 ? payload : 0
    }
  }

  /// Конец поддерева записи r (решения 3, 5 плана 18). Элемент модификатора, в котором один остров и ни одной части,
  /// — сам остров со своими подписью и id (план 25): системный view (поле ввода) остаётся единственным элементом, а не
  /// прячется под элементом Blink поверх. Иначе остров, как раньше, закрыт элементом.
  private static func finishRecord(_ r: Int, into out: inout FrameSnapshot) {
    out.accessibility[r].end = Int32(out.accessibility.count)
    let index = out.accessibility[r].index
    guard out.accessibility[r].kind == .element, index != -1 else { return }
    if index != 0, out.accessibility[r].end == r + 1 { out.accessibility[r].kind = .island }
    else { out.accessibility[r].index = -1 }
  }

  /// Левый верхний угол frame в координатах контейнера на main (решение 3 плана 7): сцены (скролла нет) или контента
  /// UIScrollView скролла `s`, где contentOffset учитывает сам UIKit. Та же формула даёт ScrollInfo.origin вложенного
  /// скролла. Разность в Double: anchor у List доходит до ~10^6.
  private static func containerOrigin(_ frame: Rect, _ s: FrameSnapshot.ScrollInfo?) -> SIMD2<Double> {
    guard let s else { return SIMD2<Double>(frame.origin) }
    return SIMD2<Double>(frame.origin - s.frame.origin) + s.anchor
  }

  /// Scroll (решения 3, 4): clip по своему frame (всегда, флаг clipsChildren не нужен), pushScroll, дети — в
  /// op-пространстве скролла; culling — по видимой части контента под offset UIActor плюс snapshotOverscan экранов
  /// по main-оси. У List (единственный ребёнок .list) обходятся сразу строки: их frames — от base; anchor — base − lead
  /// (координаты UIScrollView: ноль — верх строки-origin, решение 2 плана 13).
  /// Свободный для accessibility скролл — запись-контейнер .scroll (решение 4 плана 7).
  /// ponytail: зеркало UIScrollView и его accessibility-контейнер стоят по нетрансформированной рамке (решение 3
  /// плана 8) — сознательное упрощение, на экране их не двигает. Рисование, hit-test и culling — корректны: viewport
  /// (pushClip) несёт внешнюю часть цепочки (`clipXform`), не сложенную в box, — её прикладывают на render
  /// thread/hit-test'е (screenTransforms), как у clip'ов clipsChildren.
  private static func visitScroll(_ tree: RenderTree, _ i: Int32, frame: Rect, box: Rect, transformedHere: Bool,
                                  opacity a: Float, absolute: Float, clip: Rect, parent: Int32, xform: Int32, clipXform: Int32,
                                  access: Int32, muted: Bool, live: Bool, interactive: Bool, sticky: Int32,
                                  into out: inout FrameSnapshot) {
    let n = Int(i)
    // Повёрнутый/трансформированный ScrollView/List (решение M1 финальной волны плана 11): viewport режется не
    // только scissor'ом по bbox образа, но и формой (ClipShapeInfo, радиусы 0, полный xform) — overscan-строки в
    // углах bbox больше не видны. ponytail: hit-test по-прежнему режет по bbox — тап в пустом углу повёрнутого List
    // попадает в overscan-строку, которой не видно (UIScrollView под трансформом так не делает). Апгрейд — точная
    // проверка через обратное преобразование для трансформированных clip'ов в HitTester.
    let viewport = clip.intersection(box)
    if viewport.isEmpty { return }
    var shape: Int32 = -1
    if xform != 0 {
      shape = Int32(out.clipShapes.count)
      out.clipShapes.append(FrameSnapshot.ClipShapeInfo(frame: frame, radii: .zero, transform: xform))
    }
    let sp = tree.scrolls[Int(tree.nodes[n].payload)]
    let m = Int(sp.axis.rawValue)
    let first = tree.nodes[n].firstChild
    let list = first != RenderTree.none && tree.nodes[Int(first)].kind == .list ? first : RenderTree.none
    var anchor = SIMD2<Double>.zero
    var leading = Double(sp.margins.x)                            // верхний отступ контента (решение 4 плана 14)
    var lead = 0.0
    if list != RenderTree.none {
      let l = tree.lists[Int(tree.nodes[Int(list)].payload)]
      lead = l.lead
      anchor[m] = l.base - lead                                   // координаты UIScrollView: ноль — верх origin
      // Отступ под коротким прижатым к низу контентом (решение 3 плана 13): UIScrollView доезжает до смещения < 0.
      // Экран — видимая часть под барами (решение 4 плана 14).
      let extent = Double(frame.size[m]) - Double(sp.margins.x) - Double(sp.margins.y)
      leading += lead + (l.bottomAnchored ? max(0, extent - l.heights.total) : 0)
    }
    // Призрак (решение 2 плана 9) — не цель прокрутки: в `scrolls` его нет, зеркало UIScrollView снимается. Контент
    // рисуется в op-пространстве объемлющего контекста под смещением, которое видел UIActor.
    guard live else {
      out.ops.append(Op(kind: .pushClip, node: i, paint: shape, opacity: a, frame: viewport, transform: clipXform))
      let shifted = frame.origin - SIMD2<Float>(sp.offset - anchor)
      var c = list != RenderTree.none ? tree.nodes[Int(list)].firstChild : first
      while c != RenderTree.none {
        visit(tree, c, origin: shifted, opacity: a, absolute: absolute, clip: viewport, scroll: parent, xform: xform,
              access: access, muted: muted, live: false, interactive: interactive, sticky: sticky, into: &out)
        c = tree.nodes[Int(c)].nextSibling
      }
      out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: viewport, transform: clipXform))
      return
    }
    // ponytail: frame уже включает смещения предков, и origin вместе с ним. Анимируемое смещение вокруг ScrollView
    // меняет геометрию скролла каждый кадр — наблюдатель скроллов (зеркало UIScrollView на main) зовётся на каждом.
    // Апгрейд-путь: смещение предков в отдельном поле ScrollInfo вне sameGeometry, а зеркало двигать transform'ом.
    let origin = containerOrigin(frame, parent < 0 ? nil : out.scrolls[Int(parent)])
    let index = Int32(out.scrolls.count)
    out.scrolls.append(FrameSnapshot.ScrollInfo(id: sp.id, axis: sp.axis, parent: parent, frame: frame, origin: origin,
                                                contentSize: sp.contentSize, anchor: anchor, offset: sp.offset,
                                                rightToLeft: tree.nodes[Int(i)].flags.contains(.rightToLeft), leading: leading,
                                                lead: lead, margins: sp.margins,
                                                shift: sp.shift, request: sp.request, target: sp.target, jump: sp.jump,
                                                refreshable: sp.refreshable, refreshEpoch: sp.refreshEpoch,
                                                interactive: interactive, paging: sp.paging, indicators: sp.indicators,
                                                disabled: sp.disabled, bounce: sp.bounce, handoff: sp.handoff))
    let record = access == -1 ? out.accessibility.count : -1
    if record >= 0 {
      out.accessibility.append(FrameSnapshot.AccessibilityItem(kind: .scroll, node: i, owner: -1, container: parent,
                                                                origin: origin, size: frame.size, index: index,
                                                                props: AccessibilityProps()))
    }
    out.ops.append(Op(kind: .pushClip, node: i, paint: shape, opacity: a, frame: viewport, transform: clipXform))
    out.ops.append(Op(kind: .pushScroll, node: i, paint: index, opacity: a, frame: frame))
    var visible = (transformedHere ? frame : viewport).offset(by: SIMD2<Float>(sp.offset - anchor))
    let pad = frame.size[m] * ScrollTuning.snapshotOverscan
    visible.origin[m] -= pad
    visible.size[m] += 2 * pad
    let mark = out.pendingStickies.count
    var c = list != RenderTree.none ? tree.nodes[Int(list)].firstChild : first
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: a, absolute: absolute, clip: visible, scroll: index, xform: xform,
            access: access, muted: muted, live: live, interactive: interactive, sticky: -1, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    if out.pendingStickies.count > mark {
      // Верх видимой части под барами в op-пространстве скролла при смещении UIActor (решение 3 плана 19).
      let top = frame.origin.y + sp.margins.x + Float(sp.offset.y - anchor.y)
      visitStickies(tree, from: mark, scroll: index, viewportTop: top, visible: visible, into: &out)
    }
    out.ops.append(Op(kind: .popScroll, node: i, paint: index, opacity: a, frame: frame))
    out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: viewport, transform: clipXform))
    if record >= 0 { out.accessibility[record].end = Int32(out.accessibility.count) }
  }

  /// Липкие заголовки скролла `scroll` (решение 3 плана 19), отложенные его детьми, — `pendingStickies[from...]` в порядке
  /// документа, после остальных детей. Предел — до верха следующего (минус своя высота), у последнего — +∞. Culling — по
  /// секции [top, верх следующего), а не по обычному месту: прилипший заголовок нужен, пока видна его секция; поддерево —
  /// под clip'ом culling'а, сдвинутым на сдвиг под смещением UIActor. Отдельно и не inline: липкие редки.
  @inline(never)
  private static func visitStickies(_ tree: RenderTree, from mark: Int, scroll: Int32, viewportTop: Float, visible: Rect,
                                    into out: inout FrameSnapshot) {
    var j = mark
    while j < out.pendingStickies.count {
      let p = out.pendingStickies[j]
      let next = j + 1 < out.pendingStickies.count ? out.pendingStickies[j + 1].frame.origin.y : .infinity
      j += 1
      let top = p.frame.origin.y
      guard top < visible.maxY, next > visible.origin.y else { continue }
      let k = Int32(out.stickies.count)
      out.stickies.append(FrameSnapshot.StickyInfo(scroll: scroll, top: top, viewportTop: viewportTop,
                                                   limit: max(0, next - p.frame.size.y - top)))
      let shift = out.stickyShift(Int(k), deltas: [])
      out.ops.append(Op(kind: .pushSticky, node: p.node, paint: k, opacity: p.opacity, frame: p.frame))
      visit(tree, p.node, origin: p.origin, opacity: p.opacity, absolute: p.absolute,
            clip: visible.offset(by: SIMD2(0, -shift)), scroll: scroll, xform: p.xform, access: p.access, muted: p.muted,
            live: true, interactive: p.interactive, sticky: k, into: &out)
      out.ops.append(Op(kind: .popSticky, node: p.node, paint: k, opacity: p.opacity, frame: p.frame))
    }
    out.pendingStickies.removeLast(out.pendingStickies.count - mark)
  }

  private typealias Op = FrameSnapshot.Op
}
