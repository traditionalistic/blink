import Testing
import Darwin
import Metal
@testable import Blink

/// CPU процесса и footprint читают общие счётчики: тесты набора идут по очереди, чтобы не мешать друг другу.
@Suite(.serialized) struct ResourceUsageTests {
  private func threadCPUSeconds() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

  @Test func cpuPercentIsZeroFirstThenTracksBusyThread() {
    let sampler = ResourceSampler()
    #expect(sampler.sample().cpuPercent == 0)
    // Крутим 200 мс CPU-времени своего треда (а не стены): на нагруженной машине поток может не получить ядро, и
    // ожидание считаем по тому, сколько он реально отработал.
    let (cpu0, wall0) = (threadCPUSeconds(), ContinuousClock.now)
    var x = 0.0
    while threadCPUSeconds() - cpu0 < 0.2 { x += 1 }
    let wall = wall0.duration(to: .now).components
    let wallSeconds = Double(wall.seconds) + Double(wall.attoseconds) / 1e18
    let expected = (threadCPUSeconds() - cpu0) / wallSeconds * 100   // % ядра, которое реально заняли
    #expect(x > 0)
    #expect(expected > 0)
    #expect(sampler.sample().cpuPercent >= expected * 0.5)   // процесс ≥ нашего треда; запас на разбег окон замеров
  }

  @Test func footprintGrowsAfterTouching128MB() {
    let sampler = ResourceSampler()
    let before = sampler.sample().footprintBytes
    let n = 128 << 20   // с запасом: параллельные наборы других тестов освобождают память в то же время
    let p = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
    defer { p.deallocate() }
    memset(p, 1, n)
    let after = sampler.sample().footprintBytes
    #expect(after >= before + 32 << 20)
  }

  @Test func withoutDeviceGPUAllocatedIsZero() {
    #expect(ResourceSampler().sample().gpuAllocatedBytes == 0)
  }

  // Симулятор iOS всегда отдаёт currentAllocatedSize == 0 (в оверлее там «vram 0 MB»): проверяем на Mac и устройстве.
  #if targetEnvironment(simulator)
  static let realGPUAccounting = false
  #else
  static let realGPUAccounting = true
  #endif

  @Test(.enabled(if: ResourceUsageTests.realGPUAccounting)) func gpuAllocatedGrowsAfter16MBBuffer() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let sampler = ResourceSampler(device: device)
    let before = sampler.sample().gpuAllocatedBytes
    let buffer = try #require(device.makeBuffer(length: 16 << 20, options: .storageModeShared))
    let after = sampler.sample().gpuAllocatedBytes
    #expect(after >= before + 16 << 20)
    #expect(buffer.length == 16 << 20)
  }
}
