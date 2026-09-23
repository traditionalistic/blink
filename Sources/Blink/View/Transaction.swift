/// Анимация текущей транзакции (спек §9, решение 7): её ставит withAnimation на время body. UIActor-изолирована.
@UIActor public enum Transaction {
  public internal(set) static var animation: Animation?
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
