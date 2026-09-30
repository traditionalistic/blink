import Testing
import Observation
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), green = RGBA(r: 0, g: 1, b: 0)

private struct Tinted: View {
  @Environment(\.foregroundColor) private var color
  @Environment(\.font) private var font
  var body: some View { Rectangle(fill: color).frame(height: font.size) }
}

private struct Screen: View {
  var inner: RGBA
  var body: some View {
    VStack {
      Tinted()                                                     // default
      Tinted().environment(\.foregroundColor, red)
      VStack { Tinted() }.environment(\.foregroundColor, inner).environment(\.font, Font(size: 40))
    }
  }
}

@Test @UIActor func defaultsAreSane() {
  let e = EnvironmentValues()
  #expect(e.font == .body && e.font.textStyle == .body && e.font.size == 17 && e.foregroundColor == .white)
  #expect(e.layoutDirection == .leftToRight && e.dynamicTypeSize == .large && !e.accessibilityReduceMotion)
  #expect(!e.accessibilityReduceTransparency && !e.accessibilityDifferentiateWithoutColor)
}

@Test @UIActor func modifierScopesValuesToSubtreeAndRebuildReusesSlot() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  let rect = { (f: Int32) in r.tree.children(of: f)[0] }
  var slots: Int? = nil
  var modifierSlot: Int32? = nil
  for inner in [green, red, RGBA(r: 0, g: 0, b: 1)] {
    r.setRoot(Screen(inner: inner), under: root)
    let vs = r.tree.children(of: root)[0]
    let kids = r.tree.children(of: vs)                              // [frame, frame, vstack]
    #expect(r.tree.paint[Int(rect(kids[0]))].fill == .white && r.tree.layoutProps[Int(kids[0])].maxSize.y == 17)
    #expect(r.tree.paint[Int(rect(kids[1]))].fill == red)
    let innerFrame = r.tree.children(of: kids[2])[0]
    #expect(r.tree.paint[Int(rect(innerFrame))].fill == inner && r.tree.layoutProps[Int(innerFrame)].maxSize.y == 40)
    #expect(r.store.environments[0] == EnvironmentValues())         // модификаторы не портят слот 0 по умолчанию
    // Screen → VStack → TupleView → children[1]: элемент-обёртка .environment(\.foregroundColor, red) вокруг Tinted()
    let modifierElement = r.store.children(of: r.store.children(of: r.store.children(of: r.rootElement)[0])[0])[1]
    let box = r.store.boxes[Int(modifierElement)] as! EnvironmentBox
    if let slots { #expect(r.store.environments.count == slots) }   // слоты модификаторов переиспользованы
    if let modifierSlot { #expect(box.slot == modifierSlot) }       // тот же слот, не новый
    slots = r.store.environments.count
    modifierSlot = box.slot
  }
}

/// Task 5 review: точечный rebuild внутри .environment(...) не должен терять окружение поддерева.
private struct TintedStateful: View {
  @Environment(\.foregroundColor) private var color
  @State fileprivate var n = 0
  var body: some View { Rectangle(fill: color) }
}

@Test @UIActor func targetedRebuildInsideEnvironmentScopeKeepsEnvironment() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(TintedStateful().environment(\.foregroundColor, red), under: root)
  let element = r.store.children(of: r.rootElement)[0]              // TintedStateful под модификатором
  let envSlot = r.store.elements[Int(element)].env
  #expect(envSlot != 0)
  (r.store.boxes[Int(element)] as! ViewBox<TintedStateful>).view.n = 1
  r.store.markNeedsBuild(element)
  r.rebuildDirty()
  let rectElement = r.store.children(of: element)[0]
  let rectNode = r.store.elements[Int(rectElement)].node
  #expect(r.tree.paint[Int(rectNode)].fill == red)
  #expect(r.store.elements[Int(element)].env == envSlot)
}

/// Final review: смена окружения над Equatable-composite обязана перебить пропуск по равенству —
/// иначе @Environment-ссылки не перепривязываются, и смена темы/шрифта не меняет ничего.
private struct Themed: View, Equatable {
  var n: Int
  @Environment(\.foregroundColor) private var color
  /// == только по n: @Environment хранит класс-ref, синтезировать нечего. nonisolated — как у синтезированного.
  nonisolated static func == (a: Self, b: Self) -> Bool { a.n == b.n }
  var body: some View {
    BodyCounter.hit("Themed")
    return Rectangle(fill: color)
  }
}

@Test @UIActor func environmentChangeRebuildsEqualCompositeScope() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  let fill = { r.tree.paint[Int(r.tree.children(of: r.tree.children(of: root)[0])[0])].fill }
  let hits = { BodyCounter.counts["Themed", default: 0] }
  let base = hits()
  r.setRoot(VStack { Themed(n: 1) }.environment(\.foregroundColor, red), under: root)
  #expect(fill() == red && hits() == base + 1)
  r.setRoot(VStack { Themed(n: 1) }.environment(\.foregroundColor, green), under: root)
  #expect(fill() == green && hits() == base + 2)   // окружение изменилось → Equatable-пропуск запрещён
  r.setRoot(VStack { Themed(n: 1) }.environment(\.foregroundColor, green), under: root)
  #expect(fill() == green && hits() == base + 2)   // окружение то же → body не пересчитывается
}

/// Слот окружения удалённого модификатора уходит в freeEnvironments и переиспользуется следующим.
private struct Toggler: View {
  var on: Bool
  var body: some View {
    VStack {
      if on { Rectangle(fill: green).environment(\.foregroundColor, green) }
      else { Rectangle(fill: red) }
    }
  }
}

@Test @UIActor func removedEnvironmentSlotsAreReused() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  var counts: [Int] = []
  for _ in 0..<3 {
    r.setRoot(Toggler(on: true), under: root)
    counts.append(r.store.environments.count)
    r.setRoot(Toggler(on: false), under: root)   // ветка else → модификатор удалён вместе со слотом
  }
  #expect(counts == [2, 2, 2])                   // слот 0 (по умолчанию) + один слот модификатора на все циклы
  #expect(r.store.freeEnvironments.count == 1)
}

private struct MyKey: EnvironmentKey { static let defaultValue = 1 }
extension EnvironmentValues {
  fileprivate var my: Int { get { self[MyKey.self] } set { self[MyKey.self] = newValue } }
}
private final class Opaque: Sendable {}   // не Equatable
private struct OpaqueKey: EnvironmentKey { static let defaultValue = Opaque() }
extension EnvironmentValues {
  fileprivate var opaque: Opaque { get { self[OpaqueKey.self] } set { self[OpaqueKey.self] = newValue } }
}

private struct MyReader: View, Equatable {
  @Environment(\.my) private var my
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View { BodyCounter.hit("MyReader"); return Rectangle(fill: my == 5 ? red : green) }
}
private struct OpaqueReader: View, Equatable {
  @Environment(\.opaque) private var o
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View { BodyCounter.hit("OpaqueReader"); return Rectangle(fill: red) }
}

@Test @UIActor func customKeyDefaultAndOverride() {
  #expect(EnvironmentValues().my == 1)
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  let fill = { r.tree.paint[Int(r.tree.children(of: r.tree.children(of: root)[0])[0])].fill }
  r.setRoot(VStack { MyReader() }, under: root)
  #expect(fill() == green)
  r.setRoot(VStack { MyReader() }.environment(\.my, 5), under: root)
  #expect(fill() == red)
}

@Test @UIActor func customKeyChangeRebuildsReaderSameValueDoesNot() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  let hits = { BodyCounter.counts["MyReader", default: 0] }
  let base = hits()
  r.setRoot(VStack { MyReader() }.environment(\.my, 5), under: root)
  #expect(hits() == base + 1)
  r.setRoot(VStack { MyReader() }.environment(\.my, 6), under: root)
  #expect(hits() == base + 2)
  r.setRoot(VStack { MyReader() }.environment(\.my, 6), under: root)
  #expect(hits() == base + 2)
}

@Test @UIActor func nonEquatableCustomValueRebuildsEveryTime() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  let hits = { BodyCounter.counts["OpaqueReader", default: 0] }
  let base = hits()
  let o = Opaque()
  for i in 1...3 {
    r.setRoot(VStack { OpaqueReader() }.environment(\.opaque, o), under: root)
    #expect(hits() == base + i)
  }
}

// MARK: - Объекты окружения

@UIActor @Observable private final class Counter {
  var count = 0
  init(_ c: Int = 0) { count = c }
}

private struct ObjReader: View, Equatable {
  @Environment(Counter.self) private var model
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View { BodyCounter.hit("ObjReader"); return Text("\(model.count)") }
}
private struct ObjMid: View, Equatable {
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View { ObjReader() } }
private struct ObjTop: View, Equatable {
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View { ObjMid() } }
private struct MaybeReader: View {
  @Environment(Counter.self) private var model: Counter?
  var body: some View { Text(model.map { "\($0.count)" } ?? "nil") }
}

@UIActor private func envTexts(_ s: Scene) -> [String] {
  var out: [String] = []
  func walk(_ n: Int32) {
    if s.tree.nodes[Int(n)].kind == .text { out.append(s.tree.texts[Int(s.tree.nodes[Int(n)].payload)].props.string) }
    for c in s.tree.children(of: n) { walk(c) }
  }
  walk(s.root)
  return out
}

@Test @UIActor func objectReadThroughTwoComposites() {
  let m = Counter(3)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(ObjTop().environment(m)); s.commit()
  #expect(envTexts(s) == ["3"])
}

@Test @UIActor func objectWriteRebuildsReadingDescendant() {
  let m = Counter(1)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(ObjTop().environment(m)); s.commit()
  m.count = 7
  #expect(s.commit())
  #expect(envTexts(s) == ["7"])
}

@Test @UIActor func nestedObjectOfSameTypeShadows() {
  let a = Counter(1), b = Counter(2)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { ObjReader(); ObjReader().environment(b) }.environment(a)); s.commit()
  #expect(envTexts(s) == ["1", "2"])
}

@Test @UIActor func optionalObjectIsNilWithoutOne() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { MaybeReader(); MaybeReader().environment(Counter(4)) }); s.commit()
  #expect(envTexts(s) == ["nil", "4"])
}

@Test @UIActor func swappingObjectRebuildsSameInstanceDoesNot() {
  let a = Counter(1), b = Counter(2)
  let s = Scene(viewport: SIMD2(100, 100))
  let hits = { BodyCounter.counts["ObjReader", default: 0] }
  let base = hits()
  s.setContent(ObjTop().environment(a)); s.commit()
  #expect(hits() == base + 1)
  s.setContent(ObjTop().environment(a)); s.commit()
  #expect(hits() == base + 1)
  s.setContent(ObjTop().environment(b)); s.commit()
  #expect(hits() == base + 2 && envTexts(s) == ["2"])
}
