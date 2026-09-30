import XCTest
import Metal
@testable import Blink

/// Воспроизводимость: сцена должна быть одной и той же от прогона к прогону.
private struct LCG: RandomNumberGenerator {
  var s: UInt64
  mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s }
}

final class EncodeBenchmark: XCTestCase {
  static func stressList(count: Int) -> DisplayList {
    var list = DisplayList()
    var rng = LCG(s: 42)
    for i in 0..<count {
      let x = Float.random(in: 0..<1000, using: &rng), y = Float.random(in: 0..<2000, using: &rng)
      let rounded = i % 4 == 0
      list.addRect(RectInstance(origin: SIMD2(x, y), size: SIMD2(40, 40),
                                radii: rounded ? SIMD4(repeating: 6) : .zero,
                                color0: SIMD4(Float(i % 7) / 7, 0.5, 0.2, rounded ? 0.8 : 1)))
    }
    return list
  }

  func testBatchBuild20k() {
    let list = Self.stressList(count: 20_000)
    var out = FrameBatches()
    BatchBuilder.build(list, into: &out)   // прогрев, выделяет capacity
    measure { BatchBuilder.build(list, into: &out) }
  }

  func testResourceSample() throws {
    let sampler = ResourceSampler(device: try MetalContext.make().device)
    _ = sampler.sample()   // прогрев
    var last = sampler.sample()
    var allocs = 0
    let t0 = ContinuousClock.now
    for _ in 0..<1000 { allocs += MallocCounter.mallocs { last = sampler.sample() } }
    let d = (ContinuousClock.now - t0).components
    let perCall = (Double(d.seconds) + Double(d.attoseconds) / 1e18) / 1000
    print("resource sample: allocs \(allocs), \(perCall * 1e6) us, mem \(last.footprintBytes >> 20) MB")
    XCTAssertEqual(allocs, 0, "ResourceSampler.sample аллоцирует")
  }

  func testEncode20k() throws {
    let ctx = try MetalContext.make()
    let renderer = try Renderer(context: ctx)
    let list = Self.stressList(count: 20_000)
    var frame = FrameBatches()
    BatchBuilder.build(list, into: &frame)
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: 1179, height: 2556, mipmapped: false)
    desc.usage = .renderTarget; desc.storageMode = .private
    let target = ctx.device.makeTexture(descriptor: desc)!
    let uniforms = Uniforms(viewport: SIMD2(393, 852), scale: 3)

    var cpu: [Double] = [], gpu: [Double] = []
    for _ in 0..<30 {
      let cb = ctx.queue.makeCommandBuffer()!
      let t0 = ContinuousClock.now
      renderer.encode(frame, uniforms: uniforms, into: cb, target: target, clear: .black)
      cb.commit()
      let d = (ContinuousClock.now - t0).components
      cpu.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
      cb.waitUntilCompleted()
      gpu.append(cb.gpuEndTime - cb.gpuStartTime)
    }
    let cpuMed = cpu.sorted()[15], gpuMed = gpu.sorted()[15]
    print("encode 20k: cpu \(cpuMed * 1000) ms, gpu \(gpuMed * 1000) ms")
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(cpuMed, 0.003, "encode CPU > 3 ms")
    XCTAssertLessThan(gpuMed, 0.006, "GPU > 6 ms")
    #endif
  }
}
