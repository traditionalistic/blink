import Testing
@testable import Blink

private struct Card: View {
  var shape: ClipShape
  var angle: Float = 0
  var body: some View {
    ZStack(alignment: .topLeading) {
      Rectangle(fill: .white).frame(width: 40, height: 40)
    }
    .frame(width: 40, height: 40)
    .clipShape(shape)
    .rotationEffect(.degrees(angle))
    .offset(x: 10, y: 10)
  }
}

@UIActor private func snapshot(_ v: some View) -> FrameSnapshot {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

@Test @UIActor func roundedClipCarriesItsShapeIntoTheSnapshot() {
  let snap = snapshot(Card(shape: .roundedRect(cornerRadius: 8)))
  let push = snap.ops.first { $0.kind == .pushClip }!
  #expect(push.paint == 0 && snap.clipShapes.count == 1)
  #expect(snap.clipShapes[0].radii == SIMD4(repeating: 8) && snap.clipShapes[0].frame == Rect(x: 10, y: 10, width: 40, height: 40))
}

@Test @UIActor func plainClipHasNoShapeButARotatedOneDoes() {
  #expect(snapshot(Card(shape: .rect)).ops.first { $0.kind == .pushClip }!.paint == -1)
  let rotated = snapshot(Card(shape: .rect, angle: 30))
  let push = rotated.ops.first { $0.kind == .pushClip }!
  #expect(push.paint == 0 && rotated.clipShapes[0].radii == .zero && rotated.clipShapes[0].transform != 0)
}

@Test @UIActor func displayListStampsTheShapeAndInvertsTheScreenTransform() {
  var list = DisplayList()
  DisplayListBuilder.build(snapshot(Card(shape: .roundedRect(cornerRadius: 8))), into: &list)
  #expect(list.shapes.count == 2 && list.rects.allSatisfy { $0.shape == 1 })   // белый квадрат касается углов формы
  #expect(list.shapes[1].inverse.apply(SIMD2(11, 11)) == SIMD2(1, 1) && list.shapes[1].size == SIMD2(40, 40))
  var plain = DisplayList()
  DisplayListBuilder.build(snapshot(Card(shape: .rect)), into: &plain)
  #expect(plain.shapes.count == 1 && plain.rects.allSatisfy { $0.shape == 0 })
}

@Test @UIActor func capsuleAndCornerRadiusMapToRadii() {
  #expect(ClipShape.capsule.radii == SIMD4(repeating: 1e5) && ClipShape.rect.radii == .zero)
  let snap = snapshot(Rectangle(fill: .white).frame(width: 20, height: 20).cornerRadius(6))
  #expect(snap.clipShapes.first?.radii == SIMD4(repeating: 6))
}

@Test @UIActor func roundedClipRendersRoundCorners() throws {
  let snap = snapshot(Card(shape: .roundedRect(cornerRadius: 20)))
  let p = try PixelHarness.render(size: (100, 100)) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(p[11, 11].r < 10 && p[30, 30].r > 245 && p[30, 11].r > 200)   // угол срезан, центр и середина стороны — белые
}

/// Карточка 100×60 со скруглением 12 и отступом 16 внутри: полоса 68×28 вдали от углов, полоса во всю ширину — в углах.
private struct Padded: View {
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(height: 30)                  // касается верхних углов
      Rectangle(fill: RGBA(r: 0, g: 0, b: 1)).frame(height: 30).padding(Insets(leading: 16, trailing: 16))   // вдали от углов
    }
    .frame(width: 100, height: 60)
    .cornerRadius(12)
  }
}

@Test @UIActor func rectsAwayFromTheCornersKeepNoShapeAndStayOpaque() {
  var list = DisplayList()
  DisplayListBuilder.build(snapshot(Padded()), into: &list)
  let white = list.rects.first { $0.color0 == SIMD4(1, 1, 1, 1) }!, blue = list.rects.first { $0.color0 == SIMD4(0, 0, 1, 1) }!
  #expect(white.shape == 1 && blue.shape == 0)
  var frame = FrameBatches()
  BatchBuilder.build(list, into: &frame)
  #expect(frame.opaque.reduce(0) { $0 + Int($1.count) } == 1)   // синий — в непрозрачном проходе, белый — в прозрачном
}

// MARK: - I1 (финальная волна плана 11): форма clip'а под сдвигом скролла и при scale ≠ 1.
// Три сценария reviewer'а (E1, E4, E17): доказано мутацией — дроп `-list.translation` у shape frame/bands
// (DisplayListBuilder.swift) и `/ u.scale` у обоих фрагментов (Shaders.metal) ломает именно эти тесты.

/// E1: скруглённая карточка внутри ScrollView, сдвинутого на 20 на render thread.
private struct ScrolledCard: View {
  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0)).frame(width: 100, height: 30)
        Rectangle(fill: .white).frame(width: 40, height: 40).cornerRadius(20)
        Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0)).frame(width: 100, height: 300)
      }
    }
    .frame(width: 100, height: 100)
  }
}

@Test @UIActor func shapeFollowsScrollDelta() throws {
  let s = snapshot(ScrolledCard())
  let p = try PixelHarness.render(size: (100, 100)) { DisplayListBuilder.build(s, scrollDeltas: [SIMD2(0, 20)], into: &$0) }
  // карточка на экране: (30, 10, 40, 40), круг r 20
  #expect(p[31, 11].r < 10 && p[68, 48].r < 10)
  #expect(p[50, 30].r > 245 && p[50, 11].r > 200 && p[31, 30].r > 200)
}

/// E4: рендер при scale 2 — фрагмент делит экранную позицию на `u.scale`.
@Test @UIActor func shapeCutsCorrectlyAtScale2() throws {
  let v = ZStack { Rectangle(fill: .white).frame(width: 40, height: 40) }.frame(width: 40, height: 40).cornerRadius(20).offset(x: 10, y: 10)
  let s = snapshot(ZStack(alignment: .topLeading) { v }.frame(width: 100, height: 100, alignment: .topLeading))
  let p = try PixelHarness.render(size: (200, 200), scale: 2) { DisplayListBuilder.build(s, scale: 2, into: &$0) }
  #expect(p[22, 22].r < 10 && p[60, 60].r > 245 && p[60, 22].r > 200 && p[98, 98].r < 10)
}

/// E17: форма внутри скролла, который сам стоит под повёрнутым контейнером — цепочка `ClipShapeInfo.transform`
/// (полная) плюс сдвиг скролла на render thread обязаны совпасть.
private struct RotatedScrollCard: View {
  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0)).frame(width: 100, height: 30)
        Rectangle(fill: .white).frame(width: 40, height: 40).cornerRadius(20)
        Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0)).frame(width: 100, height: 300)
      }
    }
    .frame(width: 100, height: 100).rotationEffect(.degrees(90))
  }
}

@Test @UIActor func shapeInScrollUnderRotationTracksTheFullChain() throws {
  let s = snapshot(RotatedScrollCard())
  let p = try PixelHarness.render(size: (100, 100)) { DisplayListBuilder.build(s, scrollDeltas: [SIMD2(0, 20)], into: &$0) }
  #expect(p[70, 50].r > 245 && p[88, 50].r > 200 && p[52, 50].r > 200)
  #expect(p[52, 32].r < 10 && p[88, 68].r < 10)
}

/// I1 (структурный assert для сдвига «креста»): карточка со скруглением внутри скролла со сдвигом — средняя
/// full-width полоса (вдали от углов только по Y — классифицируется исключительно h-band'ом, у которого Y полностью
/// зависит от сдвинутой позиции карточки) обязана остаться непрозрачной (shape 0) на СДВИНУТОЙ позиции. Полоса во
/// всю ширину — намеренно: v-band (не сужен по Y) замаскировал бы ошибку сдвига по Y, если бы полоса была узкой
/// по X (как в `Padded`) — E2 этого тоже не проверяет: там форма стоит вне скролла.
private struct ScrolledMiddleBand: View {
  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0)).frame(width: 100, height: 20)
        VStack(spacing: 0) {
          Rectangle(fill: .white).frame(width: 100, height: 20)              // верх, касается верхних углов
          Rectangle(fill: RGBA(r: 0, g: 0, b: 1)).frame(width: 100, height: 20)   // середина, вся ширина, вдали от углов по Y
          Rectangle(fill: RGBA(r: 0, g: 1, b: 0)).frame(width: 100, height: 20)   // низ, касается нижних углов
        }
        .frame(width: 100, height: 60)
        .cornerRadius(12)
        Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0)).frame(width: 100, height: 300)
      }
    }
    .frame(width: 100, height: 100)
  }
}

@Test @UIActor func bandShiftsWithScrollSoInteriorRectStaysOpaque() {
  var list = DisplayList()
  DisplayListBuilder.build(snapshot(ScrolledMiddleBand()), scrollDeltas: [SIMD2(0, 20)], into: &list)
  let white = list.rects.first { $0.color0 == SIMD4(1, 1, 1, 1) }!, blue = list.rects.first { $0.color0 == SIMD4(0, 0, 1, 1) }!
  #expect(white.shape == 1 && blue.shape == 0)
}

// MARK: - M1 (финальная волна плана 11): повёрнутый ScrollView/List — overscan вне viewport'а.

/// E6: повёрнутый на 45° ScrollView 40×40 со сдвигом (30, 30) — viewport по факту ромб, но раньше резался только
/// bbox-scissor'ом, и overscan-контент списка (ниже видимой области) был виден в bbox-углах, вне ромба. Контент —
/// один прямоугольник (не строки List встык): так у центра нет шва между соседними AA-краями под поворотом.
private struct RotatedScroll: View {
  var body: some View {
    ZStack(alignment: .topLeading) {
      ScrollView {
        Rectangle(fill: .white).frame(width: 40, height: 500)
      }
      .frame(width: 40, height: 40).rotationEffect(.degrees(45)).offset(x: 30, y: 30)
    }
  }
}

@Test @UIActor func rotatedScrollViewportIsCutByShapeNotJustBoundingBox() throws {
  let s = snapshot(RotatedScroll())
  let p = try PixelHarness.render(size: (100, 100)) { DisplayListBuilder.build(s, into: &$0) }
  #expect(p[26, 72].r < 10 && p[74, 72].r < 10)   // bbox-углы вне ромба viewport'а — фон, не overscan-строка
  #expect(p[50, 50].r > 245)                      // центр — внутри viewport'а, строки списка белые
}

// MARK: - M2 (финальная волна плана 11): осевая форма не должна рвать батч квадов.

/// N строк: «аватар» (Text в осевой скруглённой capsule-форме) + «подпись» (Text вне неё), как в ListRowView.
/// До фикса каждый pushClip аватара заводил новый scissor — квады рвались на ~2 батча на строку (аватар/подпись).
private struct QuadRow: View {
  let i: Int
  var body: some View {
    HStack(spacing: 4) {
      Text("A").frame(width: 20, height: 20).clipShape(.capsule)
      Text("Row \(i)")
    }
  }
}
private struct QuadRows: View {
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<8) { QuadRow(i: $0) }
    }
  }
}

@Test @UIActor func axisAlignedShapedClipKeepsQuadBatchesMerged() throws {
  let ctx = try MetalContext.make()
  let atlas = GlyphAtlas(device: ctx.device, textures: TextureTable(device: ctx.device))
  let s = Scene(viewport: SIMD2(200, 300))
  s.setContent(QuadRows())
  s.commit()
  var list = DisplayList()
  DisplayListBuilder.build(s.source.snapshot, glyphs: atlas, into: &list)
  var frame = FrameBatches()
  BatchBuilder.build(list, into: &frame)
  let quadBatches = frame.transparent.filter { $0.kind == .quad }
  #expect(!list.quads.isEmpty)
  #expect(quadBatches.count <= 2, "аватар/подпись квады по строкам должны сливаться в один прогон батча")
}
