import Testing
import Foundation
import Synchronization
@testable import Blink

@Test func frameStatsAverageP99AndFps() {
  var s = FrameStats()
  for i in 0..<100 { s.record(.encode, seconds: Double(i + 1) / 1000) }   // 1…100 ms
  #expect(abs(s.average(.encode) - 0.0505) < 1e-9)
  #expect(s.p99(.encode) == 0.099)   // nearest-rank: ceil(100 * 0.99) = 99-й элемент
  for i in 0..<10 { s.frameCompleted(at: Double(i) / 120) }
  #expect(abs(s.fps - 120) < 0.01)
}

@Test func frameStatsRingDropsOldSamples() {
  var s = FrameStats()
  for _ in 0..<FrameStats.window { s.record(.build, seconds: 1) }
  s.record(.build, seconds: 0)
  #expect(s.average(.build) < 1)
  #expect(s.p99(.build) == 1)
}

@Test func fpsIsZeroWhenTimestampsDoNotAdvance() {
  var s = FrameStats()
  s.frameCompleted(at: 1)
  s.frameCompleted(at: 1)
  #expect(s.fps == 0)
}

@Test func gpuLoadIsGpuTimeOverFramePeriod() {
  var s = FrameStats()
  #expect(s.gpuLoad == 0)
  for i in 0..<10 { s.record(.gpu, seconds: 0.004); s.frameCompleted(at: Double(i) * 0.008) }   // 4 мс на GPU при кадрах через 8 мс
  #expect(abs(s.gpuLoad - 0.5) < 1e-9)
  for _ in 0..<FrameStats.window { s.record(.gpu, seconds: 0.020) }
  #expect(s.gpuLoad == 1)   // не выше 1
}

/// Счётчик отдачи монотонный; поздними считаются только подтверждения позже полупериода.
/// Нулевой timestamp не подтверждает показ и не доказывает опоздание.
@Test func frameCountersOutliveWindowAndCountLatePresentation() {
  var s = FrameStats()
  for i in 0..<(FrameStats.window + 5) { s.frameCompleted(at: Double(i)) }
  #expect(s.presentedCount == FrameStats.window + 5)
  #expect(s.displayedCount == 0)   // commit — ещё не подтверждение показа
  #expect(s.lastDisplayedTime == 0)
  #expect(s.unconfirmedCount == 0)
  s.framePresented(at: 1.003, target: 1, interval: 0.008)   // в пределах полупериода — вовремя
  #expect(s.lateCount == 0)
  #expect(s.displayedCount == 1)
  #expect(s.lastDisplayedTime == 1.003)
  s.framePresented(at: 1.005, target: 1, interval: 0.008)   // позже полупериода
  #expect(s.displayedCount == 2)   // поздний подтверждённый показ
  #expect(s.lastDisplayedTime == 1.005)
  #expect(s.lateCount == 1)
  #expect(s.unconfirmedCount == 0)
  s.framePresented(at: 0, target: 1, interval: 0.008)       // timestamp недоступен
  #expect(s.lateCount == 1)
  #expect(s.unconfirmedCount == 1)
  #expect(s.displayedCount == 2)
  #expect(s.lastDisplayedTime == 1.005)   // без подтверждения время не меняется
  s.framePresented(at: 1.002, target: 1, interval: 0.008)   // колбэк пришёл не по порядку
  #expect(s.displayedCount == 3)
  #expect(s.unconfirmedCount == 1)
  #expect(s.lastDisplayedTime == 1.005)
  #expect(s.lateCount == 1)
}

@Test func maximumIsLargestSampleInWindow() {
  var s = FrameStats()
  #expect(s.maximum(.hop) == 0)
  s.record(.hop, seconds: 20e-6); s.record(.hop, seconds: 50e-6); s.record(.hop, seconds: 10e-6)
  #expect(s.maximum(.hop) == 50e-6)
  for _ in 0..<FrameStats.window { s.record(.hop, seconds: 10e-6) }
  #expect(s.maximum(.hop) == 10e-6)   // старый максимум вытеснен окном
}

/// Хук заказал кадр под t, а к следующему колбэку commit под t не отметился — пропуск; отметился — нет.
@Test func orderedFrameWithoutCommitMarkIsMissed() {
  let source = SnapshotSource()
  source.onFrame { _ in true }
  source.setAnimating(true)
  let box = StatsBox()
  var frame = FrameBatches()
  var context = FrameContext(targetTime: 0, nextFrameTime: 1)
  context.stats = box
  _ = source.nextFrame(into: &frame, context: context)   // заказ под 1
  context.nextFrameTime = 2
  _ = source.nextFrame(into: &frame, context: context)   // под 1 не отметились — пропуск; заказ под 2
  #expect(box.lock.withLock { $0.missedCount } == 1)
  source.markCommitted(2)
  context.nextFrameTime = 3
  _ = source.nextFrame(into: &frame, context: context)   // под 2 отметились — не пропуск; заказ под 3
  #expect(box.lock.withLock { $0.missedCount } == 1)
  source.setAnimating(false)
  _ = source.nextFrame(into: &frame, context: context)   // под 3 не отметились — пропуск; больше не заказываем
  _ = source.nextFrame(into: &frame, context: context)   // заказа не было — не пропуск
  #expect(box.lock.withLock { $0.missedCount } == 2)
}

/// Тихий vsync-commit (дерево то же, snapshot не публикуется) тоже отмечает время кадра — следующий колбэк не считает
/// его пропуском; хоп до начала commit'а пишется только vsync-commit'ом.
@Test @UIActor func quietVsyncCommitMarksFrameTime() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { 0 }
  scene.commit()
  #expect(scene.stats.maximum(.hop) == 0)
  let generation = scene.source.snapshot.generation
  scene.source.setAnimating(true)   // кадры просит, а менять нечего
  let box = StatsBox()
  var frame = FrameBatches()
  var context = FrameContext(targetTime: 0, nextFrameTime: 0.25)
  context.stats = box
  _ = scene.source.nextFrame(into: &frame, context: context)
  for _ in 0..<200 where scene.source.committedFrameTime != 0.25 { try? await Task.sleep(for: .milliseconds(5)) }
  #expect(scene.source.committedFrameTime == 0.25)
  #expect(scene.source.snapshot.generation == generation)   // commit тихий
  context.nextFrameTime = 0.5
  _ = scene.source.nextFrame(into: &frame, context: context)
  #expect(box.lock.withLock { $0.missedCount } == 0)
  #expect(scene.stats.maximum(.hop) > 0)
}

// MARK: - Решение 4 плана 23: сон display link'а

/// Пауза — после 4 пустых колбэков подряд; колбэк с кадром сбрасывает счёт.
@Test func napPausesAfterFourIdleCallbacks() {
  let nap = LinkNap()
  func callback(idle: Bool) -> Bool { nap.leave(idle: idle, seen: nap.enter()!) }
  #expect(!callback(idle: true) && !callback(idle: true) && !callback(idle: true))
  #expect(!callback(idle: false))                                   // кадр: счёт заново
  #expect(!callback(idle: true) && !callback(idle: true) && !callback(idle: true))
  #expect(callback(idle: true))
}

/// Будильник между началом колбэка и решением спать (колбэк его изменения не видел) — паузы нет; будильник уснувшему —
/// снять паузу; бодрому — ничего.
@Test func napWakeRacingTheSleepDecisionCancelsIt() {
  let nap = LinkNap()
  for _ in 0..<3 { _ = nap.leave(idle: true, seen: nap.enter()!) }
  let seen = nap.enter()!
  #expect(!nap.wake())                                              // ещё не спит — снимать нечего
  #expect(!nap.leave(idle: true, seen: seen))                       // перечитал счётчик — не спит
  for _ in 0..<3 { _ = nap.leave(idle: true, seen: nap.enter()!) }
  #expect(nap.leave(idle: true, seen: nap.enter()!))                // уснул
  #expect(nap.wake())                                               // спит — будильник ставит снятие паузы
  #expect(nap.unpause())
  #expect(!nap.wake())
}

/// Фон: колбэк не строит кадр, будильники не будят; возврат снимает паузу.
@Test func napIgnoresWakesInBackground() {
  let nap = LinkNap()
  nap.suspend()
  #expect(nap.enter() == nil)
  #expect(!nap.wake())
  #expect(!nap.unpause())
  nap.resume()
  #expect(nap.unpause())
  #expect(nap.enter() != nil)
}

private final class Order: Sendable {
  let log = Mutex<[String]>([])
  func append(_ s: String) { log.withLock { $0.append(s) } }
  var all: [String] { log.withLock { $0 } }
}

/// Барьер фона (M1 ревью Task 4): `suspend()` возвращается только после кадра, который уже отдают GPU, а после него
/// `submit` кадр не отдаёт.
@Test func napSuspendWaitsForTheFrameBeingSubmitted() {
  let nap = LinkNap()
  let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
  let order = Order()
  Thread.detachNewThread {
    _ = nap.submit {
      entered.signal()
      release.wait()
      order.append("submitted")
    }
  }
  entered.wait()
  Thread.detachNewThread {
    nap.suspend()
    order.append("suspended")
    done.signal()
  }
  let early = done.wait(timeout: .now() + 0.05) == .success   // не ждёт кадр, который уже отдают, — провал
  #expect(!early)
  release.signal()
  if !early { #expect(done.wait(timeout: .now() + 2) == .success) }
  #expect(order.all == ["submitted", "suspended"])
  #expect(!nap.submit { order.append("after") })
  #expect(order.all == ["submitted", "suspended"])
}

private final class Wakes: Sendable { let count = Atomic(0) }

/// Будильник источника: publish, включение анимаций (не повтор и не выключение), запись ScrollOffsets, поменявшая
/// таблицу (не повтор той же). Источник без анимаций и тикающих картинок — в покое.
@Test func snapshotSourceWakesOnVisibleChangesOnly() {
  let source = SnapshotSource()
  let wakes = Wakes()
  source.onWake { wakes.count.add(1, ordering: .relaxed) }
  var n: Int { wakes.count.load(ordering: .relaxed) }
  #expect(source.isIdle)
  source.publish(FrameSnapshot())
  #expect(n == 1)
  source.setAnimating(true)
  #expect(n == 2 && !source.isIdle)
  source.setAnimating(true)
  source.setAnimating(false)
  #expect(n == 2 && source.isIdle)
  let offsets = source.scrollOffsets
  offsets.set(7, SIMD2(0, 10))
  offsets.set(7, SIMD2(0, 10))
  #expect(n == 3)
  offsets.setPhase(7, .interacting)
  offsets.setPhase(7, .interacting)
  #expect(n == 4)
  offsets.remove(7)
  offsets.remove(7)
  #expect(n == 5)
}
