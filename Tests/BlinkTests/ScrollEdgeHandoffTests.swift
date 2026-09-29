import Testing
@testable import Blink

/// Задача 6 подпроекта 21: отдача жеста у края вложенного скролла (`.scrollEdgeHandoff`) — чистое решение, которое
/// зовёт `BlinkScrollView.gestureRecognizerShouldBegin` (iOS, `HostScrollTests`); `.scrollBounceBehavior` и края
/// доходят до `ScrollPayload` и `FrameSnapshot.ScrollInfo`.
@Suite struct ScrollEdgeHandoffTests {
  /// Горизонтальная карусель 0…200 pt смещения, объемлющий drag по x (HitTarget.axis 1).
  private func pull(_ edges: Edge.Set = .all, axis: Axis = .horizontal, rtl: Bool = false, offset: Double,
                    pull: Double, target: UInt8? = 1) -> Bool {
    edges.handsOff(axis: axis, rightToLeft: rtl, offset: offset, lower: 0, upper: 200, pull: pull, target: target)
  }

  @Test func leadingEdgeFingerRightWithAnEnclosingHorizontalDragHandsOff() {
    #expect(pull(offset: 0, pull: 12))
    #expect(pull(offset: 0.4, pull: 12))                           // допуск 0.5 pt
    #expect(pull(offset: 0, pull: 12, target: 0))                  // цель без оси
    #expect(pull([.leading], offset: 0, pull: 12))
  }

  @Test func awayFromTheEdgeOrPullingInwardKeepsTheScroll() {
    #expect(!pull(offset: 0.6, pull: 12))                          // не у края
    #expect(!pull(offset: 100, pull: 12))
    #expect(!pull(offset: 0, pull: -12))                           // палец влево — внутрь
    #expect(!pull(offset: 0, pull: 0))
  }

  @Test func noEnclosingDragTargetOrAnotherAxisKeepsTheScroll() {
    #expect(!pull(offset: 0, pull: 12, target: nil))
    #expect(!pull(offset: 0, pull: 12, target: 2))                 // цель по y, скролл по x
    #expect(!pull([], offset: 0, pull: 12))
    #expect(!pull([.trailing], offset: 0, pull: 12))               // край не из набора
  }

  @Test func trailingEdgeFingerLeftHandsOff() {
    #expect(pull([.trailing], offset: 200, pull: -12))
    #expect(pull([.trailing], offset: 199.6, pull: -12))
    #expect(!pull([.leading], offset: 200, pull: -12))
    #expect(!pull([.trailing], offset: 200, pull: 12))
  }

  /// RTL: контент отражён, начало — у верхней границы смещения: leading — там, палец влево; trailing — у нуля.
  @Test func rightToLeftSwapsTheEdges() {
    #expect(!pull([.leading], rtl: true, offset: 0, pull: 12))
    #expect(pull([.trailing], rtl: true, offset: 0, pull: 12))
    #expect(pull([.leading], rtl: true, offset: 200, pull: -12))
    #expect(!pull([.trailing], rtl: true, offset: 200, pull: -12))
  }

  /// Вертикальный List в шторке: у верха палец вниз — шторке (цель по y или без оси); RTL на вертикаль не влияет.
  @Test func verticalScrollUsesTopAndBottom() {
    #expect(pull([.top], axis: .vertical, offset: 0, pull: 12, target: 2))
    #expect(pull([.top], axis: .vertical, rtl: true, offset: 0, pull: 12, target: 0))
    #expect(!pull([.top], axis: .vertical, offset: 0, pull: 12, target: 1))
    #expect(!pull([.leading], axis: .vertical, offset: 0, pull: 12, target: 2))
    #expect(pull([.bottom], axis: .vertical, offset: 200, pull: -12, target: 2))
    #expect(!pull([.top], axis: .vertical, offset: 200, pull: -12, target: 2))
  }

  private struct Edged: View {
    var on: Bool
    var body: some View {
      var s = ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }
      if on { s = s.scrollBounceBehavior(.basedOnSize).scrollEdgeHandoff(.leading) }
      return s
    }
  }

  @Test @UIActor func scrollViewFlagsReachThePayloadAndTheSnapshotAndToggle() {
    let scene = Scene(viewport: SIMD2(100, 100))
    scene.setContent(Edged(on: false))
    #expect(scene.commit())
    var s = scene.tree.children(of: scene.root)[0]
    #expect(scene.tree.scroll(s).bounce == .automatic && scene.tree.scroll(s).handoff.isEmpty)
    #expect(scene.source.scrolls[0].bounce == .automatic && scene.source.scrolls[0].handoff.isEmpty)
    scene.setContent(Edged(on: true))
    #expect(scene.commit())
    s = scene.tree.children(of: scene.root)[0]
    #expect(scene.tree.scroll(s).bounce == .basedOnSize && scene.tree.scroll(s).handoff == [.leading])
    #expect(scene.source.scrolls[0].bounce == .basedOnSize && scene.source.scrolls[0].handoff == [.leading])
  }

  private struct EdgedList: View {
    var body: some View {
      List(0..<5, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
        .scrollBounceBehavior(.always).scrollEdgeHandoff()
    }
  }

  @Test @UIActor func listFlagsReachTheSnapshot() {
    let scene = Scene(viewport: SIMD2(100, 100))
    scene.setContent(EdgedList())
    #expect(scene.commit())
    #expect(scene.source.scrolls[0].bounce == .always && scene.source.scrolls[0].handoff == .all)
  }

  @Test func sameGeometryDiffersWhenBounceOrHandoffChange() {
    let b = FrameSnapshot.ScrollInfo(id: 1, axis: .vertical, parent: -1, frame: Rect(x: 0, y: 0, width: 10, height: 10),
                                     origin: .zero, contentSize: SIMD2(10, 100), anchor: .zero, offset: .zero)
    var a = b; a.bounce = .basedOnSize
    #expect(!a.sameGeometry(b))
    a = b; a.handoff = .top
    #expect(!a.sameGeometry(b))
  }
}
