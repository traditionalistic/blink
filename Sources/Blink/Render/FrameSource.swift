/// Что render thread даёт поставщику кадра: время, scale экрана и render-ресурсы (решение 13).
/// glyphs == nil (headless-тесты без Metal) — текст не рисуется. images == nil — картинки не рисуются.
public struct FrameContext {
  public var targetTime: Double
  public var scale: Float
  public var glyphs: GlyphAtlas?
  public var images: ImageStore?
  public init(targetTime: Double, scale: Float = 1, glyphs: GlyphAtlas? = nil, images: ImageStore? = nil) {
    self.targetTime = targetTime; self.scale = scale; self.glyphs = glyphs; self.images = images
  }
}

/// Поставщик кадров для FrameLoop. Вызывается на render thread.
public protocol FrameSource: AnyObject, Sendable {
  /// Render thread. Заполнить `frame` и вернуть true, либо вернуть false, чтобы пропустить кадр
  /// (на экране остаётся предыдущий).
  func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool
  var clearColor: RGBA { get }
}
