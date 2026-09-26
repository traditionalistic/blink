#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@MainActor
@Test func hostViewConfiguresMetalLayer() throws {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
  #expect(view.metalLayer.pixelFormat == Renderer.colorFormat)
  #expect(view.metalLayer.maximumDrawableCount == 3)
  #expect(view.metalLayer.presentsWithTransaction == false)
  #expect(view.metalLayer.framebufferOnly == false)   // подложка читает кадр (решение 3 плана 12)
  view.metalLayer.contentsScale = 3
  view.layoutSubviews()
  #expect(view.metalLayer.drawableSize == CGSize(width: 300, height: 150))
}

final class StaticSource: FrameSource {
  var clearColor: RGBA { .black }
  func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool {
    var list = DisplayList()
    list.addRect(RectInstance(origin: .zero, size: SIMD2(10, 10), color0: SIMD4(1, 0, 0, 1)))
    BatchBuilder.build(list, into: &frame)
    return true
  }
}

@MainActor
@Test func frameLoopStartsAndStops() throws {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
  let loop = try view.attach(StaticSource())
  loop.stop()
  #expect(loop.thread.isCancelled)
  // Ограниченное ожидание закрывает окно между done.signal() и флагом isFinished у Foundation.
  // Потерянный stop проваливает этот тест за 2 с, а не подвешивает его.
  let deadline = ContinuousClock.now + .seconds(2)
  while !loop.thread.isFinished && ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.001) }
  #expect(loop.thread.isFinished)
  #expect(loop.stats.fps >= 0)
}

/// Scale едет к render thread только через main thread: FrameLoop берёт стартовое значение у слоя,
/// дальше его пишет BlinkHostView там же, где ставит layer.contentsScale.
@MainActor
@Test func hostViewPushesContentsScaleToFrameLoop() throws {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
  view.metalLayer.contentsScale = 2
  let loop = try view.attach(StaticSource())
  defer { loop.stop() }
  #expect(loop.contentsScale == 2)
  view.metalLayer.contentsScale = 3
  view.layoutSubviews()
  #expect(loop.contentsScale == 3)
}
#endif
