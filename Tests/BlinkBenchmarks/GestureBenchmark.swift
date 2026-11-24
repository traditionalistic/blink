import XCTest
@testable import Blink

@UIActor private final class TapCounter { var count = 0 }

final class GestureBenchmark: XCTestCase {
  func testTapBurstThroughSceneFIFO() async throws {
    let scene = Scene(viewport: SIMD2(100, 100))
    let counter = await Task { @UIActor in
      let counter = TapCounter()
      scene.setContent(Rectangle(fill: .white).onTapGesture { counter.count += 1 })
      scene.commit()
      return counter
    }.value
    let point = SIMD2<Float>(50, 50)
    let target = try XCTUnwrap(scene.source.hitTest(point, mask: .tap))
    let tap = GestureEvent(kind: .tap, target: target, location: point)
    let clock = ContinuousClock()
    var samples: [Double] = []
    for run in 0..<20 {
      let start = await Task { @UIActor in
        let start = clock.now
        for _ in 0..<256 { scene.dispatch(tap) }
        return start
      }.value
      let (finish, delivered) = await Task { @UIActor in (clock.now, counter.count) }.value
      XCTAssertEqual(delivered, 256 * (run + 1))
      if run >= 3 {
        let duration = start.duration(to: finish).components
        samples.append(Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15)
      }
    }
    print("gesture FIFO 256 taps: batch median \(samples.sorted()[samples.count / 2]) ms")
  }
}
