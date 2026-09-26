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

/// Ландшафт в RTL с вставкой только слева (физически): несимметрия ловит пропущенное зеркалирование краёв.
@UIActor private func landscapeRTL(_ v: some View) -> Scene {
  let s = Scene(viewport: SIMD2(844, 390))
  s.setSafeArea(Insets(top: 0, leading: 59, bottom: 21, trailing: 0))     // физические лево/право
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(v)
  s.commit()
  return s
}

@Test @UIActor func rightToLeftMapsLeadingToThePhysicalRightEdge() {
  // leading в RTL — правый край, вставки там нет: расширять некуда; trailing — левый, до края экрана.
  #expect(rects(landscapeRTL(Rectangle(fill: .white).ignoresSafeArea(edges: .leading))) == [Rect(x: 59, y: 0, width: 785, height: 369)])
  #expect(rects(landscapeRTL(Rectangle(fill: .white).ignoresSafeArea(edges: .trailing))) == [Rect(x: 0, y: 0, width: 844, height: 369)])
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

@Test @UIActor func backgroundInsideAScrollKeepsItsFrame() {
  let s = scene(ScrollView { Rectangle(fill: .clear).frame(height: 44).background(red) })
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 44)])
}

@Test @UIActor func backgroundUnderATransformKeepsItsFrame() {
  let s = scene(VStack(spacing: 0) { Rectangle(fill: .clear).frame(height: 44).background(red).scaleEffect(0.5); Spacer() })
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 44)])      // рамка op'а — до трансформа
}

@Test @UIActor func backgroundExtendsByLogicalEdgesInRightToLeft() {
  let bg = Rectangle(fill: .clear).background(red, ignoresSafeAreaEdges: .trailing)   // trailing в RTL — левый край
  #expect(rects(landscapeRTL(bg)) == [Rect(x: 0, y: 0, width: 844, height: 369)])
  let lead = Rectangle(fill: .clear).background(red, ignoresSafeAreaEdges: .leading)  // справа вставки нет
  #expect(rects(landscapeRTL(lead)) == [Rect(x: 59, y: 0, width: 785, height: 369)])
}

/// Неанимируемое поле пишется и в анимируемой ветке setPaint: края меняются сразу, пока едет заливка.
@Test @UIActor func backgroundEdgesChangeWhileItsFillAnimates() {
  struct V: View {
    let on: Bool
    var body: some View {
      VStack(spacing: 0) { Rectangle(fill: .clear).frame(height: 44).background(on ? blue : red, ignoresSafeAreaEdges: on ? [] : .all); Spacer() }
    }
  }
  let s = scene(V(on: false))
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 390, height: 103)])
  withAnimation(.linear(duration: 10)) { s.setContent(V(on: true)) }
  s.commit()
  #expect(s.tree.isAnimating)
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 44)])
}

/// Фиксированное содержимое выше безопасной области, по центру: расширенная нода не уменьшается и не съезжает с края —
/// settle сходится за commit, сцена затихает (было: колебание, 4 прохода и новый commit на каждом кадре).
@UIActor private func settlesQuietly(_ v: some View) -> Scene {
  let s = scene(v)
  s.commitTask?.cancel(); s.commitTask = nil                      // commit, запланированный setContent'ом
  let g = s.source.snapshot.generation
  s.commit()
  #expect(s.source.snapshot.generation == g)
  #expect(s.commitTask == nil)
  return s
}

@Test @UIActor func fixedContentTallerThanTheSafeAreaSettles() {
  let s = settlesQuietly(VStack(spacing: 0) {
    Spacer()
    VStack(spacing: 0) { Rectangle(fill: .white).frame(height: 400); Rectangle(fill: .black).frame(height: 380) }.ignoresSafeArea()
    Spacer()
  })
  // Слот — 780 от верха безопасной области; содержимое встало в (0, −59) — к краю экрана.
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 390, height: 400), Rect(x: 0, y: 400, width: 390, height: 380)])
  _ = settlesQuietly(ZStack { Rectangle(fill: .clear); Rectangle(fill: .white).frame(height: 780).ignoresSafeArea() })
}

/// Решение I1 финальной волны плана 14: правило размера отрицательного отступа — только у записей safe area. Обычный
/// `.padding(leading: -8)` ужимает слот (40 − 8 = 32) — квадраты наезжают друг на друга: слоты 0, 40, 72, квадраты
/// встают на −8 внутри слота — 0, 32, 64.
@Test @UIActor func plainNegativePaddingStillOverlapsSiblings() {
  let square = Rectangle(fill: .white).frame(width: 40, height: 40)
  let s = scene(HStack(spacing: 0) {
    square
    square.padding(Insets(leading: -8))
    square.padding(Insets(leading: -8))
    Spacer()
  }, safe: .zero)
  #expect(rects(s).map(\.origin.x) == [0, 32, 64])
}

/// Решение I2 финальной волны плана 14: расширяется ребёнок `.ignoresSafeArea()` — жест внутри ловит касания до края
/// экрана (полоса статус-бара), жест снаружи — только в слоте (от y = 59).
@Test @UIActor func aGestureInsideIgnoresSafeAreaCoversTheExtensionAndOutsideOnlyTheSlot() {
  let inside = scene(Rectangle(fill: .white).onTapGesture {}.ignoresSafeArea())
  #expect(inside.source.hitTest(SIMD2(100, 30), mask: .tap) != nil)
  let outside = scene(Rectangle(fill: .white).ignoresSafeArea().onTapGesture {})
  #expect(outside.source.hitTest(SIMD2(100, 30), mask: .tap) == nil)
  #expect(outside.source.hitTest(SIMD2(100, 100), mask: .tap) != nil)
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
