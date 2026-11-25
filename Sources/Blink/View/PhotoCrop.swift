import CoreGraphics
import Foundation

/// A crop in the image's displayed orientation. Translation is in fractions of
/// the crop's width and height, with positive values pointing right and down.
public struct PhotoCrop: Equatable, Sendable {
  public var aspectRatio: Float
  public var zoom: Float
  public var angle: Angle
  public var translation: SIMD2<Float>

  public init(aspectRatio: Float, zoom: Float = 1, angle: Angle = .zero, translation: SIMD2<Float> = .zero) {
    self.aspectRatio = aspectRatio
    self.zoom = zoom
    self.angle = angle
    self.translation = translation
  }

  public struct Placement: Equatable, Sendable {
    public let cropSize: SIMD2<Float>
    public let imageSize: SIMD2<Float>
    public let angle: Angle
    public let offset: SIMD2<Float>
  }

  /// Uses the smallest scale that covers the crop at the current rotation,
  /// then clamps the translation in the rotated image's coordinate space.
  public func placement(imageSize: SIMD2<Float>, fitting availableSize: SIMD2<Float>) -> Placement? {
    guard imageSize.x.isFinite, imageSize.y.isFinite, imageSize.x > 0, imageSize.y > 0,
          let crop = cropSize(fitting: availableSize),
          zoom.isFinite, angle.radians.isFinite, translation.x.isFinite, translation.y.isFinite else { return nil }
    let cosAngle = cos(angle.radians)
    let sinAngle = sin(angle.radians)
    let cover = SIMD2(abs(cosAngle) * crop.x + abs(sinAngle) * crop.y,
                      abs(sinAngle) * crop.x + abs(cosAngle) * crop.y)
    let scale = max(cover.x / imageSize.x, cover.y / imageSize.y) * max(1, zoom)
    let scaled = imageSize * scale
    let desired = translation * crop
    guard scaled.x.isFinite, scaled.y.isFinite, desired.x.isFinite, desired.y.isFinite else { return nil }
    let local = SIMD2(cosAngle * desired.x + sinAngle * desired.y, -sinAngle * desired.x + cosAngle * desired.y)
    let limit = pointwiseMax(.zero, (scaled - cover) / 2)
    let clamped = pointwiseMin(limit, pointwiseMax(-limit, local))
    let offset = SIMD2(cosAngle * clamped.x - sinAngle * clamped.y, sinAngle * clamped.x + cosAngle * clamped.y)
    return Placement(cropSize: crop, imageSize: scaled, angle: angle, offset: offset)
  }

  private func cropSize(fitting available: SIMD2<Float>) -> SIMD2<Float>? {
    guard aspectRatio.isFinite, aspectRatio > 0, available.x.isFinite, available.y.isFinite,
          available.x > 0, available.y > 0 else { return nil }
    let height = min(available.y, available.x / aspectRatio)
    let width = min(available.x, height * aspectRatio)
    return width > 0 && height > 0 ? SIMD2(width, height) : nil
  }

  /// Renders an already oriented image into the crop, bounded by maxPixel
  /// along either output edge.
  public func render(_ image: CGImage, maxPixel: Int = 2048) throws -> CGImage {
    let source = SIMD2(Float(image.width), Float(image.height))
    let maxSize = Float(maxPixel)
    guard let layout = placement(imageSize: source, fitting: pointwiseMin(source, SIMD2(repeating: maxSize))),
          let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw CocoaError(.fileWriteUnknown) }
    let width = max(1, Int(layout.cropSize.x.rounded()))
    let height = max(1, Int(layout.cropSize.y.rounded()))
    let alpha: CGImageAlphaInfo = switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: .noneSkipLast
    default: .premultipliedLast
    }
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: alpha.rawValue) else { throw CocoaError(.fileWriteUnknown) }
    let size = layout.imageSize
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(width) / CGFloat(layout.cropSize.x), y: CGFloat(height) / CGFloat(layout.cropSize.y))
    context.translateBy(x: CGFloat(layout.cropSize.x / 2 + layout.offset.x),
                        y: CGFloat(layout.cropSize.y / 2 - layout.offset.y))
    context.rotate(by: -CGFloat(layout.angle.radians))
    context.draw(image, in: CGRect(x: CGFloat(-size.x / 2), y: CGFloat(-size.y / 2),
                                   width: CGFloat(size.x), height: CGFloat(size.y)))
    guard let result = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    return result
  }
}

/// A flexible, clipped crop preview with simultaneous pan, pinch and rotation.
/// Supply an image view that fills its assigned rectangle while keeping the
/// original aspect ratio. The binding receives the final crop on gesture end.
public struct PhotoCropCanvas<Content: View>: View {
  let crop: Binding<PhotoCrop>
  let imageSize: SIMD2<Float>
  let maximumZoom: Float
  let content: Content
  @State private var available = SIMD2<Float>.zero
  @State private var translation: SIMD2<Float>?
  @State private var magnification: Float?
  @State private var rotation: Float?

  public init(imageSize: SIMD2<Float>, crop: Binding<PhotoCrop>, maximumZoom: Float = 5,
              @ViewBuilder content: () -> Content) {
    self.imageSize = imageSize
    self.crop = crop
    self.maximumZoom = maximumZoom.isFinite ? max(1, maximumZoom) : 5
    self.content = content()
  }

  public var body: some View {
    ZStack {
      if let layout = preview.placement(imageSize: imageSize, fitting: available) {
        let fitted = imageSize * min(layout.cropSize.x / imageSize.x, layout.cropSize.y / imageSize.y)
        ZStack {
          Rectangle(fill: .clear)
          content
            .frame(width: fitted.x, height: fitted.y)
            .scaleEffect(layout.imageSize.x / fitted.x)
            .rotationEffect(layout.angle)
            .offset(x: layout.offset.x, y: layout.offset.y)
        }
        .frame(width: layout.cropSize.x, height: layout.cropSize.y)
        .clipped()
        .onDrag(changed: { translation = $0.translation / layout.cropSize }, ended: { value in
          guard translation != nil else { return }
          translation = nil
          if !value.isCancelled { commit { $0.translation += value.translation / layout.cropSize } }
        })
        .onPinch(changed: { magnification = $0.scale }, ended: { value in
          guard magnification != nil else { return }
          magnification = nil
          if !value.isCancelled { commit { $0.zoom = zoom($0.zoom * value.scale) } }
        })
        .onRotation(changed: { rotation = $0.angle.radians }, ended: { value in
          guard rotation != nil else { return }
          rotation = nil
          if !value.isCancelled { commit { $0.angle.radians += value.angle.radians } }
        })
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: SIMD2<Float>.self, of: { $0.size }) { available = $0 }
    .onChange(of: crop.wrappedValue.aspectRatio) {
      translation = nil
      magnification = nil
      rotation = nil
    }
  }

  private var preview: PhotoCrop {
    var value = crop.wrappedValue
    if let translation { value.translation += translation }
    if let magnification { value.zoom = zoom(value.zoom * magnification) }
    if let rotation { value.angle.radians += rotation }
    return value
  }

  private func zoom(_ value: Float) -> Float { min(maximumZoom, max(1, value)) }

  private func commit(_ update: (inout PhotoCrop) -> Void) {
    var value = crop.wrappedValue
    update(&value)
    if translation == nil, magnification == nil, rotation == nil,
       let placement = value.placement(imageSize: imageSize, fitting: available) {
      value.translation = placement.offset / placement.cropSize
    }
    crop.wrappedValue = value
  }
}
