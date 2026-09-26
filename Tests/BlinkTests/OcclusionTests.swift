import Testing
@testable import Blink

@UIActor private final class Log { var names: [String] = [] }

@UIActor private func fire(_ s: Scene, _ kind: GestureEvent.Kind, at p: SIMD2<Float>) {
  if let id = s.source.hitTest(p, mask: kind.mask) { s.handle(GestureEvent(kind: kind, target: id, location: p)) }
}

@UIActor private func scene(_ v: some View) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100)); s.setContent(v); s.commit(); return s
}

@Test @UIActor func aTargetAboveBlocksTargetsBelowItForOtherGestures() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onDrag { _ in log.names.append("card") }
    Rectangle(fill: .black).frame(width: 40, height: 40).onTapGesture { log.names.append("badge") }
  })
  fire(s, .dragChanged, at: SIMD2(50, 50))        // под значком — драг не проходит к карточке
  fire(s, .dragChanged, at: SIMD2(5, 5))          // мимо значка — карточка
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["card", "badge"])
}

@Test @UIActor func anAncestorTakesTheGestureItsChildDoesNotHandle() {
  let log = Log()
  let s = scene(Rectangle(fill: .white).onTapGesture { log.names.append("button") }.padding(10)
    .onDrag { _ in log.names.append("row") })
  fire(s, .dragChanged, at: SIMD2(50, 50))
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["row", "button"])
}

@Test @UIActor func contentShapeBlocksWithoutGestures() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onTapGesture { log.names.append("below") }
    Rectangle(fill: .clear).frame(width: 40, height: 40).contentShape()
  })
  fire(s, .tap, at: SIMD2(50, 50))
  fire(s, .tap, at: SIMD2(5, 5))
  #expect(log.names == ["below"])
}

@Test @UIActor func allowsHitTestingFalseLetsTouchesThrough() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onTapGesture { log.names.append("below") }
    Rectangle(fill: .black).onTapGesture { log.names.append("above") }.allowsHitTesting(false)
  })
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["below"])
  #expect(s.source.snapshot.hits.count == 1)                     // у выключенного поддерева hit-op'а нет
}

@Test @UIActor func disabledScrollIsNotInteractive() {
  let s = scene(ScrollView { Rectangle(fill: .white).frame(height: 500) }.allowsHitTesting(false))
  #expect(s.source.snapshot.scrolls.first?.interactive == false)
}

@Test @UIActor func hitTargetEndCoversTheSubtree() {
  let s = scene(Rectangle(fill: .white).onTapGesture {}.padding(10).onDrag { _ in })
  let ops = s.source.snapshot.ops
  let hits = ops.indices.filter { ops[$0].kind == .hit }
  #expect(hits.count == 2)
  let outer = s.source.snapshot.hits[Int(ops[hits[0]].paint)]
  let inner = s.source.snapshot.hits[Int(ops[hits[1]].paint)]
  #expect(outer.end == Int32(ops.count))                         // после всех op'ов поддерева
  #expect(inner.end == Int32(hits[1] + 2))                       // свой hit-op и rect прямоугольника
}

/// Зеркало островов на main не дёргается от order (он сдвигается при прокрутке соседнего List), но видит interactive.
@Test func islandMirrorIgnoresOrderButNotInteractive() {
  let a = FrameSnapshot.IslandItem(id: 1, container: -1, origin: .zero, size: SIMD2(10, 10), opacity: 1, order: 3,
                                   interactive: true)
  var b = a
  b.order = 7
  #expect(FrameSnapshot.IslandItem.sameMirror([a], [b]))
  b.interactive = false
  #expect(!FrameSnapshot.IslandItem.sameMirror([a], [b]))
}

/// Доводка M3: из двух подходящих предков — внутренний; вне внутреннего — внешний.
@Test @UIActor func theInnermostOfTwoMatchingAncestorsWins() {
  let log = Log()
  let s = scene(Rectangle(fill: .white).onTapGesture {}.padding(5).onDrag { _ in log.names.append("inner") }
    .padding(5).onDrag { _ in log.names.append("outer") })
  fire(s, .dragChanged, at: SIMD2(50, 50))
  fire(s, .dragChanged, at: SIMD2(2, 2))
  #expect(log.names == ["inner", "outer"])
}

/// Доводка M3: верхний hit-op — строка внутри скролла, предок с драгом — снаружи скролла.
@Test @UIActor func anAncestorOutsideTheScrollTakesTheGesture() {
  let log = Log()
  let s = scene(ScrollView {
    VStack {
      Rectangle(fill: .white).frame(height: 30).onTapGesture { log.names.append("row") }
      Rectangle(fill: .white).frame(height: 500)
    }
  }.onDrag { _ in log.names.append("sheet") })
  fire(s, .dragChanged, at: SIMD2(50, 10))
  fire(s, .tap, at: SIMD2(50, 10))
  #expect(log.names == ["sheet", "row"])
}

/// Доводка M3: плашка с тапом во внешнем скролле, нарисованная после вложенного, закрывает вложенный, но не внешний.
@Test @UIActor func isCoveredWithNestedScrolls() {
  let s = scene(ScrollView {
    VStack {
      ZStack {
        ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 500, height: 40) }.frame(height: 40)
        Rectangle(fill: .black).frame(width: 20, height: 20).onTapGesture {}
      }
      Rectangle(fill: .white).frame(height: 500)
    }
  })
  let sc = s.source.snapshot.scrolls
  #expect(sc.count == 2)
  let outer = sc[0].id, inner = sc[1].id
  #expect(s.source.isCovered(scroll: inner, island: nil, at: SIMD2(50, 20)) == true)
  #expect(s.source.isCovered(scroll: outer, island: nil, at: SIMD2(50, 20)) == false)
  #expect(s.source.isCovered(scroll: inner, island: nil, at: SIMD2(5, 20)) == false)
  // Аудит concurrency финальной волны плана 14: id нет в последнем snapshot'е (отставшее зеркало) — nil, не «открыт».
  #expect(s.source.isCovered(scroll: 999, island: nil, at: SIMD2(50, 20)) == nil)
  #expect(s.source.isCovered(scroll: nil, island: 999, at: SIMD2(50, 20)) == nil)
}

/// Остров без UIKit: на Mac его view — простой объект.
private struct Probe: _Island {
  @MainActor func _makeView() -> AnyObject { ProbeView() }
  @MainActor func _updateView(_ view: AnyObject) {}
}
@MainActor private final class ProbeView {}

/// Доводка M3: остров в скролле под плашкой вне скролла — закрыт под ней (и скролл тоже), мимо — нет.
@Test @UIActor func isCoveredForAnIslandInsideAScroll() {
  let s = scene(ZStack {
    ScrollView { VStack { Probe().frame(height: 100); Rectangle(fill: .white).frame(height: 500) } }
    Rectangle(fill: .black).frame(width: 20, height: 20).onTapGesture {}
  })
  let isl = s.source.snapshot.islands
  #expect(isl.count == 1)
  #expect(s.source.isCovered(scroll: nil, island: isl[0].id, at: SIMD2(50, 50)) == true)
  #expect(s.source.isCovered(scroll: nil, island: isl[0].id, at: SIMD2(5, 5)) == false)
  #expect(s.source.isCovered(scroll: s.source.snapshot.scrolls[0].id, island: nil, at: SIMD2(50, 50)) == true)
}

private struct Toggle: View {
  var on: Bool
  var body: some View { Rectangle(fill: .white).onTapGesture {}.allowsHitTesting(on) }
}

/// Доводка M3: allowsHitTesting false → true → false — hit-op пропадает и возвращается.
@Test @UIActor func allowsHitTestingTogglesBack() {
  let s = scene(Toggle(on: false))
  #expect(s.source.snapshot.hits.isEmpty)
  s.setContent(Toggle(on: true)); s.commit()
  #expect(s.source.snapshot.hits.count == 1)
  s.setContent(Toggle(on: false)); s.commit()
  #expect(s.source.snapshot.hits.isEmpty)
}

/// Доводка M1: цель тапа под `.allowsHitTesting(false)` — не кнопка VoiceOver (активация — тап в центре — ушла бы цели
/// под ней); цель под ней — кнопка.
@Test @UIActor func aTapTargetWithoutHitTestingIsNotAnAccessibilityButton() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.enableAccessibility()
  s.setContent(ZStack {
    Rectangle(fill: .white).onTapGesture {}
    Rectangle(fill: .black).frame(width: 40, height: 40).onTapGesture {}.allowsHitTesting(false)
  })
  s.commit()
  let buttons = s.source.snapshot.accessibility.filter { $0.props.traits.contains(.button) }
  #expect(buttons.map(\.size) == [SIMD2(100, 100)])
}
