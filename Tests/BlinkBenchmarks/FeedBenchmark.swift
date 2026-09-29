import XCTest
import Foundation
import Metal
@testable import Blink

/// Пост ленты (задача 11 плана 21) — близкий двойник `PostRow` демо (тесты не видят исходники Demo): шапка 56 pt с
/// именем и бейджем через `.layoutPriority`, медиа по соотношению (`.aspectRatio`) с наблюдателем видимости, ряд
/// действий, «нравится N», описание в две строки со ссылкой и наблюдателем усечения, метаданные. Картинок нет (без
/// декода): аватар, медиа и иконки — фигуры.
private struct FeedBenchPost: View, Equatable {
  let i: Int
  static let ratios: [Float] = [16.0 / 9, 4.0 / 5, 1, 1.91, 3.0 / 4]
  static let accent = RGBA(r: 0.45, g: 0.62, b: 1)

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Rectangle(fill: RGBA(r: 0.2, g: 0.2, b: 0.24))
        .aspectRatio(FeedBenchPost.ratios[i % FeedBenchPost.ratios.count])
        .onScrollVisibilityChange { _ in }
      VStack(alignment: .leading, spacing: 0) {
        actions
        (Text("author.\(i % 12)").bold() + Text(" Утро на Патриарших: туман, кофе и первые лучи над прудом. Гуляли с ")
          + Text("@mark_design").foregroundColor(FeedBenchPost.accent).link("feed://user/mark_design")
          + Text(" до самого обеда, говорили про новый проект ")
          + Text("#утро #blink").foregroundColor(FeedBenchPost.accent))
          .lineLimit(2)
          .onTruncationChange { _ in }
          .padding(Insets(top: 6, leading: 12, bottom: 0, trailing: 12))
        VStack(alignment: .leading, spacing: 4) {
          Text("Посмотреть комментарии (\(i * 13))")
          Text("\(i + 1) ч назад")
        }
        .padding(Insets(top: 6, leading: 12, bottom: 0, trailing: 12))
      }
    }
    .padding(Insets(bottom: 14))
  }

  private var header: some View {
    HStack(spacing: 10) {
      Circle().fill(.white).frame(width: 34, height: 34)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 6) {
          Text("author.\(i % 12)").fontWeight(600).lineLimit(1).layoutPriority(1)
          Text("автор").lineLimit(1)
            .padding(Insets(top: 1, leading: 6, bottom: 1, trailing: 6))
            .background(RGBA(r: 0.45, g: 0.62, b: 1, a: 0.14), cornerRadius: 6)
        }
        Text("Москва, улица \(i)").lineLimit(1)
      }
      .flexGrow(1)
      Circle().fill(.white).frame(width: 4, height: 4).frame(width: 44, height: 44)
    }
    .padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 2))
    .frame(height: 56)
  }

  private var actions: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 0) {
        icon
        icon
        icon
        Spacer()
        icon
      }
      Text("нравится \(i * 37)").fontWeight(600).padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 12))
    }
  }

  private var icon: some View {
    RoundedRectangle(cornerRadius: 5).stroke(.white, lineWidth: 2)
      .frame(width: 22, height: 22)
      .frame(width: 44, height: 44)
  }
}

private struct FeedBench: View {
  var body: some View {
    List(0..<60, estimatedRowHeight: 560) { FeedBenchPost(i: $0) }
      .font(.custom("Avenir Next", size: 15, relativeTo: .body))
  }
}

/// Свободная функция: XCTestCase не Sendable, в Task { @UIActor } его не захватить.
private func seconds(_ body: () -> Void) -> Double {
  let t0 = ContinuousClock.now
  body()
  let d = (ContinuousClock.now - t0).components
  return Double(d.seconds) + Double(d.attoseconds) / 1e18
}

@UIActor private func feedScene() -> (Scene, id: UInt32, cold: Double) {
  let scene = Scene(viewport: SIMD2(402, 874))
  let cold = seconds { scene.setContent(FeedBench()); scene.commit() }
  let id = scene.tree.scrolls.first { $0.node != RenderTree.none }!.id
  return (scene, id, cold)
}

final class FeedBenchmark: XCTestCase {
  /// UIActor: сборка + commit ленты из 60 постов; кадр прокрутки — новое смещение → commit (сдвиг окна, новые посты,
  /// layout, наблюдатели видимости и усечения, snapshot), 30 pt за кадр. Тихий commit — 0 malloc.
  func testFeed60PostsScrollUIActor() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let (scene, id, cold) = feedScene()
      var y = 0.0
      for _ in 0..<30 { y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit() }   // прогрев
      var frames: [Double] = [], allocs: [Int] = []
      for k in 0..<240 {
        y += 30
        scene.scrollOffsets.set(id, SIMD2(0, y))
        if k % 8 == 0 {
          allocs.append(MallocCounter.mallocs { scene.commit() })
        } else {
          frames.append(seconds { scene.commit() })
        }
      }
      scene.commit()
      let quiet = MallocCounter.mallocs { _ = scene.commit() }
      frames.sort(); allocs.sort()
      let median = frames[frames.count / 2], worst = frames[frames.count - 1]
      let l = scene.tree.list(scene.tree.nodes[Int(scene.tree.scrollNode(id: id)!)].firstChild)
      print("feed 60 posts: build+commit \(cold * 1000) ms, scroll frame median \(median * 1000) ms, max \(worst * 1000) ms, allocs median \(allocs[allocs.count / 2]) per frame, quiet commit allocs \(quiet), window \(l.built) posts from \(l.first), nodes \(scene.tree.count)")
      XCTAssertEqual(quiet, 0, "тихий commit ленты аллоцирует")
      XCTAssertGreaterThan(l.first, 5, "окно не сдвинулось — кадры мерили вхолостую")   // 8100 pt — за десятым постом
      XCTAssertLessThan(scene.tree.count, 2000, "окно List не ограничено")
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(median, 0.001, "feed 60 posts: UIActor > 1 ms на кадр прокрутки")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Render thread: кадр после commit'а (display list и батчи нового snapshot'а) и кадр «только смещение» (тот же
  /// snapshot, новый сдвиг) — последний 0 malloc в Release.
  func testFeed60PostsRenderSide() throws {
    let ctx = try MetalContext.make()
    let renderer = try Renderer(context: ctx)
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let (scene, id, _) = feedScene()
      var frame = FrameBatches()
      let fc = FrameContext(targetTime: 0, scale: 3, glyphs: renderer.glyphs, images: renderer.images)
      var y = 0.0
      for _ in 0..<40 {                                                   // прогрев: глифы в атласе, capacity буферов
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit()
        _ = scene.source.nextFrame(into: &frame, context: fc)
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
        _ = scene.source.nextFrame(into: &frame, context: fc)
      }
      var afterCommit: [Double] = [], offsetOnly: [Double] = []
      for _ in 0..<120 {
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit()
        afterCommit.append(seconds { _ = scene.source.nextFrame(into: &frame, context: fc) })
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
        offsetOnly.append(seconds { _ = scene.source.nextFrame(into: &frame, context: fc) })
      }
      y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
      let allocs = MallocCounter.mallocs { _ = scene.source.nextFrame(into: &frame, context: fc) }
      afterCommit.sort(); offsetOnly.sort()
      let commitMedian = afterCommit[afterCommit.count / 2], offsetMedian = offsetOnly[offsetOnly.count / 2]
      // Пост ~600 pt: новый входит в окно раз в ~20 кадров — медиана — кадр со старыми строками, max — со сменой окна.
      print("feed 60 posts render: display list after commit median \(commitMedian * 1000) ms, max \(afterCommit[afterCommit.count - 1] * 1000) ms, offset-only median \(offsetMedian * 1000) ms, allocs \(allocs) per offset-only frame, quads \(frame.quads.count)")
      XCTAssertGreaterThan(frame.quads.count, 50)                           // тексты постов на экране
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "кадр ленты «только смещение» аллоцирует на render thread")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(commitMedian, 0.001, "feed 60 posts: display list > 1 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }
}
