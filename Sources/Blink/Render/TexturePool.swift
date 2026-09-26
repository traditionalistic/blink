import Metal

/// Offscreen-текстуры слоёв кадра (решение 4 плана 12). Только render thread. Текстура занята до конца encode кадра
/// (`endFrame`) и в следующем кадре снова свободна: GPU-зависимости между кадрами Metal отслеживает сам (hazard tracking
/// текстур по умолчанию), в отличие от shared-буферов, которые пишет CPU (RingBuffer); командный буфер держит свои
/// ресурсы, так что освобождение из пула безопасно. Стороны кратны 64 px: слой, меняющий размер под анимацией, не
/// аллоцирует каждый кадр; выдаётся наименьшая подходящая. Не нужная idleFrames кадров — освобождается.
final class TexturePool {
  struct Target {
    let color: MTLTexture
    let depth: MTLTexture?
  }
  private struct Entry {
    let color: MTLTexture
    var depth: MTLTexture?
    var busy: Bool
    var lastUsed: UInt64
  }
  static let idleFrames: UInt64 = 120
  private let device: MTLDevice
  private var entries: ContiguousArray<Entry> = []
  private var frame: UInt64 = 0

  init(device: MTLDevice) { self.device = device }

  var count: Int { entries.count }

  static func bucket(_ v: Int) -> Int { max(64, (v + 63) / 64 * 64) }

  /// Свободная текстура не меньше width×height (bgra8, renderTarget + shaderRead, private); depth — с depth-текстурой
  /// той же стороны (memoryless на Apple GPU) для проходов с rect'ами.
  func acquire(width: Int, height: Int, depth: Bool) -> Target {
    var best = -1
    var i = 0
    while i < entries.count {
      let c = entries[i].color
      if !entries[i].busy, c.width >= width, c.height >= height,
         best < 0 || c.width * c.height < entries[best].color.width * entries[best].color.height {
        best = i
      }
      i += 1
    }
    if best < 0 {
      let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: Self.bucket(width),
                                                       height: Self.bucket(height), mipmapped: false)
      d.usage = [.renderTarget, .shaderRead]
      d.storageMode = .private
      entries.append(Entry(color: device.makeTexture(descriptor: d)!, depth: nil, busy: false, lastUsed: frame))
      best = entries.count - 1
    }
    if depth, entries[best].depth == nil {
      let c = entries[best].color
      let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.depthFormat, width: c.width, height: c.height,
                                                       mipmapped: false)
      d.usage = .renderTarget
      d.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
      entries[best].depth = device.makeTexture(descriptor: d)!
    }
    entries[best].busy = true
    entries[best].lastUsed = frame
    return Target(color: entries[best].color, depth: entries[best].depth)
  }

  /// Конец кадра: всё снова свободно; не нужные idleFrames кадров — освобождаются.
  func endFrame() {
    frame &+= 1
    var i = 0
    while i < entries.count {
      if frame &- entries[i].lastUsed > Self.idleFrames {
        entries.remove(at: i)
      } else {
        entries[i].busy = false
        i += 1
      }
    }
  }
}
