import AVFoundation
import CoreVideo
import Metal
import Synchronization

/// Как кадр видео ложится в рамку ноды: `.fill` — заполнить с обрезкой по центру (как `resizeAspectFill`), `.fit` —
/// вписать целиком по центру (как `resizeAspect`).
public enum VideoGravity: Sendable { case fill, fit }

/// Процесс-глобальный реестр видео (решение 4 плана 17), как ImageRegistry: id выдаётся на UIActor при появлении
/// `VideoLayer`, запись держит `AVPlayerItemVideoOutput` на текущем item'е плеера.
/// Владение:
/// - запись заводит и снимает UIActor (`add`/`remove`);
/// - output создаёт, прикрепляет к item'у и снимает main (`AVPlayer` и `AVPlayerItem` — `@MainActor`); смену
///   `currentItem` main ловит KVO и ставит новый output (nil item — нет output'а);
/// - render thread берёт output под замком (`output(_:)`) и только тянет из него кадры: `hasNewPixelBuffer`,
///   `copyPixelBuffer`, `itemTime(forHostTime:)` потокобезопасны, класс `Sendable` в SDK.
/// `version` растёт на каждую смену output'а или записи: VideoStore по нему сверяет свои текстуры.
public final class VideoRegistry: Sendable {
  public static let shared = VideoRegistry()

  private struct Entry {
    var output: AVPlayerItemVideoOutput?
    var link: VideoLink?
  }
  private struct State {
    var entries: [UInt32: Entry] = [:]
    var nextID: UInt32 = 0
  }
  private let state = Mutex(State())
  private let changes = Atomic<UInt64>(0)

  private init() {}

  /// Номер изменения реестра (render thread: пора ли сверить текстуры).
  var version: UInt64 { changes.load(ordering: .acquiring) }

  /// Output записи id; nil — записи нет или у плеера нет item'а. Любой тред.
  public func output(_ id: UInt32) -> AVPlayerItemVideoOutput? { state.withLock { $0.entries[id]?.output } }

  /// Есть ли запись id (тесты: удаление view снимает запись).
  public func contains(_ id: UInt32) -> Bool { state.withLock { $0.entries[id] != nil } }

  /// UIActor: запись для плеера → id; output прикрепит main.
  func add(_ player: AVPlayer) -> UInt32 {
    let id = state.withLock { s in
      precondition(s.nextID < ImagePayload.maxID, "VideoRegistry переполнен")   // id — в битах payload'а картинки
      s.nextID += 1
      s.entries[s.nextID] = Entry()
      return s.nextID
    }
    Task { @MainActor in self.attach(id, player) }
    return id
  }

  /// UIActor: запись уходит сразу (render thread больше не тянет кадры), output снимет с item'а main.
  func remove(_ id: UInt32) {
    let link = state.withLock { $0.entries.removeValue(forKey: id)?.link }
    changes.add(1, ordering: .releasing)
    if let link { Task { @MainActor in link.detach() } }
  }

  /// Main: связь записи с плеером. Запись уже снята (remove раньше attach) — ничего не делаем.
  @MainActor private func attach(_ id: UInt32, _ player: AVPlayer) {
    let link = VideoLink(player: player)
    guard state.withLock({ s -> Bool in
      guard s.entries[id] != nil else { return false }
      s.entries[id]!.link = link
      return true
    }) else { return }
    sync(id)
    // KVO зовёт на треде, где сменился item (у AVPlayer — main, но не обещано): замыкание @Sendable и прыжок на main.
    link.observation = player.observe(\.currentItem) { @Sendable _, _ in Task { @MainActor in self.sync(id) } }
  }

  /// Main: output — на текущий item плеера; item сменился — старый output снимается, новому item'у — новый.
  @MainActor private func sync(_ id: UInt32) {
    guard let link = state.withLock({ $0.entries[id]?.link }) else { return }   // запись снята: detach уже в очереди
    let item = link.player.currentItem
    guard item !== link.item else { return }
    if let old = link.item, let o = link.output { old.remove(o) }
    let output = item.map { i in
      let o = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ])
      i.add(o)
      return o
    }
    link.item = item
    link.output = output
    state.withLock { s in if s.entries[id] != nil { s.entries[id]!.output = output } }
    changes.add(1, ordering: .releasing)
  }
}

/// Main: плеер записи, item с нашим output'ом и KVO на `currentItem`.
@MainActor private final class VideoLink {
  let player: AVPlayer
  var item: AVPlayerItem?
  var output: AVPlayerItemVideoOutput?
  var observation: NSKeyValueObservation?

  init(player: AVPlayer) { self.player = player }

  func detach() {
    observation?.invalidate()
    observation = nil
    if let item, let output { item.remove(output) }
    item = nil
    output = nil
  }
}

/// Видео на render thread (решение 4 плана 17). Владеет ImageStore, только render thread.
/// Видимое видео на кадре: `itemTime(forHostTime:)` на время показа → `hasNewPixelBuffer` → `copyPixelBuffer` (BGRA) →
/// `CVMetalTextureCache` → MTLTexture в слоте TextureTable. Нового кадра нет — рисуется прежний.
/// Слот на каждый новый кадр — свежий, прежний отставляется (`TextureTable.retire`): argument buffer без версий, и
/// перезапись слота на месте подменила бы текстуру кадрам в полёте. У видео в обороте ≤ reuseDelay + 1 слотов.
/// CVMetalTexture и pixel buffer отставленного кадра живут столько же, сколько его слот, — reuseDelay построенных кадров:
/// GPU к этому времени кадр дочитал, и декодер AVFoundation не пишет в IOSurface, которую ещё читает шейдер.
/// Время — `FrameContext.nextFrameTime`, как у GIF: это показ кадра через один после строящегося (показ этого + период),
/// так что видео опережает свои часы на период экрана (8–17 мс). ponytail: апгрейд — время показа этого кадра в
/// FrameContext. ponytail: `preferredTransform` дорожки (повёрнутое видео с камеры) не применяется — приложение может
/// задать item'у `videoComposition`; HDR/10-bit — только BGRA 8 бит.
final class VideoStore {
  private struct Frame {
    var slot: UInt32
    var size: SIMD2<Float>
    var texture: CVMetalTexture
    var buffer: CVPixelBuffer
  }
  /// ponytail: сброс неиспользуемых текстур кэша CoreVideo раз в 120 построенных кадров (~1 с при 120 Гц).
  static let flushEvery: UInt64 = 120

  private let registry = VideoRegistry.shared
  private let textures: TextureTable
  private let cache: CVMetalTextureCache?
  private var frames: [UInt32: Frame] = [:]
  private var retired: ContiguousArray<(frame: UInt64, texture: CVMetalTexture, buffer: CVPixelBuffer)> = []
  private var frame: UInt64 = 0
  private var version: UInt64 = 0

  init(device: MTLDevice, textures: TextureTable) {
    self.textures = textures
    var c: CVMetalTextureCache?
    CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &c)
    cache = c
  }

  /// Начало сборки кадра `frame` (ImageStore.beginFrame): отпустить кадры, отставленные reuseDelay назад; реестр
  /// сменился — выбросить кадры записей без output'а (view удалена, у плеера нет item'а).
  func beginFrame(_ frame: UInt64) {
    self.frame = frame
    var i = 0
    while i < retired.count {
      if frame &- retired[i].frame >= TextureTable.reuseDelay { retired.remove(at: i) } else { i += 1 }
    }
    if frame % VideoStore.flushEvery == 0, let cache { CVMetalTextureCacheFlush(cache, 0) }
    let v = registry.version
    guard v != version else { return }
    version = v
    for id in frames.keys where registry.output(id) == nil { retire(id) }   // только при смене реестра
  }

  /// Слот и размер (px) кадра видео id на время показа `time`; nil — кадра ещё не было. time 0 — неизвестно
  /// (headless): новых кадров не тянем, рисуем прежний.
  func resolve(_ id: UInt32, time: Double) -> ImageStore.Resolved? {
    if time > 0, let cache, let o = registry.output(id) {
      let t = o.itemTime(forHostTime: time)
      if o.hasNewPixelBuffer(forItemTime: t), let pb = o.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
        show(id, pb, cache)
      }
    }
    guard let f = frames[id] else { return nil }
    return ImageStore.Resolved(slot: f.slot, size: f.size)
  }

  /// Есть ли у видимых видео (`DisplayList.videos` прошлого кадра) новый кадр к времени показа (SnapshotSource.nextFrame).
  /// Пауза — нет: кадр не перестраивается. Сменился реестр (у плеера другой item или его нет) — да: пересборка сверит
  /// кадры (`beginFrame`), иначе на экране остался бы кадр снятого item'а.
  func hasNewFrame(_ ids: ContiguousArray<UInt32>, at time: Double) -> Bool {
    if registry.version != version { return true }
    guard time > 0 else { return false }
    var i = 0
    while i < ids.count {
      if let o = registry.output(ids[i]), o.hasNewPixelBuffer(forItemTime: o.itemTime(forHostTime: time)) { return true }
      i += 1
    }
    return false
  }

  private func show(_ id: UInt32, _ pb: CVPixelBuffer, _ cache: CVMetalTextureCache) {
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
    var cv: CVMetalTexture?
    guard CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm, w, h, 0, &cv)
            == kCVReturnSuccess, let cv, let t = CVMetalTextureGetTexture(cv),
          let slot = textures.tryRegister(t) else { return }                  // нет слота — остаётся прежний кадр
    retire(id)
    frames[id] = Frame(slot: slot, size: SIMD2(Float(w), Float(h)), texture: cv, buffer: pb)
  }

  private func retire(_ id: UInt32) {
    guard let f = frames.removeValue(forKey: id) else { return }
    textures.retire(f.slot, frame: frame)
    retired.append((frame, f.texture, f.buffer))
  }
}
