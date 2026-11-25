/// An action revealed from the edge of a Blink list row.
public struct SwipeAction {
  let title: String
  let systemImage: String?
  let tint: RGBA
  let perform: @UIActor () -> Void

  public init(_ title: String, systemImage: String? = nil, tint: RGBA,
              perform: @escaping @UIActor () -> Void) {
    self.title = title
    self.systemImage = systemImage
    self.tint = tint
    self.perform = perform
  }
}

public enum SwipeActionEdge: Sendable { case leading, trailing }

extension View {
  /// Share `openRow` across rows to keep one set of actions open. Set it to nil
  /// to dismiss them. VoiceOver exposes the actions on the combined row.
  public func swipeActions<ID: Hashable>(id: ID, openRow: Binding<ID?>, edge: SwipeActionEdge = .trailing,
                                        allowsFullSwipe: Bool = true,
                                        actions: [SwipeAction]) -> some View {
    SwipeActionRow(id: id, openRow: openRow, edge: edge, allowsFullSwipe: allowsFullSwipe,
                   actions: actions, content: self)
  }
}

private struct SwipeActionRow<ID: Hashable, Content: View>: View {
  let id: ID
  let openRow: Binding<ID?>
  let edge: SwipeActionEdge
  let allowsFullSwipe: Bool
  let actions: [SwipeAction]
  let content: Content
  @State private var width: Float = 0
  @State private var dragStart: Float?
  @State private var dragReveal: Float = 0
  @Environment(\.layoutDirection) private var direction
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let preferredButtonWidth: Float = 82
  private var buttonWidth: Float { min(preferredButtonWidth, width / Float(max(1, actions.count))) }
  private var panelWidth: Float { buttonWidth * Float(actions.count) }
  private var isOpen: Bool { openRow.wrappedValue == id }
  private var alignment: Alignment { edge == .leading ? .leading : .trailing }
  private var sign: Float { (edge == .leading) == (direction == .leftToRight) ? 1 : -1 }

  var body: some View {
    if actions.isEmpty {
      content
    } else {
      let reveal = dragStart == nil ? (isOpen ? panelWidth : 0) : dragReveal
      rowWithAccessibilityActions
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
          if isOpen {
            Rectangle(fill: .clear).onTapGesture { settle(open: false) }.accessibilityHidden(true)
          }
        }
        .offset(x: reveal * sign)
        .overlay(alignment: alignment) {
          if reveal > 0 {
            buttons
              .frame(width: panelWidth)
              .frame(width: reveal, alignment: alignment)
              .clipped()
              .accessibilityHidden(dragStart != nil)
          }
        }
        .clipped()
        .onGeometryChange(for: Float.self, of: { $0.size.x }) { width = $0 }
        .onDrag(axis: .horizontal, changed: changed, ended: ended)
        .onDisappear { if isOpen { openRow.wrappedValue = nil } }
    }
  }

  private var rowWithAccessibilityActions: some View {
    var row = content.accessibilityElement()
    for index in actions.indices {
      row = row.accessibilityAction(named: actions[index].title) { activate(index) }
    }
    return row
  }

  private var buttons: some View {
    let order = edge == .leading ? Array(actions.indices) : Array(actions.indices.reversed())
    return HStack(spacing: 0) {
      ForEach(order, id: \.self) { index in
        let action = actions[index]
        VStack(spacing: 4) {
          if let symbol = action.systemImage { Image(systemName: symbol).font(Font(size: 16, weight: 600)) }
          Text(action.title).font(.system(.caption)).lineLimit(1)
        }
        .foregroundColor(.white)
        .frame(width: buttonWidth)
        .frame(maxHeight: .infinity)
        .background(action.tint)
        .onTapGesture { activate(index) }
        .accessibilityLabel(action.title)
      }
    }
  }

  private func changed(_ value: DragValue) {
    let translation = value.translation.x * sign
    if dragStart == nil {
      guard isOpen || translation > 0 else { return }
      if !isOpen, openRow.wrappedValue != nil { settle(open: false) }
      dragStart = isOpen ? panelWidth : 0
    }
    dragReveal = min(max(0, (dragStart ?? 0) + translation), panelWidth)
  }

  private func ended(_ value: DragValue) {
    guard let start = dragStart else { return }
    guard panelWidth > 0 else { settle(open: false); return }
    let distance = start + value.translation.x * sign
    if !value.isCancelled, allowsFullSwipe, width > 0, distance >= width * 0.75 {
      activate(0)
    } else {
      let open = value.isCancelled ? isOpen : distance + value.velocity.x * sign * 0.08 >= panelWidth / 2
      settle(open: open)
    }
  }

  private func settle(open: Bool) {
    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.28, dampingFraction: 0.85)) {
      openRow.wrappedValue = open ? id : nil
      dragStart = nil
    }
  }

  private func activate(_ index: Int) {
    guard actions.indices.contains(index) else { return }
    settle(open: false)
    actions[index].perform()
  }
}
