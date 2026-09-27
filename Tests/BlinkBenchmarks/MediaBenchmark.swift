import XCTest
import Foundation
import Metal
import ImageIO
import CoreGraphics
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
}
