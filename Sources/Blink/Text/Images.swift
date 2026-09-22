import Foundation
import ImageIO
import CoreGraphics
import Synchronization

/// Источник картинки. ponytail: .data хешируется/сравнивается по содержимому при каждом сопоставлении — для больших
/// данных предпочитать .file.
public enum ImageSource: Hashable, Sendable {
  case file(URL)
  case data(Data)
}

public typealias ImageID = UInt32

/// Процесс-глобальный реестр источников: id выдаётся на UIActor (Image._reconcile), декодер по id находит
/// источник. Только добавление. ponytail: без вытеснения — `.data`-источник держит свои байты до конца
/// процесса; лимит памяти и вытеснение картинок — подпроект 5.
public final class ImageRegistry: Sendable {
  public static let shared = ImageRegistry()
  private struct State { var ids: [ImageSource: ImageID] = [:]; var sources: [ImageSource] = [] }
  private let state = Mutex(State())
  private init() {}

  public func id(for s: ImageSource) -> ImageID {
    state.withLock { st in
      if let i = st.ids[s] { return i }
      precondition(st.sources.count < Int(Int32.max), "ImageRegistry переполнен")
      st.sources.append(s)
      let i = ImageID(st.sources.count - 1)
      st.ids[s] = i
      return i
    }
  }

  func source(_ id: ImageID) -> ImageSource { state.withLock { $0.sources[Int(id)] } }

  /// Debug-проверка на стороне дерева: id выдан этим реестром (см. `RenderTree.makeImage`).
  func isRegistered(_ id: ImageID) -> Bool { state.withLock { Int(id) < $0.sources.count } }
}

/// Node.payload картинки: ImageID в младших 31 бите, старший бит — fit (вписать с сохранением пропорций).
public enum ImagePayload {
  public static func encode(id: ImageID, fit: Bool) -> Int32 { Int32(bitPattern: id | (fit ? 0x8000_0000 : 0)) }
  public static func decode(_ payload: Int32) -> (id: ImageID, fit: Bool) {
    let raw = UInt32(bitPattern: payload)
    return (raw & 0x7FFF_FFFF, raw & 0x8000_0000 != 0)
  }
}

/// BGRA premultiplied, готово в текстуру.
struct DecodedImage: Sendable {
  var width: Int
  var height: Int
  var bytes: [UInt8]
}

enum ImageDecoder {
  /// Фоновый поток. ImageIO downsampling до maxPixel по большей стороне (спек §10), затем один draw в
  /// BGRA-контекст — он же делает premultiply. nil — источник не читается. ponytail: vImage — когда decode
  /// покажется в профиле.
  static func decode(_ s: ImageSource, maxPixel: Int) -> DecodedImage? {
    let src: CGImageSource?
    switch s {
    case .file(let u): src = CGImageSourceCreateWithURL(u as CFURL, nil)
    case .data(let d): src = CGImageSourceCreateWithData(d as CFData, nil)
    }
    guard let src else { return nil }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                 kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceShouldCacheImmediately: true,
                                 kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel)]
    guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    let w = img.width, h = img.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
      guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
      else { return false }
      ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    return ok ? DecodedImage(width: w, height: h, bytes: bytes) : nil
  }
}
