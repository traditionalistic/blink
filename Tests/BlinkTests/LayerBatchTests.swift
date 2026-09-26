import Testing
@testable import Blink

private func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, alpha: Float = 1) -> RectInstance {
  RectInstance(origin: SIMD2(x, y), size: SIMD2(w, h), color0: SIMD4(1, 1, 1, alpha))
}
private typealias Step = FrameBatches.Step

@Test func frameWithoutLayersIsOneDrawStep() {
  var list = DisplayList()
  list.addRect(rect(0, 0, 10, 10))
  list.addRect(rect(0, 0, 10, 10, alpha: 0.5))
  var f = FrameBatches()
  BatchBuilder.build(list, into: &f)
  #expect(f.segments == [FrameBatches.Segment(layer: 0, load: false, capture: -1, opaqueStart: 0, opaqueEnd: 1,
                                              transparentStart: 0, transparentEnd: 1)])
  #expect(f.steps == [Step(kind: .draw, index: 0)] && f.live == [true])
}

@Test func groupIsDrawnBeforeItsParentAndCompositedThere() {
  var list = DisplayList()
  list.addRect(rect(0, 0, 100, 100))                   // фон, слой 0
  list.pushGroup(opacity: 0.5, blur: 0)
  list.addRect(rect(0, 0, 30, 20))
  list.addRect(rect(10, 0, 30, 20))
  list.popGroup(scale: 1)
  list.addRect(rect(50, 50, 10, 10))                   // поверх, слой 0
  var f = FrameBatches()
  BatchBuilder.build(list, into: &f)
  #expect(f.segments.map(\.layer) == [0, 1] && f.steps == [Step(kind: .draw, index: 1), Step(kind: .draw, index: 0)])
  // Непрозрачные — по сегментам: сначала слой 0 (фон и верхний), потом группа; батч не переходит границу сегмента.
  #expect(f.segments[0].opaqueStart == 0 && f.segments[0].opaqueEnd == 1 && f.opaque[0].count == 2)
  #expect(f.segments[1].opaqueStart == 1 && f.segments[1].opaqueEnd == 2 && f.opaque[1].count == 2)
  // Композит — прозрачный батч слоя 0: квад со slot 1.
  #expect(f.transparent.count == 1 && f.transparent[0].kind == .layer && f.quads[Int(f.transparent[0].start)].slot == 1)
  #expect(f.segments[1].transparentStart == f.segments[1].transparentEnd)
}

@Test func compositesOfSiblingGroupsNeverMerge() {
  var list = DisplayList()
  for x: Float in [0, 20] {
    list.pushGroup(opacity: 0.5, blur: 0)
    list.addRect(rect(x, 0, 10, 10))
    list.popGroup(scale: 1)
  }
  var f = FrameBatches()
  BatchBuilder.build(list, into: &f)
  #expect(f.transparent.map(\.kind) == [.layer, .layer] && f.transparent.allSatisfy { $0.count == 1 })
  #expect(f.steps.map(\.index) == [2, 1, 0])   // сегменты: 0 — кадр, 1 — первая группа, 2 — вторая; слои по убыванию
}

@Test func backdropSplitsItsLayerWithACaptureBeforeTheComposite() {
  var list = DisplayList()
  list.addRect(rect(0, 0, 100, 100))
  list.addBackdrop(Rect(x: 10, y: 10, width: 20, height: 20), shape: nil, blur: 2, saturation: 1, opacity: 1, scale: 1)
  list.addRect(rect(10, 10, 20, 20, alpha: 0.5))       // тонировка
  var f = FrameBatches()
  BatchBuilder.build(list, into: &f)
  #expect(f.segments.map(\.layer) == [0, 0] && f.segments.map(\.load) == [false, true] && f.segments.map(\.capture) == [-1, 1])
  #expect(f.steps == [Step(kind: .draw, index: 0), Step(kind: .capture, index: 1), Step(kind: .draw, index: 1)])
  #expect(f.segments[0].opaqueEnd - f.segments[0].opaqueStart == 1)
  #expect(f.transparent.map(\.kind) == [.layer, .rect] && f.segments[1].transparentStart == 0 && f.segments[1].transparentEnd == 2)
}

@Test func backdropFirstInAGroupClearsTheGroupBeforeTheCapture() {
  var list = DisplayList()
  list.pushGroup(opacity: 1, blur: 0)
  list.addBackdrop(Rect(x: 0, y: 0, width: 20, height: 20), shape: nil, blur: 2, saturation: 1, opacity: 1, scale: 1)
  list.popGroup(scale: 1)
  var f = FrameBatches()
  BatchBuilder.build(list, into: &f)
  #expect(f.segments.map(\.layer) == [0, 1, 1] && f.segments.map(\.load) == [false, false, true])
  #expect(f.steps == [Step(kind: .draw, index: 1), Step(kind: .capture, index: 2), Step(kind: .draw, index: 2),
                      Step(kind: .draw, index: 0)])
}

@Test func emptyAndHiddenLayersAreSkipped() {
  var list = DisplayList()
  list.pushGroup(opacity: 1, blur: 0)
  list.popGroup(scale: 1)                                         // пустая
  list.pushClip(Rect(x: 50, y: 50, width: 0, height: 0))
  list.pushGroup(opacity: 1, blur: 0)
  list.addRect(rect(0, 0, 10, 10))
  list.popGroup(scale: 1)                                         // под пустым clip'ом
  list.popClip()
  var f = FrameBatches()
  BatchBuilder.build(list, into: &f)
  #expect(f.live == [true, false, false] && f.steps == [Step(kind: .draw, index: 0)])
  #expect(f.transparent.isEmpty && f.opaque.isEmpty)
}

/// Смешанный порядок слоя 0 (доп. тест обзора финальной волны плана 12): группа, подложка, снова группа — сегменты
/// слоя 0 рвутся захватом подложки, и обе группы рисуются раньше своих сегментов кадра (ребёнок в `layers` позже
/// родителя — его текстура готова к композиту), в порядке убывания индекса слоя.
@Test func mixedLayer0OrderingInterleavesGroupsAndABackdrop() {
  var list = DisplayList()
  list.pushGroup(opacity: 0.5, blur: 0)                // слой 1
  list.addRect(rect(0, 0, 10, 10))
  list.popGroup(scale: 1)
  list.addBackdrop(Rect(x: 0, y: 0, width: 20, height: 20), shape: nil, blur: 2, saturation: 1, opacity: 1, scale: 1)   // слой 2
  list.pushGroup(opacity: 0.5, blur: 0)                // слой 3
  list.addRect(rect(0, 0, 10, 10))
  list.popGroup(scale: 1)
  var f = FrameBatches()
  BatchBuilder.build(list, into: &f)
  // Сегменты: 0 — кадр до подложки, 1 — первая группа, 2 — кадр после захвата, 3 — вторая группа.
  #expect(f.steps == [Step(kind: .draw, index: 3), Step(kind: .draw, index: 1), Step(kind: .draw, index: 0),
                      Step(kind: .capture, index: 2), Step(kind: .draw, index: 2)])
}

@Test func blurredGroupIsBlurredAfterItsLastSegment() {
  var list = DisplayList()
  list.pushGroup(opacity: 1, blur: 4)
  list.addRect(rect(0, 0, 10, 10))
  list.popGroup(scale: 1)
  var f = FrameBatches()
  BatchBuilder.build(list, into: &f)
  #expect(f.steps == [Step(kind: .draw, index: 1), Step(kind: .blur, index: 1), Step(kind: .draw, index: 0)])
}
