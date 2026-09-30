import Testing
@testable import Blink

@Test func frameStatsAverageP99AndFps() {
  var s = FrameStats()
  for i in 0..<100 { s.record(.encode, seconds: Double(i + 1) / 1000) }   // 1…100 ms
  #expect(abs(s.average(.encode) - 0.0505) < 1e-9)
  #expect(s.p99(.encode) == 0.099)   // nearest-rank: ceil(100 * 0.99) = 99-й элемент
  for i in 0..<10 { s.frameCompleted(at: Double(i) / 120) }
  #expect(abs(s.fps - 120) < 0.01)
}

@Test func frameStatsRingDropsOldSamples() {
  var s = FrameStats()
  for _ in 0..<FrameStats.window { s.record(.build, seconds: 1) }
  s.record(.build, seconds: 0)
  #expect(s.average(.build) < 1)
  #expect(s.p99(.build) == 1)
}

@Test func fpsIsZeroWhenTimestampsDoNotAdvance() {
  var s = FrameStats()
  s.frameCompleted(at: 1)
  s.frameCompleted(at: 1)
  #expect(s.fps == 0)
}

@Test func gpuLoadIsGpuTimeOverFramePeriod() {
  var s = FrameStats()
  #expect(s.gpuLoad == 0)
  for i in 0..<10 { s.record(.gpu, seconds: 0.004); s.frameCompleted(at: Double(i) * 0.008) }   // 4 мс на GPU при кадрах через 8 мс
  #expect(abs(s.gpuLoad - 0.5) < 1e-9)
  for _ in 0..<FrameStats.window { s.record(.gpu, seconds: 0.020) }
  #expect(s.gpuLoad == 1)   // не выше 1
}
