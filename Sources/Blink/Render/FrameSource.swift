/// Поставщик кадров для FrameLoop. Вызывается на render thread.
public protocol FrameSource: AnyObject, Sendable {
  /// Render thread. Заполнить `frame` и вернуть true, либо вернуть false, чтобы пропустить кадр
  /// (на экране остаётся предыдущий).
  func nextFrame(into frame: inout FrameBatches, targetTime: Double) -> Bool
  var clearColor: RGBA { get }
}
