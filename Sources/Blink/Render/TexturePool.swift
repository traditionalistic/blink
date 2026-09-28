import Metal

/// Offscreen-текстуры слоёв кадра (решение 4 плана 12). Только render thread. Текстура занята до конца encode кадра
/// (`endFrame`) и в следующем кадре снова свободна: GPU-зависимости между кадрами Metal отслеживает сам (hazard tracking
/// текстур по умолчанию), в отличие от shared-буферов, которые пишет CPU (RingBuffer); командный буфер держит свои
/// ресурсы, так что освобождение из пула безопасно. Стороны кратны 64 px (кроме точных — `exact`): слой, меняющий размер
/// под анимацией, не аллоцирует каждый кадр; выдаётся наименьшая подходящая. Не нужная idleFrames кадров — освобождается.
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
  /// ponytail (M10b финальной волны плана 12): потолок по количеству записей, не по байтам — самый простой предохранитель
  /// от неограниченного роста пула (сцена с быстро меняющимся числом слоёв разных размеров). Выселение — на `endFrame`,
  /// то есть только у отрисованных кадров: статичная сцена без рисования держит свои текстуры до следующего кадра, даже
  /// если их больше maxEntries. Апгрейд-путь — бюджет в байтах текстур вместо числа записей.
  static let maxEntries = 64
  private let device: MTLDevice
  private var entries: ContiguousArray<Entry> = []
  private var frame: UInt64 = 0

  init(device: MTLDevice) { self.device = device }

  var count: Int { entries.count }

  static func bucket(_ v: Int) -> Int { max(64, (v + 63) / 64 * 64) }

  /// Свободная текстура не меньше width×height (bgra8, renderTarget + shaderRead, private); depth — с depth-текстурой
  /// той же стороны (memoryless на Apple GPU) для проходов с rect'ами. exact — ровно width×height, без округления до 64:
  /// функция эффекта слоя (решение 2 плана 20) читает текстуру по uv [0, 1] целиком.
  /// ponytail: точная текстура — своя на каждый размер: эффект под анимацией размера или масштаба аллоцирует текстуру на
  /// кадр (до maxEntries, выселение по idleFrames). Апгрейд — текстура с запасом и карта uv в `BlinkLayerEffect`.
  func acquire(width: Int, height: Int, depth: Bool, exact: Bool = false) -> Target {
    var best = -1
    var i = 0
    while i < entries.count {
      let c = entries[i].color
      if !entries[i].busy, exact ? c.width == width && c.height == height : c.width >= width && c.height >= height,
         best < 0 || c.width * c.height < entries[best].color.width * entries[best].color.height {
        best = i
      }
      i += 1
    }
    if best < 0 {
      let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat,
                                                       width: exact ? width : Self.bucket(width),
                                                       height: exact ? height : Self.bucket(height), mipmapped: false)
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

  /// Конец кадра: всё снова свободно; не нужные idleFrames кадров — освобождаются, а если записей всё равно больше
  /// maxEntries (решение M10b финальной волны плана 12) — вытесняются наименее недавно использованные, до потолка.
  /// Все записи после цикла выше не busy — можно вытеснять любую.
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
    while entries.count > Self.maxEntries {
      var worst = 0
      var j = 1
      while j < entries.count {
        if entries[j].lastUsed < entries[worst].lastUsed { worst = j }
        j += 1
      }
      entries.remove(at: worst)
    }
  }
}
