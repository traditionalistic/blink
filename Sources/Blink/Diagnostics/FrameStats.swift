/// Кольцо последних `window` замеров на стадию. Чистый value-тип.
public struct FrameStats: Sendable {
  public static let window = 120
  public enum Stage: Int, CaseIterable, Sendable { case build, layout, snapshot, encode, present, animate
    /// Время command buffer'а на GPU (`gpuEndTime - gpuStartTime`), пишет completion-обработчик `FrameLoop`.
    case gpu
  }

  private var samples: [[Double]] = Array(repeating: Array(repeating: 0, count: FrameStats.window), count: Stage.allCases.count)
  private var counts: [Int] = Array(repeating: 0, count: Stage.allCases.count)
  private var frameTimes: [Double] = Array(repeating: 0, count: FrameStats.window)
  private var frameCount = 0

  public init() {}

  public mutating func record(_ stage: Stage, seconds: Double) {
    let s = stage.rawValue
    samples[s][counts[s] % FrameStats.window] = seconds
    counts[s] += 1
  }

  public mutating func frameCompleted(at time: Double) {
    frameTimes[frameCount % FrameStats.window] = time
    frameCount += 1
  }

  public func average(_ stage: Stage) -> Double {
    let n = min(counts[stage.rawValue], FrameStats.window)
    guard n > 0 else { return 0 }
    return samples[stage.rawValue][0..<n].reduce(0, +) / Double(n)
  }

  public func p99(_ stage: Stage) -> Double {
    let n = min(counts[stage.rawValue], FrameStats.window)
    guard n > 0 else { return 0 }
    let sorted = samples[stage.rawValue][0..<n].sorted()   // 120 элементов, не горячий путь: вызывается для оверлея 4 раза в секунду
    return sorted[min(n - 1, Int((Double(n) * 0.99).rounded(.up)) - 1)]
  }

  public var fps: Double {
    let n = min(frameCount, FrameStats.window)
    guard n >= 2 else { return 0 }
    let newest = frameTimes[(frameCount - 1) % FrameStats.window]
    let oldest = frameTimes[(frameCount - n) % FrameStats.window]
    guard newest > oldest else { return 0 }   // два кадра с одним timestamp дали бы inf
    return Double(n - 1) / (newest - oldest)
  }
}

extension FrameStats {
  /// Доля времени, занятая GPU нашими command buffer'ами, 0…1: среднее `.gpu` / средний период кадра.
  /// Общесистемной загрузки iOS приложению не отдаёт, это загрузка только своей работой.
  public var gpuLoad: Double {
    let f = fps
    return f > 0 ? min(1, average(.gpu) * f) : 0
  }
}
