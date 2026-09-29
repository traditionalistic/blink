import Metal
import Synchronization
import os   // Logger: интерполяция OSLogMessage требует импорта в файле вызова

/// Картинки на render thread (решение 8 плана 4, решение 10 плана 5): по первому запросу — декод в фоне (DecodeQueue),
/// результат через inbox, в начале кадра — текстура и слот TextureTable. Пока не готово — квад не рисуется.
/// Память: декодированное живёт в текстурах, пока его не вытеснит LRU по кадру последнего использования — когда байт
/// больше `budget` или слотов (свободных и возвращающихся) меньше `slotReserve`. Картинку, нужную на прошлом кадре, не
/// вытесняем: она на экране. Вытесненная при следующем появлении декодируется заново. Владеет Renderer.
/// Анимированная картинка (решение 3 плана 17) — одна текстура-атлас всех кадров в одном слоте: бюджет байт общий,
/// вытесняется целиком. Слот на кадр съел бы 256 слотов TextureTable десятком GIF'ов.
/// ponytail: повторный `resolve` с бо́льшим `maxPixel`, пока картинка `.ready`, не передекодирует — ветка `.ready`
/// новый `maxPixel` игнорирует (разрешение декода фиксируется первым запросом на всё время жизни текстуры).
public final class ImageStore: @unchecked Sendable {
  enum Status: Equatable { case absent, loading, ready, failed }
  private enum State {
    case loading(wanted: UInt64)                                   // кадр, на котором картинку последний раз просили
    case ready(slot: UInt32, size: SIMD2<Float>, bytes: Int, used: UInt64, frames: Frames?)
    case failed
  }

  /// Кадры в атласе (см. DecodedImage): кадр k — ячейка (k % cols, k / cols) с шагом cell + 2 px.
  private struct Frames {
    var delays: [Double]
    var total: Double
    var cols: Int
    var cell: SIMD2<Float>
    var atlas: SIMD2<Float>

    /// Кадр на время `t` по кругу (`t mod total`): uv — ячейка без рамки, next — абсолютное время смены кадра.
    /// ponytail: линейный поиск от кадра 0 на каждый resolve (≤ 120 кадров, аудит PA3); апгрейд — помнить последний
    /// индекс в записи и идти вперёд от него.
    func at(_ t: Double, slot: UInt32) -> Resolved {
      let phase = t.truncatingRemainder(dividingBy: total)
      var k = 0, end = delays[0]
      while end <= phase && k + 1 < delays.count {
        k += 1
        end += delays[k]
      }
      let o = SIMD2(Float(k % cols), Float(k / cols)) * (cell + 2) + 1
      return Resolved(slot: slot, size: cell, uv0: o / atlas, uv1: (o + cell) / atlas, frame: k, next: t - phase + end)
    }
  }

  /// Что рисовать: слот, размер кадра в px, его uv в текстуре. `next` — когда анимированная сменит кадр (время
  /// показа), у статичной — ∞; `frame` — индекс кадра. `turns` — поворот видео по часовой в четвертях (VideoStore),
  /// `size` тогда — уже повёрнутый.
  struct Resolved {
    var slot: UInt32
    var size: SIMD2<Float>
    var uv0 = SIMD2<Float>(0, 0)
    var uv1 = SIMD2<Float>(1, 1)
    var frame = 0
    var next = Double.infinity
    var turns: UInt8 = 0
  }

  static let slotReserve = 4
  /// Сколько байт декодированных картинок держать в текстурах — лимит этого инстанса ImageStore, не общий на
  /// процесс (у каждого Renderer/ImageStore свой). Читается только в `evict()` на render thread без синхронизации:
  /// менять можно только с render thread либо до старта FrameLoop. ponytail: одна цифра на инстанс; реакция на
  /// memory warning — когда понадобится.
  public var budget = 64 << 20

  private var states: [ImageID: State] = [:]                     // только render thread
  /// Видео (решение 4 плана 17): те же TextureTable и номер кадра.
  let videos: VideoStore
  private let inbox: DecodeInbox
  private let queue: DecodeQueue
  private let device: MTLDevice
  private let textures: TextureTable
  /// Номер строящегося кадра (beginFrame): LRU, свежесть запросов, возврат слотов.
  private(set) var frame: UInt64 = 0
  private(set) var bytes = 0
  private var warnedNoSlot = false
  private var warnedNoTexture = false

  init(device: MTLDevice, textures: TextureTable) {
    self.device = device
    self.textures = textures
    videos = VideoStore(device: device, textures: textures)
    let inbox = DecodeInbox()
    self.inbox = inbox
    queue = DecodeQueue { id, outcome in inbox.post(id, outcome) }
  }

  deinit { queue.cancelAll() }

  /// Состояние записи; у анимированной ключ — `id | ImagePayload.animatedBit`, у шаблона — `| templateBit` (см. `resolve`).
  func status(_ id: ImageID) -> Status {
    switch states[id] {
    case nil: .absent
    case .loading: .loading
    case .ready: .ready
    case .failed: .failed
    }
  }

  /// Что рисовать, либо nil (грузится / не декодировалась). Первое обращение ставит декод в очередь; каждое
  /// следующее — подтверждает, что картинка ещё нужна. `time` задан — картинка анимированная (решение 3 плана 17):
  /// кадр по времени показа `time`. Её запись отдельна от статичной из того же источника: ключ — id с битом анимации.
  /// `template` — шаблон (решение 3 плана 21): растр белый, запись тоже своя — ключ с битом шаблона.
  func resolve(_ id: ImageID, maxPixel: Int, time: Double? = nil, template: Bool = false) -> Resolved? {
    let key = (time == nil ? id : id | ImagePayload.animatedBit) | (template ? ImagePayload.templateBit : 0)
    switch states[key] {
    case .ready(let slot, let size, let bytes, _, let frames):
      states[key] = .ready(slot: slot, size: size, bytes: bytes, used: frame, frames: frames)
      guard let frames, let time else { return Resolved(slot: slot, size: size) }
      return frames.at(time, slot: slot)
    case .loading:
      states[key] = .loading(wanted: frame)
      queue.touch(key, frame: frame)
      return nil
    case .failed:
      return nil
    case nil:
      states[key] = .loading(wanted: frame)
      queue.request(key, source: ImageRegistry.shared.source(id), maxPixel: maxPixel, frame: frame)
      return nil
    }
  }

  /// Начало сборки кадра (SnapshotSource, перед DisplayListBuilder): номер кадра, возврат отставленных слотов,
  /// вытеснение сверх бюджета и резерва слотов, отставленные кадры видео.
  func beginFrame() {
    frame &+= 1
    queue.advance(to: frame)
    textures.recycle(frame: frame)
    videos.beginFrame(frame)
    evict()
  }

  /// Начало кадра: готовые декоды → текстуры (replace(region:) на свежей текстуре — GPU её ещё не видел). Тихий кадр
  /// (пустой inbox) не аллоцирует. true — что-то из инбокса реально поменяло то, что можно нарисовать (ready/failed/
  /// dropped, включая декод, устаревший к приходу): SnapshotSource пересоберёт кадр и без новой generation (иначе
  /// декод, пришедший на статичной сцене, никогда не попадёт на экран).
  /// Декод без свободного слота TextureTable (пункт 8 фикс-волны): в счёт, если слоты вернутся сами — retired
  /// непустой (`availableSlots > freeSlots`), они освободятся за ≤ TextureTable.reuseDelay построенных кадров, и
  /// пересборка перезапросит декод — сходится за reuseDelay пересборок. Слотов не будет вообще (все заняты, никто
  /// не отставлен) — не в счёт: иначе картинка, которой вечно не хватает слота (остальные заняты и не эвиктятся —
  /// использовались на прошлом кадре), пересобирала бы кадр бесконечно на статичном экране без всякого шанса
  /// когда-либо получить слот; такая картинка всё равно запросится заново, когда кадр пересоберётся по другой
  /// причине. Неудачная загрузка текстуры (upload() вернул nil) — тоже не в счёт по той же причине: слот сам
  /// по себе от этого не появится.
  @discardableResult
  func drain() -> Bool {
    let ready = inbox.take()
    var changed = false
    for (id, outcome) in ready {
      guard case .loading(let wanted)? = states[id] else { continue }     // уже не ждём
      switch outcome {
      case .dropped:
        states[id] = nil                                                  // устарел в очереди: запросится при появлении
        changed = true
      case .decoded(nil):
        states[id] = .failed
        changed = true
      case .decoded(let img?):
        // Пока декодировалось, строка уехала за край prefetch'а: текстуру не заводим.
        if frame &- wanted >= DecodeQueue.staleFrames { states[id] = nil; changed = true; continue }
        // Слотов нет — до upload(): не тратим GPU-память на текстуру, которую всё равно некуда регистрировать.
        guard textures.freeSlots > 0 else {
          if !warnedNoSlot {
            warnedNoSlot = true
            Signposts.diagnostics.error("ImageStore: нет слота TextureTable — картинка запросится заново")
          }
          // Слоты только отставлены (вернутся сами за ≤ reuseDelay кадров) — считаем изменением: без этого
          // пересборка от того же снимка не перезапросила бы декод, и статичный экран навсегда остался бы
          // без картинки, которой не хватило слота ровно на этом кадре.
          if textures.availableSlots > textures.freeSlots { changed = true }
          states[id] = nil
          continue                                                        // иначе не в счёт — см. доку метода
        }
        guard let t = upload(img) else {
          if !warnedNoTexture {
            warnedNoTexture = true
            Signposts.diagnostics.error("ImageStore: не удалось создать MTLTexture — картинка запросится заново")
          }
          states[id] = nil
          continue                                                        // тоже ретраится — тоже не в счёт
        }
        guard let slot = textures.tryRegister(t) else {
          states[id] = nil   // слот пропал между проверками — не должно происходить (один render thread)
          continue
        }
        let b = img.width * img.height * 4
        bytes += b
        let atlas = SIMD2(Float(img.width), Float(img.height))
        let frames = img.delays.isEmpty ? nil
          : Frames(delays: img.delays, total: img.delays.reduce(0, +), cols: img.cols,
                   cell: SIMD2(Float(img.cell.x), Float(img.cell.y)), atlas: atlas)
        states[id] = .ready(slot: slot, size: frames?.cell ?? atlas, bytes: b, used: frame, frames: frames)
        changed = true
      }
    }
    return changed
  }

  private func upload(_ img: DecodedImage) -> MTLTexture? {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: img.width, height: img.height, mipmapped: false)
    desc.usage = .shaderRead
    guard let t = device.makeTexture(descriptor: desc) else { return nil }
    img.bytes.withUnsafeBytes {
      t.replace(region: MTLRegionMake2D(0, 0, img.width, img.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: img.width * 4)
    }
    return t
  }

  /// LRU (решение 10 плана 5): пока байт больше бюджета или слотов (свободных и возвращающихся) меньше резерва —
  /// вытеснить готовую картинку с самым давним `used`, не трогая нужные на прошлом кадре. ponytail: линейный поиск —
  /// готовых картинок не больше слотов TextureTable (TextureTable.capacity).
  private func evict() {
    while bytes > budget || textures.availableSlots < ImageStore.slotReserve {
      var victim: ImageID?
      var oldest = UInt64.max
      for (id, s) in states {
        if case .ready(_, _, _, let used, _) = s, used &+ 1 < frame, used < oldest { victim = id; oldest = used }
      }
      guard let v = victim, case .ready(let slot, _, let b, _, _)? = states[v] else { return }
      textures.retire(slot, frame: frame)
      bytes -= b
      states[v] = nil
    }
  }
}

/// Результаты фонового декода → render thread.
final class DecodeInbox: Sendable {
  private let items = Mutex<[(ImageID, DecodeQueue.Outcome)]>([])

  func post(_ id: ImageID, _ o: DecodeQueue.Outcome) { items.withLock { $0.append((id, o)) } }

  /// Забрать всё; пустой inbox не аллоцирует.
  func take() -> [(ImageID, DecodeQueue.Outcome)] {
    items.withLock { l in
      if l.isEmpty { return [] }
      let r = l
      l.removeAll()
      return r
    }
  }
}

/// Очередь фонового декода (решение 10 плана 5): LIFO — свежий запрос (то, что сейчас въезжает на экран) первым; не
/// больше `workers` декодов одновременно; запрос, который render thread не подтверждал `staleFrames` кадров (строка
/// уехала за край prefetch'а), выбрасывается без декода.
final class DecodeQueue: Sendable {
  enum Outcome: Sendable { case decoded(DecodedImage?), dropped }
  static let workers = 2
  static let staleFrames: UInt64 = 30

  private struct Request {
    var id: ImageID
    var source: ImageSource
    var maxPixel: Int
  }
  private struct State {
    var stack: [Request] = []
    var running = 0
    var wanted: [ImageID: UInt64] = [:]
    var frame: UInt64 = 0
  }
  private let state = Mutex(State())
  private let deliver: @Sendable (ImageID, Outcome) -> Void

  init(deliver: @escaping @Sendable (ImageID, Outcome) -> Void) { self.deliver = deliver }

  /// Render thread: новый запрос; воркер заводится, если их меньше `workers`.
  func request(_ id: ImageID, source: ImageSource, maxPixel: Int, frame: UInt64) {
    let spawn = state.withLock { s -> Bool in
      s.stack.append(Request(id: id, source: source, maxPixel: maxPixel))
      s.wanted[id] = frame
      guard s.running < DecodeQueue.workers else { return false }
      s.running += 1
      return true
    }
    if spawn { Task.detached(priority: .userInitiated) { self.work() } }
  }

  /// Render thread: картинка всё ещё нужна (resolve по загружающейся).
  func touch(_ id: ImageID, frame: UInt64) {
    state.withLock { s in if s.wanted[id] != nil { s.wanted[id] = frame } }
  }

  /// Render thread: номер строящегося кадра — от него считается свежесть запросов.
  func advance(to frame: UInt64) { state.withLock { $0.frame = frame } }

  /// Store уходит: недекодированное выбросить; воркеры доделают текущий декод и выйдут.
  func cancelAll() {
    state.withLock { s in
      s.stack.removeAll()
      s.wanted.removeAll()
    }
  }

  private func work() {
    while true {
      let next = state.withLock { s -> (Request, Bool)? in
        guard let r = s.stack.popLast() else {
          s.running -= 1
          return nil
        }
        let wanted = s.wanted.removeValue(forKey: r.id) ?? 0
        return (r, s.frame &- wanted < DecodeQueue.staleFrames)
      }
      guard let next else { return }
      let (r, fresh) = next
      // Ключ ImageStore: id с битами анимации и шаблона.
      let animated = r.id & ImagePayload.animatedBit != 0, template = r.id & ImagePayload.templateBit != 0
      deliver(r.id, fresh ? .decoded(ImageDecoder.decode(r.source, maxPixel: r.maxPixel, animated: animated, template: template))
                          : .dropped)
    }
  }
}
