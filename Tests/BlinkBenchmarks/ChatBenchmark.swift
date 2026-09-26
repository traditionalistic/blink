import XCTest
@testable import Blink

private struct Line: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 50) }
}

private struct Chat: View {
  var ids: [Int]
  var body: some View { List(ids, id: \.self, estimatedRowHeight: 40) { Line(id: $0) }.defaultScrollAnchor(.bottom) }
}

final class ChatBenchmark: XCTestCase {
  /// Подпроект 13: лента на 1000+ сообщений, прижатая к низу — commit дописки одного и подгрузки 40 сверху.
  func testChatAppendAndPrepend() async {
    let (append, prepend) = await Task { @UIActor () -> (Double, Double) in
      func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
      let s = Scene(viewport: SIMD2(393, 852))
      var ids = Array(0..<1000)
      s.setContent(Chat(ids: ids))
      for _ in 0..<6 { s.commit() }
      var a: [Double] = [], p: [Double] = []
      var next = 1000, first = 0
      for _ in 0..<21 {
        ids.append(next); next += 1
        let t0 = ContinuousClock.now
        s.setContent(Chat(ids: ids)); s.commit()
        a.append(seconds(ContinuousClock.now - t0))
        first -= 40
        ids.insert(contentsOf: first..<first + 40, at: 0)
        let t1 = ContinuousClock.now
        s.setContent(Chat(ids: ids)); s.commit()
        p.append(seconds(ContinuousClock.now - t1))
      }
      return (a.sorted()[10], p.sorted()[10])
    }.value
    print("chat 1k: append commit median \(append * 1000) ms, prepend 40 median \(prepend * 1000) ms")
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(append, 0.004, "chat 1k: append commit > 4 ms")
    XCTAssertLessThan(prepend, 0.004, "chat 1k: prepend commit > 4 ms")
    #endif
  }
}
