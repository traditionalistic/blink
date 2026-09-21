import Testing
@testable import Blink

@Test func textNodeTakesIntrinsicSizeAndWrapsWhenBounded() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let n = t.makeText(TextProps("one two three four five six", font: Font(size: 17)))
  t.appendChild(n, to: root)
  t.layout(root: root, constraints: .loose(SIMD2(1000, 1000)))
  let wide = t.frames[Int(n)].size
  #expect(wide.x > 50 && wide.y >= 17 && t.textCache.misses == 1)
  t.layout(root: root, constraints: .loose(SIMD2(wide.x / 2, 1000)))        // другие constraints → relayout, перенос
  let narrow = t.frames[Int(n)].size
  #expect(narrow.x <= wide.x / 2 && narrow.y > wide.y && t.textCache.misses == 2)
  t.layout(root: root, constraints: .loose(SIMD2(1000, 1000)))              // обратно: результат без переносов уже в кэше
  #expect(t.frames[Int(n)].size == wide && t.textCache.misses == 2)
  t.layout(root: root, constraints: .loose(SIMD2(wide.x / 2, 1000)))        // и точная ширина тоже
  #expect(t.frames[Int(n)].size == narrow && t.textCache.misses == 2)
}

@Test func textIsConstrainedByParent() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let n = t.makeText(TextProps("Hello", font: Font(size: 17)))
  t.appendChild(n, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(10, 10)))   // tight: текст не может быть больше 10×10
  #expect(t.frames[Int(n)].size == SIMD2(10, 10))
}

@Test func setTextInvalidatesLayoutOnlyWhenChanged() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let n = t.makeText(TextProps("a"))
  t.appendChild(n, to: root)
  t.layout(root: root, constraints: .loose(SIMD2(100, 100)))
  t.setText(n, TextProps("a"))
  #expect(!t.isDirty(n) && t.texts[Int(t.nodes[Int(n)].payload)].shaped != nil)
  t.setText(n, TextProps("ab"))
  #expect(t.isDirty(n) && t.texts[Int(t.nodes[Int(n)].payload)].shaped == nil)
}

@Test func textPayloadSlotIsReused() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let a = t.makeText(TextProps("a")); t.appendChild(a, to: root)
  let slot = t.nodes[Int(a)].payload
  t.removeSubtree(a)
  #expect(t.freeTexts == [slot])
  let b = t.makeText(TextProps("b"))
  #expect(t.nodes[Int(b)].payload == slot && t.texts.count == 1 && t.freeTexts.isEmpty)
}

@Test func textCacheSweepsStaleEntries() {
  var c = TextCache()
  c.highWater = 2
  _ = c.shaped(TextProps("a"), maxWidth: .infinity)
  _ = c.shaped(TextProps("b"), maxWidth: .infinity)
  for _ in 0..<300 { c.nextGeneration() }
  _ = c.shaped(TextProps("c"), maxWidth: .infinity)   // третья запись: count 3 > highWater → уборка на следующем поколении
  c.nextGeneration()
  #expect(c.entries.count == 1 && c.entries.keys.contains { $0.props.string == "c" })
}

@Test func textCacheServesBoundedWidthFromUnboundedResult() {
  var c = TextCache()
  let p = TextProps("Hi", font: Font(size: 17))
  let free = c.shaped(p, maxWidth: .infinity)
  let bounded = c.shaped(p, maxWidth: 500)
  #expect(free === bounded && c.misses == 1 && c.entries.count == 1)
}

@Test func imageNodeFillsConstraints() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let n = t.makeNode(.image)
  t.appendChild(n, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(30, 20)))
  #expect(t.frames[Int(n)].size == SIMD2(30, 20))
}
