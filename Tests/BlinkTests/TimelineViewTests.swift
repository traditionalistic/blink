import Foundation
import QuartzCore
import Testing
@testable import Blink

/// Часы, которые двигает тест (класс, а не захваченная var: UIActor-замыкание в Swift 6 — Sendable).
@UIActor private final class Clock { var now = 0.0 }

/// Вызовы body родителя, время каждой сборки содержимого TimelineView, вызовы body Equatable-ребёнка.
@UIActor private final class Log {
  var parent = 0
  var times: [Double] = []
  var equatable = 0
}

/// Equatable-лист, считающий вызовы body (явный return — без result builder'а).
private struct Counted: View, Equatable {
  let log: Log
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View { log.equatable += 1; return Rectangle(fill: .white) }
}

/// Родитель со счётчиком body: show — есть ли TimelineView в дереве, paused — её расписание.
private struct Host: View {
  let log: Log
  let interval: Double?
  @State fileprivate var show = true
  @State fileprivate var paused: Bool
  init(log: Log, interval: Double? = nil, paused: Bool = false) {
    self.log = log; self.interval = interval; _paused = State(wrappedValue: paused)
  }
  var body: some View {
    log.parent += 1
    return VStack {
      if show {
        TimelineView(.animation(minimumInterval: interval, paused: paused)) { ctx in
          log.times.append(ctx.time)
          return Counted(log: log).frame(width: 10, height: 10)
        }
      }
    }
  }
}

/// Две TimelineView в разных ветках; вторую можно убрать.
private struct Pair: View {
  let a: Log, b: Log
  @State fileprivate var showB = true
  var body: some View {
    HStack {
      VStack {
        TimelineView(.animation) { ctx in
          a.times.append(ctx.time)
          return Rectangle(fill: .white).frame(width: 10, height: 10)
        }
      }
      if showB {
        TimelineView(.animation) { ctx in
          b.times.append(ctx.time)
          return Rectangle(fill: .black).frame(width: 10, height: 10)
        }
      }
    }
  }
}

/// Цвет по времени кадра под `.animation(_:value:)`: смена значения на кадровой пересборке анимируется.
private struct Flip: View {
  var body: some View {
    TimelineView(.animation) { context in
      Rectangle(fill: context.time > 1.5 ? .white : .black).frame(width: 10, height: 10)
        .animation(.linear(duration: 1), value: context.time > 1.5)
    }
  }
}

/// Последний контекст сборки содержимого.
@UIActor private final class Seen { var context: TimelineViewDefaultContext? }

@UIActor private func scene<V: View>(_ v: V, _ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(v)
  s.commit()
  return s
}

@Test @UIActor func activeTimelineRebuildsContentEveryFrameWithoutParentBody() {
  let clock = Clock(), log = Log()
  let s = scene(Host(log: log), clock)
  #expect(log.times == [0] && log.parent == 1)
  for t in [1.0, 2.0, 3.0] { clock.now = t; s.commit() }
  #expect(log.times == [0, 1, 2, 3])
  #expect(log.parent == 1)
}

@Test @UIActor func sceneRequestsFramesWhileActiveTimelineIsInTree() {
  let clock = Clock(), log = Log(), host = Host(log: log)
  let s = scene(host, clock)
  #expect(s.source.isAnimating)
  host.show = false
  clock.now = 1
  s.commit()
  #expect(!s.source.isAnimating)
  clock.now = 2
  s.commit()
  #expect(log.times == [0])
}

@Test @UIActor func pausedTimelineBuildsOnlyWithParent() {
  let clock = Clock(), log = Log(), host = Host(log: log, paused: true)
  let s = scene(host, clock)
  #expect(!s.source.isAnimating)
  for t in [1.0, 2.0] { clock.now = t; s.commit() }
  #expect(log.times == [0])
  host.paused = false
  clock.now = 3
  s.commit()                                      // родитель пересобран: содержимое — со временем этого commit'а
  #expect(log.times == [0, 3] && s.source.isAnimating)
  clock.now = 4
  s.commit()                                      // дальше — по кадрам
  #expect(log.times == [0, 3, 4] && log.parent == 2)
}

@Test @UIActor func minimumIntervalThrottlesFrameRebuilds() {
  let clock = Clock(), log = Log()
  let s = scene(Host(log: log, interval: 0.05), clock)
  let step = 1.0 / 120
  for i in 1...60 { clock.now = Double(i) * step; s.commit() }   // 0.5 с
  #expect(log.times.count >= 9 && log.times.count <= 11)
  for i in 1..<log.times.count { #expect(log.times[i] - log.times[i - 1] >= 0.05 - step) }
}

@Test @UIActor func commitWithoutTimeShiftDoesNotRebuild() {
  let clock = Clock(), log = Log()
  let s = scene(Host(log: log), clock)
  clock.now = 1
  s.commit()
  #expect(s.commit() == false)
  #expect(log.times == [0, 1])
}

@Test @UIActor func equatableChildInsideContentIsSkippedOnFrameRebuild() {
  let clock = Clock(), log = Log()
  let s = scene(Host(log: log), clock)
  for t in [1.0, 2.0, 3.0] { clock.now = t; s.commit() }
  #expect(log.times.count == 4 && log.equatable == 1)
}

@Test @UIActor func twoTimelinesRebuildIndependently() {
  let clock = Clock(), a = Log(), b = Log(), pair = Pair(a: a, b: b)
  let s = scene(pair, clock)
  for t in [1.0, 2.0] { clock.now = t; s.commit() }
  #expect(a.times == [0, 1, 2] && b.times == [0, 1, 2])
  pair.showB = false
  clock.now = 3
  s.commit()
  clock.now = 4
  s.commit()
  #expect(a.times == [0, 1, 2, 3, 4] && b.times == [0, 1, 2])
  #expect(s.source.isAnimating)
}

@Test @UIActor func implicitAnimationInsideContentRunsOnFrameRebuild() {
  let clock = Clock()
  let s = scene(Flip(), clock)
  clock.now = 1
  s.commit()
  #expect(!s.tree.isAnimating)
  clock.now = 2
  s.commit()                                      // значение сменилось на кадровой пересборке
  #expect(s.tree.isAnimating)
}

@Test @UIActor func contextDateIsFrameTimeOnWallClock() throws {
  let clock = Clock(), seen = Seen()
  let s = scene(TimelineView(.animation) { context in
    seen.context = context
    return Rectangle(fill: .white).frame(width: 10, height: 10)
  }, clock)
  clock.now = CACurrentMediaTime() + 0.5
  s.commit()
  let c = try #require(seen.context)
  #expect(c.time == clock.now)
  #expect(abs(c.date.timeIntervalSince(Date(timeIntervalSinceNow: c.time - CACurrentMediaTime()))) < 0.001)
}

/// Кольцо-заглушка: TimelineView с листом ширины w (ширина — чтобы ноды различались в дампе).
@UIActor private func ring(_ w: Float) -> some View {
  TimelineView(.animation) { _ in Rectangle(fill: .black).frame(width: w, height: 1) }
}

/// Группа без ноды: ForEach из двух и пустой ForEach последним — поиск с конца идёт мимо пустого.
private struct Inner: View {
  var body: some View {
    ForEach(0..<2) { _ in Rectangle(fill: .white).frame(width: 3, height: 1) }
    ForEach(0..<0) { _ in Rectangle(fill: .white).frame(width: 9, height: 1) }
  }
}

/// Вложенные группы без нод: composite в composite.
private struct Outer: View { var body: some View { Inner() } }

/// TimelineView после каждого вида соседа: с нодой, ForEach без ноды из нескольких, пустой ForEach, вложенные группы.
private struct Placed: View {
  var body: some View {
    VStack {
      Rectangle(fill: .white).frame(width: 1, height: 1)
      ring(11)
      ForEach(0..<3) { _ in Rectangle(fill: .white).frame(width: 2, height: 1) }
      ring(12)
      ForEach(0..<0) { _ in Rectangle(fill: .white).frame(width: 9, height: 1) }
      ring(13)
      Outer()
      ring(14)
    }
  }
}

@Test @UIActor func frameRebuildKeepsTimelineNodesAfterNodelessSiblings() {
  let clock = Clock()
  let s = scene(Placed(), clock)
  let stack = s.tree.children(of: s.root)[0]
  let order = s.tree.children(of: stack)
  #expect(order.count == 10)
  for t in [1.0, 2.0] { clock.now = t; s.commit() }   // кадровые пересборки ставят содержимое после nodeBefore
  #expect(s.tree.children(of: stack) == order)
}

/// List, где TimelineView — только в строке 0: окно уезжает от неё и возвращается.
private struct TimelineRows: View {
  let log: Log
  var body: some View {
    List(0..<1000, estimatedRowHeight: 20) { i in
      if i == 0 {
        TimelineView(.animation) { ctx in
          log.times.append(ctx.time)
          return Rectangle(fill: .white).frame(height: 20)
        }
      } else {
        Rectangle(fill: .white).frame(height: 20)
      }
    }
  }
}

@Test @UIActor func timelineInListRowLeavesAndReturnsWithTheBuiltWindow() {
  let clock = Clock(), log = Log()
  let s = scene(TimelineRows(log: log), clock)
  #expect(s.hooks.timelines.count == 1 && s.source.isAnimating)
  let list = s.tree.scroll(s.tree.children(of: s.root)[0]).id
  s.scrollOffsets.set(list, SIMD2(0, 10_000)); clock.now = 1; s.commit()   // строка 0 ушла из окна
  #expect(s.hooks.timelines.isEmpty && !s.source.isAnimating)
  let built = log.times.count
  clock.now = 2; s.commit()
  #expect(log.times.count == built)                                        // вне окна не собирается
  s.scrollOffsets.set(list, SIMD2(0, 0)); clock.now = 3; s.commit()         // вернулась — снова в реестре
  #expect(s.hooks.timelines.count == 1 && s.source.isAnimating)
  clock.now = 4; s.commit()
  #expect(Array(log.times.suffix(2)) == [3, 4])                            // кадровые пересборки идут дальше
}

@Test @UIActor func parentStateChangeInFrameCommitBuildsContentOnce() {
  let clock = Clock(), log = Log(), host = Host(log: log)
  let s = scene(host, clock)
  host.show = true                                // запись @State метит родителя (значение то же)
  clock.now = 1
  s.commit()                                      // тот же commit сдвинул время кадра — активная помечена тоже
  #expect(log.parent == 2 && log.times == [0, 1])
}
