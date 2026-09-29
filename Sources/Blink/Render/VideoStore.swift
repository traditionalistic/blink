import AVFoundation
import CoreVideo
import Metal
import Synchronization
import os   // Logger: строковый литерал OSLogMessage требует импорта в файле вызова

/// Как кадр видео ложится в рамку ноды: `.fill` — заполнить с обрезкой по центру (как `resizeAspectFill`), `.fit` —
/// вписать целиком по центру (как `resizeAspect`).
public enum VideoGravity: Sendable { case fill, fit }

/// Процесс-глобальный реестр видео (решение 4 плана 17), как ImageRegistry: запись — на `AVPlayer` (решение 5 плана 21),
/// id выдаётся на UIActor первому `VideoLayer` плеера, остальные его слои (строка ленты и оверлей pinch-zoom, в той же
/// сцене или в другой) получают тот же id. Запись держит один `AVPlayerItemVideoOutput` на текущем item'е плеера и один
/// последний кадр — второй слой рисует его сразу, и на паузе.
/// Владение:
/// - запись заводит и снимает UIActor (`add`/`remove`, счётчик слоёв: снимается с последним);
/// - output создаёт, прикрепляет к item'у и снимает main (`AVPlayer` и `AVPlayerItem` — `@MainActor`); смену
///   `currentItem` main ловит KVO и ставит новый output (nil item — нет output'а). Render thread видит output вместе
///   с поворотом дорожки (`preferredTransform`, решение I2 ревью Task 4): публикуются, когда поворот загружен;
/// - render thread берёт output под замком (`output(_:)`) и только тянет из него кадры: `hasNewPixelBuffer`,
///   `copyPixelBuffer`, `itemTime(forHostTime:)` потокобезопасны, класс `Sendable` в SDK.
/// `version` растёт на каждую смену output'а или записи: VideoStore по нему сверяет свои текстуры.
/// Последний выданный output'ом кадр (`last`) — тоже здесь, процесс-глобально (решение F4 финального ревью): output
/// выдаёт кадр один раз, тому store, что спросил первым, и на паузе новый store (re-attach — новый Renderer) или
/// store, отпустивший кадр видео вне экрана (MA1), иначе остался бы без кадра до play/seek.
public final class VideoRegistry: Sendable {
  public static let shared = VideoRegistry()

  private struct Entry {
    let player: ObjectIdentifier
    /// Сколько `VideoLayer` показывают плеер.
    var refs = 1
    var output: AVPlayerItemVideoOutput?
    /// Поворот дорожки в четвертях оборота по часовой (0–3).
    var turns: UInt8 = 0
    var link: VideoLink?
    /// Последний кадр, выданный `output` (любому store); смена output'а его сбрасывает.
    var last: VideoFrame?
  }
  private struct State {
    var entries: [UInt32: Entry] = [:]
    /// Запись плеера. Пока она есть, плеер жив (его держит бокс слоя) — адрес не переиспользован.
    var ids: [ObjectIdentifier: UInt32] = [:]
    var nextID: UInt32 = 0
  }
  private let state = Mutex(State())
  private let changes = Atomic<UInt64>(0)

  private init() {}

  /// Номер изменения реестра (render thread: пора ли сверить текстуры).
  var version: UInt64 { changes.load(ordering: .acquiring) }

  /// Output записи id; nil — записи нет или у плеера нет item'а. Любой тред.
  public func output(_ id: UInt32) -> AVPlayerItemVideoOutput? { state.withLock { $0.entries[id]?.output } }

  /// Output записи id, поворот его дорожки и последний выданный кадр (render thread).
  func source(_ id: UInt32) -> (output: AVPlayerItemVideoOutput, turns: UInt8, last: VideoFrame?)? {
    state.withLock { s in s.entries[id].flatMap { e in e.output.map { ($0, e.turns, e.last) } } }
  }

  /// Последний кадр, выданный output'ом записи id (render thread: первый показ видео этим store).
  func last(_ id: UInt32) -> VideoFrame? { state.withLock { $0.entries[id]?.last } }

  /// Render thread: `output` записи id выдал кадр `f`. Output уже сменился (main опубликовал новый) — не запоминаем.
  func keep(_ id: UInt32, from output: AVPlayerItemVideoOutput, _ f: VideoFrame) {
    state.withLock { s in if s.entries[id]?.output === output { s.entries[id]!.last = f } }
  }

  /// Есть ли запись id (тесты: удаление view снимает запись).
  public func contains(_ id: UInt32) -> Bool { state.withLock { $0.entries[id] != nil } }

  /// UIActor: слой плеера → id его записи. Запись уже есть — тот же id, output и кадр; новую прикрепит к item'у main.
  func add(_ player: AVPlayer) -> UInt32 {
    let key = ObjectIdentifier(player)
    let (id, new) = state.withLock { s -> (UInt32, Bool) in
      if let id = s.ids[key] {
        s.entries[id]!.refs += 1
        return (id, false)
      }
      precondition(s.nextID < ImagePayload.maxID, "VideoRegistry переполнен")   // id — в битах payload'а картинки
      s.nextID += 1
      s.entries[s.nextID] = Entry(player: key)
      s.ids[key] = s.nextID
      return (s.nextID, true)
    }
    if new { Task { @MainActor in self.attach(id, player) } }
    return id
  }

  /// Любой тред (UIActor при удалении элемента, deinit бокса при уходе сцены): слой отпускает запись, один раз на `add`.
  /// Последний — запись уходит сразу (render thread больше не тянет кадры), output снимет с item'а main. Нет записи — ничего.
  func remove(_ id: UInt32) {
    guard let entry = state.withLock({ s -> Entry? in
      guard s.entries[id] != nil else { return nil }
      s.entries[id]!.refs -= 1
      guard s.entries[id]!.refs == 0 else { return nil }
      let e = s.entries.removeValue(forKey: id)!
      s.ids[e.player] = nil
      return e
    }) else { return }
    changes.add(1, ordering: .releasing)
    if let link = entry.link { Task { @MainActor in link.detach() } }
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

  /// Main: output — на текущий item плеера; item сменился — старый output снимается, новому item'у — новый. Новый
  /// output публикуется вместе с поворотом дорожки, когда тот загружен: первый кадр не мелькает боком, до него на экране
  /// прежний кадр. Поворот asset'а уже известен (AVPlayerLooper: реплики item'а делят asset шаблона) — публикуется сразу,
  /// в этом же вызове: иначе на каждой границе цикла render thread тянул бы кадры из снятого output'а, пока грузится
  /// поворот (решение F2 финального ревью). internal — для теста.
  @MainActor func sync(_ id: UInt32) {
    guard let link = state.withLock({ $0.entries[id]?.link }) else { return }   // запись снята: detach уже в очереди
    let item = link.player.currentItem
    guard item !== link.item else { return }
    if let old = link.item, let o = link.output { old.remove(o) }
    link.rotation?.cancel()
    link.rotation = nil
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
    guard let item, let output else { publish(id, nil, 0); return }
    if let known = link.known, known.asset === item.asset { publish(id, output, known.turns); return }
    link.rotation = Task { @MainActor in
      let turns = await VideoRegistry.quarterTurns(item.asset)
      guard link.output === output else { return }                       // item сменился ещё раз или detach
      link.known = (item.asset, turns)
      self.publish(id, output, turns)
    }
  }

  private func publish(_ id: UInt32, _ output: AVPlayerItemVideoOutput?, _ turns: UInt8) {
    state.withLock { s in
      if s.entries[id] != nil { s.entries[id]!.output = output; s.entries[id]!.turns = turns; s.entries[id]!.last = nil }
    }
    changes.add(1, ordering: .releasing)
  }

  /// Поворот первой видеодорожки (`preferredTransform`) в четвертях оборота по часовой: камера iPhone пишет вертикальное
  /// видео в ориентации сенсора с поворотом 90°. ponytail: зеркальные transform'ы (det < 0) и углы не кратные 90° —
  /// ближайшая четверть без отражения.
  @MainActor static func quarterTurns(_ asset: AVAsset) async -> UInt8 {
    guard let track = try? await asset.loadTracks(withMediaType: .video).first,
          let t = try? await track.load(.preferredTransform) else { return 0 }
    return UInt8(Int((atan2(t.b, t.a) / (.pi / 2)).rounded()) & 3)
  }
}

/// Кадр видео, выданный output'ом, с поворотом дорожки. CVPixelBuffer не Sendable; поток владения: буфер после
/// `copyPixelBuffer` только читают (CVMetalTextureCache на render thread'ах), декодер пишет лишь в буферы, которые
/// пул получил обратно, — а этот держим мы.
struct VideoFrame: @unchecked Sendable {
  let buffer: CVPixelBuffer
  let turns: UInt8
}

/// Main: плеер записи, item с нашим output'ом и KVO на `currentItem`. `rotation` — загрузка поворота нового item'а
/// (снимается с detach и со сменой item'а: не держит item и output до конца загрузки, аудит памяти MA2); `known` —
/// последний загруженный поворот и его asset.
@MainActor private final class VideoLink {
  let player: AVPlayer
  var item: AVPlayerItem?
  var output: AVPlayerItemVideoOutput?
  var observation: NSKeyValueObservation?
  var rotation: Task<Void, Never>?
  var known: (asset: AVAsset, turns: UInt8)?

  init(player: AVPlayer) { self.player = player }

  func detach() {
    observation?.invalidate()
    observation = nil
    rotation?.cancel()
    rotation = nil
    if let item, let output { item.remove(output) }
    item = nil
    output = nil
  }
}

/// Видео на render thread (решение 4 плана 17). Владеет ImageStore, только render thread.
/// Видимое видео на кадре: `itemTime(forHostTime:)` на время показа → `hasNewPixelBuffer` → `copyPixelBuffer` (BGRA) →
/// `CVMetalTextureCache` → MTLTexture в слоте TextureTable. Нового кадра нет — рисуется прежний; прежнего у этого store
/// нет (новый Renderer, кадр отпущен вне экрана) — последний выданный кадр из реестра (`VideoRegistry.last`, F4); он же,
/// когда новый кадр общего output'а забрал store другой сцены над тем же плеером (решение 5 плана 21).
/// Опрос — один на видео за построенный кадр (аудит PA1): `hasNewFrame` вытянутое откладывает (`pulled`), `resolve`
/// того же кадра берёт оттуда.
/// Слот на каждый новый кадр — свежий, прежний отставляется (`TextureTable.retire`): argument buffer без версий, и
/// перезапись слота на месте подменила бы текстуру кадрам в полёте. У видео в обороте ≤ reuseDelay + 1 слотов.
/// CVMetalTexture и pixel buffer отставленного кадра живут столько же, сколько его слот, — reuseDelay построенных кадров:
/// GPU к этому времени кадр дочитал, и декодер AVFoundation не пишет в IOSurface, которую ещё читает шейдер.
/// Видео, которое `offscreenFrames` построенных кадров не резолвилось (смонтировано, но вне экрана), отпускает слот и
/// буферы (аудит памяти MA1); вернётся на экран — кадр снова из реестра или новый.
/// Время — `FrameContext.presentationTime`: когда покажут строящийся кадр. Поворот дорожки (`turns`) текстура не
/// меняет: размер кадра — на экране (для нечётных четвертей w и h меняются местами), поворот делают uv квада
/// (DisplayListBuilder, бит транспонирования в `slot`). ponytail: HDR/10-bit — только BGRA 8 бит.
/// ponytail: память вне `ImageStore.budget` — у играющего видео 1 живой + 4 отставленных буфера (reuseDelay), при
/// 1080×1920 BGRA ≈ 8.3 МБ на кадр, ≈ 41 МБ на видео (4K — ≈ 166 МБ), плюс последний кадр в реестре; апгрейд — output
/// с `kCVPixelBufferWidthKey/HeightKey` по `naturalSize`, ограничив длинную сторону (ревью Task 4, M3).
final class VideoStore {
  private struct Frame {
    var slot: UInt32
    var size: SIMD2<Float>
    var texture: CVMetalTexture
    var buffer: CVPixelBuffer
    var turns: UInt8
    /// Построенный кадр, на котором видео последний раз резолвилось (было на экране).
    var used: UInt64
  }
  /// ponytail: сброс неиспользуемых текстур кэша CoreVideo раз в 120 построенных кадров (~1 с при 120 Гц).
  static let flushEvery: UInt64 = 120
  /// Столько построенных кадров без `resolve` — и кадр видео отпускается (MA1).
  static let offscreenFrames: UInt64 = 120

  private let registry = VideoRegistry.shared
  private let textures: TextureTable
  private let cache: CVMetalTextureCache?
  private var frames: [UInt32: Frame] = [:]
  private var retired: ContiguousArray<(frame: UInt64, texture: CVMetalTexture, buffer: CVPixelBuffer)> = []
  /// Вытянутое `hasNewFrame` для кадра `pulledFor`: новый кадр видео или nil — опрошено, нового нет.
  private var pulled = ContiguousArray<(id: UInt32, frame: VideoFrame?)>()
  private var pulledFor: UInt64 = 0
  private var doomed = ContiguousArray<UInt32>()
  private var frame: UInt64 = 0
  private var version: UInt64 = 0
  private var warnedNoSlot = false

  init(device: MTLDevice, textures: TextureTable) {
    self.textures = textures
    var c: CVMetalTextureCache?
    CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &c)
    cache = c
  }

  /// Начало сборки кадра `frame` (ImageStore.beginFrame): отпустить кадры, отставленные reuseDelay назад; отставить
  /// кадры видео вне экрана дольше `offscreenFrames` и — если реестр сменился — записей без output'а (view удалена, у
  /// плеера нет item'а). Кандидаты сначала в `doomed`: `retire` правит `frames`, по которому идёт цикл (аудит PA2).
  func beginFrame(_ frame: UInt64) {
    self.frame = frame
    var i = 0
    while i < retired.count {
      if frame &- retired[i].frame >= TextureTable.reuseDelay { retired.remove(at: i) } else { i += 1 }
    }
    if frame % VideoStore.flushEvery == 0, let cache { CVMetalTextureCacheFlush(cache, 0) }
    let v = registry.version
    let changed = v != version
    version = v
    doomed.removeAll(keepingCapacity: true)
    for (id, f) in frames where frame &- f.used >= VideoStore.offscreenFrames || changed && registry.output(id) == nil {
      doomed.append(id)
    }
    i = 0
    while i < doomed.count {
      retire(doomed[i])
      i += 1
    }
  }

  /// Слот, размер кадра на экране (px, после поворота) и поворот видео id на время показа `time`; nil — кадра ещё не
  /// было. time 0 — неизвестно (headless): новых кадров не тянем, рисуем прежний (или последний из реестра).
  func resolve(_ id: UInt32, time: Double) -> ImageStore.Resolved? {
    if let f = fresh(id, time) {
      show(id, f)
    } else if frames[id] == nil, let f = registry.last(id) {
      show(id, f)                                    // первый показ этим store: кадр, выданный раньше другому (F4)
    }
    // Копия и запись целиком, не `frames[id]?.used = …`: `_modify` словаря — корутина, её кадр аллоцирует (+3 malloc на
    // кадр в BENCH `media video`).
    guard var f = frames[id] else { return nil }
    f.used = frame
    frames[id] = f
    return ImageStore.Resolved(slot: f.slot, size: f.size, turns: f.turns)
  }

  /// Есть ли у видимых видео (`DisplayList.videos` прошлого кадра) новый кадр к времени показа (SnapshotSource.nextFrame).
  /// Пауза — нет: кадр не перестраивается. Сменился реестр (у плеера другой item или его нет) — да: пересборка сверит
  /// кадры (`beginFrame`), иначе на экране остался бы кадр снятого item'а. Вытянутые кадры ждут `resolve` следующего
  /// построенного кадра (`pulled`).
  /// ponytail: версия реестра глобальная — добавление или удаление любого `VideoLayer` в любой сцене даёт одну лишнюю
  /// перестройку всем сценам с видео на экране; апгрейд — поколение на запись (`Entry.generation`, `Frame` помнит
  /// увиденное в `resolve`), глобальная версия — только для sweep в `beginFrame` (ревью Task 4, M2).
  func hasNewFrame(_ ids: ContiguousArray<UInt32>, at time: Double) -> Bool {
    pulled.removeAll(keepingCapacity: true)
    if registry.version != version { return true }
    guard time > 0 else { return false }
    pulledFor = frame &+ 1                           // ImageStore.beginFrame строит следующий по номеру кадр
    var new = false, i = 0
    while i < ids.count {
      let f = pull(ids[i], time)
      if f != nil { new = true }
      pulled.append((ids[i], f))
      i += 1
    }
    // Ничего нового — отложенных «пусто» не оставлять: кадр, построенный по другой причине (commit, скролл), опросит
    // output сам и не опоздает на vsync (N1 перепроверки финальной волны).
    if !new { pulled.removeAll(keepingCapacity: true) }
    return new
  }

  /// Новый кадр видео id к времени `time`: отложенный `hasNewFrame` для этого кадра (забирается один раз), иначе опрос.
  private func fresh(_ id: UInt32, _ time: Double) -> VideoFrame? {
    if pulledFor == frame {
      var i = 0
      while i < pulled.count {
        if pulled[i].id == id {
          let f = pulled[i].frame
          pulled[i].frame = nil
          return f
        }
        i += 1
      }
    }
    return time > 0 ? pull(id, time) : nil
  }

  /// Опрос output'а видео id на время показа `time`: новый кадр (запомнен в реестре как последний) или nil. Output один
  /// на плеер (решение 5 плана 21) и выдаёт кадр одному store — тому, что спросил первым; store другой сцены над тем же
  /// плеером берёт его последним кадром записи, когда тот не тот, что показан, — на своём опросе, до vsync позже.
  private func pull(_ id: UInt32, _ time: Double) -> VideoFrame? {
    guard let (o, turns, last) = registry.source(id) else { return nil }
    let t = o.itemTime(forHostTime: time)
    if o.hasNewPixelBuffer(forItemTime: t), let pb = o.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
      let f = VideoFrame(buffer: pb, turns: turns)
      registry.keep(id, from: o, f)
      return f
    }
    guard let last, last.buffer !== frames[id]?.buffer else { return nil }
    return last
  }

  private func show(_ id: UInt32, _ f: VideoFrame) {
    guard let cache else { return }
    let pb = f.buffer
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
    var cv: CVMetalTexture?
    guard CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, .bgra8Unorm, w, h, 0, &cv)
            == kCVReturnSuccess, let cv, let t = CVMetalTextureGetTexture(cv) else { return }
    guard let slot = textures.tryRegister(t) else {                     // нет слота — остаётся прежний кадр
      if !warnedNoSlot {
        warnedNoSlot = true
        Signposts.diagnostics.error("VideoStore: нет слота TextureTable — видео держит прежний кадр")
      }
      return
    }
    retire(id)
    let size = f.turns & 1 == 0 ? SIMD2(Float(w), Float(h)) : SIMD2(Float(h), Float(w))   // размер на экране
    frames[id] = Frame(slot: slot, size: size, texture: cv, buffer: pb, turns: f.turns, used: frame)
  }

  private func retire(_ id: UInt32) {
    guard let f = frames.removeValue(forKey: id) else { return }
    textures.retire(f.slot, frame: frame)
    retired.append((frame, f.texture, f.buffer))
  }
}
