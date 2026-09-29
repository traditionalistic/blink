/// Наблюдатель геометрии одного скролла (решение 5 плана 13): Scene после publish даёт ему геометрию его скролла.
@UIActor protocol ScrollWatcher: AnyObject {
  var watchedScroll: Int32 { get }
  func evaluate(_ g: ScrollGeometry, into hooks: SceneHooks)
}

/// Наблюдатель, ждущий разбора очереди SceneHooks (решение 7 плана 14): база и у скроллов, и у геометрии view —
/// разбор зовёт fire() на всех, кто попал в pendingObservers, не различая их подкласс.
@UIActor class PendingObserver {
  /// Действие на запомненную смену.
  func fire() {}
}

/// Наблюдатель со стёртым типом значения.
@UIActor class AnyScrollObserver: PendingObserver {
  /// true — значение сменилось (первое — точка отсчёта, не смена): SceneHooks позовёт fire() при разборе очереди.
  func evaluate(_ g: ScrollGeometry) -> Bool { false }
  /// Действие на запомненную смену.
  override func fire() {}
}

/// `.onScrollGeometryChange` (решение 5 плана 13): of — выжимка из геометрии, action(old, new) — на её смену.
@UIActor final class ScrollObserver<T: Equatable>: AnyScrollObserver {
  var of: @UIActor (ScrollGeometry) -> T
  var action: @UIActor (T, T) -> Void
  var last: T?
  /// Смена, ждущая разбора очереди: (old, new).
  private var change: (T, T)?
  init(of: @escaping @UIActor (ScrollGeometry) -> T, action: @escaping @UIActor (T, T) -> Void) {
    self.of = of; self.action = action
  }
  override func evaluate(_ g: ScrollGeometry) -> Bool {
    let v = of(g)
    defer { last = v }
    guard let old = last, old != v else { return false }
    change = (old, v)
    return true
  }
  override func fire() {
    guard let (old, new) = change else { return }
    change = nil
    action(old, new)
  }
}

/// Наблюдатель в значении List/ScrollView: создаёт бокс или обновляет замыкания существующего (прошлое значение
/// переживает пересборку). ponytail: наблюдатели сопоставляются по позиции — `.onScrollGeometryChange` под условием
/// или переставленные между пересборками берут чужую точку отсчёта (другой тип значения — новую, без действия);
/// апгрейд — ключ наблюдателя (тип значения и место вызова), если такие цепочки понадобятся.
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
  /// Доводка в реестре сцены (решение 2 плана 19) и id её скролла; nil — записи нет.
  private var target: (any ScrollTargetBehavior)?
  private var targetID: UInt32 = 0
  private weak var scene: Scene?

  var watchedScroll: Int32 { scroll }

  func evaluate(_ g: ScrollGeometry, into hooks: SceneHooks) {
    var i = 0
    while i < observers.count {
      if observers[i].evaluate(g) { hooks.pendingObservers.append(observers[i]) }
      i += 1
    }
  }

  /// Настройки скролла s из значения view: наблюдатели по позиции, refresh — в реестр по id скролла, флаги — в payload
  /// (решение 5 плана 16: пейджинг, индикаторы, выключение). Число наблюдателей прежнее — обновляются на месте, без
  /// нового массива (пересборка окна List на каждом сдвиге). Доводка (решение 2 плана 19): `.paging` — флаг зеркала,
  /// прочая — в реестр сцены, только когда сменилась.
  func configure(_ r: inout Reconciler, scroll s: Int32, watches: [_ScrollWatch], refresh: (@UIActor () async -> Void)?,
                 behavior: (any ScrollTargetBehavior)? = nil, indicators: ScrollIndicatorVisibility = .automatic,
                 disabled: Bool = false, bounce: ScrollBounceBehavior = .automatic, handoff: Edge.Set = []) {
    scroll = s
    hooks = r.hooks
    if watches.count == observers.count {
      var k = 0
      while k < watches.count { observers[k] = watches[k].update(observers[k]); k += 1 }
    } else {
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
    let paging = behavior is PagingScrollTargetBehavior
    r.tree.setScrollPaging(s, paging)
    let target = paging ? nil : behavior
    if !ScrollTargetEntry.same(target, self.target), let scene = r.owner as? Scene {
      self.target = target
      targetID = target == nil ? 0 : id
      self.scene = scene
      scene.setScrollTarget(id, target)
    }
    r.tree.setScrollIndicators(s, indicators)
    r.tree.setScrollDisabled(s, disabled)
    r.tree.setScrollEdges(s, bounce: bounce, handoff: handoff)
  }

  override func willFree() {
    hooks?.watchers[ObjectIdentifier(self)] = nil
    if targetID != 0 { scene?.setScrollTarget(targetID, nil) }
    guard refreshID != 0 else { return }
    hooks?.refreshers[refreshID] = nil
    hooks?.refreshTasks.removeValue(forKey: refreshID)?.cancel()   // идущий refresh удалённого скролла — отменён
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
