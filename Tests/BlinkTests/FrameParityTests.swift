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
  // Обратно: граница снята — minSize пишется сразу вместе с флагом (M1): без этого ось без флага принуждала бы полосу
  // едущим min, и она прыгала бы с 70 на 35.
  withAnimation(.linear(duration: 1)) { s.setContent(V(wide: false)) }
  s.commit()
  #expect(s.source.snapshot.ops.first { $0.kind == .rect }?.frame.origin.x == 0)
  clock.now = 1.6; s.commit()
  #expect(s.source.snapshot.ops.first { $0.kind == .rect }?.frame.origin.x == 0)
}

/// Min рамки на неограниченной оси (main-ось стека в скролле) предлагается ребёнку заново (I1): жадный (rect, скролл)
/// занимает min, как у SwiftUI, а не 0; обнимающий остаётся своего размера и встаёт по alignment.
@Test @UIActor func minFrameOnAnUnboundedAxisOffersItsSizeToTheChild() {
  let s = Scene(viewport: SIMD2(300, 200))
  s.setContent(ScrollView {
    VStack(spacing: 0) {
      Rectangle(fill: black).frame(minHeight: 50)
      ScrollView { Rectangle(fill: white).frame(height: 1000) }.frame(minHeight: 50)
      Rectangle(fill: black).frame(height: 20).frame(minHeight: 50)
    }
  })
  s.commit()
  let snap = s.source.snapshot
  #expect(snap.ops.first { $0.kind == .rect }?.frame == Rect(x: 0, y: 0, width: 300, height: 50))
  #expect(snap.scrolls.count == 2 && snap.scrolls[1].frame == Rect(x: 0, y: 50, width: 300, height: 50))
  #expect(snap.ops.last { $0.kind == .rect }?.frame == Rect(x: 0, y: 115, width: 300, height: 20))   // 100 + (50 − 20) / 2
}

/// `.frame(maxWidth: .infinity)` в main-оси стека — flex 1 (M4, идиома SwiftUI): прямоугольник берёт остаток строки.
@Test @UIActor func maxWidthInfinityInAStackMainAxisTakesTheRest() {
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(HStack(spacing: 0) { Text("ab"); Rectangle(fill: white).frame(maxWidth: .infinity) }.frame(height: 20))
  s.commit()
  let snap = s.source.snapshot
  let text = snap.ops.first { $0.kind == .text }?.frame, rect = snap.ops.first { $0.kind == .rect }?.frame
  #expect(text != nil && text!.size.x > 0)
  #expect(rect?.origin.x == text?.size.x && rect?.size.x == 300 - (text?.size.x ?? 0))
}

/// Рамка только поперёк main-оси (`.frame(height: 44)` в HStack) не прячет от стека flex под собой (решение M1 финальной
/// волны плана 16): `maxWidth: .infinity` и `.flexGrow` делят остаток строки, как у SwiftUI (кнопки `.frame(maxWidth:
/// .infinity).frame(height: 50)`).
@Test @UIActor func crossAxisFrameLetsTheStackSeeTheFlexUnderIt() {
  let r = frames(HStack(spacing: 0) {
    Rectangle(fill: black).frame(maxWidth: .infinity).frame(height: 44)
    Rectangle(fill: white).frame(width: 100)
  })
  #expect(r.map(\.size.x) == [200, 100] && r.first?.size.y == 44 && r.last?.origin.x == 200)
  let g = frames(HStack(spacing: 0) {
    Rectangle(fill: black).flexGrow(1).frame(height: 44)
    Rectangle(fill: white).frame(width: 100)
  })
  #expect(g.map(\.size.x) == [200, 100])
  // Рамка с шириной по main-оси flex'а не пропускает: задаёт размер сама.
  let w = frames(HStack(spacing: 0) {
    Rectangle(fill: black).flexGrow(1).frame(width: 30, height: 44)
    Rectangle(fill: white).frame(width: 100)
  })
  #expect(w.first?.size.x == 30)
}
