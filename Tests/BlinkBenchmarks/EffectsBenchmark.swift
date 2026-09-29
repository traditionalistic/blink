import XCTest
import Metal
@testable import Blink

/// Сетка 2000 плашек — «лента» под эффектами.
private struct Strips: View {
  var body: some View {
    VStack(spacing: 2) {
      ForEach(0..<100) { r in
        HStack(spacing: 2) {
          ForEach(0..<20) { c in
            Rectangle(fill: RGBA(r: Float(c) / 20, g: 0.5, b: Float(r % 5) / 5)).frame(width: 17, height: 6)
          }
        }
      }
    }
  }
}

/// Чат-подобный кадр (подпроект 12): сетка 2000 плашек, над ней 20 карточек в группах с opacity, размытая плашка и два
/// бара с материалом — 24 слоя (кадр, 20 групп, размытие, 2 подложки).
private struct EffectsGrid: View {
  var body: some View {
    ZStack(alignment: .topLeading) {
      Strips()
      VStack(alignment: .leading, spacing: 8) {
        ForEach(0..<20) { _ in
          ZStack {
            Rectangle(fill: .white, radius: 8)
            Rectangle(fill: RGBA(r: 1, g: 0.3, b: 0.2)).frame(width: 20, height: 20)
          }
          .frame(width: 120, height: 24)
          .compositingGroup()
          .opacity(0.6)
        }
        Rectangle(fill: RGBA(r: 0.2, g: 0.6, b: 0.9)).frame(width: 200, height: 40).blur(radius: 6)
      }
      .padding(Insets(top: 110, leading: 20))
      VStack(spacing: 0) {
        Rectangle(fill: .clear).frame(height: 100).background(.bar)
        Rectangle(fill: .clear).flexGrow(1)
        Rectangle(fill: .clear).frame(height: 90).background(.bar)
      }
    }
  }
}

/// План 20: над сеткой 2000 плашек 20 стеклянных капсул 36×36 (как кнопки композера чата) столбцом в экран — 21 слой
/// (кадр и 20 подложек-стёкол).
private struct GlassGrid: View {
  var body: some View {
    ZStack(alignment: .topLeading) {
      Strips()
      VStack(spacing: 4) {
        ForEach(0..<20) { _ in Rectangle(fill: .clear).frame(width: 36, height: 36).glassEffect() }
      }
      .padding(Insets(top: 20, leading: 300))
    }
  }
}

/// План 20: над сеткой 2000 плашек одна строка-пузырь посреди «Таноса» (`dissolve(progress: 0.5)`) — 2 слоя (кадр и
/// слой эффекта).
private struct DissolveGrid: View {
  var body: some View {
    ZStack(alignment: .topLeading) {
      Strips()
      Rectangle(fill: RGBA(r: 0.23, g: 0.48, b: 0.96), radius: 18).frame(width: 280, height: 60)
        .layerEffect(.dissolve(progress: 0.5))
        .padding(Insets(top: 400, leading: 20))
    }
  }
}

final class EffectsBenchmark: XCTestCase {
  @UIActor private static func snapshot<V: View>(_ content: V) -> FrameSnapshot {
    let scene = Scene(viewport: SIMD2(393, 852))
    scene.setContent(content)
    scene.commit()
    return scene.source.snapshot
  }

  /// Подпроект 12: display list + batches кадра с 24 слоями — 0 malloc.
  func testEffects2k() async {
    let (median, allocs, layers, steps) = await Task { @UIActor in EffectsBenchmark.frame(EffectsBenchmark.snapshot(EffectsGrid())) }.value
    print("effects 2k: \(layers) layers, \(steps) steps, display list + batches median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(layers, 24)
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "display list кадра со слоями аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.001, "effects 2k: display list + batches > 1 ms")
    #endif
  }

  /// План 20: display list + batches кадра с 20 стёклами над лентой — 0 malloc.
  func testGlass20() async {
    let (median, allocs, layers, steps) = await Task { @UIActor in EffectsBenchmark.frame(EffectsBenchmark.snapshot(GlassGrid())) }.value
    print("glass 20: \(layers) layers, \(steps) steps, display list + batches median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(layers, 21)
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "display list кадра со стёклами аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.001, "glass 20: display list + batches > 1 ms")
    #endif
  }

  /// План 20: display list + batches кадра со строкой посреди растворения — 0 malloc.
  func testDissolveRow() async {
    let (median, allocs, layers, steps) = await Task { @UIActor in EffectsBenchmark.frame(EffectsBenchmark.snapshot(DissolveGrid())) }.value
    print("dissolve row: \(layers) layers, \(steps) steps, display list + batches median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(layers, 2)
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "display list кадра с эффектом слоя аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.001, "dissolve row: display list + batches > 1 ms")
    #endif
  }

  /// Медиана 31 прохода display list + batches кадра snap, malloc одного прохода после прогрева, слои и шаги.
  @UIActor private static func frame(_ snap: FrameSnapshot) -> (Double, Int, Int, Int) {
    var list = DisplayList(), frame = FrameBatches()
    DisplayListBuilder.build(snap, scale: 3, into: &list); BatchBuilder.build(list, into: &frame)   // прогрев capacity
    var xs: [Double] = []
    xs.reserveCapacity(31)
    var k = 0
    while k < 31 {
      let t0 = ContinuousClock.now
      DisplayListBuilder.build(snap, scale: 3, into: &list); BatchBuilder.build(list, into: &frame)
      let d = (ContinuousClock.now - t0).components
      xs.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
      k += 1
    }
    let allocs = MallocCounter.mallocs {
      DisplayListBuilder.build(snap, scale: 3, into: &list); BatchBuilder.build(list, into: &frame)
    }
    xs.sort()
    return (xs[15], allocs, list.layers.count, frame.steps.count)
  }

  /// Подпроект 12: encode того же кадра на 1179×2556 (scale 3) — CPU и GPU.
  func testEffectsEncode() async throws {
    let snap = await Task { @UIActor in EffectsBenchmark.snapshot(EffectsGrid()) }.value
    let ctx = try MetalContext.make()
    let renderer = try Renderer(context: ctx)
    var list = DisplayList(), frame = FrameBatches()
    DisplayListBuilder.build(snap, scale: 3, into: &list)
    BatchBuilder.build(list, into: &frame)
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: 1179, height: 2556, mipmapped: false)
    desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .private
    let target = ctx.device.makeTexture(descriptor: desc)!
    let uniforms = Uniforms(viewport: SIMD2(393, 852), scale: 3)
    var cpu: [Double] = [], gpu: [Double] = []
    // waitUntilCompleted недоступен из async-контекста (testEffectsEncode — async throws); вложенная синхронная
    // функция даёт синхронный контекст для блокирующего ожидания GPU, как в TextBenchmark.
    func wait(_ cb: MTLCommandBuffer) { cb.waitUntilCompleted() }
    for _ in 0..<30 {
      let cb = ctx.queue.makeCommandBuffer()!
      let t0 = ContinuousClock.now
      renderer.encode(frame, uniforms: uniforms, into: cb, target: target, clear: .black)
      cb.commit()
      let d = (ContinuousClock.now - t0).components
      cpu.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
      wait(cb)
      gpu.append(cb.gpuEndTime - cb.gpuStartTime)
    }
    let cpuMed = cpu.sorted()[15], gpuMed = gpu.sorted()[15]
    print("effects encode: cpu \(cpuMed * 1000) ms, gpu \(gpuMed * 1000) ms, pool \(renderer.pool.count) textures")
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(cpuMed, 0.003, "effects encode CPU > 3 ms")
    XCTAssertLessThan(gpuMed, 0.006, "effects GPU > 6 ms")
    #endif
  }
}
