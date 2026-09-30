/// Анимация текущей транзакции (спек §9, решение 7): её ставит withAnimation на время body. UIActor-изолирована.
@UIActor public enum Transaction {
  public internal(set) static var animation: Animation?
  /// Completion текущей транзакции (задача 8 плана 21): его берёт сцена, получившая invalidate/setContent в body.
  static var completion: AnimationCompletion?
}

/// Изменения @State (и setContent) внутри body анимируются: ближайшая пересборка ведёт изменённые анимируемые
/// свойства существовавших нод к новым значениям с этой анимацией. nil — явно без анимации (внутри внешнего
/// withAnimation).
@UIActor @discardableResult
public func withAnimation<Result>(_ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
  let saved = Transaction.animation
  Transaction.animation = animation
  defer { Transaction.animation = saved }
  return try body()
}

/// Когда звать completion у `withAnimation(_:completionCriteria:_:completion:)`, как у SwiftUI.
public enum AnimationCompletionCriteria: Sendable {
  /// Все анимации транзакции прошли свою длительность (у пружины — response; хвост оседания не ждём).
  case logicallyComplete
  /// Все анимации транзакции сняты из таблицы: осели, перебиты другой анимацией или ушли вместе с нодой.
  case removed
}

/// Как у SwiftUI (задача 8 плана 21): completion зовётся на UIActor, когда все записи AnimationTable, заведённые этой
/// транзакцией (свойства, переходы и призраки, FLIP, keyframes по trigger), логически закончились
/// (`.logicallyComplete`) или сняты (`.removed`). Нечего анимировать — на следующем commit'е тронутой сцены; ни одна сцена
/// не тронута — ближайшим ходом UIActor. Бесконечный повтор completion не даёт. Зовёт его очередь сцены после публикации
/// (как onAppear) — не посреди реконсиляции, запись @State из него планирует обычный commit.
@UIActor @discardableResult
public func withAnimation<Result>(_ animation: Animation? = .default,
                                  completionCriteria: AnimationCompletionCriteria = .logicallyComplete,
                                  _ body: () throws -> Result, completion: @escaping @UIActor () -> Void) rethrows -> Result {
  let c = AnimationCompletion(completionCriteria, completion)
  let saved = Transaction.completion
  Transaction.completion = c
  defer {
    Transaction.completion = saved
    if !c.claimed { Task { @UIActor in c.action() } }   // body не тронул ни одну сцену
  }
  var a = animation
  a?.group = c.group
  return try withAnimation(a, body)
}

/// Ожидающий completion транзакции: группа её записей в AnimationTable и сколько сцен её ведут. Сцена, получившая
/// изменение внутри транзакции, берёт его (Scene.claimCompletion) и отпускает, когда в её дереве не осталось
/// незаконченных записей группы; последняя отпустившая ставит действие в свою очередь отложенных действий.
@UIActor final class AnimationCompletion {
  private static var lastGroup: UInt32 = 0
  let group: UInt32
  let removed: Bool
  let action: @UIActor () -> Void
  var scenes = 0
  /// Хоть одна сцена его брала: scenes == 0 после этого — отпущен (body сам позвал commit), а не «не тронут».
  var claimed = false

  init(_ criteria: AnimationCompletionCriteria, _ action: @escaping @UIActor () -> Void) {
    Self.lastGroup &+= 1
    if Self.lastGroup == 0 { Self.lastGroup = 1 }   // 0 — «без completion»
    group = Self.lastGroup
    removed = criteria == .removed
    self.action = action
  }
}
