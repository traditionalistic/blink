import Testing
import Foundation
import OSLog
@testable import Blink

// Иконки (Task 3 плана 21): SF Symbols, asset catalog, шаблонный тон.

#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

private let red = RGBA(r: 1, g: 0, b: 0)

@UIActor private func scene(_ v: some View, _ size: SIMD2<Float> = SIMD2(100, 100)) -> Scene {
  let s = Scene(viewport: size); s.setContent(v); s.commit(); return s
}
@UIActor private func imageFrame(_ s: Scene) -> Rect? { s.source.snapshot.ops.first { $0.kind == .image }?.frame }

/// Квады снимка, когда декод готов (или не случился за ~2 с): build → drain → build.
@UIActor private func quads(_ snap: FrameSnapshot, _ store: ImageStore) async -> ContiguousArray<QuadInstance> {
  var list = DisplayList()
  for _ in 0..<400 {
    DisplayListBuilder.build(snap, images: store, into: &list)
    if !list.quads.isEmpty { break }
    store.drain()
    try? await Task.sleep(for: .milliseconds(5))
  }
  return list.quads
}

/// Собственный размер символа — от размера и веса шрифта окружения: при 17 не нулевой, при 34 больше.
@Test @UIActor func symbolHasItsOwnSizeFromTheEnvironmentFont() throws {
  let small = try #require(imageFrame(scene(Image(systemName: "heart").font(.system(size: 17)))))
  let big = try #require(imageFrame(scene(Image(systemName: "heart").font(.system(size: 34)))))
  #expect(small.size.x > 0 && small.size.y > 0)
  #expect(big.size.x > small.size.x && big.size.y > small.size.y)
}

/// Растр шаблона на CPU, до GPU: непрозрачные пиксели есть, и все — белые (premultiplied: B = G = R = A).
@Test func templateSymbolRasterIsWhite() throws {
  let d = try #require(ImageDecoder.decode(.symbol(name: "heart.fill", pointSize: 17, weight: 400), maxPixel: 40,
                                           template: true))
  #expect(max(d.width, d.height) == 40)
  var opaque = 0, white = true, i = 0
  while i < d.bytes.count {
    if d.bytes[i + 3] == 255 { opaque += 1 }
    if d.bytes[i] != d.bytes[i + 3] || d.bytes[i + 1] != d.bytes[i + 3] || d.bytes[i + 2] != d.bytes[i + 3] { white = false }
    i += 4
  }
  #expect(opaque > 0 && white)
}

/// Тон квада: символ по умолчанию — шаблон, `tint` = `foregroundColor` окружения; картинка каталога по умолчанию —
/// оригинал, `tint` 1; `.renderingMode(.template)` у каталога — тоже цвет окружения.
@Test @UIActor func templateQuadTakesTheForegroundColorAndOriginalStaysWhite() async throws {
  let ctx = try MetalContext.make()
  let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
  let symbol = await quads(scene(Image(systemName: "heart").foregroundColor(red)).source.snapshot, store)
  #expect(symbol.first?.tint == SIMD4(1, 0, 0, 1))
  let asset = await quads(scene(Image("dot", bundle: .module).frame(width: 8, height: 8).foregroundColor(red))
    .source.snapshot, store)
  #expect(asset.first?.tint == SIMD4(1, 1, 1, 1))
  let tinted = await quads(scene(Image("dot", bundle: .module).renderingMode(.template).frame(width: 8, height: 8)
    .foregroundColor(red)).source.snapshot, store)
  #expect(tinted.first?.tint == SIMD4(1, 0, 0, 1))
}

/// Неизвестное имя: пустая рамка, декода нет, квада нет, не падает; в лог — одно сообщение, хотя размер спрашивали
/// дважды (два шрифта).
@Test @UIActor func unknownSymbolIsAnEmptyQuadWithOneLogMessage() async throws {
  let name = "blink.no.such.symbol.\(UUID().uuidString)"
  let start = Date()
  let ctx = try MetalContext.make()
  let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
  for size: Float in [17, 34] {
    let s = scene(Image(systemName: name).font(.system(size: size)))
    #expect(imageFrame(s).map { $0.size == .zero } ?? true)
    var list = DisplayList()
    DisplayListBuilder.build(s.source.snapshot, images: store, into: &list)
    #expect(list.quads.isEmpty)
  }
  #expect(ImageDecoder.decode(.symbol(name: name, pointSize: 17, weight: 400), maxPixel: 20, template: true) == nil)
  #expect(try await Task.detached { try logCount(name, since: start) }.value == 1)
}

/// Сколько сообщений подсистемы dev.blink с `text` записано в лог процесса с `since`. Чтение лога — секунды: вне UIActor.
private func logCount(_ text: String, since: Date) throws -> Int {
  let log = try OSLogStore(scope: .currentProcessIdentifier)
  let entries = try log.getEntries(at: log.position(date: since.addingTimeInterval(-1)),
                                   matching: NSPredicate(format: "subsystem == %@", "dev.blink"))
  return entries.compactMap { $0 as? OSLogEntryLog }.filter { $0.composedMessage.contains(text) }.count
}

/// Пиксели (Mac): красное сердце на белом — красное; других цветов, кроме красного и белого с краёв, нет.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers")) @UIActor
func redHeartOnWhiteIsRed() async throws {
  let renderer = try Renderer(context: MetalContext.make())
  let s = scene(Image(systemName: "heart.fill").font(.system(size: 40)).foregroundColor(red), SIMD2(64, 64))
  let f = try #require(imageFrame(s))
  #expect(await !quads(s.source.snapshot, renderer.images).isEmpty)
  let white = RGBA(r: 1, g: 1, b: 1)
  let px = try PixelHarness.render(size: (64, 64), clear: white, renderer: renderer) {
    DisplayListBuilder.build(s.source.snapshot, images: renderer.images, into: &$0)
  }
  #expect(near(px[Int(f.origin.x + f.size.x / 2), Int(f.origin.y + f.size.y / 2)], 255, 0, 0))
  var onlyRedAndWhite = true
  for y in 0..<64 { for x in 0..<64 where px[x, y].r < 250 || px[x, y].g != px[x, y].b { onlyRedAndWhite = false } }
  #expect(onlyRedAndWhite)
}
