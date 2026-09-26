/// Наблюдатель геометрии одного скролла (решение 5 плана 13): Scene после publish даёт ему геометрию его скролла.
@UIActor protocol ScrollWatcher: AnyObject {
  var watchedScroll: Int32 { get }
  func evaluate(_ g: ScrollGeometry, into hooks: SceneHooks)
}

/// Наблюдатель со стёртым типом значения.
@UIActor class AnyScrollObserver {
  /// Действие на смену значения; nil — не сменилось (или это первое значение — точка отсчёта).
  func evaluate(_ g: ScrollGeometry) -> (@UIActor () -> Void)? { nil }
}

/// `.onScrollGeometryChange` (решение 5 плана 13): of — выжимка из геометрии, action(old, new) — на её смену.
@UIActor final class ScrollObserver<T: Equatable>: AnyScrollObserver {
  var of: @UIActor (ScrollGeometry) -> T
  var action: @UIActor (T, T) -> Void
  var last: T?
  init(of: @escaping @UIActor (ScrollGeometry) -> T, action: @escaping @UIActor (T, T) -> Void) {
    self.of = of; self.action = action
  }
  override func evaluate(_ g: ScrollGeometry) -> (@UIActor () -> Void)? {
    let v = of(g)
    defer { last = v }
    guard let old = last, old != v else { return nil }
    let a = action
    return { a(old, v) }
  }
}

/// Наблюдатель в значении List/ScrollView: создаёт бокс или обновляет замыкания существующего (прошлое значение
/// переживает пересборку).
public struct _ScrollWatch {
  let update: @UIActor (AnyScrollObserver?) -> AnyScrollObserver
}

/// Бокс элемента скролла (List, ScrollView; решение 5 плана 13): наблюдатели геометрии и действие pull-to-refresh,
/// регистрация в SceneHooks; отписывается при удалении элемента.
@UIActor class ScrollBox: ElementBox, ScrollWatcher {
  var scroll: Int32 = RenderTree.none
  var observers: ContiguousArray<AnyScrollObserver> = []
  var refreshID: UInt32 = 0
  weak var hooks: SceneHooks?

  var watchedScroll: Int32 { scroll }

  func evaluate(_ g: ScrollGeometry, into hooks: SceneHooks) {
    var i = 0
    while i < observers.count {
      if let a = observers[i].evaluate(g) { hooks.enqueue(a) }
      i += 1
    }
  }

  /// Настройки скролла s из значения view: наблюдатели по позиции, refresh — в реестр по id скролла, флаг — в payload.
  func configure(_ r: inout Reconciler, scroll s: Int32, watches: [_ScrollWatch], refresh: (@UIActor () async -> Void)?) {
    scroll = s
    hooks = r.hooks
    if !watches.isEmpty || !observers.isEmpty {
      var next = ContiguousArray<AnyScrollObserver>()
      var k = 0
      while k < watches.count {
        next.append(watches[k].update(k < observers.count ? observers[k] : nil))
        k += 1
      }
      observers = next
      r.hooks?.watchers[ObjectIdentifier(self)] = observers.isEmpty ? nil : self
    }
    let id = r.tree.scroll(s).id
    if let refresh {
      r.hooks?.refreshers[id] = refresh
      refreshID = id
    } else if refreshID != 0 {
      r.hooks?.refreshers[refreshID] = nil
      refreshID = 0
    }
    r.tree.setScrollRefreshable(s, refresh != nil)
  }

  override func willFree() {
    hooks?.watchers[ObjectIdentifier(self)] = nil
    if refreshID != 0 { hooks?.refreshers[refreshID] = nil }
  }
}

/// Бокс ScrollView.
final class ScrollViewBox: ScrollBox {}

extension _ScrollWatch {
  static func make<T: Equatable>(_ of: @escaping @UIActor (ScrollGeometry) -> T,
                                 _ action: @escaping @UIActor (T, T) -> Void) -> _ScrollWatch {
    _ScrollWatch { old in
      if let o = old as? ScrollObserver<T> { o.of = of; o.action = action; return o }
      return ScrollObserver(of: of, action: action)
    }
  }
}
