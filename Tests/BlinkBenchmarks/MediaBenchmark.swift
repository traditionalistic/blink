import XCTest
import Foundation
import Metal
import ImageIO
import CoreGraphics
import AVFoundation
import CoreVideo
import QuartzCore
@testable import Blink

/// GIF side×side из `frames` кадров по 0.1 с: горизонтальный градиент, сдвинутый на кадр (как сообщение-GIF демо).
private func gif(seed: Int, frames: Int = 12, side: Int = 64) -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, frames, nil)!
  for k in 0..<frames {
    let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let shift = CGFloat((k + seed) % frames) / CGFloat(frames)
    let colors = [CGColor(colorSpace: space, components: [1, shift, 0, 1])!, CGColor(colorSpace: space, components: [0, 0.3, 1, 1])!]
    let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: side, y: 0), options: [])
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
  }
  CGImageDestinationFinalize(dest)
  return data as Data
}

private struct Gifs: View {
  let sources: [ImageSource]
  var body: some View {
    VStack(spacing: 4) {
      ForEach(0..<5) { r in
        HStack(spacing: 4) {
          ForEach(0..<4) { c in AnimatedImage(sources[r * 4 + c]).frame(width: 90, height: 90) }
        }
      }
    }
  }
}

/// Task 4 плана 21: 20 картинок с `fadeIn`, не готовых к первому кадру, — кадры затухания.
private struct Fades: View {
  let sources: [Data]
  let duration: Double
  var body: some View {
    VStack(spacing: 4) {
      ForEach(0..<5) { r in
        HStack(spacing: 4) {
          ForEach(0..<4) { c in Image(data: sources[r * 4 + c]).fadeIn(duration: duration).frame(width: 90, height: 90) }
        }
      }
    }
  }
}

/// Ревью Task 5 плана 17 (I2): 20 GIF и 1 видео резидентны в одном кадре одновременно.
private struct GifsAndVideo: View {
  let sources: [ImageSource]
  let player: AVPlayer
  var body: some View {
    VStack(spacing: 4) {
      Gifs(sources: sources)
      VideoLayer(player: player).frame(width: 200, height: 200)
    }
  }
}

/// Видео side×side, `frames` кадров по 1/30 с (H.264): горизонтальный градиент, сдвинутый на кадр.
private func movie(frames: Int, side: Int) async throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("blink-bench-\(UUID().uuidString).mov")
  let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
  let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side,
  ])
  let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side,
  ])
  writer.add(input)
  writer.startWriting()
  writer.startSession(atSourceTime: .zero)
  for k in 0..<frames {
    while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
    let b = pb!
    CVPixelBufferLockBaseAddress(b, [])
    let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
    let row = CVPixelBufferGetBytesPerRow(b)
    for y in 0..<side {
      for x in 0..<side {
        let o = y * row + x * 4
        p[o] = UInt8((x + k * 8) % 256); p[o + 1] = UInt8(y % 256); p[o + 2] = 200; p[o + 3] = 255
      }
    }
    CVPixelBufferUnlockBaseAddress(b, [])
    adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(k), timescale: 30))
  }
  input.markAsFinished()
  await writer.finishWriting()
  return url
}

/// Свободная функция: XCTestCase не Sendable, в Task { @UIActor } его не захватить.
private func seconds(_ body: () -> Void) -> Double {
  let t0 = ContinuousClock.now
  body()
  let d = (ContinuousClock.now - t0).components
  return Double(d.seconds) + Double(d.attoseconds) / 1e18
}

final class MediaBenchmark: XCTestCase {
  /// План 17, решение 3: 20 GIF'ов в кадре, у всех кадр 0.1 с. Render thread на смене кадра перестраивает DisplayList
  /// и батчи без UIActor — 0 malloc в Release; внутри кадра — пропуск.
  func testAnimatedImages20() throws {
    let ctx = try MetalContext.make()
    let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    let sources = (0..<20).map { ImageSource.data(gif(seed: $0)) }
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(Gifs(sources: sources))
      scene.commit()
      var frame = FrameBatches()
      var t = 600.05                                                          // середина кадра: шаг 0.1 — кадр следующий
      func context() -> FrameContext { FrameContext(targetTime: 0, scale: 3, images: store, nextFrameTime: t) }
      var attempts = 0
      while frame.quads.count < 20, attempts < 400 {                         // декоды в фоне
        _ = scene.source.nextFrame(into: &frame, context: context())
        try? await Task.sleep(for: .milliseconds(5))
        attempts += 1
      }
      for _ in 0..<20 { t += 0.1; _ = scene.source.nextFrame(into: &frame, context: context()) }   // прогрев capacity
      var xs: [Double] = [], rebuilt = 0
      for _ in 0..<61 {
        t += 0.1
        let c = context()
        xs.append(seconds { if scene.source.nextFrame(into: &frame, context: c) { rebuilt += 1 } })
      }
      t += 0.1
      let c = context()
      let allocs = MallocCounter.mallocs { _ = scene.source.nextFrame(into: &frame, context: c) }
      t += 0.01
      let quiet = !scene.source.nextFrame(into: &frame, context: context())
      xs.sort()
      let median = xs[xs.count / 2]
      print("media 20 gif: nextFrame on frame change median \(median * 1000) ms, allocs \(allocs) per frame, quads \(frame.quads.count)")
      XCTAssertEqual(frame.quads.count, 20)
      XCTAssertEqual(rebuilt, 61, "смена кадра GIF не перестроила кадр")
      XCTAssertTrue(quiet, "внутри кадра GIF кадр перестраивается")
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "смена кадра GIF аллоцирует на render thread")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(median, 0.003, "media 20 gif: render thread > 3 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// План 21, решение 4 (fix round 1 Task 4): 20 картинок проявляются после декода — render thread перестраивает
  /// кадр на каждом тике затухания без UIActor, 0 malloc в Release (Global Constraints: затухания не аллоцируют).
  /// Затухание 10 с — все замеры внутри него.
  func testFadeIn20() throws {
    let ctx = try MetalContext.make()
    let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    let sources = (0..<20).map { gif(seed: 100 + $0, frames: 1) }   // один кадр — статичная картинка
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(Fades(sources: sources, duration: 10))
      scene.commit()
      var frame = FrameBatches()
      var t = 700.0
      func context() -> FrameContext { FrameContext(targetTime: 0, scale: 3, images: store, nextFrameTime: t) }
      var attempts = 0
      while frame.quads.count < 20, attempts < 400 {                         // декоды в фоне; t стоит — начало затухания
        _ = scene.source.nextFrame(into: &frame, context: context())
        try? await Task.sleep(for: .milliseconds(5))
        attempts += 1
      }
      for _ in 0..<20 { t += 1.0 / 120; _ = scene.source.nextFrame(into: &frame, context: context()) }   // прогрев
      var xs: [Double] = [], rebuilt = 0
      for _ in 0..<61 {
        t += 1.0 / 120
        let c = context()
        xs.append(seconds { if scene.source.nextFrame(into: &frame, context: c) { rebuilt += 1 } })
      }
      t += 1.0 / 120
      let c = context()
      let allocs = MallocCounter.mallocs { _ = scene.source.nextFrame(into: &frame, context: c) }
      let alpha = frame.quads.map(\.tint.w).max() ?? 1
      xs.sort()
      let median = xs[xs.count / 2]
      print("media 20 fade: nextFrame mid-fade median \(median * 1000) ms, allocs \(allocs) per frame, "
            + "quads \(frame.quads.count), max alpha \(alpha)")
      XCTAssertEqual(frame.quads.count, 20)
      XCTAssertEqual(rebuilt, 61, "тик затухания не перестроил кадр")
      XCTAssertTrue(alpha > 0 && alpha < 1, "замер не внутри затухания")
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "кадр затухания аллоцирует на render thread")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(median, 0.003, "media 20 fade: render thread > 3 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// План 17, решение 4: видео 360×360 30 кадров/с в кадре 200×200 @3x играет. Render thread (здесь — UIActor-задача)
  /// опрашивает output на каждом «vsync» (4 мс): новый кадр видео — пересборка, нет — пропуск. Аллокации кадра с новым
  /// кадром видео сравниваются с тем же путём CoreVideo без Blink (второй output на том же item'е).
  func testVideoFrames() async throws {
    let url = try await movie(frames: 120, side: 360)
    let (player, probe) = await MainActor.run { () -> (AVPlayer, AVPlayerItemVideoOutput) in
      let p = AVPlayer(url: url)
      let o = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                              kCVPixelBufferMetalCompatibilityKey as String: true])
      p.currentItem!.add(o)
      return (p, o)
    }
    let ctx = try MetalContext.make()
    let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    let scene = Scene(viewport: SIMD2(393, 852))
    await Task { @UIActor in
      scene.setContent(VideoLayer(player: player).frame(width: 200, height: 200))
      _ = scene.commit()
    }.value
    for _ in 0..<300 {
      if await MainActor.run(body: { player.currentItem?.status == .readyToPlay && player.currentItem?.outputs.count == 2 }) { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    await MainActor.run { player.play() }
    let device = ctx.device
    let line = await Task { @UIActor in
      var cache: CVMetalTextureCache?
      CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
      var frame = FrameBatches()
      func context() -> FrameContext { FrameContext(targetTime: 0, scale: 3, images: store, nextFrameTime: CACurrentMediaTime()) }
      /// Тот же путь CoreVideo без Blink: новый pixel buffer второго output'а в Metal-текстуру.
      func coreVideoOnly(_ t: Double) -> Int {
        MallocCounter.mallocs {
          let it = probe.itemTime(forHostTime: t)
          guard probe.hasNewPixelBuffer(forItemTime: it),
                let pb = probe.copyPixelBuffer(forItemTime: it, itemTimeForDisplay: nil) else { return }
          var cv: CVMetalTexture?
          CVMetalTextureCacheCreateTextureFromImage(nil, cache!, pb, nil, .bgra8Unorm, CVPixelBufferGetWidth(pb),
                                                    CVPixelBufferGetHeight(pb), 0, &cv)
          _ = cv.flatMap { CVMetalTextureGetTexture($0) }
        }
      }
      var times: [Double] = [], allocs: [Int] = [], core: [Int] = [], quiet: [Int] = [], quietCore: [Int] = []
      times.reserveCapacity(256); allocs.reserveCapacity(256); core.reserveCapacity(256); quiet.reserveCapacity(1024)
      quietCore.reserveCapacity(1024)
      var rebuilt = 0, polls = 0
      let end = CACurrentMediaTime() + 3.5
      while CACurrentMediaTime() < end {
        try? await Task.sleep(for: .milliseconds(4))
        polls += 1
        let c = context()
        if polls % 2 == 0 {                                  // чётные опросы — время, нечётные — аллокации
          var built = false
          let dt = seconds { built = scene.source.nextFrame(into: &frame, context: c) }
          if built { rebuilt += 1; if rebuilt > 10 { times.append(dt) } }
          _ = coreVideoOnly(c.nextFrameTime)                 // второй output не отстаёт
        } else {
          var built = false
          let n = MallocCounter.mallocs { built = scene.source.nextFrame(into: &frame, context: c) }
          if built {
            rebuilt += 1
            let cv = coreVideoOnly(c.nextFrameTime)
            if rebuilt > 10 { allocs.append(n); core.append(cv) }
          } else if rebuilt > 10 {
            quiet.append(n)
            quietCore.append(MallocCounter.mallocs {             // тот же опрос без Blink: только itemTime + hasNew
              _ = probe.hasNewPixelBuffer(forItemTime: probe.itemTime(forHostTime: c.nextFrameTime))
            })
          }
        }
      }
      times.sort(); allocs.sort(); core.sort()
      func median<T>(_ a: [T]) -> T? { a.isEmpty ? nil : a[a.count / 2] }
      let line = "media video: nextFrame on new video frame median \((median(times) ?? .nan) * 1000) ms, "
        + "allocs median \(median(allocs) ?? -1) per frame (same CoreVideo path without Blink \(median(core) ?? -1)), "
        + "quiet poll allocs \(quiet.max() ?? -1) (same poll without Blink \(quietCore.max() ?? -1)), rebuilt \(rebuilt) of \(polls) polls, quads \(frame.quads.count)"
      return (line, frame.quads.count, rebuilt, quiet.max() ?? 0, quietCore.max() ?? 0)
    }.value
    print(line.0)
    XCTAssertEqual(line.1, 1)
    XCTAssertGreaterThan(line.2, 40, "видео 30 кадров/с за 3.5 с перестроило кадр слишком мало раз")
    #if !DEBUG
    // Кадр с новым кадром видео аллоцирует только внутри AVFoundation/CoreVideo (copyPixelBuffer, CVMetalTextureCache —
    // стеки сняты при разработке, Blink — 0); опрос без нового кадра — не больше, чем тот же опрос без Blink (на Mac
    // оба 0, на iPhone 16 Pro `hasNewPixelBuffer` сам аллоцирует 14).
    XCTAssertLessThanOrEqual(line.3, line.4, "опрос видео без нового кадра аллоцирует сверх AVFoundation")
    #endif
  }

  /// План 17, ревью Task 5 (I2 — combined-residency сценарий из брифа, отдельно от двух тестов выше): 20
  /// анимированных картинок и 1 видео в кадре ОДНОВРЕМЕННО — общее давление на `TextureTable` (атлас анимированных
  /// картинок + слот видео делят один и тот же пул), которое `testAnimatedImages20`/`testVideoFrames` порознь не
  /// проверяют. Ловит именно то, что отложенный минор Task 4 M4 («слот exhaustion silent») называет риском: если
  /// оба пути когда-нибудь начнут конкурировать за один слот/бюджет байт, `quads.count` после прогрева упадёт
  /// ниже 21 (кто-то вытеснен) раньше, чем это заметят на глаз.
  func testAnimatedImagesAndVideoResident() async throws {
    let url = try await movie(frames: 120, side: 360)
    let ctx = try MetalContext.make()
    let store = ImageStore(device: ctx.device, textures: TextureTable(device: ctx.device))
    let sources = (0..<20).map { ImageSource.data(gif(seed: $0)) }
    let player = await MainActor.run { AVPlayer(url: url) }
    let scene = await Task { @UIActor () -> Scene in
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(GifsAndVideo(sources: sources, player: player))
      _ = scene.commit()
      return scene
    }.value
    for _ in 0..<300 {
      if await MainActor.run(body: { player.currentItem?.status == .readyToPlay && player.currentItem?.outputs.count == 1 }) { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    await MainActor.run { player.play() }
    let line = await Task { @UIActor in
      var frame = FrameBatches()
      var t = 600.05
      func context() -> FrameContext { FrameContext(targetTime: 0, scale: 3, images: store, nextFrameTime: t) }
      var attempts = 0
      while frame.quads.count < 21, attempts < 400 {                     // декоды GIF в фоне + первый кадр видео
        _ = scene.source.nextFrame(into: &frame, context: context())
        try? await Task.sleep(for: .milliseconds(5))
        t = CACurrentMediaTime()
        attempts += 1
      }
      let resident = frame.quads.count   // 21 — оба пути делят TextureTable без вытеснения (Task 4 M4)
      var xs: [Double] = [], allocs: [Int] = [], rebuilt = 0, polls = 0
      let end = CACurrentMediaTime() + 3.5
      while CACurrentMediaTime() < end {
        try? await Task.sleep(for: .milliseconds(4))
        polls += 1
        let c = FrameContext(targetTime: 0, scale: 3, images: store, nextFrameTime: CACurrentMediaTime())
        if polls % 2 == 0 {
          var built = false
          let dt = seconds { built = scene.source.nextFrame(into: &frame, context: c) }
          if built { rebuilt += 1; if rebuilt > 10 { xs.append(dt) } }
        } else {
          var built = false
          let n = MallocCounter.mallocs { built = scene.source.nextFrame(into: &frame, context: c) }
          if built { rebuilt += 1; if rebuilt > 10 { allocs.append(n) } }
        }
      }
      xs.sort(); allocs.sort()
      func median<T>(_ a: [T]) -> T? { a.isEmpty ? nil : a[a.count / 2] }
      // allocs не 0 медианно, в отличие от media-20-gif: часть перестроек здесь — по новому кадру видео (та же
      // причина аллокаций, что в `media video` выше — AVFoundation/CoreVideo, не Blink), а не по границе кадра GIF.
      let line = "media 20 gif + video: nextFrame median \((median(xs) ?? .nan) * 1000) ms, "
        + "allocs median \(median(allocs) ?? -1) per frame, rebuilt \(rebuilt) of \(polls) polls, quads \(resident)"
      return (line, resident, rebuilt)
    }.value
    print(line.0)
    XCTAssertEqual(line.1, 21, "20 GIF + 1 видео не резидентны одновременно — вытеснение/нехватка слота TextureTable")
    XCTAssertGreaterThan(line.2, 40, "смешанный кадр (GIF + видео) перестраивался слишком редко за 3.5 с")
    // Время кадра — только на устройстве (Global Constraints): assert'ов p99/median здесь нет умышленно.
  }
}
