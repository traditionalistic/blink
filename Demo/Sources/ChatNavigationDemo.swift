import Blink
import Observation
import UIKit

struct ChatNavigationActions: Sendable {
  var openInbox: (@MainActor @Sendable () -> Void)?
  var usesSystemNavigation = false
}

@MainActor enum ChatNavigationDemo {
  static func make(closable: Bool = false) -> UIViewController {
    let rows = [InboxConversation(id: 0, name: "Blink", isDirect: true),
                InboxConversation(id: 1, name: "Команда", isDirect: false)]
    var routes = Dictionary(uniqueKeysWithValues: rows.map { row in (row.id, conversation(for: row)) })
    let inbox = ChatInboxController(rows: rows, open: { routes[$0]?.actions.openConversation() },
                                   remove: { routes[$0] = nil })
    let navigation = BlinkNavigationController<ChatRoute>(root: inbox) { route in
      switch route {
      case .conversation(let id):
        return routes[id]!.controller
      case .details(let id):
        let actions = routes[id]!.actions
        return screen("Профиль") { ChatDetailsScreen(name: actions.name, close: { actions.closeDetails() }) }
      }
    }
    for route in routes.values { route.actions.navigation = navigation }
    if closable {
      inbox.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak navigation] _ in
        navigation?.dismiss(animated: true)
      })
    }
    return navigation
  }

  private static func conversation(for row: InboxConversation) -> (actions: ChatRouteActions, controller: UIViewController) {
    let actions = ChatRouteActions(id: row.id, name: row.name)
    let controller = ChatConversationController(scene: actions.chat.scene, setVisible: actions.setConversationVisible)
    controller.edgesForExtendedLayout = []
    controller.title = row.name
    let profile = UIBarButtonItem(image: UIImage(systemName: "person.crop.circle"), primaryAction: UIAction { _ in
      actions.openDetails()
    })
    profile.accessibilityLabel = "Профиль"
    profile.accessibilityIdentifier = "chat-title"
    let attach = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction { _ in actions.openAttachments() })
    attach.accessibilityLabel = "Вложения"
    attach.accessibilityIdentifier = "chat-attachments"
    controller.navigationItem.rightBarButtonItems = [attach, profile]
    return (actions, controller)
  }

  fileprivate static func screen<Content: View>(_ title: String, content: @escaping @UIActor @Sendable () -> Content)
    -> BlinkScreenController {
    let scene = Scene(viewport: .zero)
    Task { @UIActor in scene.setContent(content()) }
    let controller = BlinkScreenController(scene: scene)
    controller.title = title
    controller.edgesForExtendedLayout = []
    return controller
  }

  fileprivate static func actionScreen(_ title: String, _ actions: [(title: String, symbol: String, id: String, run: @MainActor () -> Void)])
    -> UIViewController {
    let controller = UIViewController()
    controller.title = title
    controller.view.backgroundColor = .systemGroupedBackground
    let stack = UIStackView(arrangedSubviews: actions.map { action in
      var style = UIButton.Configuration.tinted()
      style.title = action.title
      style.image = UIImage(systemName: action.symbol)
      style.imagePadding = 10
      style.buttonSize = .large
      let button = UIButton(configuration: style, primaryAction: UIAction { _ in action.run() })
      button.accessibilityIdentifier = action.id
      button.contentHorizontalAlignment = .leading
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
      return button
    })
    stack.axis = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    controller.view.addSubview(stack)
    let guide = controller.view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 16),
    ])
    return controller
  }
}

private enum ChatRoute: Hashable { case conversation(Int), details(Int) }

@MainActor private final class ChatRouteActions {
  weak var navigation: BlinkNavigationController<ChatRoute>?
  let id: Int
  let name: String
  let chat = ChatDemo(viewport: .zero, navigation: .init(usesSystemNavigation: true))
  private var visibilityTask: Task<Void, Never>?
  private var attachments: BlinkSheetController?
  private let photoPicker = BlinkPhotoPicker()
  private weak var photoEditor: UINavigationController?

  init(id: Int, name: String) {
    self.id = id
    self.name = name
  }

  func openConversation() { navigation?.setPath([.conversation(id)]) }
  func openDetails() {
    navigation?.topViewController?.viewIfLoaded?.endEditing(true)
    navigation?.setPath([.conversation(id), .details(id)])
  }
  func closeDetails() { openConversation() }

  func setConversationVisible(_ visible: Bool) {
    visibilityTask?.cancel()
    visibilityTask = Task { @UIActor [chat] in
      guard !Task.isCancelled else { return }
      if visible { chat.start() } else { chat.stop() }
    }
  }

  func openAttachments() {
    guard let navigation, navigation.path == [.conversation(id)], let conversation = navigation.topViewController,
          attachments == nil, conversation.presentedViewController == nil, conversation.viewIfLoaded?.window != nil
    else { return }
    conversation.viewIfLoaded?.endEditing(true)
    let root = ChatNavigationDemo.actionScreen("Вложения", [
      ("Выбрать фото", "photo.on.rectangle", "chat-pick-photo", { [weak self] in self?.pickPhoto() }),
      ("Отправить демо-фото", "photo", "chat-attach-demo-photo", { [weak self] in self?.sendDemoPhoto() }),
      ("Кадрировать демо-фото", "crop", "chat-edit-demo-photo", { [weak self] in self?.editDemoPhoto() }),
    ])
    let sheet = BlinkSheetController(root: root) { [weak self, weak root] in
      guard let root, self?.attachments?.viewControllers.first === root else { return }
      self?.attachments = nil
    }
    let close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak sheet] _ in sheet?.dismiss(animated: true) })
    close.accessibilityIdentifier = "chat-attachment-close"
    root.navigationItem.rightBarButtonItem = close
    attachments = sheet
    conversation.present(sheet, animated: true)
  }

  private func sendDemoPhoto() {
    guard let sheet = attachments, !sheet.isBeingDismissed else { return }
    sheet.dismiss(animated: true) { [chat] in Task { @UIActor in chat.sendPhoto(nil) } }
  }

  private func pickPhoto() {
    guard let sheet = attachments, !sheet.isBeingDismissed, let conversation = navigation?.topViewController else { return }
    sheet.dismiss(animated: true) { [weak self, weak conversation] in
      guard let self, let conversation, navigation?.topViewController === conversation else { return }
      photoPicker.present(from: conversation) { [weak self, weak conversation] result in
        guard let self, let conversation, navigation?.topViewController === conversation else { return }
        switch result {
        case .success(let photo?):
          self.edit(photo, in: conversation)
        case .success(nil):
          break
        case .failure:
          showPhotoError(in: conversation)
        }
      }
    }
  }

  private func editDemoPhoto() {
    guard let sheet = attachments, !sheet.isBeingDismissed, let conversation = navigation?.topViewController else { return }
    sheet.dismiss(animated: true) { [weak self, weak conversation] in
      Task { @MainActor in
        guard let self, let conversation else { return }
        do {
          let photo = try await BlinkPickedPhoto.importing(ChatScreen.photoData[0])
          self.edit(photo, in: conversation)
        } catch {
          if self.navigation?.topViewController === conversation, conversation.presentedViewController == nil {
            self.showPhotoError(in: conversation)
          }
        }
      }
    }
  }

  private func edit(_ photo: BlinkPickedPhoto, in conversation: UIViewController) {
    guard navigation?.topViewController === conversation, conversation.viewIfLoaded?.window != nil,
          conversation.presentedViewController == nil else { return }
    let finish: @MainActor @Sendable (BlinkPickedPhoto?) -> Void = { [weak self, weak conversation] output in
      guard let self, let editor = photoEditor, let conversation, conversation.presentedViewController === editor,
            !editor.isBeingDismissed else { return }
      editor.dismiss(animated: true) { [chat] in
        if let output { Task { @UIActor in chat.sendPhoto(output) } }
      }
    }
    let screen = ChatNavigationDemo.screen("Обрезка") { ChatPhotoCropScreen(photo: photo, finish: finish) }
    let editor = UINavigationController(rootViewController: screen)
    editor.modalPresentationStyle = .fullScreen
    photoEditor = editor
    conversation.present(editor, animated: true)
  }

  private func showPhotoError(in controller: UIViewController) {
    let alert = UIAlertController(title: "Фото не открылось", message: "Выберите другое фото.", preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "OK", style: .default))
    controller.present(alert, animated: true)
  }
}

private final class ChatConversationController: BlinkScreenController {
  private let setVisible: (Bool) -> Void

  init(scene: Scene, setVisible: @escaping (Bool) -> Void) {
    self.setVisible = setVisible
    super.init(scene: scene)
  }

  required init?(coder: NSCoder) { fatalError("ChatConversationController requires a Scene") }

  override func viewWillAppear(_ animated: Bool) {
    setVisible(true)
    super.viewWillAppear(animated)
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    setVisible(false)
  }
}

private struct ChatDetailsScreen: View {
  let name: String
  let close: @MainActor @Sendable () -> Void
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    ChatProfile(palette: .of(colorScheme), name: name, showsOwnBar: false) {
      Task { @MainActor in close() }
    }
  }
}

private struct InboxConversation: Identifiable, Sendable {
  let id: Int
  let name: String
  let isDirect: Bool
  var pinned = false
  var inRequests = false
}

@UIActor @Observable private final class ChatInboxModel {
  var rows: [InboxConversation]
  var showsRequests = false

  nonisolated init(rows: [InboxConversation]) { _rows = rows }

  func update(_ id: Int, _ apply: (inout InboxConversation) -> Void) {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
    apply(&rows[index])
  }
}

private struct ChatInboxScreen: View {
  let model: ChatInboxModel
  let open: @MainActor @Sendable (Int) -> Void
  let confirmRemoval: @MainActor @Sendable (InboxConversation) -> Void
  @State private var openRow: Int?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.horizontalSizeClass) private var sizeClass

  var body: some View {
    let palette = ChatPalette.of(colorScheme)
    let rows = model.rows.filter { $0.inRequests == model.showsRequests }
      .sorted { ($0.pinned ? 0 : 1, $0.id) < ($1.pinned ? 0 : 1, $1.id) }
    List(rows, estimatedRowHeight: 72) { row in
      HStack(spacing: 12) {
        Label {
          VStack(alignment: .leading, spacing: 4) {
            Text(row.name).font(.system(.body, weight: 600))
            if row.pinned { Text("Закреплён").font(.system(.caption)).foregroundColor(palette.secondaryText) }
          }
        } icon: {
          Image(systemName: row.pinned ? "pin.fill" : "bubble.left.fill")
            .foregroundColor(palette.accent)
            .frame(width: 28)
        }
        Spacer()
        Image(systemName: "chevron.forward").foregroundColor(palette.secondaryText).accessibilityHidden()
      }
      .padding(Insets(top: 12, leading: 16, bottom: 12, trailing: 16))
      .frame(minHeight: 72)
      .background(palette.incoming)
      .onTapGesture { Task { @MainActor in open(row.id) } }
      .accessibilityLabel(row.name)
      .accessibilityValue(row.pinned ? "Закреплён" : "")
      .accessibilityIdentifier(row.id == 0 ? "chat-conversation" : "chat-conversation-\(row.id)")
      .swipeActions(id: row.id, openRow: $openRow, allowsFullSwipe: false, actions: actions(for: row))
      .frame(maxWidth: sizeClass == .regular ? 620 : .infinity)
      .frame(maxWidth: .infinity)
      .padding(Insets(top: 1, leading: 16, bottom: 1, trailing: 16))
    }
    .onScrollPhaseChange { _, phase in if phase == .interacting { openRow = nil } }
    .background(palette.background)
    .foregroundColor(palette.text)
    .onChange(of: model.showsRequests) { openRow = nil }
  }

  private func actions(for row: InboxConversation) -> [SwipeAction] {
    var actions: [SwipeAction] = []
    if !row.inRequests {
      actions.append(SwipeAction(row.pinned ? "Открепить" : "Закрепить",
                                 systemImage: row.pinned ? "pin.slash" : "pin",
                                 tint: RGBA(r: 0.08, g: 0.34, b: 0.75)) {
        model.update(row.id) { $0.pinned.toggle() }
      })
    }
    if row.isDirect {
      actions.append(SwipeAction(row.inRequests ? "Вернуть" : "В запросы", systemImage: "tray",
                                 tint: RGBA(r: 0.31, g: 0.24, b: 0.61)) {
        model.update(row.id) { $0.inRequests.toggle(); $0.pinned = false }
      })
    }
    actions.append(SwipeAction("Удалить", systemImage: "trash", tint: RGBA(r: 0.73, g: 0.12, b: 0.18)) {
      Task { @MainActor in confirmRemoval(row) }
    })
    return actions
  }
}

@MainActor private final class ChatInboxController: BlinkScreenController {
  private let model: ChatInboxModel
  private let remove: (Int) -> Void
  private let folders = UISegmentedControl(items: ["Чаты", "Запросы"])
  private var folderUpdate: Task<Void, Never>?

  init(rows: [InboxConversation], open: @escaping @MainActor @Sendable (Int) -> Void,
       remove: @escaping (Int) -> Void) {
    let scene = Scene(viewport: .zero)
    let model = ChatInboxModel(rows: rows)
    self.model = model
    self.remove = remove
    super.init(scene: scene)
    title = "Чаты"
    edgesForExtendedLayout = []
    let confirm: @MainActor @Sendable (InboxConversation) -> Void = { [weak self] in self?.confirmRemoval($0) }
    Task { @UIActor in
      scene.setContent(ChatInboxScreen(model: model, open: open, confirmRemoval: confirm))
    }
  }

  required init?(coder: NSCoder) { fatalError("ChatInboxController requires conversations") }

  override func viewDidLoad() {
    super.viewDidLoad()
    folders.selectedSegmentIndex = 0
    folders.accessibilityIdentifier = "chat-inbox-folders"
    folders.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      let showsRequests = folders.selectedSegmentIndex == 1
      folderUpdate?.cancel()
      folderUpdate = Task { @UIActor [model] in
        guard !Task.isCancelled else { return }
        model.showsRequests = showsRequests
      }
    }, for: .valueChanged)
    navigationItem.titleView = folders
  }

  private func confirmRemoval(_ row: InboxConversation) {
    guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
    let alert = UIAlertController(title: "Удалить чат «\(row.name)»?", message: nil, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
    alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak self] _ in
      guard let self else { return }
      remove(row.id)
      Task { @UIActor [model] in model.rows.removeAll { $0.id == row.id } }
    })
    present(alert, animated: true)
  }
}
