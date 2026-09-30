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
  /// Когда покажут строящийся кадр (`targetPresentationTimestamp`, шкала CACurrentMediaTime): по нему render thread
  /// выбирает кадр GIF и тянет кадр видео (решение M1 ревью Task 4 плана 17). Не задан — `nextFrameTime` (тесты,
  /// headless: время одно).
  public var presentationTime: Double
  /// Счётчики FrameLoop: источник отмечает в них пропущенные дедлайны (решение 1 плана 23). nil — не считать (headless).
  var stats: StatsBox?
  public init(targetTime: Double, scale: Float = 1, glyphs: GlyphAtlas? = nil, images: ImageStore? = nil, loop: UInt64 = 0,
              nextFrameTime: Double = 0, presentationTime: Double? = nil) {
    self.targetTime = targetTime; self.scale = scale; self.glyphs = glyphs; self.images = images; self.loop = loop
    self.nextFrameTime = nextFrameTime
    self.presentationTime = presentationTime ?? nextFrameTime
  }
}

/// Поставщик кадров для FrameLoop. Вызывается на render thread.
public protocol FrameSource: AnyObject, Sendable {
  /// Render thread. Заполнить `frame` и вернуть true, либо вернуть false, чтобы пропустить кадр
  /// (на экране остаётся предыдущий). На false `frame` не трогать: FrameLoop показывает его заново, если прошлый кадр
  /// не успел уйти на GPU до фона.
  func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool
  var clearColor: RGBA { get }
  /// Render thread, после `nextFrame`, вернувшего false (решение 4 плана 23): пока источник не изменят, кадры ему не
  /// нужны — цикл может уснуть. Уснувший будит только будильник `onWake`: источник зовёт его на каждое видимое изменение.
  /// По умолчанию false — источник без будильника получает колбэк на каждый vsync, как раньше.
  var isIdle: Bool { get }
  /// `FrameLoop.start()`: будильник цикла; звать после того, как изменение опубликовано. По умолчанию не хранится.
  func onWake(_ wake: @escaping @Sendable () -> Void)
}

extension FrameSource {
  public var isIdle: Bool { false }
  public func onWake(_ wake: @escaping @Sendable () -> Void) {}
}
