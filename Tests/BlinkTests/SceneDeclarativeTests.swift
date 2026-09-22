import Testing
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), green = RGBA(r: 0, g: 1, b: 0)

private struct Bar: View {
  var width: Float
  var body: some View { Rectangle(fill: red).frame(width: width, height: 10) }
}

private struct Toggle: View {
  @State fileprivate var on = false
  var body: some View { Rectangle(fill: on ? green : red) }
}

/// Пишет в @State внутри body: запись должна уйти в pending и дать ещё один commit, а не зациклить текущий.
private struct SelfWriter: View {
  @State private var n = 0
  var body: some View {
    if n == 0 { n = 1 }
    return Rectangle(fill: n == 1 ? green : red)
  }
}

@Test @UIActor func setContentBuildsLaysOutAndPublishes() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Bar(width: 40))
  #expect(scene.rootElement != ElementStore.none && scene.elements.isDirty(scene.rootElement) == false)
  #expect(scene.commit())
  var frame = FrameBatches()
  #expect(scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) && frame.rects.count == 1 && frame.rects[0].size == SIMD2(40, 10))
  #expect(!scene.commit())
  scene.setContent(Bar(width: 60))
  #expect(scene.commit() && scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) && frame.rects[0].size.x == 60)
}

@Test @UIActor func stateWritesCoalesceIntoOneScheduledCommit() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  let toggle = Toggle()
  scene.setContent(toggle)
  scene.commit()
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0))
  toggle.on = true; toggle.on = false; toggle.on = true          // три записи за один ход актора
  #expect(scene.elements.isDirty(scene.rootElement))
  let scheduled = scene.commitTask
  #expect(scheduled != nil)
  toggle.on = true                                               // четвёртая запись в тот же ход
  #expect(scene.commitTask == scheduled)                         // второй задачи не завели — тот же экземпляр
  await scene.commitTask?.value                                  // плановый commit отработал
  #expect(!scene.elements.isDirty(scene.rootElement))
  #expect(scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) && frame.rects[0].color0 == green.simd)
  #expect(!scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)))  // ровно одна публикация
}

/// StateBox.set пишет значение сразу, через Scene идёт только invalidate: body видит свою же запись,
/// а вот пересборка уходит в pending и достаётся build-стадии следующего commit'а, не циклу внутри прохода.
@Test @UIActor func writeDuringBodyIsDeferredToNextCommit() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(SelfWriter())
  #expect(scene.elements.isDirty(scene.rootElement))             // запись ушла в pending и применена после прохода
  #expect(scene.commit())                                        // build-стадия пересобрала, проход не зациклился
  var frame = FrameBatches()
  #expect(scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) && frame.rects[0].color0 == green.simd)
  #expect(!scene.elements.isDirty(scene.rootElement))
  await scene.commitTask?.value                                  // плановый commit отработал
  #expect(!scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)))  // второй записи не было — и публикации тоже
}

@Test @UIActor func buildStageIsRecorded() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Bar(width: 1))
  scene.commit()
  #expect(scene.stats.average(.build) > 0)   // полную пересборку делает setContent — она же и есть build-стадия
  scene.invalidate(element: scene.rootElement)
  scene.commit()
  #expect(scene.stats.average(.build) > 0)   // точечная пересборка из commit'а пишет в ту же стадию
}
