# RenderTree + Layout Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** SoA-дерево нод с flex layout по модели Flutter, dirty tracking с кэшем constraints, сборка `FrameSnapshot` с culling, мост UIActor → render thread поверх `FrameSource` из подпроекта 1, демо 2k нод с relayout каждый кадр, бенчмарк и assert «0 malloc за кадр».

**Architecture:** Чистые стадии над value-типами: `RenderTree.layout(root:constraints:)` пишет `frames` и снимает dirty-флаги, `SnapshotBuilder.build` собирает `FrameSnapshot` (абсолютные frames, clip, opacity, только видимое), `DisplayListBuilder.build` превращает snapshot в `DisplayList` на render thread. Побочные эффекты только в `Scene` (`@UIActor`: время, publish), `SnapshotSource` (Mutex) и демо. Ноды — индексы `Int32` в параллельных `ContiguousArray`, дети — связный список, свободные слоты — free list. После прогрева кадр не аллоцирует: рабочие массивы `removeAll(keepingCapacity:)`, два snapshot'а по очереди, чтобы запись никогда не шла в буфер, который держит render thread.

**Tech Stack:** Swift 6 (strict concurrency), SwiftPM, Swift Testing, XCTest (бенчмарки и assert 0 malloc), `Synchronization.Mutex`, `DispatchSerialQueue` как executor `UIActor`, хук libmalloc `malloc_logger` для счётчика аллокаций (найден через `dlsym`, спайк подтвердил: 0 на прогретом массиве, 17 на растущем), xcodegen для демо.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (разделы 2, 3, 4, 5, 12, 13.2). Подпроект 1 (renderer core) уже в `main`: `DisplayList`, `BatchBuilder`, `Renderer`, `FrameLoop`, `FrameSource`, `FrameStats`, `Signposts`.

## Global Constraints

- Платформа продукта: iOS 18+. macOS 15 в `Package.swift` только чтобы гонять тесты на Mac; никакого AppKit-кода.
- Swift 6, strict concurrency (`swiftLanguageModes: [.v6]`). Дерево живёт на `UIActor` (`@globalActor`), render thread никогда не трогает дерево, `UIActor` никогда не трогает Metal (спек §3). Классы с состоянием render thread помечаются `@unchecked Sendable` с комментарием, какой тред владеет.
- Чистота (спек §2): `RenderTree.layout`, `SnapshotBuilder.build`, `DisplayListBuilder.build` — чистые функции над value-типами (`inout` разрешён). Время, Mutex, publish — только в `Scene`, `SnapshotSource`, демо.
- Данные (спек §4): SoA `ContiguousArray`, индексы `Int32`, `RenderTree.none == -1`, дети через `firstChild/lastChild/nextSibling`, free list без compaction. Никаких классов на ноду, никаких `any`, замыканий и `Sequence`-обёрток в горячих циклах — только `while child != RenderTree.none` по индексам.
- Ноль аллокаций в горячем цикле после прогрева (спек §4, §12): рабочие массивы `removeAll(keepingCapacity: true)`; во время мутации массива дерева не держать вторую ссылку на него (COW); `Task 8` проверяет это счётчиком malloc и падает при > 0.
- Layout (спек §5): один проход сверху вниз `layout(constraints) -> size`, `BoxConstraints` min/max по осям, кэш «constraints не изменились и нода не dirty → поддерево пропускается». Двухпроходных решателей нет.
- Бюджет (спек §1): UIActor build + layout + snapshot ≤ 4 мс. Цели этого плана на устройстве (iPhone 15 Pro и новее): relayout 40 рядов × 50 ячеек ≤ 1.0 мс, snapshot 2k ≤ 0.5 мс, snapshot → DisplayList + батчи 2k ≤ 0.5 мс. На Mac бенчи только печатают.
- Команды (схема называется `Blink`, не `Blink-Package`):
  - `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`
  - `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`
  - `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|passed|failed|error"`
  - Swift Testing гоняет тесты параллельно: `MallocCounter` используется только из XCTest (`BlinkBenchmarks`), где тесты последовательны.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"` — трейлер отдельным абзацем, не в subject.
- Стиль: doc-комментарии по-русски, как в подпроекте 1. Осознанные потолки помечаются `ponytail:` с апгрейд-путём.

## Решения по спеку (зафиксировано до исполнения)

1. `frames` — `Rect` на `Float` (16 байт), не `CGRect` (Double, 32 байта, CoreGraphics). Совпадает с `RectInstance`; в `CGRect` конвертируем на границе с UIKit (острова и accessibility, подпроект 7).
2. `transforms: ContiguousArray<simd_float3x3>` не заводится: во v1 нет ни одного читателя (рендер только axis-aligned, анимации меняют paint/layout, спек §9). Появится с подпроектом 6, если понадобится.
3. Флаги ноды: `needsLayout`, `hasDirtyDescendant`, `laidOut`. `needsBuild` живёт в `ElementStore` (подпроект 3). Per-node `needsPaint` заменён счётчиком `RenderTree.paintGeneration`: snapshot v1 пересобирается целиком, потребителя per-node флага нет; инкрементальный snapshot по dirty-диапазонам — v2 (спек §6).
4. `UIActor` — `@globalActor` на `DispatchSerialQueue(qos: .userInteractive)`, а не свой тред с time-constraint policy: платформа даёт executor бесплатно (спайк: задачи идут на очереди `dev.blink.ui` с QoS 33). Выделенный тред — когда signposts покажут задержки планирования.
5. Горячие циклы — обычная индексация, без `withUnsafeMutableBufferPointer` (спек §4 разрешает как оптимизацию): Task 8 фиксирует числа; pointer-версия только если relayout 2k на устройстве > 1 мс.
6. Тик UIActor в демо — цикл на `Task.sleep`; планировщик кадров по vsync и коалесцирование мутаций — подпроект 3.
7. `ClipRect` из подпроекта 1 переименовывается в `Rect`: один тип прямоугольника на layout, snapshot и scissor.
8. Стек по main-оси: без flex-детей — сумма детей + spacing; с flex-детьми и конечным max — заполняет max. Неограниченный main при flex-детях: свободного места нет, flex-дети получают 0. Лист `rect` заполняет ограниченные constraints и сжимается до min при неограниченных (как Flutter `SizedBox.expand`). Frame принуждает ребёнка (Flutter `ConstrainedBox`), выравнивания у frame нет.
9. `Padding` и `Frame` раскладывают только `firstChild`; лишние дети игнорируются (assert в Debug не ставим: реконсиляция подпроекта 3 гарантирует одного ребёнка).

## Отложено (не в этом плане)

Инкрементальный snapshot; compaction free list; `prevSibling` (O(1) удаление); relayout boundary (Flutter); `layoutDirection` (Environment, подпроект 3); scroll-узлы и offsets в snapshot, hit-test (подпроект 5); replay-тест по записанным входам (спек §12) — подпроект 3, когда появятся входы (state-мутации); quad-op в snapshot и intrinsic size текста/картинок (подпроект 4); COW при чтении `stats` (та же история, что у `FrameLoop.stats`: оверлей читает 4 раза в секунду → одна COW-копия на следующем `record()`; тесты 0 malloc `stats` не читают). Из подпроекта 1 остаются: переиспользование слотов `TextureTable` при кадрах в полёте (подпроект 4), `.present` не записывается, `FrameLoop.start()` после `stop()`.

## File Structure

```
Sources/Blink/
  Core/Rect.swift                 Rect (бывший ClipRect): origin/size, intersection, intersects, offset
  Render/FrameSource.swift        протокол FrameSource без UIKit-гейта (вынесен из FrameLoop.swift)
  Render/SnapshotSource.swift     FrameSource поверх Mutex<FrameSnapshot>: пропуск кадра по generation
  Tree/Props.swift                Insets, BoxConstraints, LayoutProps, PaintProps
  Tree/RenderTree.swift           Node, NodeKind, NodeFlags, RenderTree: alloc/free/link, dirty marking, set*
  Tree/Layout.swift               extension RenderTree: layout(root:constraints:) — rect, spacer, padding, frame, zstack, hstack, vstack
  Tree/FrameSnapshot.swift        FrameSnapshot + SnapshotBuilder: абсолютные frames, clip, opacity, culling
  Tree/DisplayListBuilder.swift   FrameSnapshot -> DisplayList (тень, заливка, бордер, clip)
  Tree/UIActor.swift              @globalActor UIActor на DispatchSerialQueue
  Tree/Scene.swift                @UIActor Scene: дерево + viewport + commit() -> SnapshotSource, FrameStats
Tests/BlinkTests/
  RectTests.swift
  RenderTreeTests.swift
  LayoutTests.swift               листья, padding, frame, zstack, кэш
  StackLayoutTests.swift          hstack/vstack flex
  SnapshotTests.swift
  DisplayListBuilderTests.swift   + SnapshotSource
  TreePixelTests.swift            дерево -> Renderer, проверка пикселей
  SceneTests.swift                UIActor + Scene.commit
Tests/BlinkBenchmarks/
  MallocCounter.swift             счётчик malloc через malloc_logger (только текущий тред)
  TreeBenchmark.swift             layout/snapshot/display list 2k, 0 malloc за кадр
Demo/Sources/
  TreeDemo.swift                  сцена 40×50 с relayout каждый кадр на UIActor
  AppDelegate.swift               (modify) оверлей layout/snapshot/encode, двойной тап переключает сцены
```

---

### Task 1: `Rect` вместо `ClipRect`, `FrameSource` без UIKit-гейта

**Files:**
- Create: `Sources/Blink/Core/Rect.swift`
- Create: `Sources/Blink/Render/FrameSource.swift`
- Modify: `Sources/Blink/Render/DisplayList.swift` (удалить `ClipRect`, `ClipRect` → `Rect`)
- Modify: `Sources/Blink/Render/BatchBuilder.swift`, `Sources/Blink/Render/FrameLoop.swift`
- Modify: `Tests/BlinkTests/DisplayListTests.swift`, `Tests/BlinkTests/BatchBuilderTests.swift`, `Tests/BlinkTests/RendererPixelTests.swift` (только замена имени)
- Create: `Tests/BlinkTests/RectTests.swift`

**Interfaces:**
- Consumes: `ClipRect` (поля `x, y, width, height`, `.infinite`, `isEmpty`, `maxX`, `maxY`, `intersection`), `FrameSource` внутри `#if canImport(UIKit)` в `FrameLoop.swift` (строки 6–11).
- Produces: `Rect` с теми же членами плюс `origin: SIMD2<Float>`, `size: SIMD2<Float>`, `init(origin:size:)`, `.zero`, `intersects(_:)`, `offset(by:)`. `FrameSource` доступен на macOS (нужен `SnapshotSource` в Task 6 и его тесты на Mac).

- [ ] **Step 1: Failing test**

`Tests/BlinkTests/RectTests.swift`:
```swift
import Testing
@testable import Blink

@Test func rectIntersectionAndEmptiness() {
  let a = Rect(x: 0, y: 0, width: 10, height: 10)
  #expect(a.intersection(Rect(x: 5, y: 5, width: 10, height: 10)) == Rect(x: 5, y: 5, width: 5, height: 5))
  #expect(a.intersection(Rect(x: 20, y: 20, width: 1, height: 1)).isEmpty)
  #expect(a.intersects(Rect(x: 9, y: 9, width: 1, height: 1)))
  #expect(!a.intersects(Rect(x: 10, y: 0, width: 1, height: 1)))   // касание ребром — не пересечение
  #expect(!a.intersects(Rect(x: 5, y: 5, width: 0, height: 5)))    // нулевая ширина
  #expect(a.intersection(.infinite) == a)
}

@Test func rectOffsetAndAccessors() {
  let r = Rect(x: 1, y: 2, width: 3, height: 4).offset(by: SIMD2(10, 20))
  #expect(r == Rect(origin: SIMD2(11, 22), size: SIMD2(3, 4)))
  #expect(r.maxX == 14 && r.maxY == 26 && r.width == 3 && r.height == 4 && r.x == 11 && r.y == 22)
  #expect(Rect.zero.isEmpty)
}
```

- [ ] **Step 2: Run, expect compile failure "cannot find 'Rect' in scope"**

Run: `TEST`

- [ ] **Step 3: Rect.swift, переименование, FrameSource.swift**

`Sources/Blink/Core/Rect.swift`:
```swift
/// Прямоугольник в points. Один тип на layout (frames), snapshot и scissor.
@frozen public struct Rect: Hashable, Sendable {
  public var origin: SIMD2<Float>
  public var size: SIMD2<Float>

  public init(origin: SIMD2<Float>, size: SIMD2<Float>) { self.origin = origin; self.size = size }
  public init(x: Float, y: Float, width: Float, height: Float) {
    origin = SIMD2(x, y); size = SIMD2(width, height)
  }

  public static let zero = Rect(origin: .zero, size: .zero)
  public static let infinite = Rect(x: -1e9, y: -1e9, width: 2e9, height: 2e9)

  @inlinable public var x: Float { origin.x }
  @inlinable public var y: Float { origin.y }
  @inlinable public var width: Float { size.x }
  @inlinable public var height: Float { size.y }
  @inlinable public var maxX: Float { origin.x + size.x }
  @inlinable public var maxY: Float { origin.y + size.y }
  @inlinable public var isEmpty: Bool { size.x <= 0 || size.y <= 0 }

  @inlinable public func intersection(_ o: Rect) -> Rect {
    let lo = pointwiseMax(origin, o.origin)
    let hi = pointwiseMin(origin + size, o.origin + o.size)
    return Rect(origin: lo, size: pointwiseMax(hi - lo, .zero))
  }
  @inlinable public func intersects(_ o: Rect) -> Bool { !intersection(o).isEmpty }
  @inlinable public func offset(by d: SIMD2<Float>) -> Rect { Rect(origin: origin + d, size: size) }
}
```

В `Sources/Blink/Render/DisplayList.swift` удалить целиком `@frozen public struct ClipRect { ... }` (первые ~17 строк после `import simd`). Затем переименование во всех файлах, где встречается (`ClipRect` нигде не является частью другого идентификатора, BSD sed без `\b`):
```bash
grep -rl ClipRect Sources Tests | xargs sed -i '' 's/ClipRect/Rect/g'
grep -rn ClipRect Sources Tests Demo/Sources   # должно быть пусто
```

`Sources/Blink/Render/FrameSource.swift`:
```swift
/// Поставщик кадров для FrameLoop. Вызывается на render thread.
public protocol FrameSource: AnyObject, Sendable {
  /// Render thread. Заполнить `frame` и вернуть true, либо вернуть false, чтобы пропустить кадр
  /// (на экране остаётся предыдущий).
  func nextFrame(into frame: inout FrameBatches, targetTime: Double) -> Bool
  var clearColor: RGBA { get }
}
```
Из `Sources/Blink/Render/FrameLoop.swift` удалить объявление `public protocol FrameSource { ... }` (оно остаётся только в новом файле).

- [ ] **Step 4: Run, expect PASS (все тесты, включая старые DisplayListTests/BatchBuilderTests/RendererPixelTests с новым именем)**

Run: `TEST`, затем `TEST-IOS` (FrameLoop/HostView собираются только под UIKit).

- [ ] **Step 5: Commit** `refactor: Rect replaces ClipRect, FrameSource without UIKit gate`

---

### Task 2: RenderTree: ноды, props, dirty tracking

**Files:**
- Create: `Sources/Blink/Tree/Props.swift`
- Create: `Sources/Blink/Tree/RenderTree.swift`
- Create: `Tests/BlinkTests/RenderTreeTests.swift`

**Interfaces:**
- Consumes: `Rect` (Task 1), `RGBA` (`Sources/Blink/Render/Instances.swift`: `r, g, b, a: Float`, `.white`, `.black`, `.clear`, `.simd`).
- Produces: `Insets`, `BoxConstraints` (`min/max: SIMD2<Float>`, `tight`, `loose`, `unbounded`, `constrain`, `biggest`, `enforcing(min:max:)`, `hasBoundedWidth/Height`), `LayoutProps`, `PaintProps` (`isVisible`, `hasFill`, `hasShadow`), `NodeKind`, `NodeFlags`, `Node`, `RenderTree` с `none`, массивами `nodes/layout/paint/frames/layoutCache/freeList` (`public internal(set)`), `paintGeneration`, `count`, `makeNode(_:layout:paint:) -> Int32`, `appendChild(_:to:)`, `removeSubtree(_:)`, `markNeedsLayout(_:)`, `isDirty(_:)`, `setLayout(_:_:)`, `setPaint(_:_:)`, `children(of:) -> [Int32]`.

- [ ] **Step 1: Failing test**

`Tests/BlinkTests/RenderTreeTests.swift`:
```swift
import Testing
@testable import Blink

@Test func makeNodeAndAppendChildLinkSiblings() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let a = t.makeNode(.rect), b = t.makeNode(.rect), c = t.makeNode(.rect)
  t.appendChild(a, to: root); t.appendChild(b, to: root); t.appendChild(c, to: root)
  #expect(t.children(of: root) == [a, b, c])
  #expect(t.nodes[Int(root)].firstChild == a && t.nodes[Int(root)].lastChild == c)
  #expect(t.nodes[Int(b)].parent == root && t.nodes[Int(c)].nextSibling == RenderTree.none)
  #expect(t.count == 4)
  #expect(t.isDirty(root) && t.isDirty(a))   // новые ноды и их предки грязные
}

@Test func removeSubtreeFreesSlotsAndReusesThem() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let a = t.makeNode(.rect), mid = t.makeNode(.hstack), c = t.makeNode(.rect)
  let inner = t.makeNode(.rect)
  t.appendChild(a, to: root); t.appendChild(mid, to: root); t.appendChild(c, to: root)
  t.appendChild(inner, to: mid)
  t.removeSubtree(mid)
  #expect(t.children(of: root) == [a, c])
  #expect(t.nodes[Int(root)].lastChild == c)
  #expect(t.nodes[Int(mid)].kind == .free && t.nodes[Int(inner)].kind == .free)
  #expect(t.freeList == [inner, mid] && t.count == 3)   // дети освобождаются раньше родителя
  let reused = t.makeNode(.rect)
  #expect(reused == mid && t.freeList == [inner])         // LIFO
  #expect(t.nodes[Int(reused)] == Node(kind: .rect))
  t.removeSubtree(c)                                       // удаление последнего ребёнка двигает lastChild назад
  #expect(t.nodes[Int(root)].lastChild == a && t.children(of: root) == [a])
}

@Test func markNeedsLayoutPropagatesAndStopsAtMarkedAncestor() {
  var t = RenderTree()
  let root = t.makeNode(.vstack), mid = t.makeNode(.hstack), leaf = t.makeNode(.rect), other = t.makeNode(.rect)
  t.appendChild(mid, to: root); t.appendChild(leaf, to: mid); t.appendChild(other, to: root)
  for i in [root, mid, leaf, other] { t.nodes[Int(i)].flags = .laidOut }   // как после layout
  t.markNeedsLayout(leaf)
  #expect(t.nodes[Int(leaf)].flags == [.laidOut, .needsLayout])
  #expect(t.nodes[Int(mid)].flags == [.laidOut, .hasDirtyDescendant])
  #expect(t.nodes[Int(root)].flags == [.laidOut, .hasDirtyDescendant])
  #expect(t.nodes[Int(other)].flags == .laidOut)
  #expect(t.isDirty(root) && !t.isDirty(other))
  // Ранняя остановка: предок с hasDirtyDescendant уже обеспечил путь до корня.
  t.nodes[Int(root)].flags = .laidOut
  t.markNeedsLayout(leaf)
  #expect(t.nodes[Int(root)].flags == .laidOut)
}

@Test func setLayoutAndSetPaintOnlyDirtyOnChange() {
  var t = RenderTree()
  let n = t.makeNode(.rect, layout: LayoutProps(flexGrow: 1), paint: PaintProps(fill: .white))
  t.nodes[Int(n)].flags = .laidOut
  t.setLayout(n, LayoutProps(flexGrow: 1))
  #expect(!t.isDirty(n))
  t.setLayout(n, LayoutProps(flexGrow: 2))
  #expect(t.isDirty(n) && t.layout[Int(n)].flexGrow == 2)

  t.nodes[Int(n)].flags = .laidOut
  let g = t.paintGeneration
  t.setPaint(n, PaintProps(fill: .white))
  #expect(t.paintGeneration == g)
  t.setPaint(n, PaintProps(fill: .black))
  #expect(t.paintGeneration == g + 1 && t.paint[Int(n)].fill == .black)
  #expect(!t.isDirty(n))   // paint не трогает layout-флаги
}

@Test func boxConstraintsAndPaintHelpers() {
  let c = BoxConstraints(min: SIMD2(10, 0), max: SIMD2(100, .infinity))
  #expect(c.constrain(SIMD2(5, 5)) == SIMD2(10, 5))
  #expect(c.constrain(SIMD2(500, 500)) == SIMD2(100, 500))
  #expect(c.biggest == SIMD2(100, 0))
  #expect(c.hasBoundedWidth && !c.hasBoundedHeight)
  #expect(c.enforcing(min: SIMD2(50, 20), max: SIMD2(200, 30)) == BoxConstraints(min: SIMD2(50, 20), max: SIMD2(100, 30)))
  #expect(c.enforcing(min: .zero, max: SIMD2(.infinity, .infinity)) == c)
  #expect(BoxConstraints.tight(SIMD2(3, 4)) == BoxConstraints(min: SIMD2(3, 4), max: SIMD2(3, 4)))
  #expect(BoxConstraints.loose(SIMD2(3, 4)) == BoxConstraints(min: .zero, max: SIMD2(3, 4)))
  #expect(Insets(top: 1, leading: 2, bottom: 3, trailing: 4).horizontal == 6 && Insets(all: 2).vertical == 4)
  #expect(!PaintProps().isVisible && PaintProps(fill: .white).isVisible)
  #expect(PaintProps(fill2: .white, gradientAxis: 1).hasFill && !PaintProps(fill2: .white).hasFill)
  #expect(PaintProps(borderColor: .white, borderWidth: 1).hasFill && !PaintProps(borderColor: .white).hasFill)
  #expect(PaintProps(shadowColor: .black, shadowBlur: 2).hasShadow && !PaintProps(shadowColor: .black).hasShadow)
}
```
- [ ] **Step 2: Run, expect compile failure "cannot find 'RenderTree' in scope"**

Run: `TEST`

- [ ] **Step 3: Props.swift**

`Sources/Blink/Tree/Props.swift`:
```swift
@frozen public struct Insets: Equatable, Sendable {
  public var top: Float, leading: Float, bottom: Float, trailing: Float
  public init(top: Float = 0, leading: Float = 0, bottom: Float = 0, trailing: Float = 0) {
    self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing
  }
  public init(all v: Float) { self.init(top: v, leading: v, bottom: v, trailing: v) }
  public static let zero = Insets()
  @inlinable public var horizontal: Float { leading + trailing }
  @inlinable public var vertical: Float { top + bottom }
}

/// Модель Flutter: min ≤ размер ≤ max по каждой оси; max может быть .infinity.
@frozen public struct BoxConstraints: Equatable, Sendable {
  public var min: SIMD2<Float>
  public var max: SIMD2<Float>
  public init(min: SIMD2<Float> = .zero, max: SIMD2<Float> = SIMD2(.infinity, .infinity)) { self.min = min; self.max = max }
  public static func tight(_ s: SIMD2<Float>) -> BoxConstraints { BoxConstraints(min: s, max: s) }
  public static func loose(_ s: SIMD2<Float>) -> BoxConstraints { BoxConstraints(min: .zero, max: s) }
  public static let unbounded = BoxConstraints()
  @inlinable public var hasBoundedWidth: Bool { max.x.isFinite }
  @inlinable public var hasBoundedHeight: Bool { max.y.isFinite }
  /// Ближайший к `s` размер внутри [min, max].
  @inlinable public func constrain(_ s: SIMD2<Float>) -> SIMD2<Float> { pointwiseMin(pointwiseMax(s, min), max) }
  /// «Заполнить»: max там, где он конечен, иначе min. Так ведут себя rect и frame без ребёнка.
  @inlinable public var biggest: SIMD2<Float> { SIMD2(hasBoundedWidth ? max.x : min.x, hasBoundedHeight ? max.y : min.y) }
  /// Constraints ребёнка у frame: его [lo, hi], зажатые в наш диапазон (Flutter `enforce`). Родитель всегда побеждает.
  @inlinable public func enforcing(min lo: SIMD2<Float>, max hi: SIMD2<Float>) -> BoxConstraints {
    BoxConstraints(min: constrain(lo), max: constrain(hi))
  }
}

/// 48 байт. Какие поля читает какой kind — см. Layout.swift; остальные игнорируются.
@frozen public struct LayoutProps: Equatable, Sendable {
  public var minSize: SIMD2<Float>      // frame: нижняя граница собственных constraints
  public var maxSize: SIMD2<Float>      // frame: верхняя граница (.infinity = нет)
  public var alignment: SIMD2<Float>    // zstack: обе оси; hstack/vstack: cross-ось. 0 leading/top, 0.5 center, 1 trailing/bottom
  public var padding: Insets            // padding
  public var spacing: Float             // hstack/vstack
  public var flexGrow: Float            // ребёнок hstack/vstack: доля свободного места по main-оси
  public init(minSize: SIMD2<Float> = .zero, maxSize: SIMD2<Float> = SIMD2(.infinity, .infinity),
              alignment: SIMD2<Float> = .zero, padding: Insets = .zero, spacing: Float = 0, flexGrow: Float = 0) {
    self.minSize = minSize; self.maxSize = maxSize; self.alignment = alignment
    self.padding = padding; self.spacing = spacing; self.flexGrow = flexGrow
  }
}

/// Paint-свойства ноды. Любая нода (и контейнер) рисует свой rect, если isVisible.
@frozen public struct PaintProps: Equatable, Sendable {
  public var radii: SIMD4<Float>        // tl, tr, br, bl
  public var fill: RGBA
  public var fill2: RGBA                // конец градиента, если gradientAxis != 0
  public var borderColor: RGBA
  public var shadowColor: RGBA
  public var shadowOffset: SIMD2<Float>
  public var borderWidth: Float
  public var shadowBlur: Float          // > 0 включает тень
  public var opacity: Float             // умножается на альфу примитивов поддерева (спек §6, v1)
  public var gradientAxis: UInt8        // 0 нет, 1 горизонтально, 2 вертикально
  public var clipsChildren: Bool        // scissor по собственному frame для поддерева
  public init(fill: RGBA = .clear, fill2: RGBA = .clear, gradientAxis: UInt8 = 0, radii: SIMD4<Float> = .zero,
              borderColor: RGBA = .clear, borderWidth: Float = 0,
              shadowColor: RGBA = .clear, shadowBlur: Float = 0, shadowOffset: SIMD2<Float> = .zero,
              opacity: Float = 1, clipsChildren: Bool = false) {
    self.radii = radii; self.fill = fill; self.fill2 = fill2; self.borderColor = borderColor
    self.shadowColor = shadowColor; self.shadowOffset = shadowOffset; self.borderWidth = borderWidth
    self.shadowBlur = shadowBlur; self.opacity = opacity; self.gradientAxis = gradientAxis; self.clipsChildren = clipsChildren
  }
  @inlinable public var hasFill: Bool {
    fill.a > 0 || (gradientAxis != 0 && fill2.a > 0) || (borderWidth > 0 && borderColor.a > 0)
  }
  @inlinable public var hasShadow: Bool { shadowBlur > 0 && shadowColor.a > 0 }
  @inlinable public var isVisible: Bool { hasFill || hasShadow }
}
```

- [ ] **Step 4: RenderTree.swift**

`Sources/Blink/Tree/RenderTree.swift`:
```swift
@frozen public enum NodeKind: UInt8, Sendable {
  case free                    // слот во freeList
  case rect, spacer            // листья
  case padding, frame          // один ребёнок (firstChild)
  case zstack, hstack, vstack  // контейнеры
}

@frozen public struct NodeFlags: OptionSet, Sendable {
  public var rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let needsLayout        = NodeFlags(rawValue: 1)
  public static let hasDirtyDescendant = NodeFlags(rawValue: 2)
  public static let laidOut            = NodeFlags(rawValue: 4)   // layoutCache и frames валидны
  public static let dirty: NodeFlags = [.needsLayout, .hasDirtyDescendant]
}

/// 20 байт. Дети — связный список по индексам; lastChild даёт O(1) append.
@frozen public struct Node: Equatable, Sendable {
  public var kind: NodeKind
  public var flags: NodeFlags
  public var parent: Int32 = RenderTree.none
  public var firstChild: Int32 = RenderTree.none
  public var lastChild: Int32 = RenderTree.none
  public var nextSibling: Int32 = RenderTree.none
  public init(kind: NodeKind, flags: NodeFlags = .needsLayout) { self.kind = kind; self.flags = flags }
}

/// SoA-дерево (спек §4): индекс ноды — Int32, один и тот же во всех массивах. Классов на ноду нет.
/// Мутации только через методы: они поддерживают dirty-флаги и paintGeneration.
/// ponytail: freeList без compaction и без prevSibling — удаление O(siblings); поменять, когда реконсиляция упрётся.
public struct RenderTree: Sendable {
  public static let none: Int32 = -1

  public internal(set) var nodes: ContiguousArray<Node> = []
  public internal(set) var layout: ContiguousArray<LayoutProps> = []
  public internal(set) var paint: ContiguousArray<PaintProps> = []
  public internal(set) var frames: ContiguousArray<Rect> = []                 // результат layout, в координатах родителя
  public internal(set) var layoutCache: ContiguousArray<BoxConstraints> = []  // constraints последнего layout, валидно при .laidOut
  public internal(set) var freeList: ContiguousArray<Int32> = []
  /// Растёт при каждом изменении paint-свойств: Scene по нему решает, пересобирать ли snapshot.
  public internal(set) var paintGeneration: UInt64 = 0

  public init() {}

  /// Живых нод.
  public var count: Int { nodes.count - freeList.count }

  public mutating func makeNode(_ kind: NodeKind, layout l: LayoutProps = LayoutProps(), paint p: PaintProps = PaintProps()) -> Int32 {
    precondition(kind != .free)
    if let slot = freeList.popLast() {
      let i = Int(slot)
      nodes[i] = Node(kind: kind); layout[i] = l; paint[i] = p; frames[i] = .zero; layoutCache[i] = .unbounded
      return slot
    }
    nodes.append(Node(kind: kind)); layout.append(l); paint.append(p); frames.append(.zero); layoutCache.append(.unbounded)
    return Int32(nodes.count - 1)
  }

  /// Добавляет в конец списка детей. Ребёнок грязный с рождения; предки получают hasDirtyDescendant.
  public mutating func appendChild(_ child: Int32, to parent: Int32) {
    let c = Int(child), p = Int(parent)
    precondition(nodes[c].parent == RenderTree.none, "нода \(child) уже в дереве")
    nodes[c].parent = parent
    nodes[c].nextSibling = RenderTree.none
    if nodes[p].lastChild == RenderTree.none { nodes[p].firstChild = child }
    else { nodes[Int(nodes[p].lastChild)].nextSibling = child }
    nodes[p].lastChild = child
    markNeedsLayout(child)
  }

  /// Отцепляет поддерево и возвращает его слоты во freeList (дети раньше родителя). Родитель перекладывается.
  public mutating func removeSubtree(_ i: Int32) {
    let n = Int(i)
    let parent = nodes[n].parent
    if parent != RenderTree.none {
      let p = Int(parent)
      var prev = RenderTree.none, s = nodes[p].firstChild
      while s != i { prev = s; s = nodes[Int(s)].nextSibling }
      let next = nodes[n].nextSibling
      if prev == RenderTree.none { nodes[p].firstChild = next } else { nodes[Int(prev)].nextSibling = next }
      if nodes[p].lastChild == i { nodes[p].lastChild = prev }
      markNeedsLayout(parent)
    }
    free(i)
  }

  private mutating func free(_ i: Int32) {
    let n = Int(i)
    var c = nodes[n].firstChild
    while c != RenderTree.none { let next = nodes[Int(c)].nextSibling; free(c); c = next }
    nodes[n] = Node(kind: .free, flags: [])
    freeList.append(i)
  }

  /// needsLayout на ноде, hasDirtyDescendant вверх до корня. Останавливается на первом уже помеченном предке:
  /// его путь до корня уже помечен.
  public mutating func markNeedsLayout(_ i: Int32) {
    nodes[Int(i)].flags.insert(.needsLayout)
    var p = nodes[Int(i)].parent
    while p != RenderTree.none {
      let n = Int(p)
      if nodes[n].flags.contains(.hasDirtyDescendant) { return }
      nodes[n].flags.insert(.hasDirtyDescendant)
      p = nodes[n].parent
    }
  }

  public func isDirty(_ i: Int32) -> Bool { !nodes[Int(i)].flags.isDisjoint(with: .dirty) }

  /// Пишет только если изменилось: равные props не делают ноду грязной.
  public mutating func setLayout(_ i: Int32, _ p: LayoutProps) {
    guard layout[Int(i)] != p else { return }
    layout[Int(i)] = p
    markNeedsLayout(i)
  }

  /// Paint не трогает layout-флаги: Scene пересобирает snapshot по paintGeneration.
  public mutating func setPaint(_ i: Int32, _ p: PaintProps) {
    guard paint[Int(i)] != p else { return }
    paint[Int(i)] = p
    paintGeneration &+= 1
  }

  /// Не для горячего пути (аллоцирует массив). Горячие циклы идут по firstChild/nextSibling напрямую.
  public func children(of i: Int32) -> [Int32] {
    var out: [Int32] = []
    var c = nodes[Int(i)].firstChild
    while c != RenderTree.none { out.append(c); c = nodes[Int(c)].nextSibling }
    return out
  }
}
```

- [ ] **Step 5: Run, expect PASS**

Run: `TEST`

- [ ] **Step 6: Commit** `feat: RenderTree SoA nodes, props, dirty tracking`

---

### Task 3: Layout: листья, padding, frame, zstack и кэш constraints

**Files:**
- Create: `Sources/Blink/Tree/Layout.swift`
- Create: `Tests/BlinkTests/LayoutTests.swift`

**Interfaces:**
- Consumes: `RenderTree`, `BoxConstraints`, `LayoutProps`, `NodeFlags` (Task 2).
- Produces: `RenderTree.layout(root:constraints:)` (public, mutating), internal `layoutNode(_:_:) -> SIMD2<Float>` с кэшем. Task 4 добавит в `switch` ветки `hstack/vstack` через `layoutStack(_:_:main:)`.

Семантика (решение 8): `rect` → `constraints.biggest`; `spacer` → `constraints.min` (в стеке растёт через flexGrow); `padding` → ребёнок в constraints минус отступы, размер = ребёнок + отступы; `frame` → ребёнок в `enforcing(min: minSize, max: maxSize)`, без ребёнка — `biggest`; `zstack` → дети в loose(max), размер = max по детям (не меньше min), дети выравниваются по `alignment`. Frames пишутся в координатах родителя: `layoutNode` возвращает размер и пишет `frames[i].size`, origin ставит родитель.

- [ ] **Step 1: Failing test**

`Tests/BlinkTests/LayoutTests.swift`:
```swift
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
```

- [ ] **Step 2: Run, expect compile failure "value of type 'RenderTree' has no member 'layout(root:constraints:)'"**

Run: `TEST`

- [ ] **Step 3: Layout.swift**

`Sources/Blink/Tree/Layout.swift`:
```swift
extension RenderTree {
  /// Раскладывает поддерево `root` под `constraints`: пишет frames (в координатах родителя), layoutCache,
  /// снимает dirty-флаги. Чистая: результат зависит только от дерева и constraints. Нода без dirty-флагов
  /// и с теми же constraints пропускается вместе с поддеревом (кэш, спек §5). Origin корня — (0,0).
  public mutating func layout(root: Int32, constraints: BoxConstraints) {
    _ = layoutNode(root, constraints)
    frames[Int(root)].origin = .zero
  }

  /// Возвращает размер и пишет frames[i].size; origin ноды ставит родитель после возврата.
  mutating func layoutNode(_ i: Int32, _ c: BoxConstraints) -> SIMD2<Float> {
    let n = Int(i)
    let flags = nodes[n].flags
    if flags.contains(.laidOut), flags.isDisjoint(with: .dirty), layoutCache[n] == c {
      return frames[n].size
    }
    let size: SIMD2<Float>
    switch nodes[n].kind {
    case .rect: size = c.biggest
    case .spacer: size = c.min                       // в стеке растёт через flexGrow, см. layoutStack
    case .padding: size = layoutPadding(n, c)
    case .frame: size = layoutFrame(n, c)
    case .zstack: size = layoutZStack(n, c)
    case .hstack: size = layoutStack(n, c, main: 0)
    case .vstack: size = layoutStack(n, c, main: 1)
    case .free: preconditionFailure("layout свободного слота \(i)")
    }
    assert(size.x.isFinite && size.y.isFinite, "layout дал не-конечный размер у ноды \(i)")   // NaN/inf ломают clip и culling
    frames[n].size = size
    layoutCache[n] = c
    nodes[n].flags.subtract(.dirty)
    nodes[n].flags.insert(.laidOut)
    return size
  }

  private mutating func layoutPadding(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let p = layout[n].padding
    let inset = SIMD2(p.horizontal, p.vertical)
    let child = nodes[n].firstChild
    guard child != RenderTree.none else { return c.constrain(inset) }
    let cc = BoxConstraints(min: pointwiseMax(c.min - inset, .zero), max: pointwiseMax(c.max - inset, .zero))
    let cs = layoutNode(child, cc)
    frames[Int(child)].origin = SIMD2(p.leading, p.top)
    return c.constrain(cs + inset)
  }

  private mutating func layoutFrame(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let cc = c.enforcing(min: layout[n].minSize, max: layout[n].maxSize)
    let child = nodes[n].firstChild
    guard child != RenderTree.none else { return cc.biggest }
    let cs = layoutNode(child, cc)
    frames[Int(child)].origin = .zero
    return cc.constrain(cs)
  }

  private mutating func layoutZStack(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let loose = BoxConstraints(min: .zero, max: c.max)
    var size = c.min
    var child = nodes[n].firstChild
    while child != RenderTree.none {
      size = pointwiseMax(size, layoutNode(child, loose))
      child = nodes[Int(child)].nextSibling
    }
    size = c.constrain(size)
    let align = layout[n].alignment
    child = nodes[n].firstChild
    while child != RenderTree.none {
      let k = Int(child)
      frames[k].origin = (size - frames[k].size) * align
      child = nodes[k].nextSibling
    }
    return size
  }

  // Task 4 заменит заглушку на flex-алгоритм.
  private mutating func layoutStack(_ n: Int, _ c: BoxConstraints, main: Int) -> SIMD2<Float> { c.min }
}
```

- [ ] **Step 4: Run, expect PASS**

Run: `TEST`

- [ ] **Step 5: Commit** `feat: layout pass with constraints cache: rect, spacer, padding, frame, zstack`

---

### Task 4: HStack / VStack flex layout

**Files:**
- Modify: `Sources/Blink/Tree/Layout.swift` (заменить заглушку `layoutStack`)
- Create: `Tests/BlinkTests/StackLayoutTests.swift`

**Interfaces:**
- Consumes: `layoutNode`, `LayoutProps.spacing/flexGrow/alignment` (Tasks 2–3).
- Produces: `layoutStack(_:_:main:)` — main 0 = x (hstack), 1 = y (vstack).

Алгоритм (Flutter Flex, решение 8): (1) дети с `flexGrow == 0` раскладываются с main без ограничений и cross loose `0...max[cross]`; (2) `free = max[main] - занятое - spacing*(n-1)` (0, если max[main] бесконечен), flex-дети получают tight main `free * grow / totalGrow`; (3) размер стека по main = `max[main]`, если есть flex-дети и он конечен, иначе сумма; по cross = максимум детей; всё через `constrain`; (4) расстановка: main накапливается со spacing, cross по `alignment[cross]`.

- [ ] **Step 1: Failing test**

`Tests/BlinkTests/StackLayoutTests.swift`:
```swift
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
```

- [ ] **Step 2: Run, expect FAIL (заглушка возвращает c.min: размеры стеков нулевые)**

Run: `TEST`

- [ ] **Step 3: layoutStack**

Заменить заглушку в `Sources/Blink/Tree/Layout.swift`:
```swift
  /// Flex по модели Flutter. Размер по main: max[main], если есть flex-дети и он конечен, иначе сумма детей + spacing.
  /// Неограниченный main при flex-детях: свободного места нет, flex-дети получают 0.
  private mutating func layoutStack(_ n: Int, _ c: BoxConstraints, main: Int) -> SIMD2<Float> {
    let cross = 1 - main
    let props = layout[n]
    var used: Float = 0, totalGrow: Float = 0, crossMax: Float = 0, count = 0

    // Проход 1: дети без flex, main без ограничений, cross loose.
    var child = nodes[n].firstChild
    while child != RenderTree.none {
      let k = Int(child)
      count += 1
      let grow = layout[k].flexGrow
      if grow > 0 {
        totalGrow += grow
      } else {
        var cc = BoxConstraints(min: .zero, max: c.max)
        cc.max[main] = .infinity
        let s = layoutNode(child, cc)
        used += s[main]; crossMax = max(crossMax, s[cross])
      }
      child = nodes[k].nextSibling
    }
    used += props.spacing * Float(max(0, count - 1))

    // Проход 2: остаток делится по flexGrow, main tight.
    if totalGrow > 0 {
      let free = c.max[main].isFinite ? max(0, c.max[main] - used) : 0
      child = nodes[n].firstChild
      while child != RenderTree.none {
        let k = Int(child)
        let grow = layout[k].flexGrow
        if grow > 0 {
          var cc = BoxConstraints(min: .zero, max: c.max)
          let share = free * grow / totalGrow
          cc.min[main] = share; cc.max[main] = share
          let s = layoutNode(child, cc)
          used += s[main]; crossMax = max(crossMax, s[cross])
        }
        child = nodes[k].nextSibling
      }
    }

    var size = SIMD2<Float>(repeating: 0)
    size[main] = (totalGrow > 0 && c.max[main].isFinite) ? c.max[main] : used
    size[cross] = crossMax
    size = c.constrain(size)

    // Проход 3: расстановка.
    var pos: Float = 0
    child = nodes[n].firstChild
    while child != RenderTree.none {
      let k = Int(child)
      let s = frames[k].size
      var o = SIMD2<Float>(repeating: 0)
      o[main] = pos
      o[cross] = (size[cross] - s[cross]) * props.alignment[cross]
      frames[k].origin = o
      pos += s[main] + props.spacing
      child = nodes[k].nextSibling
    }
    return size
  }
```

- [ ] **Step 4: Run, expect PASS (все LayoutTests и StackLayoutTests)**

Run: `TEST`

- [ ] **Step 5: Commit** `feat: hstack/vstack flex layout`

---

### Task 5: FrameSnapshot и SnapshotBuilder (culling, clip, opacity)

**Files:**
- Create: `Sources/Blink/Tree/FrameSnapshot.swift`
- Create: `Tests/BlinkTests/SnapshotTests.swift`

**Interfaces:**
- Consumes: `RenderTree` с разложенными `frames` (Tasks 2–4), `PaintProps.isVisible/clipsChildren/opacity`, `Rect`.
- Produces: `FrameSnapshot` (`generation: UInt64`, `viewport`, `ops: ContiguousArray<Op>`, `paint: ContiguousArray<PaintProps>`, `reset()`), `FrameSnapshot.OpKind { rect, pushClip, popClip }`, `FrameSnapshot.Op { kind, node: Int32, paint: Int32, opacity: Float, frame: Rect }`, `SnapshotBuilder.build(_:root:viewport:into:)`.

Правила обхода: нода перед детьми, дети по `nextSibling` (painter's order). Эффективная opacity = произведение по пути; 0 → поддерево пропускается. Rect-op только если `isVisible` и абсолютный frame пересекает текущий clip. `clipsChildren`: clip детей = clip ∩ frame; пустой → поддерево пропускается без push/pop; иначе `pushClip` с frame ноды перед детьми и `popClip` после. Начальный clip — viewport. `generation` builder не трогает, её ставит владелец (`Scene`).

- [ ] **Step 1: Failing test**

`Tests/BlinkTests/SnapshotTests.swift`:
```swift
import Testing
@testable import Blink

private func opaque(_ r: Float, _ g: Float, _ b: Float) -> PaintProps { PaintProps(fill: RGBA(r: r, g: g, b: b)) }

/// root (vstack, opacity 0.5) 100x100:
///   a  — frame 100x30, красный
///   bf — frame 100x30, синий, clipsChildren
///     b — vstack без paint
///       c — frame 100x60, зелёный (торчит за bf вниз на 30)
private func makeTree() -> (t: RenderTree, root: Int32, a: Int32, bf: Int32, c: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.vstack, paint: PaintProps(opacity: 0.5))
  let a = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 30), maxSize: SIMD2(100, 30)), paint: opaque(1, 0, 0))
  let bf = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 30), maxSize: SIMD2(100, 30)),
                      paint: PaintProps(fill: RGBA(r: 0, g: 0, b: 1), clipsChildren: true))
  let b = t.makeNode(.vstack)
  let c = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 60), maxSize: SIMD2(100, 60)), paint: opaque(0, 1, 0))
  t.appendChild(a, to: root); t.appendChild(bf, to: root); t.appendChild(b, to: bf); t.appendChild(c, to: b)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, a, bf, c)
}

@Test func snapshotEmitsVisibleRectsInPainterOrderWithAbsoluteFrames() {
  let m = makeTree()
  var s = FrameSnapshot()
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.map(\.kind) == [.rect, .rect, .pushClip, .rect, .popClip])
  #expect(s.ops.map(\.node) == [m.a, m.bf, m.bf, m.c, m.bf])
  #expect(s.ops[0].frame == Rect(x: 0, y: 0, width: 100, height: 30))
  #expect(s.ops[2].frame == Rect(x: 0, y: 30, width: 100, height: 30))
  #expect(s.ops[3].frame == Rect(x: 0, y: 30, width: 100, height: 60))    // c торчит за bf: обрежет scissor на render thread
  #expect(s.ops.map(\.opacity) == [0.5, 0.5, 0.5, 0.5, 0.5])
  #expect(s.paint.count == 3 && s.paint[Int(s.ops[3].paint)].fill == RGBA(r: 0, g: 1, b: 0))
  #expect(s.ops[2].paint == -1 && s.ops[4].paint == -1 && s.viewport == SIMD2(100, 100))
}

@Test func snapshotCullsOutsideViewportAndEmptyClips() {
  let m = makeTree()
  var s = FrameSnapshot()
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 20), into: &s)   // виден только верх a
  #expect(s.ops.map(\.node) == [m.a])   // bf вне viewport → clip пуст → поддерево пропущено, push/pop нет
}

@Test func snapshotSkipsZeroOpacitySubtreeAndMultipliesOpacity() {
  var m = makeTree()
  var s = FrameSnapshot()
  m.t.setPaint(m.bf, PaintProps(opacity: 0, clipsChildren: true))
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.map(\.node) == [m.a])

  m.t.setPaint(m.root, PaintProps(opacity: 0.25))
  m.t.setPaint(m.bf, PaintProps(fill: RGBA(r: 0, g: 0, b: 1, a: 0.5), opacity: 0.5))   // без clip → без push/pop
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.map(\.node) == [m.a, m.bf, m.c])
  #expect(s.ops.map(\.opacity) == [0.25, 0.125, 0.125])
}

@Test func snapshotBuildKeepsCapacity() {
  let m = makeTree()
  var s = FrameSnapshot()
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  let opsCap = s.ops.capacity, paintCap = s.paint.capacity
  SnapshotBuilder.build(m.t, root: m.root, viewport: SIMD2(100, 100), into: &s)
  #expect(s.ops.capacity == opsCap && s.paint.capacity == paintCap && s.ops.count == 5)
}
```

- [ ] **Step 2: Run, expect compile failure "cannot find 'FrameSnapshot' in scope"**

Run: `TEST`

- [ ] **Step 3: FrameSnapshot.swift**

`Sources/Blink/Tree/FrameSnapshot.swift`:
```swift
/// Снимок кадра для render thread: только видимое, абсолютные координаты, painter's order.
/// Value-тип с массивами: передача в другой тред — retain буферов (спек §3).
public struct FrameSnapshot: Sendable {
  @frozen public enum OpKind: UInt8, Sendable { case rect, pushClip, popClip }

  @frozen public struct Op: Equatable, Sendable {
    public var kind: OpKind
    public var node: Int32        // индекс ноды в RenderTree (hit-test, подпроект 5)
    public var paint: Int32       // индекс в `paint` для .rect, иначе -1
    public var opacity: Float     // произведение opacity по пути от корня
    public var frame: Rect        // абсолютный frame; для clip — область scissor
    public init(kind: OpKind, node: Int32, paint: Int32, opacity: Float, frame: Rect) {
      self.kind = kind; self.node = node; self.paint = paint; self.opacity = opacity; self.frame = frame
    }
  }

  public var generation: UInt64 = 0
  public var viewport: SIMD2<Float> = .zero
  public internal(set) var ops: ContiguousArray<Op> = []
  public internal(set) var paint: ContiguousArray<PaintProps> = []

  public init() {}

  public mutating func reset() {
    ops.removeAll(keepingCapacity: true)
    paint.removeAll(keepingCapacity: true)
  }
}

public enum SnapshotBuilder {
  /// Чистая: `out` определяется деревом, root и viewport. Нода перед детьми, дети по nextSibling.
  /// Culling: rect вне текущего clip не попадает; поддерево ноды с clipsChildren и пустым clip пропускается целиком;
  /// эффективная opacity 0 пропускает поддерево. `generation` не трогает — её ставит владелец.
  public static func build(_ tree: RenderTree, root: Int32, viewport: SIMD2<Float>, into out: inout FrameSnapshot) {
    out.reset()
    out.viewport = viewport
    visit(tree, root, origin: .zero, opacity: 1, clip: Rect(origin: .zero, size: viewport), into: &out)
  }

  private static func visit(_ tree: RenderTree, _ i: Int32, origin: SIMD2<Float>, opacity: Float, clip: Rect,
                            into out: inout FrameSnapshot) {
    let n = Int(i)
    let p = tree.paint[n]
    let a = opacity * p.opacity
    if a <= 0 { return }
    let frame = tree.frames[n].offset(by: origin)
    if p.isVisible, frame.intersects(clip) {
      out.ops.append(Op(kind: .rect, node: i, paint: Int32(out.paint.count), opacity: a, frame: frame))
      out.paint.append(p)
    }
    var childClip = clip
    if p.clipsChildren {
      childClip = clip.intersection(frame)
      if childClip.isEmpty { return }
      out.ops.append(Op(kind: .pushClip, node: i, paint: -1, opacity: a, frame: frame))
    }
    var c = tree.nodes[n].firstChild
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: a, clip: childClip, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    if p.clipsChildren { out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: frame)) }
  }

  private typealias Op = FrameSnapshot.Op
}
```

- [ ] **Step 4: Run, expect PASS**

Run: `TEST`

- [ ] **Step 5: Commit** `feat: FrameSnapshot builder with culling, clip and opacity`

---

### Task 6: DisplayListBuilder, SnapshotSource и пиксельный тест через Renderer

**Files:**
- Create: `Sources/Blink/Tree/DisplayListBuilder.swift`
- Create: `Sources/Blink/Render/SnapshotSource.swift`
- Create: `Tests/BlinkTests/DisplayListBuilderTests.swift`
- Create: `Tests/BlinkTests/TreePixelTests.swift`

**Interfaces:**
- Consumes: `FrameSnapshot` (Task 5), `DisplayList` (`reset`, `addRect`, `pushClip`, `popClip`, `rects`, `items`, `clips`, `currentClip`), `RectInstance(origin:size:radii:color0:color1:borderColor:borderWidth:blur:gradientAxis:depth:)`, `BatchBuilder.build(_:into:)`, `FrameBatches`, `FrameSource` (Task 1), `Synchronization.Mutex`, `PixelHarness.render(size:scale:clear:renderer:_:)` и `near(_:_:_:_:a:tol:)` из `Tests/BlinkTests/PixelHarness.swift`.
- Produces: `DisplayListBuilder.build(_:into:)` (чистая, render thread), `SnapshotSource: FrameSource` с `init(clearColor:)`, `publish(_:)`, `nextFrame(into:targetTime:)`.

Rect-op → сначала тень (если `hasShadow`: rect со сдвигом `shadowOffset`, цвет `shadowColor`, `blur = shadowBlur`), затем заливка/бордер (если `hasFill`). `op.opacity` умножает альфу всех цветов. Clip-op → `pushClip(frame)`/`popClip()` (DisplayList сам пересекает со стеком).

- [ ] **Step 1: Failing tests**

`Tests/BlinkTests/DisplayListBuilderTests.swift`:
```swift
import Testing
@testable import Blink

private func snapshot(_ paint: PaintProps, opacity: Float = 1,
                      frame: Rect = Rect(x: 1, y: 2, width: 30, height: 40)) -> FrameSnapshot {
  var s = FrameSnapshot()
  s.paint.append(paint)
  s.ops.append(.init(kind: .rect, node: 0, paint: 0, opacity: opacity, frame: frame))
  return s
}

@Test func rectOpBecomesFillInstanceWithOpacityApplied() {
  let s = snapshot(PaintProps(fill: RGBA(r: 1, g: 0, b: 0, a: 0.8), radii: SIMD4(repeating: 4),
                              borderColor: .white, borderWidth: 2), opacity: 0.5)
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 1 && list.items.count == 1)
  let r = list.rects[0]
  #expect(r.origin == SIMD2(1, 2) && r.size == SIMD2(30, 40) && r.radii == SIMD4(repeating: 4))
  #expect(r.color0 == SIMD4(1, 0, 0, 0.4) && r.color1 == r.color0 && r.gradientAxis == 0)
  #expect(r.borderColor == SIMD4(1, 1, 1, 0.5) && r.borderWidth == 2 && r.blur == 0)
}

@Test func shadowIsEmittedBeforeFillAndGradientMapsAxis() {
  let s = snapshot(PaintProps(fill: .white, fill2: .black, gradientAxis: 2,
                              shadowColor: RGBA(r: 0, g: 0, b: 0, a: 0.5), shadowBlur: 3, shadowOffset: SIMD2(0, 2)))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 2)
  #expect(list.rects[0].blur == 3 && list.rects[0].origin == SIMD2(1, 4) && list.rects[0].color0 == SIMD4(0, 0, 0, 0.5))
  #expect(list.rects[1].blur == 0 && list.rects[1].gradientAxis == 2 && list.rects[1].color1 == SIMD4(0, 0, 0, 1))
}

@Test func invisibleFillWithShadowOnlyEmitsShadow() {
  let s = snapshot(PaintProps(shadowColor: .black, shadowBlur: 2))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.count == 1 && list.rects[0].blur == 2)
}

@Test func clipOpsMapToDisplayListClipStack() {
  var s = FrameSnapshot()
  s.paint.append(PaintProps(fill: .white))
  let clip = Rect(x: 10, y: 10, width: 20, height: 20)
  s.ops.append(.init(kind: .pushClip, node: 0, paint: -1, opacity: 1, frame: clip))
  s.ops.append(.init(kind: .rect, node: 1, paint: 0, opacity: 1, frame: Rect(x: 0, y: 0, width: 50, height: 50)))
  s.ops.append(.init(kind: .popClip, node: 0, paint: -1, opacity: 1, frame: clip))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  #expect(list.clips == [.infinite, clip] && list.items[0].clip == 1 && list.currentClip == .infinite)
}

@Test func buildReusesDisplayListCapacity() {
  let s = snapshot(PaintProps(fill: .white))
  var list = DisplayList()
  DisplayListBuilder.build(s, into: &list)
  let cap = list.rects.capacity
  DisplayListBuilder.build(s, into: &list)
  #expect(list.rects.capacity == cap && list.rects.count == 1)
}

@Test func snapshotSourceSkipsUnchangedGeneration() {
  let src = SnapshotSource(clearColor: .white)
  var frame = FrameBatches()
  #expect(src.nextFrame(into: &frame, targetTime: 0) == false)   // generation 0 == начальный lastGeneration
  var s = snapshot(PaintProps(fill: .white)); s.generation = 1
  src.publish(s)
  #expect(src.nextFrame(into: &frame, targetTime: 0) == true && frame.rects.count == 1)
  #expect(src.nextFrame(into: &frame, targetTime: 0) == false)
  s.generation = 2; src.publish(s)
  #expect(src.nextFrame(into: &frame, targetTime: 0) == true)
  #expect(src.clearColor == .white)
}
```

`Tests/BlinkTests/TreePixelTests.swift`:
```swift
import Testing
@testable import Blink

/// Дерево → layout → snapshot → DisplayList → Renderer. box 8x8 красный по центру 16x16 с clipsChildren;
/// внутри padding(top 4) → vstack → зелёный frame 8x8, который торчит вниз за box и обрезается.
@Test func treeRendersThroughSnapshotPipeline() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let box = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(8, 8), maxSize: SIMD2(8, 8)),
                       paint: PaintProps(fill: RGBA(r: 1, g: 0, b: 0), clipsChildren: true))
  let pad = t.makeNode(.padding, layout: LayoutProps(padding: Insets(top: 4)))
  let vs = t.makeNode(.vstack)
  let green = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(8, 8), maxSize: SIMD2(8, 8)),
                         paint: PaintProps(fill: RGBA(r: 0, g: 1, b: 0)))
  t.appendChild(box, to: root); t.appendChild(pad, to: box); t.appendChild(vs, to: pad); t.appendChild(green, to: vs)
  t.layout(root: root, constraints: .tight(SIMD2(16, 16)))
  #expect(t.frames[Int(box)].origin == SIMD2(4, 4))

  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(16, 16), into: &snap)
  let px = try PixelHarness.render(size: (16, 16)) { list in DisplayListBuilder.build(snap, into: &list) }
  #expect(near(px[2, 2], 0, 0, 0))
  #expect(near(px[5, 5], 255, 0, 0))
  #expect(near(px[5, 10], 0, 255, 0))
  #expect(near(px[5, 13], 0, 0, 0))     // зелёный торчит вниз, но обрезан clip'ом box
  #expect(near(px[13, 13], 0, 0, 0))
}
```

- [ ] **Step 2: Run, expect compile failure "cannot find 'DisplayListBuilder' in scope"**

Run: `TEST`

- [ ] **Step 3: DisplayListBuilder.swift и SnapshotSource.swift**

`Sources/Blink/Tree/DisplayListBuilder.swift`:
```swift
public enum DisplayListBuilder {
  /// Render thread. Чистая: `list` определяется snapshot. Rect-op → тень (если есть), затем заливка/бордер.
  /// opacity умножает альфу каждого примитива (спек §6, v1: перекрывающиеся дети складываются неточно).
  public static func build(_ s: FrameSnapshot, into list: inout DisplayList) {
    list.reset()
    for op in s.ops {
      switch op.kind {
      case .pushClip: list.pushClip(op.frame)
      case .popClip: list.popClip()
      case .rect:
        let p = s.paint[Int(op.paint)]
        let a = SIMD4<Float>(1, 1, 1, op.opacity)
        if p.hasShadow {
          list.addRect(RectInstance(origin: op.frame.origin + p.shadowOffset, size: op.frame.size, radii: p.radii,
                                    color0: p.shadowColor.simd * a, blur: p.shadowBlur))
        }
        if p.hasFill {
          list.addRect(RectInstance(origin: op.frame.origin, size: op.frame.size, radii: p.radii,
                                    color0: p.fill.simd * a, color1: p.gradientAxis == 0 ? nil : p.fill2.simd * a,
                                    borderColor: p.borderColor.simd * a, borderWidth: p.borderWidth,
                                    gradientAxis: Float(p.gradientAxis)))
        }
      }
    }
  }
}
```

`Sources/Blink/Render/SnapshotSource.swift`:
```swift
import Synchronization

/// Мост UIActor → render thread. `publish` кладёт snapshot под Mutex; `nextFrame` (render thread) берёт копию
/// (retain буферов), строит DisplayList и батчи. Тот же generation → кадр пропускается (спек §3).
/// @unchecked Sendable: `list` и `lastGeneration` трогает только render thread.
public final class SnapshotSource: FrameSource, @unchecked Sendable {
  private let latest = Mutex(FrameSnapshot())
  private var list = DisplayList()
  private var lastGeneration: UInt64 = 0
  public let clearColor: RGBA

  public init(clearColor: RGBA = .black) { self.clearColor = clearColor }

  public func publish(_ s: FrameSnapshot) { latest.withLock { $0 = s } }

  public func nextFrame(into frame: inout FrameBatches, targetTime: Double) -> Bool {
    let s = latest.withLock { $0 }
    guard s.generation != lastGeneration else { return false }
    lastGeneration = s.generation
    DisplayListBuilder.build(s, into: &list)
    BatchBuilder.build(list, into: &frame)
    return true
  }
}
```

- [ ] **Step 4: Run, expect PASS на Mac и на симуляторе (пиксельный тест — rect'ы, симулятор их умеет)**

Run: `TEST`, затем `TEST-IOS`.

- [ ] **Step 5: Commit** `feat: snapshot to display list, SnapshotSource frame source`

---

### Task 7: UIActor и Scene (кадр UI-стадий)

**Files:**
- Create: `Sources/Blink/Tree/UIActor.swift`
- Create: `Sources/Blink/Tree/Scene.swift`
- Create: `Tests/BlinkTests/SceneTests.swift`

**Interfaces:**
- Consumes: `RenderTree`, `SnapshotBuilder`, `FrameSnapshot`, `SnapshotSource` (Tasks 2–6), `FrameStats` (`record(_:seconds:)`, `average`, `p99`, `Stage.layout/.snapshot`), `Signposts.interval(_:_:)`.
- Produces: `@globalActor UIActor`; `@UIActor final class Scene` с `tree`, `root`, `viewport` (didSet → relayout), `nonisolated let source: SnapshotSource`, `nonisolated var stats: FrameStats`, `nonisolated init(viewport:clearColor:root:)`, `@discardableResult func commit() -> Bool`.

`commit()`: если корень не dirty и `paintGeneration` не менялся с прошлого commit — `false`, ничего не публикуется (render thread продолжает пропускать кадры). Иначе layout грязного (если dirty) → snapshot в «задний» буфер → `generation += 1` → publish → буферы меняются местами. Стадии `layout` и `snapshot` оборачиваются в signpost и пишутся в `stats`.

- [ ] **Step 1: Failing test**

`Tests/BlinkTests/SceneTests.swift`:
```swift
import Testing
import Dispatch
@testable import Blink

@Test @UIActor func uiActorRunsOnItsOwnUserInteractiveQueue() {
  #expect(String(cString: __dispatch_queue_get_label(nil)) == "dev.blink.ui")
  #expect(qos_class_self() == QOS_CLASS_USER_INTERACTIVE)
}

@Test @UIActor func commitPublishesOnlyWhenSomethingChanged() {
  let scene = Scene(viewport: SIMD2(100, 100), root: .vstack)
  let a = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 10), maxSize: SIMD2(100, 10)),
                              paint: PaintProps(fill: .white))
  scene.tree.appendChild(a, to: scene.root)
  #expect(scene.commit())
  var frame = FrameBatches()
  #expect(scene.source.nextFrame(into: &frame, targetTime: 0) && frame.rects.count == 1)
  #expect(frame.rects[0].size == SIMD2(100, 10))

  #expect(!scene.commit())                                     // ничего не менялось
  #expect(!scene.source.nextFrame(into: &frame, targetTime: 0))

  scene.tree.setPaint(a, PaintProps(fill: .black))             // только paint: snapshot без layout
  #expect(scene.commit() && scene.source.nextFrame(into: &frame, targetTime: 0))
  #expect(frame.rects[0].color0 == SIMD4(0, 0, 0, 1))
  #expect(!scene.commit())

  scene.viewport = SIMD2(50, 50)                                // viewport → relayout, frame зажат родителем
  #expect(scene.commit() && scene.source.nextFrame(into: &frame, targetTime: 0))
  #expect(frame.rects[0].size == SIMD2(50, 10))
  #expect(scene.stats.average(.snapshot) > 0 && scene.stats.average(.layout) > 0)
}

@Test @UIActor func sceneIsUsableFromNonisolatedInit() async {
  let scene = await Task.detached { Scene(viewport: SIMD2(10, 10)) }.value   // init не требует UIActor
  #expect(scene.tree.count == 1 && scene.viewport == SIMD2(10, 10))
}
```

- [ ] **Step 2: Run, expect compile failure "cannot find 'UIActor' in scope"**

Run: `TEST`

- [ ] **Step 3: UIActor.swift и Scene.swift**

`Sources/Blink/Tree/UIActor.swift`:
```swift
import Dispatch

/// Глобальный актор UI-стадий (спек §3): владеет RenderTree, гоняет layout и snapshot.
/// ponytail: executor — DispatchSerialQueue с QoS userInteractive, а не выделенный тред с
/// THREAD_TIME_CONSTRAINT_POLICY. Поменять, если signposts покажут задержки планирования.
@globalActor public actor UIActor {
  public static let shared = UIActor()
  private static let queue = DispatchSerialQueue(label: "dev.blink.ui", qos: .userInteractive)
  public nonisolated var unownedExecutor: UnownedSerialExecutor { Self.queue.asUnownedSerialExecutor() }
}
```

`Sources/Blink/Tree/Scene.swift`:
```swift
import Synchronization

/// Владелец дерева на UIActor. commit() — кадр UI-стадий: layout грязного → snapshot → publish в SnapshotSource.
/// Ничего не изменилось → commit() ничего не делает, и render thread не рисует (generation тот же).
@UIActor public final class Scene {
  public var tree: RenderTree
  public let root: Int32
  public var viewport: SIMD2<Float> {
    didSet { if viewport != oldValue { tree.markNeedsLayout(root) } }
  }
  public nonisolated let source: SnapshotSource

  // ponytail: два snapshot'а по очереди — Mutex в source всегда держит другой, запись идёт в уникальный буфер
  // без COW. Если render thread ещё держит свою копию (nextFrame дольше кадра UIActor), будет одна COW-копия, не гонка.
  private var front = FrameSnapshot()
  private var back = FrameSnapshot()
  private var generation: UInt64 = 0
  private var publishedPaint: UInt64 = .max   // paintGeneration дерева на момент последнего commit
  private nonisolated let statsLock = Mutex(FrameStats())

  /// Снимок статистики (про COW при чтении см. FrameLoop.stats).
  public nonisolated var stats: FrameStats { statsLock.withLock { $0 } }

  public nonisolated init(viewport: SIMD2<Float>, clearColor: RGBA = .black, root kind: NodeKind = .zstack) {
    source = SnapshotSource(clearColor: clearColor)
    self.viewport = viewport
    var t = RenderTree()
    let r = t.makeNode(kind)
    tree = t
    root = r
  }

  /// true, если snapshot пересобран и опубликован.
  @discardableResult
  public func commit() -> Bool {
    let dirty = tree.isDirty(root)
    guard dirty || tree.paintGeneration != publishedPaint else { return false }
    if dirty {
      measure(.layout) { tree.layout(root: root, constraints: .tight(viewport)) }
    }
    measure(.snapshot) {
      SnapshotBuilder.build(tree, root: root, viewport: viewport, into: &back)
      generation &+= 1
      back.generation = generation
    }
    publishedPaint = tree.paintGeneration
    source.publish(back)
    swap(&front, &back)
    return true
  }

  private func measure(_ stage: FrameStats.Stage, _ body: () -> Void) {
    let t0 = ContinuousClock.now
    Signposts.interval(stage, body)
    let d = (ContinuousClock.now - t0).components
    statsLock.withLock { $0.record(stage, seconds: Double(d.seconds) + Double(d.attoseconds) / 1e18) }
  }
}
```

- [ ] **Step 4: Run, expect PASS (Mac и симулятор)**

Run: `TEST`, затем `TEST-IOS`.

- [ ] **Step 5: Commit** `feat: UIActor and Scene commit pipeline`

---

### Task 8: Бенчмарки дерева и assert «0 malloc за кадр»

**Files:**
- Create: `Tests/BlinkBenchmarks/MallocCounter.swift`
- Create: `Tests/BlinkBenchmarks/TreeBenchmark.swift`

**Interfaces:**
- Consumes: всё из Tasks 2–7. `malloc_logger` — глобальная переменная libmalloc (не в публичных заголовках, берём через `dlsym`): `void (*)(uint32_t type, uintptr_t arg1, uintptr_t arg2, uintptr_t arg3, uintptr_t result, uint32_t num_hot_frames_to_skip)`; бит 2 в `type` — allocate (malloc/calloc/realloc).
- Produces: `MallocCounter.mallocs(in:) -> Int` (только текущий тред), `GridScene.build(into:root:rows:cols:) -> [Int32]` и `GridScene.wobble(_:rows:phase:)` — та же сцена, что в демо (Task 9).

- [ ] **Step 1: MallocCounter.swift**

```swift
import Darwin

/// Считает malloc/realloc на текущем треде через хук libmalloc `malloc_logger` (тот же, что у MallocStackLogging).
/// Другие треды процесса фильтруются по pthread_self. Не реентерабелен: только XCTest (тесты последовательны).
enum MallocCounter {
  private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
  nonisolated(unsafe) private static var count = 0
  nonisolated(unsafe) private static var thread: pthread_t?
  nonisolated(unsafe) private static let hook: UnsafeMutablePointer<Logger?> =
    dlsym(dlopen(nil, RTLD_NOW), "malloc_logger")!.assumingMemoryBound(to: Logger?.self)

  static func mallocs(in body: () -> Void) -> Int {
    count = 0
    thread = pthread_self()
    hook.pointee = { type, _, _, _, _, _ in
      if type & 2 != 0, let t = thread, pthread_equal(pthread_self(), t) != 0 { count += 1 }
    }
    body()
    hook.pointee = nil
    return count
  }
}
```

- [ ] **Step 2: TreeBenchmark.swift**

```swift
import XCTest
@testable import Blink

/// 40 рядов × 50 ячеек = 2000 листьев + 81 контейнер. Зеркало TreeDemo в Demo/Sources.
enum GridScene {
  static func build(into t: inout RenderTree, root: Int32, rows: Int, cols: Int) -> [Int32] {
    var hs: [Int32] = []
    for r in 0..<rows {
      let row = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 18), maxSize: SIMD2(.infinity, 18)))
      let h = t.makeNode(.hstack, layout: LayoutProps(spacing: 2))
      t.appendChild(row, to: root); t.appendChild(h, to: row)
      for c in 0..<cols {
        let cell = t.makeNode(.rect, layout: LayoutProps(flexGrow: 1),
                              paint: PaintProps(fill: RGBA(r: 0.3 + Float(c) / Float(cols * 2), g: 0.5, b: 0.2 + Float(r) / Float(rows * 2)),
                                                radii: c % 4 == 0 ? SIMD4(repeating: 3) : .zero))
        t.appendChild(cell, to: h)
      }
      hs.append(h)
    }
    return hs
  }

  /// Меняет spacing каждого ряда → relayout всех рядов, snapshot всех ячеек.
  static func wobble(_ t: inout RenderTree, rows: [Int32], phase: Float) {
    for (i, row) in rows.enumerated() {
      var p = t.layout[Int(row)]
      p.spacing = 2 + 2 * sin(phase + Float(i) * 0.3)
      t.setLayout(row, p)
    }
  }
}

final class TreeBenchmark: XCTestCase {
  static let viewport = SIMD2<Float>(393, 852)

  private func makeGrid() -> (t: RenderTree, root: Int32, rows: [Int32]) {
    var t = RenderTree()
    let root = t.makeNode(.vstack)
    let rows = GridScene.build(into: &t, root: root, rows: 40, cols: 50)
    return (t, root, rows)
  }

  /// Медиана 30 прогонов в секундах.
  private func median(_ body: () -> Void) -> Double {
    var xs: [Double] = []
    for _ in 0..<30 {
      let t0 = ContinuousClock.now
      body()
      let d = (ContinuousClock.now - t0).components
      xs.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
    }
    return xs.sorted()[15]
  }

  func testMallocCounterSeesGrowth() {
    var a = ContiguousArray<Int>(); a.reserveCapacity(1000)
    XCTAssertEqual(MallocCounter.mallocs { for i in 0..<1000 { a.append(i) } }, 0)
    var b = ContiguousArray<Int>()
    XCTAssertGreaterThan(MallocCounter.mallocs { for i in 0..<100_000 { b.append(i) } }, 0)
  }

  func testLayout2kFromScratchAndRelayoutDirtyRows() {
    var (t, root, rows) = makeGrid()
    let scratch = median {
      for i in 0..<t.nodes.count { t.nodes[i].flags = .needsLayout }   // всё грязное, кэш невалиден
      t.layout(root: root, constraints: .tight(Self.viewport))
    }
    var phase: Float = 0
    let relayout = median {
      phase += 0.1
      GridScene.wobble(&t, rows: rows, phase: phase)
      t.layout(root: root, constraints: .tight(Self.viewport))
    }
    print("layout 2k: from scratch \(scratch * 1000) ms, relayout 40 rows \(relayout * 1000) ms")
    XCTAssertEqual(t.count, 2081)
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(relayout, 0.001, "relayout 2k > 1 ms")
    #endif
  }

  func testSnapshotAndDisplayList2k() {
    var (t, root, _) = makeGrid()
    t.layout(root: root, constraints: .tight(Self.viewport))
    var s = FrameSnapshot(), list = DisplayList(), frame = FrameBatches()
    SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s)          // прогрев capacity
    DisplayListBuilder.build(s, into: &list); BatchBuilder.build(list, into: &frame)
    let snap = median { SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s) }
    let dl = median { DisplayListBuilder.build(s, into: &list); BatchBuilder.build(list, into: &frame) }
    print("snapshot 2k: \(snap * 1000) ms, display list + batches 2k: \(dl * 1000) ms")
    XCTAssertEqual(s.ops.count, 2000)
    XCTAssertEqual(frame.rects.count, 2000)
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(snap, 0.0005, "snapshot 2k > 0.5 ms")
    XCTAssertLessThan(dl, 0.0005, "display list 2k > 0.5 ms")
    #endif
  }

  /// Спек §4/§12: 0 malloc за кадр после прогрева. Грязный кадр = relayout 40 рядов + snapshot 2k.
  func testDirtyFrameZeroMalloc() {
    var (t, root, rows) = makeGrid()
    var s = FrameSnapshot()
    t.layout(root: root, constraints: .tight(Self.viewport))
    SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s)
    GridScene.wobble(&t, rows: rows, phase: 1)
    let n = MallocCounter.mallocs {
      t.layout(root: root, constraints: .tight(Self.viewport))
      SnapshotBuilder.build(t, root: root, viewport: Self.viewport, into: &s)
    }
    XCTAssertEqual(n, 0, "layout + snapshot аллоцируют после прогрева")
    XCTAssertEqual(s.ops.count, 2000)
  }

  /// Тот же кадр через Scene.commit на UIActor: Mutex, signposts, статистика — тоже без malloc.
  /// Два прогревочных commit'а: у Scene два snapshot-буфера по очереди.
  func testSceneCommitZeroMalloc() async {
    let (dirty, quiet) = await Task { @UIActor () -> (Int, Int) in
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      let rows = GridScene.build(into: &scene.tree, root: scene.root, rows: 40, cols: 50)
      scene.commit()
      GridScene.wobble(&scene.tree, rows: rows, phase: 1)
      scene.commit()
      GridScene.wobble(&scene.tree, rows: rows, phase: 2)
      let dirty = MallocCounter.mallocs { scene.commit() }
      let quiet = MallocCounter.mallocs { scene.commit() }
      return (dirty, quiet)
    }.value
    XCTAssertEqual(dirty, 0, "Scene.commit с изменениями аллоцирует")
    XCTAssertEqual(quiet, 0, "Scene.commit без изменений аллоцирует")
  }
}
```

- [ ] **Step 3: Run Debug, expect PASS (числа печатаются)**

Run: `TEST`. Если `testDirtyFrameZeroMalloc` или `testSceneCommitZeroMalloc` показывают > 0: найти источник, а не гейтить тест. Способ: временно поставить `hook.pointee` на замыкание с `Thread.callStackSymbols`-подобной печатью нельзя (аллоцирует), поэтому бисекция — обернуть в `MallocCounter.mallocs` по очереди только `layout`, только `SnapshotBuilder.build`, только `publish`. Типичные виновники: `children(of:)` в горячем пути, `for child in ...` по копии массива, лишний `ContiguousArray` без `reserveCapacity`, интерполяция строк в assert-сообщении (assert с `\(i)` вычисляет строку только при провале — это допустимо).

- [ ] **Step 4: Run Release, expect PASS, записать числа в коммит**

Run: `BENCH`. Ожидание на Mac (M-серия, ориентир): relayout 40 рядов ≤ 0.5 мс, snapshot 2k ≤ 0.3 мс, display list 2k ≤ 0.5 мс.

- [ ] **Step 5: Commit** `test: tree benchmarks and zero-malloc frame assert` (в теле коммита — числа из Step 4).

---

### Task 9: Демо: сцена-дерево на UIActor, оверлей стадий, переключение сцен

**Files:**
- Create: `Demo/Sources/TreeDemo.swift`
- Modify: `Demo/Sources/AppDelegate.swift` (полная замена, ниже)
- Не трогать: `Demo/Sources/StressScene.swift` (сцена 20k rect остаётся для замера encode на устройстве), `Demo/project.yml`.

**Interfaces:**
- Consumes: `Scene`, `UIActor`, `RenderTree`, `LayoutProps`, `PaintProps`, `BlinkHostView.attach(_:) throws -> FrameLoop`, `FrameLoop.stop()`, `FrameLoop.stats`, `Scene.stats`, `StressScene` (уже в демо).
- Produces: `TreeDemo` (`nonisolated init(viewport:)`, `nonisolated let scene`, `start()`, `stop()` на UIActor).

- [ ] **Step 1: TreeDemo.swift**

```swift
import Foundation   // sin
import QuartzCore   // CACurrentMediaTime
import Blink

/// 40 рядов × 50 ячеек (зеркало GridScene в TreeBenchmark): каждый кадр меняется spacing рядов → relayout 2k нод.
@UIActor final class TreeDemo {
  nonisolated let scene: Scene
  private var rows: [Int32] = []
  private var task: Task<Void, Never>?

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1), root: .vstack)
  }

  func start() {
    guard task == nil else { return }
    if rows.isEmpty { buildGrid() }
    // ponytail: тик по Task.sleep; планировщик кадров по vsync и коалесцирование — подпроект 3.
    task = Task { @UIActor [self] in
      while !Task.isCancelled {
        tick(Float(CACurrentMediaTime()))
        scene.commit()
        try? await Task.sleep(for: .milliseconds(8))
      }
    }
  }

  func stop() { task?.cancel(); task = nil }

  private func buildGrid() {
    for r in 0..<40 {
      let row = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 18), maxSize: SIMD2(.infinity, 18)))
      let h = scene.tree.makeNode(.hstack, layout: LayoutProps(spacing: 2))
      scene.tree.appendChild(row, to: scene.root); scene.tree.appendChild(h, to: row)
      for c in 0..<50 {
        let cell = scene.tree.makeNode(.rect, layout: LayoutProps(flexGrow: 1),
                                       paint: PaintProps(fill: RGBA(r: 0.3 + Float(c) / 100, g: 0.5, b: 0.2 + Float(r) / 80),
                                                         radii: c % 4 == 0 ? SIMD4(repeating: 3) : .zero))
        scene.tree.appendChild(cell, to: h)
      }
      rows.append(h)
    }
  }

  private func tick(_ t: Float) {
    for (i, row) in rows.enumerated() {
      var p = scene.tree.layout[Int(row)]
      p.spacing = 2 + 2 * sin(t * 2 + Float(i) * 0.3)
      scene.tree.setLayout(row, p)
    }
  }
}
```

- [ ] **Step 2: AppDelegate.swift (полная замена)**

```swift
import UIKit
import Blink

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  var window: UIWindow?
  func application(_ app: UIApplication, didFinishLaunchingWithOptions opts: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    let w = UIWindow(frame: UIScreen.main.bounds)
    w.rootViewController = DemoViewController()
    w.makeKeyAndVisible()
    window = w
    return true
  }
}

/// Две сцены: дерево 2k нод с relayout (по умолчанию) и 20k rect напрямую в DisplayList. Двойной тап переключает.
final class DemoViewController: UIViewController {
  private var loop: FrameLoop?
  private var overlayTimer: Timer?
  private let stress = StressScene(count: 20_000)
  private let tree = TreeDemo(viewport: SIMD2(393, 852))
  private var useTree = true
  private let label = UILabel()

  isolated deinit {
    overlayTimer?.invalidate(); loop?.stop()
    let tree = tree
    Task { @UIActor in tree.stop() }
  }

  override func loadView() { view = BlinkHostView(frame: .zero) }

  override func viewDidLoad() {
    super.viewDidLoad()
    label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    label.textColor = .white; label.numberOfLines = 0
    label.backgroundColor = UIColor.black.withAlphaComponent(0.6)
    view.addSubview(label)
    let tap = UITapGestureRecognizer(target: self, action: #selector(toggleScene))
    tap.numberOfTapsRequired = 2
    view.addGestureRecognizer(tap)
    // Таймер тикает на main run loop, замыкание @Sendable — прыгаем обратно в изоляцию.
    overlayTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshOverlay() }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if loop == nil { attachScene() }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    label.frame = CGRect(x: 8, y: view.safeAreaInsets.top + 8, width: 270, height: 76)
    let vp = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
    stress.viewport = vp
    let tree = tree
    Task { @UIActor in tree.scene.viewport = vp }
  }

  @objc private func toggleScene() { useTree.toggle(); attachScene() }

  /// Новый FrameLoop на каждое переключение: FrameLoop не умеет start() после stop().
  private func attachScene() {
    loop?.stop()
    let tree = tree, useTree = useTree
    Task { @UIActor in if useTree { tree.start() } else { tree.stop() } }
    loop = try! (view as! BlinkHostView).attach(useTree ? tree.scene.source : stress)
  }

  private func refreshOverlay() {
    guard let r = loop?.stats else { return }
    let ms = { (s: Double) in s * 1000 }
    if useTree {
      let u = tree.scene.stats
      label.text = String(format: " tree 2k  fps %.0f\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          r.fps, ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
    } else {
      label.text = String(format: " stress 20k  fps %.0f\n encode avg %.2f ms  p99 %.2f ms", r.fps, ms(r.average(.encode)), ms(r.p99(.encode)))
    }
  }
}
```

- [ ] **Step 3: Сгенерировать, собрать, запустить на симуляторе, скриншот**

```bash
cd Demo && xcodegen generate && cd ..
xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet
xcrun simctl boot 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 2>/dev/null
xcrun simctl install 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app
xcrun simctl launch 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 dev.blink.BlinkDemo
sleep 3; xcrun simctl io 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 screenshot <scratchpad>/blink-tree-demo.png
```
Открыть скриншот (Read) и проверить: 40 рядов цветных ячеек, ряды «дышат» (spacing меняется), оверлей показывает fps и ненулевые layout/snapshot/encode. На симуляторе fps 60 и времена больше — ожидаемо.

- [ ] **Step 4: Запуск на устройстве (делает пользователь)**

Открыть `Demo/BlinkDemo.xcodeproj` в Xcode, iPhone, Release. Ожидание: fps 120, layout + snapshot ≤ 1 мс, encode ≤ 3 мс. Двойной тап — сцена 20k rect (проверка подпроекта 1: fps 120, encode ≤ 3 мс). Записать числа.

- [ ] **Step 5: Commit** `feat: BlinkDemo tree scene on UIActor with stage overlay`

---

## Проверка плана по спеку

- §2 (чистота): `RenderTree.layout`, `SnapshotBuilder.build`, `DisplayListBuilder.build` — чистые (`inout`, без времени и замыканий); время, Mutex, publish — в `Scene`/`SnapshotSource` (Tasks 3–7).
- §3 (потоки): дерево только на `UIActor` (Task 7), render thread берёт snapshot через `SnapshotSource` (Task 6), неизменённый snapshot → кадр не рисуется (`generation`), UIActor не успел → рисуется предыдущий (render thread просто видит тот же generation). Scroll offsets в render thread — подпроект 5.
- §4 (данные): SoA, Int32, связный список, free list, dirty-флаги с распространением вверх (Task 2); «0 malloc за кадр» (Task 8). Отклонения записаны в «Решения по спеку» 1–3, 5.
- §5 (layout): модель Flutter, `BoxConstraints`, контейнеры `HStack/VStack/ZStack/Padding/Frame/Spacer`, лист `Rect` (Tasks 3–4); `Text/Image/Island` — подпроекты 4, 7; кэш constraints (Task 3, тест пропуска в Tasks 3–4).
- §12 (диагностика): signposts на layout/snapshot и `FrameStats` (Task 7), оверлей (Task 9), сцена «2k с re-layout каждый кадр» как бенч и assert 0 malloc (Task 8), unit-тесты layout без Metal (Tasks 3–4).
- §13.2: все пять пунктов (SoA-дерево, flex layout, dirty tracking, кэш constraints, snapshot с culling) покрыты Tasks 2–5.
