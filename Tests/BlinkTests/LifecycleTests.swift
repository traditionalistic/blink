import Testing
@testable import Blink

@UIActor private final class Log { var events: [String] = [] }

private struct Probe: View {
  let name: String
  let log: Log
  var body: some View {
    Rectangle(fill: .white).frame(height: 10)
      .onAppear { log.events.append("+\(name)") }
      .onDisappear { log.events.append("-\(name)") }
  }
}

private struct Toggle: View {
  var show: Bool
  let log: Log
  var body: some View { VStack { if show { Probe(name: "x", log: log) } } }
}

private struct Rows: View {
  let log: Log
  var body: some View {
    List(0..<1000, estimatedRowHeight: 20) { i in
      Rectangle(fill: .white).frame(height: 20)
        .onAppear { log.events.append("+\(i)") }
        .onDisappear { log.events.append("-\(i)") }
    }
  }
}

private struct Loader: View {
  @State private var loaded = false
  var body: some View {
    Rectangle(fill: loaded ? .white : .black).frame(width: 10, height: 10).onAppear { loaded = true }
  }
}

@Test @UIActor func appearRunsAfterTheCommitThatInsertedTheView() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Probe(name: "a", log: log))
  #expect(log.events.isEmpty)                      // реконсиляция прошла, commit'а ещё не было
  s.commit()
  #expect(log.events == ["+a"])
  s.commit()
  #expect(log.events == ["+a"])
}

@Test @UIActor func disappearRunsWhenTheViewLeavesTheTree() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Toggle(show: true, log: log)); s.commit()
  s.setContent(Toggle(show: false, log: log)); s.commit()
  #expect(log.events == ["+x", "-x"])
  s.setContent(Toggle(show: true, log: log)); s.commit()
  #expect(log.events == ["+x", "-x", "+x"])
}

@Test @UIActor func listRowsAppearAndDisappearWithTheBuiltWindow() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Rows(log: log)); s.commit()
  #expect(log.events == (0..<11).map { "+\($0)" })            // окно в покое — экран и экран снизу
  log.events.removeAll()
  let scroll = s.tree.children(of: s.root)[0]
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 10_000)); s.commit()
  #expect(log.events.contains("-0") && log.events.contains("+500"))
}

@Test @UIActor func stateWrittenInOnAppearRebuildsOnTheNextCommit() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Loader()); s.commit()
  #expect(s.commitTask != nil)                                // onAppear записал @State — commit запланирован
  s.commit()
  let snap = s.source.snapshot
  #expect(snap.paint[Int(snap.ops.first { $0.kind == .rect }!.paint)].fill == .white)
}
