import Testing
@testable import Blink

/// Вертикальный скролл на весь viewport 100×100 и n белых полос по 50 pt.
private func scrollScene(bars n: Int) -> (RenderTree, root: Int32, scroll: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  for _ in 0..<n {
    t.appendChild(t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                             paint: PaintProps(fill: .white)), to: s)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, s)
}

/// Сдвиг скролла уводит контент на delta, clip скролла стоит на месте.
@Test func displayListShiftsScrollContentByDelta() {
  let (t, root, _) = scrollScene(bars: 3)
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  var list = DisplayList()
  DisplayListBuilder.build(snap, scrollDeltas: [SIMD2(0, 30)], into: &list)
  #expect(list.rects.map(\.origin.y) == [-30, 20, 70])
  #expect(list.clips.last == Rect(x: 0, y: 0, width: 100, height: 100) && list.translation == .zero)
  DisplayListBuilder.build(snap, into: &list)                            // без сдвигов — offset UIActor (0)
  #expect(list.rects.map(\.origin.y) == [0, 50, 100])
}

/// Пункт 3 фикс-волны: вложенный скролл (вертикальный снаружи, горизонтальный внутри — как в
/// SnapshotScrollTests.nestedScrollReportsParentAndOriginInParentContent) суммирует сдвиги обоих уровней
/// (решение 3: экран = op − Σ(offset − anchor)), а не берёт только последний. Мутация `+=` → `=` в
/// DisplayList.pushTranslation / `t +=` → `t =` в HitTester проходит все остальные тесты сегодня.
@Test func nestedScrollSumsTranslationInDisplayListAndHitTest() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let outer = t.makeScroll(.vertical)
  let spacer = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 70), maxSize: SIMD2(100, 70)))
  let box = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 40), maxSize: SIMD2(.infinity, 40)))
  let inner = t.makeScroll(.horizontal)
  let wide = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(300, 40), maxSize: SIMD2(300, 40)),
                        paint: PaintProps(fill: .white, hitID: 9, hitMask: .tap))
  t.appendChild(outer, to: root)
  t.appendChild(spacer, to: outer); t.appendChild(box, to: outer)
  t.appendChild(inner, to: box); t.appendChild(wide, to: inner)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)

  let deltas: ContiguousArray<SIMD2<Float>> = [SIMD2(0, 30), SIMD2(50, 0)]
  var list = DisplayList()
  DisplayListBuilder.build(snap, scrollDeltas: deltas, into: &list)
  // screen = op(0, 70) − (Δouter + Δinner) = (0, 70) − (50, 30) = (−50, 40); суммирование, не последний сдвиг.
  #expect(list.rects.map(\.origin) == [SIMD2(-50, 40)])

  // Внутри прямоугольника (после суммированного сдвига) и внутри обоих clip'ов (внешний — весь экран,
  // внутренний — (0, 40, 100, 40)).
  #expect(HitTester.hit(snap, deltas: deltas, at: SIMD2(50, 60), mask: .tap) == 9)
  // Там, где оказался бы прямоугольник, возьми HitTester только последний сдвиг (Δinner, потеряв Δouter):
  // (0, 70) − (50, 0) = (−50, 70), центр (100, 90) — с суммированием туда не попадает.
  #expect(HitTester.hit(snap, deltas: deltas, at: SIMD2(100, 90), mask: .tap) == nil)
}

/// Текст за краем скролла (но внутри запаса snapshot'а) размещается в атласе, но квадов не даёт.
@Test func offscreenTextIsPlacedButNotDrawn() throws {
  let renderer = try Renderer(context: MetalContext.make())
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  t.appendChild(t.makeText(TextProps("A")), to: s)
  t.appendChild(t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 150), maxSize: SIMD2(10, 150))), to: s)
  t.appendChild(t.makeText(TextProps("B")), to: s)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.texts.count == 2)
  var list = DisplayList()
  DisplayListBuilder.build(snap, scale: 2, glyphs: renderer.glyphs, into: &list)
  #expect(list.quads.count == 1)                                         // только «A»
  #expect(snap.texts[1].shaped.placedEpoch == renderer.glyphs.epoch)     // «B» размещён: глиф уже в атласе
}

/// Смещение, записанное main'ом, перерисовывает кадр без нового snapshot'а; без изменений кадр пропускается.
@Test @UIActor func sourceRedrawsWhenOnlyScrollOffsetsChange() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let s = scene.tree.makeScroll(.vertical)
  scene.tree.appendChild(s, to: scene.root)
  for _ in 0..<3 {
    scene.tree.appendChild(scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                                               paint: PaintProps(fill: .white)), to: s)
  }
  #expect(scene.commit())
  var frame = FrameBatches()
  let ctx = FrameContext(targetTime: 0)
  #expect(scene.source.nextFrame(into: &frame, context: ctx))
  #expect(!scene.source.nextFrame(into: &frame, context: ctx))
  scene.source.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 40))  // main сдвинул, UIActor ещё не видел
  #expect(scene.source.nextFrame(into: &frame, context: ctx))
  #expect(frame.rects.map(\.origin.y).min() == -40)
  #expect(!scene.source.nextFrame(into: &frame, context: ctx))
}

/// Пункт 1 фикс-волны: смена FrameContext.loop (новый FrameLoop, например после re-attach) перерисовывает кадр
/// даже без новой generation и без сдвига скроллов — иначе статичная сцена, к которой вернулись, не рисует
/// ничего до прихода ввода: старое "уже нарисовано" жило в прошлом FrameLoop, а SnapshotSource его не забыл.
@Test @UIActor func sourceRedrawsWhenFrameLoopChangesEvenWithoutNewGeneration() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let a = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 10), maxSize: SIMD2(10, 10)),
                              paint: PaintProps(fill: .white))
  scene.tree.appendChild(a, to: scene.root)
  #expect(scene.commit())
  var frame = FrameBatches()
  #expect(scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, loop: 1)))
  #expect(!scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, loop: 1)))
  #expect(scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, loop: 2)))   // новый loop
  #expect(!scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, loop: 2)))
}

@Test func scrollOffsetsVersionAndDeltas() {
  let o = ScrollOffsets()
  let v0 = o.version
  o.set(5, SIMD2(0, 10))
  o.set(5, SIMD2(0, 10))                                                 // то же значение — версия не растёт
  #expect(o.version == v0 + 1 && o.offset(5) == SIMD2(0, 10) && o.offset(6) == nil)
  let infos: ContiguousArray<FrameSnapshot.ScrollInfo> = [
    .init(id: 5, axis: .vertical, parent: -1, frame: .zero, origin: .zero, contentSize: .zero, anchor: SIMD2(0, 4), offset: .zero),
    .init(id: 6, axis: .vertical, parent: -1, frame: .zero, origin: .zero, contentSize: .zero, anchor: .zero, offset: SIMD2(0, 3)),
  ]
  var d = ContiguousArray<SIMD2<Float>>()
  #expect(o.deltas(for: infos, into: &d) == o.version)
  #expect(d == [SIMD2(0, 6), SIMD2(0, 3)])                               // нет в таблице — offset UIActor
  o.remove(5)
  #expect(o.offset(5) == nil && o.version == v0 + 2)
}
