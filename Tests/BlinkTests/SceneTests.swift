import Testing
import Dispatch
@testable import Blink

@Test @UIActor func uiActorRunsOnItsOwnUserInteractiveQueue() {
  #expect(String(cString: __dispatch_queue_get_label(nil)) == "dev.blink.ui")
  #expect(qos_class_self() == QOS_CLASS_USER_INTERACTIVE)
}

@Test @UIActor func commitPublishesOnlyWhenSomethingChanged() {
  let scene = Scene(viewport: SIMD2(100, 100), root: .vstack)
  let a = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 10), maxSize: SIMD2(100, 10)),
                              paint: PaintProps(fill: .white))
  scene.tree.appendChild(a, to: scene.root)
  #expect(scene.commit())
  var frame = FrameBatches()
  #expect(scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)) && frame.rects.count == 1)
  #expect(frame.rects[0].size == SIMD2(100, 10))

  #expect(!scene.commit())                                     // ничего не менялось
  #expect(!scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)))

  scene.tree.setPaint(a, PaintProps(fill: .black))             // только paint: snapshot без layout
  #expect(scene.commit() && scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)))
  #expect(frame.rects[0].color0 == SIMD4(0, 0, 0, 1))
  #expect(!scene.commit())

  scene.viewport = SIMD2(50, 50)                                // viewport → relayout, frame зажат родителем
  #expect(scene.commit() && scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0)))
  #expect(frame.rects[0].size == SIMD2(50, 10))
  #expect(scene.stats.average(.snapshot) > 0 && scene.stats.average(.layout) > 0)
}

/// Пункт 2 фикс-волны: смена viewport планирует commit сама (didSet), а не только помечает layout грязным —
/// иначе статичная сцена (List) держит старый layout после resize/rotation до прихода ввода.
@Test @UIActor func viewportChangeSchedulesCommitAndRelayouts() async {
  let scene = Scene(viewport: SIMD2(100, 100), root: .vstack)
  let a = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 10), maxSize: SIMD2(100, 10)),
                              paint: PaintProps(fill: .white))
  scene.tree.appendChild(a, to: scene.root)
  #expect(scene.commit())
  await scene.commitTask?.value

  scene.viewport = SIMD2(50, 50)
  await scene.commitTask?.value                                   // без ручного commit() — только запланированный
  #expect(scene.tree.frames[Int(scene.root)].size == SIMD2(50, 50))
}

@Test @UIActor func sceneIsUsableFromNonisolatedInit() async {
  let scene = await Task.detached { Scene(viewport: SIMD2(10, 10)) }.value   // init не требует UIActor
  #expect(scene.tree.count == 1 && scene.viewport == SIMD2(10, 10))
}
