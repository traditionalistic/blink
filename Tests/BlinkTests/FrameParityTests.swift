import Testing
@testable import Blink

@UIActor private func frames(_ v: some View, _ size: SIMD2<Float> = SIMD2(300, 200)) -> [Rect] {
  let s = Scene(viewport: size); s.setContent(v); s.commit()
  return s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame)
}
private let white = RGBA.white, black = RGBA(r: 0, g: 0, b: 0, a: 1)

@Test @UIActor func maxWidthInfinityTakesTheProposal() {
  // Фон рамки — заливка обёртки поверх frame: frame на всю ширину стека, фон — по нему.
  let r = frames(VStack(spacing: 0) {
    Rectangle(fill: .clear).frame(width: 40, height: 20).frame(maxWidth: .infinity).background(white)
    Spacer()
  })
  #expect(r.first == Rect(x: 0, y: 0, width: 300, height: 20))
}

@Test @UIActor func fixedFrameCentersASmallerChild() {
  let r = frames(ZStack(alignment: .topLeading) {
    Rectangle(fill: black).frame(width: 20, height: 20).frame(width: 100, height: 60)
  })
  #expect(r == [Rect(x: 40, y: 20, width: 20, height: 20)])
}

@Test @UIActor func frameAlignmentPlacesTheChild() {
  let r = frames(ZStack(alignment: .topLeading) {
    Rectangle(fill: black).frame(width: 20, height: 20).frame(width: 100, height: 60, alignment: .bottomTrailing)
  })
  #expect(r == [Rect(x: 80, y: 40, width: 20, height: 20)])
}

@Test @UIActor func finiteMaxWidthHugsInAStackMainAxisAndCapsInItsCrossAxis() {
  // По main-оси HStack предложение неограничено — frame обнимает ребёнка; по cross-оси VStack — min(предложение, max).
  let h = frames(HStack(spacing: 0) { Rectangle(fill: black).frame(width: 50, height: 10).frame(maxWidth: 280).background(white); Spacer() })
  #expect(h.first?.size.x == 50)
  let v = frames(VStack(spacing: 0) { Rectangle(fill: black).frame(width: 50, height: 10).frame(maxWidth: 280).background(white); Spacer() })
  #expect(v.first?.size.x == 280)
}

@Test @UIActor func minWidthWinsOverASmallerChild() {
  let r = frames(HStack(spacing: 0) { Rectangle(fill: black).frame(width: 30, height: 10).frame(minWidth: 100).background(white); Spacer() })
  #expect(r.first?.size.x == 100)
}

@Test @UIActor func flexGrowWithoutFlagsStillPassesTheShareThrough() {
  let r = frames(HStack(spacing: 0) { Rectangle(fill: black).flexGrow(1); Rectangle(fill: white).frame(width: 100) })
  #expect(r.first?.size.x == 200)
}

/// RTL: leading рамки — справа (общий `mirrorChildren` отражает ребёнка по ширине рамки).
@Test @UIActor func frameLeadingAlignmentMirrorsInRightToLeft() {
  func placed(_ d: LayoutDirection) -> (frame: Rect, child: Rect)? {
    let s = Scene(viewport: SIMD2(300, 200))
    s.updateEnvironment { $0.layoutDirection = d }
    s.setContent(ZStack(alignment: .topLeading) {
      Rectangle(fill: black).frame(width: 20, height: 20).frame(width: 100, height: 60, alignment: .leading).background(white)
    })
    s.commit()
    let r = s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame)
    return r.count == 2 ? (r[0], r[1]) : nil
  }
  let ltr = placed(.leftToRight), rtl = placed(.rightToLeft)
  #expect(ltr != nil && rtl != nil)
  #expect(ltr?.child.origin == ltr.map { SIMD2($0.frame.origin.x, $0.frame.origin.y + 20) })
  #expect(rtl?.child.origin == rtl.map { SIMD2($0.frame.maxX - 20, $0.frame.origin.y + 20) })
}

@UIActor private final class Clock { var now = 0.0 }

/// Флаги рамки не анимируются: под `withAnimation` пишутся сразу, а граница едет. Застрявший без флага frame принуждал
/// бы ребёнка (Flutter) — полоса вставала бы по центру растянутой рамки, а не у trailing-края.
@Test @UIActor func frameFlagsApplyAtOnceUnderAnimation() {
  struct V: View {
    var wide: Bool
    var body: some View {
      VStack(spacing: 0) {
        Rectangle(fill: black).frame(width: 30, height: 10).frame(minWidth: wide ? 100 : nil, alignment: .trailing)
        Spacer()
      }
    }
  }
  let clock = Clock()
  let s = Scene(viewport: SIMD2(300, 200))
  s.clock = { clock.now }
  s.setContent(V(wide: false)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(V(wide: true)) }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(s.source.snapshot.ops.first { $0.kind == .rect }?.frame.origin.x == 20)   // рамка 50: полоса у её края
  clock.now = 1.1; s.commit()
  #expect(s.source.snapshot.ops.first { $0.kind == .rect }?.frame.origin.x == 70)
}
