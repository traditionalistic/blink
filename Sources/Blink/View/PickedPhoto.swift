import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An app-owned temporary copy. Keep this value alive while reading or rendering its URL.
public final class BlinkPickedPhoto: Sendable, Equatable {
  public let url: URL
  public let pixelSize: SIMD2<Float>

  private static let maxPixel = 2048

  public static func == (lhs: BlinkPickedPhoto, rhs: BlinkPickedPhoto) -> Bool { lhs.url == rhs.url }

  /// Imports encoded image data into a temporary file owned by the returned photo.
  public static func importing(_ data: Data) async throws -> BlinkPickedPhoto {
    try Task.checkCancellation()
    let photo = try BlinkPickedPhoto(image: decode(CGImageSourceCreateWithData(data as CFData, nil)))
    try Task.checkCancellation()
    return photo
  }

  /// Exports the crop as a separate photo. The original remains available
  /// until its last owner releases it.
  public func cropped(_ crop: PhotoCrop) async throws -> BlinkPickedPhoto {
    try Task.checkCancellation()
    let image = try Self.decode(CGImageSourceCreateWithURL(url as CFURL, nil))
    let result = try BlinkPickedPhoto(image: crop.render(image, maxPixel: Self.maxPixel))
    try Task.checkCancellation()
    return result
  }

  convenience init(copying source: URL) throws {
    try self.init(image: Self.decode(CGImageSourceCreateWithURL(source as CFURL, nil)))
  }

  private static func decode(_ imageSource: CGImageSource?) throws -> CGImage {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
    ]
    guard let imageSource, let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return image
  }

  private init(image: CGImage) throws {
    let format: UTType = switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: .jpeg
    default: .png
    }
    let destination = FileManager.default.temporaryDirectory
      .appendingPathComponent("blink-photo-\(UUID().uuidString)")
      .appendingPathExtension(format == .jpeg ? "jpg" : "png")
    guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, format.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    let properties = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary : nil
    CGImageDestinationAddImage(writer, image, properties)
    guard CGImageDestinationFinalize(writer) else {
      try? FileManager.default.removeItem(at: destination)
      throw CocoaError(.fileWriteUnknown)
    }
    url = destination
    pixelSize = SIMD2(Float(image.width), Float(image.height))
  }

  deinit { try? FileManager.default.removeItem(at: url) }
}
