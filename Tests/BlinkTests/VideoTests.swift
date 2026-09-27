import Testing
import Foundation
import AVFoundation
import CoreVideo
import QuartzCore
@testable import Blink

/// Видео 64×64, 0.5 с по 30 кадров/с (H.264): кадры 0–7 (0…0.267 с) сплошь красные, 8–14 — синие.
private func makeVideo() async throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("blink-video-\(UUID().uuidString).mov")
  let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
  let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
  ])
  let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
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
    let bgra: [UInt8] = k < 8 ? [0, 0, 255, 255] : [255, 0, 0, 255]
    for y in 0..<64 { for x in 0..<64 { for c in 0..<4 { p[y * row + x * 4 + c] = bgra[c] } } }
    CVPixelBufferUnlockBaseAddress(b, [])
    adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(k), timescale: 30))
  }
  input.markAsFinished()
  writer.endSession(atSourceTime: CMTime(value: 1, timescale: 2))
  await writer.finishWriting()
  #expect(writer.status == .completed)
  return url
}

private let video = Task { try await makeVideo() }

/// Ждёт (≤ 3 с), пока условие не станет истинным.
@MainActor private func until(_ cond: () throws -> Bool) async rethrows -> Bool {
  for _ in 0..<300 {
    if try cond() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return false
}

/// Сцена 32×16 с VideoLayer под SnapshotSource; тест играет роль render thread'а: `next()` — nextFrame со временем
/// показа «сейчас». Готов, когда main прикрепил output и item готов к показу.
@MainActor private final class VideoHarness {
  let player: AVPlayer
  let scene = Scene(viewport: SIMD2(32, 16))
  let store: ImageStore
  var frame = FrameBatches()
  private(set) var id: UInt32 = 0

  init(store: ImageStore? = nil) async throws {
    let url = try await video.value
    let ctx = try MetalContext.make()
    self.store = store ?? ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    let player = AVPlayer(url: url)
    self.player = player
    await Task { @UIActor [scene] in
      scene.setContent(VideoLayer(player: player).frame(width: 32, height: 16))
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

/// Решение 4 плана 17: играющее видео — квад со слотом, текстура — кадр 64×64 из pixel buffer'а; `.fill` срезает лишнее
/// uv по центру, `.fit` вписывает. Кадры перестраиваются по мере новых кадров видео.
@MainActor @Test func playingVideoDrawsItsFramesIntoQuad() async throws {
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
@MainActor @Test func pausedVideoDoesNotForceRebuilds() async throws {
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
@MainActor @Test func removingVideoLayerDetachesOutput() async throws {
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
@MainActor @Test func videoFollowsPlayerItemReplacement() async throws {
  let h = try await VideoHarness()
  await h.seek(0.1)
  #expect(await until { h.next(); return h.frame.quads.count == 1 })
  let old = try #require(h.player.currentItem)
  let item = AVPlayerItem(url: try await video.value)
  h.player.replaceCurrentItem(with: item)
  #expect(await until { old.outputs.isEmpty && item.outputs.count == 1 })
  #expect(VideoRegistry.shared.output(h.id) === item.outputs.first)
  #expect(h.next() && h.frame.quads.count == 1)          // реестр сменился — пересборка; прежний кадр, пока нет нового
  h.player.replaceCurrentItem(with: nil)
  #expect(await until { item.outputs.isEmpty && VideoRegistry.shared.output(h.id) == nil })
  #expect(h.next() && h.frame.quads.isEmpty)
}

#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

/// Пиксели кадра на Mac: seek на 0.1 с — центр красный, на 0.4 с — синий. Seek, а не ожидание по часам игры: красного
/// 0.27 с, и под нагрузкой параллельных тестов кадр мог бы проскочить.
@MainActor @Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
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
