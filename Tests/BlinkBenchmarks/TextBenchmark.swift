import XCTest
import Foundation
import Metal
@testable import Blink

/// Спек §12: 2k text-лейблов с re-layout каждый кадр. 70 рядов × 29 лейблов = 2030 нод .text; spacing рядов
/// плывёт по синусу → каждый кадр relayout рядов и новый snapshot (глифы переезжают). Лейблы — без flexGrow:
/// в HStack они получают неограниченную ширину, и кэш шейпинга отдаёт результат без переносов.
struct LabelGrid: View {
  var phase: Float
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<70) { r in
        HStack(spacing: 2 + 2 * sin(phase * 2 + Float(r) * 0.3)) {
          ForEach(0..<29) { c in Text("\(r * 29 + c)") }
        }.frame(height: 10.6)
      }
    }.font(Font(size: 8))
  }
}

private func median(_ runs: Int, _ body: () -> Void) -> Double {
  var t: [Double] = []
  for _ in 0..<runs {
    let t0 = ContinuousClock.now
    body()
    let d = (ContinuousClock.now - t0).components
    t.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
  }
  return t.sorted()[runs / 2]
}

final class TextBenchmark: XCTestCase {
  /// UIActor-стадии: setContent (build) + layout + snapshot при плывущем spacing. Первый setContent шейпит
  /// 2030 строк (холодный кэш) — печатается отдельно.
  func testLabels2kUIActorStages() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      var phase: Float = 0
      let cold = median(1) { scene.setContent(LabelGrid(phase: phase)); scene.commit() }
      XCTAssertEqual(scene.tree.count, 1 + 1 + 70 * 2 + 2030)   // root, vstack, frame+hstack на ряд, тексты
      XCTAssertEqual(scene.tree.textCache.misses, 2030)
      for _ in 0..<3 { phase += 0.1; scene.setContent(LabelGrid(phase: phase)); scene.commit() }
      let allocs = MallocCounter.mallocs { phase += 0.1; scene.setContent(LabelGrid(phase: phase)); scene.commit() }
      let build = median(30) { phase += 0.1; scene.setContent(LabelGrid(phase: phase)) }
      let total = median(30) { phase += 0.1; scene.setContent(LabelGrid(phase: phase)); scene.commit() }
      let s = scene.stats
      print("text 2k: cold shaping+commit \(cold * 1000) ms, setContent+commit \(total * 1000) ms, build \(build * 1000) ms, layout avg \(s.average(.layout) * 1000) ms, snapshot avg \(s.average(.snapshot) * 1000) ms, allocs \(allocs) per frame, cache misses \(scene.tree.textCache.misses)")
      XCTAssertEqual(scene.tree.textCache.misses, 2030, "тёплые кадры не должны шейпить")
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(total, 0.004, "text 2k: UIActor > 4 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Render-сторона: nextFrame (DisplayList с глифами из атласа + батчи) и encode. Первый кадр растеризует все
  /// уникальные глифы (холодный атлас) — печатается; тёплый кадр — 0 malloc в Release.
  func testLabels2kRenderSide() throws {
    let ctx = try MetalContext.make()
    let renderer = try Renderer(context: ctx)
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      var phase: Float = 0
      var frame = FrameBatches()
      let fc = FrameContext(targetTime: 0, scale: 3, glyphs: renderer.glyphs, images: renderer.images)
      scene.setContent(LabelGrid(phase: phase)); scene.commit()
      let cold = median(1) { _ = scene.source.nextFrame(into: &frame, context: fc) }
      let quads = frame.quads.count
      // Полный оборот синуса spacing, а не 3 кадра: шаг phase 0.1 даёт шаг phase*2 = 0.2, 2π набегает за ≥32 кадра.
      // Только так каждый лейбл, что вообще может войти во viewport при каком-то spacing, получит свой первый
      // place() (аллокация ShapedText.placed) и DisplayList/FrameBatches дорастут до high-water capacity —
      // иначе "тёплый" кадр ниже застаёт первое появление кого-то из лейблов и malloc-гейт видит не разогрев.
      for _ in 0..<40 { phase += 0.1; scene.setContent(LabelGrid(phase: phase)); scene.commit(); _ = scene.source.nextFrame(into: &frame, context: fc) }
      phase += 0.1; scene.setContent(LabelGrid(phase: phase)); scene.commit()
      let allocs = MallocCounter.mallocs { _ = scene.source.nextFrame(into: &frame, context: fc) }
      var warm: [Double] = []
      for _ in 0..<30 {
        phase += 0.1; scene.setContent(LabelGrid(phase: phase)); scene.commit()
        warm.append(median(1) { _ = scene.source.nextFrame(into: &frame, context: fc) })
      }
      let warmMedian = warm.sorted()[15]
      // encode в offscreen-таргет 393×852 @3x (как EncodeBenchmark)
      let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: 1179, height: 2556, mipmapped: false)
      desc.usage = .renderTarget
      desc.storageMode = .private
      let target = ctx.device.makeTexture(descriptor: desc)!
      let uniforms = Uniforms(viewport: SIMD2(393, 852), scale: 3)
      // waitUntilCompleted недоступен из async-контекста (Task { @UIActor in ... } — асинхронное замыкание);
      // вложенная синхронная функция даёт синхронный контекст для блокирующего ожидания GPU, как в EncodeBenchmark.
      func commitAndWait(_ cb: MTLCommandBuffer) { cb.commit(); cb.waitUntilCompleted() }
      var encode: [Double] = []
      for _ in 0..<10 {
        let cb = ctx.queue.makeCommandBuffer()!
        encode.append(median(1) { renderer.encode(frame, uniforms: uniforms, into: cb, target: target, clear: .black) })
        commitAndWait(cb)
      }
      let encodeMedian = encode.sorted()[5]
      print("text 2k render: glyph quads \(quads), cold atlas nextFrame \(cold * 1000) ms, warm nextFrame \(warmMedian * 1000) ms, allocs \(allocs) per warm frame, encode cpu \(encodeMedian * 1000) ms")
      XCTAssertGreaterThan(quads, 4500)                          // калибровано: 4990 на macOS/simulator при phase 0
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "тёплый кадр render-стороны аллоцирует")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(warmMedian + encodeMedian, 0.003, "text 2k: render thread > 3 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }
}
