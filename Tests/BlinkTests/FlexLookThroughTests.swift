import Testing
@testable import Blink

@UIActor private func widths(_ v: some View) -> [Float] {
  let s = Scene(viewport: SIMD2(300, 100)); s.setContent(v); s.commit()
  return s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame.size.x)
}

@Test @UIActor func flexGrowReachesThroughPaintOnlyModifiers() {
  let a = widths(HStack(spacing: 0) { Rectangle(fill: .white).flexGrow(1).opacity(0.5); Rectangle(fill: .white).frame(width: 100) })
  let b = widths(HStack(spacing: 0) { Rectangle(fill: .white).opacity(0.5).flexGrow(1); Rectangle(fill: .white).frame(width: 100) })
  #expect(a == b && a.first == 200)
}

@Test @UIActor func aFlexTextThroughABackgroundGetsTheWholeShare() {
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(HStack(spacing: 0) { Text("x").flexGrow(1).background(.white); Rectangle(fill: .white).frame(width: 100) })
  s.commit()
  #expect(s.source.snapshot.ops.first { $0.kind == .rect }?.frame.size.x == 200)   // фон обёртки — на всю долю
}
