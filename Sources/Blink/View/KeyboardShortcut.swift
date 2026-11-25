import Foundation

/// A key combination registered with the UIKit responder chain while its view is mounted and enabled.
public struct KeyboardShortcut: Hashable, Sendable {
  public enum Key: Hashable, Sendable {
    case character(Character)
    case escape, `return`, tab, delete
    case upArrow, downArrow, leftArrow, rightArrow
    case pageUp, pageDown, home, end
  }

  public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let command = Self(rawValue: 1 << 0)
    public static let shift = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let option = Self(rawValue: 1 << 3)
  }

  public let key: Key
  public let modifiers: Modifiers

  public init(_ key: Key, modifiers: Modifiers = .command) {
    self.key = key
    self.modifiers = modifiers
  }
}

struct KeyboardShortcutRegistration: Equatable, Sendable {
  let id: UUID
  let shortcut: KeyboardShortcut
  let title: String?
}

struct RegisteredKeyboardShortcut: Sendable {
  let registration: KeyboardShortcutRegistration
  let action: @UIActor () -> Void
}

private final class KeyboardShortcutBox: ElementBox {
  let registry: IslandRegistry?
  let id = UUID()

  init(_ registry: IslandRegistry?) { self.registry = registry }

  override func willFree() { registry?.setKeyboardShortcut(nil, for: id) }
}

private struct KeyboardShortcutModifier<Content: View>: PrimitiveView {
  let content: Content
  let shortcut: KeyboardShortcut
  let title: String?
  let action: @UIActor () -> Void

  static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let registry = r.islands
    let (element, _) = r.match(Self.self, node: nil) { KeyboardShortcutBox(registry) }
    let box = unsafeDowncast(r.store.boxes[Int(element)]!, to: KeyboardShortcutBox.self)
    let enabled = r.store.environments[Int(r.env)].isEnabled
    let registration = KeyboardShortcutRegistration(id: box.id, shortcut: view.shortcut, title: view.title)
    registry?.setKeyboardShortcut(enabled ? RegisteredKeyboardShortcut(registration: registration, action: view.action) : nil,
                                  for: box.id)
    r.children(of: element) { $0.child(view.content) }
    r.finish(element)
  }
}

extension View {
  /// Registers an action for a hardware key combination. A title makes the command discoverable in UIKit.
  /// Text input and focus retain their normal system priority.
  public func keyboardShortcut(_ shortcut: KeyboardShortcut, title: String? = nil,
                               action: @escaping @UIActor () -> Void) -> some View {
    KeyboardShortcutModifier(content: self, shortcut: shortcut, title: title, action: action)
  }
}

extension Button {
  /// Invokes this button's action from the keyboard. A text label supplies the title by default.
  public func keyboardShortcut(_ shortcut: KeyboardShortcut, title: String? = nil) -> some View {
    keyboardShortcut(shortcut, title: title ?? (label as? Text)?.string, action: action)
  }
}
