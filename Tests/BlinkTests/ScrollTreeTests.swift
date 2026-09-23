import Testing
@testable import Blink

@Test func rowHeightsPrefixSetAndIndex() {
  var h = RowHeights(count: 100_000, estimate: 44)
  #expect(h.total == 4_400_000 && h.prefix(0) == 0 && h.prefix(3) == 132)
  #expect(h.index(at: -5) == 0 && h.index(at: 43.9) == 0 && h.index(at: 44) == 1 && h.index(at: 1e9) == 99_999)
  h.set(0, 10); h.set(5, 100)
  #expect(h.prefix(1) == 10 && h.prefix(6) == 10 + 44 * 4 + 100 && h.total == 4_400_000 - 34 + 56)
  #expect(h.index(at: 9.99) == 0 && h.index(at: 10) == 1 && h.index(at: 10 + 44 * 4 + 99.9) == 5)
  h.resize(3)
  #expect(h.count == 3 && h.total == 10 + 88)
  h.resize(5)
  #expect(h.heights == [10, 44, 44, 44, 44] && h.total == 10 + 44 * 4)
}

/// index(at:) — последняя строка с prefix ≤ y (в том числе через строки нулевой высоты), зажатая в [0, count).
@Test func rowHeightsIndexMatchesLinearScan() {
  var h = RowHeights(count: 37, estimate: 3)
  for i in 0..<37 { h.set(i, Float(i % 5)) }
  for y in stride(from: -1.0, to: 80, by: 0.5) {
    var r = 0
    while r + 1 < 37 && h.prefix(r + 1) <= y { r += 1 }
    #expect(h.index(at: y) == r, "y = \(y)")
  }
}

@Test func scrollFillsConstraintsAndStacksContentAlongItsAxis() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let v = t.makeScroll(.vertical)
  t.appendChild(v, to: root)
  let a = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(50, 300), maxSize: SIMD2(50, 300)))
  let b = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(80, 500), maxSize: SIMD2(80, 500)))
  t.appendChild(a, to: v); t.appendChild(b, to: v)
  t.layout(root: root, constraints: .tight(SIMD2(100, 200)))
  #expect(t.frames[Int(v)].size == SIMD2(100, 200))                    // сам скролл — предложенное
  #expect(t.frames[Int(b)].origin == SIMD2(0, 300))                     // контент — стек по вертикали
  #expect(t.scroll(v).contentSize == SIMD2(80, 800) && t.scroll(v).axis == .vertical)

  var u = RenderTree()
  let r2 = u.makeNode(.zstack)
  let h = u.makeScroll(.horizontal)
  u.appendChild(h, to: r2)
  for _ in 0..<2 { u.appendChild(u.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(300, 40), maxSize: SIMD2(300, 40))), to: h) }
  u.layout(root: r2, constraints: .tight(SIMD2(100, 200)))
  #expect(u.scroll(h).contentSize == SIMD2(600, 40) && u.frames[Int(u.children(of: h)[1])].origin == SIMD2(300, 0))
}

@Test func scrollPayloadsGetUniqueIdsAndSlotsAreReused() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let a = t.makeScroll(.vertical), b = t.makeScroll(.horizontal)
  t.appendChild(a, to: root); t.appendChild(b, to: root)
  #expect(t.scroll(a).id != t.scroll(b).id && t.scroll(b).axis == .horizontal)
  let slotA = t.nodes[Int(a)].payload, idA = t.scroll(a).id
  t.removeSubtree(a)
  #expect(t.scrolls[Int(slotA)].node == RenderTree.none && t.freedScrollIDs == [idA])
  let c = t.makeScroll(.vertical)
  #expect(t.nodes[Int(c)].payload == slotA && t.scroll(c).id != idA && t.scroll(c).id != t.scroll(b).id)
}

@Test func scrollOffsetTracksDirectionAndBumpsPaintGenerationOnly() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  let g = t.paintGeneration
  t.setScrollOffset(s, SIMD2(0, 50))
  #expect(t.scroll(s).offset == SIMD2(0, 50) && t.scroll(s).direction == 1 && t.paintGeneration == g + 1 && !t.isDirty(root))
  t.setScrollOffset(s, SIMD2(0, 50))
  #expect(t.paintGeneration == g + 1)
  t.setScrollOffset(s, SIMD2(0, 20))
  #expect(t.scroll(s).direction == -1)
}

/// Скролл 100×200 с .list на 100k строк: построены строки 10..<13 (высоты 30/50/30), остальные — оценка 44.
@Test func listLaysOutWindowFromBaseAndMeasuresRows() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  let l = t.makeList(count: 100_000, estimate: 44)
  t.appendChild(s, to: root); t.appendChild(l, to: s)
  var rows: [Int32] = []
  for h: Float in [30, 50, 30] {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, h), maxSize: SIMD2(.infinity, h)))
    t.appendChild(r, to: l); rows.append(r)
  }
  t.setListWindow(l, first: 10, built: 3)
  t.layout(root: root, constraints: .tight(SIMD2(100, 200)))
  #expect(t.list(l).base == 440)                                        // 10 строк по оценке
  #expect(t.frames[Int(rows[0])] == Rect(x: 0, y: 0, width: 100, height: 30))
  #expect(t.frames[Int(rows[2])].origin.y == 80)
  #expect(t.list(l).heights.heights[11] == 50)
  #expect(t.frames[Int(l)].size == SIMD2(100, Float(4_400_000 - 44 * 3 + 110)))
  #expect(t.scroll(s).contentSize.y == t.frames[Int(l)].size.y)
}

/// 1000 строк по 10 pt, экран 200 pt = 20 строк. Окно: в покое экран + экран с каждой стороны; при движении —
/// 1.5 экрана вперёд, 0.5 назад.
@Test func listRangeFollowsOffsetAndPrefetchesAlongDirection() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  let l = t.makeList(count: 1000, estimate: 10)
  t.appendChild(s, to: root); t.appendChild(l, to: s)
  #expect(t.listRange(l) == 0..<1)                                      // до layout размер скролла 0: строка под offset
  t.layout(root: root, constraints: .tight(SIMD2(100, 200)))
  #expect(t.listRange(l) == 0..<41)                                     // [−200, 400]: сверху упёрлись в 0
  t.setScrollOffset(s, SIMD2(0, 1000))                                  // вниз: [900, 1500]
  #expect(t.listRange(l) == 90..<151)
  t.setScrollOffset(s, SIMD2(0, 600))                                   // вверх: [300, 900]
  #expect(t.listRange(l) == 30..<91)
  t.setScrollOffset(s, SIMD2(0, 9_900))                                 // конец списка
  #expect(t.listRange(l) == 980..<1000)
}

/// Пункт 6 фикс-волны: строки нулевой высоты не дают окну доехать до конца списка — потолок «не больше одной
/// строки на пункт диапазона» (extent + before + after). 1000 строк по 0pt, экран 100pt, в покое: before = after
/// = extent = 100 → потолок 100+100+100+1 = 301 строка, а не все 1000.
@Test func listRangeCapsWindowForZeroHeightRows() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  let l = t.makeList(count: 1000, estimate: 0)
  t.appendChild(s, to: root); t.appendChild(l, to: s)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  #expect(t.listRange(l) == 0..<301)
}

@Test func removingScrollFreesItsListPayload() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  let l = t.makeList(count: 50)
  t.appendChild(s, to: root); t.appendChild(l, to: s)
  let slot = t.nodes[Int(l)].payload
  t.removeSubtree(s)
  #expect(t.lists[Int(slot)].node == RenderTree.none && t.lists[Int(slot)].heights.count == 0)
  let m = t.makeList(count: 3)
  #expect(t.nodes[Int(m)].payload == slot && t.list(m).heights.count == 3)
}
