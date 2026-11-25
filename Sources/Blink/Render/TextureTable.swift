import Metal

/// Слоты текстур render thread. Устройства Metal 3 читают их через argument buffer.
public final class TextureTable: @unchecked Sendable {
  // ponytail: 256 слотов; поднять или сделать страницы, когда упрёмся. Обязан совпадать с MSL
  // `kTextureSlots` в Shaders.metal (используется и в размере array<texture2d<float>, kTextureSlots>, и в
  // клампе quad_fragment: `min(q.slot & 0x7FFFFFFFu, kTextureSlots - 1u)` — рассинхрон с capacity даёт не «безопасный
  // no-op», а либо чужую картинку, либо чтение gpuResourceID вытесненного слота). Пункт 7 фикс-волны: 64
  // было реально достижимо обычным List — 3-экранное окно строк 44pt держит ~64 картинки одновременно, все
  // нужны прошлым кадром → нечего вытеснять → голодание и лишний повторный декод.
  public static let capacity = 256
  private var textures: [MTLTexture?] = Array(repeating: nil, count: TextureTable.capacity)
  private var free: [UInt32] = (0..<UInt32(TextureTable.capacity)).reversed()
  /// Один shared буфер без версий: запись в слот на лету безопасна, потому что слот либо новый, либо отставлен
  /// на reuseDelay кадров (`retire`), и кадры в полёте его не читают.
  private let buffer: MTLBuffer?
  var isBindless: Bool { buffer != nil }

  /// Кадров в полёте ≤ 3, и FrameLoop строит кадр до ожидания семафора: слот, отставленный при сборке кадра N,
  /// снова свободен при сборке кадра N + reuseDelay — кадры, которые могли его читать, к этому времени завершены.
  public static let reuseDelay: UInt64 = 4
  /// Отставленные слоты с их текстурами: запись argument buffer'а и сама текстура нужны кадрам в полёте.
  private var retired: ContiguousArray<(slot: UInt32, frame: UInt64, texture: MTLTexture)> = []

  init(device: MTLDevice) {
    if device.supportsFamily(.metal3), device.argumentBuffersSupport == .tier2 {
      buffer = device.makeBuffer(length: TextureTable.capacity * MemoryLayout<MTLResourceID>.stride, options: .storageModeShared)
      buffer?.label = "textureTable"
    } else {
      buffer = nil
    }
  }

  public func register(_ texture: MTLTexture) -> UInt32 {
    guard let slot = tryRegister(texture) else { fatalError("TextureTable: превышен лимит \(TextureTable.capacity) текстур") }
    return slot
  }

  /// Как `register`, но nil вместо fatalError при исчерпании слотов — для вызывающих, которые сами решают,
  /// что делать при переполнении (например, ImageStore сбрасывает состояние картинки и запросит её заново позже).
  public func tryRegister(_ texture: MTLTexture) -> UInt32? {
    guard let slot = free.popLast() else { return nil }
    textures[Int(slot)] = texture
    if let buffer {
      buffer.contents().assumingMemoryBound(to: MTLResourceID.self)[Int(slot)] = texture.gpuResourceID
    }
    return slot
  }

  /// Освободить слот не сразу (решение 10 плана 5). bind больше не делает useResource для него: строящийся кадр эту
  /// текстуру не рисует; текстура живёт в `retired`, пока слот не вернётся.
  public func retire(_ slot: UInt32, frame: UInt64) {
    guard let t = textures[Int(slot)] else { return }
    textures[Int(slot)] = nil
    retired.append((slot, frame, t))
  }

  /// Начало сборки кадра `frame`: слоты, отставленные reuseDelay и больше кадров назад, снова свободны.
  public func recycle(frame: UInt64) {
    var i = 0
    while i < retired.count {
      if frame &- retired[i].frame >= TextureTable.reuseDelay {
        free.append(retired[i].slot)
        retired.remove(at: i)
      } else {
        i += 1
      }
    }
  }

  public var freeSlots: Int { free.count }
  /// Свободные и возвращающиеся: столько слотов будет через reuseDelay кадров, если ничего не регистрировать.
  public var availableSlots: Int { free.count + retired.count }

  func texture(at slot: UInt32) -> MTLTexture? {
    guard slot < UInt32(Self.capacity) else { return nil }
    return textures[Int(slot)]
  }

  func bind(_ enc: MTLRenderCommandEncoder) {
    guard let buffer else { return }
    enc.setFragmentBuffer(buffer, offset: 0, index: 2)
    for case let t? in textures { enc.useResource(t, usage: .read, stages: .fragment) }
  }
}
