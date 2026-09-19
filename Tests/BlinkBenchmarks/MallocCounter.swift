import Darwin

/// Считает malloc/realloc на текущем треде через хук libmalloc `malloc_logger` (тот же, что у MallocStackLogging).
/// Другие треды процесса фильтруются по pthread_self.
/// ponytail: состояние глобальное и без замка, поэтому счётчик не реентерабелен — звать только из XCTest, где
/// тесты последовательны. Параллельный Swift Testing трогать его не должен; понадобится — заводить TLS-слот.
enum MallocCounter {
  private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
  private struct State { var count = 0; var thread: pthread_t? }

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

  /// Сколько аллокаций сделал `body` на вызывающем треде.
  static func mallocs(in body: () -> Void) -> Int {
    let s = state                 // до установки хука: ленивая инициализация глобали сама аллоцирует
    s.pointee.count = 0
    s.pointee.thread = pthread_self()
    hook.pointee = { type, _, _, _, _, _ in
      guard type & 2 != 0 else { return }          // бит 2 — allocate (malloc/calloc/realloc)
      let s = MallocCounter.state
      if let t = s.pointee.thread, pthread_equal(pthread_self(), t) != 0 { s.pointee.count += 1 }
    }
    defer { hook.pointee = nil }
    body()
    return s.pointee.count
  }
}
