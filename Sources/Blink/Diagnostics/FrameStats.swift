import Synchronization

/// Кольцо последних `window` замеров на стадию плюс монотонные счётчики кадров. Чистый value-тип.
public struct FrameStats: Sendable {
  public static let window = 120
  public enum Stage: Int, CaseIterable, Sendable { case build, layout, snapshot, encode, present, animate
    /// Время command buffer'а на GPU (`gpuEndTime - gpuStartTime`), пишет completion-обработчик `FrameLoop`.
    case gpu
    /// Хоп на UIActor: от вызова хука кадра на render thread до начала vsync-commit'а (решение 1 плана 23). Пишет
    /// только vsync-commit.
    case hop
  }

  private var samples: [[Double]] = Array(repeating: Array(repeating: 0, count: FrameStats.window), count: Stage.allCases.count)
  private var counts: [Int] = Array(repeating: 0, count: Stage.allCases.count)
  private var frameTimes: [Double] = Array(repeating: 0, count: FrameStats.window)
  /// Кадров отдано на показ (`frameCompleted` после commit), не подтверждение показа; окно fps его не режет.
  public private(set) var presentedCount = 0
  /// Подтверждений нативного показа (`presentedTime != 0`), только при `FrameLoop.measuresPresentation`.
  /// Неполный счётчик: отсутствие timestamp не доказывает невидимость. На симуляторе всегда 0.
  public private(set) var displayedCount = 0
  /// Последний подтверждённый нативный показ в шкале CACurrentMediaTime; 0 — подтверждений нет.
  /// При недоступных timestamp не отражает последний видимый кадр.
  public private(set) var lastDisplayedTime = 0.0
  /// Presented-колбэков без timestamp (`presentedTime == 0`), только при `FrameLoop.measuresPresentation`.
  /// Это отсутствие подтверждения, не доказательство выброшенного или позднего кадра.
  public private(set) var unconfirmedCount = 0
  /// Колбэков display link'а — и тех, где кадр не строился (пробуждения в покое).
  public internal(set) var callbackCount = 0
  /// Колбэков, под время которых хук на прошлом колбэке заказал кадр, а commit под это время не отметился
  /// (`SnapshotSource.nextFrame`): UIActor не успел к дедлайну.
  public internal(set) var missedCount = 0
  /// Подтверждённых показов позже target + полпериода (`framePresented`); считается, только пока
  /// `FrameLoop.measuresPresentation`. Без timestamp опоздание неизвестно.
  public private(set) var lateCount = 0

  public init() {}

  public mutating func record(_ stage: Stage, seconds: Double) {
    let s = stage.rawValue
    samples[s][counts[s] % FrameStats.window] = seconds
    counts[s] += 1
  }

  public mutating func frameCompleted(at time: Double) {
    frameTimes[presentedCount % FrameStats.window] = time
    presentedCount += 1
  }

  /// Presented-обработчик drawable'а: нулевой timestamp — только отсутствие подтверждения;
  /// ненулевой позже `target` больше чем на полпериода — подтверждённый поздний показ.
  mutating func framePresented(at presentedTime: Double, target: Double, interval: Double) {
    guard presentedTime != 0 else { unconfirmedCount += 1; return }
    displayedCount += 1
    lastDisplayedTime = max(lastDisplayedTime, presentedTime)
    if presentedTime > target + 0.5 * interval { lateCount += 1 }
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

  /// Наибольший замер стадии в окне.
  public func maximum(_ stage: Stage) -> Double {
    samples[stage.rawValue][0..<min(counts[stage.rawValue], FrameStats.window)].max() ?? 0
  }

  /// Когда отдан на показ последний кадр (`frameCompleted`), 0 — кадров не было: задержка пробуждения (решение 5 плана 23).
  var lastFrameTime: Double { presentedCount > 0 ? frameTimes[(presentedCount - 1) % FrameStats.window] : 0 }

  /// Скользящая частота отдачи последних `window` кадров (`frameCompleted`), не фактического показа.
  public var fps: Double {
    let n = min(presentedCount, FrameStats.window)
    guard n >= 2 else { return 0 }
    let newest = frameTimes[(presentedCount - 1) % FrameStats.window]
    let oldest = frameTimes[(presentedCount - n) % FrameStats.window]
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

/// Общий замок статистики render-стороны: FrameLoop, completion- и presented-обработчики drawable'а и
/// `SnapshotSource.nextFrame` (через `FrameContext.stats`).
final class StatsBox: Sendable { let lock = Mutex(FrameStats()) }
