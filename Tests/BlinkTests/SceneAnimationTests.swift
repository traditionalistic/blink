import Foundation
import Testing
import Synchronization
@testable import Blink

private final class Times: Sendable {
  private let value = Mutex<[Double]>([])
  func add(_ t: Double) { value.withLock { $0.append(t) } }
  var all: [Double] { value.withLock { $0 } }
}

/// Полоса 100×10 с чёрной заливкой под корнем сцены.
@UIActor private func bar(_ scene: Scene) -> Int32 {
  let n = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 10), maxSize: SIMD2(100, 10)),
                              paint: PaintProps(fill: .black))
  scene.tree.appendChild(n, to: scene.root)
  return n
}

/// Часы, которые двигает тест (класс, а не захваченная var: UIActor-замыкание в Swift 6 — Sendable).
@UIActor private final class Clock { var now = 0.0 }

@Test @UIActor func commitTicksAnimationsOnSceneClock() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let clock = Clock()
  clock.now = 100
  scene.clock = { clock.now }
  let n = bar(scene)
  scene.commit()
  scene.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: clock.now)
  clock.now = 100.5
  #expect(scene.commit())
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0))
  #expect(abs(frame.rects[0].color0.x - 0.5) < 1e-4)
  clock.now = 101
  #expect(scene.commit() && !scene.tree.isAnimating)
  #expect(scene.stats.average(.animate) > 0)
  #expect(!scene.commit())
}

@Test func sourceAsksForFramesOnlyWhileAnimating() {
  let source = SnapshotSource()
  let times = Times()
  source.onFrame { times.add($0); return true }
  var frame = FrameBatches()
  _ = source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 5))
  source.setAnimating(true)
  _ = source.nextFrame(into: &frame, context: FrameContext(targetTime: 0))   // 0 — время неизвестно (headless): не зовём
  _ = source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 7))
  source.setAnimating(false)
  _ = source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 9))
  #expect(times.all == [7])
}

/// render thread (nextFrame) просит кадр на время показа следующего кадра — commit на UIActor считает анимацию на него.
@Test @UIActor func animationFramesAreDrivenByVsyncTime() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { 0 }
  let n = bar(scene)
  scene.commit()
  scene.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  scene.commit()                                                    // t = 0: ещё чёрный, source просит кадры
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 0.25))
  var r: Float = 0
  for _ in 0..<200 where r == 0 {
    try? await Task.sleep(for: .milliseconds(5))
    r = scene.tree.paint[Int(n)].fill.r
  }
  #expect(abs(r - 0.25) < 1e-4)
}

/// Время анимаций монотонно: commit по часам, отстающим от уже показанного vsync-кадра, не откатывает presentation.
@Test @UIActor func animationTimeNeverGoesBackwards() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  let clock = Clock()
  scene.clock = { clock.now }
  let n = bar(scene)
  scene.commit()
  scene.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  scene.commit()
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 0.5))
  var r: Float = 0
  for _ in 0..<200 where r == 0 {
    try? await Task.sleep(for: .milliseconds(5))
    r = scene.tree.paint[Int(n)].fill.r
  }
  #expect(abs(r - 0.5) < 1e-4)
  clock.now = 0.3
  #expect(!scene.commit())   // время не сдвинулось: tick'а нет, snapshot тот же — commit тихий
  #expect(abs(scene.tree.paint[Int(n)].fill.r - 0.5) < 1e-4)
  #expect(scene.animationStartTime() == 0.5)
}

/// Два vsync до хода UIActor — один Task, commit под последнее время.
@Test @UIActor func vsyncRequestsCoalesceToLatestTime() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { 0 }
  let n = bar(scene)
  scene.commit()
  scene.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  scene.commit()
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 0.25))
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 0.5))
  var r: Float = 0
  for _ in 0..<200 where r == 0 {
    try? await Task.sleep(for: .milliseconds(5))
    r = scene.tree.paint[Int(n)].fill.r
  }
  #expect(abs(r - 0.5) < 1e-4)
}

/// Осевшая анимация гасит vsync-цикл: после оседания render thread больше не просит кадров, и vsync-commit'а нет.
/// Оседание само идёт через vsync-commit — без поднятого флага animating (defer в commit) не дошло бы и оно.
@Test @UIActor func vsyncLoopStopsAfterSettle() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { 0 }
  let n = bar(scene)
  scene.commit()
  scene.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: scene.animationStartTime())
  scene.commit()                                                    // t = 0: анимация идёт, source просит кадры
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 1))
  for _ in 0..<200 where scene.tree.isAnimating { try? await Task.sleep(for: .milliseconds(5)) }
  #expect(!scene.tree.isAnimating && scene.tree.paint[Int(n)].fill == .white && scene.animationStartTime() == 1)
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 50))
  try? await Task.sleep(for: .milliseconds(50))
  #expect(scene.animationStartTime() < 50)                          // vsync-commit'а после оседания не было
}

/// Перелёт кривой не зажимается (P4): easeInOutElastic уводит размер ниже 0, радиус ниже 0 и opacity выше цели, но
/// layout зажимает размер в диапазон родителя, и snapshot каждого кадра commit'а конечен и неотрицателен.
@Test @UIActor func overshootingCurveKeepsEveryFrameFiniteAndNonNegative() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let clock = Clock()
  scene.clock = { clock.now }
  let n = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(60, 60), maxSize: SIMD2(60, 60)),
                              paint: PaintProps(fill: .white, radii: SIMD4(repeating: 20), opacity: 0.2))
  scene.tree.appendChild(n, to: scene.root)
  scene.commit()
  let a = Animation.easing(.easeInOutElastic, duration: 1)
  scene.tree.setLayout(n, LayoutProps(minSize: SIMD2(0, 0), maxSize: SIMD2(0, 0)), animation: a, time: scene.animationStartTime())
  scene.tree.setPaint(n, PaintProps(fill: .white, opacity: 1), animation: a, time: scene.animationStartTime())
  var sawNegativeSize = false, sawNegativeRadius = false, sawOpacityAboveOne = false
  var snap = FrameSnapshot()
  for k in 1...121 {
    clock.now = Double(k) / 120
    scene.commit()
    sawNegativeSize = sawNegativeSize || scene.tree.layoutProps[Int(n)].maxSize.x < 0
    sawNegativeRadius = sawNegativeRadius || scene.tree.paint[Int(n)].radii.x < 0
    sawOpacityAboveOne = sawOpacityAboveOne || scene.tree.paint[Int(n)].opacity > 1
    SnapshotBuilder.build(scene.tree, root: scene.root, viewport: scene.viewport, into: &snap)
    for op in snap.ops {
      #expect(op.frame.origin.x.isFinite && op.frame.origin.y.isFinite, "кадр \(k)")
      #expect(op.frame.size.x.isFinite && op.frame.size.y.isFinite && op.frame.size.x >= 0 && op.frame.size.y >= 0, "кадр \(k)")
    }
  }
  #expect(sawNegativeSize && sawNegativeRadius && sawOpacityAboveOne)   // перелёт действительно был
  #expect(!scene.tree.isAnimating && scene.tree.frames[Int(n)].size == SIMD2<Float>.zero)
}

/// Лента из 60 полос по 50 pt в ScrollView: скролл — первый ребёнок корня.
private struct Feed: View {
  var body: some View { ScrollView { ForEach(0..<60) { _ in Rectangle(fill: .white).frame(height: 50) } } }
}

/// Решение 3 плана 23: 100 vsync'ов подряд с чужого треда, как с render thread, — каждый сразу после отметки прошлого
/// commit'а, пока потребитель ещё не уснул: 100 commit'ов, каждый на время своего кадра (ни одно пробуждение не
/// потеряно); два vsync'а до хода UIActor — один commit под последнее время.
@Test func hundredVsyncsTickEachAtItsTime() async {
  let (scene, n, g) = await Task { @UIActor () -> (Scene, Int32, UInt64) in
    let scene = Scene(viewport: SIMD2(100, 100))
    scene.clock = { 0 }
    let n = bar(scene)
    scene.commit()
    scene.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 10), time: 0)
    scene.commit()
    return (scene, n, scene.source.snapshot.generation)
  }.value
  var frame = FrameBatches()
  var ticked = 0
  for i in 1...100 {
    let t = Double(i) / 100
    _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: t))
    let deadline = ContinuousClock.now + .seconds(2)
    while scene.source.committedFrameTime != t && ContinuousClock.now < deadline {}
    guard scene.source.committedFrameTime == t else { break }                     // пробуждение потеряно
    ticked += 1
  }
  #expect(ticked == 100 && scene.source.snapshot.generation == g + 100)
  await Task { @UIActor in
    var frame = FrameBatches()
    _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 1.5))
    _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 2))
  }.value
  for _ in 0..<500 where scene.source.committedFrameTime != 2 { try? await Task.sleep(for: .milliseconds(1)) }
  let r = await Task { @UIActor in scene.tree.paint[Int(n)].fill.r }.value
  #expect(scene.source.snapshot.generation == g + 101 && abs(r - 0.2) < 1e-4)
}

/// Сцена освобождена — потребитель vsync'ов вышел (решение 3 плана 23): между кадрами он держит её слабо, deinit будит
/// спящего. Конец задачи ждём сторонней Task с флагом: `await consumer.value` в самом тесте при зависшем потребителе
/// повесил бы прогон (timeLimit не прерывает ожидание значения).
@Test @UIActor func vsyncConsumerEndsWithScene() async throws {
  var scene: Scene? = Scene(viewport: SIMD2(100, 100))
  scene!.clock = { 0 }
  let n = bar(scene!)
  scene!.commit()
  scene!.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  scene!.commit()
  var frame = FrameBatches()
  _ = scene!.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 0.25))
  for _ in 0..<500 where scene!.animationStartTime() != 0.25 { try? await Task.sleep(for: .milliseconds(1)) }
  let consumer = try #require(scene!.vsyncConsumer)
  weak var dead: Scene?
  dead = scene
  scene = nil
  #expect(dead == nil)
  let ended = Times()                                               // отметка конца задачи
  Task { await consumer.value; ended.add(0) }
  for _ in 0..<500 where ended.all.isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
  #expect(!ended.all.isEmpty)
}

/// Commit'ы дольше кадра под непрерывным потоком vsync'ов (фикс-раунд 1 задачи 3): vsync приходит во время каждого
/// commit'а, и потребитель не засыпает — но очередь UIActor не голодает: задача, поставленная на UIActor посреди потока,
/// идёт через пару commit'ов, а не после конца потока.
@Test func lateCommitsYieldUIActorToQueuedJobs() async {
  let builds = Times()                                              // отметка на каждую сборку содержимого = commit
  let scene = await Task { @UIActor () -> Scene in
    let scene = Scene(viewport: SIMD2(100, 100))
    scene.clock = { 0 }
    scene.setContent(TimelineView(.animation) { _ in
      builds.add(0)
      usleep(3000)                                                  // commit дольше интервала vsync'ов (1 мс)
      return Rectangle(fill: .white).frame(width: 10, height: 10)
    })
    scene.commit()
    return scene
  }.value
  let ran = Times()
  var t = 0.0, queuedAt = -1
  let deadline = ContinuousClock.now + .seconds(2)
  while ran.all.isEmpty && ContinuousClock.now < deadline {
    t += 1.0 / 120
    scene.vsync(t)
    if queuedAt < 0 && builds.all.count >= 4 {                      // поток идёт, потребитель занят commit'ами
      queuedAt = builds.all.count
      Task { @UIActor in ran.add(Double(builds.all.count)) }
    }
    usleep(1000)
  }
  #expect(ran.all.count == 1)
  if let r = ran.all.first { #expect(Int(r) - queuedAt <= 3) }
}

/// Скролл во время анимации (решение 3 плана 23): scrollDidChange своего commit'а не заводит — смещение забирает
/// vsync-commit, один на кадр.
@Test @UIActor func scrollDuringAnimationRidesVsyncCommit() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { 0 }
  scene.setContent(Feed())
  await scene.commitTask?.value                                     // плановый commit setContent'а — до скролла
  let s = scene.tree.children(of: scene.root)[0]
  scene.tree.setPaint(scene.root, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  scene.commit()
  let g = scene.source.snapshot.generation
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 700))
  scene.scrollDidChange()
  try? await Task.sleep(for: .milliseconds(20))
  #expect(scene.tree.scroll(s).offset == .zero && scene.source.snapshot.generation == g)   // commit'а мимо vsync нет
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 0.25))
  for _ in 0..<500 where scene.animationStartTime() != 0.25 { try? await Task.sleep(for: .milliseconds(1)) }
  #expect(scene.tree.scroll(s).offset == SIMD2(0, 700) && scene.source.snapshot.generation == g + 1)
}

/// Commit, погасивший анимацию, добирает скролл, который main записал после его syncScrolls, — commit'а
/// scrollDidChange ещё не заводил: кадры на каждом vsync'е тогда ещё шли. Иначе окно List осталось бы старым до ввода.
@Test @UIActor func scrollSkippedDuringAnimationCommitsWhenItEnds() async {
  let clock = Clock()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { clock.now }
  scene.setContent(Feed())
  await scene.commitTask?.value
  let s = scene.tree.children(of: scene.root)[0]
  let id = scene.tree.scroll(s).id
  scene.tree.setPaint(scene.root, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  scene.commit()
  // main пишет посреди commit'а, гасящего анимацию: после его syncScrolls, до публикации «кадров больше не нужно».
  scene.hooks.enqueue { scene.scrollOffsets.set(id, SIMD2(0, 700)); scene.scrollDidChange() }
  clock.now = 1
  scene.commit()
  #expect(!scene.tree.isAnimating && scene.tree.scroll(s).offset == .zero)
  for _ in 0..<500 where scene.tree.scroll(s).offset == .zero { try? await Task.sleep(for: .milliseconds(1)) }
  #expect(scene.tree.scroll(s).offset == SIMD2(0, 700))
}

/// TimelineView с minimumInterval (решение 3 плана 23): vsync раньше срока пересборки UIActor не будит, и пропуском
/// кадра это не считается; vsync в срок — commit с пересборкой.
@Test @UIActor func vsyncBeforeTimelineDueLeavesUIActorAsleep() async {
  let times = Times()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { 0 }
  scene.setContent(TimelineView(.animation(minimumInterval: 0.5)) { context in
    times.add(context.time)
    return Rectangle(fill: .white).frame(width: 10, height: 10)
  })
  await scene.commitTask?.value
  let box = StatsBox()
  var frame = FrameBatches()
  var context = FrameContext(targetTime: 0, nextFrameTime: 0.25)
  context.stats = box
  _ = scene.source.nextFrame(into: &frame, context: context)                     // раньше срока
  try? await Task.sleep(for: .milliseconds(20))
  #expect(scene.source.committedFrameTime == 0)                                  // commit'а под 0.25 не было
  context.nextFrameTime = 0.5
  _ = scene.source.nextFrame(into: &frame, context: context)                     // в срок
  for _ in 0..<500 where scene.source.committedFrameTime != 0.5 { try? await Task.sleep(for: .milliseconds(1)) }
  context.nextFrameTime = 0.75
  _ = scene.source.nextFrame(into: &frame, context: context)
  #expect(times.all == [0, 0.5] && box.lock.withLock { $0.missedCount } == 0)
}
