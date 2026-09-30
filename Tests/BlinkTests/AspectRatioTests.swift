import Testing
import Foundation
import ImageIO
import CoreGraphics
@testable import Blink

// Раскладка ленты (Task 2 плана 21): aspectRatio, scaledToFill, layoutPriority, overlay/background.

private let red = RGBA(r: 1, g: 0, b: 0)
private let long = "A very long author name that never ends near the badge"   // без лигатур: глиф на символ

@UIActor private func scene(_ v: some View, _ size: SIMD2<Float> = SIMD2(390, 844)) -> Scene {
  let s = Scene(viewport: size); s.setContent(v); s.commit(); return s
}
@UIActor private func rects(_ s: Scene) -> [Rect] { s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame) }
@UIActor private func texts(_ s: Scene) -> [Rect] { s.source.snapshot.ops.filter { $0.kind == .text }.map(\.frame) }
private func center(_ r: Rect) -> SIMD2<Float> { r.origin + r.size / 2 }

// MARK: - aspectRatio

/// Строка List: ширина 390, высота без предела — высота из ширины, 390 / (4/5).
@Test @UIActor func aspectRatioInAListRowTakesItsHeightFromTheWidth() {
  let s = scene(List(0..<1) { _ in Rectangle(fill: .white).aspectRatio(4.0 / 5.0) })
  #expect(rects(s).first?.size == SIMD2(390, 487.5))
}

/// 2:1 в 300×300: fit — наибольший вписанный 300×150, fill — наименьший покрывающий 600×300; оба по центру рамки
/// (корень сцены — ZStack: рамка в (0, 0)).
/// Обе оси без предела (HStack в ScrollView) — размер ребёнка, соотношение не действует.
@Test @UIActor func aspectRatioFitsOrFillsTheProposal() {
  let fit = rects(scene(Rectangle(fill: .white).aspectRatio(2).frame(width: 300, height: 300)))
  let fill = rects(scene(Rectangle(fill: .white).aspectRatio(2, contentMode: .fill).frame(width: 300, height: 300)))
  #expect(fit.first?.size == SIMD2(300, 150) && fit.first.map(center) == SIMD2(150, 150))
  #expect(fill.first?.size == SIMD2(600, 300) && fill.first.map(center) == SIMD2(150, 150))
  let free = rects(scene(ScrollView { HStack { Rectangle(fill: .white).frame(width: 30, height: 10).aspectRatio(1) } }))
  #expect(free.first?.size == SIMD2(30, 10))
}

/// Финальное ревью плана 21, пункт 6: пустая рамка соотношения с негодным r (0, < 0, ∞, NaN) под осью без предела —
/// конечный размер, как у frame без ребёнка (ось без предела — min): полоса под ней стоит у верха, а не в бесконечности.
@Test @UIActor func emptyAspectFrameWithAnInvalidRatioStaysFinite() {
  for r: Float in [0, -1, .infinity, .nan] {
    let s = scene(ScrollView {
      VStack(spacing: 0) { EmptyView().aspectRatio(r); Rectangle(fill: .white).frame(height: 10) }
    })
    #expect(rects(s).first == Rect(origin: .zero, size: SIMD2(390, 10)), "r \(r)")
  }
}

// MARK: - scaledToFill

/// PNG w×h одного цвета.
private func png(_ w: Int, _ h: Int) -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  ctx.setFillColor(CGColor(colorSpace: space, components: [0, 0.5, 1, 1])!)
  ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  CGImageDestinationFinalize(dest)
  return data as Data
}

/// GIF 8×4 из двух кадров — анимированная картинка 2:1 (кадры — ячейки атласа).
private func gif() -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 2, nil)!
  for c in [CGFloat(0), 1] {
    let ctx = CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 32, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.setFillColor(CGColor(colorSpace: space, components: [c, 1 - c, 0, 1])!)
    ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
  }
  CGImageDestinationFinalize(dest)
  return data as Data
}

/// Картинка 400×200 в рамке 100×100: fill — квад на всю рамку, uv — центральная половина по x; fit — как раньше,
/// 100×50 по центру и вся текстура. Анимированная (ячейка атласа) — центральная половина её uv.
@Test @UIActor func scaledToFillCropsTheCenterThroughUV() async throws {
  let ctx = try MetalContext.make()
  let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
  let bytes = png(400, 200), anim = ImageSource.data(gif())
  func quad(_ v: some View, key: ImageID) async -> QuadInstance? {
    let snap = scene(v.frame(width: 100, height: 100), SIMD2(100, 100)).source.snapshot
    var list = DisplayList()
    DisplayListBuilder.build(snap, images: store, into: &list)                   // запрос декода
    for _ in 0..<400 where store.status(key) == .loading { store.drain(); try? await Task.sleep(for: .milliseconds(5)) }
    DisplayListBuilder.build(snap, images: store, into: &list)
    return list.quads.first
  }
  let id = ImageRegistry.shared.id(for: .data(bytes))
  let fill = try #require(await quad(Image(data: bytes).scaledToFill(), key: id))
  #expect(fill.origin == .zero && fill.size == SIMD2(100, 100) && fill.uv0 == SIMD2(0.25, 0) && fill.uv1 == SIMD2(0.75, 1))
  let fit = try #require(await quad(Image(data: bytes).scaledToFit(), key: id))
  #expect(fit.origin == SIMD2(0, 25) && fit.size == SIMD2(100, 50) && fit.uv0 == .zero && fit.uv1 == SIMD2(1, 1))

  let a = ImageRegistry.shared.id(for: anim)
  let q = try #require(await quad(AnimatedImage(anim).scaledToFill(), key: a | ImagePayload.animatedBit))
  let cell = try #require(store.resolve(a, maxPixel: 100, animated: true))
  let span = cell.uv1 - cell.uv0
  #expect(q.size == SIMD2(100, 100))
  #expect(abs(q.uv0.x - (cell.uv0.x + span.x / 4)) < 1e-6 && abs(q.uv1.x - (cell.uv0.x + span.x * 3 / 4)) < 1e-6)
  #expect(abs(q.uv0.y - cell.uv0.y) < 1e-6 && abs(q.uv1.y - cell.uv1.y) < 1e-6)
}

// MARK: - layoutPriority

/// Имя автора рядом с бейджем в 200 pt: бейдж с приоритетом целиком, имя усечено «…», вместе не шире 200.
@Test @UIActor func layoutPriorityKeepsTheBadgeAndTruncatesTheName() throws {
  let s = scene(HStack(spacing: 4) {
    Text(long).lineLimit(1)
    Rectangle(fill: .white).frame(width: 20, height: 20).layoutPriority(1)
  }.frame(width: 200, alignment: .leading), SIMD2(1000, 100))   // экран шире: бейдж за краем стека — не за краем экрана
  let name = try #require(texts(s).first), badge = try #require(rects(s).first)
  #expect(badge.size.x == 20)
  #expect(name.size.x + 4 + badge.size.x <= 200 && abs(badge.origin.x - (name.origin.x + name.size.x + 4)) < 1e-3)
  let run = try #require(s.source.snapshot.texts.first)
  #expect(run.shaped.glyphs.count < long.count)                       // усечено: видимых глифов меньше, чем символов
}

/// Регрессия: без приоритетов стек переполняется, как раньше — имя целиком, бейдж за ним за краем.
@Test @UIActor func withoutPrioritiesAnOverflowingStackLaysOutAsBefore() throws {
  let s = scene(HStack(spacing: 4) {
    Text(long).lineLimit(1)
    Rectangle(fill: .white).frame(width: 20, height: 20)
  }.frame(width: 200, alignment: .leading), SIMD2(1000, 100))   // экран шире: бейдж за краем стека — не за краем экрана
  let name = try #require(texts(s).first), badge = try #require(rects(s).first)
  #expect(name.size.x + 4 + 20 > 200 && badge.size.x == 20 && abs(badge.origin.x - (name.origin.x + name.size.x + 4)) < 1e-3)
  #expect(s.source.snapshot.texts.first?.shaped.glyphs.count == long.count)
}

// MARK: - overlay / background

/// Накладка не растит обёртку: размер — базы (100×50), текст накладки получает предложение размером базы.
@Test @UIActor func overlayTakesTheSizeOfItsBase() throws {
  let s = scene(VStack { Rectangle(fill: .white).frame(width: 100, height: 50).overlay { Text(long) }.background(red) })
  let r = rects(s)
  #expect(r.count == 2 && r[0].size == SIMD2(100, 50) && r[1] == r[0])   // подложка обёртки == база
  let t = try #require(texts(s).first)
  #expect(t.size.x <= 100 && t.size.y <= 50 && t.origin.x >= r[0].origin.x)
}

/// `.topTrailing` — в правом верхнем углу базы; flex базы виден стеку сквозь накладку.
@Test @UIActor func overlayAlignsInTheBaseAndPassesFlexThrough() {
  let s = scene(VStack {
    Rectangle(fill: .white).frame(width: 100, height: 50)
      .overlay(alignment: .topTrailing) { Rectangle(fill: .black).frame(width: 20, height: 20) }
  })
  let r = rects(s)
  #expect(r.count == 2 && r[1] == Rect(origin: r[0].origin + SIMD2(80, 0), size: SIMD2(20, 20)))
  let flex = rects(scene(HStack(spacing: 0) {
    Rectangle(fill: .white).flexGrow(1).overlay { Rectangle(fill: .black).frame(width: 10, height: 10) }
    Rectangle(fill: red).frame(width: 100)
  }, SIMD2(300, 100)))
  #expect(flex.first?.size.x == 200)
}

/// `.background { }` — под базой (op раньше) и по её рамке.
@Test @UIActor func backgroundContentLiesUnderTheBaseAtItsSize() throws {
  let s = scene(VStack { Text("hi").background { Rectangle(fill: red) } })
  let ops = s.source.snapshot.ops
  let bg = try #require(ops.firstIndex { $0.kind == .rect }), text = try #require(ops.firstIndex { $0.kind == .text })
  #expect(bg < text && ops[bg].frame == ops[text].frame)
}
