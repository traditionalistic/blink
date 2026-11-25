import Blink
import UIKit

struct ChatNavigationActions: Sendable {
  var openInbox: (@MainActor @Sendable () -> Void)?
  var usesSystemNavigation = false
}

@MainActor enum ChatNavigationDemo {
  static func make(closable: Bool = false) -> UIViewController {
    let actions = ChatRouteActions()
    let chat = ChatDemo(viewport: .zero, navigation: .init(usesSystemNavigation: true))
    actions.chat = chat
    let inbox = actionScreen("Чаты", buttonTitle: "Blink", symbol: "bubble.left.fill", id: "chat-conversation") {
      actions.openConversation()
    }
    let conversation = ChatConversationController(scene: chat.scene, setVisible: actions.setConversationVisible)
    conversation.edgesForExtendedLayout = []
    conversation.title = "Blink"
    let profile = UIBarButtonItem(image: UIImage(systemName: "person.crop.circle"), primaryAction: UIAction { _ in
      actions.openDetails()
    })
    profile.accessibilityLabel = "Профиль"
    profile.accessibilityIdentifier = "chat-title"
    let attach = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction { _ in actions.openAttachments() })
    attach.accessibilityLabel = "Вложения"
    attach.accessibilityIdentifier = "chat-attachments"
    conversation.navigationItem.rightBarButtonItems = [attach, profile]
    let navigation = BlinkNavigationController<ChatRoute>(root: inbox) { route in
      switch route {
      case .conversation: return conversation
      case .details:
        return screen("Профиль") { ChatDetailsScreen(close: { actions.closeDetails() }) }
      }
    }
    actions.navigation = navigation
    if closable {
      inbox.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak navigation] _ in
        navigation?.dismiss(animated: true)
      })
    }
    return navigation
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

  fileprivate static func actionScreen(_ title: String, buttonTitle: String, symbol: String, id: String,
                                       action: @escaping @MainActor () -> Void) -> UIViewController {
    let controller = UIViewController()
    controller.title = title
    controller.view.backgroundColor = .systemGroupedBackground
    var style = UIButton.Configuration.tinted()
    style.title = buttonTitle
    style.image = UIImage(systemName: symbol)
    style.imagePadding = 10
    style.buttonSize = .large
    let button = UIButton(configuration: style, primaryAction: UIAction { _ in action() })
    button.accessibilityIdentifier = id
    button.contentHorizontalAlignment = .leading
    button.translatesAutoresizingMaskIntoConstraints = false
    controller.view.addSubview(button)
    let guide = controller.view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
      button.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
      button.topAnchor.constraint(equalTo: guide.topAnchor, constant: 16),
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
    ])
    return controller
  }
}

private enum ChatRoute: Hashable { case conversation, details }

@MainActor private final class ChatRouteActions {
  weak var navigation: BlinkNavigationController<ChatRoute>?
  var chat: ChatDemo?
  private var visibilityTask: Task<Void, Never>?
  private var attachments: BlinkSheetController?

  func openConversation() { navigation?.setPath([.conversation]) }
  func openDetails() {
    navigation?.topViewController?.viewIfLoaded?.endEditing(true)
    navigation?.setPath([.conversation, .details])
  }
  func closeDetails() { navigation?.setPath([.conversation]) }

  func setConversationVisible(_ visible: Bool) {
    visibilityTask?.cancel()
    guard let chat else { return }
    visibilityTask = Task { @UIActor in
      guard !Task.isCancelled else { return }
      if visible { chat.start() } else { chat.stop() }
    }
  }

  func openAttachments() {
    guard let navigation, navigation.path == [.conversation], let conversation = navigation.topViewController,
          attachments == nil, conversation.presentedViewController == nil, conversation.viewIfLoaded?.window != nil
    else { return }
    conversation.viewIfLoaded?.endEditing(true)
    let root = ChatNavigationDemo.actionScreen("Вложения", buttonTitle: "Отправить демо-фото", symbol: "photo",
                                              id: "chat-attach-demo-photo") { [weak self] in self?.sendPhoto() }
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

  private func sendPhoto() {
    guard let sheet = attachments, !sheet.isBeingDismissed, let chat else { return }
    sheet.dismiss(animated: true) { Task { @UIActor in chat.sendDemoPhoto() } }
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
  let close: @MainActor @Sendable () -> Void
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    ChatProfile(palette: .of(colorScheme), showsOwnBar: false) {
      Task { @MainActor in close() }
    }
  }
}
