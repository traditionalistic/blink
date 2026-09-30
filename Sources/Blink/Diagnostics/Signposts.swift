import os

public enum Signposts {
  public static let log = OSLog(subsystem: "dev.blink", category: .pointsOfInterest)
  /// Разовые сообщения, а не интервалы: исчерпание ресурса и прочее, что иначе тихо деградирует.
  public static let diagnostics = Logger(subsystem: "dev.blink", category: "diagnostics")

  /// Имя вместо аргумента: варианты os_signpost с форматом собирают va_list и аллоцируют.
  private static func name(_ s: FrameStats.Stage) -> StaticString {
    switch s {
    case .build: "build"
    case .layout: "layout"
    case .snapshot: "snapshot"
    case .encode: "encode"
    case .present: "present"
    case .animate: "animate"
    case .gpu: "gpu"
    case .hop: "hop"
    }
  }

  @inline(__always)
  public static func interval<T>(_ stage: FrameStats.Stage, _ body: () -> T) -> T {
    let id = OSSignpostID(log: log)
    let n = name(stage)
    os_signpost(.begin, log: log, name: n, signpostID: id)
    defer { os_signpost(.end, log: log, name: n, signpostID: id) }
    return body()
  }
}
