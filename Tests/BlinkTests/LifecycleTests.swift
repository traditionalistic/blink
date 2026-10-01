import Testing
import Observation
@testable import Blink

@UIActor private final class Log { var events: [String] = [] }

private struct Probe: View {
  let name: String
  let log: Log
  var body: some View {
    Rectangle(fill: .white).frame(height: 10)
      .onAppear { log.events.append("+\(name)") }
      .onDisappear { log.events.append("-\(name)") }
  }
}

private struct Toggle: View {
  var show: Bool
  let log: Log
  var body: some View { VStack { if show { Probe(name: "x", log: log) } } }
}

private struct Rows: View {
  let log: Log
  var body: some View {
    List(0..<1000, estimatedRowHeight: 20) { i in
      Rectangle(fill: .white).frame(height: 20)
        .onAppear { log.events.append("+\(i)") }
        .onDisappear { log.events.append("-\(i)") }
    }
  }
}

private struct Loader: View {
  @State private var loaded = false
  var body: some View {
    Rectangle(fill: loaded ? .white : .black).frame(width: 10, height: 10).onAppear { loaded = true }
  }
}

@Test @UIActor func appearRunsAfterTheCommitThatInsertedTheView() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Probe(name: "a", log: log))
  #expect(log.events.isEmpty)                      // реконсиляция прошла, commit'а ещё не было
  s.commit()
  #expect(log.events == ["+a"])
  s.commit()
  #expect(log.events == ["+a"])
}

@Test @UIActor func disappearRunsWhenTheViewLeavesTheTree() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Toggle(show: true, log: log)); s.commit()
  s.setContent(Toggle(show: false, log: log)); s.commit()
  #expect(log.events == ["+x", "-x"])
  s.setContent(Toggle(show: true, log: log)); s.commit()
  #expect(log.events == ["+x", "-x", "+x"])
}

@Test @UIActor func listRowsAppearAndDisappearWithTheBuiltWindow() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Rows(log: log)); s.commit()
  #expect(log.events == (0..<11).map { "+\($0)" })            // окно в покое — экран и экран снизу
  log.events.removeAll()
  let scroll = s.tree.children(of: s.root)[0]
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 10_000)); s.commit()
  #expect(log.events.contains("-0") && log.events.contains("+500"))
}

@Test @UIActor func stateWrittenInOnAppearRebuildsOnTheNextCommit() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Loader()); s.commit()
  #expect(s.commitTask != nil)                                // onAppear записал @State — commit запланирован
  s.commit()
  let snap = s.source.snapshot
  #expect(snap.paint[Int(snap.ops.first { $0.kind == .rect }!.paint)].fill == .white)
}

@Test @UIActor func onChangeReportsTransitionsAndOptionalInitialValue() {
  let log = Log(), s = Scene(viewport: SIMD2(100, 100))
  func content(_ count: Int) -> some View {
    Rectangle(fill: .white)
      .onChange(of: count) { old, new in log.events.append("\(old)>\(new)") }
      .onChange(of: count, initial: true) { old, new in log.events.append("initial \(old)>\(new)") }
      .onChange(of: count) { log.events.append("changed") }
  }
  s.setContent(content(0))
  #expect(log.events.isEmpty)
  s.commit()
  #expect(log.events == ["initial 0>0"])
  s.setContent(content(1)); s.commit()
  #expect(log.events.first == "initial 0>0")
  #expect(Set(log.events.dropFirst()) == Set(["0>1", "initial 0>1", "changed"]))
  s.setContent(content(1)); s.commit()
  #expect(log.events.count == 4)
}

private struct ChangeState: View {
  @State private var count = 0
  @State private var mirrored = 0
  func update(_ value: Int) { count = value }
  var body: some View {
    Rectangle(fill: .white).frame(height: Float(mirrored + 1))
      .onChange(of: count) { _, new in mirrored = new }
  }
}

@Test @UIActor func onChangeStateWriteIsPublishedInTheSameCommit() {
  let s = Scene(viewport: SIMD2(100, 100)), view = ChangeState()
  s.setContent(view); s.commit()
  let before = s.source.snapshot.generation
  view.update(7)
  s.commit()
  let snap = s.source.snapshot
  #expect(snap.generation == before + 1)
  let rect = snap.ops.first { $0.kind == .rect }!
  #expect(rect.frame.size.y == 8)
}

private struct ChangeCycle: View {
  @State private var a = 0
  @State private var b = 0
  let log: Log
  var body: some View {
    Text("\(a),\(b)")
      .onChange(of: a, initial: true) { _, new in
        log.events.append("a")
        if new < 20 { b = new + 1 }
      }
      .onChange(of: b) { _, new in
        log.events.append("b")
        if new < 20 { a = new + 1 }
      }
  }
}

@Test @UIActor func onChangeCycleYieldsAfterFourPasses() {
  let s = Scene(viewport: SIMD2(100, 100)), log = Log()
  s.setContent(ChangeCycle(log: log)); s.commit()
  #expect(log.events.count == 4)
  #expect(s.commitTask != nil)
  s.commitTask?.cancel()
}

@UIActor private final class TaskLog {
  var started: [Int] = []
  var cancelled: [Int] = []
  var priorities: [TaskPriority] = []
  private var startWait: (Int, CheckedContinuation<Void, Never>)?
  private var cancelWait: (Int, CheckedContinuation<Void, Never>)?

  func starts(_ count: Int) async {
    if started.count >= count { return }
    await withCheckedContinuation { startWait = (count, $0) }
  }
  func cancellations(_ count: Int) async {
    if cancelled.count >= count { return }
    await withCheckedContinuation { cancelWait = (count, $0) }
  }
  func run(_ id: Int) async {
    started.append(id)
    priorities.append(Task.currentPriority)
    if let (count, c) = startWait, started.count >= count { startWait = nil; c.resume() }
    do { try await Task.sleep(for: .seconds(3600)) } catch {}
    if Task.isCancelled { cancelled.append(id) }
    if let (count, c) = cancelWait, cancelled.count >= count { cancelWait = nil; c.resume() }
  }
}

@Test(.timeLimit(.minutes(1))) @UIActor func taskStartsAfterCommitAndCancelsOnRemoval() async {
  let s = Scene(viewport: SIMD2(100, 100)), log = TaskLog()
  s.setContent(Rectangle(fill: .white).task(priority: .utility) { await log.run(0) })
  let scheduled = s.commitTask!
  scheduled.cancel()
  await scheduled.value
  await Task { @UIActor in }.value
  #expect(log.started.isEmpty) // UIActor уже получил ход, а публикации ещё не было.
  s.commit()
  await log.starts(1)
  s.setContent(Rectangle(fill: .black).task(priority: .utility) { await log.run(0) }); s.commit()
  await Task { @UIActor in }.value
  #expect(log.started == [0] && log.cancelled.isEmpty) // Пересборка с тем же id не перезапускает задачу.
  s.setContent(Rectangle(fill: .black)); s.commit()
  await log.cancellations(1)
  #expect(log.started == [0] && log.cancelled == [0])
  #expect(log.priorities == [.utility])
}

private struct TaskChurn: View {
  @State private var id = 0
  let log: TaskLog
  func update(_ value: Int) { id = value }
  var body: some View {
    let id = id
    return Text("\(id)")
      .task(id: id) { await log.run(id) }
      .onChange(of: id, initial: true) { _, new in if new < 3 { self.id = new + 1 } }
  }
}

@Test(.timeLimit(.minutes(1))) @UIActor func taskIDStartsOnlyTheLastValueOfACommit() async {
  let s = Scene(viewport: SIMD2(100, 100)), log = TaskLog()
  // Один лог у всех значений view: смены id проходят через настоящую реконсиляцию.
  let churn = TaskChurn(log: log)
  s.setContent(churn); s.commit()
  await log.starts(1)
  #expect(log.started == [3])
  churn.update(4); s.commit()
  churn.update(5); s.commit()
  await log.starts(2)
  await log.cancellations(1)
  #expect(log.started == [3, 5] && log.cancelled == [3])
  s.setContent(EmptyView()); s.commit()
  await log.cancellations(2)
  #expect(log.cancelled == [3, 5])
}

@Test @UIActor func taskRemovedBeforeCommitNeverStarts() async {
  let s = Scene(viewport: SIMD2(100, 100)), log = TaskLog()
  s.setContent(Rectangle(fill: .white).task { await log.run(0) })
  s.setContent(EmptyView())
  await s.commitTask?.value
  await Task { @UIActor in }.value
  #expect(log.started.isEmpty)
}

@Test(.timeLimit(.minutes(1))) @UIActor func taskCancelsWhenItsListRowLeavesTheBuiltWindow() async {
  let s = Scene(viewport: SIMD2(100, 100)), log = TaskLog()
  s.setContent(List(0..<1000, estimatedRowHeight: 20) { i in
    Rectangle(fill: .white).frame(height: 20).task { await log.run(i) }
  })
  s.commit()
  await log.starts(11)
  #expect(Set(log.started) == Set(0..<11))
  let scroll = s.tree.children(of: s.root)[0]
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 10_000)); s.commit()
  await log.cancellations(11)
  #expect(Set(log.cancelled) == Set(0..<11))
  s.setContent(EmptyView()); s.commit()
}

@Test(.timeLimit(.minutes(1))) @UIActor func taskCancelsWhenItsSceneIsReleased() async {
  var s: Scene? = Scene(viewport: SIMD2(100, 100))
  let log = TaskLog()
  s!.setContent(Rectangle(fill: .white).task { await log.run(0) })
  await s!.commitTask?.value
  await log.starts(1)
  weak var dead: Scene?
  dead = s
  s = nil
  #expect(dead == nil)
  await log.cancellations(1)
  #expect(log.cancelled == [0])
}

@UIActor @Observable private final class BodyWriteModel {
  var trigger = false
  var count = 0
}

private struct BodyWriteReader: View {
  let model: BodyWriteModel
  var body: some View { Rectangle(fill: .white).frame(width: Float(model.count + 1), height: 10) }
}

private struct BodyWriteWriter: View {
  let model: BodyWriteModel
  var body: some View {
    if model.trigger && model.count == 0 { model.count = 1 }
    return Text("writer")
  }
}

@Test @UIActor func bodyWriteDuringCommitStillWaitsForTheNextCommit() {
  let s = Scene(viewport: SIMD2(100, 100)), model = BodyWriteModel()
  s.setContent(VStack { BodyWriteReader(model: model); BodyWriteWriter(model: model) }); s.commit()
  let before = s.source.snapshot.generation
  model.trigger = true
  s.commit()
  #expect(model.count == 1) // Значение пишется сразу; откладывается только инвалидация читателя.
  #expect(s.source.snapshot.ops.first { $0.kind == .rect }!.frame.size.x == 1)
  #expect(s.source.snapshot.generation == before)
  s.commit()
  #expect(s.source.snapshot.ops.first { $0.kind == .rect }!.frame.size.x == 2)
  #expect(s.source.snapshot.generation == before + 1)
}

@UIActor private final class CutoffClock { var now = 0.0 }
enum CutoffOutcome: CaseIterable { case animated, noAnimation, overwritten, removed }

private struct CutoffAnimation: View {
  @State private var phase = 0
  @State private var width: Float = 10
  let animation: Animation?
  let log: Log
  func resize(_ value: Float) { width = value }
  var body: some View {
    Rectangle(fill: .white).frame(width: width, height: 10)
      .onChange(of: phase, initial: true) { _, new in
        if new < 3 {
          phase = new + 1
          if new == 2 {
            withAnimation(nil) { width = 10 } completion: { log.events.append("earlier") }
          }
        } else {
          withAnimation(animation) { width = 50 } completion: { log.events.append("completion") }
        }
      }
  }
}

/// Четвёртый проход оставляет запись до следующего commit'а: animation и completion не теряются при отсечке.
@Test(arguments: CutoffOutcome.allCases) @UIActor func cutoffKeepsAnimationAndCompletionUntilApplied(_ outcome: CutoffOutcome) {
  let s = Scene(viewport: SIMD2(100, 100)), clock = CutoffClock(), log = Log()
  s.clock = { clock.now }
  let view = CutoffAnimation(animation: outcome == .noAnimation ? nil : .linear(duration: 1), log: log)
  func width() -> Float { s.source.snapshot.ops.first { $0.kind == .rect }!.frame.size.x }
  s.setContent(view); s.commit()
  #expect(width() == 10 && !s.tree.isAnimating)
  #expect(log.events == ["earlier"]) // Завершённая группа не ждёт чужой отложенной записи.
  if outcome == .overwritten { view.resize(30) }
  if outcome == .removed { s.setContent(Rectangle(fill: .black).frame(width: 20, height: 10)) }
  s.commit()
  if outcome == .animated || outcome == .overwritten {
    let target: Float = outcome == .overwritten ? 30 : 50
    #expect(width() == 10 && s.tree.isAnimating)
    #expect(log.events == ["earlier"])
    clock.now = 0.5; s.commit()
    #expect(abs(width() - (10 + target) / 2) < 0.001 && log.events == ["earlier"])
    clock.now = 1; s.commit()
    #expect(width() == target && !s.tree.isAnimating)
  } else {
    let expected: Float = outcome == .noAnimation ? 50 : 20
    #expect(width() == expected && !s.tree.isAnimating)
  }
  #expect(log.events == ["earlier", "completion"])
  clock.now = 2; s.commit()
  #expect(log.events == ["earlier", "completion"])
}

private struct SiblingStateAnimation: View {
  @State private var width: Float = 10
  @State private var highlighted = false
  let log: Log
  func update() {
    withAnimation(.linear(duration: 1)) { width = 50 } completion: { log.events.append("completion") }
    highlighted = true
  }
  var body: some View { Rectangle(fill: highlighted ? .black : .white).frame(width: width, height: 10) }
}

/// Запись соседнего State того же владельца не стирает анимацию, ожидающую общей пересборки.
@Test @UIActor func siblingStateWriteKeepsOwnerAnimationAndCompletion() {
  let s = Scene(viewport: SIMD2(100, 100)), clock = CutoffClock(), log = Log()
  s.clock = { clock.now }
  let view = SiblingStateAnimation(log: log)
  func width() -> Float { s.source.snapshot.ops.first { $0.kind == .rect }!.frame.size.x }
  s.setContent(view); s.commit()
  view.update(); s.commit()
  #expect(width() == 10 && s.tree.isAnimating && log.events.isEmpty)
  clock.now = 0.5; s.commit()
  #expect(abs(width() - 30) < 0.001 && log.events.isEmpty)
  clock.now = 1; s.commit()
  #expect(width() == 50 && !s.tree.isAnimating && log.events == ["completion"])
}
