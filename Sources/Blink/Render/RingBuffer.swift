import Metal

/// Кольцо из `slots` буферов shared storage. Только render thread.
final class RingBuffer {
  private var buffers: [MTLBuffer]
  private var index = -1
  private let device: MTLDevice
  private let label: String

  init(device: MTLDevice, label: String, initialLength: Int, slots: Int = 3) {
    self.device = device
    self.label = label
    buffers = (0..<slots).map { i in
      let b = device.makeBuffer(length: max(initialLength, 16), options: .storageModeShared)!
      b.label = "\(label)#\(i)"
      return b
    }
  }

  func next(minimumLength: Int) -> MTLBuffer {
    index = (index + 1) % buffers.count
    if buffers[index].length < minimumLength {
      var len = buffers[index].length
      while len < minimumLength { len *= 2 }
      let b = device.makeBuffer(length: len, options: .storageModeShared)!
      b.label = "\(label)#\(index)"
      buffers[index] = b
    }
    return buffers[index]
  }

  func write<T>(_ items: ContiguousArray<T>) -> MTLBuffer {
    let bytes = items.count * MemoryLayout<T>.stride
    let buf = next(minimumLength: bytes)
    items.withUnsafeBytes { src in
      if let base = src.baseAddress { buf.contents().copyMemory(from: base, byteCount: bytes) }
    }
    return buf
  }

  func write<T>(_ value: T) -> MTLBuffer {
    let buf = next(minimumLength: MemoryLayout<T>.stride)
    withUnsafeBytes(of: value) { buf.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return buf
  }
}
