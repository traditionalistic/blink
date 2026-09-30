import Dispatch

/// Глобальный актор UI-стадий (спек §3): владеет RenderTree, гоняет layout и snapshot.
/// ponytail: executor — DispatchSerialQueue с QoS userInteractive, а не выделенный тред с
/// THREAD_TIME_CONSTRAINT_POLICY. Поменять, если signposts покажут задержки планирования.
@globalActor public actor UIActor {
  public static let shared = UIActor()
  private static let key = DispatchSpecificKey<Void>()
  private static let queue: DispatchSerialQueue = {
    let q = DispatchSerialQueue(label: "dev.blink.ui", qos: .userInteractive)
    q.setSpecific(key: key, value: ())
    return q
  }()
  public nonisolated var unownedExecutor: UnownedSerialExecutor { Self.queue.asUnownedSerialExecutor() }

  /// Текущий поток исполняет очередь UIActor (onChange @Observable зовётся на потоке, который пишет модель).
  static var isCurrent: Bool { DispatchQueue.getSpecific(key: key) != nil }

  /// Синхронно выполнить UIActor-замыкание на потоке, который уже исполняет очередь UIActor (как MainActor.assumeIsolated).
  /// Actor.assumeIsolated проверяет исполнителя — текущий job или checkIsolated очереди (dispatch_assert_queue) — и
  /// падает не на UIActor; глобальная изоляция не меняет ABI замыкания, поэтому приведение типа — как в stdlib у MainActor.
  static func assumeIsolated(_ operation: @UIActor () -> Void) {
    shared.assumeIsolated { _ in withoutActuallyEscaping(operation) { unsafeBitCast($0, to: (() -> Void).self)() } }
  }
}
