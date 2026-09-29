import XCTest
@testable import Blink

/// Часы сцены, которые двигает бенчмарк, и пришёл ли completion транзакции.
@UIActor private final class TransitionClock { var now = 0.0; var completed = false }

/// Полоса 4 pt с переходом opacity.
private struct FadeRow: View, Equatable {
  let i: Int
  var body: some View { Rectangle(fill: .white).frame(height: 4).transition(.opacity) }
}

private struct FadeList: View {
  var items: [Int]
  var body: some View { VStack(spacing: 0) { ForEach(items, id: \.self) { FadeRow(i: $0) } } }
}

final class TransitionBenchmark: XCTestCase {
  /// Подпроект 9: из 400 полос уходят 200 чётных (призраки гаснут), 200 нечётных съезжают на их места (FLIP). Кадр
  /// UIActor = tick призраков и смещений + snapshot — 0 malloc в Release. Пружина за 300 кадров не оседает. Транзакция —
  /// с completion (задача 8 плана 21): кадр ещё и сверяет записи её группы, completion до конца замера не приходит.
  func testTransitions200() async {
    let (median, allocs, ghosts, slides, published, completed) = await Task { @UIActor () -> (Double, Int, Int, Int, Bool, Bool) in
      let clock = TransitionClock()
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.clock = { clock.now }
      scene.setContent(FadeList(items: Array(0..<400)))
      scene.commit()
      let odd = (0..<400).filter { $0 % 2 == 1 }
      withAnimation(.spring(response: 4, dampingFraction: 0.3)) { scene.setContent(FadeList(items: odd)) } completion: {
        clock.completed = true
      }
      scene.commit()
      let ghosts = scene.tree.nodes.reduce(0) { $0 + ($1.flags.contains(.ghost) ? 1 : 0) }
      let slides = scene.tree.animations.entries.reduce(0) { $0 + ($1.property == .offset ? 1 : 0) }
      for _ in 0..<60 { clock.now += 1.0 / 120; scene.commit() }                        // прогрев
      var frames: [Double] = []
      frames.reserveCapacity(240)
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        frames.append(ContinuousClock().measure { scene.commit() } / .seconds(1))
      }
      clock.now += 1.0 / 120
      var published = false
      let allocs = MallocCounter.mallocs { published = scene.commit() }
      frames.sort()
      return (frames[frames.count / 2], allocs, ghosts, slides, published, clock.completed)
    }.value
    print("transitions 200: \(ghosts) ghosts + \(slides) slides, frame median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(ghosts, 200)
    XCTAssertEqual(slides, 200)
    XCTAssertTrue(published, "кадр перехода не опубликовал snapshot")
    XCTAssertFalse(completed, "completion пришёл раньше response пружины")
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "кадр перехода аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "transitions 200: UIActor > 4 ms")
    #endif
  }
}
