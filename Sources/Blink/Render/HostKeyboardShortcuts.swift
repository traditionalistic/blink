#if canImport(UIKit)
import UIKit

struct NativeKeyboardShortcut {
  let registration: KeyboardShortcutRegistration
  let command: UIKeyCommand
}

extension BlinkHostView {
  func syncKeyboardShortcuts() {
    let registry = acceptsKeyboardShortcuts ? scene?.islands : nil
    let version = registry?.keyboardShortcutVersion
    let controller = version.map { $0 > 0 } == true ? next as? BlinkScreenController : nil
    guard version != keyboardShortcutVersion || controller !== keyboardShortcutController else { return }

    for previous in nativeKeyboardShortcuts { keyboardShortcutController?.removeKeyCommand(previous.command) }
    keyboardShortcutVersion = version
    keyboardShortcutController = controller
    nativeKeyboardShortcuts.removeAll(keepingCapacity: true)

    var keys: Set<NativeKey> = []
    for registration in registry?.keyboardShortcutRegistrations ?? [] {
      let key = NativeKey(input: registration.shortcut.key.keyCommandInput, flags: registration.shortcut.modifiers.keyCommandFlags)
      guard keys.insert(key).inserted else { continue }
      let command = UIKeyCommand(title: registration.title ?? "", action: #selector(handleKeyboardShortcut(_:)),
                                 input: key.input, modifierFlags: key.flags, propertyList: registration.id.uuidString,
                                 discoverabilityTitle: registration.title)
      nativeKeyboardShortcuts.append(NativeKeyboardShortcut(registration: registration, command: command))
      controller?.addKeyCommand(command)
    }
  }

  @objc func handleKeyboardShortcut(_ command: UIKeyCommand) {
    guard acceptsKeyboardShortcuts, let scene, let id = command.propertyList as? String,
          let shortcut = nativeKeyboardShortcuts.first(where: { $0.command.propertyList as? String == id }),
          shortcut.command.input == command.input, shortcut.command.modifierFlags == command.modifierFlags else { return }
    scene.dispatch(shortcut.registration)
  }
}

private struct NativeKey: Hashable {
  let input: String
  let flags: UIKeyModifierFlags

  func hash(into hasher: inout Hasher) {
    hasher.combine(input)
    hasher.combine(flags.rawValue)
  }
}

private extension KeyboardShortcut.Key {
  var keyCommandInput: String {
    switch self {
    case .character(let character): String(character)
    case .escape: UIKeyCommand.inputEscape
    case .return: "\r"
    case .tab: "\t"
    case .delete: UIKeyCommand.inputDelete
    case .upArrow: UIKeyCommand.inputUpArrow
    case .downArrow: UIKeyCommand.inputDownArrow
    case .leftArrow: UIKeyCommand.inputLeftArrow
    case .rightArrow: UIKeyCommand.inputRightArrow
    case .pageUp: UIKeyCommand.inputPageUp
    case .pageDown: UIKeyCommand.inputPageDown
    case .home: UIKeyCommand.inputHome
    case .end: UIKeyCommand.inputEnd
    }
  }
}

private extension KeyboardShortcut.Modifiers {
  var keyCommandFlags: UIKeyModifierFlags {
    var flags: UIKeyModifierFlags = []
    if contains(.command) { flags.insert(.command) }
    if contains(.shift) { flags.insert(.shift) }
    if contains(.control) { flags.insert(.control) }
    if contains(.option) { flags.insert(.alternate) }
    return flags
  }
}
#endif
