import Testing
import Metal
@testable import Blink

#if targetEnvironment(simulator)
private let onSimulator = true
#else
private let onSimulator = false
#endif

private func renderText(_ shaped: ShapedText, color: RGBA, opacity: Float, at origin: SIMD2<Float>, scale: Float,
                        size: (Int, Int), renderer: Renderer) throws -> Pixels {
  var snap = FrameSnapshot()
  snap.viewport = SIMD2(Float(size.0) / scale, Float(size.1) / scale)
  snap.ops.append(FrameSnapshot.Op(kind: .text, node: 0, paint: 0, opacity: opacity, frame: Rect(origin: origin, size: shaped.size)))
  snap.texts.append(FrameSnapshot.TextRun(shaped: shaped, color: color))
  return try PixelHarness.render(size: size, scale: scale, renderer: renderer) { list in
    DisplayListBuilder.build(snap, scale: scale, glyphs: renderer.glyphs, into: &list)
  }
}

/// Точка стоит у baseline: чернила — в нижней половине строки, ниже низа строки их нет. Проверяет ориентацию
/// битмапа (верх атласа = верх глифа) и вертикальное размещение.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func periodInkSitsAtTheBottomOfItsLine() throws {
  let renderer = try Renderer(context: MetalContext.make())
  let shaped = TextShaper.shape(TextProps(".", font: Font(size: 40)), maxWidth: .infinity)
  let px = try renderText(shaped, color: .white, opacity: 1, at: SIMD2(4, 4), scale: 1, size: (64, 64), renderer: renderer)
  var rows: [Int] = []
  for y in 0..<64 { for x in 0..<64 where px[x, y].r > 96 { rows.append(y); break } }
  let top = 4, height = Int(shaped.size.y)
  #expect(!rows.isEmpty && rows.min()! > top + height / 2 && rows.max()! <= top + height)
}

@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func textColorAndOpacityTintGlyphs() throws {
  let renderer = try Renderer(context: MetalContext.make())
  let shaped = TextShaper.shape(TextProps("I", font: Font(size: 48, weight: 900)), maxWidth: .infinity)
  let px = try renderText(shaped, color: RGBA(r: 1, g: 0, b: 0), opacity: 0.5, at: SIMD2(2, 2), scale: 2, size: (64, 128), renderer: renderer)
  var maxR = 0, maxG = 0
  for y in 0..<128 { for x in 0..<64 { maxR = max(maxR, Int(px[x, y].r)); maxG = max(maxG, Int(px[x, y].g)) } }
  #expect(maxR >= 110 && maxR <= 140 && maxG <= 4)   // красный на половине opacity, зелёного нет
}

@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func emojiKeepsItsOwnColors() throws {
  let renderer = try Renderer(context: MetalContext.make())
  let shaped = TextShaper.shape(TextProps("🟥", font: Font(size: 40)), maxWidth: .infinity)   // красный квадрат
  let px = try renderText(shaped, color: RGBA(r: 0, g: 1, b: 0), opacity: 1, at: .zero, scale: 1, size: (64, 64), renderer: renderer)
  var red = 0
  for y in 0..<64 { for x in 0..<64 where px[x, y].r > 150 && px[x, y].g < 100 { red += 1 } }
  #expect(red > 100)   // tint зелёным не перекрасил цветной глиф
}

private let heavy = Font(size: 40, weight: 900)
private let red = RGBA(r: 1, g: 0, b: 0, a: 1)

/// Палитра глифов (решение 4 плана 15): «IIII», средние «II» — спан красного цвета. Крайние глифы вне спана
/// остаются цветом окружения (белый, run.color), спан не красит их.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func spanColorTintsOnlyItsOwnGlyphs() throws {
  let renderer = try Renderer(context: MetalContext.make())
  let shaped = TextShaper.shape(TextProps("IIII", font: heavy,
                                          spans: ContiguousArray([TextSpan(range: 1..<3, attributes: TextAttributes(color: red))])),
                                maxWidth: .infinity)
  let origin = SIMD2<Float>(4, 4)
  let px = try renderText(shaped, color: .white, opacity: 1, at: origin,
                          scale: 1, size: (Int(shaped.size.x) + 8, Int(shaped.size.y) + 8), renderer: renderer)
  // Центр advance-бокса глифа i (а не доля общей ширины — «I» тонкая, доля могла бы попасть между штрихами).
  func inkAtGlyph(_ i: Int) -> (r: Int, g: Int) {
    let lo = shaped.glyphs[i].position.x
    let hi = i + 1 < shaped.glyphs.count ? shaped.glyphs[i + 1].position.x : shaped.size.x
    let cx = Int(origin.x + (lo + hi) / 2)
    var maxR = 0, maxG = 0
    for y in 0..<px.height { for x in (cx - 2)...(cx + 2) { maxR = max(maxR, Int(px[x, y].r)); maxG = max(maxG, Int(px[x, y].g)) } }
    return (maxR, maxG)
  }
  let left = inkAtGlyph(0)   // первая «I», вне спана
  let mid = inkAtGlyph(2)    // третья «I», внутри спана 1..<3
  #expect(left.r > 150 && left.g > 150)     // цвет окружения — белый: все каналы высокие
  #expect(mid.r > 150 && mid.g < 50)        // спан — красный: зелёного нет
}

/// Фон спана (решение 4 плана 15) — заливка позади глифов: под descent'ом «II» (без чернил глифа) видна заливка,
/// её цвет не смешан с белым тестом глифа.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func spanBackgroundPaintsBehindTheGlyphs() throws {
  let renderer = try Renderer(context: MetalContext.make())
  let shaped = TextShaper.shape(TextProps("II", font: heavy,
                                          spans: ContiguousArray([TextSpan(range: 0..<2, attributes: TextAttributes(background: red))])),
                                maxWidth: .infinity)
  let bg = try #require(shaped.decorations.first { $0.kind == .background })
  let origin = SIMD2<Float>(4, 4)
  let px = try renderText(shaped, color: .white, opacity: 1, at: origin,
                          scale: 1, size: (Int(shaped.size.x) + 8, Int(shaped.size.y) + 8), renderer: renderer)
  // Низ фона — под baseline «I», ниже её чернил (нет descender'а): чистая заливка спана без белого глифа сверху.
  let x = Int(origin.x + bg.rect.origin.x + bg.rect.size.x / 2)
  let y = Int(origin.y + bg.rect.maxY) - 2
  #expect(px[x, y].r > 200 && px[x, y].g < 30 && px[x, y].b < 30)
}

/// Подчёркивание (решение 4 плана 15) — полоса ПОД baseline, за пределами чернил «I» (нет descender'а).
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func underlineDrawsAStripeBelowBaseline() throws {
  let renderer = try Renderer(context: MetalContext.make())
  let shaped = TextShaper.shape(TextProps("II", font: heavy,
                                          spans: ContiguousArray([TextSpan(range: 0..<2, attributes: TextAttributes(underline: true))])),
                                maxWidth: .infinity)
  let u = try #require(shaped.decorations.first { $0.kind == .underline })
  let baselineY = shaped.glyphs[0].position.y
  #expect(u.rect.origin.y > baselineY)   // геометрия: полоса строго ниже baseline
  let origin = SIMD2<Float>(4, 4)
  let px = try renderText(shaped, color: .white, opacity: 1, at: origin,
                          scale: 1, size: (Int(shaped.size.x) + 8, Int(shaped.size.y) + 8), renderer: renderer)
  let y = Int(origin.y + u.rect.origin.y + u.rect.size.y / 2)
  let x0 = Int(origin.x + u.rect.origin.x) + 2, x1 = Int(origin.x + u.rect.maxX) - 2
  var lit = 0
  for x in x0..<x1 where px[x, y].r > 150 { lit += 1 }
  #expect(lit > (x1 - x0) / 2)   // сплошная полоса на всю ширину спана, не отдельные штрихи глифов
}
