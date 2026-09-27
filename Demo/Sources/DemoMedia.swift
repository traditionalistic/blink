import Foundation
import ImageIO
import CoreGraphics
import UIKit
import AVFoundation

/// Демо-медиа подпроекта 17 (решение 5): GIF и видео для чата генерируются при первом обращении, не заранее. `actor`
/// — не `@UIActor`: тело метода исполняется на своём (кооперативном) executor'е, а не на UI/render — кодирование
/// кадров (CoreGraphics, `AVAssetWriter`) не встаёт на пути UIActor. Результат кешируется в памяти (и видео — в tmp
/// файлом с фиксированным именем: повторный запуск процесса его переиспользует, не перезаписывает).
actor DemoMedia {
  static let shared = DemoMedia()
  private init() {}

  private var gifURL: URL?
  private var videoURL: URL?

  /// GIF ~12 кадров 96×96: горизонтальный градиент со сдвигом на кадр, задержка 0.1 с (тот же приём, что в
  /// `MediaBenchmark.gif`, — сообщение-GIF демо). В tmp файлом, как видео (ревью Task 5 плана 17, ruling):
  /// `AnimatedImage(.file(url))`, не `.data` — `ImageRegistry` держит источники вечно, `.data` раздул бы его байтами
  /// GIF навсегда, `.file` — только путём. `nil` — записать не удалось (диск) — `GifBubble` останется плашкой.
  func gif() -> URL? {
    if let gifURL { return gifURL }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("blink-demo-gif.gif")
    if FileManager.default.fileExists(atPath: url.path) { gifURL = url; return url }   // между запусками — не перекодировать
    guard (try? Self.makeGIF().write(to: url)) != nil else { return nil }
    gifURL = url
    return url
  }

  /// Видео 2 с 240×240 H.264: движущийся цветной круг на тёмном фоне, кадры рисует CoreGraphics прямо в pixel
  /// buffer. `nil` — писатель не смог начать (диск, кодек) — `VideoBubble` останется плашкой-заглушкой.
  func video() async -> URL? {
    if let videoURL { return videoURL }
    let u = try? await Self.makeVideo()
    videoURL = u
    return u
  }

  private static func makeGIF(frames: Int = 12, side: Int = 96) -> Data {
    let space = CGColorSpaceCreateDeviceRGB()
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, frames, nil) else { return Data() }
    for k in 0..<frames {
      guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
      else { continue }
      let shift = CGFloat(k) / CGFloat(frames)
      let c0 = CGColor(colorSpace: space, components: [1, shift, 0.15, 1])!
      let c1 = CGColor(colorSpace: space, components: [0.1, 0.35 + shift * 0.4, 1, 1])!
      guard let g = CGGradient(colorsSpace: space, colors: [c0, c1] as CFArray, locations: [0, 1]) else { continue }
      ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 0), end: CGPoint(x: side, y: side), options: [])
      guard let cg = ctx.makeImage() else { continue }
      CGImageDestinationAddImage(dest, cg, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
    }
    CGImageDestinationFinalize(dest)
    return data as Data
  }

  private static func makeVideo(side: Int = 240, fps: Int32 = 30, seconds: Int = 2) async throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("blink-demo-video.mov")
    if FileManager.default.fileExists(atPath: url.path) { return url }   // между запусками демо — не перекодировать
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    // Ревью Task 5 плана 17 (I1): force-unwrap `pixelBufferPool!` трапал бы вместо `throw` — `try?` в `video()` его
    // не поймал бы, и весь процесс демо падал бы вместо мягкой деградации в плашку-заглушку.
    guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    let space = CGColorSpaceCreateDeviceRGB()
    let total = Int(fps) * seconds
    for k in 0..<total {
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
      var pb: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
      guard let buffer = pb else { continue }
      CVPixelBufferLockBaseAddress(buffer, [])
      if let base = CVPixelBufferGetBaseAddress(buffer),
         let ctx = CGContext(data: base, width: side, height: side, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
        let t = Double(k) / Double(total)
        ctx.setFillColor(CGColor(colorSpace: space, components: [0.05, 0.05, 0.08, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let angle = t * 2 * .pi
        let radius = Double(side) * 0.28
        let cx = Double(side) / 2 + cos(angle) * radius, cy = Double(side) / 2 + sin(angle) * radius
        ctx.setFillColor(UIColor(hue: CGFloat(t), saturation: 0.85, brightness: 1, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - 34, y: cy - 34, width: 68, height: 68))
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(k), timescale: fps))
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    return url
  }
}
