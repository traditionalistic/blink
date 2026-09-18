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
    guard let library = try? device.makeDefaultLibrary(bundle: .module) else { throw MetalError.noLibrary }
    self.library = library
  }

  public static func make() throws -> MetalContext {
    guard let device = MTLCreateSystemDefaultDevice() else { throw MetalError.noDevice }
    return try MetalContext(device: device)
  }
}
