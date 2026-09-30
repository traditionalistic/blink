import Testing
import Darwin
import Metal
@testable import Blink

@Test func cpuPercentIsZeroFirstThenGrowsUnderLoad() {
  let sampler = ResourceSampler()
  #expect(sampler.sample().cpuPercent == 0)
  var x = 0.0
  let end = ContinuousClock.now + .milliseconds(250)
  while ContinuousClock.now < end { x += 1 }   // занимаем текущее ядро
  #expect(x > 0)
  #expect(sampler.sample().cpuPercent >= 50)
}

@Test func footprintGrowsAfterTouching64MB() {
  let sampler = ResourceSampler()
  let before = sampler.sample().footprintBytes
  let n = 64 << 20
  let p = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
  defer { p.deallocate() }
  memset(p, 1, n)
  let after = sampler.sample().footprintBytes
  #expect(after >= before + 48 << 20)
}

// Симулятор iOS всегда отдаёт currentAllocatedSize == 0 (в оверлее там «vram 0 MB»): проверяем на Mac и устройстве.
#if targetEnvironment(simulator)
private let realGPUAccounting = false
#else
private let realGPUAccounting = true
#endif

@Test(.enabled(if: realGPUAccounting)) func gpuAllocatedGrowsAfter16MBBuffer() throws {
  let device = try #require(MTLCreateSystemDefaultDevice())
  let sampler = ResourceSampler(device: device)
  let before = sampler.sample().gpuAllocatedBytes
  let buffer = try #require(device.makeBuffer(length: 16 << 20, options: .storageModeShared))
  let after = sampler.sample().gpuAllocatedBytes
  #expect(after >= before + 16 << 20)
  #expect(buffer.length == 16 << 20)
  #expect(ResourceSampler().sample().gpuAllocatedBytes == 0)   // без устройства — 0
}
