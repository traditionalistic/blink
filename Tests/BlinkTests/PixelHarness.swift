import Metal
@testable import Blink

struct Pixels {
  let width: Int, height: Int, bytes: [UInt8]   // BGRA
  subscript(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    let i = (y * width + x) * 4
    return (bytes[i + 2], bytes[i + 1], bytes[i], bytes[i + 3])
  }
}

enum PixelHarness {
  /// bgra: premultiplied, width*height*4 байт.
  static func makeTexture(_ device: MTLDevice, width: Int, height: Int, bgra: [UInt8]) -> MTLTexture {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    desc.usage = .shaderRead
    let t = device.makeTexture(descriptor: desc)!
    bgra.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
    return t
  }

  static func render(size: (Int, Int), scale: Float = 1, clear: RGBA = .black,
                     renderer: Renderer? = nil,
                     _ build: (inout DisplayList) -> Void) throws -> Pixels {
    let ctx = try renderer?.context ?? MetalContext.make()
    let renderer = try renderer ?? Renderer(context: ctx)
    var list = DisplayList()
    build(&list)
    var frame = FrameBatches()
    BatchBuilder.build(list, into: &frame)
    return render(frame, size: size, scale: scale, clear: clear, renderer: renderer)
  }

  /// Готовые батчи — например, кадр, собранный `SnapshotSource.nextFrame`.
  static func render(_ frame: FrameBatches, size: (Int, Int), scale: Float = 1, clear: RGBA = .black,
                     renderer: Renderer) -> Pixels {
    let ctx = renderer.context
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: size.0, height: size.1, mipmapped: false)
    desc.usage = [.renderTarget, .shaderRead]
    desc.storageMode = .shared
    let target = ctx.device.makeTexture(descriptor: desc)!
    let cb = ctx.queue.makeCommandBuffer()!
    renderer.encode(frame, uniforms: Uniforms(viewport: SIMD2(Float(size.0) / scale, Float(size.1) / scale), scale: scale),
                    into: cb, target: target, clear: clear)
    cb.commit()
    cb.waitUntilCompleted()

    var bytes = [UInt8](repeating: 0, count: size.0 * size.1 * 4)
    bytes.withUnsafeMutableBytes {
      target.getBytes($0.baseAddress!, bytesPerRow: size.0 * 4, from: MTLRegionMake2D(0, 0, size.0, size.1), mipmapLevel: 0)
    }
    return Pixels(width: size.0, height: size.1, bytes: bytes)
  }
}

/// `a` проверяется только когда задан: большинство тестов про цвет, а не про альфу таргета.
func near(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8), _ r: Int, _ g: Int, _ b: Int,
          a: Int? = nil, tol: Int = 2) -> Bool {
  abs(Int(p.r) - r) <= tol && abs(Int(p.g) - g) <= tol && abs(Int(p.b) - b) <= tol
    && (a.map { abs(Int(p.a) - $0) <= tol } ?? true)
}
