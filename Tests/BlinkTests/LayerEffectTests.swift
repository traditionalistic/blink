import Testing
import Metal
@testable import Blink

@UIActor private func snapshot(_ v: some View, viewport: SIMD2<Float> = SIMD2(100, 100)) -> FrameSnapshot {
  let s = Scene(viewport: viewport)
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

@UIActor private func pixels(_ v: some View, size: (Int, Int), scale: Float = 1) throws -> Pixels {
  let snap = snapshot(v, viewport: SIMD2(Float(size.0), Float(size.1)) / scale)
  return try PixelHarness.render(size: size, scale: scale) { DisplayListBuilder.build(snap, scale: scale, into: &$0) }
}

private func worstDifference(_ a: Pixels, _ b: Pixels) -> Int {
  var worst = 0
  for i in 0..<a.bytes.count { worst = max(worst, abs(Int(a.bytes[i]) - Int(b.bytes[i]))) }
  return worst
}

@UIActor private final class Clock { var now = 0.0 }

// Пиксели — только на Mac (Global Constraints плана 20).
#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

private struct Dissolving: View {
  var progress: Float
  var body: some View { Rectangle(fill: .white).frame(width: 20, height: 20).layerEffect(.dissolve(progress: progress)) }
}

/// Карточка 40×20 (красная и синяя половины) в (40, 40) сцены 120×100; эффект — на карточке.
private struct Card: View {
  var effect: LayerEffect?
  var body: some View {
    ZStack(alignment: .topLeading) {
      if let effect { halves.layerEffect(effect).offset(x: 40, y: 40) } else { halves.offset(x: 40, y: 40) }
    }
    .frame(width: 120, height: 100, alignment: .topLeading)
  }
  private var halves: some View {
    HStack(spacing: 0) {
      Rectangle(fill: RGBA(r: 1, g: 0, b: 0)).frame(width: 20, height: 20)
      Rectangle(fill: RGBA(r: 0, g: 0, b: 1)).frame(width: 20, height: 20)
    }
  }
}

private let invert = LayerEffect(function: "blink_test_invert", parameters: SIMD4(1, 2, 3, 4), maxSampleOffset: SIMD2(10, 5))

@Test func layerEffectUniformsMirrorTheMetalStruct() {
  #expect(MemoryLayout<BlinkLayerEffect>.size == 64 && MemoryLayout<BlinkLayerEffect>.stride == 64)
  #expect(MemoryLayout<BlinkLayerEffect>.offset(of: \.size) == 16 && MemoryLayout<BlinkLayerEffect>.offset(of: \.inset) == 24
          && MemoryLayout<BlinkLayerEffect>.offset(of: \.time) == 32)
}

@Test @UIActor func layerEffectWrapsTheSubtreeInAGroupWithItsFunctionAndParameters() {
  let plain = snapshot(Rectangle(fill: .white).frame(width: 40, height: 20).opacity(0.5))
  let snap = snapshot(Rectangle(fill: .white).frame(width: 40, height: 20).layerEffect(invert).opacity(0.5))
  #expect(snap.ops.map(\.kind) == [.pushGroup, .rect, .popGroup])
  // Раскладка — как без эффекта; opacity снаружи — у содержимого, композит — 1 (функция эффекта tint не видит).
  #expect(snap.ops[1].frame == plain.ops[0].frame && snap.ops[1].opacity == 0.5 && snap.ops[0].opacity == 1)
  let e = snap.effects[Int(snap.ops[0].paint)]
  #expect(snap.effectFunctions.map(\.name) == ["blink_test_invert"] && e.function == 1 && e.blur == 0)
  #expect(e.parameters == SIMD4(1, 2, 3, 4) && e.inset == SIMD2(10, 5))
  // Слой — рамка ноды, раздутая на запас (за экран тоже: uv эффекта привязан к рамке); эффекту — функция и параметры.
  var list = DisplayList()
  DisplayListBuilder.build(snap, scale: 2, into: &list)
  #expect(list.layers.count == 2 && list.layers[1].rect == Rect(x: -10, y: -5, width: 60, height: 30))
  #expect(list.layers[1].effect == 1 && list.layers[1].parameters == SIMD4(1, 2, 3, 4) && list.layers[1].inset == SIMD2(10, 5))
  #expect(list.effectFunctions.map(\.name) == ["blink_test_invert"])
  let composite = list.quads[Int(list.items[Int(list.layers[1].item)].index)]
  #expect(composite.origin == SIMD2(-10, -5) && composite.size == SIMD2(60, 30) && composite.tint.w == 1)
}

@Test @UIActor func layerEffectCullsItsSubtreeByTheInflatedClip() {
  // Плашка 5 pt за правым краем viewport'а 100: без эффекта отсекается, с запасом 10 — в слое (частицы долетят в кадр).
  let off = ZStack(alignment: .topLeading) {
    Rectangle(fill: .white).frame(width: 10, height: 10).offset(x: 105, y: 0)
  }
  .frame(width: 100, height: 100, alignment: .topLeading)
  #expect(!snapshot(off).ops.contains { $0.kind == .rect })
  #expect(snapshot(off.layerEffect(invert)).ops.map(\.kind) == [.pushGroup, .rect, .popGroup])
}

@Test @UIActor func hitTestSeesThroughALayerEffect() {
  let snap = snapshot(Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}.layerEffect(.dissolve(progress: 0.5)))
  #expect(snap.ops.first?.kind == .pushGroup)
  #expect(HitTester.hit(snap, at: SIMD2(20, 20), mask: .tap) != nil)
}

@Test @UIActor func dissolveProgressAnimatesAndAnIdleDissolveHasNoLayer() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(Dissolving(progress: 0))
  s.commit()
  #expect(s.source.snapshot.ops.map(\.kind) == [.rect])   // progress 0 — тождество: слоя нет
  // И под opacity < 1 — не честная группа (compositingGroup ноды эффекта — только её признак для snapshot'а).
  #expect(snapshot(Dissolving(progress: 0).opacity(0.5)).ops.map(\.kind) == [.rect])
  withAnimation(.linear(duration: 1)) { s.setContent(Dissolving(progress: 1)) }
  s.commit()
  clock.now = 0.5
  s.commit()
  let mid = s.source.snapshot
  #expect(mid.ops.map(\.kind) == [.pushGroup, .rect, .popGroup])
  #expect(mid.effects.first?.parameters == SIMD4(0.5, 0, 0, 0) && mid.effects.first?.inset == SIMD2(80, 80))
  clock.now = 1
  s.commit()
  #expect(s.source.snapshot.effects.first?.parameters.x == 1 && !s.tree.isAnimating)
}

@Test @UIActor func effectPayloadIsFreedWithItsNode() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Dissolving(progress: 0.3))
  s.commit()
  s.setContent(Rectangle(fill: .white))
  s.commit()
  #expect(s.tree.effects.count == 1 && s.tree.freeEffects.count == 1)
  s.setContent(Dissolving(progress: 0.3))
  s.commit()
  #expect(s.tree.effects.count == 1 && s.tree.freeEffects.isEmpty && s.tree.effectFunctions.map(\.name) == ["blink_dissolve"])
}

@Test func effectLayerTakesItsFixedRectAndKeepsTheOuterShapeInside() {
  var list = DisplayList()
  let full = Rect(x: 0, y: 0, width: 100, height: 100)
  list.pushClip(full, shape: ShapeClip(frame: full, radii: SIMD4(repeating: 10), screen: .identity))
  let shape = list.currentShape
  list.pushEffect(Rect(x: 0.25, y: 10, width: 60, height: 40), frame: Rect(x: 10.25, y: 20, width: 40, height: 20),
                  function: 1, parameters: SIMD4(0.5, 0, 0, 0), scale: 2)
  // Внутри — форма снаружи (композит эффекта её не режет) и clip, раздутый на запас: источник частиц у края.
  #expect(list.currentShape == shape && list.currentClip == Rect(x: -10.25, y: -10, width: 120.5, height: 120))
  list.addRect(RectInstance(origin: SIMD2(20, 25), size: SIMD2(10, 10), color0: SIMD4(1, 1, 1, 1)))
  list.popGroup(scale: 2)
  list.popClip()
  #expect(list.layers[1].rect == Rect(x: 0, y: 10, width: 60.5, height: 40) && list.layers[1].inset == SIMD2(10.25, 10))
  let q = list.quads[Int(list.items[Int(list.layers[1].item)].index)]
  #expect(q.origin == SIMD2(0, 10) && q.size == SIMD2(60.5, 40) && q.shape == 0 && q.tint.w == 1)
  var empty = DisplayList()
  empty.pushEffect(Rect(x: 0, y: 0, width: 60, height: 40), frame: Rect(x: 10, y: 10, width: 40, height: 20), function: 1,
                   parameters: .zero, scale: 1)
  empty.popGroup(scale: 1)
  #expect(empty.layers[1].rect.isEmpty)   // без содержимого слой не рисуется
  var away = DisplayList()
  away.pushClip(Rect(x: 0, y: 0, width: 100, height: 100))
  away.pushEffect(Rect(x: 0, y: 150, width: 60, height: 40), frame: Rect(x: 10, y: 160, width: 40, height: 20), function: 1,
                  parameters: .zero, scale: 1)
  away.addRect(RectInstance(origin: SIMD2(10, 160), size: SIMD2(40, 20), color0: SIMD4(1, 1, 1, 1)))
  away.popGroup(scale: 1)
  #expect(away.layers[1].rect.isEmpty)    // дальше запаса от clip'а — тоже: содержимое срезано раздутым clip'ом
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func dissolveAtZeroMatchesNoEffect() throws {
  let plain = try pixels(Card(effect: nil), size: (120, 100))
  // Своя LayerEffect, а не `.dissolve(progress: 0)`: встроенное при 0 слоя не заводит, здесь шейдер идёт по слою.
  let fx = try pixels(Card(effect: LayerEffect(function: "blink_dissolve", maxSampleOffset: SIMD2(80, 80))), size: (120, 100))
  #expect(worstDifference(plain, fx) <= 2)
  #expect(near(fx[50, 50], 255, 0, 0) && near(fx[70, 50], 0, 0, 255))
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func dissolveAtOneIsFullyTransparent() throws {
  let p = try pixels(Card(effect: .dissolve(progress: 1)), size: (120, 100))
  var lit = 0
  for y in 0..<100 {
    for x in 0..<120 {
      let c = p[x, y]
      if Int(c.r) + Int(c.g) + Int(c.b) > 3 { lit += 1 }
    }
  }
  #expect(lit == 0)
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func dissolveHalfwayScattersParticlesUpAndRight() throws {
  let p = try pixels(Card(effect: .dissolve(progress: 0.5)), size: (120, 100))
  var outside = 0, emptyInside = 0, behind = 0
  for y in 0..<100 {
    for x in 0..<120 {
      let c = Int(p[x, y].r) + Int(p[x, y].b)
      if x >= 40 && x < 80 && y >= 40 && y < 60 {
        if c < 10 { emptyInside += 1 }
      } else if c > 30 {
        outside += 1
        if x < 40 || y >= 60 { behind += 1 }
      }
    }
  }
  #expect(outside > 20)                             // частицы вылетели за рамку
  #expect(emptyInside > 80 && emptyInside < 760)    // часть рамки (800 px) пуста, но не вся
  #expect(behind == 0)                              // летят вверх-вправо: слева и снизу от рамки пусто
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func appFunctionRunsOnTheLayerComposite() throws {
  // scale 2: текстура слоя эффекта — ровно рамка (uv [0, 1] — по ней), иначе картинка съехала бы.
  let p = try pixels(Card(effect: LayerEffect(function: "blink_test_invert")), size: (240, 200), scale: 2)
  #expect(near(p[90, 100], 0, 255, 255) && near(p[150, 100], 255, 255, 0))   // красное → голубое, синее → жёлтое
  #expect(near(p[80, 80], 0, 255, 255) && near(p[159, 119], 255, 255, 0))
  #expect(near(p[79, 80], 0, 0, 0) && near(p[160, 119], 0, 0, 0) && near(p[120, 121], 0, 0, 0))   // прозрачное — прозрачно
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func effectCompositeCarriesTheOuterOpacity() throws {
  let p = try pixels(Card(effect: LayerEffect(function: "blink_test_invert")).opacity(0.5), size: (120, 100))
  #expect(near(p[50, 50], 0, 128, 128, tol: 3) && near(p[70, 50], 128, 128, 0, tol: 3))
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func unknownFunctionFallsBackToThePlainComposite() throws {
  let plain = try pixels(Card(effect: nil), size: (120, 100))
  let fx = try pixels(Card(effect: LayerEffect(function: "blink_no_such_function", maxSampleOffset: SIMD2(8, 8))),
                      size: (120, 100))
  #expect(worstDifference(plain, fx) <= 2)
}

// Функция из бандла (Task 10 плана 21): `test_bundle_green` — в Resources/TestEffects.metal, SwiftPM собирает её в
// default.metallib бандла ресурсов тестов (`Bundle.module`) — как `.metal` модуля приложения.
@Test @UIActor func sameFunctionNameInAnotherBundleIsAnotherFunction() {
  let snap = snapshot(ZStack {
    Rectangle(fill: .white).frame(width: 10, height: 10).layerEffect(LayerEffect(function: "test_bundle_green"))
    Rectangle(fill: .white).frame(width: 10, height: 10).layerEffect(LayerEffect(function: "test_bundle_green", bundle: .module))
  })
  #expect(snap.effectFunctions == [EffectFunction(name: "test_bundle_green", bundle: nil),
                                   EffectFunction(name: "test_bundle_green", bundle: .module)])
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func functionFromABundleRunsAndIsNotFoundWithoutIt() throws {
  let plain = try pixels(Card(effect: nil), size: (120, 100))
  let fx = try pixels(Card(effect: LayerEffect(function: "test_bundle_green", bundle: .module)), size: (120, 100))
  #expect(near(fx[50, 50], 0, 255, 0) && near(fx[70, 50], 0, 255, 0) && near(fx[30, 50], 0, 0, 0))
  // Без бандла — библиотеки Blink и главного бандла, там её нет; неизвестное имя в бандле — тоже обычный композит.
  #expect(worstDifference(plain, try pixels(Card(effect: LayerEffect(function: "test_bundle_green")), size: (120, 100))) <= 2)
  let unknown = LayerEffect(function: "test_no_such_function", bundle: .module, maxSampleOffset: SIMD2(8, 8))
  #expect(worstDifference(plain, try pixels(Card(effect: unknown), size: (120, 100))) <= 2)
}

/// «Липкие» капли (Task 10 плана 21): два красных круга 28 pt с зазором gap, размытие 8 и порог альфы; сцена 160×100.
private struct Beads: View {
  var gap: Float
  var body: some View {
    ZStack(alignment: .topLeading) {
      HStack(spacing: gap) {
        Circle().fill(RGBA(r: 1, g: 0, b: 0)).frame(width: 28, height: 28)
        Circle().fill(RGBA(r: 1, g: 0, b: 0)).frame(width: 28, height: 28)
      }
      .blur(radius: 8)
      .layerEffect(.alphaThreshold(margin: 24))
      .offset(x: 30, y: 36)
    }
    .frame(width: 160, height: 100, alignment: .topLeading)
  }
}

@Test(.disabled(if: onSimulator, "pixels are checked on Mac")) @UIActor
func alphaThresholdOfBlurredCirclesMergesCloseOnesWithSharpEdges() throws {
  // Зазор 6: центры (44, 50) и (78, 50), середина (61, 50) — размытые хвосты в сумме выше порога: капли слились.
  let close = try pixels(Beads(gap: 6), size: (160, 100))
  #expect(close[61, 50].r > 128)
  // Зазор 40: середина (78, 50) в 20 pt от обоих краёв — прозрачна.
  let far = try pixels(Beads(gap: 40), size: (160, 100))
  #expect(near(far[78, 50], 0, 0, 0) && near(far[44, 50], 255, 0, 0))
  // Край резкий: от центра левой капли влево — ступенька порога, а не хвост размытия (у него — десятки pt).
  var ramp = 0
  for x in 14...44 where far[x, 50].r > 25 && far[x, 50].r < 230 { ramp += 1 }
  #expect(ramp <= 3 && near(far[36, 50], 255, 0, 0) && near(far[30, 50], 0, 0, 0))
}
