import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Opens a URL using the current view's routing policy.
public struct OpenURLAction: Equatable, Sendable {
  public struct Result: Equatable, Sendable {
    enum Routing: Equatable, Sendable {
      case handled, discarded, system(URL?)
    }

    let routing: Routing

    public static let handled = Self(routing: .handled)
    public static let discarded = Self(routing: .discarded)
    public static let systemAction = Self(routing: .system(nil))

    /// Opens a replacement URL using the platform's default handler.
    public static func systemAction(_ url: URL) -> Self { Self(routing: .system(url)) }
  }

  private final class Handler: Sendable {
    let action: @UIActor (URL) -> Result
    init(_ action: @escaping @UIActor (URL) -> Result) { self.action = action }
  }

  private let handler: Handler?

  /// Uses the platform's default URL handler.
  public init() { handler = nil }

  public init(handler: @escaping @UIActor (URL) -> Result) { self.handler = Handler(handler) }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.handler === rhs.handler }

  /// Reports whether the action handled the URL or the system accepted the request.
  @UIActor public func callAsFunction(_ url: URL, completion: (@UIActor (Bool) -> Void)? = nil) {
    switch handler?.action(url).routing ?? .system(nil) {
    case .handled: completion?(true)
    case .discarded: completion?(false)
    case .system(let replacement):
      let destination = replacement ?? url
      guard destination.scheme != nil else { completion?(false); return }
      Task { @MainActor in
        #if canImport(UIKit)
        let accepted = await UIApplication.shared.open(destination)
        #elseif canImport(AppKit)
        let accepted = NSWorkspace.shared.open(destination)
        #else
        let accepted = false
        #endif
        await completion?(accepted)
      }
    }
  }
}

private enum OpenURLKey: EnvironmentKey { static let defaultValue: OpenURLAction? = nil }

extension EnvironmentValues {
  /// Setting this action also enables URL activation for inline links in `Text`.
  public var openURL: OpenURLAction {
    get { inlineOpenURL ?? OpenURLAction() }
    set {
      self[OpenURLKey.self] = newValue
      textLinkRoute = LinkTapRoute()
    }
  }

  var inlineOpenURL: OpenURLAction? { self[OpenURLKey.self] }
}

/// An accessible control that opens a destination through the surrounding `openURL` action.
public struct Link<Label: View>: View {
  private let destination: URL
  private let label: Label
  @Environment(\.openURL) private var openURL
  @Environment(\.isEnabled) private var isEnabled

  public init(destination: URL, @ViewBuilder label: () -> Label) {
    self.destination = destination
    self.label = label()
  }

  public var body: some View {
    _GestureModifier(mask: .tap, isLink: true, on: .init(tap: { if isEnabled { openURL(destination) } }), content: label)
      .accessibilityAddTraits(isEnabled ? .link : [.link, .notEnabled])
  }
}

extension Link where Label == Text {
  public init(_ title: String, destination: URL) {
    self.init(destination: destination) { Text(title) }
  }
}
