import XCTest
import Foundation
import Metal
@testable import Blink

/// Спек §10, план 15 (Task 5): 2000 строк со спанами (жирный, ссылка, цвет, фон) в `VStack` внутри `ScrollView` —
/// по образцу `TextBenchmark.swift` (`text 2k`). Холодный commit шейпит все 2000 строк (спаны, палитра, оформление,
/// ссылки — цели жестов регистрируются один раз на build). Тёплые кадры (решение I2 финальной волны плана 15) реально
/// пересобирают snapshot и DisplayList: spacing стека плывёт по синусу (как в `text 2k`) — строки переезжают, props
/// текста те же (шейпинга нет); `.onLinkTap` над лентой — hit-op'ы ссылок строятся на каждом кадре. Asserts: commit
/// опубликовал snapshot, nextFrame собрал DisplayList, оба — 0 malloc в Release.
private struct RichRow: View, Equatable {
  let i: Int
  static let important = RGBA(r: 0.82, g: 0.18, b: 0.18, a: 1)
  static let mark = RGBA(r: 1, g: 0.92, b: 0.4, a: 1)
  var body: some View {
    (Text("Сообщение \(i): ").bold()
      + Text("важное ").foregroundColor(Self.important)
      + Text("подробности").link("https://example.com/\(i % 11)")
      + Text(" — совпадение").highlight(Self.mark))
      .frame(height: 20)
  }
}

private struct RichTextList: View {
  var phase: Float
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 4 + 2 * sin(phase)) {
        ForEach(0..<2000) { i in RichRow(i: i) }
      }
    }.onLinkTap { _ in }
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

final class RichTextBenchmark: XCTestCase {
  /// UIActor-сторона: setContent (build) отдельно, мерится commit — layout + snapshot. Холодный commit шейпит 2000
  /// строк (кэш шейпинга — misses); тёплый — новый spacing: layout и snapshot (палитра, оформление, hit-op'ы ссылок) без
  /// шейпинга и без malloc. Разогрев — полный оборот синуса (шаг 0.2, 2π за 32 кадра): ёмкости дорастают до пика.
  func testRichText2kUIActorStages() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      var phase: Float = 0
      scene.setContent(RichTextList(phase: phase))
      let cold = median(1) { scene.commit() }
      XCTAssertEqual(scene.tree.textCache.misses, 2000, "2000 строк — все разные, каждая шейпится раз")
      for _ in 0..<40 { phase += 0.2; scene.setContent(RichTextList(phase: phase)); scene.commit() }
      phase += 0.2; scene.setContent(RichTextList(phase: phase))
      var published = false
      let allocs = MallocCounter.mallocs { published = scene.commit() }
      let links = scene.source.snapshot.ops.filter { $0.kind == .hit }.count
      var warm: [Double] = []
      for _ in 0..<31 {
        phase += 0.2; scene.setContent(RichTextList(phase: phase))
        warm.append(median(1) { scene.commit() })
      }
      let warmMedian = warm.sorted()[15]
      print("text rich 2k: cold shaping+commit \(cold * 1000) ms, warm commit (layout+snapshot) \(warmMedian * 1000) ms, warm commit allocs \(allocs), link hit-ops \(links), cache misses \(scene.tree.textCache.misses)")
      XCTAssertTrue(published, "тёплый commit должен собрать и опубликовать snapshot")
      XCTAssertGreaterThan(links, 0, "hit-op'ы ссылок должны строиться")
      XCTAssertEqual(scene.tree.textCache.misses, 2000, "тёплый commit не должен шейпить")
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "тёплый commit (layout + snapshot текста со спанами) аллоцирует")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Render-сторона: nextFrame (DisplayList с глифами из атласа, палитрой и оформлением + батчи) на каждом кадре нового
  /// snapshot'а, и encode. Холодный кадр растеризует видимые глифы (атлас) — печатается; тёплый — nextFrame вернул true
  /// (DisplayList собран) и 0 malloc в Release (по образцу `text 2k`).
  func testRichText2kRenderSide() throws {
    let ctx = try MetalContext.make()
    let renderer = try Renderer(context: ctx)
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      var phase: Float = 0
      var frame = FrameBatches()
      let fc = FrameContext(targetTime: 0, scale: 3, glyphs: renderer.glyphs, images: renderer.images)
      scene.setContent(RichTextList(phase: phase)); scene.commit()
      let cold = median(1) { _ = scene.source.nextFrame(into: &frame, context: fc) }
      let quads = frame.quads.count
      for _ in 0..<40 {
        phase += 0.2; scene.setContent(RichTextList(phase: phase)); scene.commit()
        _ = scene.source.nextFrame(into: &frame, context: fc)
      }
      phase += 0.2; scene.setContent(RichTextList(phase: phase)); scene.commit()
      var built = false
      let allocs = MallocCounter.mallocs { built = scene.source.nextFrame(into: &frame, context: fc) }
      let rects = frame.rects.count
      var warm: [Double] = []
      for _ in 0..<31 {
        phase += 0.2; scene.setContent(RichTextList(phase: phase)); scene.commit()
        warm.append(median(1) { _ = scene.source.nextFrame(into: &frame, context: fc) })
      }
      let warmMedian = warm.sorted()[15]
      // encode в offscreen-таргет 393×852 @3x (как EncodeBenchmark/TextBenchmark)
      let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: 1179, height: 2556, mipmapped: false)
      desc.usage = .renderTarget
      desc.storageMode = .private
      let target = ctx.device.makeTexture(descriptor: desc)!
      let uniforms = Uniforms(viewport: SIMD2(393, 852), scale: 3)
      func commitAndWait(_ cb: MTLCommandBuffer) { cb.commit(); cb.waitUntilCompleted() }
      var encode: [Double] = []
      for _ in 0..<10 {
        let cb = ctx.queue.makeCommandBuffer()!
        encode.append(median(1) { renderer.encode(frame, uniforms: uniforms, into: cb, target: target, clear: .black) })
        commitAndWait(cb)
      }
      let encodeMedian = encode.sorted()[5]
      print("text rich 2k render: glyph quads \(quads), decoration rects \(rects), cold atlas nextFrame \(cold * 1000) ms, warm nextFrame \(warmMedian * 1000) ms, allocs \(allocs) per warm frame, encode cpu \(encodeMedian * 1000) ms")
      XCTAssertTrue(built, "тёплый nextFrame должен собрать DisplayList (новое поколение snapshot'а)")
      XCTAssertGreaterThan(quads, 0, "видимые строки должны дать хотя бы глиф-кваду")
      XCTAssertGreaterThan(rects, 0, "подсветка спанов должна дать прямоугольники оформления")
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "тёплый кадр render-стороны аллоцирует")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(warmMedian + encodeMedian, 0.003, "text rich 2k: render thread > 3 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }
}
