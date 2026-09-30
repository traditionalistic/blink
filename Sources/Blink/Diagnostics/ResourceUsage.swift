import Darwin
import Metal
#if os(iOS)
import os
#endif

/// Снимок ресурсов процесса для оверлея демо.
public struct ResourceUsage: Sendable {
  /// Загрузка процесса в процентах одного ядра (200 = два ядра заняты целиком); первый `sample()` — 0.
  public var cpuPercent: Double
  /// `phys_footprint` — цифра из Xcode и порог jetsam.
  public var footprintBytes: UInt64
  /// Сколько ещё можно занять до jetsam (`os_proc_available_memory`); на Mac — 0.
  public var availableBytes: UInt64
  /// `MTLDevice.currentAllocatedSize`: память Metal (буферы, текстуры, атлас).
  public var gpuAllocatedBytes: UInt64
}

/// Считает `ResourceUsage`; хранит прошлую точку для Δ CPU. Владелец — один поток (main), не `Sendable`.
/// Не аллоцирует на вызове. Общесистемной загрузки GPU приложению iOS не даёт — её считает `FrameStats.gpuLoad`.
public final class ResourceSampler {
  private let device: MTLDevice?
  private var lastCPU = 0.0
  private var lastWall = 0.0

  public init(device: MTLDevice? = nil) { self.device = device }

  public func sample() -> ResourceUsage {
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    let cpu = Self.seconds(ru.ru_utime) + Self.seconds(ru.ru_stime)
    let wall = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
    let percent = lastWall > 0 && wall > lastWall ? (cpu - lastCPU) / (wall - lastWall) * 100 : 0
    lastCPU = cpu; lastWall = wall

    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    #if os(iOS)
    let available = UInt64(os_proc_available_memory())
    #else
    let available: UInt64 = 0
    #endif
    return ResourceUsage(cpuPercent: percent, footprintBytes: kr == KERN_SUCCESS ? info.phys_footprint : 0,
                         availableBytes: available, gpuAllocatedBytes: UInt64(device?.currentAllocatedSize ?? 0))
  }

  private static func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
}
