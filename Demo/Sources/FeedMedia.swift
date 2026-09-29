import Foundation
import ImageIO
import CoreGraphics
import UIKit

/// Медиа демо-ленты (решение 11 плана 21): фото постов и аватары генерируются при первом обращении — как `DemoMedia`
/// чата, в `actor` (кодирование не встаёт на пути UIActor), файлами JPEG в tmp с фиксированными именами: следующий
/// запуск процесса их переиспользует. GIF и видео — те же, что у чата (`DemoMedia.gif()`/`video()`): лента берёт их
/// оттуда, своих не кодирует. `.file`, не `.data`: `ImageRegistry` держит байты `.data` до конца процесса.
actor FeedMedia {
  static let shared = FeedMedia()
  private init() {}

  /// Готовые файлы фото и аватаров. Не вышло записать файл — его нет в списке: посты берут фото по модулю.
  struct Library: Equatable, Sendable {
    let photos: [URL]
    let avatars: [URL]
    let gif: URL?
    func photo(_ i: Int) -> URL? { photos.isEmpty ? nil : photos[i % photos.count] }
    func avatar(_ i: Int) -> URL? { avatars.isEmpty ? nil : avatars[i % avatars.count] }
  }

  /// Пиксельные размеры фото: соотношения ленты от 9:16 до 2:1 — крайние выходят за [1/1.91, 16/9] (высота / ширина) и
  /// зажимаются слотом поста (`FeedPost.heightRatio`), остальные встают как есть; `scaledToFill` срезает лишнее.
  nonisolated static let photoSizes: [(w: Int, h: Int)] = [
    (640, 360), (600, 750), (600, 600), (720, 377), (450, 800), (600, 800), (800, 400), (640, 480), (600, 700),
    (720, 405),
  ]
  /// Аватары 4:3 (не квадрат): круг 34 pt берёт их `scaledToFill` — по центру.
  nonisolated static let avatarCount = 12

  private var library: Library?

  func load() async -> Library {
    if let library { return library }
    var photos: [URL] = [], avatars: [URL] = []
    for i in FeedMedia.photoSizes.indices {
      if let u = Self.file("blink-feed-photo-\(i).jpg", { Self.photo(i) }) { photos.append(u) }
    }
    for i in 0..<FeedMedia.avatarCount {
      if let u = Self.file("blink-feed-avatar-\(i).jpg", { Self.avatar(i) }) { avatars.append(u) }
    }
    let l = Library(photos: photos, avatars: avatars, gif: await DemoMedia.shared.gif())
    library = l
    return l
  }

  /// Файл в tmp: уже есть — как есть (между запусками не перекодировать), иначе картинка → JPEG.
  private static func file(_ name: String, _ draw: () -> CGImage?) -> URL? {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    if FileManager.default.fileExists(atPath: url.path) { return url }
    guard let image = draw(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? url : nil
  }

  /// Фото: диагональный градиент по оттенку i и кольцо по центру — по нему видно, как `scaledToFill` срезает края.
  private static func photo(_ i: Int) -> CGImage? {
    let (w, h) = photoSizes[i]
    let hue = CGFloat(i) / CGFloat(photoSizes.count)
    guard let ctx = context(w, h),
          let g = gradient(UIColor(hue: hue, saturation: 0.6, brightness: 0.9, alpha: 1),
                           UIColor(hue: (hue + 0.3).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.4,
                                   alpha: 1))
    else { return nil }
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
    let r = CGFloat(min(w, h)) * 0.3
    ctx.setStrokeColor(UIColor(white: 1, alpha: 0.75).cgColor)
    ctx.setLineWidth(r * 0.12)
    ctx.strokeEllipse(in: CGRect(x: CGFloat(w) / 2 - r, y: CGFloat(h) / 2 - r, width: 2 * r, height: 2 * r))
    return ctx.makeImage()
  }

  /// Аватар 96×72: фон-градиент и силуэт (голова и плечи) светлее фона.
  private static func avatar(_ i: Int) -> CGImage? {
    let w = 96, h = 72
    let hue = CGFloat(i) / CGFloat(avatarCount)
    guard let ctx = context(w, h),
          let g = gradient(UIColor(hue: hue, saturation: 0.45, brightness: 0.95, alpha: 1),
                           UIColor(hue: hue, saturation: 0.7, brightness: 0.6, alpha: 1))
    else { return nil }
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h), options: [])
    ctx.setFillColor(UIColor(white: 1, alpha: 0.85).cgColor)
    ctx.fillEllipse(in: CGRect(x: 36, y: 30, width: 24, height: 24))    // голова (CG: y снизу вверх)
    ctx.fillEllipse(in: CGRect(x: 22, y: -22, width: 52, height: 44))   // плечи
    return ctx.makeImage()
  }

  private static func context(_ w: Int, _ h: Int) -> CGContext? {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
  }

  private static func gradient(_ a: UIColor, _ b: UIColor) -> CGGradient? {
    CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [a.cgColor, b.cgColor] as CFArray, locations: [0, 1])
  }
}
