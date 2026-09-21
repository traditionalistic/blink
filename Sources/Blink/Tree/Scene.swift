import Synchronization

/// Владелец дерева на UIActor. commit() — кадр UI-стадий: build dirty-элементов → layout грязного → snapshot →
/// publish в SnapshotSource. Ничего не изменилось → commit() ничего не делает, и render thread не рисует.
@UIActor public final class Scene: Invalidating {
  public var tree: RenderTree
  public let root: Int32
  public var viewport: SIMD2<Float> {
    didSet { if viewport != oldValue { tree.markNeedsLayout(root) } }
  }
  public nonisolated let source: SnapshotSource

  /// Element-дерево декларативного слоя (пусто до setContent). Императивный доступ к tree остаётся.
  public var elements = ElementStore()
  public internal(set) var rootElement: Int32 = ElementStore.none
  /// Внутри прохода реконсиляции: elements/tree выменяны в Reconciler, трогать их нельзя.
  private var committing = false
  /// Commit уже запланирован на следующий ход актора — следующие мутации в него и попадут.
  private var scheduled = false
  /// Элементы, которым нужен rebuild, но invalidate пришёл во время body (pending применяется после прохода).
  private var pending: ContiguousArray<Int32> = []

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

  /// Корневая view. Тот же тип → обновление значения (rebuild), другой → замена. Планирует commit.
  public func setContent<V: View>(_ v: V) {
    withReconciler { $0.setRoot(v, under: root) }
    schedule()
  }

  /// От StateBox: элемент пересобрать на следующем commit. Несколько мутаций за ход актора → один commit.
  /// Запись во время body → pending, применяется после прохода (ещё один commit, не цикл внутри этого).
  public func invalidate(element: Int32) {
    if committing { pending.append(element); return }
    elements.markNeedsBuild(element)
    schedule()
  }

  private func schedule() {
    guard !scheduled else { return }
    scheduled = true
    Task { @UIActor [self] in
      scheduled = false
      commit()
    }
  }

  /// Забирает elements/tree в реконсилятор через swap (без COW) и возвращает.
  private func withReconciler(_ body: (inout Reconciler) -> Void) {
    var r = Reconciler(owner: self)
    swap(&r.store, &elements)
    swap(&r.tree, &tree)
    r.rootElement = rootElement
    r.rootNode = root
    committing = true
    body(&r)
    committing = false
    swap(&r.store, &elements)
    swap(&r.tree, &tree)
    rootElement = r.rootElement
    if !pending.isEmpty {
      for e in pending { elements.markNeedsBuild(e) }
      pending.removeAll(keepingCapacity: true)
      schedule()
    }
  }

  /// true, если snapshot пересобран и опубликован.
  /// Обязана остаться синхронной: точка приостановки между сборкой snapshot'а в `back` и `swap` ломает
  /// ping-pong — два commit'а «в полёте» писали бы в один и тот же буфер.
  /// Любая мутация уже, возможно, опубликованного snapshot'а идёт только через mutating-метод самого
  /// FrameSnapshot, который делает COW-проверку; сырых записей в буферы `back` быть не должно.
  @discardableResult
  public func commit() -> Bool {
    if rootElement != ElementStore.none && elements.isDirty(rootElement) {
      measure(.build) { withReconciler { $0.rebuildDirty() } }
    }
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
