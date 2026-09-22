import Metal
import Synchronization

/// Картинки на render thread (решение 8): по первому запросу — декод в фоне, результат через inbox, в начале
/// следующего кадра — текстура и слот TextureTable. Пока не готово — квад не рисуется. Владеет Renderer.
/// ponytail: без лимита памяти и вытеснения; повторный запрос с бо́льшим maxPixel не передекодирует. Слоты
/// TextureTable (64, общие с атласом глифов) никогда не освобождаются — при исчерпании картинка просто
/// остаётся failed; апгрейд — освобождать слот при вытеснении картинки.
public final class ImageStore: @unchecked Sendable {
  private enum State { case loading, ready(slot: UInt32, size: SIMD2<Float>), failed }
  private var states: [ImageID: State] = [:]                          // только render thread
  private let inbox = Mutex<[(ImageID, DecodedImage?)]>([])          // фоновый декод → render thread
  private let device: MTLDevice
  private let textures: TextureTable

  init(device: MTLDevice, textures: TextureTable) { self.device = device; self.textures = textures }

  /// Слот и размер в px, либо nil (грузится / не декодировалась). Первое обращение запускает декод.
  func resolve(_ id: ImageID, maxPixel: Int) -> (slot: UInt32, size: SIMD2<Float>)? {
    switch states[id] {
    case .ready(let slot, let size): return (slot, size)
    case .loading, .failed: return nil
    case nil:
      states[id] = .loading
      let source = ImageRegistry.shared.source(id)
      // ponytail: один Task.detached на картинку, без ограничения на N одновременных декодов; при росте N —
      // семафор или очередь декода.
      Task.detached(priority: .userInitiated) {
        let decoded = ImageDecoder.decode(source, maxPixel: maxPixel)
        self.inbox.withLock { $0.append((id, decoded)) }
      }
      return nil
    }
  }

  /// Начало кадра: готовые декоды → текстуры. replace(region:) на свежей текстуре — GPU её ещё не видел.
  /// Тихий кадр (пустой inbox) не аллоцирует. Возвращает true, если из inbox что-то забрали (готовое или
  /// неудачное) — по этому флагу SnapshotSource пересобирает кадр даже без изменения generation (иначе
  /// декод, пришедший на статичной сцене, никогда не попадёт на экран).
  @discardableResult
  func drain() -> Bool {
    let ready = inbox.withLock { list -> [(ImageID, DecodedImage?)] in
      if list.isEmpty { return [] }
      let r = list
      list.removeAll()
      return r
    }
    for (id, img) in ready {
      guard let img else { states[id] = .failed; continue }
      let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: img.width, height: img.height, mipmapped: false)
      desc.usage = .shaderRead
      guard let t = device.makeTexture(descriptor: desc) else { states[id] = .failed; continue }
      img.bytes.withUnsafeBytes {
        t.replace(region: MTLRegionMake2D(0, 0, img.width, img.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: img.width * 4)
      }
      guard let slot = textures.tryRegister(t) else { states[id] = .failed; continue }
      states[id] = .ready(slot: slot, size: SIMD2(Float(img.width), Float(img.height)))
    }
    return !ready.isEmpty
  }
}
