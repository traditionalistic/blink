/// Программная прокрутка (решение 4 плана 13) — как ScrollViewReader/ScrollPosition у SwiftUI, но объектом: держать в
/// @State, отдать List/ScrollView через `.scrollController(_:)`, звать из обработчиков. Помнит id скролла (не ноду:
/// слоты нод переиспользуются) — скролла больше нет, вызовы ничего не делают.
@UIActor public final class ScrollController {
  private weak var scene: Scene?
  private var scrollID: UInt32 = 0
  /// Бокс List, к которому привязан (у ScrollView — nil): та же привязка не пересоздаётся на каждой пересборке окна.
  private weak var owner: AnyObject?
  /// Строка List по id: зовётся только на UIActor (аудит конкурентности финальной волны плана 13).
  private var row: (@UIActor (AnyHashable) -> Int?)?

  public nonisolated init() {}

  /// Уже привязан к этому скроллу этого бокса живой сцены — bind не нужен (без замыкания на сдвиге окна List).
  func isBound(to owner: AnyObject?, scrollID: UInt32) -> Bool {
    self.owner === owner && self.scrollID == scrollID && scene != nil
  }

  func bind(scene: Scene?, scrollID: UInt32, owner: AnyObject?, row: (@UIActor (AnyHashable) -> Int?)?) {
    self.scene = scene
    self.scrollID = scrollID
    self.owner = owner
    self.row = row
  }

  /// Прокрутить List к строке с id. anchor — где встанет строка: .top — верх строки у верха, .bottom — низ у низа,
  /// .center — посередине. Без анимации строка встаёт сразу и держится, пока досчитываются высоты вокруг; с анимацией —
  /// UIScrollView едет к ней, по окончании — доводка по замерам. У ScrollView (строк нет) — ничего.
  /// Строки с id ещё нет (дописана тем же обработчиком, реконсиляция впереди) — ещё одна попытка после ближайшего commit'а.
  /// По умолчанию без анимации, как `ScrollViewReader.scrollTo` и `ScrollPosition` у SwiftUI (решение M3 финальной волны
  /// плана 13): анимацию просят явно.
  public func scrollTo<ID: Hashable>(id: ID, anchor: UnitPoint = .top, animated: Bool = false) {
    scrollTo(id: id, anchor: anchor, animated: animated, retried: false)
  }

  func scrollTo<ID: Hashable>(id: ID, anchor: UnitPoint, animated: Bool, retried: Bool) {
    guard let scene else { return }
    precondition(!scene.committing, "scrollTo во время реконсиляции: дерево выменяно в Reconciler")
    guard let s = scene.tree.scrollNode(id: scrollID) else { return }
    let c = scene.tree.nodes[Int(s)].firstChild
    guard c != RenderTree.none, scene.tree.nodes[Int(c)].kind == .list, let row else { return }
    guard let r = row(AnyHashable(id)) else {
      guard !retried else { return }
      scene.hooks.enqueue { self.scrollTo(id: id, anchor: anchor, animated: animated, retried: true) }
      scene.setNeedsCommit()
      return
    }
    scene.scrollList(c, toRow: r, anchorY: anchor.y, animated: animated)
  }

  /// К краю: .top/.bottom — вертикальный скролл, .leading/.trailing — горизонтальный ScrollView. По умолчанию без
  /// анимации (решение M3 финальной волны плана 13). Без анимации у List край берётся после ближайшего commit'а (решение
  /// M4 финальной волны плана 13), как повтор scrollTo(id:): строка, дописанная тем же обработчиком, уже в списке и
  /// встаёт у края. У ScrollView и с анимацией — сразу (край анимированной прокрутки List и так решается на её конце).
  public func scrollTo(edge: Edge, animated: Bool = false) {
    guard let scene else { return }
    precondition(!scene.committing, "scrollTo во время реконсиляции: дерево выменяно в Reconciler")
    guard let s = scene.tree.scrollNode(id: scrollID) else { return }
    let c = scene.tree.nodes[Int(s)].firstChild
    guard animated || c == RenderTree.none || scene.tree.nodes[Int(c)].kind != .list else {
      let id = scrollID
      scene.hooks.enqueue { [weak scene] in
        guard let scene, let s = scene.tree.scrollNode(id: id) else { return }
        scene.scrollEdge(s, edge, animated: false)
      }
      scene.setNeedsCommit()
      return
    }
    scene.scrollEdge(s, edge, animated: animated)
  }
}

extension Scene {
  /// Прокрутка List к строке (решение 4 плана 13): без анимации — якорь на строку (доводка settleList'ом ближайшего
  /// commit'а и удержание, пока досчитываются высоты); с анимацией — запрос main'у и строка «в ожидании» до конца.
  /// edge ≠ 0 — прокрутка к краю: доводка возьмёт край по числу строк на её момент.
  func scrollList(_ list: Int32, toRow row: Int, anchorY: Float, animated: Bool, edge: Int8 = 0) {
    precondition(!committing, "прокрутка во время реконсиляции: дерево выменяно в Reconciler")
    syncScrolls()
    guard row >= 0, row < tree.list(list).heights.count else { return }
    let s = tree.nodes[Int(list)].parent
    if animated {
      let y = tree.listTarget(list, row: row, anchorY: anchorY)
      tree.requestScroll(s, to: SIMD2(tree.scroll(s).offset.x, y - tree.list(list).lead))
      tree.setListPending(list, row: Int32(row), anchorY: anchorY, edge: edge)
    } else {
      tree.setListAnchor(list, row: row, anchorY: anchorY)
      tree.setListPending(list, row: -1, anchorY: 0)   // мгновенная прокрутка отменяет доводку прежней анимированной
      tree.markScrollJump(s)                           // решение I2 финальной волны плана 13: main остановит инерцию
    }
    setNeedsCommit()
  }

  /// К краю скролла s: у List — первая/последняя строка; у ScrollView — начало/конец контента (в RTL начало
  /// горизонтального — справа), по вертикали — с отступами контента (решение 4 плана 14): край не уходит под бар.
  func scrollEdge(_ s: Int32, _ edge: Edge, animated: Bool) {
    precondition(!committing, "прокрутка во время реконсиляции: дерево выменяно в Reconciler")
    syncScrolls()
    let c = tree.nodes[Int(s)].firstChild
    if c != RenderTree.none, tree.nodes[Int(c)].kind == .list {
      let n = tree.list(c).heights.count
      guard n > 0 else { return }
      switch edge {
      case .bottom, .trailing: scrollList(c, toRow: n - 1, anchorY: 1, animated: animated, edge: 1)
      case .top, .leading: scrollList(c, toRow: 0, anchorY: 0, animated: animated, edge: -1)
      }
      return
    }
    let sp = tree.scroll(s)
    let size = tree.frames[Int(s)].size
    let end = max(0, Double(sp.contentSize.x - size.x))
    let rtl = tree.nodes[Int(s)].flags.contains(.rightToLeft)
    var t = sp.offset
    switch edge {
    case .top: t.y = -Double(sp.margins.x)
    case .bottom: t.y = max(-Double(sp.margins.x), Double(sp.contentSize.y - size.y + sp.margins.y))
    case .leading: t.x = rtl ? end : 0
    case .trailing: t.x = rtl ? 0 : end
    }
    if animated { tree.requestScroll(s, to: t) } else { tree.shiftScroll(s, to: t) }
    setNeedsCommit()
  }

  /// Main: анимированная прокрутка по запросу кончилась (решение 4 плана 13).
  public nonisolated func scrollAnimationEnded(_ id: UInt32) {
    Task { @UIActor [self] in finishScrollAnimation(id) }
  }

  /// Доводка без анимации к строке, к которой ехали: высоты по дороге могли уточниться. К краю — край по нынешнему числу
  /// строк (дописанные по дороге — тоже).
  func finishScrollAnimation(_ id: UInt32) {
    precondition(!committing, "доводка во время реконсиляции: дерево выменяно в Reconciler")
    syncScrolls()
    guard let s = tree.scrollNode(id: id) else { return }
    let c = tree.nodes[Int(s)].firstChild
    guard c != RenderTree.none, tree.nodes[Int(c)].kind == .list else { return }
    let l = tree.list(c), n = l.heights.count
    guard l.pendingRow >= 0 else { return }
    tree.setListPending(c, row: -1, anchorY: 0)
    if l.pendingEdge != 0 {
      guard n > 0 else { return }
      tree.setListAnchor(c, row: l.pendingEdge > 0 ? n - 1 : 0, anchorY: l.pendingEdge > 0 ? 1 : 0)
    } else {
      guard Int(l.pendingRow) < n else { return }
      tree.setListAnchor(c, row: Int(l.pendingRow), anchorY: l.pendingAnchor)
    }
    setNeedsCommit()
  }

  /// Main: палец взял скролл с id (решение Task 4 финальной волны плана 13) — строка «в ожидании» нашей анимированной
  /// прокрутки снимается: доводки к ней не будет, UIActor её не перезапросит, и свежее зеркало (запрос в snapshot'е) к
  /// ней не прыгнет.
  nonisolated func scrollDragBegan(_ id: UInt32) {
    Task { @UIActor [self] in
      guard let s = tree.scrollNode(id: id) else { return }
      let c = tree.nodes[Int(s)].firstChild
      guard c != RenderTree.none, tree.nodes[Int(c)].kind == .list, tree.list(c).pendingRow >= 0 else { return }
      tree.setListPending(c, row: -1, anchorY: 0)
    }
  }
}
