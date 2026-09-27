import Testing
@testable import Blink

private typealias Item = FrameSnapshot.AccessibilityItem

private func box(_ w: Float, _ h: Float, paint: PaintProps = PaintProps(), in t: inout RenderTree) -> Int32 {
  t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(w, h), maxSize: SIMD2(w, h)), paint: paint)
}

private func snapshot(_ t: inout RenderTree, _ root: Int32, accessibility: Bool = true) -> FrameSnapshot {
  t.layout(root: root, constraints: .tight(SIMD2(100, 200)))
  var s = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 200), accessibility: accessibility, into: &s)
  return s
}

/// Столбец: текст «Hello», кнопка (frame с целью тапа) с текстом «OK» внутри, пустой текст.
private func column() -> (tree: RenderTree, root: Int32, hello: Int32, button: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let hello = t.makeText(TextProps("Hello"))
  let button = box(100, 40, paint: PaintProps(hitID: 7, hitMask: .tap), in: &t)
  let ok = t.makeText(TextProps("OK"))
  let empty = t.makeText(TextProps(""))
  t.appendChild(hello, to: root); t.appendChild(button, to: root); t.appendChild(ok, to: button); t.appendChild(empty, to: root)
  return (t, root, hello, button)
}

@Test func accessibilityIsEmptyUntilRequested() {
  let c = column()
  var t = c.tree
  #expect(snapshot(&t, c.root, accessibility: false).accessibility.isEmpty)
}

@Test func textsAndTapTargetsBecomeElementsInReadingOrder() {
  let c = column()
  var t = c.tree
  let s = snapshot(&t, c.root)
  #expect(s.accessibility.map(\.kind) == [.element, .element, .part])      // пустой текст — не элемент
  #expect(s.accessibility[0].props == AccessibilityProps(label: "Hello", traits: .staticText))
  #expect(s.accessibility[0].node == c.hello && s.accessibility[0].container == -1 && s.accessibility[0].owner == -1)
  #expect(s.accessibility[0].origin == SIMD2<Double>(t.frames[Int(c.hello)].origin))
  #expect(s.accessibility[0].size == t.frames[Int(c.hello)].size)
  #expect(s.accessibility[1].node == c.button && s.accessibility[1].props == AccessibilityProps(traits: .button))
  #expect(s.accessibility[2].owner == 1 && s.accessibility[2].props == AccessibilityProps(label: "OK"))   // у части нет staticText
  #expect(s.accessibility.map(\.target) == [0, 7, 0])                     // адресная активация: hitID цели тапа
  #expect(s.accessibility.map(\.end) == [1, 3, 3])                        // за поддеревом: у кнопки — за «OK»
  #expect(Item.resolve(s.accessibility).map(\.props) == [AccessibilityProps(label: "Hello", traits: .staticText),
                                                         AccessibilityProps(label: "OK", traits: .button)])
}

/// Нода модификатора: явная подпись заменяет подписи внутри (текст под ней не пишется); value и hint — первое
/// непустое; traits объединяются;
/// скрытая нода гасит поддерево вместе с целями тапа; снятый модификатор делает ноду прозрачной.
@Test func modifierNodesCombineAndHide() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let title = t.makeNode(.zstack)
  t.setAccessibility(title, AccessibilityProps(label: "Settings", traits: .header))
  let inner = t.makeNode(.zstack)
  t.setAccessibility(inner, AccessibilityProps(value: "on", hint: "toggles", traits: .selected))
  let text = t.makeText(TextProps("ignored"))
  let hidden = t.makeNode(.zstack)
  t.setAccessibility(hidden, AccessibilityProps(hidden: true))
  let secret = box(50, 20, paint: PaintProps(hitID: 9, hitMask: .tap), in: &t)
  let secretText = t.makeText(TextProps("secret"))
  t.appendChild(title, to: root); t.appendChild(inner, to: title); t.appendChild(text, to: inner)
  t.appendChild(hidden, to: root); t.appendChild(secret, to: hidden); t.appendChild(secretText, to: secret)
  let s = snapshot(&t, root)
  #expect(s.accessibility.map(\.kind) == [.element, .part])                // «ignored» — под явной подписью
  let r = Item.resolve(s.accessibility)
  #expect(r.count == 1 && r[0].node == title)
  #expect(r[0].props == AccessibilityProps(label: "Settings", value: "on", hint: "toggles", traits: [.header, .selected]))
  let g = t.paintGeneration
  t.setAccessibility(title, nil)
  #expect(t.paintGeneration > g && t.nodes[Int(title)].payload == RenderTree.none)
  #expect(Item.resolve(snapshot(&t, root).accessibility).map(\.props) == [AccessibilityProps(label: "ignored", value: "on",
                                                                                              hint: "toggles", traits: .selected)])
  t.setAccessibility(inner, AccessibilityProps(value: "on", hint: "toggles", traits: .selected))   // то же — no-op
  #expect(t.paintGeneration == g + 1)
}

/// Скролл — контейнер: запись .scroll лежит в контейнере сцены, элементы его контента — в координатах контента и
/// не двигаются от смещения.
@Test func scrollContentIsItsOwnContainer() throws {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let header = box(100, 50, in: &t)
  let s = t.makeScroll(.vertical)
  t.appendChild(header, to: root); t.appendChild(s, to: root)
  var rows: [Int32] = []
  for k in 0..<40 {
    let row = box(100, 30, paint: PaintProps(hitID: UInt32(k + 1), hitMask: .tap), in: &t)
    t.appendChild(row, to: s); rows.append(row)
  }
  t.setScrollOffset(s, SIMD2(0, 600))
  let a = snapshot(&t, root)
  let container = try #require(a.accessibility.first)
  #expect(container.kind == .scroll && container.container == -1 && container.index == 0 && container.node == s)
  #expect(container.origin == SIMD2(0, 50))
  let row20 = try #require(a.accessibility.first { $0.node == rows[20] })
  #expect(row20.kind == .element && row20.container == 0 && row20.origin == SIMD2(0, 600))   // 20 × 30 pt от начала контента
  t.setScrollOffset(s, SIMD2(0, 700))
  #expect(snapshot(&t, root).accessibility.first { $0.node == rows[20] }?.origin == SIMD2(0, 600))
}

/// List: op-кадры строк отсчитаны от base окна, запись accessibility — в координатах контента (base + y в окне).
@Test func listRowsUseContentCoordinates() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  let l = t.makeList(count: 100_000, estimate: 44)
  t.appendChild(s, to: root); t.appendChild(l, to: s)
  var rows: [Int32] = []
  for k in 0..<3 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 30), maxSize: SIMD2(.infinity, 30)),
                       paint: PaintProps(hitID: UInt32(k + 1), hitMask: .tap))
    t.appendChild(r, to: l); rows.append(r)
  }
  t.setListWindow(l, first: 10, built: 3)
  t.setScrollOffset(s, SIMD2(0, 450))
  let snap = snapshot(&t, root)
  #expect(rows.map { r in snap.accessibility.first { $0.node == r }?.origin } == [SIMD2(0, 440), SIMD2(0, 470), SIMD2(0, 500)])
  #expect(snap.accessibility.allSatisfy { $0.kind == .scroll || $0.container == 0 })
}
