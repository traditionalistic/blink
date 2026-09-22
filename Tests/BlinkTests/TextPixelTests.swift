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
  renderer.glyphs.prepare(scale: scale)   // как SnapshotSource: атлас готовит вызывающий build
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
