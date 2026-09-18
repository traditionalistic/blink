import Metal

/// Argument buffer с массивом текстур (Metal 3, `MTLResourceID`). Только render thread.
public final class TextureTable: @unchecked Sendable {
  public static let capacity = 64   // ponytail: 64 слота; поднять или сделать страницы, когда упрёмся
  private var textures: [MTLTexture?] = Array(repeating: nil, count: TextureTable.capacity)
  private var free: [UInt32] = (0..<UInt32(TextureTable.capacity)).reversed()
  // ponytail: один shared буфер без версий. unregister + register того же слота при кадре в полёте (≤3)
  // может подсунуть старому кадру новую текстуру. Пока слоты не переиспользуются на лету; в подпроекте
  // «Текст» отложить освобождение слота на `slots` кадров или сделать кольцо буферов.
  let buffer: MTLBuffer

  init(device: MTLDevice) {
    buffer = device.makeBuffer(length: TextureTable.capacity * MemoryLayout<MTLResourceID>.stride, options: .storageModeShared)!
    buffer.label = "textureTable"
  }

  public func register(_ texture: MTLTexture) -> UInt32 {
    guard let slot = free.popLast() else { fatalError("TextureTable: превышен лимит \(TextureTable.capacity) текстур") }
    textures[Int(slot)] = texture
    buffer.contents().assumingMemoryBound(to: MTLResourceID.self)[Int(slot)] = texture.gpuResourceID
    return slot
  }

  public func unregister(_ slot: UInt32) {
    textures[Int(slot)] = nil
    free.append(slot)
  }

  func bind(_ enc: MTLRenderCommandEncoder) {
    enc.setFragmentBuffer(buffer, offset: 0, index: 2)
    for case let t? in textures { enc.useResource(t, usage: .read, stages: .fragment) }
  }
}
