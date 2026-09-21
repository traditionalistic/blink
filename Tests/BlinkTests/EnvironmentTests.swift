import Testing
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
  #expect(e.font == Font(size: 17, weight: 400) && e.foregroundColor == .white && e.layoutDirection == .leftToRight)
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
