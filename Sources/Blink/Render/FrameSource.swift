/// Что render thread даёт поставщику кадра: время, scale экрана и render-ресурсы (решение 13).
/// glyphs == nil (headless-тесты без Metal) — текст не рисуется. images == nil — картинки не рисуются.
public struct FrameContext {
  public var targetTime: Double
  public var scale: Float
  public var glyphs: GlyphAtlas?
  public var images: ImageStore?
  /// Процесс-уникальный id FrameLoop, построившего кадр (фикс-волна subproject 5, пункт 1): у каждого FrameLoop
  /// свой счётчик (как GlyphAtlas.epochs — не ObjectIdentifier, адрес освобождённого FrameLoop переиспользуется).
  /// SnapshotSource перерисовывает кадр, когда loop сменился, даже если generation и версия скроллов те же:
  /// re-attach даёт новый FrameLoop с пустым "уже нарисовано", и старое состояние источника не должно его обмануть.
  public var loop: UInt64
  /// Когда покажут кадр, который UIActor соберёт в ответ на этот vsync (время показа этого + период, шкала
  /// CACurrentMediaTime). Под него Scene считает анимации (решение 6 плана 6); 0 — неизвестно (headless).
  public var nextFrameTime: Double
  public init(targetTime: Double, scale: Float = 1, glyphs: GlyphAtlas? = nil, images: ImageStore? = nil, loop: UInt64 = 0,
              nextFrameTime: Double = 0) {
    self.targetTime = targetTime; self.scale = scale; self.glyphs = glyphs; self.images = images; self.loop = loop
    self.nextFrameTime = nextFrameTime
  }
}

/// Поставщик кадров для FrameLoop. Вызывается на render thread.
public protocol FrameSource: AnyObject, Sendable {
  /// Render thread. Заполнить `frame` и вернуть true, либо вернуть false, чтобы пропустить кадр
  /// (на экране остаётся предыдущий).
  func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool
  var clearColor: RGBA { get }
}
