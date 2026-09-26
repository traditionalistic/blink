import Testing
@testable import Blink

@UIActor private final class Log {
  var frames: [Rect] = []
  var pairs: [String] = []
}

private struct Column: View {
  let log: Log
  let top: Float
  let color: RGBA
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: color).frame(height: top)
      Rectangle(fill: .black).frame(height: 10)
        .onGeometryChange(for: Rect.self, of: { $0.frame }) { log.frames.append($0) }
      Spacer()
    }
  }
}

@Test @UIActor func actionFiresWithTheInitialFrameAndOnEveryChange() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Column(log: log, top: 20, color: .white)); s.commit()
  #expect(log.frames == [Rect(x: 0, y: 20, width: 100, height: 10)])
  s.setContent(Column(log: log, top: 30, color: .white)); s.commit()
  #expect(log.frames.last == Rect(x: 0, y: 30, width: 100, height: 10) && log.frames.count == 2)
  s.setContent(Column(log: log, top: 30, color: RGBA(r: 1, g: 0, b: 0, a: 1))); s.commit()   // кадр новый, рамка та же
  #expect(log.frames.count == 2)
}

@Test @UIActor func oldAndNewVariantStartsWithEqualValues() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack(spacing: 0) {         // в стеке: у корня tight-constraints растянули бы обёртку на весь экран
    Rectangle(fill: .white).frame(height: 40)
      .onGeometryChange(for: Float.self, of: { $0.size.y }) { old, new in log.pairs.append("\(old)→\(new)") }
    Spacer()
  })
  s.commit()
  #expect(log.pairs == ["40.0→40.0"])
}

@Test @UIActor func frameInsideAScrollFollowsTheScrollOffset() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(ScrollView {
    Rectangle(fill: .white).frame(height: 50)
    Rectangle(fill: .black).frame(height: 10).onGeometryChange(for: Rect.self, of: { $0.frame }) { log.frames.append($0) }
    Rectangle(fill: .white).frame(height: 500)
  })
  s.commit()
  #expect(log.frames.last?.origin.y == 50)
  let id = s.tree.scrolls.first { $0.node != RenderTree.none }!.id
  s.scrollOffsets.set(id, SIMD2(0, 20)); s.commit()
  #expect(log.frames.last?.origin.y == 30)
}

@Test @UIActor func frameIsInSceneCoordinatesUnderTheSafeArea() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 200))
  s.setSafeArea(Insets(top: 40, leading: 0, bottom: 0, trailing: 0))
  s.setContent(Column(log: log, top: 0, color: .white)); s.commit()
  #expect(log.frames.last?.origin.y == 40)
}

@Test @UIActor func removingTheViewUnregistersItsWatcher() {
  struct V: View { let log: Log; let on: Bool; var body: some View {
    if on { Rectangle(fill: .white).onGeometryChange(for: Rect.self, of: { $0.frame }) { log.frames.append($0) } }
    else { Rectangle(fill: .white) }
  } }
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(V(log: log, on: true)); s.commit()
  #expect(s.hooks.geometry.count == 1)
  s.setContent(V(log: log, on: false)); s.commit()
  #expect(s.hooks.geometry.isEmpty && s.source.snapshot.geometry.isEmpty)
}
