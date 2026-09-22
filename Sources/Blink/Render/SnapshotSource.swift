import Synchronization

/// Мост UIActor → render thread. Два замка: `latest` — передача snapshot'а (publish кладёт, nextFrame забирает
/// копию, retain буферов), `render` — скретч render-стороны (DisplayList и номер уже отрисованного кадра).
/// Раздельно, потому что сборка кадра под `latest` держала бы UIActor на publish.
/// Тот же generation → кадр пропускается (спек §3). `nextFrame` обычно зовёт render thread, но вызов
/// с любого треда безопасен: весь его стейт под `render`.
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
      guard s.generation != r.last else { return false }
      r.last = s.generation
      context.images?.drain()
      DisplayListBuilder.build(s, scale: context.scale, glyphs: context.glyphs, images: context.images, into: &r.list)
      BatchBuilder.build(r.list, into: &frame)
      return true
    }
  }
}
