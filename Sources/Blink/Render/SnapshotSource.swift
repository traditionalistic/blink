import Synchronization

/// Мост UIActor → render thread. `publish` кладёт snapshot под Mutex; `nextFrame` (render thread) берёт копию
/// (retain буферов), строит DisplayList и батчи. Тот же generation → кадр пропускается (спек §3).
/// @unchecked Sendable: `list` и `lastGeneration` трогает только render thread.
public final class SnapshotSource: FrameSource, @unchecked Sendable {
  private let latest = Mutex(FrameSnapshot())
  private var list = DisplayList()
  private var lastGeneration: UInt64 = 0
  public let clearColor: RGBA

  public init(clearColor: RGBA = .black) { self.clearColor = clearColor }

  public func publish(_ s: FrameSnapshot) { latest.withLock { $0 = s } }

  public func nextFrame(into frame: inout FrameBatches, targetTime: Double) -> Bool {
    let s = latest.withLock { $0 }
    guard s.generation != lastGeneration else { return false }
    lastGeneration = s.generation
    DisplayListBuilder.build(s, into: &list)
    BatchBuilder.build(list, into: &frame)
    return true
  }
}
