import Testing
@testable import Blink

@Test func rectFillsBoundedAndShrinksToMinWhenUnbounded() {
  var t = RenderTree()
  let r = t.makeNode(.rect)
  t.layout(root: r, constraints: BoxConstraints(min: SIMD2(5, 5), max: SIMD2(100, .infinity)))
  #expect(t.frames[Int(r)] == Rect(x: 0, y: 0, width: 100, height: 5))
  #expect(t.nodes[Int(r)].flags == .laidOut && t.layoutCache[Int(r)].max.x == 100)
  let s = t.makeNode(.spacer)
  t.layout(root: s, constraints: BoxConstraints(min: SIMD2(3, 4), max: SIMD2(100, 100)))
  #expect(t.frames[Int(s)].size == SIMD2(3, 4))
}

@Test func paddingInsetsChildAndAddsToSize() {
  var t = RenderTree()
  let p = t.makeNode(.padding, layout: LayoutProps(padding: Insets(top: 1, leading: 2, bottom: 3, trailing: 4)))
  let child = t.makeNode(.rect)
  t.appendChild(child, to: p)
  t.layout(root: p, constraints: .loose(SIMD2(100, 50)))
  #expect(t.frames[Int(child)] == Rect(x: 2, y: 1, width: 94, height: 46))
  #expect(t.frames[Int(p)].size == SIMD2(100, 50))
  let empty = t.makeNode(.padding, layout: LayoutProps(padding: Insets(all: 3)))   // без ребёнка — только отступы
  t.layout(root: empty, constraints: .loose(SIMD2(100, 100)))
  #expect(t.frames[Int(empty)].size == SIMD2(6, 6))
}

@Test func frameFixedMaxAndParentClamp() {
  var t = RenderTree()
  let fixed = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(30, 20), maxSize: SIMD2(30, 20)))
  let child = t.makeNode(.rect)
  t.appendChild(child, to: fixed)
  t.layout(root: fixed, constraints: .loose(SIMD2(100, 100)))
  #expect(t.frames[Int(fixed)].size == SIMD2(30, 20) && t.frames[Int(child)] == Rect(x: 0, y: 0, width: 30, height: 20))

  let capped = t.makeNode(.frame, layout: LayoutProps(maxSize: SIMD2(40, .infinity)))
  let inner = t.makeNode(.rect)
  t.appendChild(inner, to: capped)
  t.layout(root: capped, constraints: .loose(SIMD2(100, 10)))
  #expect(t.frames[Int(capped)].size == SIMD2(40, 10))

  let tooBig = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(500, 500)))   // родитель не даёт больше 100
  t.layout(root: tooBig, constraints: .loose(SIMD2(100, 100)))
  #expect(t.frames[Int(tooBig)].size == SIMD2(100, 100))
}

@Test func zstackTakesUnionAndAlignsChildren() {
  var t = RenderTree()
  let z = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 1)))
  let big = t.makeNode(.frame, layout: LayoutProps(maxSize: SIMD2(40, 30)))
  let small = t.makeNode(.frame, layout: LayoutProps(maxSize: SIMD2(10, 10)))
  t.appendChild(big, to: z); t.appendChild(small, to: z)
  t.layout(root: z, constraints: .loose(SIMD2(100, 100)))
  #expect(t.frames[Int(z)].size == SIMD2(40, 30))
  #expect(t.frames[Int(big)].origin == .zero)
  #expect(t.frames[Int(small)] == Rect(x: 15, y: 20, width: 10, height: 10))   // центр по x, низ по y
  #expect(!t.isDirty(z) && !t.isDirty(small))
}

@Test func cleanSubtreeWithSameConstraintsIsSkipped() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let a = t.makeNode(.frame, layout: LayoutProps(maxSize: SIMD2(10, 10)))
  let b = t.makeNode(.frame, layout: LayoutProps(maxSize: SIMD2(20, 20)))
  t.appendChild(a, to: root); t.appendChild(b, to: root)
  t.layout(root: root, constraints: .loose(SIMD2(100, 100)))
  #expect(t.frames[Int(b)].size == SIMD2(20, 20) && !t.isDirty(root))

  t.frames[Int(b)].size = SIMD2(-1, -1)          // маркер: если layout зайдёт в b, он это перезапишет
  t.setLayout(a, LayoutProps(maxSize: SIMD2(15, 15)))
  t.layout(root: root, constraints: .loose(SIMD2(100, 100)))
  #expect(t.frames[Int(a)].size == SIMD2(15, 15))
  #expect(t.frames[Int(b)].size == SIMD2(-1, -1))   // b чистая, constraints те же → пропущена вместе с поддеревом
  #expect(!t.isDirty(root))

  t.layout(root: root, constraints: .loose(SIMD2(50, 50)))   // новые constraints → b пересчитана
  #expect(t.frames[Int(b)].size == SIMD2(20, 20))
}
