import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import Blink

@Test func photoCropClampsRotatedEdgesAndPreservesFramingAcrossSizes() throws {
  let crop = PhotoCrop(aspectRatio: 1.25, zoom: 1.6, angle: .degrees(37), translation: SIMD2(3, -1))
  let source = SIMD2<Float>(400, 600)
  let small = try #require(crop.placement(imageSize: source, fitting: SIMD2(220, 300)))
  let large = try #require(crop.placement(imageSize: source, fitting: SIMD2(660, 900)))
  #expect(abs(large.offset.x - 3 * small.offset.x) < 0.001)
  #expect(abs(large.offset.y - 3 * small.offset.y) < 0.001)
  let inverseRotation = Transform2D(rotation: -crop.angle.radians).affine(in: .zero)
  for x: Float in [-0.5, 0.5] {
    for y: Float in [-0.5, 0.5] {
      let corner = small.cropSize * SIMD2(x, y)
      let local = inverseRotation.linear(corner - small.offset)
      #expect(abs(local.x) <= small.imageSize.x / 2 + 0.001)
      #expect(abs(local.y) <= small.imageSize.y / 2 + 0.001)
    }
  }
  #expect(PhotoCrop(aspectRatio: .nan).placement(imageSize: source, fitting: source) == nil)
}

@Test func photoCropExportMatchesClockwisePreview() throws {
  let input = try bicolorImage()
  let rendered = try PhotoCrop(aspectRatio: 1, angle: .degrees(90)).render(input, maxPixel: 12)
  #expect(rendered.width == 12 && rendered.height == 12)
  let bytes = try #require(rendered.dataProvider?.data)
  let pixels = try #require(CFDataGetBytePtr(bytes))
  let top = 2 * rendered.bytesPerRow + 5 * 4
  let bottom = 9 * rendered.bytesPerRow + 5 * 4
  #expect(pixels[top] > 240 && pixels[top + 2] < 16)
  #expect(pixels[bottom] < 16 && pixels[bottom + 2] > 240)
}

private func bicolorImage() throws -> CGImage {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: 16, height: 24))
  context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
  context.fill(CGRect(x: 16, y: 0, width: 16, height: 24))
  return try #require(context.makeImage())
}

@Test @UIActor func photoCropCanvasCombinesGesturesAndKeepsTheCommittedCropOnCancellation() throws {
  let scene = Scene(viewport: SIMD2(240, 300))
  var crop = PhotoCrop(aspectRatio: 1, zoom: 2)
  scene.setContent(PhotoCropCanvas(imageSize: SIMD2(400, 300), crop: Binding(get: { crop }, set: { crop = $0 })) {
    Rectangle(fill: .white)
  })
  scene.commit()
  scene.commit()
  let center = SIMD2<Float>(120, 150)
  let drag = try #require(scene.source.hitTest(center, mask: .drag))
  let pinch = try #require(scene.source.hitTest(center, mask: .pinch))
  let rotation = try #require(scene.source.hitTest(center, mask: .rotation))
  scene.handle(GestureEvent(kind: .dragChanged, target: drag, location: center, translation: SIMD2(24, 0)))
  scene.handle(GestureEvent(kind: .pinchChanged, target: pinch, location: center, scale: 1.5))
  scene.handle(GestureEvent(kind: .rotationChanged, target: rotation, location: center, rotation: 0.3))
  scene.commit()
  #expect(crop.zoom == 2 && crop.angle == .zero && crop.translation == .zero)

  scene.handle(GestureEvent(kind: .rotationEnded, target: rotation, location: center, rotation: 0.3))
  scene.handle(GestureEvent(kind: .pinchEnded, target: pinch, location: center, scale: 1.5, isCancelled: true))
  scene.handle(GestureEvent(kind: .dragEnded, target: drag, location: center, translation: SIMD2(24, 0)))
  #expect(crop.zoom == 2 && crop.angle == .radians(0.3))
  #expect(abs(crop.translation.x - 0.1) < 0.001 && abs(crop.translation.y) < 0.001)
}

@Test func photoCropOwnsAnIndependentExport() async throws {
  let data = NSMutableData()
  let encoder = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(encoder, try bicolorImage(), nil)
  try #require(CGImageDestinationFinalize(encoder))
  let original = try await BlinkPickedPhoto.importing(data as Data)
  var exported: BlinkPickedPhoto? = try await original.cropped(PhotoCrop(aspectRatio: 1))
  let url = try #require(exported?.url)
  #expect(original.pixelSize == SIMD2(32, 24))
  #expect(exported?.pixelSize == SIMD2(24, 24) && url != original.url)
  #expect(FileManager.default.fileExists(atPath: url.path))
  exported = nil
  #expect(!FileManager.default.fileExists(atPath: url.path))
  #expect(FileManager.default.fileExists(atPath: original.url.path))
}
