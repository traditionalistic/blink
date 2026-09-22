import Metal
import CoreText
import CoreGraphics
import Synchronization
import os

/// Атлас глифов (спек §10, решения 1–3, 5). Только render thread; владеет Renderer.
/// Линейная текстура поверх shared MTLBuffer: CGBitmapContext рисует глиф прямо в память буфера, отдельной выгрузки
/// нет. Новые глифы ложатся только в ещё не занятые области, освобождения нет, поэтому кадры в полёте (≤ 3) читают
/// неизменные байты — кроме смены scale: `prepare` зануляет буфер, который эти кадры ещё сэмплируют, и на один кадр
/// текст может мигнуть. ponytail: смена scale редка (перенос окна на другой экран), артефакт разовый; апгрейд —
/// дождаться завершения кадров в полёте перед сбросом. ponytail: один RGBA-атлас 2048² (16 МБ) и для обычных глифов
/// (белый premultiplied — цвет даёт tint), и для цветных эмодзи; shelf-упаковка. Апгрейд: alpha-атлас R8 +
/// swizzle-view, skyline, вытеснение.
public final class GlyphAtlas: @unchecked Sendable {
  public static let size = 2048
  /// Эпохи уникальны на процесс: размещение, посчитанное для другого атласа (второй Renderer) или до сброса,
  /// не совпадёт по эпохе и пересчитается (решение 4).
  private static let epochs = Atomic<UInt32>(0)

  struct Key: Hashable { var font: UInt16; var glyph: UInt16; var sub: UInt8 }
  /// Всё в px. offset — от origin глифа (baseline, x) до левого верхнего угла битмапа: (x0, −y1).
  public struct Entry {
    public var uv0: SIMD2<Float>
    public var uv1: SIMD2<Float>
    public var size: SIMD2<Float>
    public var offset: SIMD2<Float>
    public var isColor: Bool
  }

  let buffer: MTLBuffer
  let bytesPerRow: Int
  public let texture: MTLTexture
  public let slot: UInt32
  public private(set) var scale: Float = 0
  public private(set) var epoch: UInt32 = 0
  public private(set) var full = false
  /// Глифов, не нарисованных из-за переполнения атласа (диагностика: текст начинает пропадать частями).
  public private(set) var droppedGlyphs = 0
  private var entries: [Key: Entry] = [:]
  private var shelfX = 0, shelfY = 0, shelfH = 0
  private let colorSpace = CGColorSpaceCreateDeviceRGB()

  init(device: MTLDevice, textures: TextureTable) {
    let side = GlyphAtlas.size
    let align = device.minimumLinearTextureAlignment(for: .bgra8Unorm)
    bytesPerRow = (side * 4 + align - 1) / align * align
    buffer = device.makeBuffer(length: bytesPerRow * side, options: .storageModeShared)!   // обнулён при создании
    buffer.label = "glyphAtlas"
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
    desc.usage = .shaderRead
    desc.storageMode = .shared
    // Симулятор разрешает линейную текстуру только поверх .private-буфера, в который CPU не пишет,
    // поэтому там обычная текстура и догрузка нарисованного глифа через replace(region:). Текст на
    // симуляторе всё равно не рисуется (нет bindless-таблицы текстур) — это только чтобы не падать.
    #if targetEnvironment(simulator)
    texture = device.makeTexture(descriptor: desc)!
    #else
    texture = buffer.makeTexture(descriptor: desc, offset: 0, bytesPerRow: bytesPerRow)!
    #endif
    texture.label = "glyphAtlas"
    slot = textures.register(texture)
  }

  /// Начало кадра. Смена scale (другой экран) — атлас с нуля и новая эпоха.
  func prepare(scale s: Float) {
    if s == scale { return }
    // Первый prepare (scale 0 — ещё ничего не растеризовано) идёт по памяти от makeBuffer, а она уже занулена:
    // memset здесь разом закоммитил бы 16 МБ физических страниц в самом дорогом, холодном кадре.
    let dirty = scale != 0
    scale = s
    epoch = GlyphAtlas.epochs.add(1, ordering: .relaxed).newValue
    entries.removeAll(keepingCapacity: true)
    shelfX = 0; shelfY = 0; shelfH = 0; full = false
    droppedGlyphs = 0
    if dirty { memset(buffer.contents(), 0, buffer.length) }
  }

  /// Глиф в атласе (растеризует при первом обращении). nil — атлас полон: глиф не рисуется.
  func resolve(font: UInt16, glyph: UInt16, sub: UInt8) -> Entry? {
    let k = Key(font: font, glyph: glyph, sub: sub)
    if let e = entries[k] { return e }
    guard let e = rasterize(k) else { droppedGlyphs += 1; return nil }
    entries[k] = e
    return e
  }

  private func rasterize(_ k: Key) -> Entry? {
    let f = FontTable.shared.entry(k.font)
    var g = CGGlyph(k.glyph)
    var r = CGRect.zero
    CTFontGetBoundingRectsForGlyphs(f.font, .horizontal, &g, &r, 1)
    let s = CGFloat(scale), subOff = CGFloat(k.sub) / 3
    // Пиксельный bbox с запасом 1 px под AA; sub сдвигает глиф на треть пикселя вправо. y — вверх (CG).
    let x0 = Int(floor(r.minX * s + subOff)) - 1, x1 = Int(ceil(r.maxX * s + subOff)) + 1
    let y0 = Int(floor(r.minY * s)) - 1, y1 = Int(ceil(r.maxY * s)) + 1
    let w = max(1, x1 - x0), h = max(1, y1 - y0)
    guard let at = allocate(w, h) else { return nil }
    let base = buffer.contents() + at.y * bytesPerRow + at.x * 4
    // Контекст с bytesPerRow атласа: строки битмапа — строки атласа, нулевая строка памяти — верх глифа.
    guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    // Гарантий, что makeBuffer отдаёт занулённую память, Metal не даёт, а первый prepare memset не делает:
    // под глиф чистим ровно его прямоугольник (холодный путь, один раз на глиф).
    ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setAllowsFontSmoothing(false)
    ctx.setShouldSmoothFonts(false)          // без LCD-сглаживания: атлас — маска, а не картинка на известном фоне
    ctx.translateBy(x: CGFloat(-x0) + subOff, y: CGFloat(-y0))
    ctx.scaleBy(x: s, y: s)
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))   // белый; цветные шрифты (эмодзи) CG рисует своими цветами
    var origin = CGPoint.zero
    CTFontDrawGlyphs(f.font, &g, &origin, 1, ctx)
    #if targetEnvironment(simulator)
    texture.replace(region: MTLRegionMake2D(at.x, at.y, w, h), mipmapLevel: 0, withBytes: base, bytesPerRow: bytesPerRow)
    #endif
    let side = Float(GlyphAtlas.size)
    return Entry(uv0: SIMD2(Float(at.x) / side, Float(at.y) / side),
                 uv1: SIMD2(Float(at.x + w) / side, Float(at.y + h) / side),
                 size: SIMD2(Float(w), Float(h)), offset: SIMD2(Float(x0), Float(-y1)), isColor: f.isColor)
  }

  /// Полки сверху вниз; глиф не влез в текущую — новая полка под ней. Нет места — nil (и full).
  func allocate(_ w: Int, _ h: Int) -> (x: Int, y: Int)? {
    let side = GlyphAtlas.size
    if shelfX + w > side { shelfY += shelfH; shelfX = 0; shelfH = 0 }
    // Глиф шире всего атласа — это не заполнение: `full` не ставим, иначе настоящее заполнение потом не залогируется.
    guard w <= side else {
      Signposts.diagnostics.error("GlyphAtlas: глиф шире атласа (\(w, privacy: .public) px) — не рисуется")
      return nil
    }
    guard shelfY + h <= side else {
      // ponytail: без вытеснения; глиф пропадает. Один лог на заполнение — иначе текст перестаёт появляться
      // частями без единого сигнала. Без assertionFailure: тест намеренно исчерпывает атлас.
      if !full {
        full = true
        Signposts.diagnostics.error("GlyphAtlas заполнен (scale \(self.scale, privacy: .public)): новые глифы не рисуются")
      }
      return nil
    }
    let p = (x: shelfX, y: shelfY)
    shelfX += w
    shelfH = max(shelfH, h)
    return p
  }
}
