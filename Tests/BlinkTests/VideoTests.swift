import Testing
import Foundation
import AVFoundation
import CoreVideo
import QuartzCore
import ImageIO
@testable import Blink

private let red: [UInt8] = [0, 0, 255, 255], green: [UInt8] = [0, 255, 0, 255], blue: [UInt8] = [255, 0, 0, 255]   // BGRA

/// Видео width×height, 0.5 с по 30 кадров/с (H.264): пиксель (x, y) кадра k — `color(k, x, y)` (BGRA); `transform` —
/// `preferredTransform` дорожки.
private func makeVideo(width: Int = 64, height: Int = 64, transform: CGAffineTransform = .identity,
                       _ color: (Int, Int, Int) -> [UInt8]) async throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("blink-video-\(UUID().uuidString).mov")
  let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
  let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
  ])
  input.transform = transform
  let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
  ])
  writer.add(input)
  #expect(writer.startWriting())
  writer.startSession(atSourceTime: .zero)
  for k in 0..<15 {
    while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &pb)
    let b = try #require(pb)
    CVPixelBufferLockBaseAddress(b, [])
    let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRow(b)
    for y in 0..<height { for x in 0..<width { let c = color(k, x, y); for i in 0..<4 { p[y * row + x * 4 + i] = c[i] } } }
    CVPixelBufferUnlockBaseAddress(b, [])
    adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(k), timescale: 30))
  }
  input.markAsFinished()
  writer.endSession(atSourceTime: CMTime(value: 1, timescale: 2))
  await writer.finishWriting()
  #expect(writer.status == .completed)
  return url
}

/// 64×64: кадры 0–7 (0…0.267 с) сплошь красные, 8–14 — синие.
let video = Task { try await makeVideo { k, _, _ in k < 8 ? red : blue } }

/// Дорожка 64×32, повёрнутая на `degrees` по часовой (как вертикальное видео камеры iPhone): левая половина красная,
/// правая верхняя четверть синяя, правая нижняя — зелёная (отличает поворот от отражения).
private func rotatedVideo(_ degrees: Double) async throws -> URL {
  try await makeVideo(width: 64, height: 32, transform: CGAffineTransform(rotationAngle: degrees * .pi / 180)) { _, x, y in
    x < 32 ? red : y < 16 ? blue : green
  }
}

/// Ждёт (≤ 3 с), пока условие не станет истинным.
@MainActor func until(_ cond: () throws -> Bool) async rethrows -> Bool {
  for _ in 0..<300 {
    if try cond() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return false
}

/// Сцена size (по умолчанию 32×16) с VideoLayer во всю рамку под SnapshotSource; тест играет роль render thread'а:
/// `next()` — nextFrame со временем показа «сейчас». Готов, когда main прикрепил output и item готов к показу.
@MainActor private final class VideoHarness {
  let player: AVPlayer
  let scene: Scene
  let store: ImageStore
  var frame = FrameBatches()
  private(set) var id: UInt32 = 0

  init(url: URL? = nil, size: SIMD2<Float> = SIMD2(32, 16), gravity: VideoGravity = .fill,
       store: ImageStore? = nil) async throws {
    var url = url
    if url == nil { url = try await video.value }
    let ctx = try MetalContext.make()
    self.store = store ?? ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    let player = AVPlayer(url: url!)
    self.player = player
    let scene = Scene(viewport: size)
    self.scene = scene
    await Task { @UIActor in
      scene.setContent(VideoLayer(player: player, gravity: gravity).frame(width: size.x, height: size.y))
      _ = scene.commit()
    }.value
    let op = try #require(scene.source.snapshot.ops.first { $0.kind == .image })
    #expect(ImagePayload.isVideo(op.paint) && !ImagePayload.isAnimated(op.paint))
    id = ImagePayload.decode(op.paint).id
    #expect(await until { VideoRegistry.shared.output(id) != nil && player.currentItem?.status == .readyToPlay })
  }

  @discardableResult
  func next(_ t: Double = CACurrentMediaTime()) -> Bool {
    scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, images: store, nextFrameTime: t))
  }

  /// Пауза на кадре времени `seconds`: seek точно, затем кадр тянется на nextFrame.
  func seek(_ seconds: Double) async {
    player.pause()
    await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
  }
}

#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

private func looks(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8), _ c: [UInt8]) -> Bool {
  func on(_ v: UInt8, _ want: UInt8) -> Bool { want == 255 ? v > 150 : v < 60 }
  return on(p.b, c[0]) && on(p.g, c[1]) && on(p.r, c[2])
}


/// GIF 8×8 из двух кадров по 0.1 с: красный, синий.
private func twoFrameGIF() -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 2, nil)!
  for c: [CGFloat] in [[1, 0, 0, 1], [0, 0, 1, 1]] {
    let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.setFillColor(CGColor(colorSpace: space, components: c)!)
    ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
  }
  CGImageDestinationFinalize(dest)
  return data as Data
}

/// Строка ленты: 0 — видео и GIF рядом, прочие — плашка той же высоты.
private struct MediaRow: View, Equatable {
  let i: Int
  let player: AVPlayer
  let gif: ImageSource
  nonisolated static func == (a: Self, b: Self) -> Bool { a.i == b.i && a.player === b.player && a.gif == b.gif }
  var body: some View {
    if i == 0 {
      HStack {
        VideoLayer(player: player).frame(width: 50, height: 50)
        AnimatedImage(gif).frame(width: 50, height: 50)
      }
    } else {
      Rectangle(fill: .white).frame(height: 50)
    }
  }
}

/// Видео-тесты (и расширение в VideoHandoffTests) делят процесс-глобальный VideoRegistry (версия реестра общая): последовательно, иначе чужие
/// add/remove ломают ожидания тишины на паузе (ревью Task 4, M2).
@MainActor @Suite(.serialized) struct VideoTests {
  /// Решение 4 плана 17: играющее видео — квад со слотом, текстура — кадр 64×64 из pixel buffer'а; `.fill` срезает лишнее
  /// uv по центру, `.fit` вписывает. Кадры перестраиваются по мере новых кадров видео.
  @Test func playingVideoDrawsItsFramesIntoQuad() async throws {
    let h = try await VideoHarness()
    h.player.play()
    #expect(await until { h.next(); return h.frame.quads.count == 1 })
    var rebuilt = 1
    #expect(await until { if h.next() { rebuilt += 1 }; return rebuilt >= 3 })    // новые кадры идут без UIActor
    let r = try #require(h.store.videos.resolve(h.id, time: 0))                    // 0 — без новых кадров: текущий
    #expect(r.size == SIMD2(64, 64))
    let q = h.frame.quads[0]
    #expect(q.slot == r.slot && q.size == SIMD2(32, 16))
    #expect(q.uv0 == SIMD2(0, 0.25) && q.uv1 == SIMD2(1, 0.75))                    // 64×64 в 32×16: видна средняя половина
    #expect(h.player.currentItem?.outputs.count == 1)
    // .fit — тот же кадр вписан: 16×16 по центру, uv целиком
    var snap = FrameSnapshot()
    snap.ops = [FrameSnapshot.Op(kind: .image, node: 0, paint: ImagePayload.encode(id: h.id, fit: true, video: true),
                                 opacity: 1, frame: Rect(x: 0, y: 0, width: 32, height: 16))]
    var list = DisplayList()
    DisplayListBuilder.build(snap, images: h.store, time: 0, into: &list)
    #expect(list.quads.count == 1 && list.quads[0].origin == SIMD2(8, 0) && list.quads[0].size == SIMD2(16, 16))
    #expect(list.quads[0].uv0 == SIMD2(0, 0) && list.quads[0].uv1 == SIMD2(1, 1) && list.videos == [h.id])
  }

  /// На паузе новых кадров нет — кадр не перестраивается; seek даёт один новый кадр.
  @Test func pausedVideoDoesNotForceRebuilds() async throws {
    let h = try await VideoHarness()
    await h.seek(0.1)
    #expect(await until { h.next(); return h.frame.quads.count == 1 })
    for _ in 0..<5 { h.next(); try await Task.sleep(for: .milliseconds(10)) }   // дотянуть, что успело прийти после seek
    var quiet = 0
    for _ in 0..<10 {
      if !h.next() { quiet += 1 }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(quiet == 10)
    await h.seek(0.4)
    #expect(await until { h.next() })
  }

  /// Удаление view: запись реестра снята сразу (UIActor), output снят с item'а (main), кадр и слот отпущены на render thread.
  @Test func removingVideoLayerDetachesOutput() async throws {
    let h = try await VideoHarness()
    await h.seek(0.1)
    #expect(await until { h.next(); return h.frame.quads.count == 1 })
    let item = try #require(h.player.currentItem)
    #expect(item.outputs.count == 1)
    await Task { @UIActor [scene = h.scene] in
      scene.setContent(EmptyView())
      _ = scene.commit()
    }.value
    #expect(!VideoRegistry.shared.contains(h.id))
    #expect(await until { item.outputs.isEmpty })
    #expect(h.next() && h.frame.quads.isEmpty && h.store.videos.resolve(h.id, time: 0) == nil)
  }

  /// Смена item'а у плеера: output переезжает на новый item (main, KVO); nil item — output'а нет, кадр пропадает.
  @Test func videoFollowsPlayerItemReplacement() async throws {
    let h = try await VideoHarness()
    await h.seek(0.1)
    #expect(await until { h.next(); return h.frame.quads.count == 1 })
    let old = try #require(h.player.currentItem)
    let item = AVPlayerItem(url: try await video.value)
    h.player.replaceCurrentItem(with: item)
    // Новый output виден render thread'у, когда загружен поворот дорожки (решение I2 ревью Task 4) — ждать и его.
    #expect(await until { old.outputs.isEmpty && item.outputs.count == 1 && VideoRegistry.shared.output(h.id) === item.outputs.first })
    #expect(h.next() && h.frame.quads.count == 1)          // реестр сменился — пересборка; прежний кадр, пока нет нового
    h.player.replaceCurrentItem(with: nil)
    #expect(await until { item.outputs.isEmpty && VideoRegistry.shared.output(h.id) == nil })
    #expect(h.next() && h.frame.quads.isEmpty)
  }

  /// Решение I1 ревью Task 4: сцена ушла целиком (ElementStore рушится без willFree) — deinit бокса снимает запись, main
  /// снимает output с item'а; сцена, плеер и output освобождаются.
  @Test func releasingSceneReleasesVideoEntryAndPlayer() async throws {
    weak var scene: Scene?
    weak var player: AVPlayer?
    weak var output: AVPlayerItemVideoOutput?
    var id: UInt32 = 0
    do {
      let h = try await VideoHarness()
      id = h.id
      scene = h.scene
      player = h.player
      output = VideoRegistry.shared.output(id)
      #expect(output != nil)
    }
    #expect(await until { scene == nil && player == nil && output == nil })
    #expect(!VideoRegistry.shared.contains(id))
  }

  /// Решение I2 ревью Task 4: дорожка 64×32 с поворотом 90° — кадр на экране 32×64 (портрет), `.fit` в 32×64 занимает
  /// всю рамку; uv — в осях текстуры, квад транспонирует их (бит в slot).
  @Test func rotatedTrackShowsPortrait() async throws {
    let h = try await VideoHarness(url: try await rotatedVideo(90), size: SIMD2(32, 64), gravity: .fit)
    await h.seek(0.1)
    #expect(await until { h.next(); return h.frame.quads.count == 1 })
    let r = try #require(h.store.videos.resolve(h.id, time: 0))
    #expect(r.size == SIMD2(32, 64) && r.turns == 1)
    let q = h.frame.quads[0]
    #expect(q.origin == .zero && q.size == SIMD2(32, 64) && q.slot == r.slot | QuadInstance.transposeUV)
    #expect(q.uv0 == SIMD2(0, 1) && q.uv1 == SIMD2(1, 0))
  }

  /// Пиксели кадра на Mac: seek на 0.1 с — центр красный, на 0.4 с — синий. Seek, а не ожидание по часам игры: красного
  /// 0.27 с, и под нагрузкой параллельных тестов кадр мог бы проскочить.
  @Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
  func videoPixelsFollowPlayerTime() async throws {
    let renderer = try Renderer(context: MetalContext.make())
    let h = try await VideoHarness(store: renderer.images)
    func center() throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
      try PixelHarness.render(size: (32, 16), renderer: renderer) { list in
        DisplayListBuilder.build(h.scene.source.snapshot, images: renderer.images, time: CACurrentMediaTime(), into: &list)
      }[16, 8]
    }
    await h.seek(0.1)
    #expect(try await until { let p = try center(); return p.r > 180 && p.g < 40 && p.b < 40 })
    await h.seek(0.4)
    #expect(try await until { let p = try center(); return p.b > 180 && p.r < 40 && p.g < 40 })
  }

  @Test func payloadKeepsVideoBitApartFromIdFitAndAnimation() {
    let id = ImagePayload.maxID
    let p = ImagePayload.encode(id: id, fit: true, video: true)
    #expect(ImagePayload.decode(p) == (id, true) && ImagePayload.isVideo(p) && !ImagePayload.isAnimated(p))
    #expect(!ImagePayload.isVideo(ImagePayload.encode(id: id, fit: true, animated: true)))
  }

  /// Пиксели повёрнутой дорожки на Mac (решение I2 ревью Task 4). 90° по часовой: сверху красный, снизу слева зелёный,
  /// справа синий; 270°: сверху слева синий, справа зелёный, снизу красный. `.fit` 32×64 — весь портрет; `.fill` 32×32 —
  /// его средняя половина по высоте (обрезка — по повёрнутому размеру).
  @Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"), arguments: [90.0, 270.0])
  func rotatedTrackPixels(_ degrees: Double) async throws {
    let renderer = try Renderer(context: MetalContext.make())
    let h = try await VideoHarness(url: try await rotatedVideo(degrees), size: SIMD2(32, 64), gravity: .fit, store: renderer.images)
    func render(_ snap: FrameSnapshot, _ size: (Int, Int), time: Double) throws -> Pixels {
      try PixelHarness.render(size: size, renderer: renderer) { list in
        DisplayListBuilder.build(snap, images: renderer.images, time: time, into: &list)
      }
    }
    await h.seek(0.1)
    func fitOK(_ p: Pixels) -> Bool {
      degrees == 90
        ? looks(p[16, 16], red) && looks(p[8, 48], green) && looks(p[24, 48], blue)
        : looks(p[8, 16], blue) && looks(p[24, 16], green) && looks(p[16, 48], red)
    }
    #expect(try await until { try fitOK(render(h.scene.source.snapshot, (32, 64), time: CACurrentMediaTime())) })
    var fill = FrameSnapshot()
    fill.viewport = SIMD2(32, 32)
    fill.ops = [FrameSnapshot.Op(kind: .image, node: 0, paint: ImagePayload.encode(id: h.id, fit: false, video: true),
                                 opacity: 1, frame: Rect(x: 0, y: 0, width: 32, height: 32))]
    let p = try render(fill, (32, 32), time: 0)                    // тот же кадр; видна полоса y 16…48 портрета
    if degrees == 90 {
      #expect(looks(p[16, 6], red) && looks(p[8, 26], green) && looks(p[24, 26], blue))
    } else {
      #expect(looks(p[8, 6], blue) && looks(p[24, 6], green) && looks(p[16, 26], red))
    }
  }

  /// Решение F4 финального ревью: на паузе output выдал кадр store A; новый store B (re-attach — новый Renderer) рисует
  /// тот же кадр — из реестра, без play и seek (новых кадров у output'а нет).
  @Test func pausedVideoShowsInFreshStore() async throws {
    let h = try await VideoHarness()
    await h.seek(0.1)
    #expect(await until { h.next(); return h.frame.quads.count == 1 })
    for _ in 0..<5 { h.next(); try await Task.sleep(for: .milliseconds(10)) }   // дотянуть, что успело прийти после seek
    let o = try #require(VideoRegistry.shared.output(h.id))
    #expect(!o.hasNewPixelBuffer(forItemTime: o.itemTime(forHostTime: CACurrentMediaTime())))
    let ctx = try MetalContext.make()
    let b = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    var list = DisplayList()
    DisplayListBuilder.build(h.scene.source.snapshot, images: b, time: CACurrentMediaTime(), into: &list)
    #expect(list.quads.count == 1 && list.videos == [h.id])
    #expect(b.videos.resolve(h.id, time: 0)?.size == SIMD2(64, 64))
  }

  /// Аудит памяти MA1: видео смонтировано, но `offscreenFrames` построенных кадров не резолвилось (вне экрана) — слот и
  /// буферы отпущены; снова на экране — на паузе кадр возвращается из реестра (F4).
  @Test func offscreenVideoReleasesItsFrame() async throws {
    let ctx = try MetalContext.make()
    let table = TextureTable(device: ctx.device)
    let h = try await VideoHarness(store: ImageStore(device: ctx.device, textures: table))
    await h.seek(0.1)
    #expect(await until { h.next(); return h.frame.quads.count == 1 })
    for _ in 1..<VideoStore.offscreenFrames { h.store.beginFrame() }             // кадры, где видео не резолвилось
    #expect(table.freeSlots < TextureTable.capacity)
    for _ in 0...TextureTable.reuseDelay { h.store.beginFrame() }
    #expect(table.freeSlots == TextureTable.capacity)
    var list = DisplayList()
    DisplayListBuilder.build(h.scene.source.snapshot, images: h.store, time: CACurrentMediaTime(), into: &list)
    #expect(list.quads.count == 1 && table.freeSlots == TextureTable.capacity - 1)
  }

  /// Решение F2 финального ревью: AVPlayerLooper меняет item на каждом цикле, реплики делят asset шаблона. Поворот asset'а
  /// уже известен — output нового item'а публикуется в том же `sync`, без ожидания загрузки: render thread не тянет
  /// кадры из снятого output'а на границе цикла.
  @Test func loopingPlayerPublishesNextItemAtOnce() async throws {
    let player = AVQueuePlayer()
    let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: try await video.value))
    let scene = Scene(viewport: SIMD2(32, 16))
    await Task { @UIActor in
      scene.setContent(VideoLayer(player: player).frame(width: 32, height: 16))
      _ = scene.commit()
    }.value
    let id = ImagePayload.decode(try #require(scene.source.snapshot.ops.first { $0.kind == .image }).paint).id
    #expect(await until {
      guard let o = VideoRegistry.shared.output(id), let item = player.currentItem else { return false }
      return o === item.outputs.first
    })
    let first = try #require(player.currentItem)
    #expect(player.items().count > 1 && player.items().allSatisfy { $0.asset === first.asset })
    player.advanceToNextItem()
    let next = try #require(player.currentItem)
    #expect(next !== first)
    VideoRegistry.shared.sync(id)                    // то, что сделал бы KVO-прыжок на main; между ними нет await
    #expect(next.outputs.count == 1 && VideoRegistry.shared.output(id) === next.outputs.first)
    withExtendedLifetime(looper) {}
  }

  /// F7.4 финального ревью: VideoLayer и AnimatedImage в строке виртуализованного List (раскладка демо). Строка уехала
  /// из окна — элемент удалён, запись VideoRegistry снята, квадов нет; вернулась — новая запись (новый output на том же
  /// item'е на паузе), и оба кадра снова на экране.
  @Test func videoAndAnimatedImageComeBackToAListRow() async throws {
    let player = AVPlayer(url: try await video.value)
    let gif = ImageSource.data(twoFrameGIF())
    let ctx = try MetalContext.make()
    let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    let scene = Scene(viewport: SIMD2(100, 100))
    let scroll = await Task { @UIActor () -> UInt32 in
      scene.setContent(List(0..<100, estimatedRowHeight: 50) { MediaRow(i: $0, player: player, gif: gif) })
      scene.commit()
      return scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
    }.value
    var frame = FrameBatches()
    func next() -> Bool {
      scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, images: store, nextFrameTime: CACurrentMediaTime()))
    }
    func videoID() -> UInt32? {
      scene.source.snapshot.ops.first { $0.kind == .image && ImagePayload.isVideo($0.paint) }.map { ImagePayload.decode($0.paint).id }
    }
    func scrollTo(_ y: Double) async {
      await Task { @UIActor in _ = scene.scrollOffsets.set(scroll, SIMD2(0, y)); scene.commit() }.value
    }
    let first = try #require(videoID())
    #expect(await until { VideoRegistry.shared.output(first) != nil && player.currentItem?.status == .readyToPlay })
    player.pause()
    await player.seek(to: CMTime(seconds: 0.1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    #expect(await until { _ = next(); return frame.quads.count == 2 })          // кадр видео и GIF
    await scrollTo(5000)
    #expect(videoID() == nil && !VideoRegistry.shared.contains(first))         // строка ушла — запись снята
    #expect(next() && frame.quads.isEmpty)
    await scrollTo(0)
    let again = try #require(videoID())
    #expect(again != first && VideoRegistry.shared.contains(again))            // вернулась — новая запись
    #expect(await until { _ = next(); return frame.quads.count == 2 })
  }
}
