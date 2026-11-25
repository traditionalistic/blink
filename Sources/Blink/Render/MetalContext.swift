import Metal
import Foundation

public enum MetalError: Error, Equatable {
  case noDevice
  case noLibrary
  case noFunction(String)
}

/// Живёт на render thread. Все поля неизменяемы после init, поэтому ссылку можно
/// передавать между тредами; вызывать методы Metal-объектов только с render thread.
public final class MetalContext: @unchecked Sendable {
  public let device: MTLDevice
  public let queue: MTLCommandQueue
  public let library: MTLLibrary

  public init(device: MTLDevice) throws {
    self.device = device
    guard let queue = device.makeCommandQueue() else { throw MetalError.noDevice }
    self.queue = queue
    if let library = try? device.makeDefaultLibrary(bundle: .module) {
      self.library = library
    } else {
      // SwiftPM's native build system bundles the source instead of a metallib.
      guard let url = Bundle.module.url(forResource: "Shaders", withExtension: "metal") else {
        throw MetalError.noLibrary
      }
      let source = try String(contentsOf: url, encoding: .utf8)
      self.library = try device.makeLibrary(source: source, options: nil)
    }
  }

  public static func make() throws -> MetalContext {
    guard let device = MTLCreateSystemDefaultDevice() else { throw MetalError.noDevice }
    return try MetalContext(device: device)
  }
}
