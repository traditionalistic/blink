import Testing
@testable import Blink

@UIActor private final class Log { var events: [Bool] = [] }

/// Строки по 100 pt; строка `watched` — с наблюдателем видимости.
private struct Feed: View {
  let log: Log
  var watched = 0
  var body: some View {
    List(0..<50, estimatedRowHeight: 100) { i in
      if i == watched {
        Rectangle(fill: .white).frame(height: 100).onScrollVisibilityChange { log.events.append($0) }
      } else {
        Rectangle(fill: .white).frame(height: 100)
      }
    }
  }
}

@UIActor private func scroll(_ s: Scene, to y: Double) {
  s.scrollOffsets.set(s.tree.scroll(s.tree.children(of: s.root)[0]).id, SIMD2(0, y)); s.commit()
}

@Test @UIActor func listRowCrossesTheThresholdOnlyOnChange() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 250))
  s.setContent(Feed(log: log)); s.commit()
  #expect(log.events == [true])
  scroll(s, to: 40)                                   // видно 60 % — по-прежнему видна
  #expect(log.events == [true])
  scroll(s, to: 60)                                   // 40 %
  #expect(log.events == [true, false])
  scroll(s, to: 70)                                   // 30 % — то же значение, без вызова
  #expect(log.events == [true, false])
  scroll(s, to: 40)
  #expect(log.events == [true, false, true])
}

@Test @UIActor func firstCallComesOnlyOnceTheRowIsVisible() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 250))
  s.setContent(Feed(log: log, watched: 3)); s.commit()   // строка 300…400 — в окне prefetch, не на экране
  #expect(log.events.isEmpty)
  scroll(s, to: 100)                                  // 50 % при пороге 0.5 — видна
  #expect(log.events == [true])
}

@Test @UIActor func removingTheNodeDoesNotCall() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 250))
  s.setContent(Feed(log: log)); s.commit()
  s.setContent(Feed(log: log, watched: -1)); s.commit()
  #expect(log.events == [true] && s.hooks.geometry.isEmpty)
  scroll(s, to: 10_000)                               // строка ушла из окна List
  #expect(log.events == [true])
}

@Test @UIActor func outsideAScrollVisibilityIsAgainstTheScene() {
  struct V: View { let log: Log; let y: Float; var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(height: 50).onScrollVisibilityChange { log.events.append($0) }.offset(y: y)
      Spacer()
    }
  } }
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(V(log: log, y: 80)); s.commit()        // 20 из 50 — не видна
  #expect(log.events.isEmpty)
  s.setContent(V(log: log, y: 70)); s.commit()        // 30 из 50
  #expect(log.events == [true])
}

@Test @UIActor func nestedScrollClipsByTheOuterOne() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 300))
  s.setContent(VStack(spacing: 0) {
    ScrollView {
      Rectangle(fill: .white).frame(height: 90)
      ScrollView(.horizontal) {
        Rectangle(fill: .white).frame(width: 100, height: 40).onScrollVisibilityChange { log.events.append($0) }
      }.frame(height: 40)
      Rectangle(fill: .white).frame(height: 500)
    }.frame(height: 100)
    Spacer()
  })
  s.commit()                                          // карусель 90…130: в своём скролле и на экране видна целиком,
  #expect(log.events.isEmpty)                         // во внешнем скролле (0…100) — 10 из 40
  let outer = s.tree.scrolls.first { $0.node != RenderTree.none && $0.axis == .vertical }!.id
  s.scrollOffsets.set(outer, SIMD2(0, 30)); s.commit()   // 60…100
  #expect(log.events == [true])
}

// MARK: - Усечение текста

private struct Caption: View {
  let log: Log
  var text: String
  var limit = 2
  var body: some View {
    VStack(spacing: 0) {
      Text(text).lineLimit(limit).onTruncationChange { log.events.append($0) }
      Spacer()
    }
  }
}

@Test @UIActor func truncationReportsChangesAfterCommit() {
  let log = Log()
  let long = String(repeating: "word ", count: 60)   // переносами — много больше двух строк
  let five = "one\ntwo\nthree\nfour\nfive"
  let s = Scene(viewport: SIMD2(200, 400))
  s.setContent(Caption(log: log, text: long)); s.commit()
  #expect(log.events == [true])
  s.commit()
  #expect(log.events == [true])
  s.setContent(Caption(log: log, text: long, limit: 0)); s.commit()
  #expect(log.events == [true, false])
  s.setContent(Caption(log: log, text: five)); s.commit()
  #expect(log.events == [true, false, true])
  s.setContent(Caption(log: log, text: "short")); s.commit()
  #expect(log.events == [true, false, true, false])
}

@Test @UIActor func untruncatedTextDoesNotCallAndRemovalUnregisters() {
  struct V: View { let log: Log; let on: Bool; var body: some View {
    VStack { if on { Text("short").lineLimit(2).onTruncationChange { log.events.append($0) } } }
  } }
  let log = Log()
  let s = Scene(viewport: SIMD2(200, 400))
  s.setContent(V(log: log, on: true)); s.commit()
  #expect(log.events.isEmpty && s.hooks.truncation.count == 1)
  s.setContent(V(log: log, on: false)); s.commit()
  #expect(log.events.isEmpty && s.hooks.truncation.isEmpty)
}
