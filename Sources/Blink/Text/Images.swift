import Foundation
import ImageIO
import CoreGraphics
import Synchronization
import os   // Logger: интерполяция OSLogMessage требует импорта в файле вызова
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Источник картинки. ponytail: .data хешируется/сравнивается по содержимому при каждом сопоставлении — для больших
/// данных предпочитать .file. Байты `.data` держит ImageRegistry до конца процесса (аудит памяти MA3): анимированные
/// GIF/APNG/WebP велики — для них тем более `.file`.
/// `.symbol` — SF Symbol с размером (pt) и весом (CSS 100…900) шрифта окружения, `.asset` — картинка asset catalog бандла
/// (решение 3 плана 21): растеризуются в фоне декода под размер рамки.
public enum ImageSource: Hashable, Sendable {
  case file(URL)
  case data(Data)
  case symbol(name: String, pointSize: Float, weight: Float)
  case asset(name: String, bundlePath: String)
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
      // Потолок id — ImagePayload.maxID (2^26 − 1): биты 26–31 payload'а — флаги.
      precondition(st.sources.count <= Int(ImagePayload.maxID), "ImageRegistry переполнен")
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

/// Node.payload картинки: ImageID в битах 0–25, бит 31 — fit (вписать с сохранением пропорций), бит 30 — анимированная
/// (решение 3 плана 17), бит 29 — видео (решение 4): id тогда — из VideoRegistry, бит 28 — fill (покрыть рамку, лишнее
/// срезать по центру через uv; решение 2 плана 21), бит 27 — шаблон (растр белый, цвет — тон квада; решение 3), бит 26 —
/// затухание после декода (`fadeIn`, решение 4; длительность — `RenderTree.imageFades`). Отсюда потолок id — `maxID`,
/// его держат оба реестра.
public enum ImagePayload {
  static let fitBit: UInt32 = 1 << 31
  static let animatedBit: UInt32 = 1 << 30
  static let videoBit: UInt32 = 1 << 29
  static let fillBit: UInt32 = 1 << 28
  static let templateBit: UInt32 = 1 << 27
  static let fadeBit: UInt32 = 1 << 26
  public static let maxID: ImageID = (1 << 26) - 1

  public static func encode(id: ImageID, fit: Bool, fill: Bool = false, animated: Bool = false, video: Bool = false,
                            template: Bool = false, fade: Bool = false) -> Int32 {
    precondition(id <= maxID, "ImageID \(id) выше потолка payload'а")
    return Int32(bitPattern: id | (fit ? fitBit : 0) | (fill ? fillBit : 0) | (animated ? animatedBit : 0) | (video ? videoBit : 0)
                 | (template ? templateBit : 0) | (fade ? fadeBit : 0))
  }
  public static func decode(_ payload: Int32) -> (id: ImageID, fit: Bool) {
    let raw = UInt32(bitPattern: payload)
    return (raw & maxID, raw & fitBit != 0)
  }
  public static func isAnimated(_ payload: Int32) -> Bool { UInt32(bitPattern: payload) & animatedBit != 0 }
  public static func isVideo(_ payload: Int32) -> Bool { UInt32(bitPattern: payload) & videoBit != 0 }
  public static func isFill(_ payload: Int32) -> Bool { UInt32(bitPattern: payload) & fillBit != 0 }
  public static func isTemplate(_ payload: Int32) -> Bool { UInt32(bitPattern: payload) & templateBit != 0 }
  public static func isFading(_ payload: Int32) -> Bool { UInt32(bitPattern: payload) & fadeBit != 0 }
}

/// BGRA premultiplied, готово в текстуру. Анимированная (решение 3 плана 17): `bytes` — атлас-сетка кадров, `delays` —
/// длительности кадров (с), `cell` — размер кадра в px, `cols` — кадров в ряду. Кадр k — ячейка (k % cols, k / cols)
/// с шагом cell + 2: вокруг кадра рамка в 1 px — копия его края, чтобы билинейная выборка у края не брала соседа.
/// Статичная — `delays` пуст. `maxPixel` — запрос, под который декодирована (у fill — покрывающий, решение 4 плана 21):
/// с ним ImageStore сравнивает следующие запросы.
struct DecodedImage: Sendable {
  var width: Int
  var height: Int
  var bytes: [UInt8]
  var delays: [Double] = []
  var cell = SIMD2<Int>.zero
  var cols = 1
  var maxPixel = 0
}

enum ImageDecoder {
  /// ponytail: на анимированную картинку ≤ 120 кадров и ≤ 16 МБ атласа, сторона атласа ≤ 8192 (есть у всех GPU
  /// iOS 18). Больше — каждый n-й кадр, задержки пропущенных прибавляются к оставленному. Апгрейд — стриминг кадров.
  static let maxFrames = 120
  static let maxAtlasBytes = 16 << 20
  static let maxAtlasSide = 8192

  /// Фоновый поток. ImageIO downsampling до maxPixel по большей стороне (спек §10), затем draw в BGRA-контекст — он
  /// же делает premultiply. `animated`, больше одного кадра и у кадра 0 словарь анимации (GIF/APNG/WebP — `delay`) —
  /// все кадры в атлас (`frames`), иначе первый кадр: многокадровые ICO/TIFF/HEIF — не анимация (M4 ревью Task 3).
  /// nil — источник не читается. ponytail: vImage — когда decode покажется в профиле.
  /// `template` (решение 3 плана 21) — растр белый с альфой источника: цвет даёт тон квада.
  /// `fill` — рамка в px у `scaledToFill` (решение 4 плана 21): пропорции источника известны до декода (заголовок
  /// ImageIO, размер символа), и запрос сразу покрывающий — `cover`: видимая после обрезки часть в полном разрешении
  /// рамки одним декодом.
  static func decode(_ s: ImageSource, maxPixel: Int, fill: SIMD2<Float>? = nil, animated: Bool = false,
                     template: Bool = false) -> DecodedImage? {
    guard var d = raster(s, maxPixel: maxPixel, fill: fill, animated: animated, template: template) else { return nil }
    if template {
      d.bytes.withUnsafeMutableBytes { p in   // premultiplied белый: B = G = R = A
        var i = 0
        while i < p.count { p[i] = p[i + 3]; p[i + 1] = p[i + 3]; p[i + 2] = p[i + 3]; i += 4 }
      }
    }
    return d
  }

  /// Запрос покрывающего декода (`scaledToFill`, решение 4 плана 21): рамка `px` картинкой с пропорциями k = w/h —
  /// max(px.x, px.y·k) × max(px.y, px.x/k); запрос — его большая сторона, не меньше `maxPixel`.
  static func cover(_ maxPixel: Int, _ px: SIMD2<Float>, _ k: Float) -> Int {
    max(maxPixel, Int(max(px.y * k, px.x / k).rounded(.up)))
  }

  /// Пропорции w/h, в которых картинку отдаст thumbnail (EXIF-ориентации 5–8 — с поворотом на 90°, стороны
  /// меняются местами); nil — в заголовке нет размера.
  private static func aspect(_ src: CGImageSource) -> Float? {
    guard let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
    else { return nil }
    return (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? Float(h) / Float(w) : Float(w) / Float(h)
  }

  private static func raster(_ s: ImageSource, maxPixel: Int, fill: SIMD2<Float>?, animated: Bool,
                             template: Bool) -> DecodedImage? {
    let src: CGImageSource?
    switch s {
    case .file(let u): src = CGImageSourceCreateWithURL(u as CFURL, nil)
    case .data(let d): src = CGImageSourceCreateWithData(d as CFData, nil)
    case .symbol, .asset: return vector(s, maxPixel: maxPixel, fill: fill, template: template)
    }
    guard let src else { return nil }
    let maxPixel = fill.flatMap { px in aspect(src).map { cover(maxPixel, px, $0) } } ?? maxPixel
    guard let first = thumbnail(src, 0, maxPixel) else { return nil }
    let w = first.width, h = first.height
    let count = CGImageSourceGetCount(src)
    if animated, count > 1, w + 2 <= maxAtlasSide, h + 2 <= maxAtlasSide, delay(src, 0) != nil,
       let d = frames(src, count: count, first: first, maxPixel: maxPixel) {
      return d
    }
    guard let bytes = bitmap(w, h, { $0.draw(first, in: CGRect(x: 0, y: 0, width: w, height: h)) }) else { return nil }
    return DecodedImage(width: w, height: h, bytes: bytes, maxPixel: maxPixel)
  }

  /// Кадры в атлас-сетку ближе к квадрату; каждый n-й, если все не влезают в лимиты (см. `maxFrames`). Лимит байт — на
  /// всю сетку с пустыми ячейками (M1 ревью Task 3): не влезла — шаг больше. Остался один кадр — nil: картинка
  /// статичная, без атласа и перестроек раз в цикл (M3).
  private static func frames(_ src: CGImageSource, count: Int, first: CGImage, maxPixel: Int) -> DecodedImage? {
    let fw = first.width, fh = first.height, sw = fw + 2, sh = fh + 2   // ячейка с рамкой
    let perSide = (x: maxAtlasSide / sw, y: maxAtlasSide / sh)
    let cap = max(1, min(maxFrames, maxAtlasBytes / (sw * sh * 4), perSide.x * perSide.y))
    var step = (count + cap - 1) / cap
    var kept = 0, cols = 0, rows = 0
    while true {
      kept = (count + step - 1) / step
      cols = Int((Double(kept * sh) / Double(sw)).squareRoot().rounded(.up))
      cols = min(max(cols, (kept + perSide.y - 1) / perSide.y), kept, perSide.x)
      rows = (kept + cols - 1) / cols
      if kept == 1 || cols * rows * sw * sh * 4 <= maxAtlasBytes { break }
      step += 1
    }
    guard kept > 1 else { return nil }
    let w = cols * sw, h = rows * sh
    var delays = [Double](repeating: 0, count: kept)
    var i = 0
    while i < count {
      delays[i / step] += delay(src, i) ?? 0.1
      i += 1
    }
    guard var bytes = bitmap(w, h, { ctx in
      var k = 0
      while k < kept {
        if let img = k == 0 ? first : thumbnail(src, k * step, maxPixel) {
          // Строка 0 памяти — верх, а у CG y растёт вверх.
          ctx.draw(img, in: CGRect(x: k % cols * sw + 1, y: h - k / cols * sh - 1 - fh, width: fw, height: fh))
        }
        k += 1
      }
    }) else { return nil }
    bytes.withUnsafeMutableBytes { raw in   // рамка ячейки — копия края кадра (clamp_to_edge внутри атласа)
      let p = raw.bindMemory(to: UInt32.self)
      var k = 0
      while k < kept {
        let x0 = k % cols * sw, y0 = k / cols * sh
        for y in (y0 + 1)...(y0 + fh) { p[y * w + x0] = p[y * w + x0 + 1]; p[y * w + x0 + fw + 1] = p[y * w + x0 + fw] }
        for x in x0..<(x0 + sw) { p[y0 * w + x] = p[(y0 + 1) * w + x]; p[(y0 + fh + 1) * w + x] = p[(y0 + fh) * w + x] }
        k += 1
      }
    }
    return DecodedImage(width: w, height: h, bytes: bytes, delays: delays, cell: SIMD2(fw, fh), cols: cols,
                        maxPixel: maxPixel)
  }

  /// Длительность кадра i (с) из GIF/APNG/WebP, без клампа ImageIO; меньше 0.02 с — 0.1 с, как у браузеров. nil — у
  /// кадра нет словаря GIF/PNG/WebP (не анимация). Счётчик повторов не читается: цикл бесконечный (ponytail).
  static func delay(_ src: CGImageSource, _ i: Int) -> Double? {
    let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
    let keys = [(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
                (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
                (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)]
    for (dict, unclamped, clamped) in keys {
      guard let d = p?[dict] as? [CFString: Any] else { continue }
      let t = (d[unclamped] as? Double) ?? (d[clamped] as? Double) ?? 0
      return t < 0.02 ? 0.1 : t
    }
    return nil
  }

  /// Символ или картинка каталога (решение 3 плана 21): рисуется UIKit (на Mac — AppKit, для тестов) прямо в
  /// BGRA-контекст декода, большей стороной в `maxPixel` — пиксельный размер рамки; вектор (символ, PDF) остаётся резким.
  private static func vector(_ s: ImageSource, maxPixel: Int, fill: SIMD2<Float>?, template: Bool) -> DecodedImage? {
    guard let img = PlatformImage.make(s, template: template), img.size.width > 0, img.size.height > 0 else { return nil }
    let maxPixel = fill.map { cover(maxPixel, $0, Float(img.size.width / img.size.height)) } ?? maxPixel
    let k = Double(max(1, maxPixel)) / max(img.size.width, img.size.height)
    let w = max(1, Int((img.size.width * k).rounded())), h = max(1, Int((img.size.height * k).rounded()))
    guard let bytes = bitmap(w, h, { ctx in
      #if canImport(UIKit)
      UIGraphicsPushContext(ctx)
      ctx.translateBy(x: 0, y: CGFloat(h))   // UIKit рисует с y вниз
      ctx.scaleBy(x: 1, y: -1)
      img.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
      UIGraphicsPopContext()
      #else
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
      img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
      NSGraphicsContext.restoreGraphicsState()
      #endif
    }) else { return nil }
    return DecodedImage(width: w, height: h, bytes: bytes, maxPixel: maxPixel)
  }

  private static func thumbnail(_ src: CGImageSource, _ i: Int, _ maxPixel: Int) -> CGImage? {
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                 kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceShouldCacheImmediately: true,
                                 kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel)]
    return CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary)
  }

  /// Нулевой BGRA premultiplied буфер w×h и контекст на нём для `draw`; nil — контекст не создался.
  private static func bitmap(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
      guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
      else { return false }
      draw(ctx)
      return true
    }
    return ok ? bytes : nil
  }
}

/// SF Symbols и asset catalog (решение 3 плана 21): платформенная картинка источника (любой тред) и собственный размер
/// символа — для раскладки на UIActor.
enum PlatformImage {
  /// nil — не `.symbol`/`.asset` или такой картинки нет. Символ-оригинал — многоцветный, где он есть (как у SwiftUI).
  #if canImport(UIKit)
  static func make(_ s: ImageSource, template: Bool = true) -> UIImage? {
    switch s {
    case .symbol(let name, let size, let weight):
      let w = UIImage.SymbolWeight(rawValue: Int(min(9, max(1, (weight / 100).rounded())))) ?? .regular   // 100 → 1 … 900 → 9
      let c = UIImage.SymbolConfiguration(pointSize: CGFloat(size), weight: w)
      return UIImage(systemName: name, withConfiguration: template ? c : c.applying(UIImage.SymbolConfiguration.preferringMulticolor()))
    case .asset(let name, let path):
      return Bundle(path: path).flatMap { UIImage(named: name, in: $0, with: nil) }
    case .file, .data: return nil
    }
  }
  #else
  static func make(_ s: ImageSource, template: Bool = true) -> NSImage? {
    switch s {
    case .symbol(let name, let size, let weight):
      let c = NSImage.SymbolConfiguration(pointSize: CGFloat(size), weight: NSFont.Weight(FontTable.ctWeight(weight)))
      return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(c)
    case .asset(let name, let path):
      return Bundle(path: path)?.image(forResource: name)
    case .file, .data: return nil
    }
  }
  #endif

  private struct Sizes { var known: [ImageSource: SIMD2<Float>] = [:]; var missing: Set<String> = [] }
  private static let sizes = Mutex(Sizes())

  /// Собственный размер символа в points, кэш по источнику — (имя, размер, вес). Нет такого символа — ноль и одно
  /// сообщение в лог на имя. ponytail: кэш только растёт, как FontTable, — анимация размера шрифта заводит запись на
  /// каждое промежуточное значение (и id в ImageRegistry); апгрейд — квантовать размер.
  static func symbolSize(_ s: ImageSource) -> SIMD2<Float> {
    if let known = sizes.withLock({ $0.known[s] }) { return known }
    let size = make(s).map { SIMD2(Float($0.size.width), Float($0.size.height)) } ?? .zero   // UIImage — вне замка
    let log = sizes.withLock { st -> Bool in
      st.known[s] = size
      guard size == .zero, case .symbol(let name, _, _) = s else { return false }
      return st.missing.insert(name).inserted
    }
    if log, case .symbol(let name, _, _) = s {
      Signposts.diagnostics.error("Image(systemName:): символа \(name, privacy: .public) нет — пустая картинка")
    }
    return size
  }
}
