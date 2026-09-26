/// Программная прокрутка (решение 4 плана 13) — как ScrollViewReader/ScrollPosition у SwiftUI, но объектом: держать в
/// @State, отдать List/ScrollView через `.scrollController(_:)`, звать из обработчиков. Помнит id скролла (не ноду:
/// слоты нод переиспользуются) — скролла больше нет, вызовы ничего не делают.
@UIActor public final class ScrollController {
  private weak var scene: Scene?
  private var scrollID: UInt32 = 0
  /// Бокс List, к которому привязан (у ScrollView — nil): та же привязка не пересоздаётся на каждой пересборке окна.
  private weak var owner: AnyObject?
  private var row: ((AnyHashable) -> Int?)?

  public nonisolated init() {}

  /// Уже привязан к этому скроллу этого бокса живой сцены — bind не нужен (без замыкания на сдвиге окна List).
  func isBound(to owner: AnyObject?, scrollID: UInt32) -> Bool {
    self.owner === owner && self.scrollID == scrollID && scene != nil
  }

  func bind(scene: Scene?, scrollID: UInt32, owner: AnyObject?, row: ((AnyHashable) -> Int?)?) {
    self.scene = scene
    self.scrollID = scrollID
    self.owner = owner
    self.row = row
  }

  /// Прокрутить List к строке с id. anchor — где встанет строка: .top — верх строки у верха, .bottom — низ у низа,
  /// .center — посередине. Без анимации строка встаёт сразу и держится, пока досчитываются высоты вокруг; с анимацией —
  /// UIScrollView едет к ней, по окончании — доводка по замерам. У ScrollView (строк нет) — ничего.
  public func scrollTo<ID: Hashable>(id: ID, anchor: UnitPoint = .top, animated: Bool = true) {
    guard let scene, let s = scene.tree.scrollNode(id: scrollID) else { return }
    let c = scene.tree.nodes[Int(s)].firstChild
    guard c != RenderTree.none, scene.tree.nodes[Int(c)].kind == .list, let r = row?(AnyHashable(id)) else { return }
    scene.scrollList(c, toRow: r, anchorY: anchor.y, animated: animated)
  }

  /// К краю: .top/.bottom — вертикальный скролл, .leading/.trailing — горизонтальный ScrollView.
  public func scrollTo(edge: Edge, animated: Bool = true) {
    guard let scene, let s = scene.tree.scrollNode(id: scrollID) else { return }
    scene.scrollEdge(s, edge, animated: animated)
  }
}

extension Scene {
  /// Прокрутка List к строке (решение 4 плана 13): без анимации — якорь на строку (доводка settleList'ом ближайшего
  /// commit'а и удержание, пока досчитываются высоты); с анимацией — запрос main'у и строка «в ожидании» до конца.
  func scrollList(_ list: Int32, toRow row: Int, anchorY: Float, animated: Bool) {
    guard row >= 0, row < tree.list(list).heights.count else { return }
    if animated {
      let s = tree.nodes[Int(list)].parent
      let y = tree.listTarget(list, row: row, anchorY: anchorY)
      tree.requestScroll(s, to: SIMD2(tree.scroll(s).offset.x, y - tree.list(list).lead))
      tree.setListPending(list, row: Int32(row), anchorY: anchorY)
    } else {
      tree.setListAnchor(list, row: row, anchorY: anchorY)
      tree.setListPending(list, row: -1, anchorY: 0)   // мгновенная прокрутка отменяет доводку прежней анимированной
    }
    setNeedsCommit()
  }

  /// К краю скролла s: у List — первая/последняя строка; у ScrollView — начало/конец контента.
  func scrollEdge(_ s: Int32, _ edge: Edge, animated: Bool) {
    let c = tree.nodes[Int(s)].firstChild
    if c != RenderTree.none, tree.nodes[Int(c)].kind == .list {
      let n = tree.list(c).heights.count
      guard n > 0 else { return }
      switch edge {
      case .bottom, .trailing: scrollList(c, toRow: n - 1, anchorY: 1, animated: animated)
      case .top, .leading: scrollList(c, toRow: 0, anchorY: 0, animated: animated)
      }
      return
    }
    let sp = tree.scroll(s)
    let size = tree.frames[Int(s)].size
    var t = sp.offset
    switch edge {
    case .top: t.y = 0
    case .bottom: t.y = max(0, Double(sp.contentSize.y - size.y))
    case .leading: t.x = 0
    case .trailing: t.x = max(0, Double(sp.contentSize.x - size.x))
    }
    if animated { tree.requestScroll(s, to: t) } else { tree.shiftScroll(s, to: t) }
    setNeedsCommit()
  }

  /// Main: анимированная прокрутка по запросу кончилась (решение 4 плана 13).
  public nonisolated func scrollAnimationEnded(_ id: UInt32) {
    Task { @UIActor [self] in finishScrollAnimation(id) }
  }

  /// Доводка без анимации к строке, к которой ехали: высоты по дороге могли уточниться.
  func finishScrollAnimation(_ id: UInt32) {
    guard let s = tree.scrollNode(id: id) else { return }
    let c = tree.nodes[Int(s)].firstChild
    guard c != RenderTree.none, tree.nodes[Int(c)].kind == .list else { return }
    let l = tree.list(c)
    guard l.pendingRow >= 0, Int(l.pendingRow) < l.heights.count else { return }
    tree.setListAnchor(c, row: Int(l.pendingRow), anchorY: l.pendingAnchor)
    tree.setListPending(c, row: -1, anchorY: 0)
    setNeedsCommit()
  }
}
