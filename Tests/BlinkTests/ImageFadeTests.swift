import Testing
import Foundation
import ImageIO
import CoreGraphics
@testable import Blink

// Готовность картинки (Task 4 плана 21): fadeIn после декода, передекод под запрос крупнее.

/// PNG w×h одного цвета.
private func png(_ w: Int, _ h: Int, _ gray: CGFloat = 0.5) -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  ctx.setFillColor(CGColor(colorSpace: space, components: [gray, gray, gray, 1])!)
  ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  CGImageDestinationFinalize(dest)
  return data as Data
}

private func near(_ a: Float?, _ b: Float) -> Bool { a.map { abs($0 - b) < 1e-3 } ?? false }

private func makeStore() throws -> ImageStore {
  let ctx = try MetalContext.make()
  return ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
}

/// Тест — render thread: сливает inbox, пока `done` не станет true (≤ tries · 5 мс, по умолчанию 2 с).
private func until(_ store: ImageStore, tries: Int = 400, _ done: () -> Bool) async {
  for _ in 0..<tries where !done() {
    store.drain()
    try? await Task.sleep(for: .milliseconds(5))
  }
}

/// Снимок из одной картинки `side`×`side` в clip'е 100×100 в (x, 0); `fade` > 0 — бит затухания и длительность.
private func snapshot(_ id: ImageID, x: Float = 0, side: Float, fill: Bool = false, fade: Float = 0) -> FrameSnapshot {
  var s = FrameSnapshot()
  s.ops = [FrameSnapshot.Op(kind: .pushClip, node: 0, paint: -1, opacity: 1, frame: Rect(x: 0, y: 0, width: 100, height: 100)),
           FrameSnapshot.Op(kind: .image, node: 1, paint: ImagePayload.encode(id: id, fit: false, fill: fill, fade: fade > 0),
                            opacity: 1, frame: Rect(x: x, y: 0, width: side, height: side)),
           FrameSnapshot.Op(kind: .popClip, node: 0, paint: -1, opacity: 1, frame: .zero)]
  if fade > 0 { s.imageFades = [fade] }
  return s
}

/// Сцена под часами кадров: `next(t)` — nextFrame со временем показа t, `alpha` — opacity квада последнего кадра.
@UIActor private final class Clock {
  let store: ImageStore
  let scene = Scene(viewport: SIMD2(100, 100))
  var frame = FrameBatches()

  init(_ v: some View) throws {
    store = try makeStore()
    scene.setContent(v)
    scene.commit()
  }

  func next(_ t: Double) -> Bool {
    scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, images: store, nextFrameTime: t))
  }

  var alpha: Float? { frame.quads.first?.tint.w }

  /// Кадры в момент t, пока не появится квад (декод готов).
  func warm(at t: Double) async {
    _ = next(t)
    for _ in 0..<400 where frame.quads.isEmpty {
      try? await Task.sleep(for: .milliseconds(5))
      _ = next(t)
    }
  }
}

/// Не готова на первом кадре (квад на экране, декод в фоне) → проявляется за duration от первого кадра с текстурой:
/// opacity 0 → 1 по часам кадров, кадры строятся на каждом тике до конца затухания, потом — тишина.
@Test @UIActor func missedImageFadesInOverDuration() async throws {
  let c = try Clock(Image(data: png(34, 34, 0.3)).fadeIn().frame(width: 34, height: 34))
  await c.warm(at: 10)
  #expect(c.alpha == 0)
  var ramp: [Float] = []
  for t in [10.05, 10.1, 10.15] {
    #expect(c.next(t))                     // nextImageFrame держит кадры, хотя снимок и скроллы те же
    ramp.append(c.alpha ?? -1)
  }
  #expect(near(ramp[0], 0.25) && near(ramp[1], 0.5) && near(ramp[2], 0.75))
  #expect(c.next(10.2) && c.alpha == 1)
  #expect(!c.next(10.25) && !c.next(11))   // затухание кончилось — кадры не строятся
}

/// Без `fadeIn` — как раньше: та же пропущенная картинка появляется сразу с opacity 1 и кадров не просит.
@Test @UIActor func withoutFadeInMissedImageAppearsAtOnce() async throws {
  let c = try Clock(Image(data: png(34, 34, 0.35)).frame(width: 34, height: 34))
  await c.warm(at: 10)
  #expect(c.alpha == 1)
  #expect(!c.next(10.05))
}

/// Готовая до первого показа (prefetch: декод запрошен, пока квад вне clip'а) — opacity 1 сразу, кадров не просит.
@Test func prefetchedImageAppearsWithoutFade() async throws {
  let store = try makeStore()
  let id = ImageRegistry.shared.id(for: .data(png(34, 34, 0.4)))
  var list = DisplayList()
  DisplayListBuilder.build(snapshot(id, x: 200, side: 34, fade: 0.2), images: store, time: 5, into: &list)
  await until(store) { store.status(id) != .loading }
  DisplayListBuilder.build(snapshot(id, x: 200, side: 34, fade: 0.2), images: store, time: 5.1, into: &list)
  #expect(store.status(id) == .ready && list.quads.isEmpty)
  DisplayListBuilder.build(snapshot(id, side: 34, fade: 0.2), images: store, time: 5.2, into: &list)
  #expect(list.quads.first?.tint.w == 1 && list.nextImageFrame == .infinity)
}

/// `fadeIn` доходит до снимка: бит затухания в payload op'а и длительность в `imageFades` по порядку op'ов — у
/// `Image` и `AnimatedImage`; картинка без `fadeIn` бита не несёт.
@Test @UIActor func fadeInTravelsAsPayloadBitAndSideTable() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack {
    Image(data: png(4, 4, 0.1)).fadeIn(duration: 0.5).frame(width: 10, height: 10)
    Image(data: png(4, 4, 0.2)).frame(width: 10, height: 10)
    AnimatedImage(.data(png(4, 4, 0.3))).fadeIn().frame(width: 10, height: 10)
  })
  s.commit()
  let ops = s.source.snapshot.ops.filter { $0.kind == .image }
  #expect(ops.map { ImagePayload.isFading($0.paint) } == [true, false, true])
  #expect(s.source.snapshot.imageFades == [0.5, 0.2])
}

/// Запрос 72 px после декода под 34 — второй декод; пока он идёт, квад со старой текстурой. Запрос меньше 1.5× (50)
/// не передекодирует.
@Test func biggerRequestRedecodesAndKeepsOldTextureMeanwhile() async throws {
  let store = try makeStore()
  let id = ImageRegistry.shared.id(for: .data(png(100, 100, 0.45)))
  var list = DisplayList()
  func build(_ side: Float) -> QuadInstance? {
    DisplayListBuilder.build(snapshot(id, side: side), images: store, into: &list)
    return list.quads.first
  }
  _ = build(34)
  await until(store) { store.status(id) != .loading }
  let old = try #require(build(34))
  #expect(store.bytes == 34 * 34 * 4)
  _ = build(50)
  await until(store, tries: 40) { store.bytes != 34 * 34 * 4 }   // 0.2 с: второго декода нет
  #expect(store.bytes == 34 * 34 * 4)
  #expect(build(72)?.slot == old.slot)                // декод под 72 в фоне — рисуется прежняя текстура
  await until(store) { store.bytes == 72 * 72 * 4 }
  #expect(store.bytes == 72 * 72 * 4)                 // старая текстура отдана
  #expect(build(72).map { $0.slot != old.slot } == true)
}

/// Финальное ревью плана 21, пункт 8: передекод, пришедший, когда картинку не просили `staleFrames` кадров (строка
/// уехала за край prefetch'а), текстуру не заводит — остаётся старая; строка вернулась — запрос уходит снова.
@Test func staleRedecodeKeepsTheOldTextureUntilAskedAgain() async throws {
  let store = try makeStore()
  let id = ImageRegistry.shared.id(for: .data(png(100, 100, 0.35)))
  var list = DisplayList()
  func build(_ side: Float) { DisplayListBuilder.build(snapshot(id, side: side), images: store, into: &list) }
  build(34)
  await until(store) { store.status(id) != .loading }
  build(72)
  try await Task.sleep(for: .milliseconds(200))                   // декод под 72 — в inbox, не слит
  for _ in 0..<DecodeQueue.staleFrames { store.beginFrame() }
  store.drain()
  #expect(store.bytes == 34 * 34 * 4)
  build(72)
  await until(store) { store.bytes == 72 * 72 * 4 }
  #expect(store.bytes == 72 * 72 * 4)
}

/// scaledToFill (передано из Task 2): запрос покрывающий — max(px.x, px.y·w/h) × max(px.y, px.x·h/w) — уже у первого
/// декода (пропорции — из заголовка ImageIO), видимая после обрезки часть в полном разрешении рамки, второго декода нет:
/// 2:1 в рамке 40×40 — 80×40; 4:3 в 30×30 — 40×30 (меньше 1.5× рамки: передекод по порогу его бы не дал).
@Test(arguments: [(200, 100, 40, 80, 40), (400, 300, 30, 40, 30)])
func fillDecodesTheCoveringSizeAtOnce(_ c: (w: Int, h: Int, side: Float, dw: Int, dh: Int)) async throws {
  let store = try makeStore()
  let id = ImageRegistry.shared.id(for: .data(png(c.w, c.h, 0.55)))
  var list = DisplayList()
  DisplayListBuilder.build(snapshot(id, side: c.side, fill: true), images: store, into: &list)
  await until(store) { store.status(id) != .loading }
  #expect(store.bytes == c.dw * c.dh * 4)
  DisplayListBuilder.build(snapshot(id, side: c.side, fill: true), images: store, into: &list)
  await until(store, tries: 40) { store.bytes != c.dw * c.dh * 4 }   // 0.2 с: второго декода нет
  #expect(store.bytes == c.dw * c.dh * 4)
  #expect(list.quads.first?.size == SIMD2(c.side, c.side))
}
