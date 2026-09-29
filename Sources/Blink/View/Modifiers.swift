/// Модификаторы v1 оборачивают content в ноду (решение 7): padding → .padding, frame/flexGrow/aspectRatio/layoutPriority
/// → .frame, opacity/clipped/clipShape/compositingGroup/blur/background(material) → .zstack с paint, overlay/background
/// с содержимым → .zstack с флагом базы (решение 2 плана 21). ponytail: слияние
/// LayoutProps в ноду ребёнка-примитива — когда упрётся layout.
public struct _PaddingModifier<Content: View>: PrimitiveView {
  let insets: Insets
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .padding, layout: LayoutProps(padding: view.insets), content: view.content)
  }
}

public struct _FrameModifier<Content: View>: PrimitiveView {
  let layout: LayoutProps
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .frame, layout: view.layout, content: view.content)
  }
}

/// Накладка/подложка (решение 2 плана 21, `.overlay`/`.background { }`): нода .zstack с флагом — размер по базе
/// (`content`), `overlay` получает предложение размером базы и встаёт в ней по alignment. Подложка — первой, под базой.
public struct _OverlayModifier<Content: View, Overlay: View>: PrimitiveView {
  let alignment: Alignment
  let isBackground: Bool
  let content: Content
  let overlay: Overlay
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    typealias F = LayoutProps.FrameFlag
    let l = LayoutProps(alignment: view.alignment.simd, frameFlags: view.isBackground ? F.background : F.overlay)
    if view.isBackground {
      r.container(Self.self, kind: .zstack, layout: l, content: _Tuple2View(a: view.overlay, b: view.content))
    } else {
      r.container(Self.self, kind: .zstack, layout: l, content: _Tuple2View(a: view.content, b: view.overlay))
    }
  }
}

public struct _GroupModifier<Content: View>: PrimitiveView {
  let paint: PaintProps
  /// Многоцветный или радиальный градиент заливки до интернирования (решение 4 плана 19); nil — нет.
  var gradient: _GradientEntry? = nil
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let paint = r.withGradient(view.paint, view.gradient)
    r.container(Self.self, kind: .zstack, paint: paint, content: view.content)
  }
}

extension _GroupModifier {
  /// Тень, слитая в ЭТУ ЖЕ обёртку, когда безопасно (Ruling 1 плана 17, round 1 ревью): рендер уже рисует тень и
  /// заливку/рамку одним `PaintProps.radii` (DisplayListBuilder.swift: тень и заливка — два `RectInstance` из
  /// одного `paint`), так что `.background(color, cornerRadius:).shadow(…)` даёт СКРУГЛЁННУЮ тень, а не
  /// прямоугольную. Метод объявлен прямо на `_GroupModifier` (не в `extension View`), поэтому перекрывает
  /// обобщённую `View.shadow` ниже для любого `_GroupModifier`-приёмника (обычное разрешение перегрузок Swift:
  /// метод самого типа побеждает реализацию из protocol extension).
  ///
  /// Группа-исключение (`compositingGroup`, `blur > 0`, `backdropBlur > 0`) не сливается: `FrameSnapshot.visit`
  /// рисует собственный rect ноды МЕЖДУ `pushGroup` и `popGroup`, так что слитая туда тень размылась бы или
  /// скомпозитилась вместе с содержимым группы, вместо того чтобы лечь отдельным слоем позади неё. В этом случае
  /// (и для `_MaterialModifier` — см. её определение) тень уходит в свою обёртку снаружи, как было до этого фикса.
  /// Возвращаемый тип — всегда `_GroupModifier<Self>` (та же обёртка что и в общем случае `View.shadow`): при слиянии
  /// внешняя нода — пустой невидимый проход (`PaintProps()`, `isVisible == false` — `FrameSnapshot.visit` не заводит
  /// на неё rect-op), а настоящая тень+заливка — на внутренней; итог — те же две ноды, что были бы и без слияния,
  /// просто с другим распределением paint между ними, без роста дерева.
  public func shadow(color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.33), radius: Float, x: Float = 0, y: Float = 0) -> _GroupModifier<Self> {
    guard !paint.compositingGroup, paint.blur == 0, paint.backdropBlur == 0 else {
      return _GroupModifier<Self>(paint: PaintProps(shadowColor: color, shadowBlur: radius, shadowOffset: SIMD2(x, y)), content: self)
    }
    var merged = paint
    merged.shadowColor = color; merged.shadowBlur = radius; merged.shadowOffset = SIMD2(x, y)
    let inner = _GroupModifier<Content>(paint: merged, gradient: gradient, content: content)
    return _GroupModifier<Self>(paint: PaintProps(), content: inner)
  }
}

/// Вью, чья тень ложится по её собственной форме (решение F3 финального ревью): фигура-лист (`ShapeView.shadow` — в её
/// paint) и обёртка заливки (`_GroupModifier.shadow` — сливается в неё). `.frame`/`.padding` сами ничего не рисуют и
/// передают тень внутрь такому содержимому: `Circle().fill(c).frame(width: 40, height: 40).shadow(…)` ≡
/// `Circle().fill(c).shadow(…).frame(…)` — круглая тень, как у SwiftUI, а не квадрат обёртки рамки. Прочее содержимое
/// (текст, материал, стек) — обобщённая `View.shadow`: своя прямоугольная обёртка. Публичный только потому, что
/// ограничивает публичные перегрузки.
/// ponytail: протокол принимает любой `_GroupModifier`, не только обёртку заливки: `Text(…).opacity(0.5).frame(60, 40)
/// .shadow(…)` даёт тень по рамке текста, а не 60×40, и вторая `.shadow` поверх первой через `.frame` заменяет её
/// (`Circle().fill(c).shadow(a).frame(…).shadow(b)` — только b). Апгрейд — признак «рисует заливку» у обёртки и
/// пересылка только к таким.
public protocol _ShapedShadow: View {
  associatedtype _Shadowed: View
  func shadow(color: RGBA, radius: Float, x: Float, y: Float) -> _Shadowed
}

extension _GroupModifier: _ShapedShadow {
  public typealias _Shadowed = _GroupModifier<Self>
}

extension _FrameModifier: _ShapedShadow where Content: _ShapedShadow {
  public typealias _Shadowed = _FrameModifier<Content._Shadowed>
  public func shadow(color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.33), radius: Float, x: Float = 0, y: Float = 0)
    -> _FrameModifier<Content._Shadowed> {
    .init(layout: layout, content: content.shadow(color: color, radius: radius, x: x, y: y))
  }
}

extension _PaddingModifier: _ShapedShadow where Content: _ShapedShadow {
  public typealias _Shadowed = _PaddingModifier<Content._Shadowed>
  public func shadow(color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.33), radius: Float, x: Float = 0, y: Float = 0)
    -> _PaddingModifier<Content._Shadowed> {
    .init(insets: insets, content: content.shadow(color: color, radius: radius, x: x, y: y))
  }
}

/// `.background(_: Material, cornerRadius:)` (решение I1 финальной волны плана 12): читает
/// `accessibilityReduceTransparency` окружения в момент reconcile — обычный `_GroupModifier` носил бы готовый paint,
/// собранный до того, как окружение известно. Корень меняет это значение через `envChanged` (полная пересборка
/// поддерева), так что отдельной инвалидации не нужно — paint пересчитывается заново при каждом commit после смены.
/// `edges` — края, где материал тянется до края экрана (решение 3 плана 14); скруглённый — нигде.
/// Тень (`.shadow`) в неё НЕ сливается (round 1 ревью плана 17): итоговый `paint` зависит от окружения
/// (`accessibilityReduceTransparency`) и известен только внутри `_reconcile`, а `.shadow` вызывается раньше, на
/// значении `_MaterialModifier` — своего `backdropBlur`/`radii` тут ещё нет, чтобы проверить условие группы или
/// подхватить радиус. Тень остаётся на своей обёртке снаружи (обобщённая `View.shadow`) — апгрейд-путь, если
/// понадобится точнее: заранее резолвить материал (принять `ColorScheme`/Reduce Transparency параметром) или
/// откладывать построение paint до `_reconcile` и там же мержить.
public struct _MaterialModifier<Content: View>: PrimitiveView {
  let material: Material
  let radius: Float
  let edges: Edge.Set
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let env = r.store.environments[Int(r.env)]
    let t = view.material.tint(for: env.colorScheme)
    let edges: Edge.Set = view.radius > 0 ? [] : view.edges
    let paint: PaintProps
    if env.accessibilityReduceTransparency {
      // Reduce Transparency (решение I1): непрозрачная тонировка, подложки нет вовсе.
      paint = PaintProps(fill: RGBA(r: t.r, g: t.g, b: t.b, a: 1), radii: SIMD4(repeating: view.radius), safeAreaEdges: edges)
    } else {
      paint = PaintProps(fill: t, radii: SIMD4(repeating: view.radius), safeAreaEdges: edges, backdropBlur: view.material.radius,
                         backdropSaturation: view.material.saturation)
    }
    r.container(Self.self, kind: .zstack, paint: paint, content: view.content)
  }
}

/// Смещение поддерева (решение 3 плана 6): нода .zstack со смещением, анимируется. Что обёртка делает с layout —
/// см. `View.offset(x:y:)`.
public struct _OffsetModifier<Content: View>: PrimitiveView {
  let offset: SIMD2<Float>
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setOffset(n, view.offset, animation: created ? nil : r.animation, time: r.time)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

/// Как ребёнок ложится в соотношение сторон (`.aspectRatio`, решение 2 плана 21): вписаться в предложение или покрыть его.
public enum ContentMode: Sendable { case fit, fill }

/// Форма clip'а (решение 5 плана 11): край режется со сглаживанием, в том числе под поворотом.
public enum ClipShape: Equatable, Sendable {
  case rect
  /// Радиусы углов: tl, tr, br, bl.
  case roundedRect(radii: SIMD4<Float>)
  /// Радиус — половина меньшей стороны: пилюля; в квадратной рамке — круг. ponytail: радиус 1e5 (SDF зажимает) —
  /// анимация к конечному радиусу идёт с рывком; апгрейд — флаг «половина стороны» в форме.
  case capsule
  public static func roundedRect(cornerRadius r: Float) -> ClipShape { .roundedRect(radii: SIMD4(repeating: r)) }
  var radii: SIMD4<Float> {
    switch self {
    case .rect: .zero
    case .roundedRect(let r): r
    case .capsule: SIMD4(repeating: 1e5)
    }
  }
}

/// Материал подложки (решение 6 плана 12): размытие того, что нарисовано под нодой (σ = radius points), насыщенность
/// и тонировка поверх; тонировка выбирается по теме (решение 6 плана 14, `tint(for:)`). Пресеты, светлые и тёмные,
/// подобраны на глаз под системные материалы (ponytail: калибровочная ручка — Apple точных значений не публикует).
public struct Material: Equatable, Sendable {
  public var radius: Float
  public var saturation: Float
  public var tint: RGBA
  /// Тонировка в тёмной теме (решение 6 плана 14); nil — та же, что в светлой.
  public var darkTint: RGBA?
  public init(radius: Float, saturation: Float = 1.8, tint: RGBA, darkTint: RGBA? = nil) {
    self.radius = radius; self.saturation = saturation; self.tint = tint; self.darkTint = darkTint
  }
  public func tint(for scheme: ColorScheme) -> RGBA { scheme == .dark ? darkTint ?? tint : tint }
  public static let ultraThin = Material(radius: 12, tint: RGBA(r: 1, g: 1, b: 1, a: 0.25), darkTint: RGBA(r: 0.08, g: 0.08, b: 0.1, a: 0.3))
  public static let thin = Material(radius: 16, tint: RGBA(r: 1, g: 1, b: 1, a: 0.4), darkTint: RGBA(r: 0.1, g: 0.1, b: 0.12, a: 0.45))
  public static let regular = Material(radius: 20, tint: RGBA(r: 1, g: 1, b: 1, a: 0.55), darkTint: RGBA(r: 0.11, g: 0.11, b: 0.13, a: 0.6))
  public static let thick = Material(radius: 24, tint: RGBA(r: 1, g: 1, b: 1, a: 0.7), darkTint: RGBA(r: 0.12, g: 0.12, b: 0.14, a: 0.75))
  /// Бар (навигация, композер): почти непрозрачный светлый; в тёмной теме — почти непрозрачный тёмный.
  public static let bar = Material(radius: 20, tint: RGBA(r: 0.97, g: 0.97, b: 0.98, a: 0.8), darkTint: RGBA(r: 0.1, g: 0.1, b: 0.11, a: 0.8))
}

extension View {
  public func padding(_ insets: Insets) -> _PaddingModifier<Self> { .init(insets: insets, content: self) }
  public func padding(_ all: Float = 16) -> _PaddingModifier<Self> { padding(Insets(all: all)) }

  /// Фиксированный размер по заданным осям (как у SwiftUI, решение 1 плана 16): рамка этого размера, ребёнку —
  /// предложение до него (не принуждение), ребёнок встаёт в рамке по `alignment`. Незаданная ось — насквозь.
  public func frame(width: Float? = nil, height: Float? = nil, alignment: Alignment = .center) -> _FrameModifier<Self> {
    frame(minWidth: width, maxWidth: width, minHeight: height, maxHeight: height, alignment: alignment)
  }
  /// Границы рамки (как у SwiftUI): по оси с заданной границей рамка берёт предложение родителя, зажатое в
  /// [min, max] (незаданная граница — размер ребёнка), ребёнку предлагает то же без минимума. `maxWidth: .infinity` —
  /// вся предложенная ширина; в main-оси стека — flex 1: делит свободное место, как у SwiftUI (M4 ревью плана 16).
  /// Конечный max в main-оси стека (там предложения нет, Flutter) обнимает ребёнка в [min, max]; min шире ребёнка
  /// предлагается ему заново — жадный (rect, картинка, скролл) займёт min. nil — граница не задана.
  public func frame(minWidth: Float? = nil, maxWidth: Float? = nil, minHeight: Float? = nil, maxHeight: Float? = nil,
                    alignment: Alignment = .center) -> _FrameModifier<Self> {
    typealias F = LayoutProps.FrameFlag
    var l = LayoutProps(alignment: alignment.simd)
    if let v = minWidth { l.minSize.x = v; l.frameFlags |= F.minX }
    if let v = maxWidth { l.maxSize.x = v; l.frameFlags |= F.maxX }
    if let v = minHeight { l.minSize.y = v; l.frameFlags |= F.minY }
    if let v = maxHeight { l.maxSize.y = v; l.frameFlags |= F.maxY }
    return .init(layout: l, content: self)
  }
  /// Доля свободного места по main-оси родительского стека. Стек видит flex и сквозь однодетные обёртки (`.opacity`,
  /// `.background`, `.padding`, жесты — решение 2 плана 16): `.flexGrow(1).opacity(x)` ≡ `.opacity(x).flexGrow(1)`.
  /// Через `.frame(…)` с заданными границами flex не проходит — рамка задаёт размер сама. В неограниченной по главной
  /// оси раскладке (контент скролла) flex не действует — ребёнок меряется по себе.
  public func flexGrow(_ grow: Float = 1) -> _FrameModifier<Self> { .init(layout: LayoutProps(flexGrow: grow), content: self) }

  /// Соотношение сторон `ratio` = ширина / высота (как у SwiftUI, решение 2 плана 21): ребёнку предлагается наибольший
  /// (`.fit`) или наименьший покрывающий (`.fill`) прямоугольник с этим соотношением в предложении; по оси без предела
  /// (строка `List`) — из ограниченной, обе без предела — ребёнок своего размера. `.fill` вылезает за предложение
  /// поровну с краёв — режьте `.clipped()`. Рамка задаёт размер сама: flex стека сквозь неё не идёт.
  public func aspectRatio(_ ratio: Float, contentMode: ContentMode = .fit) -> _FrameModifier<Self> {
    typealias F = LayoutProps.FrameFlag
    return .init(layout: LayoutProps(frameFlags: contentMode == .fill ? F.aspectFill : F.aspectFit, aspectRatio: ratio),
                 content: self)
  }

  /// Приоритет в стеке (как у SwiftUI, решение 2 плана 21): если детям ограниченного стека не хватает места по главной
  /// оси, дети с меньшим приоритетом перемеряются с остатком (`Text` переносится или усекается «…»). По умолчанию 0;
  /// стек, где никто приоритет не задал, при переполнении раскладывается как раньше — дети вылезают за край.
  public func layoutPriority(_ p: Double) -> _FrameModifier<Self> {
    .init(layout: LayoutProps(layoutPriority: Float(p)), content: self)
  }

  /// Накладка поверх (как `.overlay(alignment:content:)` у SwiftUI, решение 2 плана 21): размер — по этой вью (базе),
  /// накладке предлагается размер базы, она встаёт в базе по `alignment`. Flex и приоритет базы стек видит сквозь неё.
  public func overlay<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> _OverlayModifier<Self, V> {
    .init(alignment: alignment, isBackground: false, content: self, overlay: content())
  }

  /// Подложка под этой вью (как `.background(alignment:content:)` у SwiftUI): как `overlay`, но рисуется под базой.
  public func background<V: View>(alignment: Alignment = .center, @ViewBuilder content: () -> V) -> _OverlayModifier<Self, V> {
    .init(alignment: alignment, isBackground: true, content: self, overlay: content())
  }

  public func opacity(_ value: Float) -> _GroupModifier<Self> { .init(paint: PaintProps(opacity: value), content: self) }
  public func clipped() -> _GroupModifier<Self> { .init(paint: PaintProps(clipsChildren: true), content: self) }

  /// Обрезать поддерево по форме (как `.clipShape` у SwiftUI); радиусы анимируются. Углы физические (tl, tr, br, bl,
  /// как у `Rectangle(radii:)`) — в RTL не зеркалятся (в отличие от `.clipShape(.rect(cornerRadii:))` у SwiftUI).
  /// Не скругляйте заливку тем же радиусом под формой — AA края перемножится (решение M6 финальной волны плана 11).
  /// ponytail: hit-test режет по рамке, а не по форме; острова (UIView) формой не режутся.
  public func clipShape(_ s: ClipShape) -> _GroupModifier<Self> {
    .init(paint: PaintProps(radii: s.radii, clipsChildren: true), content: self)
  }
  /// Скруглить углы поддерева: `.clipShape(.roundedRect(cornerRadius: r))`. См. `clipShape` — физические углы, не
  /// дублируйте радиус в заливке под формой.
  public func cornerRadius(_ r: Float) -> _GroupModifier<Self> { clipShape(.roundedRect(cornerRadius: r)) }

  /// Честная opacity (как `.compositingGroup()` у SwiftUI, решение 5 плана 12): поддерево рисуется в свою текстуру, и
  /// opacity снаружи (`.compositingGroup().opacity(0.5)`) применяется к результату — перекрытия детей не просвечивают.
  /// Группа реально заводится только пока composite-opacity < 1 (решение M5 финальной волны плана 12): при opacity
  /// == 1 результат пиксель-в-пиксель совпадает с прямым рисованием (у Blink нет blend-мод), офскрин-проход не нужен
  /// и переключение при анимации к 1/от 1 незаметно. Материал (`.background(_: Material)`) внутри живой группы
  /// (opacity < 1) видит только содержимое той же группы, не то, что снаружи (решение M9 финальной волны плана 12); при
  /// opacity 1 группы нет, и материал видит настоящий фон — в конце затухания к 1 подложка переключается рывком (ponytail).
  public func compositingGroup() -> _GroupModifier<Self> { .init(paint: PaintProps(compositingGroup: true), content: self) }

  /// Гауссово размытие поддерева, σ = radius points (как `.blur(radius:)` у SwiftUI); анимируется; 0 — без прохода.
  /// ponytail: острова (UIView) не размываются. Материал (`.background(_: Material)`) внутри размытого поддерева
  /// видит только его содержимое (решение M9 финальной волны плана 12).
  public func blur(radius: Float) -> _GroupModifier<Self> { .init(paint: PaintProps(blur: radius), content: self) }

  /// Материал под содержимым (как `.background(.regularMaterial)` у SwiftUI, решение 6 плана 12): размытое то, что
  /// нарисовано под рамкой раньше, с насыщенностью и тонировкой; cornerRadius скругляет. ponytail: острова под
  /// материалом не размываются — они поверх Metal. Внутри группы (`.compositingGroup()`) или размытого поддерева
  /// (`.blur(radius:)`) подложка видит только содержимое той же группы (снаружи оно прозрачно) — материал рисуется
  /// как голая тонировка (решение M9 финальной волны плана 12). Reduce Transparency (решение I1 финальной волны
  /// плана 12) делает материал непрозрачной тонировкой без подложки вовсе. Касается края безопасной области — заливка
  /// тянется до края экрана (как у SwiftUI, решение 3 плана 14); скруглённая — нет.
  public func background(_ material: Material, cornerRadius: Float = 0,
                         ignoresSafeAreaEdges edges: Edge.Set = .all) -> _MaterialModifier<Self> {
    .init(material: material, radius: cornerRadius, edges: edges, content: self)
  }

  /// Заливка под содержимым по его рамке (как `.background(color, in: RoundedRectangle(cornerRadius:))` у SwiftUI):
  /// пузырь по тексту, плашка по кнопке. Решение 6 плана 13. Касается края безопасной области — заливка тянется до
  /// края экрана (как у SwiftUI, решение 3 плана 14); скруглённая — нет.
  public func background(_ color: RGBA, cornerRadius: Float = 0, ignoresSafeAreaEdges edges: Edge.Set = .all) -> _GroupModifier<Self> {
    .init(paint: PaintProps(fill: color, radii: SIMD4(repeating: cornerRadius), safeAreaEdges: cornerRadius > 0 ? [] : edges),
          content: self)
  }

  /// Линейный градиент под содержимым по его рамке (решение 1 плана 17) или по сцене (`space: .scene`, решение 4
  /// плана 19): два цвета — `fill`/`fill2` + `gradientAxis`, больше — таблица дерева.
  public func background(_ gradient: LinearGradient, cornerRadius: Float = 0) -> _GroupModifier<Self> {
    var p = PaintProps(radii: SIMD4(repeating: cornerRadius))
    let entry = gradient.paint(&p)
    return .init(paint: p, gradient: entry, content: self)
  }

  /// Радиальный градиент под содержимым по его рамке (решение 4 плана 19): центр — в долях рамки.
  public func background(_ gradient: RadialGradient, cornerRadius: Float = 0) -> _GroupModifier<Self> {
    var p = PaintProps(radii: SIMD4(repeating: cornerRadius))
    let entry = gradient.paint(&p)
    return .init(paint: p, gradient: entry, content: self)
  }

  /// Тень (как `.shadow(color:radius:x:y:)` у SwiftUI, решение 1 плана 17): своя обёртка `_GroupModifier` с
  /// shadowColor/Blur/Offset — рендер рисует тень как отдельный RectInstance формы ЭТОЙ обёртки (её `radii`, здесь
  /// всегда 0 — прямоугольник), а не по альфе содержимого, как у настоящего SwiftUI (ponytail решения 1 плана 17).
  /// Это ОБЩИЙ случай (Text, `_MaterialModifier`, любая другая `View`): для `_GroupModifier`-приёмника
  /// (`.background`/`.border`/`.clipShape`/…) более специфичный `_GroupModifier.shadow` выше побеждает — тень
  /// сливается в ту же обёртку и подхватывает её `radii` (round 1 ревью плана 17); у фигур-листьев
  /// (Circle/Capsule/RoundedRectangle) — `ShapeView.shadow` (Shapes.swift): тень в paint самого листа, по его форме;
  /// через `.frame`/`.padding` над ними — туда же (`_ShapedShadow`).
  public func shadow(color: RGBA = RGBA(r: 0, g: 0, b: 0, a: 0.33), radius: Float, x: Float = 0, y: Float = 0) -> _GroupModifier<Self> {
    .init(paint: PaintProps(shadowColor: color, shadowBlur: radius, shadowOffset: SIMD2(x, y)), content: self)
  }

  /// Рамка (как `.border(_:width:)` у SwiftUI, решение 1 плана 17): своя обёртка `_GroupModifier` с
  /// borderColor/Width и заданным радиусом — рамка обёртки, внутрь от её края. Рисуется ПОВЕРХ содержимого, как overlay
  /// у SwiftUI (решение F1 финального ревью): snapshot выносит рамку контейнера в op после детей, заливка и тень
  /// обёртки — до них. Радиусы остаются на обёртке — `.shadow` после `.border` сливается в неё и скругляется.
  public func border(_ color: RGBA, width: Float = 1, cornerRadius: Float = 0) -> _GroupModifier<Self> {
    .init(paint: PaintProps(radii: SIMD4(repeating: cornerRadius), borderColor: color, borderWidth: width), content: self)
  }

  public func font(_ f: Font) -> _EnvironmentModifier<Self, Font> { environment(\.font, f) }
  public func foregroundColor(_ c: RGBA) -> _EnvironmentModifier<Self, RGBA> { environment(\.foregroundColor, c) }
  /// Выравнивание строк многострочного `Text` в поддереве (решение 6 плана 15).
  public func multilineTextAlignment(_ a: TextAlignment) -> _EnvironmentModifier<Self, TextAlignment> {
    environment(\.textAlignment, a)
  }
  /// Межстрочный интервал `Text` в поддереве (решение 6 плана 15).
  public func lineSpacing(_ s: Float) -> _EnvironmentModifier<Self, Float> { environment(\.lineSpacing, s) }

  /// Сдвиг поддерева (как .offset у SwiftUI); анимируется. Смещение layout не трогает, но обёртка .zstack — как у
  /// opacity/clipped: tight-constraints родителя ребёнку приходят ослабленными, и он встаёт в top-leading угол.
  public func offset(x: Float = 0, y: Float = 0) -> _OffsetModifier<Self> { .init(offset: SIMD2(x, y), content: self) }
}
