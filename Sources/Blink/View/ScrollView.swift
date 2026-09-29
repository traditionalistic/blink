/// Прокручиваемый контейнер (спек §7, решение 1): нода .scroll, дети — стек по оси (как VStack/HStack без spacing),
/// по main-оси не ограничены. Сам занимает предложенное (по неограниченной поперечной оси — размер содержимого, как
/// SwiftUI); в стеке — свободное место (flexGrow 1). Прокрутку ведёт
/// скрытый UIScrollView host view'а (BlinkHostView.attach(scene:)), смещение живёт в ScrollOffsets.
/// Вертикальный ScrollView/List внутри вертикального ScrollView (та же ось) получает высоту 0, если не задать
/// `.frame(height:)` явно: главная ось внешнего стека не ограничена, flexGrow там нечего забирать.
public struct ScrollView<Content: View>: PrimitiveView {
  public var axis: Axis
  public let content: Content
  var controller: ScrollController? = nil
  var watches: [_ScrollWatch] = []
  var refresh: (@UIActor () async -> Void)? = nil
  var targetBehavior: (any ScrollTargetBehavior)? = nil
  var indicatorVisibility: ScrollIndicatorVisibility = .automatic
  var disabled = false
  var bounce = ScrollBounceBehavior.automatic
  var handoff: Edge.Set = []

  public init(_ axis: Axis = .vertical, @ViewBuilder content: () -> Content) {
    self.axis = axis
    self.content = content()
  }

  /// Программная прокрутка этого ScrollView (решение 4 плана 13). Звать прямо на ScrollView.
  public func scrollController(_ c: ScrollController) -> ScrollView {
    var s = self
    s.controller = c
    return s
  }

  /// Как `.onScrollGeometryChange(for:of:action:)` у SwiftUI (решение 5 плана 13). Звать прямо на ScrollView.
  public func onScrollGeometryChange<T: Equatable>(for _: T.Type, of: @escaping @UIActor (ScrollGeometry) -> T,
                                                   action: @escaping @UIActor (T, T) -> Void) -> ScrollView {
    var s = self
    s.watches.append(.make(of, action))
    return s
  }

  /// Pull-to-refresh (решение 5 плана 13). Звать прямо на ScrollView.
  public func refreshable(action: @escaping @UIActor () async -> Void) -> ScrollView {
    var s = self
    s.refresh = action
    return s
  }

  /// Как `.onScrollPhaseChange` у SwiftUI (решение 2 плана 19): action(old, new) — после commit'а, в котором фаза
  /// сменилась (первая — точка отсчёта). Звать прямо на ScrollView.
  public func onScrollPhaseChange(_ action: @escaping @UIActor (ScrollPhase, ScrollPhase) -> Void) -> ScrollView {
    onScrollGeometryChange(for: ScrollPhase.self, of: { $0.phase }, action: action)
  }

  /// Как `.scrollTargetBehavior(_:)` у SwiftUI (решение 2 плана 19): куда доедет ScrollView, отпущенный пальцем.
  /// `.paging` (решение 5 плана 16) — страница по размеру самого ScrollView (`isPagingEnabled`), без понятия
  /// `scrollTargetLayout`: для «одна карточка — одна страница» карточка должна быть шириной/высотой с сам ScrollView, как
  /// в просмотре фото демо. `.viewAligned` — к началу ребёнка контента; свой тип — своя цель. Звать прямо на ScrollView.
  public func scrollTargetBehavior(_ behavior: some ScrollTargetBehavior) -> ScrollView {
    var s = self
    s.targetBehavior = behavior
    return s
  }

  /// Как `.scrollIndicators(_:)` у SwiftUI (решение 5 плана 16): `.automatic` — поведение UIKit по умолчанию (видимые).
  /// Звать прямо на ScrollView.
  public func scrollIndicators(_ visibility: ScrollIndicatorVisibility) -> ScrollView {
    var s = self
    s.indicatorVisibility = visibility
    return s
  }

  /// Как `.scrollDisabled(_:)` у SwiftUI (решение 5 плана 16): выключает только прокрутку пальцем — программная
  /// (`ScrollController`) работает и под ним. Звать прямо на ScrollView.
  public func scrollDisabled(_ disabled: Bool) -> ScrollView {
    var s = self
    s.disabled = disabled
    return s
  }

  /// Как `.scrollBounceBehavior(_:)` у SwiftUI (задача 6 подпроекта 21): резинка по оси самого скролла — `.basedOnSize`
  /// только когда контент больше контейнера. Звать прямо на ScrollView.
  public func scrollBounceBehavior(_ behavior: ScrollBounceBehavior) -> ScrollView {
    var s = self
    s.bounce = behavior
    return s
  }

  /// Отдача жеста у края (задача 6 подпроекта 21): у краёв `edges` (leading/trailing — логические), когда смещение у
  /// края (до 0.5 pt) и палец тянет наружу, прокрутка не начинается, если под пальцем есть объемлющая drag-цель
  /// (`.onDrag`) с осью скролла или без оси, — жест получает она: закрытие просмотра свайпом с первой страницы
  /// карусели, шторка у верха списка. Звать прямо на ScrollView.
  public func scrollEdgeHandoff(_ edges: Edge.Set = .all) -> ScrollView {
    var s = self
    s.handoff = edges
    return s
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .scroll) { ScrollViewBox() }
    let n = r.store.elements[Int(e)].node
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: ScrollViewBox.self)
    r.tree.setScroll(n, axis: view.axis)
    r.tree.setLayout(n, LayoutProps(flexGrow: 1))
    r.place(n)
    if let c = view.controller, !c.isBound(to: nil, scrollID: r.tree.scroll(n).id) {
      c.bind(scene: r.owner as? Scene, scrollID: r.tree.scroll(n).id, owner: nil, row: nil)
    }
    box.configure(&r, scroll: n, watches: view.watches, refresh: view.refresh,
                  behavior: view.targetBehavior, indicators: view.indicatorVisibility, disabled: view.disabled,
                  bounce: view.bounce, handoff: view.handoff)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

/// `.stickyHeader()` (решение 3 плана 19): нода .zstack с флагом sticky — как обёртка `.offset`.
public struct _StickyModifier<Content: View>: PrimitiveView {
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setSticky(n, true)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Липкий заголовок (решение 3 плана 19): в вертикальном ScrollView/List прилипает к верху видимой части под барами,
  /// пока его обычное место выше; следующий липкий того же скролла выталкивает его (низ — к верху следующего). Рисуется
  /// поверх остальных детей скролла. Вне вертикального скролла и внутри другого липкого — обычная обёртка.
  /// Заголовок без своей цели пропускает касания к строкам под ним — добавьте `.contentShape()` (решение I2 финальной
  /// волны плана 19; прокрутку заслон не держит). Звать последним: модификаторы после него (`.onTapGesture`,
  /// `.background`, `.accessibilityIdentifier`) остаются на обычном месте.
  /// ponytail: заголовок уходит из-под `.clipped()`/`.compositingGroup()` предков внутри скролла (рисуется после всех
  /// детей скролла); скролл и острова (UIView) внутри липкого стоят на обычном месте — зеркало UIScrollView и UIView не
  /// прилипают; VoiceOver читает заголовок после строк, рамка элемента — обычное место. Апгрейд — сдвиг липкого в
  /// ScrollInfo/IslandItem вложенных и отдельный проход accessibility.
  public func stickyHeader() -> _StickyModifier<Self> { .init(content: self) }
}
