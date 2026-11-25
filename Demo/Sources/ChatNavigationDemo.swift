import Blink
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
          Task { @UIActor [chat] in chat.sendPhoto(photo) }
        case .success(nil):
          break
        case .failure:
          let alert = UIAlertController(title: "Фото не открылось", message: "Выберите другое фото.", preferredStyle: .alert)
          alert.addAction(UIAlertAction(title: "OK", style: .default))
          conversation.present(alert, animated: true)
        }
      }
    }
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

private struct InboxConversation {
  let id: Int
  let name: String
  let isDirect: Bool
  var pinned = false
  var inRequests = false
}

@MainActor private final class ChatInboxController: UITableViewController {
  private var rows: [InboxConversation]
  private let open: (Int) -> Void
  private let remove: (Int) -> Void
  private let folders = UISegmentedControl(items: ["Чаты", "Запросы"])

  init(rows: [InboxConversation], open: @escaping (Int) -> Void, remove: @escaping (Int) -> Void) {
    self.rows = rows
    self.open = open
    self.remove = remove
    super.init(style: .insetGrouped)
    title = "Чаты"
  }

  required init?(coder: NSCoder) { fatalError("ChatInboxController requires conversations") }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "chat")
    folders.selectedSegmentIndex = 0
    folders.accessibilityIdentifier = "chat-inbox-folders"
    folders.addAction(UIAction { [weak self] _ in self?.tableView.reloadData() }, for: .valueChanged)
    navigationItem.titleView = folders
  }

  private var visibleRows: [InboxConversation] {
    rows.filter { $0.inRequests == (folders.selectedSegmentIndex == 1) }
      .sorted { ($0.pinned ? 0 : 1, $0.id) < ($1.pinned ? 0 : 1, $1.id) }
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visibleRows.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = visibleRows[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "chat", for: indexPath)
    var content = cell.defaultContentConfiguration()
    content.text = row.name
    content.secondaryText = row.pinned ? "Закреплён" : nil
    content.image = UIImage(systemName: row.pinned ? "pin.fill" : "bubble.left.fill")
    cell.contentConfiguration = content
    cell.accessoryType = .disclosureIndicator
    cell.accessibilityIdentifier = row.id == 0 ? "chat-conversation" : "chat-conversation-\(row.id)"
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    open(visibleRows[indexPath.row].id)
  }

  override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration? {
    let row = visibleRows[indexPath.row]
    let id = row.id
    var actions: [BlinkSwipeAction] = []
    if !row.inRequests {
      actions.append(BlinkSwipeAction(row.pinned ? "Открепить" : "Закрепить", systemImage: row.pinned ? "pin.slash" : "pin",
                                    color: .systemBlue) { [weak self] in self?.update(id) { $0.pinned.toggle() } ?? false })
    }
    if row.isDirect {
      actions.append(BlinkSwipeAction(row.inRequests ? "Вернуть" : "В запросы", systemImage: "tray",
                                    color: .systemIndigo) { [weak self] in
        self?.update(id) {
          $0.inRequests.toggle()
          $0.pinned = false
        } ?? false
      })
    }
    actions.append(BlinkSwipeAction("Удалить", systemImage: "trash", style: .destructive) { [weak self] in
      self?.confirmRemoval(id) ?? false
    })
    return BlinkSwipeAction.configuration(actions)
  }

  private func update(_ id: Int, apply: (inout InboxConversation) -> Void) -> Bool {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
    apply(&rows[index])
    Task { @MainActor [weak self] in self?.tableView.reloadData() }
    return true
  }

  private func confirmRemoval(_ id: Int) -> Bool {
    guard let row = rows.first(where: { $0.id == id }) else { return false }
    guard presentedViewController == nil else { return false }
    let alert = UIAlertController(title: "Удалить чат «\(row.name)»?", message: nil, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
    alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak self] _ in
      guard let self else { return }
      rows.removeAll { $0.id == id }
      remove(id)
      tableView.reloadData()
    })
    present(alert, animated: true)
    return true
  }
}
