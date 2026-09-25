import XCTest
@testable import Blink

/// 200 карточек 90×60 со скруглением 12: заголовок во всю ширину (касается углов) и 9 строк с отступом 14 (внутри
/// вертикальной полосы «креста» 13…77 — вдали от углов).
private struct ClipGrid: View {
  var body: some View {
    VStack(spacing: 4) {
      ForEach(0..<50) { r in
        HStack(spacing: 4) {
          ForEach(0..<4) { c in
            VStack(spacing: 0) {
              Rectangle(fill: RGBA(r: 0.3, g: 0.4, b: Float(c) / 4)).frame(height: 15)
              ForEach(0..<9) { _ in
                Rectangle(fill: RGBA(r: Float(r % 2), g: 0.8, b: 0.5)).frame(height: 5).padding(Insets(leading: 14, trailing: 14))
              }
            }
            .frame(width: 90, height: 60)
            .cornerRadius(12)
          }
        }
      }
    }
  }
}

final class ClipBenchmark: XCTestCase {
  /// Подпроект 11: display list + batches кадра со 200 формами clip'а — 0 malloc; «крест» держит строки непрозрачными.
  func testClip2k() async {
    let (median, allocs, shapes, opaque, total) = await Task { @UIActor () -> (Double, Int, Int, Int, Int) in
      let scene = Scene(viewport: SIMD2(393, 3200))
      scene.setContent(ClipGrid())
      scene.commit()
      let snap = scene.source.snapshot
      var list = DisplayList(), frame = FrameBatches()
      DisplayListBuilder.build(snap, into: &list); BatchBuilder.build(list, into: &frame)   // прогрев capacity
      var xs: [Double] = []
      xs.reserveCapacity(31)
      var k = 0
      while k < 31 {
        let t0 = ContinuousClock.now
        DisplayListBuilder.build(snap, into: &list); BatchBuilder.build(list, into: &frame)
        let d = (ContinuousClock.now - t0).components
        xs.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
        k += 1
      }
      let allocs = MallocCounter.mallocs { DisplayListBuilder.build(snap, into: &list); BatchBuilder.build(list, into: &frame) }
      xs.sort()
      return (xs[15], allocs, list.shapes.count - 1, frame.opaque.reduce(0) { $0 + Int($1.count) }, list.rects.count)
    }.value
    print("clip 2k: \(shapes) shapes, \(opaque) of \(total) rects opaque, display list + batches median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(shapes, 200)
    XCTAssertEqual(total, 2000)
    XCTAssertEqual(opaque, 1800)                // 9 строк карточки вдали от углов
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "display list кадра с формами аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.001, "clip 2k: display list + batches > 1 ms")
    #endif
  }
}
