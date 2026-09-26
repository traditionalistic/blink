import Testing
@testable import Blink

private let phone = SIMD2<Float>(390, 844)
private let notch = Insets(top: 59, leading: 0, bottom: 34, trailing: 0)
private let red = RGBA(r: 1, g: 0, b: 0, a: 1)
private let blue = RGBA(r: 0, g: 0, b: 1, a: 1)

@UIActor private func rects(_ s: Scene) -> [Rect] { s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame) }

@UIActor private func scene(_ v: some View, safe: Insets = notch, keyboard: Float = 0) -> Scene {
  let s = Scene(viewport: phone)
  s.setSafeArea(safe)
  if keyboard > 0 { s.setKeyboardInset(keyboard, duration: 0) }
  s.setContent(v)
  s.commit()
  return s
}

@Test @UIActor func rootIsLaidOutInsideTheSafeArea() {
  #expect(rects(scene(Rectangle(fill: .white))) == [Rect(x: 0, y: 59, width: 390, height: 751)])
}

@Test @UIActor func ignoresSafeAreaExtendsFlexibleContentToTheScreenEdges() {
  #expect(rects(scene(Rectangle(fill: .white).ignoresSafeArea())) == [Rect(x: 0, y: 0, width: 390, height: 844)])
}

@Test @UIActor func onlyEdgesTouchingTheSafeAreaExtendAndTheSlotKeepsItsSize() {
  let s = scene(VStack(spacing: 0) {
    Rectangle(fill: .white).ignoresSafeArea().frame(height: 100)
    Rectangle(fill: .black).ignoresSafeArea().frame(height: 100)
    Spacer()
  })
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 390, height: 159), Rect(x: 0, y: 159, width: 390, height: 100)])
}

@Test @UIActor func keyboardRegionDecidesTheBottomEdge() {
  let cases: [(SafeAreaRegions, Float, Float)] = [(.all, 0, 844), (.container, 0, 544), (.keyboard, 59, 810)]
  for (regions, top, bottom) in cases {
    let r = rects(scene(Rectangle(fill: .white).ignoresSafeArea(regions), keyboard: 300))
    #expect(r.first?.origin.y == top && r.first?.maxY == bottom, "\(regions)")
  }
}

@Test @UIActor func insideAScrollNothingExtends() {
  let s = scene(ScrollView { Rectangle(fill: .white).ignoresSafeArea().frame(height: 100) })
  #expect(rects(s).first?.size.y == 100)
}

@Test @UIActor func rightToLeftMapsLeadingToThePhysicalRightEdge() {
  let s = Scene(viewport: SIMD2(844, 390))
  s.setSafeArea(Insets(top: 0, leading: 59, bottom: 21, trailing: 59))     // ландшафт: физические лево/право
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Rectangle(fill: .white).ignoresSafeArea(edges: .leading))
  s.commit()
  #expect(rects(s) == [Rect(x: 59, y: 0, width: 785, height: 369)])
}

@Test @UIActor func backgroundReachesTheScreenEdgeItTouchesUnlessRounded() {
  let s = scene(VStack(spacing: 0) {
    Rectangle(fill: .clear).frame(height: 44).background(red)
    Spacer()
    Rectangle(fill: .clear).frame(height: 50).background(blue, cornerRadius: 8)
  })
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 390, height: 103), Rect(x: 0, y: 760, width: 390, height: 50)])
}

@Test @UIActor func backgroundKeepsItsFrameWhenEdgesAreNotIgnored() {
  let s = scene(VStack(spacing: 0) { Rectangle(fill: .clear).frame(height: 44).background(red, ignoresSafeAreaEdges: []); Spacer() })
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 44)])
}

@Test @UIActor func materialBackdropExtendsTogetherWithItsTint() {
  let s = scene(VStack(spacing: 0) { Spacer(); Rectangle(fill: .clear).frame(height: 60).background(.bar) })
  let backdrops = s.source.snapshot.ops.filter { $0.kind == .backdrop }.map(\.frame)
  #expect(backdrops == [Rect(x: 0, y: 750, width: 390, height: 94)])
  #expect(rects(s) == [Rect(x: 0, y: 750, width: 390, height: 94)])
}

@Test @UIActor func theSameSafeAreaIsQuiet() {
  let s = scene(Rectangle(fill: .white))
  let g = s.source.snapshot.generation
  s.setSafeArea(notch)
  s.commit()
  #expect(s.source.snapshot.generation == g)
}

@Test @UIActor func changingTheSafeAreaRelaysOutInOneCommit() {
  let s = scene(Rectangle(fill: .white).ignoresSafeArea(edges: .bottom), safe: .zero)
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 390, height: 844)])
  s.setSafeArea(notch)
  s.commit()
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 785)])
}

@Test @UIActor func removingTheModifierFreesItsRecord() {
  struct V: View { let on: Bool; var body: some View { if on { Rectangle(fill: .white).ignoresSafeArea() } else { Rectangle(fill: .white) } } }
  let s = scene(V(on: true))
  #expect(s.tree.hasSafeAreaWork)
  s.setContent(V(on: false)); s.commit()
  #expect(!s.tree.hasSafeAreaWork)
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 751)])
}
