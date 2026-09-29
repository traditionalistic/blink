import Testing
import Foundation
import Metal
import ImageIO
import CoreGraphics
@testable import Blink

private let rgb: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1)]

/// GIF side×side: кадр k залит colors[k], длительность delays[k] (с).
private func makeGIF(_ colors: [(CGFloat, CGFloat, CGFloat)], delays: [Double], side: Int = 8) -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, colors.count, nil)!
  CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
  for (c, d) in zip(colors, delays) {
    let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.setFillColor(CGColor(colorSpace: space, components: [c.0, c.1, c.2, 1])!)
    ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
    CGImageDestinationAddImage(dest, ctx.makeImage()!,
                               [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: d]] as CFDictionary)
  }
  CGImageDestinationFinalize(dest)
  return data as Data
}

/// Тест играет роль render thread'а: сливает inbox, пока запись не выйдет из загрузки (≤ 2 с).
private func settle(_ store: ImageStore, _ key: ImageID) async {
  for _ in 0..<400 {
    store.drain()
    if store.status(key) != .loading { return }
    try? await Task.sleep(for: .milliseconds(5))
  }
}

private func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-3 } ?? false }

@Test func decoderReadsGIFFramesAndDelaysIntoAtlas() throws {
  let gif = makeGIF(rgb, delays: [0.1, 0.2, 0.3])
  let d = try #require(ImageDecoder.decode(.data(gif), maxPixel: 64, animated: true))
  #expect(d.delays.count == 3 && near(d.delays[0], 0.1) && near(d.delays[1], 0.2) && near(d.delays[2], 0.3))
  // 3 кадра 8×8 с рамкой в 1 px — сетка 2×2 ячеек 10×10
  #expect(d.cell == SIMD2(8, 8) && d.cols == 2 && d.width == 20 && d.height == 20)
  func px(_ x: Int, _ y: Int) -> (b: UInt8, g: UInt8, r: UInt8) {
    let i = (y * d.width + x) * 4
    return (d.bytes[i], d.bytes[i + 1], d.bytes[i + 2])
  }
  #expect(px(5, 5).r > 200 && px(15, 5).g > 200 && px(5, 15).b > 200)     // кадры 0, 1, 2 — ячейки (0,0), (1,0), (0,1)
  #expect(px(0, 0).r > 200 && px(19, 9).g > 200 && px(10, 5).g > 200)     // рамка — копия края своего кадра
  let still = try #require(ImageDecoder.decode(.data(gif), maxPixel: 64))  // не анимированная — первый кадр
  #expect(still.delays.isEmpty && still.width == 8 && still.height == 8)
}

@Test func decoderClampsTinyDelaysAndThinsLongAnimations() throws {
  let short = try #require(ImageDecoder.decode(.data(makeGIF(Array(rgb.prefix(2)), delays: [0.01, 0.05])), maxPixel: 8,
                                               animated: true))
  #expect(near(short.delays[0], 0.1) && near(short.delays[1], 0.05))         // < 0.02 с → 0.1 с, как у браузеров
  // 130 кадров > 120: каждый второй, длительности пропущенных — оставленным
  let long = makeGIF((0..<130).map { rgb[$0 % 3] }, delays: Array(repeating: 0.05, count: 130), side: 2)
  let d = try #require(ImageDecoder.decode(.data(long), maxPixel: 8, animated: true))
  #expect(d.delays.count == 65 && near(d.delays[0], 0.1) && near(d.delays.reduce(0, +), 6.5))
}

/// Лимит байт — на всю сетку атласа с пустыми ячейками (M1 ревью Task 3): 7 кадров 740×740 (ячейка 742² · 4 ≈ 2.2 МБ,
/// cap 7) сеткой 3×3 дали бы 19.8 МБ — шаг растёт, пока сетка не влезет в 16 МБ.
@Test func atlasGridFitsTheByteCap() throws {
  let gif = makeGIF((0..<7).map { rgb[$0 % 3] }, delays: Array(repeating: 0.1, count: 7), side: 740)
  let d = try #require(ImageDecoder.decode(.data(gif), maxPixel: 740, animated: true))
  #expect(d.width * d.height * 4 <= ImageDecoder.maxAtlasBytes)
  #expect(d.delays.count > 1 && near(d.delays.reduce(0, +), 0.7))      // длительность цикла та же
}

/// Один оставленный кадр (кадр 1500² больше половины лимита) — статичная картинка: без атласа и без перестроек раз в
/// цикл (M3 ревью Task 3).
@Test func oneKeptFrameDecodesAsAStaticImage() throws {
  let gif = makeGIF(Array(rgb.prefix(2)), delays: [0.1, 0.1], side: 1500)
  let d = try #require(ImageDecoder.decode(.data(gif), maxPixel: 1500, animated: true))
  #expect(d.delays.isEmpty && d.width == 1500 && d.height == 1500)
}

/// Многокадровый TIFF (как ICO/HEIF-коллекция) — не анимация: у кадра 0 нет словаря GIF/PNG/WebP, первый кадр
/// статично (M4 ревью Task 3).
@Test func multiFrameTIFFIsNotAnAnimation() throws {
  let space = CGColorSpaceCreateDeviceRGB()
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 2, nil)!
  for c in rgb.prefix(2) {
    let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.setFillColor(CGColor(colorSpace: space, components: [c.0, c.1, c.2, 1])!)
    ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  }
  CGImageDestinationFinalize(dest)
  #expect(CGImageSourceGetCount(try #require(CGImageSourceCreateWithData(data, nil))) == 2)
  let d = try #require(ImageDecoder.decode(.data(data as Data), maxPixel: 64, animated: true))
  #expect(d.delays.isEmpty && d.width == 8 && d.height == 8)
}

/// APNG — задержки из `{PNG}` (ключи APNG). WebP ImageIO не пишет: его ветка `delay` тестом не покрыта.
@Test func decoderReadsAPNGDelays() throws {
  let space = CGColorSpaceCreateDeviceRGB()
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 2, nil)!
  for (c, d) in zip(rgb, [0.1, 0.25]) {
    let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.setFillColor(CGColor(colorSpace: space, components: [c.0, c.1, c.2, 1])!)
    ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    CGImageDestinationAddImage(dest, ctx.makeImage()!,
                               [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: d]] as CFDictionary)
  }
  CGImageDestinationFinalize(dest)
  let d = try #require(ImageDecoder.decode(.data(data as Data), maxPixel: 8, animated: true))
  #expect(d.delays.count == 2 && near(d.delays[0], 0.1) && near(d.delays[1], 0.25) && d.cell == SIMD2(4, 4))
}

@Test func storeResolvesAnimatedFrameByTimeInLoop() async throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let store = ImageStore(device: ctx.device, textures: table)
  let id = ImageRegistry.shared.id(for: .data(makeGIF(rgb, delays: [0.1, 0.2, 0.3])))
  store.beginFrame()
  #expect(store.resolve(id, maxPixel: 64, animated: true, time: 0.05) == nil)
  await settle(store, id | ImagePayload.animatedBit)
  let r = [0.05, 0.15, 0.45, 0.65].map { store.resolve(id, maxPixel: 64, animated: true, time: $0) }
  #expect(r.map { $0?.frame } == [0, 1, 2, 0])                                // 0.65 — второй круг
  #expect(near(r[0]?.next, 0.1) && near(r[1]?.next, 0.3) && near(r[2]?.next, 0.6) && near(r[3]?.next, 0.7))
  #expect(r.allSatisfy { $0?.slot == r[0]?.slot } && table.freeSlots == TextureTable.capacity - 1)   // один слот на все кадры
  #expect(store.bytes == 20 * 20 * 4)
  // кадр 1 — ячейка (1, 0) атласа 20×20 без рамки; размер — кадра, не атласа
  #expect(r[1]?.uv0 == SIMD2(11, 1) / 20 && r[1]?.uv1 == SIMD2(19, 9) / 20 && r[1]?.size == SIMD2(8, 8))
  // та же картинка статичной — своя запись: первый запрос ставит свой декод
  #expect(store.resolve(id, maxPixel: 64) == nil && store.status(id) == .loading)
}

/// Картинка в своей FrameSnapshot под SnapshotSource; `next(t)` — nextFrame со временем показа t.
private final class Harness {
  let store: ImageStore
  let source = SnapshotSource()
  var frame = FrameBatches()

  init(_ image: ImageSource, animated: Bool) throws {
    let ctx = try MetalContext.make()
    store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    var tree = RenderTree()
    let root = tree.makeNode(.zstack)
    let n = tree.makeImage(ImageRegistry.shared.id(for: image), fit: true, animated: animated)
    tree.appendChild(n, to: root)
    tree.layout(root: root, constraints: .tight(SIMD2(16, 16)))
    var snap = FrameSnapshot()
    SnapshotBuilder.build(tree, root: root, viewport: SIMD2(16, 16), into: &snap)
    snap.generation = 1
    source.publish(snap)
  }

  func next(_ t: Double) -> Bool {
    source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, images: store, nextFrameTime: t))
  }

  /// Первый кадр и ожидание декода: квад появился.
  func warm(at t: Double) async {
    _ = next(t)
    var attempts = 0
    while frame.quads.isEmpty, attempts < 200 {
      try? await Task.sleep(for: .milliseconds(10))
      _ = next(t)
      attempts += 1
    }
  }
}

/// Решение 3 плана 17: кадр перестраивается, только когда время показа перешло границу кадра GIF'а. 60 с — 100 кругов
/// по 0.6 с: фаза = t − 60.
@Test func animatedImageRebuildsOnlyAtFrameBoundaries() async throws {
  let h = try Harness(.data(makeGIF(rgb, delays: [0.1, 0.2, 0.3])), animated: true)
  await h.warm(at: 60.01)
  #expect(h.frame.quads.count == 1)
  let uv0 = h.frame.quads[0].uv0
  #expect(!h.next(60.05) && !h.next(60.099))                                // внутри кадра 0
  #expect(h.next(60.101) && h.frame.quads[0].uv0 != uv0)                    // кадр 1
  let uv1 = h.frame.quads[0].uv0
  #expect(!h.next(60.2) && !h.next(60.299))
  #expect(h.next(60.301) && h.frame.quads[0].uv0 != uv1)                    // кадр 2
  #expect(!h.next(60.5) && h.next(60.601) && h.frame.quads[0].uv0 == uv0)   // снова кадр 0
}

/// Решение M1 ревью Task 4: кадр GIF выбирается по времени показа строящегося кадра (`presentationTime`), а не
/// следующего (`nextFrameTime` — для анимаций UIActor'а).
@Test func animatedFrameFollowsPresentationTime() async throws {
  let h = try Harness(.data(makeGIF(rgb, delays: [0.1, 0.2, 0.3])), animated: true)
  await h.warm(at: 60.01)
  func next(_ p: Double) -> Bool {
    h.source.nextFrame(into: &h.frame, context: FrameContext(targetTime: 0, images: h.store, nextFrameTime: p + 1.0 / 60,
                                                             presentationTime: p))
  }
  #expect(!next(60.09))                          // следующий vsync (60.107) уже в кадре 1, строящийся — ещё в кадре 0
  #expect(next(60.101))
}

/// Анимированных в кадре нет (та же GIF статичной `Image`) — время идёт, а кадры не строятся, как раньше.
@Test func sceneWithoutAnimatedImagesStaysQuiet() async throws {
  let h = try Harness(.data(makeGIF(rgb, delays: [0.1, 0.2, 0.3])), animated: false)
  await h.warm(at: 60.01)
  #expect(h.frame.quads.count == 1)
  #expect(!h.next(60.2) && !h.next(61) && !h.next(1000.5))
}

/// Вне clip'а анимированная декодируется (prefetch), но не тикает: nextImageFrame остаётся ∞.
@Test func offscreenAnimatedImageDoesNotTick() async throws {
  let ctx = try MetalContext.make()
  let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
  let id = ImageRegistry.shared.id(for: .data(makeGIF(rgb, delays: [0.1, 0.2, 0.3])))
  func build(at origin: Float) -> DisplayList {
    var snap = FrameSnapshot()
    snap.ops = [FrameSnapshot.Op(kind: .pushClip, node: 0, paint: -1, opacity: 1, frame: Rect(x: 0, y: 0, width: 10, height: 10)),
                FrameSnapshot.Op(kind: .image, node: 1, paint: ImagePayload.encode(id: id, fit: false, animated: true),
                                 opacity: 1, frame: Rect(x: origin, y: origin, width: 8, height: 8)),
                FrameSnapshot.Op(kind: .popClip, node: 0, paint: -1, opacity: 1, frame: .zero)]
    var list = DisplayList()
    DisplayListBuilder.build(snap, images: store, time: 0.05, into: &list)
    return list
  }
  _ = build(at: 50)
  await settle(store, id | ImagePayload.animatedBit)
  let off = build(at: 50)
  #expect(store.status(id | ImagePayload.animatedBit) == .ready && off.quads.isEmpty && off.nextImageFrame == .infinity)
  let on = build(at: 0)
  #expect(on.quads.count == 1 && near(on.nextImageFrame, 0.1))
}

#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

/// Кадр по времени на экране: GIF 8×8 растянут в 32×32 (×4) — у края ячейки билинейная выборка не берёт соседний кадр
/// атласа (рамка — копия края).
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func animatedFramePixelsComeFromItsCellOnly() async throws {
  let renderer = try Renderer(context: MetalContext.make())
  let id = ImageRegistry.shared.id(for: .data(makeGIF(rgb, delays: [0.1, 0.2, 0.3])))
  var snap = FrameSnapshot()
  snap.viewport = SIMD2(32, 32)
  snap.ops.append(FrameSnapshot.Op(kind: .image, node: 0, paint: ImagePayload.encode(id: id, fit: false, animated: true),
                                   opacity: 1, frame: Rect(x: 0, y: 0, width: 32, height: 32)))
  func render(_ t: Double) throws -> Pixels {
    try PixelHarness.render(size: (32, 32), renderer: renderer) { list in
      DisplayListBuilder.build(snap, images: renderer.images, time: t, into: &list)
    }
  }
  _ = try render(0.15)
  await settle(renderer.images, id | ImagePayload.animatedBit)
  let green = try render(0.15), blue = try render(0.45)
  for (x, y) in [(0, 0), (16, 16), (31, 0), (0, 31), (31, 31)] {
    #expect(near(green[x, y], 0, 255, 0) && near(blue[x, y], 0, 0, 255), "(\(x), \(y))")
  }
}

/// F7.5 финального ревью: GIF внутри группы-слоя (`compositingGroup()` при opacity < 1 — свой офскрин). На границе
/// кадра GIF кадр перестраивается без UIActor, и слой рисуется заново с новым кадром атласа: пиксели слоя меняют цвет.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func animatedImageInsideAGroupLayerTicks() async throws {
  let renderer = try Renderer(context: MetalContext.make())
  let gif = ImageSource.data(makeGIF(rgb, delays: [0.1, 0.2, 0.3]))
  let scene = await Task { @UIActor () -> Scene in
    let s = Scene(viewport: SIMD2(32, 32))
    s.setContent(AnimatedImage(gif, fit: false).frame(width: 32, height: 32).compositingGroup().opacity(0.5))
    s.commit()
    return s
  }.value
  #expect(scene.source.snapshot.ops.contains { $0.kind == .pushGroup })
  var frame = FrameBatches()
  func next(_ t: Double) -> Bool {
    scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, images: renderer.images, nextFrameTime: t))
  }
  func center() -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) { PixelHarness.render(frame, size: (32, 32), renderer: renderer)[16, 16] }
  _ = next(60.05)
  var attempts = 0
  while center().r < 100, attempts < 200 {                     // декод в фоне: кадр 0 (красный) в слое 0.5
    try await Task.sleep(for: .milliseconds(10))
    _ = next(60.05)
    attempts += 1
  }
  #expect(near(center(), 128, 0, 0, tol: 3))
  #expect(!next(60.09))                                          // внутри кадра 0 — тишина
  #expect(next(60.101))                                          // граница кадра — перестройка
  #expect(near(center(), 0, 128, 0, tol: 3))                     // слой нарисован заново: кадр 1 (зелёный)
}

@Test func payloadKeepsAnimatedBitApartFromIdAndFit() {
  let id = ImagePayload.maxID
  let p = ImagePayload.encode(id: id, fit: true, animated: true)
  #expect(ImagePayload.decode(p) == (id, true) && ImagePayload.isAnimated(p))
  #expect(!ImagePayload.isAnimated(ImagePayload.encode(id: id, fit: true)))
}
