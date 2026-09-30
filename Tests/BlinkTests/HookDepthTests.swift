import Foundation
import Testing
import Synchronization
@testable import Blink

/// Глубина стека в момент вызова хука (задача 11a): замыкание прямо в `Mutex<(…)?>` на каждом `withLock { $0 }`
/// переабстрагировалось и писалось назад в двух новых thunk'ах — вызов уходил на +2 кадра за каждое прошлое чтение,
/// и после минут прокрутки переполнял стек. Путь вызова в тестах один и тот же, так что глубина обязана не расти.
private final class Depths: Sendable {
  private let value = Mutex<[Int]>([])
  func record() { value.withLock { $0.append(Thread.callStackReturnAddresses.count) } }
  var all: [Int] { value.withLock { $0 } }
}

@Test func frameHookCallDepthDoesNotGrowWithFrames() {
  let source = SnapshotSource()
  let depths = Depths()
  source.onFrame { _ in depths.record(); return true }
  source.setAnimating(true)
  var frame = FrameBatches()
  for _ in 0..<1000 { _ = source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 1)) }
  #expect(depths.all.count == 1000)
  #expect(depths.all.last == depths.all.first)
}

@Test @UIActor func mirrorObserverCallDepthDoesNotGrowWithPublishes() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let depths = Depths()
  scene.observeMirror { depths.record() }
  scene.enableAccessibility()                 // пока accessibility включена, наблюдателя зовёт любая публикация
  for i in 0..<500 { scene.setContent(Text(String(i))); scene.commit() }
  #expect(depths.all.count == 500)
  #expect(depths.all.last == depths.all.first)
}
