import Synchronization

/// Мост UIActor → render thread. Два замка: `latest` — передача snapshot'а (publish кладёт, nextFrame забирает
/// копию, retain буферов), `render` — скретч render-стороны (DisplayList и номер уже отрисованного кадра).
/// Раздельно, потому что сборка кадра под `latest` держала бы UIActor на publish.
/// Тот же generation без свежего декода → кадр пропускается (спек §3); но кадр также пересобирается, если
/// `ImageStore.drain()` забрал что-то из inbox (готовое или неудачное) — декод, пришедший на статичной сцене
/// (Scene.commit публикует новую generation только когда дерево грязное), обязан попасть на экран и без
/// изменений дерева. Пересборка от того же retained snapshot безопасна: `build` чистая функция.
/// Кадр также пересобирается, когда сменилась версия ScrollOffsets: main сдвинул скролл, а UIActor ещё не
/// пересобрал snapshot (решение 2).
/// `nextFrame` зовёт render thread; его собственный стейт под `render`, но он же ведёт ресурсы `Renderer`
/// (`ImageStore.states`, `entries` атласа в `DisplayListBuilder.build`) — несинхронизированные словари. Отсюда
/// предусловие: ресурсы одного `Renderer` ведёт не больше одного `FrameSource` одновременно, и его `nextFrame`
/// не зовут параллельно с чужого треда. Порядок замков: `render` → `scrollOffsets`, обратного нет.
public final class SnapshotSource: FrameSource, Sendable {
  private struct Render {
    var list = DisplayList(); var last: UInt64 = 0
    var scrollVersion: UInt64 = 0
    var deltas = ContiguousArray<SIMD2<Float>>()
  }

  private let latest = Mutex(FrameSnapshot())
  private let render = Mutex(Render())
  public let clearColor: RGBA
  /// Смещения скроллов, которые пишет main (решение 2).
  public let scrollOffsets: ScrollOffsets

  public init(clearColor: RGBA = .black, scrollOffsets: ScrollOffsets = ScrollOffsets()) {
    self.clearColor = clearColor
    self.scrollOffsets = scrollOffsets
  }

  /// Публикует только `Scene.commit()`: generation обязан расти монотонно, иначе render thread либо пропустит
  /// кадр, либо нарисует snapshot, которого в дереве не было.
  func publish(_ s: FrameSnapshot) { latest.withLock { $0 = s } }

  public func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool {
    let s = latest.withLock { $0 }
    return render.withLock { r in
      let drained = context.images?.drain() ?? false
      let version = scrollOffsets.deltas(for: s.scrolls, into: &r.deltas)
      guard s.generation != r.last || drained || version != r.scrollVersion else { return false }
      r.last = s.generation
      r.scrollVersion = version
      context.images?.beginFrame()      // номер кадра, возврат слотов, вытеснение — только когда кадр строится
      DisplayListBuilder.build(s, scale: context.scale, glyphs: context.glyphs, images: context.images,
                               scrollDeltas: r.deltas, into: &r.list)
      BatchBuilder.build(r.list, into: &frame)
      return true
    }
  }

  /// Main thread (host view): id цели жеста в точке p по последнему snapshot'у и текущим смещениям скроллов.
  public func hitTest(_ p: SIMD2<Float>, mask: GestureMask) -> UInt32? {
    let s = latest.withLock { $0 }
    var deltas = ContiguousArray<SIMD2<Float>>()
    _ = scrollOffsets.deltas(for: s.scrolls, into: &deltas)
    return HitTester.hit(s, deltas: deltas, at: p, mask: mask)
  }

  /// Скроллы последнего snapshot'а (main: зеркало UIScrollView).
  public var scrolls: ContiguousArray<FrameSnapshot.ScrollInfo> { latest.withLock { $0.scrolls } }
}
