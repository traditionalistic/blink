import Foundation   // sin/cos: Blink и Synchronization их не реэкспортируют
import Blink
import Synchronization

/// 20k прямоугольников, каждый кадр смещаются по синусу. Собирается на render thread.
/// @unchecked Sendable: `list` трогает только render thread (внутри nextFrame), viewport под Mutex.
final class StressScene: FrameSource, @unchecked Sendable {
  private let count: Int
  private let viewportLock = Mutex(SIMD2<Float>(393, 852))
  private var list = DisplayList()   // только render thread
  var clearColor: RGBA { RGBA(r: 0.08, g: 0.08, b: 0.1) }

  var viewport: SIMD2<Float> {
    get { viewportLock.withLock { $0 } }
    set { viewportLock.withLock { $0 = newValue } }
  }

  init(count: Int) { self.count = count }

  func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool {
    let vp = viewport
    let t = Float(context.targetTime)
    list.reset()
    let cols = 100
    for i in 0..<count {
      let col = Float(i % cols), row = Float(i / cols)
      let x = col * (vp.x / Float(cols)) + sin(t * 2 + row * 0.1) * 6
      let y = row * 5 + cos(t * 1.5 + col * 0.1) * 6 - 100
      let rounded = i % 4 == 0
      list.addRect(RectInstance(origin: SIMD2(x, y), size: SIMD2(6, 4),
                                radii: rounded ? SIMD4(repeating: 2) : .zero,
                                color0: SIMD4(0.3 + col / 200, 0.5, 0.2 + row / 400, rounded ? 0.7 : 1)))
    }
    BatchBuilder.build(list, into: &frame)
    return true
  }
}
