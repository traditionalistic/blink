/// `.ignoresSafeArea` (решение 2 плана 14): .padding-нода, отступ которой ставит Scene после layout. Reconcile layout не
/// пишет — иначе каждая пересборка сбрасывала бы отступ, и commit делал бы лишний проход.
public struct _SafeAreaModifier<Content: View>: PrimitiveView {
  let mode: SafeAreaPayload.Mode
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .padding) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setSafeArea(n, view.mode)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Как `.ignoresSafeArea` у SwiftUI (решение 2 плана 14): на краях, которых view касается, её содержимое тянется до
  /// края экрана. Гибкое содержимое растёт, место view в раскладке прежнее; фиксированный размер ставьте снаружи:
  /// `.ignoresSafeArea().frame(height: 44)`. ponytail: внутри скролла и по `.offset`/трансформу касание не ищется.
  /// ponytail: содержимое фиксированного размера (не заполняет расширение) слот не меняет, но встаёт в (−left, −top) —
  /// сдвигается к краю экрана на глубину safe area, а не растёт (`layoutPadding`); SwiftUI поставил бы его в
  /// расширенную область по своему выравниванию. Апгрейд — выравнивать ребёнка по свободному месту расширения.
  /// Расширяется ребёнок, а не сама нода: модификаторы ПОСЛЕ `.ignoresSafeArea()` видят прежний слот — жест и
  /// `.contentShape()` ловят касания только в нём, `.onGeometryChange` сообщает его рамку. Ставьте их внутрь:
  /// `Rectangle(…).onTapGesture { … }.ignoresSafeArea()` (решение I2 финальной волны плана 14). ponytail: апгрейд —
  /// hit-op и запись геометрии обёртки следуют за расширением ребёнка.
  public func ignoresSafeArea(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all) -> _SafeAreaModifier<Self> {
    .init(mode: .ignore(edges: edges, regions: regions), content: self)
  }
}

/// `.safeAreaInset(edge:)` (решение 5 плана 14): бар у края поверх содержимого; вертикальные скроллы содержимого,
/// касающиеся края, получают высоту бара отступом контента (лента уходит под бар), без скроллов — содержимое над баром.
public struct _SafeAreaInsetModifier<Content: View, Bar: View>: View {
  let edge: VerticalEdge
  let spacing: Float
  let content: Content
  let bar: Bar
  public var body: some View {
    ZStack(alignment: edge == .top ? .top : .bottom) {
      _SafeAreaModifier(mode: .inset(edge: edge, spacing: spacing), content: content)
      VStack(spacing: 0) { bar }                                 // бар из нескольких view — одна нода, высота — сумма
    }
  }
}

extension View {
  /// Как `.safeAreaInset(edge:spacing:content:)` у SwiftUI — только верх и низ. ponytail: внутри скролла отступа нет
  /// (бар поверх). ponytail: бары одного края не складываются — оба у края (отступы контента суммируются), а
  /// `.safeAreaInset` внутри `.ignoresSafeArea` ставит бар под системную вставку. Порядок —
  /// `List(…).ignoresSafeArea(edges: .top).safeAreaInset(edge: .top) { … }`. Апгрейд — вложенный бар сдвигать на отступы
  /// внешних записей того же края. Фон бара (`.background(.bar)`) касаний не заслоняет — строки ленты под баром
  /// получали бы долгое нажатие и прокрутку сквозь него; бару над скроллом нужен `.contentShape()` (решение I3 финальной
  /// волны плана 14).
  public func safeAreaInset<Bar: View>(edge: VerticalEdge, spacing: Float = 0,
                                       @ViewBuilder content: () -> Bar) -> _SafeAreaInsetModifier<Self, Bar> {
    .init(edge: edge, spacing: spacing, content: self, bar: content())
  }
}
