#if canImport(UIKit)
import UIKit

/// Одно взаимодействие UIKit для всех видимых целей контекстного меню сцены.
@MainActor final class BlinkContextMenus: NSObject, UIContextMenuInteractionDelegate {
  weak var host: BlinkHostView?
  lazy var interaction = UIContextMenuInteraction(delegate: self)
  private var active: PreviewSource?

  init(host: BlinkHostView) { self.host = host }

  private struct PreviewSource {
    let identifier: NSString
    let bounds: CGRect
  }

  func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                              configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
    guard let host, host.ownsTouch(on: host.hitTest(location, with: nil)), let scene = host.scene,
          let target = scene.source.contextMenuTarget(at: SIMD2(Float(location.x), Float(location.y))),
          let content = scene.islands.contextMenu(target.id) else { return nil }
    let rect = CGRect(x: CGFloat(target.bounds.origin.x), y: CGFloat(target.bounds.origin.y),
                      width: CGFloat(target.bounds.size.x), height: CGFloat(target.bounds.size.y)).intersection(host.bounds)
    guard !rect.isEmpty else { return nil }
    let identifier = UUID().uuidString as NSString
    active = PreviewSource(identifier: identifier, bounds: rect)
    let preview: UIContextMenuContentPreviewProvider? = content.preview.map { text in
      { Self.makeTextPreview(text) }
    }
    return UIContextMenuConfiguration(identifier: identifier, previewProvider: preview) { [weak host, weak scene] _ in
      guard let host, let scene, host.scene === scene, let menu = scene.islands.contextMenu(target.id) else { return nil }
      return UIMenu(children: menu.items.map { item in
        var attributes: UIMenuElement.Attributes = []
        if !item.enabled { attributes.insert(.disabled) }
        if item.destructive { attributes.insert(.destructive) }
        return UIAction(title: item.title, image: item.systemImage.flatMap(UIImage.init(systemName:)),
                        attributes: attributes) { [weak host, weak scene, id = item.id] _ in
          guard let host, let scene else { return }
          host.performContextAction(id, target: target.id, scene: scene)
        }
      })
    }
  }

  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                              highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
    targetedPreview(configuration)
  }

  func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                              dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
    targetedPreview(configuration)
  }

  private func targetedPreview(_ configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
    guard let host, host.window != nil, let active,
          configuration.identifier as? NSString == active.identifier else { return nil }
    let rect = active.bounds
    let view = host.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero)
      ?? UIView(frame: CGRect(origin: .zero, size: rect.size))
    let target = UIPreviewTarget(container: host, center: CGPoint(x: rect.midX, y: rect.midY))
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .clear
    return UITargetedPreview(view: view, parameters: parameters, target: target)
  }

  private static func makeTextPreview(_ text: String) -> UIViewController {
    let controller = UIViewController()
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .body)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 8
    label.text = text
    controller.view.backgroundColor = .secondarySystemBackground
    label.translatesAutoresizingMaskIntoConstraints = false
    controller.view.addSubview(label)
    let guide = controller.view.layoutMarginsGuide
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      label.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      label.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
    ])
    let width: CGFloat = 280
    let height = label.sizeThatFits(CGSize(width: width - 32, height: .greatestFiniteMagnitude)).height
    controller.preferredContentSize = CGSize(width: width, height: max(64, height + 32))
    return controller
  }
}

extension BlinkHostView {
  @discardableResult
  func performContextAction(_ id: String, target: UInt32, scene: Scene) -> Bool {
    guard self.scene === scene, scene.source.hasTarget(target, mask: .contextMenu),
          let item = scene.islands.contextMenu(target)?.item(id) else { return false }
    switch item.action {
    case .handler:
      scene.dispatch(ContextMenuEvent(target: target, item: id))
    case .copy(let text):
      UIPasteboard.general.string = text
    case .select(let text):
      guard let presenter = hostingController(), presenter.presentedViewController == nil else { return false }
      let reader = SelectableMessageController(text: text, title: item.title)
      presenter.present(UINavigationController(rootViewController: reader), animated: true)
    case .share(let item):
      guard let presenter = hostingController() else { return false }
      return BlinkShareSheet.present([item], from: presenter, sourceView: self)
    }
    return true
  }

  private func hostingController() -> UIViewController? {
    guard let window else { return nil }
    var responder: UIResponder? = self
    while let current = responder {
      if let controller = current as? UIViewController { return controller }
      responder = current.next
    }
    return window.rootViewController
  }
}

private final class SelectableMessageController: UIViewController {
  private let text: String

  init(text: String, title: String) {
    self.text = text
    super.init(nibName: nil, bundle: nil)
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("SelectableMessageController: only programmatic initialization") }

  override func loadView() {
    let textView = UITextView(usingTextLayoutManager: true)
    textView.backgroundColor = .systemBackground
    textView.font = .preferredFont(forTextStyle: .body)
    textView.adjustsFontForContentSizeCategory = true
    textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    textView.isEditable = false
    textView.isSelectable = true
    textView.text = text
    textView.accessibilityIdentifier = "blink-selection-text"
    view = textView
    let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
      self?.dismiss(animated: true)
    })
    done.accessibilityIdentifier = "blink-selection-done"
    navigationItem.rightBarButtonItem = done
  }
}
#endif
