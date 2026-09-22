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

/// Уборка ничего не нашла (все записи свежие) → highWater поднимается до 2× живых записей, иначе сцена
/// с тысячами живых лейблов пересобирала бы словарь каждый layout.
@Test func textCacheRaisesHighWaterWhenNothingIsStale() {
  var c = TextCache()
  let shaped = TextShaper.shape(TextProps("x"), maxWidth: .infinity)
  for i in 0..<5000 { c.entries[TextCache.Key(props: TextProps("\(i)"), width: .infinity)] = TextCache.Entry(shaped: shaped, used: 0) }
  c.nextGeneration()   // count 5000 > highWater 4096 → уборка, но удалять нечего
  #expect(c.entries.count == 5000 && c.highWater == 10000)
  c.nextGeneration()
  #expect(c.entries.count == 5000 && c.highWater == 10000)   // следующий layout уже не подметает
}

/// Пиковый экран поднял highWater, экран ушёл — count меньше highWater и по нему уборки не будет никогда.
/// Уборка обязана случиться по времени (раз в 240 поколений), а highWater — вернуться к базовому.
@Test func textCacheSweepsByTimeAfterPeakAndLowersHighWater() {
  var c = TextCache()
  let shaped = TextShaper.shape(TextProps("x"), maxWidth: .infinity)
  let live = (0..<10).map { TextCache.Key(props: TextProps("live \($0)"), width: .infinity) }
  for i in 0..<5000 { c.entries[TextCache.Key(props: TextProps("gone \(i)"), width: .infinity)] = TextCache.Entry(shaped: shaped, used: 0) }
  for k in live { c.entries[k] = TextCache.Entry(shaped: shaped, used: 0) }
  c.highWater = 12000   // след пикового экрана: count 5010 его никогда не перерастёт
  for _ in 0..<239 { c.nextGeneration() }
  for k in live { c.entries[k]!.used = c.generation }   // эти лейблы всё ещё на экране
  c.nextGeneration()                                    // поколение 240: периодическая уборка
  #expect(c.entries.count == 10 && c.highWater == TextCache.baseHighWater)
}
