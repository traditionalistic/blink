import Darwin
import Synchronization

/// Считает malloc/realloc на текущем треде через хук libmalloc `malloc_logger` (тот же, что у MallocStackLogging).
/// Другие треды процесса фильтруются по pthread_self — или считаются все (`allThreads`: путь через несколько тредов,
/// тогда в счёт попадает и фоновый шум процесса).
/// ponytail: состояние глобальное и без замка, поэтому счётчик не реентерабелен — звать только из XCTest, где
/// тесты последовательны. Параллельный Swift Testing трогать его не должен; понадобится — заводить TLS-слот.
enum MallocCounter {
  private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
  /// Счёт — атомик: с `allThreads` хук зовут несколько тредов сразу.
  private struct State: ~Copyable { let count = Atomic<Int>(0); var thread: pthread_t?; var all = false }

  // nonisolated(unsafe) — хук libmalloc это C-указатель без контекста, состояние может быть только глобальным.
  // Состояние лежит за сырым указателем, а не в `static var`: пока хук стоит, его зовут ВСЕ треды процесса, а
  // запись в изменяемую глобаль Swift идёт через swift_beginAccess → ленивый TLS → malloc → снова хук → рекурсия
  // до переполнения стека. Чтение `static let` и адресатор `pointee` такого вызова не делают.
  nonisolated(unsafe) private static let state: UnsafeMutablePointer<State> = {
    let p = UnsafeMutablePointer<State>.allocate(capacity: 1)
    p.initialize(to: State())
    return p
  }()
  nonisolated(unsafe) private static let hook: UnsafeMutablePointer<Logger?> =
    dlsym(dlopen(nil, RTLD_NOW), "malloc_logger")!.assumingMemoryBound(to: Logger?.self)

  /// Сколько аллокаций сделал `body` на вызывающем треде (`allThreads` — на всех тредах процесса за время `body`).
  static func mallocs(allThreads: Bool = false, in body: () -> Void) -> Int {
    let s = state                 // до установки хука: ленивая инициализация глобали сама аллоцирует
    s.pointee.count.store(0, ordering: .relaxed)
    s.pointee.thread = pthread_self()
    s.pointee.all = allThreads
    hook.pointee = { type, _, _, _, _, _ in
      guard type & 2 != 0 else { return }          // бит 2 — allocate (malloc/calloc/realloc)
      let s = MallocCounter.state
      if s.pointee.all {
        s.pointee.count.wrappingAdd(1, ordering: .relaxed)
      } else if let t = s.pointee.thread, pthread_equal(pthread_self(), t) != 0 {
        s.pointee.count.wrappingAdd(1, ordering: .relaxed)
      }
    }
    defer { hook.pointee = nil }
    body()
    return s.pointee.count.load(ordering: .relaxed)
  }
}
