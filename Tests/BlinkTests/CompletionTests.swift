import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Сколько раз пришёл completion (класс: замыкание completion — UIActor, var не захватить).
@UIActor private final class Counter {
  var n = 0
  nonisolated init() {}
}

private struct Bar: View, Equatable {
  var width: Float
  var body: some View { Rectangle(fill: .white).frame(width: width, height: 10) }
}

/// Полоса сверху (без перехода) над второй: вставка верхней под анимацией двигает нижнюю FLIP'ом.
private struct Stack: View, Equatable {
  var top: Bool
  var body: some View {
    VStack(spacing: 0) {
      if top { Rectangle(fill: .white).frame(height: 10) }
      Rectangle(fill: .white).frame(height: 10)
    }
  }
}

/// Полоса с `.transition(.opacity)`: уход под анимацией оставляет призрак.
private struct Fading: View, Equatable {
  var show: Bool
  var body: some View {
    VStack(spacing: 0) {
      if show { Rectangle(fill: .white).frame(height: 10).transition(.opacity) }
    }
  }
}

/// Прыжок keyframes по trigger: 0.5 с.
private struct Hop: View, Equatable {
  var trigger: Int
  var body: some View {
    Rectangle(fill: .white).frame(width: 10, height: 10)
      .keyframeAnimator(trigger: trigger) { KeyframeTrack(.offsetY) { LinearKeyframe(-20, duration: 0.5) } }
  }
}

@UIActor private func scene(_ clock: Clock, reduceMotion: Bool = false) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  if reduceMotion { s.updateEnvironment { $0.accessibilityReduceMotion = true } }
  return s
}

@UIActor private func hasGhost(_ s: Scene) -> Bool { s.tree.nodes.contains { $0.flags.contains(.ghost) } }

/// linear 0.3: completion — на commit'е, где прошло 0.3 с, не раньше и один раз.
@Test @UIActor func linearCompletionComesAfterItsDuration() {
  let clock = Clock(), done = Counter()
  let s = scene(clock)
  s.setContent(Bar(width: 10)); s.commit()
  withAnimation(.linear(duration: 0.3)) { s.setContent(Bar(width: 50)) } completion: { done.n += 1 }
  s.commit()
  #expect(done.n == 0 && s.tree.isAnimating)
  clock.now = 0.29; s.commit()
  #expect(done.n == 0)
  clock.now = 0.3; s.commit()
  #expect(done.n == 1)
  clock.now = 1; s.commit()
  #expect(done.n == 1)
}

/// Пружина: `logicallyComplete` — по длительности (response), пока хвост ещё едет; `removed` — когда запись снята.
@Test @UIActor func springCompletesLogicallyByResponseAndRemovedWhenSettled() throws {
  for criteria in [AnimationCompletionCriteria.logicallyComplete, .removed] {
    let clock = Clock(), done = Counter()
    let s = scene(clock)
    s.setContent(Bar(width: 10)); s.commit()
    withAnimation(.spring(response: 0.5, dampingFraction: 1), completionCriteria: criteria) {
      s.setContent(Bar(width: 50))
    } completion: { done.n += 1 }
    var fired: Double?, settled: Double?
    var k = 0
    while k <= 1200 && (fired == nil || settled == nil) {
      clock.now = Double(k) / 120
      s.commit()
      if fired == nil && done.n > 0 { fired = clock.now }
      if settled == nil && !s.tree.isAnimating { settled = clock.now }
      k += 1
    }
    let f = try #require(fired), st = try #require(settled)
    if criteria == .logicallyComplete {
      #expect(f >= 0.5 && f < 0.5 + 1.0 / 60 && f < st, "\(f) / \(st)")
    } else {
      #expect(f == st, "\(f) / \(st)")
    }
    #expect(done.n == 1)
  }
}

/// Переход удаления: completion — когда призрак доиграл и ушёл из дерева.
@Test @UIActor func removalCompletesWhenTheGhostIsGone() {
  let clock = Clock(), done = Counter()
  let s = scene(clock)
  let ghostAtCompletion = Counter()   // 1 — призрак ещё в дереве в момент completion
  s.setContent(Fading(show: true)); s.commit()
  withAnimation(.linear(duration: 0.3)) { s.setContent(Fading(show: false)) } completion: {
    done.n += 1
    ghostAtCompletion.n = hasGhost(s) ? 1 : 0
  }
  s.commit()
  #expect(hasGhost(s) && done.n == 0)
  clock.now = 0.2; s.commit()
  #expect(hasGhost(s) && done.n == 0)
  clock.now = 0.3; s.commit()
  #expect(done.n == 1 && ghostAtCompletion.n == 0)
}

/// Нечего анимировать (или animation nil) — completion на следующем commit'е, не синхронно.
@Test @UIActor func withoutAnimationsCompletionComesOnTheNextCommit() {
  let clock = Clock(), done = Counter()
  let s = scene(clock)
  s.setContent(Bar(width: 10)); s.commit()
  withAnimation(.linear(duration: 0.3)) { s.setContent(Bar(width: 10)) } completion: { done.n += 1 }
  #expect(done.n == 0)
  s.commit()
  #expect(done.n == 1)
  withAnimation(nil) { s.setContent(Bar(width: 30)) } completion: { done.n += 1 }
  s.commit()
  #expect(done.n == 2 && !s.tree.isAnimating)
}

/// Транзакция, не тронувшая ни одну сцену, — completion всё равно приходит (асинхронно, на UIActor).
@Test @UIActor func completionWithoutASceneStillRuns() async {
  let done = Counter()
  withAnimation {} completion: { done.n += 1 }
  #expect(done.n == 0)
  var k = 0
  while done.n == 0 && k < 100 { await Task.yield(); k += 1 }
  #expect(done.n == 1)
}

/// Бесконечный повтор — completion не приходит.
@Test @UIActor func repeatForeverNeverCompletes() {
  let clock = Clock(), done = Counter()
  let s = scene(clock)
  s.setContent(Bar(width: 10)); s.commit()
  withAnimation(.linear(duration: 0.3).repeatForever()) { s.setContent(Bar(width: 50)) } completion: { done.n += 1 }
  for k in 0...600 { clock.now = Double(k) / 60; s.commit() }
  #expect(done.n == 0 && s.tree.isAnimating)
}

/// FLIP соседей — запись транзакции; под Reduce Motion его нет, и completion приходит сразу.
@Test @UIActor func reduceMotionCompletesAtOnceWhereMotionIsSkipped() {
  for reduce in [false, true] {
    let clock = Clock(), done = Counter()
    let s = scene(clock, reduceMotion: reduce)
    s.setContent(Stack(top: false)); s.commit()
    withAnimation(.linear(duration: 0.3)) { s.setContent(Stack(top: true)) } completion: { done.n += 1 }
    s.commit()
    #expect(done.n == (reduce ? 1 : 0), "reduceMotion \(reduce)")
    clock.now = 0.3; s.commit()
    #expect(done.n == 1, "reduceMotion \(reduce)")
  }
}

/// Keyframes, запущенные транзакцией, — её записи: completion ждёт конца дорожек, а не 0.1 с самой анимации.
@Test @UIActor func keyframesStartedByTheTransactionHoldItsCompletion() {
  let clock = Clock(), done = Counter()
  let s = scene(clock)
  s.setContent(Hop(trigger: 0)); s.commit()
  withAnimation(.linear(duration: 0.1)) { s.setContent(Hop(trigger: 1)) } completion: { done.n += 1 }
  s.commit()
  clock.now = 0.2; s.commit()
  #expect(done.n == 0 && s.tree.isAnimating)
  clock.now = 0.5; s.commit()
  #expect(done.n == 1)
}

/// Финальное ревью плана 21, пункт 4: body сам зовёт commit, анимировать нечего — сцена отпускает completion внутри
/// body, и он приходит один раз: defer транзакции не принимает это за «ни одна сцена не тронута».
@Test @UIActor func completionOfABodyThatCommitsComesOnce() async {
  let clock = Clock(), done = Counter()
  let s = scene(clock)
  s.setContent(Bar(width: 10)); s.commit()
  withAnimation(.linear(duration: 0.3)) { s.setContent(Bar(width: 10)); s.commit() } completion: { done.n += 1 }
  #expect(done.n == 1)
  for _ in 0..<100 { await Task.yield() }
  #expect(done.n == 1)
}

/// Полоса, чья ширина едет под транзакцией, и пульс под неявной вечной анимацией по тому же value.
private struct Pulse: View, Equatable {
  var on: Bool
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: on ? 50 : 10, height: 10)
      Rectangle(fill: .white).frame(width: 10, height: 10).opacity(on ? 0.2 : 1)
        .animation(.linear(duration: 0.2).repeatForever(), value: on)
    }
  }
}

/// Финальное ревью плана 21, пункт 9: `.animation(.repeatForever…, value:)` внутри транзакции с completion — не её
/// запись (как вечные keyframes): completion приходит по концу её собственных анимаций, пульс идёт дальше.
@Test @UIActor func implicitRepeatForeverDoesNotHoldTheTransactionCompletion() {
  let clock = Clock(), done = Counter()
  let s = scene(clock)
  s.setContent(Pulse(on: false)); s.commit()
  withAnimation(.linear(duration: 0.3)) { s.setContent(Pulse(on: true)) } completion: { done.n += 1 }
  s.commit()
  clock.now = 0.29; s.commit()
  #expect(done.n == 0)
  clock.now = 0.3; s.commit()
  #expect(done.n == 1 && s.tree.isAnimating)
}
