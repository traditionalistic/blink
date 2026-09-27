import Testing
@testable import Blink

@UIActor private func snapshot(_ v: some View, viewport: SIMD2<Float> = SIMD2(100, 100)) -> FrameSnapshot {
  let s = Scene(viewport: viewport)
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

@UIActor private final class Clock { var now = 0.0 }

private struct Blurry: View {
  var r: Float
  var body: some View { Rectangle(fill: .white).frame(width: 20, height: 20).blur(radius: r) }
}

/// Остров без UIKit (как в IslandTests).
private struct Probe: _Island {
  @MainActor func _makeView() -> AnyObject { ProbeView() }
  @MainActor func _updateView(_ view: AnyObject) {}
}
@MainActor private final class ProbeView {}

@Test @UIActor func compositingGroupWrapsSubtreeAndMovesItsOpacityToTheComposite() {
  let snap = snapshot(
    ZStack {
      Rectangle(fill: RGBA(r: 1, g: 0, b: 0)).frame(width: 40, height: 40)
      Rectangle(fill: RGBA(r: 0, g: 0, b: 1)).frame(width: 20, height: 20).opacity(0.8)
    }
    .compositingGroup()
    .opacity(0.5))
  #expect(snap.ops.map(\.kind) == [.pushGroup, .rect, .rect, .popGroup])
  #expect(snap.ops[0].opacity == 0.5 && snap.effects[Int(snap.ops[0].paint)].blur == 0)   // opacity группы — у композита
  #expect(snap.ops[1].opacity == 1 && snap.ops[2].opacity == 0.8)                         // внутри — относительно группы
}

@Test @UIActor func plainOpacityStillMultipliesPerPrimitive() {
  let snap = snapshot(Rectangle(fill: .white).frame(width: 10, height: 10).opacity(0.5))
  #expect(snap.ops.map(\.kind) == [.rect] && snap.ops[0].opacity == 0.5)
}

@Test @UIActor func blurredSubtreeIsCulledByAClipWidenedByThreeSigma() {
  // Плашка 5 pt за правым краем viewport'а 100: без размытия отсекается, с blur 4 (3σ = 12) — в кадре.
  let off = ZStack(alignment: .topLeading) {
    Rectangle(fill: .white).frame(width: 10, height: 10).offset(x: 105, y: 0)
  }
  .frame(width: 100, height: 100, alignment: .topLeading)
  #expect(!snapshot(off).ops.contains { $0.kind == .rect })
  let blurred = snapshot(off.blur(radius: 4))
  #expect(blurred.ops.map(\.kind) == [.pushGroup, .rect, .popGroup] && blurred.effects[0].blur == 4)
}

@Test @UIActor func materialPutsABackdropBeforeItsTint() {
  let snap = snapshot(Rectangle(fill: .clear).frame(width: 60, height: 30).background(.regular, cornerRadius: 10))
  #expect(snap.ops.map(\.kind) == [.backdrop, .rect])
  let e = snap.effects[Int(snap.ops[0].paint)]
  #expect(e.blur == Material.regular.radius && e.saturation == Material.regular.saturation && e.radii == SIMD4(repeating: 10))
  #expect(snap.ops[0].frame.size == SIMD2(60, 30) && snap.paint[Int(snap.ops[1].paint)].fill == Material.regular.tint)
}

@Test @UIActor func reduceTransparencyMakesMaterialsOpaqueWithoutBackdrop() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Rectangle(fill: .clear).frame(width: 60, height: 30).background(.regular, cornerRadius: 10))
  s.commit()
  #expect(s.source.snapshot.ops.map(\.kind) == [.backdrop, .rect])
  s.updateEnvironment { $0.accessibilityReduceTransparency = true }
  s.commit()
  let snap = s.source.snapshot
  #expect(snap.ops.map(\.kind) == [.rect] && snap.paint[Int(snap.ops[0].paint)].fill.a == 1)
}

@Test @UIActor func colorBackgroundHugsItsContent() {
  let snap = snapshot(Rectangle(fill: .clear).frame(width: 60, height: 30).background(.white, cornerRadius: 8))
  #expect(snap.ops.map(\.kind) == [.rect] && snap.ops[0].frame.size == SIMD2(60, 30))
  #expect(snap.paint[Int(snap.ops[0].paint)].fill == .white && snap.paint[Int(snap.ops[0].paint)].radii == SIMD4(repeating: 8))
}

@Test @UIActor func islandInsideAGroupKeepsItsFullOpacity() {
  let snap = snapshot(Probe().frame(width: 40, height: 20).compositingGroup().opacity(0.5))
  #expect(snap.islands.count == 1 && snap.islands[0].opacity == 0.5)   // UIView в текстуру не входит
}

@Test @UIActor func hitTestSeesThroughEffectOps() {
  let snap = snapshot(Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}.compositingGroup().opacity(0.5))
  #expect(HitTester.hit(snap, at: SIMD2(20, 20), mask: .tap) != nil)   // корень кладёт содержимое в левый верхний угол
}

@Test @UIActor func displayListBuilderTurnsEffectOpsIntoLayers() {
  let snap = snapshot(
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 40, height: 20).blur(radius: 3).scaleEffect(2)
      Rectangle(fill: .clear).frame(width: 60, height: 30).background(.thin, cornerRadius: 8)
    })
  var list = DisplayList()
  DisplayListBuilder.build(snap, into: &list)
  #expect(list.layers.count == 3)
  #expect(list.layers[1].blur == 6 && !list.layers[1].backdrop)   // σ в экранных points: × масштаб 2
  #expect(list.layers[2].backdrop && list.layers[2].blur == Material.thin.radius
          && list.layers[2].saturation == Material.thin.saturation)
  let composite = list.quads[Int(list.items[Int(list.layers[2].item)].index)]
  #expect(composite.shape != 0 && list.shapes[Int(composite.shape)].radii == SIMD4(repeating: 8))
}

@Test @UIActor func groupInsideAScrollViewFollowsTheScrollDelta() {
  // 50-pt распорка держит карточку внутри clip'а viewport'а при обоих сдвигах — иначе рамка слоя обрезана по y = 0 в обоих.
  let snap = snapshot(
    ScrollView {
      VStack {
        Rectangle(fill: .white).frame(height: 50)
        Rectangle(fill: .white).frame(height: 40).compositingGroup().opacity(0.5)
        Rectangle(fill: .white).frame(height: 400)
      }
    })
  var a = DisplayList(), b = DisplayList()
  DisplayListBuilder.build(snap, into: &a)
  DisplayListBuilder.build(snap, scrollDeltas: [SIMD2(0, 30)], into: &b)
  #expect(b.layers[1].rect.origin.y == a.layers[1].rect.origin.y - 30)
  for r in [a.layers[1].rect, b.layers[1].rect] {
    #expect(r.origin.x == r.origin.x.rounded() && r.origin.y == r.origin.y.rounded())
    #expect(r.size.x == r.size.x.rounded() && r.size.y == r.size.y.rounded())
  }
}

@Test @UIActor func blurRadiusAnimates() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(Blurry(r: 0))
  s.commit()
  #expect(!s.source.snapshot.ops.contains { $0.kind == .pushGroup })   // blur 0 — без группы
  withAnimation(.linear(duration: 1)) { s.setContent(Blurry(r: 10)) }
  s.commit()
  clock.now = 0.5
  s.commit()
  #expect(s.source.snapshot.effects.first?.blur == 5)
  clock.now = 1
  s.commit()
  #expect(s.source.snapshot.effects.first?.blur == 10)
}

@Test @UIActor func compositingGroupRendersHonestOpacityEndToEnd() throws {
  let v = ZStack(alignment: .topLeading) {
    Rectangle(fill: RGBA(r: 1, g: 0, b: 0)).frame(width: 30, height: 20)
    Rectangle(fill: RGBA(r: 0, g: 0, b: 1)).frame(width: 30, height: 20).offset(x: 10)
  }
  .frame(width: 40, height: 20)
  .compositingGroup()
  .opacity(0.5)
  let snap = snapshot(v, viewport: SIMD2(40, 20))
  let p = try PixelHarness.render(size: (40, 20)) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(near(p[20, 10], 0, 0, 128, tol: 3))
}
