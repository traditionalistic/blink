/// Действие системного контекстного меню. `id` сохраняет адрес действия между пересборками, пока меню открыто.
public struct ContextMenuItem: Sendable {
  let id: String
  let title: String
  let systemImage: String?
  let destructive: Bool
  let enabled: Bool
  let action: Action

  enum Action: Sendable {
    case handler(@UIActor () -> Void)
    case copy(String)
    case select(String)
    #if canImport(UIKit)
    case share(BlinkShareItem)
    #endif
  }

  public init(_ title: String, id: String? = nil, systemImage: String? = nil, destructive: Bool = false,
              enabled: Bool = true, action: @escaping @UIActor () -> Void) {
    self.init(title, id: id, systemImage: systemImage, destructive: destructive, enabled: enabled, action: .handler(action))
  }

  private init(_ title: String, id: String?, systemImage: String?, destructive: Bool = false, enabled: Bool = true,
               action: Action) {
    self.id = id ?? title
    self.title = title
    self.systemImage = systemImage
    self.destructive = destructive
    self.enabled = enabled
    self.action = action
  }

  /// Копирует весь переданный текст в системный буфер.
  public static func copyText(_ text: String, title: String, id: String? = nil) -> Self {
    Self(title, id: id, systemImage: "doc.on.doc", action: .copy(text))
  }

  /// Открывает текст для выделения и копирования через системные выделение и меню.
  public static func selectText(_ text: String, title: String, id: String? = nil) -> Self {
    Self(title, id: id, systemImage: "text.cursor", action: .select(text))
  }

  #if canImport(UIKit)
  public static func share(_ item: BlinkShareItem, title: String, id: String? = nil) -> Self {
    Self(title, id: id, systemImage: "square.and.arrow.up", action: .share(item))
  }
  #endif
}

struct ContextMenuContent: Sendable {
  let preview: String?
  let items: [ContextMenuItem]

  func item(_ id: String) -> ContextMenuItem? { items.first { $0.id == id && $0.enabled } }
}

struct ContextMenuEvent: Sendable {
  let target: UInt32
  let item: String
}

final class ContextMenuBox: GestureBox {
  let islands: IslandRegistry?
  init(_ islands: IslandRegistry?) { self.islands = islands }
  override func willFree() { islands?.setContextMenu(nil, for: id) }
}

public struct _ContextMenuModifier<Content: View>: PrimitiveView {
  let menu: ContextMenuContent
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let islands = r.islands
    let (e, created) = r.match(Self.self, node: .zstack) { ContextMenuBox(islands) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: ContextMenuBox.self)
    if created { r.store.register(box) }
    let hasItems = !view.menu.items.isEmpty
    islands?.setContextMenu(hasItems ? view.menu : nil, for: box.id)
    r.gestureTarget(e, id: box.id, mask: hasItems ? .contextMenu : [], content: view.content, created: created)
  }
}

extension View {
  /// Долгое нажатие открывает меню UIKit. В точке меню имеет приоритет перед `onLongPressGesture`.
  public func contextMenu(_ items: [ContextMenuItem], preview: String? = nil) -> _ContextMenuModifier<Self> {
    var ids: Set<String> = []
    let unique = items.filter { ids.insert($0.id).inserted }
    return .init(menu: ContextMenuContent(preview: preview, items: unique), content: self)
  }
}
