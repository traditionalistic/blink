/// A pager with equally sized pages and unique IDs. Selection follows the visible
/// page. Assigning an ID jumps to it, with the first page as the fallback.
/// Vertical pages use a virtualized list.
public struct PagedScrollView<ID: Hashable, Page: View>: View {
  let axis: Axis
  let ids: [ID]
  let size: SIMD2<Float>
  let selection: Binding<ID?>
  let edgeHandoff: Edge.Set
  let page: @UIActor (ID) -> Page
  @Environment(\.layoutDirection) private var direction
  @State private var position: Position

  public init(_ axis: Axis = .horizontal, ids: [ID], pageSize: SIMD2<Float>, selection: Binding<ID?>,
              edgeHandoff: Edge.Set = [],
              @ViewBuilder page: @escaping @UIActor (ID) -> Page) {
    self.axis = axis
    self.ids = ids
    self.size = pageSize
    self.selection = selection
    self.edgeHandoff = edgeHandoff
    self.page = page
    _position = State(wrappedValue: Position())
  }

  private struct Layout: Equatable {
    let ids: [ID]
    let axis: Axis
    let extent: Float
    let reversed: Bool

    func visibleID(at offset: Double) -> ID? {
      guard extent > 0, !ids.isEmpty, offset.isFinite else { return nil }
      let index = Int(min(max((offset / Double(extent)).rounded(), 0), Double(ids.count - 1)))
      return ids[reversed ? ids.count - index - 1 : index]
    }

    func offset(for id: ID) -> Double? {
      guard extent > 0, let index = ids.firstIndex(of: id) else { return nil }
      return Double(extent) * Double(reversed ? ids.count - index - 1 : index)
    }
  }

  private struct Input: Equatable {
    let layout: Layout
    let selection: ID?
  }

  @UIActor private final class Position {
    let controller = ScrollController()
    var layout: Layout?
    var visible: ID?
    var pendingJump: Task<Void, Never>?
  }

  public var body: some View {
    let width = size.x.isFinite ? max(0, size.x) : 0
    let height = size.y.isFinite ? max(0, size.y) : 0
    let layout = Layout(ids: ids, axis: axis, extent: axis == .horizontal ? width : height,
                        reversed: axis == .horizontal && direction == .rightToLeft)
    let input = Input(layout: layout, selection: selection.wrappedValue)
    pages(width: width, height: height, layout: layout)
      .frame(width: width, height: height)
      .onChange(of: input, initial: true) { _, request in synchronize(request) }
      .onDisappear { position.pendingJump?.cancel() }
  }

  @ViewBuilder private func pages(width: Float, height: Float, layout: Layout) -> some View {
    if axis == .vertical {
      // List estimates and cached heights both belong to this viewport.
      ForEach([height], id: \.self) { height in
        List(ids, id: \.self, estimatedRowHeight: height) { id in
          page(id).frame(width: width, height: height)
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeHandoff(edgeHandoff)
        .scrollController(position.controller)
        .onScrollGeometryChange(for: ID?.self, of: { layout.visibleID(at: $0.contentOffset.y) }) { _, id in
          scrolled(to: id, layout: layout)
        }
      }
    } else {
      ScrollView(.horizontal) {
        HStack(spacing: 0) {
          ForEach(ids, id: \.self) { id in
            page(id).frame(width: width, height: height)
          }
        }
      }
      .scrollTargetBehavior(.paging)
      .scrollIndicators(.hidden)
      .scrollBounceBehavior(.basedOnSize)
      .scrollEdgeHandoff(edgeHandoff)
      .scrollController(position.controller)
      .onScrollGeometryChange(for: ID?.self, of: { layout.visibleID(at: $0.contentOffset.x) }) { _, id in
        scrolled(to: id, layout: layout)
      }
    }
  }

  private func scrolled(to id: ID?, layout: Layout) {
    let state = position
    guard state.layout == layout, state.pendingJump == nil, state.visible != id else { return }
    state.visible = id
    if selection.wrappedValue != id { selection.wrappedValue = id }
  }

  private func synchronize(_ request: Input) {
    let state = position
    let layout = request.layout
    let id = request.selection.flatMap { layout.ids.contains($0) ? $0 : nil } ?? layout.ids.first
    if request.selection != id { selection.wrappedValue = id }
    guard state.layout != layout || state.visible != id else { return }
    state.layout = layout
    state.visible = id
    state.pendingJump?.cancel()
    state.pendingJump = nil
    guard let id, let offset = layout.offset(for: id) else { return }
    // onChange runs before layout. Apply the jump after the new page frames are committed.
    state.pendingJump = Task { @UIActor [weak state] in
      guard let state, !Task.isCancelled else { return }
      if layout.axis == .vertical { state.controller.scrollTo(y: offset) }
      else { state.controller.scrollTo(x: offset) }
      state.pendingJump = nil
    }
  }
}
