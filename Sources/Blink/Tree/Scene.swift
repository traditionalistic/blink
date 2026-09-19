import Synchronization

/// Владелец дерева на UIActor. commit() — кадр UI-стадий: layout грязного → snapshot → publish в SnapshotSource.
/// Ничего не изменилось → commit() ничего не делает, и render thread не рисует (generation тот же).
@UIActor public final class Scene {
  public var tree: RenderTree
  public let root: Int32
  public var viewport: SIMD2<Float> {
    didSet { if viewport != oldValue { tree.markNeedsLayout(root) } }
  }
  public nonisolated let source: SnapshotSource

  // ponytail: два snapshot'а по очереди — Mutex в source всегда держит другой, запись идёт в уникальный буфер
  // без COW. Если render thread ещё держит свою копию (nextFrame дольше кадра UIActor), будет одна COW-копия, не гонка.
  private var front = FrameSnapshot()
  private var back = FrameSnapshot()
  private var generation: UInt64 = 0
  private var publishedPaint: UInt64 = .max   // paintGeneration дерева на момент последнего commit
  private nonisolated let statsLock = Mutex(FrameStats())

  /// Снимок статистики (про COW при чтении см. FrameLoop.stats).
  public nonisolated var stats: FrameStats { statsLock.withLock { $0 } }

  public nonisolated init(viewport: SIMD2<Float>, clearColor: RGBA = .black, root kind: NodeKind = .zstack) {
    source = SnapshotSource(clearColor: clearColor)
    self.viewport = viewport
    var t = RenderTree()
    let r = t.makeNode(kind)
    tree = t
    root = r
  }

  /// true, если snapshot пересобран и опубликован.
  /// Обязана остаться синхронной: точка приостановки между сборкой snapshot'а в `back` и `swap` ломает
  /// ping-pong — два commit'а «в полёте» писали бы в один и тот же буфер.
  /// Любая мутация уже, возможно, опубликованного snapshot'а идёт только через mutating-метод самого
  /// FrameSnapshot, который делает COW-проверку; сырых записей в буферы `back` быть не должно.
  @discardableResult
  public func commit() -> Bool {
    let dirty = tree.isDirty(root)
    guard dirty || tree.paintGeneration != publishedPaint else { return false }
    if dirty {
      measure(.layout) { tree.layout(root: root, constraints: .tight(viewport)) }
    }
    measure(.snapshot) {
      SnapshotBuilder.build(tree, root: root, viewport: viewport, into: &back)
      generation &+= 1
      back.generation = generation
    }
    publishedPaint = tree.paintGeneration
    source.publish(back)
    // ponytail: окно, в котором render thread внутри nextFrame ещё держит буфер, куда UI сейчас начнёт писать, —
    // одна COW-копия за кадр. Лечится третьим буфером или publish(inout), возвращающим предыдущий snapshot.
    swap(&front, &back)
    return true
  }

  private func measure(_ stage: FrameStats.Stage, _ body: () -> Void) {
    let t0 = ContinuousClock.now
    Signposts.interval(stage, body)
    let d = (ContinuousClock.now - t0).components
    statsLock.withLock { $0.record(stage, seconds: Double(d.seconds) + Double(d.attoseconds) / 1e18) }
  }
}
