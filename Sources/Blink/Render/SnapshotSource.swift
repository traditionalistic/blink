import Synchronization

/// Мост UIActor → render thread. Два замка: `latest` — передача snapshot'а (publish кладёт, nextFrame забирает
/// копию, retain буферов), `render` — скретч render-стороны (DisplayList и номер уже отрисованного кадра).
/// Раздельно, потому что сборка кадра под `latest` держала бы UIActor на publish.
/// Тот же generation без свежего декода → кадр пропускается (спек §3); но кадр также пересобирается, если
/// `ImageStore.drain()` забрал что-то из inbox (готовое или неудачное) — декод, пришедший на статичной сцене
/// (Scene.commit публикует новую generation только когда дерево грязное), обязан попасть на экран и без
/// изменений дерева. Пересборка от того же retained snapshot безопасна: `build` чистая функция.
/// `nextFrame` зовёт render thread; его собственный стейт под `render`, но он же ведёт ресурсы `Renderer`
/// (`ImageStore.states`, `entries` атласа в `DisplayListBuilder.build`) — несинхронизированные словари. Отсюда
/// предусловие: ресурсы одного `Renderer` ведёт не больше одного `FrameSource` одновременно, и его `nextFrame`
/// не зовут параллельно с чужого треда.
public final class SnapshotSource: FrameSource, Sendable {
  private struct Render { var list = DisplayList(); var last: UInt64 = 0 }

  private let latest = Mutex(FrameSnapshot())
  private let render = Mutex(Render())
  public let clearColor: RGBA

  public init(clearColor: RGBA = .black) { self.clearColor = clearColor }

  /// Публикует только `Scene.commit()`: generation обязан расти монотонно, иначе render thread либо пропустит
  /// кадр, либо нарисует snapshot, которого в дереве не было.
  func publish(_ s: FrameSnapshot) { latest.withLock { $0 = s } }

  public func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool {
    let s = latest.withLock { $0 }
    return render.withLock { r in
      let drained = context.images?.drain() ?? false
      guard s.generation != r.last || drained else { return false }
      r.last = s.generation
      DisplayListBuilder.build(s, scale: context.scale, glyphs: context.glyphs, images: context.images, into: &r.list)
      BatchBuilder.build(r.list, into: &frame)
      return true
    }
  }
}
