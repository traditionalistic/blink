import Testing
import Foundation
import ImageIO
import CoreGraphics
@testable import Blink

#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

/// 4×4 PNG: левая половина красная, правая синяя, непрозрачный.
/// Заливка через CGColor(colorSpace:components:) в цветовом пространстве контекста, а не
/// CGColor(red:green:blue:alpha:) (deviation: последний по умолчанию берёт "Generic RGB Profile", отличный
/// от CGColorSpaceCreateDeviceRGB() на этой системе, и CoreGraphics цветоматчит заливку в пикселях с
/// заметной цветовой примесью — тест ниже сравнивает пиксели почти точно).
private func makePNG() -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  ctx.setFillColor(CGColor(colorSpace: space, components: [1, 0, 0, 1])!); ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
  ctx.setFillColor(CGColor(colorSpace: space, components: [0, 0, 1, 1])!); ctx.fill(CGRect(x: 2, y: 0, width: 2, height: 4))
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  CGImageDestinationFinalize(dest)
  return data as Data
}

@Test func decoderDownsamplesToPremultipliedBGRA() throws {
  let d = try #require(ImageDecoder.decode(.data(makePNG()), maxPixel: 2))
  #expect(d.width == 2 && d.height == 2 && d.bytes.count == 16)
  #expect(d.bytes[2] > 200 && d.bytes[0] < 50 && d.bytes[3] == 255)   // левый пиксель: R — байт 2 (BGRA)
  #expect(d.bytes[4] > 200 && d.bytes[6] < 50)                        // правый: B — байт 0 второго пикселя
  #expect(ImageDecoder.decode(.data(Data([1, 2, 3])), maxPixel: 8) == nil)
}

@Test func registryAssignsStableIds() {
  let a = ImageRegistry.shared.id(for: .file(URL(fileURLWithPath: "/tmp/a.png")))
  let b = ImageRegistry.shared.id(for: .file(URL(fileURLWithPath: "/tmp/a.png")))
  let c = ImageRegistry.shared.id(for: .data(Data([7])))
  #expect(a == b && a != c && ImageRegistry.shared.source(c) == .data(Data([7])))
  let p = ImagePayload.encode(id: c, fit: true)
  #expect(ImagePayload.decode(p) == (c, true) && ImagePayload.decode(ImagePayload.encode(id: c, fit: false)) == (c, false))
}

@Test func imageNodeCarriesPayloadAndBumpsPaintGeneration() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let id = ImageRegistry.shared.id(for: .data(Data([9])))
  let n = t.makeImage(id, fit: true)
  t.appendChild(n, to: root)
  #expect(t.nodes[Int(n)].kind == .image && ImagePayload.decode(t.nodes[Int(n)].payload) == (id, true))
  t.layout(root: root, constraints: .tight(SIMD2(10, 10)))
  let gen = t.paintGeneration
  t.setImage(n, id, fit: true)
  #expect(t.paintGeneration == gen)
  t.setImage(n, id, fit: false)
  #expect(t.paintGeneration == gen + 1 && !t.isDirty(n))   // картинка без intrinsic size: layout не трогаем
}

@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func imageQuadAppearsAfterDecodeAndFits() async throws {
  let renderer = try Renderer(context: MetalContext.make())
  let id = ImageRegistry.shared.id(for: .data(makePNG()))
  var snap = FrameSnapshot()
  snap.viewport = SIMD2(32, 16)
  // fit: 4×4 в 32×16 → 16×16 по центру (x 8…24); слева и справа фон
  snap.ops.append(FrameSnapshot.Op(kind: .image, node: 0, paint: ImagePayload.encode(id: id, fit: true), opacity: 1,
                                   frame: Rect(x: 0, y: 0, width: 32, height: 16)))
  func render() throws -> Pixels {
    try PixelHarness.render(size: (32, 16), renderer: renderer) { list in
      DisplayListBuilder.build(snap, scale: 1, glyphs: renderer.glyphs, images: renderer.images, into: &list)
    }
  }
  var px = try render()
  #expect(near(px[12, 8], 0, 0, 0))   // ещё не декодировано: фон
  var attempts = 0
  while attempts < 100, !near(px[10, 8], 255, 0, 0) {
    try await Task.sleep(for: .milliseconds(20))
    renderer.images.drain()
    px = try render()
    attempts += 1
  }
  #expect(near(px[10, 8], 255, 0, 0) && near(px[22, 8], 0, 0, 255))
  #expect(near(px[3, 8], 0, 0, 0) && near(px[28, 8], 0, 0, 0))   // поля fit — фон
}

/// Регрессия на критическую находку ревью: decode, пришедший на статичной сцене (generation дерева не
/// менялась — Scene.commit не публикует новую generation, если дерево не грязное), обязан попасть на экран.
/// Идёт через SnapshotSource.nextFrame (не DisplayListBuilder.build напрямую), как production render loop:
/// первый true — от смены generation, квада ещё нет; второй true — от `ImageStore.drain()`, без publish
/// между вызовами и без мутации дерева.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func decodedImageReachesScreenWithoutNewGeneration() async throws {
  let renderer = try Renderer(context: MetalContext.make())
  let source = SnapshotSource(clearColor: .black)
  var tree = RenderTree()
  let root = tree.makeNode(.zstack)
  let id = ImageRegistry.shared.id(for: .data(makePNG()))
  let n = tree.makeImage(id, fit: true)
  tree.appendChild(n, to: root)
  tree.layout(root: root, constraints: .tight(SIMD2(32, 16)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(tree, root: root, viewport: SIMD2(32, 16), into: &snap)
  snap.generation = 1
  source.publish(snap)

  var frame = FrameBatches()
  let context = FrameContext(targetTime: 0, glyphs: renderer.glyphs, images: renderer.images)
  #expect(source.nextFrame(into: &frame, context: context) == true)
  #expect(frame.quads.isEmpty)   // та же публикация: ImageStore только запустила фоновый decode

  var drained = false
  var attempts = 0
  while attempts < 100, !drained {
    try await Task.sleep(for: .milliseconds(20))
    drained = source.nextFrame(into: &frame, context: context)   // ни publish, ни мутации дерева между вызовами
    attempts += 1
  }
  #expect(drained && !frame.quads.isEmpty && frame.quads[0].slot != renderer.glyphs.slot)
}

/// Провалившийся декод остаётся failed навсегда: повторный resolve не заводит второй Task.detached, иначе
/// сцена с битой картинкой запускала бы декод каждый кадр.
@Test func failedDecodeIsNotRetried() async throws {
  let ctx = try MetalContext.make()
  let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
  let id = ImageRegistry.shared.id(for: .data(Data([1, 2, 3])))   // не картинка: декод вернёт nil
  #expect(store.resolve(id, maxPixel: 8) == nil)
  var drained = false, attempts = 0
  while attempts < 100, !drained {
    try await Task.sleep(for: .milliseconds(20))
    drained = store.drain()
    attempts += 1
  }
  #expect(drained)
  for _ in 0..<5 { #expect(store.resolve(id, maxPixel: 8) == nil) }
  try await Task.sleep(for: .milliseconds(100))
  #expect(store.drain() == false)   // новых декодов в inbox нет
}

/// Слоты TextureTable кончились (они общие с атласом глифов): декод выбрасывается без трапа, а картинка запросится
/// заново при следующем появлении — слоты освобождает вытеснение (решение 10 плана 5). Декод без слота не считается
/// изменением (drain() возвращает false) — иначе статичный экран пересобирался бы и декодировал эту картинку
/// заново на каждом кадре бесконечно (ревью task-8).
@Test func imageWithoutFreeTextureSlotIsRetriedInsteadOfTrapping() async throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let store = ImageStore(device: ctx.device, textures: table)
  let dummy = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255])
  for _ in 0..<TextureTable.capacity { _ = table.register(dummy) }
  let id = ImageRegistry.shared.id(for: .data(makePNG()))
  #expect(store.resolve(id, maxPixel: 8) == nil)
  var settled = false, changedOnSettle = true, attempts = 0
  while attempts < 100, !settled {
    try await Task.sleep(for: .milliseconds(20))
    let changed = store.drain()
    if store.status(id) != .loading { settled = true; changedOnSettle = changed }
    attempts += 1
  }
  #expect(settled && store.status(id) == .absent)
  #expect(!changedOnSettle)   // нет слота — не в счёт drain(), иначе бесконечный ребилд
  #expect(store.resolve(id, maxPixel: 8) == nil && store.status(id) == .loading)   // запрошена снова
}
