import os

public enum Signposts {
  public static let log = OSLog(subsystem: "dev.blink", category: .pointsOfInterest)

  @inline(__always)
  public static func interval<T>(_ stage: FrameStats.Stage, _ body: () -> T) -> T {
    let id = OSSignpostID(log: log)
    os_signpost(.begin, log: log, name: "stage", signpostID: id, "%d", stage.rawValue)
    defer { os_signpost(.end, log: log, name: "stage", signpostID: id) }
    return body()
  }
}
