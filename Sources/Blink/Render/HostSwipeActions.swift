#if canImport(UIKit)
import UIKit

/// A reusable descriptor for native list-row actions. The row owner resolves the
/// current item in its handler and returns whether it accepted the action.
@MainActor public struct BlinkSwipeAction {
  public let title: String
  public let systemImage: String?
  public let style: UIContextualAction.Style
  public let color: UIColor?
  let handler: () -> Bool

  public init(_ title: String, systemImage: String? = nil, style: UIContextualAction.Style = .normal,
              color: UIColor? = nil, perform: @escaping () -> Bool) {
    self.title = title
    self.systemImage = systemImage
    self.style = style
    self.color = color
    handler = perform
  }

  public static func configuration(_ actions: [Self], allowsFullSwipe: Bool = false) -> UISwipeActionsConfiguration? {
    guard !actions.isEmpty else { return nil }
    let configuration = UISwipeActionsConfiguration(actions: actions.map { item in
      let action = UIContextualAction(style: item.style, title: item.title) { _, _, completion in
        completion(item.handler())
      }
      action.image = item.systemImage.flatMap(UIImage.init(systemName:))
      action.backgroundColor = item.color
      return action
    })
    configuration.performsFirstActionWithFullSwipe = allowsFullSwipe
    return configuration
  }
}
#endif
