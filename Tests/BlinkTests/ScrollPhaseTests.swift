import Testing
@testable import Blink

/// Решение 2 плана 19: фаза скролла — main пишет её в ScrollOffsets, commit переносит в дерево, наблюдатели
/// `.onScrollPhaseChange` видят смену.

@UIActor private final class PhaseLog { var changes: [String] = [] }

private struct PhasedList: View {
  let log: PhaseLog
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .onScrollPhaseChange { old, new in log.changes.append("\(old)→\(new)") }
  }
}

private struct PhasedPage: View {
  let log: PhaseLog
  var body: some View {
    ScrollView { Rectangle(fill: .white).frame(height: 1000) }
      .onScrollPhaseChange { old, new in log.changes.append("\(old)→\(new)") }
  }
}

@Test @UIActor func phaseWrittenByMainReachesTheObserverOncePerChange() {
  let make: [@UIActor (PhaseLog) -> any View] = [{ PhasedList(log: $0) }, { PhasedPage(log: $0) }]
  for content in make {
    let log = PhaseLog()
    let s = Scene(viewport: SIMD2(100, 100))
    s.setContent(content(log)); s.commit()
    let scroll = s.tree.children(of: s.root)[0]
    let id = s.tree.scroll(scroll).id
    s.scrollOffsets.set(id, .zero); s.commit()                 // main завёл зеркало
    #expect(s.scrollOffsets.setPhase(id, .interacting)); s.commit(); s.commit()
    #expect(log.changes == ["idle→interacting"])               // второй commit без смены — без события
    #expect(s.tree.scrollGeometry(scroll).phase == .interacting && s.tree.scrollGeometry(scroll).phase.isScrolling)
    #expect(!s.scrollOffsets.setPhase(id, .interacting))       // та же фаза — не запись
    s.scrollOffsets.setPhase(id, .decelerating); s.commit()
    s.scrollOffsets.setPhase(id, .idle); s.commit()
    #expect(log.changes == ["idle→interacting", "interacting→decelerating", "decelerating→idle"])
    #expect(!s.tree.scrollGeometry(scroll).phase.isScrolling)
  }
}
