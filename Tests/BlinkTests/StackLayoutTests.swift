import Testing
@testable import Blink

private func fixed(_ t: inout RenderTree, _ w: Float, _ h: Float) -> Int32 {
  t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(w, h), maxSize: SIMD2(w, h)))
}

@Test func hstackPlacesInflexibleChildrenWithSpacing() {
  var t = RenderTree()
  let h = t.makeNode(.hstack, layout: LayoutProps(spacing: 4))
  let a = fixed(&t, 10, 5), b = fixed(&t, 20, 8)
  t.appendChild(a, to: h); t.appendChild(b, to: h)
  t.layout(root: h, constraints: .loose(SIMD2(100, 100)))
  #expect(t.frames[Int(h)].size == SIMD2(34, 8))                 // 10 + 4 + 20, cross = max
  #expect(t.frames[Int(a)] == Rect(x: 0, y: 0, width: 10, height: 5))
  #expect(t.frames[Int(b)] == Rect(x: 14, y: 0, width: 20, height: 8))
}

@Test func flexGrowSharesFreeSpaceAndFillsMainAxis() {
  var t = RenderTree()
  let h = t.makeNode(.hstack, layout: LayoutProps(spacing: 2))
  let a = fixed(&t, 10, 10)
  let g1 = t.makeNode(.rect, layout: LayoutProps(flexGrow: 1))
  let g3 = t.makeNode(.rect, layout: LayoutProps(flexGrow: 3))
  t.appendChild(a, to: h); t.appendChild(g1, to: h); t.appendChild(g3, to: h)
  t.layout(root: h, constraints: .loose(SIMD2(100, 20)))
  // free = 100 - 10 - 2*2 = 86 → g1 = 21.5, g3 = 64.5; rect по cross заполняет 20
  #expect(t.frames[Int(h)].size == SIMD2(100, 20))
  #expect(t.frames[Int(g1)] == Rect(x: 12, y: 0, width: 21.5, height: 20))
  #expect(t.frames[Int(g3)] == Rect(x: 35.5, y: 0, width: 64.5, height: 20))
}

@Test func vstackAlignsCrossAxisAndSpacerGrows() {
  var t = RenderTree()
  let v = t.makeNode(.vstack, layout: LayoutProps(alignment: SIMD2(1, 0)))   // trailing по x
  let a = fixed(&t, 10, 10)
  let sp = t.makeNode(.spacer, layout: LayoutProps(flexGrow: 1))
  let b = fixed(&t, 30, 10)
  t.appendChild(a, to: v); t.appendChild(sp, to: v); t.appendChild(b, to: v)
  t.layout(root: v, constraints: .loose(SIMD2(50, 100)))
  #expect(t.frames[Int(v)].size == SIMD2(30, 100))               // main заполнен из-за spacer, cross = самый широкий
  #expect(t.frames[Int(a)] == Rect(x: 20, y: 0, width: 10, height: 10))
  #expect(t.frames[Int(sp)] == Rect(x: 30, y: 10, width: 0, height: 80))
  #expect(t.frames[Int(b)] == Rect(x: 0, y: 90, width: 30, height: 10))
}

@Test func unboundedMainAxisGivesFlexChildrenNothing() {
  var t = RenderTree()
  let h = t.makeNode(.hstack)
  let a = fixed(&t, 10, 10)
  let g = t.makeNode(.rect, layout: LayoutProps(flexGrow: 1))
  t.appendChild(a, to: h); t.appendChild(g, to: h)
  t.layout(root: h, constraints: BoxConstraints(min: .zero, max: SIMD2(.infinity, 10)))
  #expect(t.frames[Int(h)].size == SIMD2(10, 10))
  #expect(t.frames[Int(g)] == Rect(x: 10, y: 0, width: 0, height: 10))
}

@Test func rectInsideStackWithUnboundedCrossGetsZeroCross() {
  // Модель Flutter: rect без frame в hstack внутри vstack имеет высоту 0 (cross не ограничен).
  var t = RenderTree()
  let v = t.makeNode(.vstack), h = t.makeNode(.hstack), r = t.makeNode(.rect, layout: LayoutProps(flexGrow: 1))
  t.appendChild(h, to: v); t.appendChild(r, to: h)
  t.layout(root: v, constraints: .tight(SIMD2(100, 100)))
  #expect(t.frames[Int(r)].size == SIMD2(100, 0))
}

@Test func changingSpacingRelayoutsOnlyThatRow() {
  var t = RenderTree()
  let v = t.makeNode(.vstack)
  var rows: [Int32] = []
  for _ in 0..<3 {
    let row = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 10), maxSize: SIMD2(.infinity, 10)))
    let h = t.makeNode(.hstack, layout: LayoutProps(spacing: 1))
    t.appendChild(row, to: v); t.appendChild(h, to: row)
    for _ in 0..<2 {
      let cell = t.makeNode(.rect, layout: LayoutProps(flexGrow: 1))
      t.appendChild(cell, to: h)
    }
    rows.append(h)
  }
  t.layout(root: v, constraints: .tight(SIMD2(101, 100)))
  let cell0 = t.nodes[Int(rows[0])].firstChild, cell2 = t.nodes[Int(rows[2])].firstChild
  #expect(t.frames[Int(cell0)].size == SIMD2(50, 10))
  #expect(t.frames[Int(rows[1])].origin == .zero && t.frames[Int(t.nodes[Int(rows[1])].parent)].origin == SIMD2(0, 10))

  t.frames[Int(cell2)].size = SIMD2(-1, -1)          // маркер пропуска
  t.setLayout(rows[0], LayoutProps(spacing: 3))
  t.layout(root: v, constraints: .tight(SIMD2(101, 100)))
  #expect(t.frames[Int(cell0)].size == SIMD2(49, 10))
  #expect(t.frames[Int(cell2)].size == SIMD2(-1, -1))
  #expect(!t.isDirty(v))
}
