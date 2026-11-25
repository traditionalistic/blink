@frozen public struct Insets: Equatable, Sendable {
  public var top: Float, leading: Float, bottom: Float, trailing: Float
  public init(top: Float = 0, leading: Float = 0, bottom: Float = 0, trailing: Float = 0) {
    self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing
  }
  public init(all v: Float) { self.init(top: v, leading: v, bottom: v, trailing: v) }
  public static let zero = Insets()
  @inlinable public var horizontal: Float { leading + trailing }
  @inlinable public var vertical: Float { top + bottom }
}

/// Модель Flutter: min ≤ размер ≤ max по каждой оси; max может быть .infinity.
@frozen public struct BoxConstraints: Equatable, Sendable {
  public var min: SIMD2<Float>
  public var max: SIMD2<Float>
  public init(min: SIMD2<Float> = .zero, max: SIMD2<Float> = SIMD2(.infinity, .infinity)) { self.min = min; self.max = max }
  public static func tight(_ s: SIMD2<Float>) -> BoxConstraints { BoxConstraints(min: s, max: s) }
  public static func loose(_ s: SIMD2<Float>) -> BoxConstraints { BoxConstraints(min: .zero, max: s) }
  public static let unbounded = BoxConstraints()
  @inlinable public var hasBoundedWidth: Bool { max.x.isFinite }
  @inlinable public var hasBoundedHeight: Bool { max.y.isFinite }
  /// Ближайший к `s` размер внутри [min, max].
  @inlinable public func constrain(_ s: SIMD2<Float>) -> SIMD2<Float> { pointwiseMin(pointwiseMax(s, min), max) }
  /// «Заполнить»: max там, где он конечен, иначе min. Так ведут себя rect и frame без ребёнка.
  @inlinable public var biggest: SIMD2<Float> { SIMD2(hasBoundedWidth ? max.x : min.x, hasBoundedHeight ? max.y : min.y) }
  /// Constraints ребёнка у frame: его [lo, hi], зажатые в наш диапазон (Flutter `enforce`). Родитель всегда побеждает.
  @inlinable public func enforcing(min lo: SIMD2<Float>, max hi: SIMD2<Float>) -> BoxConstraints {
    BoxConstraints(min: constrain(lo), max: constrain(hi))
  }
}

/// 60 байт (stride 64). Какие поля читает какой kind — см. Layout.swift; остальные игнорируются.
@frozen public struct LayoutProps: Equatable, Sendable {
  public var minSize: SIMD2<Float>      // frame: нижняя граница (без флагов — собственных constraints, Flutter)
  public var maxSize: SIMD2<Float>      // frame: верхняя граница (.infinity = нет)
  public var alignment: SIMD2<Float>    // zstack, frame с флагами: обе оси; hstack/vstack: cross-ось. 0 leading/top, 0.5 center, 1 trailing/bottom
  public var padding: Insets            // padding
  public var spacing: Float             // hstack/vstack
  public var flexGrow: Float            // ребёнок hstack/vstack: доля свободного места по main-оси
  /// frame: какие границы заданы (`FrameFlag`, решение 1 плана 16). Ось с флагом — предложение как у SwiftUI, без
  /// флагов — прежний Flutter-ConstrainedBox (императивные frame-ноды, `.flexGrow`). Флаги соотношения сторон —
  /// `aspectRatio`; у zstack — накладка/подложка (решение 2 плана 21). Неанимируемые.
  public var frameFlags: UInt8
  /// frame с `FrameFlag.aspectFit`/`aspectFill` (`.aspectRatio`, решение 2 плана 21): ширина / высота. Неанимируемое.
  public var aspectRatio: Float
  /// Приоритет ребёнка стека (`.layoutPriority`, решение 2 плана 21): при переполнении ограниченного стека меньший
  /// перемеряется с остатком места. 0 — не задан. Неанимируемое.
  public var layoutPriority: Float
  public enum FrameFlag {
    public static let minX: UInt8 = 1, maxX: UInt8 = 2, minY: UInt8 = 4, maxY: UInt8 = 8
    /// frame: ребёнку — наибольший (fit) или наименьший покрывающий (fill) прямоугольник с `aspectRatio` в предложении.
    public static let aspectFit: UInt8 = 16, aspectFill: UInt8 = 32
    /// zstack: размер — по базе, первому (`overlay`) или последнему (`background`) живому ребёнку; остальным —
    /// предложение размером базы.
    public static let overlay: UInt8 = 64, background: UInt8 = 128
  }
  public init(minSize: SIMD2<Float> = .zero, maxSize: SIMD2<Float> = SIMD2(.infinity, .infinity),
              alignment: SIMD2<Float> = .zero, padding: Insets = .zero, spacing: Float = 0, flexGrow: Float = 0,
              frameFlags: UInt8 = 0, aspectRatio: Float = 0, layoutPriority: Float = 0) {
    self.minSize = minSize; self.maxSize = maxSize; self.alignment = alignment
    self.padding = padding; self.spacing = spacing; self.flexGrow = flexGrow; self.frameFlags = frameFlags
    self.aspectRatio = aspectRatio; self.layoutPriority = layoutPriority
  }
}

/// Какие жесты принимает цель hit-test'а (PaintProps.hitMask, решение 7).
@frozen public struct GestureMask: OptionSet, Sendable {
  public var rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let tap       = GestureMask(rawValue: 1)
  public static let longPress = GestureMask(rawValue: 2)
  public static let drag      = GestureMask(rawValue: 4)
  /// Заслон без жестов (`.contentShape()`, решение 8 плана 14): hit-op есть, ни одной маске жеста не отвечает.
  public static let occluder  = GestureMask(rawValue: 8)
  /// Двойной тап (`.onTapGesture(count: 2)`, решение 4 плана 16).
  public static let doubleTap = GestureMask(rawValue: 16)
  public static let pinch     = GestureMask(rawValue: 32)
  public static let contextMenu = GestureMask(rawValue: 64)
  public static let rotation  = GestureMask(rawValue: 128)
}

/// Paint-свойства ноды. Любая нода (и контейнер) рисует свой rect, если isVisible.
@frozen public struct PaintProps: Equatable, Sendable {
  public var radii: SIMD4<Float>        // tl, tr, br, bl
  public var fill: RGBA
  public var fill2: RGBA                // конец градиента, если gradientAxis != 0 (у таблицы — последний стоп)
  public var borderColor: RGBA
  public var shadowColor: RGBA
  public var shadowOffset: SIMD2<Float>
  public var borderWidth: Float
  public var shadowBlur: Float          // > 0 включает тень
  public var opacity: Float             // умножается на альфу примитивов поддерева (спек §6, v1)
  /// 0 нет, 1 горизонтально, 2 вертикально (fill → fill2); 3 — угловой градиент обводки (решение 2 плана 17):
  /// borderColor на 3 часах (+x) → fill2 по часовой, как у SwiftUI; заливка — fill как есть; 4 — радиальный заливки
  /// (решение 4 плана 19): стопы и параметры — в таблице `gradient`; без неё — fill → fill2 до вписанного круга;
  /// 5 — линейный заливки от точки к точке, 6 — он же у обводки (borderColor → fill2) (Task 9 плана 21): точки — в
  /// заголовке таблицы, без неё — из левого верхнего угла в правый нижний.
  public var gradientAxis: UInt8
  public var clipsChildren: Bool        // clip поддерева по собственному frame и форме radii (скруглённый край — SDF, план 11)
  /// Края, где заливка и подложка тянутся до края экрана, если нода его касается (решение 3 плана 14); [] — нет.
  public var safeAreaEdges: Edge.Set
  /// Рамка по центру контура (`.stroke`, решение M6 ревью Task 2 плана 17, как у SwiftUI): snapshot раздувает
  /// paint-frame и ненулевые радиусы на borderWidth/2, рамка рисуется внутрь от раздутого края на полную ширину —
  /// половина линии снаружи рамки ноды. false — внутрь (`.strokeBorder`, `.border`). Hit-test — по рамке ноды. В
  /// свободном байте после safeAreaEdges (size не растёт).
  public var centeredStroke: Bool
  /// Цель жестов (решение 7): ≠ 0 — snapshot кладёт hit-op с этим id и маской; 0 — нода прозрачна для ввода.
  /// id выдаёт декларативный слой (ElementStore.register), императивное дерево — кто угодно, кроме 0.
  public var hitID: UInt32
  public var hitMask: GestureMask
  /// Поддерево — в свою текстуру, opacity ноды — к результату (решение 5 плана 12, `.compositingGroup()`).
  public var compositingGroup: Bool
  /// Ось drag-цели (решение 4 плана 16): 0 — любая, 1 — x, 2 — y. Pan host'а начинается, только если сдвиг больше
  /// по ней. В padding-байтах после compositingGroup.
  public var hitAxis: UInt8
  /// Круг (`Circle()`, решение 1 плана 17): paint-frame листа `.rect` в snapshot ужимается в центрированный квадрат
  /// по меньшей стороне (`FrameSnapshot.visit`), а не растягивается на всю рамку ноды — иначе прямоугольная нода
  /// дала бы капсулу (SDF клэмпит радиусы в половину меньшей стороны — тот же трюк, что `ClipShape.capsule`), не
  /// круг диаметра `min(w, h)`, как у SwiftUI. Hit-test — по рамке ноды целиком, не по квадрату. Одно новое поле
  /// без роста `stride` (stride держит тест `SnapshotScrollTests.swift`) — точное смещение в памяти не фиксируем
  /// и не гарантируем: Swift не обязан сохранять порядок объявления полей в layout даже у `@frozen` структур.
  public var isCircle: Bool
  /// Размытие поддерева, σ в points ноды (решение 5 плана 12, `.blur(radius:)`); > 0 — группа. Анимируется.
  public var blur: Float
  /// Подложка (решение 6 плана 12, `.background(_: Material)`): размыть нарисованное под нодой, σ в points; 0 — нет.
  public var backdropBlur: Float
  /// Насыщенность подложки; 1 — как есть.
  public var backdropSaturation: Float
  /// Сколько держать палец до long press цели, с (решение 4 плана 16; 0 — 0.5 по умолчанию UIKit). В хвостовых
  /// padding-байтах.
  public var hitDuration: Float
  /// Дуга (`Circle().trim(from:to:)`, решение 2 плана 17): доли окружности по часовой от 3 часов (+x), как у SwiftUI;
  /// `trimTo − trimFrom < 1` рисует только клин [trimFrom, trimTo]. `trimTo` анимируется (кольцо прогресса),
  /// `trimFrom` — нет. Эти два поля растят stride с 128 до 144 (решение контроллера до исполнения, Global Constraints
  /// плана 17): size 136 (свободный байт после safeAreaEdges занял centeredStroke), 8 байт хвоста — паддинг (5 из них
  /// заняли `gradient`/`gradientFlags`, решение 4 плана 19: size 141).
  // ponytail: stride 144 (+12.5% к копиям paint в snapshot/declarative/anim, ~3–9% на Mac-BENCH, ≤ 0.01 мс на 2k нод).
  // Апгрейд, если BENCH на устройстве упрётся в бюджет: упаковать в UInt16 fixed-point сразу три поля — trimFrom/trimTo
  // (unorm), hitDuration (мс), backdropSaturation (×1000) — с вычисляемыми Float-свойствами (size 128); цена —
  // квантование trimTo в анимации. Если PaintProps вырастет снова — боковая таблица hit* (10 байт) вне paint.
  public var trimFrom: Float
  public var trimTo: Float
  /// Градиент таблицы дерева (решение 4 плана 19): id из `RenderTree.internGradient` — индекс заголовка в
  /// `RenderTree.gradients` + 1; 0 — нет (два цвета — `fill`/`fill2`). Стопы заменяют fill → fill2 (у углового —
  /// borderColor → fill2), вид — `gradientAxis`; не анимируется. Id вне таблицы снимка — два цвета (DisplayListBuilder,
  /// решение M2 финальной волны плана 19). В хвостовом паддинге (stride 144).
  public var gradient: Int32
  /// `GradientFlag`: пространство сцены у линейного, круглые концы дуги. В хвостовом паддинге.
  public var gradientFlags: UInt8
  /// Биты — те же, что у `RectInstance.style` (DisplayListBuilder кладёт их как есть).
  public enum GradientFlag {
    /// Линейный по точке в сцене на весь её размер, а не по рамке ноды (`LinearGradient(space: .scene)`).
    public static let scene: UInt8 = 8
    /// Круглые концы дуги и штрихов (`StrokeStyle(lineCap: .round)`): диски радиуса borderWidth/2 на средней линии
    /// кольца.
    public static let roundCap: UInt8 = 16
  }
  /// Стекло (решение 3 плана 20, `.glassEffect`): подложка (`backdropBlur` > 0) композитится со сдвигом выборки у края
  /// формы `radii` (преломление, сила 1) и светлой кромкой яркости (glass − 1) / 100; 0 — обычный материал. В хвостовом
  /// паддинге (stride 144, size 142).
  // ponytail: один байт — сила преломления у обоих пресетов одна (1). Второй байт (size 143) стоил `anim 2k transform`
  // UIActor +6 % (A/B против size 142 — без разницы с базой); своя сила — когда понадобится, упаковкой в этот байт.
  public var glass: UInt8
  public init(fill: RGBA = .clear, fill2: RGBA = .clear, gradientAxis: UInt8 = 0, radii: SIMD4<Float> = .zero,
              borderColor: RGBA = .clear, borderWidth: Float = 0,
              shadowColor: RGBA = .clear, shadowBlur: Float = 0, shadowOffset: SIMD2<Float> = .zero,
              opacity: Float = 1, clipsChildren: Bool = false, safeAreaEdges: Edge.Set = [], hitID: UInt32 = 0,
              hitMask: GestureMask = [], hitAxis: UInt8 = 0, hitDuration: Float = 0,
              compositingGroup: Bool = false, blur: Float = 0, backdropBlur: Float = 0, backdropSaturation: Float = 1,
              isCircle: Bool = false, trimFrom: Float = 0, trimTo: Float = 1, centeredStroke: Bool = false,
              gradient: Int32 = 0, gradientFlags: UInt8 = 0, glass: UInt8 = 0) {
    self.radii = radii; self.fill = fill; self.fill2 = fill2; self.borderColor = borderColor
    self.shadowColor = shadowColor; self.shadowOffset = shadowOffset; self.borderWidth = borderWidth
    self.shadowBlur = shadowBlur; self.opacity = opacity; self.gradientAxis = gradientAxis; self.clipsChildren = clipsChildren
    self.safeAreaEdges = safeAreaEdges; self.centeredStroke = centeredStroke
    self.hitID = hitID; self.hitMask = hitMask; self.hitAxis = hitAxis; self.hitDuration = hitDuration
    self.compositingGroup = compositingGroup; self.blur = blur; self.backdropBlur = backdropBlur
    self.backdropSaturation = backdropSaturation; self.isCircle = isCircle; self.trimFrom = trimFrom; self.trimTo = trimTo
    self.gradient = gradient; self.gradientFlags = gradientFlags
    self.glass = glass
  }
  @inlinable public var hasFill: Bool {
    fill.a > 0 || gradient != 0 || (gradientAxis != 0 && fill2.a > 0) || (borderWidth > 0 && borderColor.a > 0)
  }
  /// Градиент красит рамку, а не заливку: угловой (3) и линейный обводки (6).
  @inlinable public var gradientIsBorder: Bool { gradientAxis == 3 || gradientAxis == 6 }
  @inlinable public var hasShadow: Bool { shadowBlur > 0 && shadowColor.a > 0 }
  @inlinable public var isVisible: Bool { hasFill || hasShadow }
}
