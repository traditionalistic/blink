import Foundation
import Synchronization

/// Остров (спек §11, решение 7 плана 7) — аналог UIViewRepresentable без UIKit в ядре: значение, которое UIActor отдаёт
/// main, а main строит и обновляет по нему свой view. На iOS реализуется через UIViewRepresentable; тесты на Mac — своими
/// типами. Лист .island раскладывается по своему размеру (_sizeThatFits, решение 3 плана 16), без него — заполняет
/// constraints (размер — .frame()); Metal его не рисует: view лежит поверх.
public protocol _Island: PrimitiveView, Sendable {
  @MainActor func _makeView() -> AnyObject
  @MainActor func _updateView(_ view: AnyObject)
  /// Свой размер на предложение (предложенная листу ширина, ∞) (решение 3 плана 16); nil — лист заполняет constraints.
  @MainActor func _sizeThatFits(_ proposal: SIMD2<Float>, view: AnyObject) -> SIMD2<Float>?
  /// Teardown view перед тем, как host его снимет: остров удалён из дерева или host отцеплен (не culling — спрятанный
  /// view живёт) (план 25). static: значения острова в реестре к этому времени уже нет — host хранит тип создателя.
  @MainActor static func _dismantleView(_ view: AnyObject)
}

extension _Island {
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.island(view) }
  @MainActor public func _sizeThatFits(_ proposal: SIMD2<Float>, view: AnyObject) -> SIMD2<Float>? { nil }
  @MainActor public static func _dismantleView(_ view: AnyObject) {}
}

/// Острова сцены (решение 7 плана 7): UIActor пишет содержимое при реконсиляции, main читает при синхронизации зеркала.
/// `version` растёт на каждое изменение — Scene по нему решает, звать ли наблюдателя зеркала.
public final class IslandRegistry: Sendable {
  public struct Entry: Sendable {
    public let content: any _Island
    /// Версия реестра на момент записи: main зовёт _updateView, когда его view видел меньшую.
    public let version: UInt64
  }

  private struct State {
    var entries: [UInt32: Entry] = [:]
    var submitActivations: [UInt32: SubmitActivation] = [:]
    var menus: [UInt32: ContextMenuContent] = [:]
    var keyboardShortcuts: [RegisteredKeyboardShortcut] = []
    var nextID: UInt32 = 0
    var version: UInt64 = 0
  }

  private let state = Mutex(State())
  private let hasSubmitActivations = Atomic(false)
  private let hasMenus = Atomic(false)
  private let shortcutsVersion = Atomic<UInt64>(0)

  public init() {}

  /// Что main должен знать об острове id; nil — остров удалён.
  public func entry(_ id: UInt32) -> Entry? { state.withLock { $0.entries[id] } }

  public var version: UInt64 { state.withLock { $0.version } }

  var hasContextMenus: Bool { hasMenus.load(ordering: .acquiring) }

  func setContextMenu(_ menu: ContextMenuContent?, for gesture: UInt32) {
    state.withLock { s in
      let wasEmpty = s.menus.isEmpty
      s.menus[gesture] = menu
      if wasEmpty != s.menus.isEmpty {
        s.version &+= 1
        hasMenus.store(!s.menus.isEmpty, ordering: .releasing)
      }
    }
  }

  func contextMenu(_ gesture: UInt32) -> ContextMenuContent? { state.withLock { $0.menus[gesture] } }

  var keyboardShortcutVersion: UInt64 { shortcutsVersion.load(ordering: .acquiring) }

  var keyboardShortcutRegistrations: [KeyboardShortcutRegistration] {
    state.withLock { $0.keyboardShortcuts.map(\.registration) }
  }

  func keyboardShortcut(_ registration: KeyboardShortcutRegistration) -> RegisteredKeyboardShortcut? {
    state.withLock { $0.keyboardShortcuts.first { $0.registration == registration } }
  }

  func setKeyboardShortcut(_ shortcut: RegisteredKeyboardShortcut?, for id: UUID) {
    let replaced = state.withLock { s -> RegisteredKeyboardShortcut? in
      var old: RegisteredKeyboardShortcut?
      if let index = s.keyboardShortcuts.firstIndex(where: { $0.registration.id == id }) {
        old = s.keyboardShortcuts[index]
        if let shortcut { s.keyboardShortcuts[index] = shortcut } else { s.keyboardShortcuts.remove(at: index) }
      } else if let shortcut {
        s.keyboardShortcuts.append(shortcut)
      }
      if old?.registration != shortcut?.registration {
        s.version &+= 1
        shortcutsVersion.wrappingAdd(1, ordering: .releasing)
      }
      return old
    }
    withExtendedLifetime(replaced) {}
  }

  func setSubmitActivation(_ activation: SubmitActivation?, for gesture: UInt32) {
    state.withLock { s in
      s.submitActivations[gesture] = activation
      hasSubmitActivations.store(!s.submitActivations.isEmpty, ordering: .releasing)
    }
  }

  func submitActivation(_ gesture: UInt32) -> SubmitActivation? {
    guard hasSubmitActivations.load(ordering: .acquiring) else { return nil }
    return state.withLock { $0.submitActivations[gesture] }
  }

  func focusTarget(_ id: UInt64) -> (island: UInt32?, ambiguous: Bool) {
    state.withLock { s in
      var first: UInt32?
      var ambiguous = false
      for (island, entry) in s.entries {
        guard let field = entry.content as? TextFieldContent,
              field.focus.contains(where: { $0.target.id == id }) else { continue }
        if let previous = first {
          first = min(previous, island)
          ambiguous = true
        } else {
          first = island
        }
      }
      return (first, ambiguous)
    }
  }

  /// Новый остров → его id. 0 и UInt32.max пропускаются: 0 — «нет», а max в payload ноды совпал бы с RenderTree.none.
  func add(_ content: any _Island) -> UInt32 {
    state.withLock { s in
      repeat { s.nextID &+= 1 } while s.nextID == 0 || s.nextID == .max
      s.version &+= 1
      s.entries[s.nextID] = Entry(content: content, version: s.version)
      return s.nextID
    }
  }

  /// Острова id уже нет — ничего: правка поля, чей setter синхронно убрал поле (план 25), не воскрешает запись — main
  /// иначе держал бы мёртвый view спрятанным, без teardown.
  func update(_ id: UInt32, _ content: any _Island) {
    state.withLock { s in
      guard let i = s.entries.index(forKey: id) else { return }
      s.version &+= 1
      s.entries.values[i] = Entry(content: content, version: s.version)
    }
  }

  func remove(_ id: UInt32) {
    state.withLock { s in
      guard s.entries.removeValue(forKey: id) != nil else { return }
      s.version &+= 1
    }
  }
}

/// Бокс элемента-острова: id в реестре; освобождение элемента убирает остров (main снимет view). Не final: владелец
/// поля ввода (TextFieldBox, план 25) — тот же остров со своим состоянием.
class IslandBox: ElementBox {
  let registry: IslandRegistry
  var id: UInt32 = 0
  init(_ registry: IslandRegistry) { self.registry = registry }
  override func willFree() { registry.remove(id) }
}

extension Reconciler {
  /// Лист .island (решение 7 плана 7): создание элемента выдаёт id, каждая реконсиляция кладёт новое содержимое — main
  /// позовёт _updateView.
  mutating func island<V: _Island>(_ view: V) {
    guard let islands else { preconditionFailure("\(V.self): остров вне Scene — у Reconciler нет IslandRegistry") }
    let (e, created) = match(V.self, node: .island) { IslandBox(islands) }
    islandLeaf(e, unsafeDowncast(store.boxes[Int(e)]!, to: IslandBox.self), view, created: created)
  }

  /// Содержимое острова элемента e — в реестр (создание выдаёт id), id — в ноду, нода — на место.
  mutating func islandLeaf(_ e: Int32, _ box: IslandBox, _ content: any _Island, created: Bool) {
    if created { box.id = box.registry.add(content) } else { box.registry.update(box.id, content) }
    let n = store.elements[Int(e)].node
    tree.setIsland(n, id: box.id)
    place(n)
    finish(e)
  }
}
