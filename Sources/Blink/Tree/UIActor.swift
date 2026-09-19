import Dispatch

/// Глобальный актор UI-стадий (спек §3): владеет RenderTree, гоняет layout и snapshot.
/// ponytail: executor — DispatchSerialQueue с QoS userInteractive, а не выделенный тред с
/// THREAD_TIME_CONSTRAINT_POLICY. Поменять, если signposts покажут задержки планирования.
@globalActor public actor UIActor {
  public static let shared = UIActor()
  private static let queue = DispatchSerialQueue(label: "dev.blink.ui", qos: .userInteractive)
  public nonisolated var unownedExecutor: UnownedSerialExecutor { Self.queue.asUnownedSerialExecutor() }
}
