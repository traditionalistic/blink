# Scroll, List, Input Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Скролл, List и ввод в Blink: scroll-ноды, которые прокручивает скрытый `UIScrollView`, а его смещение render thread читает сам (скролл не ждёт UIActor); виртуализированный `List` на 100k строк с кэшем высот и prefetch по направлению прокрутки; hit-test по snapshot'у и жесты tap / long press / drag; вытеснение картинок и отложенное освобождение слотов текстур; бенчмарк «список 100k при скролле» и пятая сцена демо.

**Architecture:** Scroll-нода (`NodeKind.scroll`) — стек по своей оси с неограниченной main-осью; её id, размер контента и последнее известное UIActor смещение лежат в side-массиве `scrolls`. Правда о смещении — `UIScrollView` на main, он пишет в `ScrollOffsets` (Mutex-таблица id → offset с версией); render thread в начале кадра читает сдвиги и сдвигает op'ы внутри `pushScroll…popScroll`, UIActor в начале commit переносит смещения в дерево и пересобирает culling и окно `List`. `List` — scroll-нода плюс `.list`-нода, чьи дети — только строки окна (ForEach по срезу данных); высоты всех строк — в дереве Фенвика в Double, строки ставятся от начала окна, поэтому 4.4M pt контента не упираются в точность Float. Цели жестов — `PaintProps.hitID/hitMask` → `.hit`-op'ы в snapshot'е; host view делает hit-test на main и шлёт событие на UIActor, где id находит обработчик.

**Tech Stack:** Swift 6 (strict concurrency), UIKit (`UIScrollView`, `UIGestureRecognizer`), Metal (bindless `TextureTable`), Synchronization (`Mutex`, `Atomic`), Swift Testing, XCTest-бенчмарки с `MallocCounter`, xcodegen.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (разделы 1, 2, 3, 6, 7, 8, 10, 12, 13.5). Подпроекты 1–4 в `main` (27d40cb): `RenderTree`, `Layout`, `FrameSnapshot`/`SnapshotBuilder`, `DisplayListBuilder`, `SnapshotSource`, `FrameLoop`, `BlinkHostView`, `Renderer`, `TextureTable`, `GlyphAtlas`, `ImageStore`, `Scene`, `Reconciler`, `ElementStore`, `ForEach`, `State`, `Environment`, `Text`, `Image`, бенчмарки, `MallocCounter`.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac. UIKit — только в файлах под `#if canImport(UIKit)` (`Render/HostView.swift`, `Render/FrameLoop.swift`) и в тестах под тем же условием.
- Swift 6, strict concurrency. Таблицы, которые читают несколько потоков (`ScrollOffsets`, очередь декода, inbox картинок, наблюдатель скроллов в `Scene`) — под `Mutex`; флаги — `Atomic`. Классы одного потока документируются («только render thread», «только main») и помечаются `@unchecked Sendable` только с объяснением. Новых `nonisolated(unsafe)` нет.
- Чистота (спек §2): `SnapshotBuilder.build` — чистая функция (дерево, root, viewport); `HitTester.hit` — чистая (snapshot, сдвиги, точка, маска); `DisplayListBuilder.build` детерминирован по snapshot'у и сдвигам (атлас — мемоизация растеризации, `.image` запускает декод — побочный эффект, как и раньше). Replay-тест со скроллом и тапом (Task 9).
- Аллокации: тихий `commit()` — 0 malloc (существующий assert); кадр render-стороны «только offset» (тот же snapshot, новый сдвиг) — 0 malloc в Release (Task 9 assert); кадр, в который въезжают новые строки, аллоцирует (печатается).
- Бюджет на устройстве (спек §1, §12): «список 100k при скролле» — UIActor (commit кадра прокрутки) ≤ 4 мс, render thread (`nextFrame`) ≤ 3 мс. Asserts только `#if os(iOS) && !targetEnvironment(simulator)`.
- Числа (решения 5, 10): `ScrollTuning.ahead = 1.5`, `ScrollTuning.behind = 0.5`, `ScrollTuning.snapshotOverscan = 2`; `TextureTable.reuseDelay = 4`; `ImageStore.budget = 64 << 20`, `ImageStore.slotReserve = 4`; `DecodeQueue.workers = 2`, `DecodeQueue.staleFrames = 30`; commit сводит окно `List` не больше чем за 3 прохода.
- Размеры: `Node` остаётся 28 байт, `Element` — 40, `MemoryLayout<PaintProps>.stride` остаётся 112 (`hitID` + `hitMask` ложатся в хвостовой padding).
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`. `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. `MallocCounter` только из XCTest и никогда внутри autoclosure `XCTAssert…` (считать в локальную переменную). UIKit-тесты (`HostScrollTests`) идут только в `TEST-IOS`; пиксельные тесты с квадами на симуляторе выключены (нет bindless).
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях (for-in по ContiguousArray в Debug аллоцирует); SourceKit-диагностика в редакторе бывает устаревшей — верить только `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Scroll-нода** — `NodeKind.scroll`: сама занимает предложенное (`c.biggest`), дети раскладываются стеком по её оси (как `VStack`/`HStack`, spacing и alignment — из её `LayoutProps`) с неограниченной main-осью; размер стека — `contentSize` в `ScrollPayload`. Side-массив `scrolls` (как `texts`): стабильный `id` (ключ `ScrollOffsets` и `UIScrollView` на main, не переиспользуется в дереве), ось, `contentSize`, `offset` — последнее смещение, которое видел UIActor, и `direction` — знак последнего сдвига. Декларативный `ScrollView` ставит на ноду `flexGrow 1`: в стеке скролл забирает свободное место, а не схлопывается до нуля.
2. **Правда о смещении — `UIScrollView` на main** (спек §7). Он пишет в `ScrollOffsets` — `Mutex`-таблицу `id → SIMD2<Double>` с версией (спек говорит «атомарно»: один замок на кадр, а не lock-free — таблица маленькая, писатель один). Render thread в начале кадра берёт сдвиги всех скроллов snapshot'а под одним замком и перерисовывает кадр при смене версии даже без нового snapshot'а (спек §3: «пропуск layout не роняет fps скролла»). UIActor переносит смещения в дерево в начале `commit` (`setScrollOffset` → `paintGeneration`, snapshot пересобирается без layout). Смещения удалённых скроллов убирает `Scene` по `RenderTree.freedScrollIDs`, а не host view: скролл, выпавший из snapshot'а по culling'у, при возвращении получает прежнее смещение.
3. **Op-пространство скролла.** Op'ы между `pushScroll` и `popScroll` лежат в координатах, где экран = op − Σ(offset − anchor) по вложенным скроллам. `anchor` — content-координата, от которой отсчитаны op'ы: 0 у `ScrollView`, `base` окна у `List`. Разность `offset − anchor` считается в Double: у 100k строк по 44 pt y доходит до 4.4M, где шаг Float — 0.5 pt, и строки дрожали бы на 1–2 px. `ScrollInfo` в snapshot'е: id, ось, родитель, frame (op-пространство родителя), `origin` в координатах superview `UIScrollView` (сцена или контент родительского скролла), `contentSize`, `anchor`, `offset` UIActor.
4. **Culling и prefetch.** Внутри скролла snapshot держит контент в пределах `snapshotOverscan = 2` экранов по main-оси с каждой стороны от видимой части под смещением UIActor: render thread дорисует сдвиг, пока UIActor не пересобрал snapshot. `DisplayListBuilder` рисует текст и картинки только если они пересекают текущий clip, но для остальных готовит их (размещает глифы → растеризация в атлас, `resolve` картинки → декод): это prefetch строк за краем. Rect'ы не отсекаются на render thread — их режет scissor.
5. **`List`** = scroll-нода + единственный ребёнок `.list`-нода. Дети `.list` — только строки окна `first..<first+built` по порядку; высоты всех строк — `RowHeights` (дерево Фенвика в Double: `set`/`prefix`/`index(at:)` за O(log n)); ещё не построенные строки — по оценке `estimatedRowHeight`. Layout `.list` меряет строки (ширина tight, высота своя), пишет высоты в `RowHeights` и ставит строки от `base = prefix(first)`; размер ноды — (ширина, сумма всех высот). Окно (`RenderTree.listRange`) — строки в [offset − behind, offset + размер + ahead]: `ahead = 1.5` экрана по направлению последнего сдвига, `behind = 0.5` назад, в покое — по экрану в обе стороны. Строки реконсилируются `ForEach` по срезу данных (сопоставление по id в пределах окна), каждая — в обёртке `_ListRow` (одна `.zstack`-нода на строку). `Scene.commit` после layout сверяет окно каждого `List` с нужным и помечает элемент `List` на пересборку; сводит не больше чем за 3 прохода, иначе планирует следующий commit.
6. **Оценка высоты — фиксированная** на `List`; якоря прокрутки нет (строки выше экрана, измеренные не по оценке, сдвигают видимое — ponytail). Смена числа строк — `resize` с конца: вставка в середину сдвигает кэш высот до повторного измерения.
7. **Цели жестов** — `PaintProps.hitID` (UInt32, 0 — нет) и `hitMask` (`GestureMask`: tap, longPress, drag). `SnapshotBuilder` кладёт `.hit`-op с индексом в `hits` для каждой такой ноды, пересекающей clip. `HitTester` идёт по op'ам вперёд со стеками clip'ов и сдвигов и берёт последнюю в painter's order цель с нужной маской: из вложенных побеждает внутренняя, ноды без целей не заслоняют (ponytail). Адресация — по id, а не по `Op.node` (слот ноды переиспользуется).
8. **Жесты host view**: `UITapGestureRecognizer`, `UILongPressGestureRecognizer`, `UIPanGestureRecognizer` на `BlinkHostView`; hit-test на main по последнему snapshot'у и текущим смещениям (`SnapshotSource.hitTest`), событие → `Scene.dispatch` → UIActor → `ElementStore.gestures[id]` (`GestureBox`) → замыкание. Цель drag берётся в точке касания (делегат `gestureRecognizerShouldBegin`); нет цели — pan не начинается и не мешает скроллам. ponytail: drag внутри скролла — UIKit может отдать жест `UIScrollView`; `predictedTouches` и сэмплинг касаний перед кадром не делаются (коалесцированный commit и так видит последнее состояние).
9. **Зеркало `UIScrollView`**: по `BlinkScrollView` на `ScrollInfo.id`, вложенный скролл — subview родительского (UIKit сам двигает его с контентом и разводит жесты); frame из `origin` и размера, `contentSize`, `contentInsetAdjustmentBehavior = .never`. `Scene` зовёт наблюдателя (`observeScrolls`), когда геометрия скроллов в опубликованном snapshot'е изменилась (смещение и anchor геометрией не считаются); host синхронизирует зеркало на main. Новый `UIScrollView` получает смещение из `ScrollOffsets`, если оно там есть.
10. **Картинки** (долги подпроекта 4): `ImageStore` вытесняет готовые картинки LRU по кадру последнего использования, когда байт больше `budget` (64 МБ) или слотов (свободных + возвращающихся) меньше `slotReserve` (4); картинка, нужная на прошлом кадре, не вытесняется. `TextureTable.retire` отдаёт слот обратно только через `reuseDelay = 4` построенных кадров (кадры в полёте читают старую запись argument buffer'а); `unregister` удаляется. Декод — `DecodeQueue`: LIFO (свежий запрос — то, что въезжает на экран, — первым), не больше 2 декодов одновременно, запрос, не подтверждённый render thread'ом 30 кадров, выбрасывается без декода (и при приходе в inbox — тоже). `Image(named:)` без ресурса — лог и пустой источник вместо тихого пути в CWD.
11. **Демо**: пятая сцена «list 100k» (картинка, заголовок, описание в 1–2 строки, галочка по тапу — состояние в родителе); сцены переключаются тапом двумя пальцами, одиночный тап принадлежит сцене.

## Отложено (не в этом плане)

Якорь прокрутки при переизмерении строк выше экрана; вставки в середину `List` с переносом кэша высот по id; горизонтальный `List`; `List` с разделителями, секциями, swipe-actions; программная прокрутка (`scrollTo`); `predictedTouches` и сэмплинг касаний перед кадром; приоритет drag над скроллом; заслонение hit-test'а непрозрачными нодами без целей; скролл, съедающий тап, который остановил инерцию; вытеснение и вторая страница атласа глифов; вытеснение `ImageRegistry` (`.data`-источники держат байты); intrinsic size картинки; вытеснение/квантование `FontTable` (подпроект 6 — там анимируется размер шрифта); `Unmanaged`-доступ к `ShapedText`; показ `droppedGlyphs` в оверлее; инкрементальный snapshot; transforms (спек §4) в hit-test'е.

## File Structure

```
Sources/Blink/
  Core/Rect.swift                  (modify) contains(_:)
  Tree/Scroll.swift                Axis, ScrollTuning, ScrollPayload, ListPayload, RowHeights, API scroll/list в RenderTree, listRange
  Tree/RenderTree.swift            (modify) NodeKind.scroll/.list, scrolls/lists + free lists, freedScrollIDs, free()
  Tree/Layout.swift                (modify) layoutScroll, layoutList
  Tree/Props.swift                 (modify) GestureMask, PaintProps.hitID/hitMask
  Tree/FrameSnapshot.swift         (modify) OpKind .pushScroll/.popScroll/.hit, ScrollInfo, HitTarget, scrolls, hits; SnapshotBuilder: scroll/list/hit
  Tree/HitTest.swift               HitTester
  Tree/DisplayListBuilder.swift    (modify) scrollDeltas, сдвиг op'ов, prepare-only для текста/картинок вне clip
  Tree/Scene.swift                 (modify) scrollOffsets, syncScrolls, observeScrolls, scrollDidChange, freedScrollIDs, окно List в commit, dispatch/handle
  Render/ScrollOffsets.swift       ScrollOffsets
  Render/DisplayList.swift         (modify) стек сдвигов
  Render/SnapshotSource.swift      (modify) scrollOffsets, перерисовка по версии смещений, hitTest, scrolls, images.beginFrame
  Render/HostView.swift            (modify) attach(scene:), BlinkScrollView, зеркало скроллов, жесты
  Render/TextureTable.swift        (modify) retire/recycle вместо unregister
  Render/ImageStore.swift          (modify) LRU, budget, номер кадра, DecodeQueue, Inbox
  View/ScrollView.swift            ScrollView
  View/List.swift                  List, _ListRow, ListBox, Reconciler.reconcileList
  View/Gestures.swift              GestureEvent, DragValue, GestureBox, _GestureModifier, onTapGesture/onLongPressGesture/onDrag
  View/ElementStore.swift          (modify) gestures, register, free()
  View/Primitives.swift            (modify) Image(named:) без ресурса
Tests/BlinkTests/
  ScrollTreeTests.swift, SnapshotScrollTests.swift, ScrollRenderTests.swift, HitTestTests.swift,
  ScrollViewTests.swift, ListTests.swift, GestureTests.swift, HostScrollTests.swift (UIKit),
  ImageEvictionTests.swift, ScrollReplayTests.swift
Tests/BlinkBenchmarks/
  ListBenchmark.swift
Demo/Sources/
  ListDemo.swift                   ListRowView, ListScreen, ListDemo (аватары — PNG во временной папке)
  AppDelegate.swift                (modify) пятая сцена, attach(scene:), переключение тапом двумя пальцами
```

---

### Task 1: Scroll- и list-ноды в `RenderTree`, `RowHeights`, layout

**Files:**
- Create: `Sources/Blink/Tree/Scroll.swift`
- Modify: `Sources/Blink/Tree/RenderTree.swift` (NodeKind, хранимые свойства, `free`)
- Modify: `Sources/Blink/Tree/Layout.swift` (switch в `layoutNode`, `layoutScroll`, `layoutList`)
- Test: `Tests/BlinkTests/ScrollTreeTests.swift`

**Interfaces:**
- Consumes: `RenderTree.makeNode/markNeedsLayout/removeSubtree/layout(root:constraints:)`, `layoutStack(_:_:main:)` (private в Layout.swift — вызывается из того же файла), `BoxConstraints.biggest/constrain`.
- Produces:
  - `enum Axis: UInt8 { case horizontal = 0, vertical = 1 }` (rawValue — индекс main-оси)
  - `enum ScrollTuning { static let ahead: Double = 1.5; static let behind: Double = 0.5; static let snapshotOverscan: Float = 2 }`
  - `struct ScrollPayload { node: Int32; id: UInt32; axis: Axis; contentSize: SIMD2<Float>; offset: SIMD2<Double>; direction: Int8 }`
  - `struct ListPayload { node: Int32; heights: RowHeights; first: Int32; built: Int32; owner: Int32; base: Double }`
  - `struct RowHeights { heights; estimate; count; total; init(count:estimate:); resize(_:); set(_:_:); prefix(_:) -> Double; index(at:) -> Int }`
  - `NodeKind.scroll`, `NodeKind.list`; `RenderTree.scrolls`, `RenderTree.lists`, `RenderTree.freedScrollIDs: ContiguousArray<UInt32>`
  - `RenderTree.makeScroll(_ axis: Axis, layout: LayoutProps = LayoutProps(flexGrow: 1), paint: PaintProps = PaintProps()) -> Int32`
  - `RenderTree.setScroll(_ i: Int32, axis: Axis)`, `RenderTree.scroll(_ i: Int32) -> ScrollPayload`, `RenderTree.setScrollOffset(_ i: Int32, _ o: SIMD2<Double>)`
  - `RenderTree.makeList(count: Int = 0, estimate: Float = 44) -> Int32`, `RenderTree.list(_ i: Int32) -> ListPayload`, `RenderTree.setListCount(_ i: Int32, _ count: Int)`, `RenderTree.setListWindow(_ i: Int32, first: Int, built: Int, owner: Int32 = -1)`, `RenderTree.listRange(_ i: Int32) -> Range<Int>`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ScrollTreeTests.swift`:

```swift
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
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`RowHeights`, `makeScroll`, `NodeKind.scroll` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/RenderTree.swift` — в `NodeKind` после `case zstack, hstack, vstack` добавить:

```swift
  case scroll                  // стек по своей оси с прокруткой, payload → scrolls (Scroll.swift)
  case list                    // строки List: единственный ребёнок .scroll, payload → lists
```

В `struct RenderTree` рядом с `texts`/`freeTexts`/`textCache` добавить хранимые свойства:

```swift
  /// Side-массивы scroll- и list-нод (Scroll.swift): нода ссылается через Node.payload, слоты — со своими free list.
  public internal(set) var scrolls: ContiguousArray<ScrollPayload> = []
  var freeScrolls: ContiguousArray<Int32> = []
  var nextScrollID: UInt32 = 0
  /// id скроллов, освобождённых с прошлого commit: Scene убирает их смещения из ScrollOffsets (решение 2).
  public internal(set) var freedScrollIDs: ContiguousArray<UInt32> = []
  public internal(set) var lists: ContiguousArray<ListPayload> = []
  var freeLists: ContiguousArray<Int32> = []
```

В `private mutating func free(_ i: Int32)` заменить блок `if nodes[n].kind == .text, … { … }` на:

```swift
    let payload = nodes[n].payload
    if payload != RenderTree.none {
      switch nodes[n].kind {
      case .text:
        texts[Int(payload)] = TextPayload(props: TextProps(""), shaped: nil)   // слот во free list не держит строку
        freeTexts.append(payload)
      case .scroll:
        freedScrollIDs.append(scrolls[Int(payload)].id)
        scrolls[Int(payload)].node = RenderTree.none
        freeScrolls.append(payload)
      case .list:
        lists[Int(payload)] = ListPayload(node: RenderTree.none, heights: RowHeights())   // отпустить высоты
        freeLists.append(payload)
      default: break
      }
    }
```

`Sources/Blink/Tree/Scroll.swift`:

```swift
/// Ось прокрутки; rawValue — индекс main-оси в SIMD2 (как `main` в layoutStack).
@frozen public enum Axis: UInt8, Sendable { case horizontal = 0, vertical = 1 }

/// Запасы вокруг видимой части скролла, в долях его размера по main-оси (решения 4, 5).
public enum ScrollTuning {
  /// List держит построенными строки на столько экранов вперёд по направлению последнего сдвига — prefetch:
  /// шейпинг, растеризация глифов, декод картинок успевают до появления строки на экране…
  public static let ahead: Double = 1.5
  /// …и на столько назад. В покое (сдвигов ещё не было) — по экрану в обе стороны.
  public static let behind: Double = 0.5
  /// Snapshot держит контент скролла в пределах стольких экранов с каждой стороны видимого: render thread
  /// дорисует сдвиг, пока UIActor не пересобрал snapshot. Обязан быть ≥ ahead: иначе prefetch-строки не попадут
  /// в snapshot и render thread их не подготовит.
  public static let snapshotOverscan: Float = 2
}

/// Side-массив scroll-нод (решение 1). `id` стабилен на время жизни ноды и не переиспользуется в дереве: ключ
/// ScrollOffsets и UIScrollView на main. `offset` — последнее смещение, которое видел UIActor (culling snapshot'а,
/// окно List); правда о смещении — ScrollOffsets (решение 2).
public struct ScrollPayload: Sendable {
  public internal(set) var node: Int32                  // none — слот свободен
  public internal(set) var id: UInt32
  public internal(set) var axis: Axis
  public internal(set) var contentSize: SIMD2<Float> = .zero   // пишет layout
  public internal(set) var offset: SIMD2<Double> = .zero
  public internal(set) var direction: Int8 = 0          // знак последнего сдвига по main-оси: куда List делает prefetch
}

/// Side-массив .list-нод (решение 5). Дети ноды — строки first..<first+built по порядку; их frames отсчитаны от
/// base = prefix(first), а не от начала контента: у 100k строк по 44 pt y доходит до 4.4M, где шаг Float — 0.5 pt.
public struct ListPayload: Sendable {
  public internal(set) var node: Int32
  public internal(set) var heights: RowHeights
  public internal(set) var first: Int32 = 0
  public internal(set) var built: Int32 = 0
  /// Элемент List, который строит окно: Scene помечает его needsBuild, когда нужное окно разошлось с построенным.
  /// -1 — дерево собрано императивно, окно ведёт вызывающий.
  public internal(set) var owner: Int32 = -1
  public internal(set) var base: Double = 0             // content-y верха окна, пишет layout
}

/// Высоты строк List с префиксными суммами (дерево Фенвика) в Double: 100k строк × 44 pt в Float теряют 0.5 pt.
/// set / prefix / index(at:) — O(log n), resize — O(n). До первого layout строки её высота — оценка (решение 6).
public struct RowHeights: Sendable {
  public private(set) var heights: ContiguousArray<Float> = []
  private var tree: ContiguousArray<Double> = [0]       // 1-based; tree[0] не используется
  public private(set) var estimate: Float = 44

  public init() {}
  public init(count: Int, estimate: Float) {
    self.estimate = estimate
    resize(count)
  }

  public var count: Int { heights.count }
  public var total: Double { prefix(heights.count) }

  /// Новые строки получают оценку, лишние отрезаются с конца; дерево строится заново за O(n).
  public mutating func resize(_ n: Int) {
    if n < heights.count { heights.removeLast(heights.count - n) }
    else { heights.append(contentsOf: repeatElement(estimate, count: n - heights.count)) }
    tree = ContiguousArray(repeating: 0, count: n + 1)
    var i = 1
    while i <= n {
      tree[i] += Double(heights[i - 1])
      let j = i + (i & -i)
      if j <= n { tree[j] += tree[i] }
      i += 1
    }
  }

  public mutating func set(_ row: Int, _ h: Float) {
    let d = Double(h) - Double(heights[row])
    guard d != 0 else { return }
    heights[row] = h
    var k = row + 1
    while k < tree.count { tree[k] += d; k += k & -k }
  }

  /// Сумма высот строк [0, row).
  public func prefix(_ row: Int) -> Double {
    var s = 0.0, k = row
    while k > 0 { s += tree[k]; k -= k & -k }
    return s
  }

  /// Строка, которой принадлежит content-y: последняя с prefix ≤ y; y < 0 → 0, y за концом → последняя.
  public func index(at y: Double) -> Int {
    let n = heights.count
    guard n > 0 else { return 0 }
    var pos = 0, rem = y, step = 1
    while step * 2 <= n { step *= 2 }
    while step > 0 {
      if pos + step <= n && tree[pos + step] <= rem { pos += step; rem -= tree[pos] }
      step /= 2
    }
    return min(pos, n - 1)
  }
}

extension RenderTree {
  /// Scroll-нода. flexGrow 1 по умолчанию: в стеке скролл забирает свободное место, а не схлопывается до нуля
  /// (своего размера по main-оси у него нет).
  public mutating func makeScroll(_ axis: Axis, layout l: LayoutProps = LayoutProps(flexGrow: 1), paint p: PaintProps = PaintProps()) -> Int32 {
    let n = makeNode(.scroll, layout: l, paint: p)
    setScroll(n, axis: axis)
    return n
  }

  /// Свежей scroll-ноде (payload none) выделяет payload с новым id; у существующей меняет ось (→ needsLayout).
  public mutating func setScroll(_ i: Int32, axis: Axis) {
    precondition(nodes[Int(i)].kind == .scroll, "setScroll на ноде \(nodes[Int(i)].kind)")
    let p = nodes[Int(i)].payload
    if p == RenderTree.none {
      nextScrollID &+= 1
      let s = ScrollPayload(node: i, id: nextScrollID, axis: axis)
      if let slot = freeScrolls.popLast() { scrolls[Int(slot)] = s; nodes[Int(i)].payload = slot }
      else { scrolls.append(s); nodes[Int(i)].payload = Int32(scrolls.count - 1) }
      markNeedsLayout(i)
    } else if scrolls[Int(p)].axis != axis {
      scrolls[Int(p)].axis = axis
      scrolls[Int(p)].direction = 0
      markNeedsLayout(i)
    }
  }

  public func scroll(_ i: Int32) -> ScrollPayload { scrolls[Int(nodes[Int(i)].payload)] }

  /// Смещение, которое видит UIActor (Scene переносит его из ScrollOffsets в начале commit). Layout не трогает;
  /// culling snapshot'а — трогает, отсюда paintGeneration.
  public mutating func setScrollOffset(_ i: Int32, _ o: SIMD2<Double>) {
    let p = Int(nodes[Int(i)].payload)
    let old = scrolls[p].offset
    guard old != o else { return }
    let m = Int(scrolls[p].axis.rawValue)
    if o[m] != old[m] { scrolls[p].direction = o[m] > old[m] ? 1 : -1 }
    scrolls[p].offset = o
    paintGeneration &+= 1
  }

  /// .list-нода — строки List (решение 5). Должна быть единственным ребёнком вертикальной .scroll.
  public mutating func makeList(count: Int = 0, estimate: Float = 44) -> Int32 {
    let n = makeNode(.list)
    let l = ListPayload(node: n, heights: RowHeights(count: count, estimate: estimate))
    if let slot = freeLists.popLast() { lists[Int(slot)] = l; nodes[Int(n)].payload = slot }
    else { lists.append(l); nodes[Int(n)].payload = Int32(lists.count - 1) }
    return n
  }

  public func list(_ i: Int32) -> ListPayload { lists[Int(nodes[Int(i)].payload)] }

  /// Число строк: новые получают оценку, лишние отрезаются с конца (решение 6). Не изменилось — ничего.
  public mutating func setListCount(_ i: Int32, _ count: Int) {
    let p = Int(nodes[Int(i)].payload)
    guard lists[p].heights.count != count else { return }
    lists[p].heights.resize(count)
    markNeedsLayout(i)
  }

  /// Окно построенных строк: дети ноды — строки first..<first+built по порядку. Смена окна → needsLayout (base).
  public mutating func setListWindow(_ i: Int32, first: Int, built: Int, owner: Int32 = -1) {
    let p = Int(nodes[Int(i)].payload)
    lists[p].owner = owner
    guard lists[p].first != Int32(first) || lists[p].built != Int32(built) else { return }
    lists[p].first = Int32(first)
    lists[p].built = Int32(built)
    markNeedsLayout(i)
  }

  /// Строки, которые должны быть построены (решение 5): под смещением скролла-родителя [offset − before,
  /// offset + размер + after], где по направлению последнего сдвига запас ahead экранов, против — behind, в покое —
  /// по экрану. До первого layout размер скролла 0: окно — одна строка под offset (Scene достроит после layout).
  public func listRange(_ i: Int32) -> Range<Int> {
    let l = lists[Int(nodes[Int(i)].payload)]
    let n = l.heights.count
    guard n > 0 else { return 0..<0 }
    let s = nodes[Int(i)].parent
    precondition(s != RenderTree.none && nodes[Int(s)].kind == .scroll, ".list \(i) — не ребёнок .scroll")
    let sp = scrolls[Int(nodes[Int(s)].payload)]
    precondition(sp.axis == .vertical, "List только вертикальный")
    let extent = Double(frames[Int(s)].size.y)
    let o = sp.offset.y
    let before = extent * (sp.direction < 0 ? ScrollTuning.ahead : sp.direction > 0 ? ScrollTuning.behind : 1)
    let after = extent * (sp.direction > 0 ? ScrollTuning.ahead : sp.direction < 0 ? ScrollTuning.behind : 1)
    let lo = l.heights.index(at: o - before)
    let hi = min(n, l.heights.index(at: o + extent + after) + 1)
    return lo..<hi
  }
}
```

`Sources/Blink/Tree/Layout.swift` — в `switch nodes[n].kind` внутри `layoutNode` после `case .vstack:` добавить:

```swift
    case .scroll: size = layoutScroll(n, c)
    case .list: size = layoutList(n, c)
```

И в `extension RenderTree` (рядом с `layoutStack`) добавить:

```swift
  /// Scroll (решение 1): сам занимает предложенное, дети — стек по его оси с неограниченной main-осью; размер
  /// стека — contentSize в payload (его прокручивает UIScrollView).
  private mutating func layoutScroll(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let payload = nodes[n].payload
    precondition(payload != RenderTree.none, "scroll-нода \(n) без setScroll")
    let p = Int(payload)
    let size = c.biggest
    let main = Int(scrolls[p].axis.rawValue)
    var cc = BoxConstraints(min: .zero, max: size)
    cc.max[main] = .infinity
    scrolls[p].contentSize = layoutStack(n, cc, main: main)
    return size
  }

  /// Строки List (решение 5): ширина — вся предложенная, высота строки — своя (tight width, высота без предела).
  /// Измеренные высоты уходят в RowHeights; строки ставятся подряд от base (верх окна). Размер ноды — (ширина,
  /// сумма высот всех строк: построенные — измеренные, остальные — по оценке или прошлому замеру).
  private mutating func layoutList(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let p = Int(nodes[n].payload)
    let w = c.hasBoundedWidth ? c.max.x : c.min.x
    let rc = BoxConstraints(min: SIMD2(w, 0), max: SIMD2(w, .infinity))
    let first = Int(lists[p].first)
    var row = first
    var y: Float = 0
    var child = nodes[n].firstChild
    while child != RenderTree.none {
      let k = Int(child)
      let s = layoutNode(child, rc)
      lists[p].heights.set(row, s.y)
      frames[k].origin = SIMD2(0, y)
      y += s.y
      row += 1
      child = nodes[k].nextSibling
    }
    assert(row - first == Int(lists[p].built), "у .list \(n) \(row - first) детей, а окно — \(lists[p].built) строк")
    lists[p].base = lists[p].heights.prefix(first)
    return c.constrain(SIMD2(w, Float(lists[p].heights.total)))
  }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая новые `ScrollTreeTests`; существующие не меняются.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Scroll.swift Sources/Blink/Tree/RenderTree.swift Sources/Blink/Tree/Layout.swift Tests/BlinkTests/ScrollTreeTests.swift
git commit -m "feat: scroll- и list-ноды в RenderTree, RowHeights, layout скролла и строк" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 2: Snapshot — scroll-op'ы, `ScrollInfo`, culling с запасом, hit-op'ы

**Files:**
- Modify: `Sources/Blink/Tree/Props.swift` (`GestureMask`, `PaintProps.hitID/hitMask`)
- Modify: `Sources/Blink/Tree/FrameSnapshot.swift` (`OpKind`, `ScrollInfo`, `HitTarget`, `scrolls`, `hits`, `SnapshotBuilder`)
- Test: `Tests/BlinkTests/SnapshotScrollTests.swift`

**Interfaces:**
- Consumes (Task 1): `NodeKind.scroll/.list`, `RenderTree.scrolls/lists`, `ScrollPayload`, `ListPayload.base`, `ScrollTuning.snapshotOverscan`, `RenderTree.makeScroll/makeList/setListWindow/setScrollOffset/scroll(_:)`.
- Produces:
  - `struct GestureMask: OptionSet { rawValue: UInt8; static tap, longPress, drag }`
  - `PaintProps.hitID: UInt32`, `PaintProps.hitMask: GestureMask`; `PaintProps.init(…, hitID: UInt32 = 0, hitMask: GestureMask = [])` (новые параметры — последние)
  - `FrameSnapshot.OpKind` += `.pushScroll, .popScroll, .hit`
  - `FrameSnapshot.ScrollInfo { id, axis, parent: Int32, frame: Rect, origin: SIMD2<Double>, contentSize: SIMD2<Float>, anchor: SIMD2<Double>, offset: SIMD2<Double>; func delta(_ o: SIMD2<Double>) -> SIMD2<Float>; func sameGeometry(_:) -> Bool; static func sameGeometry(_:_:) -> Bool }`
  - `FrameSnapshot.HitTarget { id: UInt32; mask: GestureMask }`
  - `FrameSnapshot.scrolls: ContiguousArray<ScrollInfo>`, `FrameSnapshot.hits: ContiguousArray<HitTarget>`
  - Op'ы скролла: `.pushClip(frame ∩ clip)`, `.pushScroll(paint = индекс в scrolls)`, …дети…, `.popScroll`, `.popClip`. `.hit`: `paint` = индекс в `hits`, `frame` — frame ноды.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/SnapshotScrollTests.swift`:

```swift
import Testing
@testable import Blink

/// Вертикальный скролл на весь viewport 100×100, контент — 60 полос по 50 pt. Offset UIActor 1000: видимо
/// [1000, 1100), snapshot держит ±2 экрана → [800, 1300) → полосы 16…25.
@Test func scrollSnapshotCullsAroundUIActorOffsetWithOverscan() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  var bars: [Int32] = []
  for _ in 0..<60 {
    let b = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)), paint: PaintProps(fill: .white))
    t.appendChild(b, to: s); bars.append(b)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 1000))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.map(\.kind) == [.pushClip, .pushScroll] + Array(repeating: .rect, count: 10) + [.popScroll, .popClip])
  let rects = snap.ops.filter { $0.kind == .rect }
  #expect(rects.first!.node == bars[16] && rects.last!.node == bars[25])
  #expect(rects.first!.frame.origin == SIMD2(0, 800))                  // op-пространство ScrollView = контент (anchor 0)
  #expect(snap.ops[0].frame == Rect(x: 0, y: 0, width: 100, height: 100))
  let info = snap.scrolls[0]
  #expect(snap.scrolls.count == 1 && info.id == t.scroll(s).id && info.offset == SIMD2(0, 1000) && info.parent == -1)
  #expect(info.contentSize == SIMD2(100, 3000) && info.origin == .zero && info.anchor == .zero)
  #expect(info.delta(SIMD2(0, 1010)) == SIMD2(0, 1010))
}

/// List: строки 10..<13 по 30 pt, base 440; op-кадры строк — от base, anchor = base; offset UIActor 450.
@Test func listRowsAreSnapshottedRelativeToWindowBase() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  let l = t.makeList(count: 100_000, estimate: 44)
  t.appendChild(s, to: root); t.appendChild(l, to: s)
  for _ in 0..<3 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 30), maxSize: SIMD2(.infinity, 30)), paint: PaintProps(fill: .white))
    t.appendChild(r, to: l)
  }
  t.setListWindow(l, first: 10, built: 3)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 450))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.filter { $0.kind == .rect }.map(\.frame.origin.y) == [0, 30, 60])
  #expect(snap.scrolls[0].anchor == SIMD2(0, 440) && snap.scrolls[0].delta(SIMD2(0, 450)) == SIMD2(0, 10))
  #expect(snap.scrolls[0].contentSize.y == Float(4_400_000 - 44 * 3 + 90))
}

/// Горизонтальный скролл внутри вертикального: parent — индекс внешнего, origin — в координатах его контента.
@Test func nestedScrollReportsParentAndOriginInParentContent() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let outer = t.makeScroll(.vertical)
  let spacer = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 70), maxSize: SIMD2(100, 70)))
  let box = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 40), maxSize: SIMD2(.infinity, 40)))
  let inner = t.makeScroll(.horizontal)
  let wide = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(300, 40), maxSize: SIMD2(300, 40)), paint: PaintProps(fill: .white))
  t.appendChild(outer, to: root)
  t.appendChild(spacer, to: outer); t.appendChild(box, to: outer)
  t.appendChild(inner, to: box); t.appendChild(wide, to: inner)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(outer, SIMD2(0, 30))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.scrolls.count == 2 && snap.scrolls[1].parent == 0 && snap.scrolls[1].axis == .horizontal)
  #expect(snap.scrolls[1].origin == SIMD2(0, 70))                        // в контенте внешнего, не на экране (там 40)
  #expect(snap.scrolls[1].frame == Rect(x: 0, y: 70, width: 100, height: 40))
  #expect(snap.scrolls[1].contentSize == SIMD2(300, 40))
  #expect(snap.ops.map(\.kind) == [.pushClip, .pushScroll, .pushClip, .pushScroll, .rect, .popScroll, .popClip, .popScroll, .popClip])
}

@Test func hitTargetsBecomeHitOpsWithinClip() {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  let a = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(40, 40), maxSize: SIMD2(40, 40)),
                     paint: PaintProps(hitID: 7, hitMask: [.tap, .drag]))
  let gap = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 200), maxSize: SIMD2(10, 200)))
  let far = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 10), maxSize: SIMD2(10, 10)),
                       paint: PaintProps(hitID: 8, hitMask: .tap))
  t.appendChild(a, to: root); t.appendChild(gap, to: root); t.appendChild(far, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.map(\.kind) == [.hit])                                // без заливки — только hit-op; far вне экрана
  #expect(snap.hits == [FrameSnapshot.HitTarget(id: 7, mask: [.tap, .drag])])
  #expect(snap.ops[0].frame == Rect(x: 0, y: 0, width: 40, height: 40) && snap.ops[0].paint == 0)
  #expect(MemoryLayout<PaintProps>.stride == 112)
}

@Test func scrollGeometryIgnoresOffsetAndAnchor() {
  var a = FrameSnapshot.ScrollInfo(id: 1, axis: .vertical, parent: -1, frame: Rect(x: 0, y: 0, width: 10, height: 10),
                                   origin: .zero, contentSize: SIMD2(10, 100), anchor: .zero, offset: .zero)
  var b = a
  b.offset = SIMD2(0, 50); b.anchor = SIMD2(0, 40)
  #expect(a.sameGeometry(b) && FrameSnapshot.ScrollInfo.sameGeometry([a], [b]))
  a.contentSize.y = 120
  #expect(!a.sameGeometry(b) && !FrameSnapshot.ScrollInfo.sameGeometry([a], [b]) && !FrameSnapshot.ScrollInfo.sameGeometry([a], []))
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`hitID`, `ScrollInfo`, `.pushScroll` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Props.swift` — перед `PaintProps` добавить:

```swift
/// Какие жесты принимает цель hit-test'а (PaintProps.hitMask, решение 7).
@frozen public struct GestureMask: OptionSet, Sendable {
  public var rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let tap       = GestureMask(rawValue: 1)
  public static let longPress = GestureMask(rawValue: 2)
  public static let drag      = GestureMask(rawValue: 4)
}
```

В `PaintProps` после `public var clipsChildren: Bool` добавить поля (они ложатся в хвостовой padding: stride остаётся 112):

```swift
  /// Цель жестов (решение 7): ≠ 0 — snapshot кладёт hit-op с этим id и маской; 0 — нода прозрачна для ввода.
  /// id выдаёт декларативный слой (ElementStore.register), императивное дерево — кто угодно, кроме 0.
  public var hitID: UInt32
  public var hitMask: GestureMask
```

и в `init` — последние параметры `hitID: UInt32 = 0, hitMask: GestureMask = []` с присваиванием `self.hitID = hitID; self.hitMask = hitMask`.

`Sources/Blink/Tree/FrameSnapshot.swift`:

- `OpKind`: `case rect, pushClip, popClip, text, image, pushScroll, popScroll, hit`.
- Комментарий к `Op.node`: «…вне UIActor — непрозрачный токен. Hit-test адресует цели по PaintProps.hitID, а не по node».
- Комментарий к `Op.paint`: «.rect: индекс в paint; .text: индекс в texts; .image: payload ноды (ImageID | fit); .pushScroll/.popScroll: индекс в scrolls; .hit: индекс в hits; иначе -1».
- После `TextRun` добавить:

```swift
  /// Скролл кадра (решение 3). frame — в op-пространстве объемлющего контекста; op'ы между pushScroll и popScroll —
  /// в op-пространстве этого скролла: экран = op − Σ(offset − anchor) по всем объемлющим скроллам.
  public struct ScrollInfo: Equatable, Sendable {
    public var id: UInt32
    public var axis: Axis
    public var parent: Int32                 // индекс объемлющего скролла в scrolls, -1 — нет
    public var frame: Rect
    /// Левый верхний угол в координатах superview UIScrollView: сцены (parent -1) или контента родительского скролла.
    public var origin: SIMD2<Double>
    public var contentSize: SIMD2<Float>
    /// Content-координата, от которой отсчитаны op'ы внутри: 0 у ScrollView, base окна у List.
    public var anchor: SIMD2<Double>
    /// Смещение, под которое UIActor делал culling (render thread без свежего смещения берёт его).
    public var offset: SIMD2<Double>

    /// Сдвиг op-пространства при смещении o: экран = op − delta. Разность в Double — и o, и anchor бывают ~10^6.
    public func delta(_ o: SIMD2<Double>) -> SIMD2<Float> { SIMD2<Float>(o - anchor) }

    /// То, что нужно зеркалу UIScrollView на main (решение 9): всё, кроме offset и anchor — они меняются на каждом
    /// кадре прокрутки, и main не должен дёргаться от них.
    public func sameGeometry(_ o: ScrollInfo) -> Bool {
      id == o.id && axis == o.axis && parent == o.parent && origin == o.origin && frame.size == o.frame.size
        && contentSize == o.contentSize
    }

    public static func sameGeometry(_ a: ContiguousArray<ScrollInfo>, _ b: ContiguousArray<ScrollInfo>) -> Bool {
      guard a.count == b.count else { return false }
      var i = 0
      while i < a.count {
        if !a[i].sameGeometry(b[i]) { return false }
        i += 1
      }
      return true
    }
  }

  /// Цель hit-test'а (решение 7): op .hit ссылается сюда через paint.
  public struct HitTarget: Equatable, Sendable {
    public var id: UInt32
    public var mask: GestureMask
  }
```

- Хранимые свойства после `texts`: `public internal(set) var scrolls: ContiguousArray<ScrollInfo> = []` и `public internal(set) var hits: ContiguousArray<HitTarget> = []`; в `reset()` — `scrolls.removeAll(keepingCapacity: true); hits.removeAll(keepingCapacity: true)`.

- `SnapshotBuilder`: doc-комментарий `build` дополнить строкой «Скролл: clip по своему frame, op'ы детей — в его op-пространстве, culling — по видимой части под offset UIActor плюс snapshotOverscan экранов (решения 3, 4). Нода с hitID даёт .hit-op перед своими op'ами». В `build` вызов `visit(tree, root, origin: .zero, opacity: 1, clip: Rect(origin: .zero, size: viewport), scroll: -1, into: &out)`. Новая сигнатура и тело `visit` (изменения: параметр `scroll`, hit-op перед `switch`, ветка `.scroll` после rect'а, `scroll:` в рекурсии):

```swift
  private static func visit(_ tree: RenderTree, _ i: Int32, origin: SIMD2<Float>, opacity: Float, clip: Rect,
                            scroll: Int32, into out: inout FrameSnapshot) {
    let n = Int(i)
    let p = tree.paint[n]
    let a = opacity * p.opacity
    if a <= 0 { return }
    let frame = tree.frames[n].offset(by: origin)
    if p.hitID != 0, !p.hitMask.isEmpty, frame.intersects(clip) {
      out.ops.append(Op(kind: .hit, node: i, paint: Int32(out.hits.count), opacity: a, frame: frame))
      out.hits.append(FrameSnapshot.HitTarget(id: p.hitID, mask: p.hitMask))
    }
    switch tree.nodes[n].kind {
    case .text:
      // Лист без собственного rect'а: fill — цвет текста (решение 6 плана 4). Culling по frame.
      if tree.nodes[n].payload != RenderTree.none, let s = tree.texts[Int(tree.nodes[n].payload)].shaped,
         p.fill.a > 0, frame.intersects(clip) {
        out.ops.append(Op(kind: .text, node: i, paint: Int32(out.texts.count), opacity: a, frame: frame))
        out.texts.append(FrameSnapshot.TextRun(shaped: s, color: p.fill))
      }
      return
    case .image:
      // Квад на весь frame; слот/декод — render thread (решение 8 плана 4). Свой rect не рисует.
      if tree.nodes[n].payload != RenderTree.none, frame.intersects(clip) {
        out.ops.append(Op(kind: .image, node: i, paint: tree.nodes[n].payload, opacity: a, frame: frame))
      }
      return
    default: break
    }
    if p.isVisible {
      // Тень выходит за frame: blur размывает во все стороны, offset сдвигает. Культим по раздутому
      // прямоугольнику, иначе нода чуть за clip теряет тень, которая ещё видна. В op идёт голый frame.
      var bound = frame
      if p.hasShadow {
        let bleed = SIMD2(p.shadowBlur + abs(p.shadowOffset.x), p.shadowBlur + abs(p.shadowOffset.y))
        bound = Rect(origin: frame.origin - bleed, size: frame.size + bleed * 2)
      }
      if bound.intersects(clip) {
        out.ops.append(Op(kind: .rect, node: i, paint: Int32(out.paint.count), opacity: a, frame: frame))
        out.paint.append(p)
      }
    }
    if tree.nodes[n].kind == .scroll {
      visitScroll(tree, i, frame: frame, opacity: a, clip: clip, parent: scroll, into: &out)
      return
    }
    var childClip = clip
    if p.clipsChildren {
      childClip = clip.intersection(frame)
      if childClip.isEmpty { return }
      out.ops.append(Op(kind: .pushClip, node: i, paint: -1, opacity: a, frame: childClip))
    }
    var c = tree.nodes[n].firstChild
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: a, clip: childClip, scroll: scroll, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    if p.clipsChildren { out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: childClip)) }
  }

  /// Scroll (решения 3, 4): clip по своему frame (всегда, флаг clipsChildren не нужен), pushScroll, дети — в
  /// op-пространстве скролла; culling — по видимой части контента под offset UIActor плюс snapshotOverscan экранов
  /// по main-оси. У List (единственный ребёнок .list) обходятся сразу строки: их frames — от base, он же anchor.
  private static func visitScroll(_ tree: RenderTree, _ i: Int32, frame: Rect, opacity a: Float, clip: Rect,
                                  parent: Int32, into out: inout FrameSnapshot) {
    let n = Int(i)
    let viewport = clip.intersection(frame)
    if viewport.isEmpty { return }
    let sp = tree.scrolls[Int(tree.nodes[n].payload)]
    let m = Int(sp.axis.rawValue)
    let first = tree.nodes[n].firstChild
    let list = first != RenderTree.none && tree.nodes[Int(first)].kind == .list ? first : RenderTree.none
    var anchor = SIMD2<Double>.zero
    if list != RenderTree.none { anchor[m] = tree.lists[Int(tree.nodes[Int(list)].payload)].base }
    let origin: SIMD2<Double>
    if parent < 0 {
      origin = SIMD2<Double>(frame.origin)
    } else {
      let ps = out.scrolls[Int(parent)]
      origin = SIMD2<Double>(frame.origin - ps.frame.origin) + ps.anchor
    }
    let index = Int32(out.scrolls.count)
    out.scrolls.append(FrameSnapshot.ScrollInfo(id: sp.id, axis: sp.axis, parent: parent, frame: frame, origin: origin,
                                                contentSize: sp.contentSize, anchor: anchor, offset: sp.offset))
    out.ops.append(Op(kind: .pushClip, node: i, paint: -1, opacity: a, frame: viewport))
    out.ops.append(Op(kind: .pushScroll, node: i, paint: index, opacity: a, frame: frame))
    var visible = viewport.offset(by: SIMD2<Float>(sp.offset - anchor))
    let pad = frame.size[m] * ScrollTuning.snapshotOverscan
    visible.origin[m] -= pad
    visible.size[m] += 2 * pad
    var c = list != RenderTree.none ? tree.nodes[Int(list)].firstChild : first
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: a, clip: visible, scroll: index, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    out.ops.append(Op(kind: .popScroll, node: i, paint: index, opacity: a, frame: frame))
    out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: viewport))
  }
```


- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `SnapshotScrollTests`; существующие `SnapshotTests`/`ReplayTests` не меняются (в них нет скроллов и целей).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Props.swift Sources/Blink/Tree/FrameSnapshot.swift Tests/BlinkTests/SnapshotScrollTests.swift
git commit -m "feat: snapshot скроллов (op-пространство, ScrollInfo, culling с запасом) и hit-op'ы" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 3: Render-сторона — `ScrollOffsets`, сдвиг op'ов, prepare-only вне clip, `HitTester`, `SnapshotSource.hitTest`

**Files:**
- Create: `Sources/Blink/Render/ScrollOffsets.swift`
- Create: `Sources/Blink/Tree/HitTest.swift`
- Modify: `Sources/Blink/Core/Rect.swift` (`contains`)
- Modify: `Sources/Blink/Render/DisplayList.swift` (стек сдвигов)
- Modify: `Sources/Blink/Tree/DisplayListBuilder.swift` (`scrollDeltas`, сдвиг, prepare-only)
- Modify: `Sources/Blink/Render/SnapshotSource.swift` (`scrollOffsets`, перерисовка по версии, `hitTest`, `scrolls`)
- Test: `Tests/BlinkTests/ScrollRenderTests.swift`, `Tests/BlinkTests/HitTestTests.swift`

**Interfaces:**
- Consumes (Tasks 1–2): `FrameSnapshot.scrolls/hits`, `ScrollInfo.delta(_:)/offset/id`, `OpKind.pushScroll/.popScroll/.hit`, `GestureMask`, `HitTarget`, `RenderTree.makeScroll/scroll(_:)`, `Scene(viewport:root:)`, `Scene.source`.
- Produces:
  - `final class ScrollOffsets: Sendable { init(); set(_ id: UInt32, _ o: SIMD2<Double>); remove(_ id: UInt32); var version: UInt64; offset(_ id: UInt32) -> SIMD2<Double>?; deltas(for: ContiguousArray<FrameSnapshot.ScrollInfo>, into: inout ContiguousArray<SIMD2<Float>>) -> UInt64 }`
  - `Rect.contains(_ p: SIMD2<Float>) -> Bool` (полуоткрытый)
  - `DisplayList.translation: SIMD2<Float>`, `pushTranslation(_:)`, `popTranslation()`
  - `DisplayListBuilder.build(_ s:, scale:, glyphs:, images:, scrollDeltas: ContiguousArray<SIMD2<Float>> = [], into:)`
  - `enum HitTester { static func hit(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>> = [], at p: SIMD2<Float>, mask: GestureMask) -> UInt32? }`
  - `SnapshotSource.init(clearColor: RGBA = .black, scrollOffsets: ScrollOffsets = ScrollOffsets())`, `SnapshotSource.scrollOffsets`, `SnapshotSource.hitTest(_ p: SIMD2<Float>, mask: GestureMask) -> UInt32?`, `SnapshotSource.scrolls: ContiguousArray<FrameSnapshot.ScrollInfo>`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ScrollRenderTests.swift`:

```swift
import Testing
@testable import Blink

/// Вертикальный скролл на весь viewport 100×100 и n белых полос по 50 pt.
private func scrollScene(bars n: Int) -> (RenderTree, root: Int32, scroll: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  for _ in 0..<n {
    t.appendChild(t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                             paint: PaintProps(fill: .white)), to: s)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, s)
}

/// Сдвиг скролла уводит контент на delta, clip скролла стоит на месте.
@Test func displayListShiftsScrollContentByDelta() {
  let (t, root, _) = scrollScene(bars: 3)
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  var list = DisplayList()
  DisplayListBuilder.build(snap, scrollDeltas: [SIMD2(0, 30)], into: &list)
  #expect(list.rects.map(\.origin.y) == [-30, 20, 70])
  #expect(list.clips.last == Rect(x: 0, y: 0, width: 100, height: 100) && list.translation == .zero)
  DisplayListBuilder.build(snap, into: &list)                            // без сдвигов — offset UIActor (0)
  #expect(list.rects.map(\.origin.y) == [0, 50, 100])
}

/// Текст за краем скролла (но внутри запаса snapshot'а) размещается в атласе, но квадов не даёт.
@Test func offscreenTextIsPlacedButNotDrawn() throws {
  let renderer = try Renderer(context: MetalContext.make())
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  t.appendChild(t.makeText(TextProps("A")), to: s)
  t.appendChild(t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 150), maxSize: SIMD2(10, 150))), to: s)
  t.appendChild(t.makeText(TextProps("B")), to: s)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.texts.count == 2)
  var list = DisplayList()
  DisplayListBuilder.build(snap, scale: 2, glyphs: renderer.glyphs, into: &list)
  #expect(list.quads.count == 1)                                         // только «A»
  #expect(snap.texts[1].shaped.placedEpoch == renderer.glyphs.epoch)     // «B» размещён: глиф уже в атласе
}

/// Смещение, записанное main'ом, перерисовывает кадр без нового snapshot'а; без изменений кадр пропускается.
@Test @UIActor func sourceRedrawsWhenOnlyScrollOffsetsChange() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let s = scene.tree.makeScroll(.vertical)
  scene.tree.appendChild(s, to: scene.root)
  for _ in 0..<3 {
    scene.tree.appendChild(scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                                               paint: PaintProps(fill: .white)), to: s)
  }
  #expect(scene.commit())
  var frame = FrameBatches()
  let ctx = FrameContext(targetTime: 0)
  #expect(scene.source.nextFrame(into: &frame, context: ctx))
  #expect(!scene.source.nextFrame(into: &frame, context: ctx))
  scene.source.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 40))  // main сдвинул, UIActor ещё не видел
  #expect(scene.source.nextFrame(into: &frame, context: ctx))
  #expect(frame.rects.map(\.origin.y).min() == -40)
  #expect(!scene.source.nextFrame(into: &frame, context: ctx))
}

@Test func scrollOffsetsVersionAndDeltas() {
  let o = ScrollOffsets()
  let v0 = o.version
  o.set(5, SIMD2(0, 10))
  o.set(5, SIMD2(0, 10))                                                 // то же значение — версия не растёт
  #expect(o.version == v0 + 1 && o.offset(5) == SIMD2(0, 10) && o.offset(6) == nil)
  let infos: ContiguousArray<FrameSnapshot.ScrollInfo> = [
    .init(id: 5, axis: .vertical, parent: -1, frame: .zero, origin: .zero, contentSize: .zero, anchor: SIMD2(0, 4), offset: .zero),
    .init(id: 6, axis: .vertical, parent: -1, frame: .zero, origin: .zero, contentSize: .zero, anchor: .zero, offset: SIMD2(0, 3)),
  ]
  var d = ContiguousArray<SIMD2<Float>>()
  #expect(o.deltas(for: infos, into: &d) == o.version)
  #expect(d == [SIMD2(0, 6), SIMD2(0, 3)])                               // нет в таблице — offset UIActor
  o.remove(5)
  #expect(o.offset(5) == nil && o.version == v0 + 2)
}
```

`Tests/BlinkTests/HitTestTests.swift`:

```swift
import Testing
@testable import Blink

/// outer (80×80, tap + long press) содержит inner (40×40 в левом верхнем углу, только tap).
@Test func innermostTargetWinsAndMaskFilters() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let outer = t.makeNode(.zstack, paint: PaintProps(hitID: 1, hitMask: [.tap, .longPress]))
  let pad = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(80, 80), maxSize: SIMD2(80, 80)))
  let inner = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(40, 40), maxSize: SIMD2(40, 40)),
                         paint: PaintProps(hitID: 2, hitMask: .tap))
  t.appendChild(outer, to: root); t.appendChild(pad, to: outer); t.appendChild(inner, to: outer)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(HitTester.hit(snap, at: SIMD2(10, 10), mask: .tap) == 2)       // внутренняя цель
  #expect(HitTester.hit(snap, at: SIMD2(10, 10), mask: .longPress) == 1) // у внутренней нет long press
  #expect(HitTester.hit(snap, at: SIMD2(60, 60), mask: .tap) == 1)
  #expect(HitTester.hit(snap, at: SIMD2(90, 90), mask: .tap) == nil)     // вне outer
  #expect(HitTester.hit(snap, at: SIMD2(10, 10), mask: .drag) == nil)
}

/// Шапка 20 pt и скролл на остаток (80 pt) со строками по 30 pt, у строки k — цель 10 + k.
private func listScene() -> (RenderTree, root: Int32, scroll: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  t.appendChild(t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 20), maxSize: SIMD2(100, 20))), to: root)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  for k in 0..<10 {
    t.appendChild(t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 30), maxSize: SIMD2(100, 30)),
                             paint: PaintProps(hitID: UInt32(10 + k), hitMask: .tap)), to: s)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, s)
}

@Test func hitTestFollowsScrollDeltasAndClip() {
  let (t, root, _) = listScene()
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(HitTester.hit(snap, at: SIMD2(50, 25), mask: .tap) == 10)
  #expect(HitTester.hit(snap, deltas: [SIMD2(0, 45)], at: SIMD2(50, 25), mask: .tap) == 11)  // контент y 50 → строка 1
  #expect(HitTester.hit(snap, deltas: [SIMD2(0, 45)], at: SIMD2(50, 10), mask: .tap) == nil) // шапка: строку режет clip
}

@Test @UIActor func sourceHitTestUsesCurrentOffsets() {
  let scene = Scene(viewport: SIMD2(100, 100), root: .vstack)
  scene.tree.appendChild(scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 20), maxSize: SIMD2(100, 20))), to: scene.root)
  let s = scene.tree.makeScroll(.vertical)
  scene.tree.appendChild(s, to: scene.root)
  for k in 0..<10 {
    scene.tree.appendChild(scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 30), maxSize: SIMD2(100, 30)),
                                               paint: PaintProps(hitID: UInt32(10 + k), hitMask: .tap)), to: s)
  }
  scene.commit()
  #expect(scene.source.hitTest(SIMD2(50, 25), mask: .tap) == 10)
  scene.source.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 45))
  #expect(scene.source.hitTest(SIMD2(50, 25), mask: .tap) == 11)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`ScrollOffsets`, `HitTester`, `scrollDeltas:`, `translation` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Core/Rect.swift` — после `intersects`:

```swift
  /// Полуоткрытый: левая и верхняя граница внутри, правая и нижняя — нет (соседние rect не делят точку).
  @inlinable public func contains(_ p: SIMD2<Float>) -> Bool {
    p.x >= origin.x && p.y >= origin.y && p.x < maxX && p.y < maxY
  }
```

`Sources/Blink/Render/ScrollOffsets.swift`:

```swift
import Synchronization

/// Смещения скроллов (решение 2). Правда — UIScrollView на main, он пишет сюда на каждом сдвиге; render thread читает
/// в начале кадра, UIActor — в начале commit. Ключ — ScrollPayload.id. `version` растёт на каждой записи, меняющей
/// таблицу: по ней render thread перерисовывает кадр без нового snapshot'а (спек §3: скролл не ждёт UIActor).
public final class ScrollOffsets: Sendable {
  private struct State {
    var byID: [UInt32: SIMD2<Double>] = [:]
    var version: UInt64 = 0
  }
  private let state = Mutex(State())

  public init() {}

  public func set(_ id: UInt32, _ o: SIMD2<Double>) {
    state.withLock { s in
      guard s.byID[id] != o else { return }
      s.byID[id] = o
      s.version &+= 1
    }
  }

  /// Скролл удалён из дерева (Scene по RenderTree.freedScrollIDs).
  public func remove(_ id: UInt32) {
    state.withLock { s in
      if s.byID.removeValue(forKey: id) != nil { s.version &+= 1 }
    }
  }

  public var version: UInt64 { state.withLock { $0.version } }

  public func offset(_ id: UInt32) -> SIMD2<Double>? { state.withLock { $0.byID[id] } }

  /// Сдвиг op-пространства (текущее смещение − anchor) на каждый скролл snapshot'а, под одним замком. Скролла нет в
  /// таблице (main ещё не завёл UIScrollView) — смещение, под которое делал culling UIActor. Без аллокаций, если у
  /// `out` хватает capacity. Возвращает версию, с которой прочитано.
  public func deltas(for scrolls: ContiguousArray<FrameSnapshot.ScrollInfo>, into out: inout ContiguousArray<SIMD2<Float>>) -> UInt64 {
    state.withLock { s in
      out.removeAll(keepingCapacity: true)
      var i = 0
      while i < scrolls.count {
        let info = scrolls[i]
        out.append(info.delta(s.byID[info.id] ?? info.offset))
        i += 1
      }
      return s.version
    }
  }
}
```

`Sources/Blink/Render/DisplayList.swift` — хранимые свойства и методы:

```swift
  /// Сдвиг op-пространства текущего скролла (решение 3): экран = op − translation. Стек — вложенные скроллы.
  public private(set) var translation: SIMD2<Float> = .zero
  private var translations: ContiguousArray<SIMD2<Float>> = []

  public mutating func pushTranslation(_ d: SIMD2<Float>) {
    translations.append(translation)
    translation += d
  }

  public mutating func popTranslation() {
    precondition(!translations.isEmpty, "popTranslation without pushTranslation")
    translation = translations.removeLast()
  }
```

и в `reset()`: `translations.removeAll(keepingCapacity: true); translation = .zero`.

`Sources/Blink/Tree/DisplayListBuilder.swift` — `build` целиком (изменения: параметр `scrollDeltas`, `frame` со сдвигом вместо `op.frame`, ветки `.pushScroll/.popScroll/.hit`, prepare-only у текста и картинок; `place` не меняется):

```swift
  /// Render thread. Детерминирована по snapshot'у и сдвигам скроллов (и атласу — мемоизации растеризации).
  /// Исключение — ветка `.image`: `images.resolve` при первом обращении запускает фоновый декод (побочный эффект).
  /// `scrollDeltas[k]` — сдвиг op-пространства k-го скролла snapshot'а (ScrollOffsets.deltas); пусто — сдвиги под
  /// offset UIActor (headless-тесты). Текст и картинки вне текущего clip не рисуются, но готовятся (решение 4):
  /// глифы растеризуются в атлас, декод запрашивается — prefetch строк за краем скролла. Rect'ы режет scissor.
  /// opacity умножает альфу каждого примитива (спек §6, v1).
  public static func build(_ s: FrameSnapshot, scale: Float = 1, glyphs: GlyphAtlas? = nil, images: ImageStore? = nil,
                           scrollDeltas: ContiguousArray<SIMD2<Float>> = [], into list: inout DisplayList) {
    list.reset()
    // Индексный цикл, а не for-in: в Debug for-in по ContiguousArray идёт через witness-корутину
    // `Collection.subscript`, и её кадр — malloc на элемент. Конкретный `s.ops[i]` — обычный getter.
    var i = 0
    while i < s.ops.count {
      let op = s.ops[i]
      i += 1
      let frame = op.frame.offset(by: -list.translation)
      switch op.kind {
      case .pushClip: list.pushClip(frame)
      case .popClip: list.popClip()
      case .pushScroll:
        let k = Int(op.paint)
        list.pushTranslation(k < scrollDeltas.count ? scrollDeltas[k] : s.scrolls[k].delta(s.scrolls[k].offset))
      case .popScroll: list.popTranslation()
      case .hit: break
      case .rect:
        let p = s.paint[Int(op.paint)]
        let a = SIMD4<Float>(1, 1, 1, op.opacity)
        if p.hasShadow {
          list.addRect(RectInstance(origin: frame.origin + p.shadowOffset, size: frame.size, radii: p.radii,
                                    color0: p.shadowColor.simd * a, blur: p.shadowBlur))
        }
        if p.hasFill {
          list.addRect(RectInstance(origin: frame.origin, size: frame.size, radii: p.radii,
                                    color0: p.fill.simd * a, color1: p.gradientAxis == 0 ? nil : p.fill2.simd * a,
                                    borderColor: p.borderColor.simd * a, borderWidth: p.borderWidth,
                                    gradientAxis: Float(p.gradientAxis)))
        }
      case .text:
        guard let glyphs else { break }
        glyphs.prepare(scale: scale)   // идемпотентно; здесь единственное место, где атлас переходит на новый scale
        let run = s.texts[Int(op.paint)]
        let t = run.shaped
        if t.placedEpoch != glyphs.epoch { place(t, scale: scale, in: glyphs) }
        guard frame.intersects(list.currentClip) else { break }   // prefetch: глифы уже в атласе, квады не нужны
        // Origin текста — к целому пикселю: субпиксель глифов посчитан относительно него (решение 5 плана 4).
        let o = SIMD2((frame.origin.x * scale).rounded(), (frame.origin.y * scale).rounded())
        let a = SIMD4<Float>(1, 1, 1, op.opacity)
        let tint = run.color.simd * a
        let inv = 1 / scale
        // Локальная копия (COW, без аллокации): иначе каждый глиф — разыменование ссылки на класс.
        let placed = t.placed
        var g = 0
        while g < placed.count {
          let p = placed[g]
          g += 1
          list.addQuad(QuadInstance(origin: (o + p.origin) * inv, size: p.size * inv, uv0: p.uv0, uv1: p.uv1,
                                    tint: p.isColor ? a : tint, slot: glyphs.slot))
        }
      case .image:
        guard let images else { break }
        let (id, fit) = ImagePayload.decode(op.paint)
        let px = frame.size * scale
        guard let img = images.resolve(id, maxPixel: Int(max(px.x, px.y).rounded(.up))) else { break }
        guard frame.intersects(list.currentClip) else { break }   // декод запрошен или готов, квад — только на экране
        var f = frame
        if fit {   // вписать по центру с сохранением пропорций
          let k = min(frame.size.x / img.size.x, frame.size.y / img.size.y)
          let sz = img.size * k
          f = Rect(origin: frame.origin + (frame.size - sz) / 2, size: sz)
        }
        list.addQuad(QuadInstance(origin: f.origin, size: f.size, tint: SIMD4(1, 1, 1, op.opacity), slot: img.slot))
      }
    }
  }
```

Для корня `currentClip` — `.infinite`, так что без скроллов поведение не меняется.

`Sources/Blink/Tree/HitTest.swift`:

```swift
/// Hit-test по snapshot'у (спек §7, решение 7). Чистая: (snapshot, сдвиги скроллов, точка, маска) → id цели.
public enum HitTester {
  /// id верхней цели с жестом из mask, содержащей p (координаты сцены), с учётом clip'ов и сдвигов скроллов (deltas —
  /// как у DisplayListBuilder; пусто — сдвиги под offset UIActor). Верхняя — последняя в painter's order: из вложенных
  /// целей побеждает внутренняя. ponytail: ноды без целей не заслоняют — кнопка под непрозрачной плашкой без жестов
  /// всё ещё нажимается; заслонение — когда появятся модальные слои. Не горячий путь (раз на жест): стеки — массивы.
  public static func hit(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>> = [], at p: SIMD2<Float>,
                         mask: GestureMask) -> UInt32? {
    var clips: [Rect] = [], shifts: [SIMD2<Float>] = []
    var clip = Rect.infinite, t = SIMD2<Float>.zero
    var found: UInt32?
    for op in s.ops {
      let f = op.frame.offset(by: -t)
      switch op.kind {
      case .pushClip:
        clips.append(clip)
        clip = clip.intersection(f)
      case .popClip:
        clip = clips.removeLast()
      case .pushScroll:
        shifts.append(t)
        let k = Int(op.paint)
        t += k < deltas.count ? deltas[k] : s.scrolls[k].delta(s.scrolls[k].offset)
      case .popScroll:
        t = shifts.removeLast()
      case .hit:
        let h = s.hits[Int(op.paint)]
        if !h.mask.isDisjoint(with: mask), clip.contains(p), f.contains(p) { found = h.id }
      case .rect, .text, .image:
        break
      }
    }
    return found
  }
}
```

`Sources/Blink/Render/SnapshotSource.swift` — `Render` получает `var scrollVersion: UInt64 = 0` и `var deltas = ContiguousArray<SIMD2<Float>>()`; новые свойства, init, `nextFrame`, `hitTest`, `scrolls`:

```swift
  /// Смещения скроллов, которые пишет main (решение 2).
  public let scrollOffsets: ScrollOffsets

  public init(clearColor: RGBA = .black, scrollOffsets: ScrollOffsets = ScrollOffsets()) {
    self.clearColor = clearColor
    self.scrollOffsets = scrollOffsets
  }

  public func nextFrame(into frame: inout FrameBatches, context: FrameContext) -> Bool {
    let s = latest.withLock { $0 }
    return render.withLock { r in
      let drained = context.images?.drain() ?? false
      let version = scrollOffsets.deltas(for: s.scrolls, into: &r.deltas)
      guard s.generation != r.last || drained || version != r.scrollVersion else { return false }
      r.last = s.generation
      r.scrollVersion = version
      DisplayListBuilder.build(s, scale: context.scale, glyphs: context.glyphs, images: context.images,
                               scrollDeltas: r.deltas, into: &r.list)
      BatchBuilder.build(r.list, into: &frame)
      return true
    }
  }

  /// Main thread (host view): id цели жеста в точке p по последнему snapshot'у и текущим смещениям скроллов.
  public func hitTest(_ p: SIMD2<Float>, mask: GestureMask) -> UInt32? {
    let s = latest.withLock { $0 }
    var deltas = ContiguousArray<SIMD2<Float>>()
    _ = scrollOffsets.deltas(for: s.scrolls, into: &deltas)
    return HitTester.hit(s, deltas: deltas, at: p, mask: mask)
  }

  /// Скроллы последнего snapshot'а (main: зеркало UIScrollView).
  public var scrolls: ContiguousArray<FrameSnapshot.ScrollInfo> { latest.withLock { $0.scrolls } }
```

Doc-комментарий класса дополнить: «…кадр также пересобирается, когда сменилась версия ScrollOffsets: main сдвинул скролл, а UIActor ещё не пересобрал snapshot (решение 2)». Порядок замков: `render` → `scrollOffsets`; обратного нет.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `ScrollRenderTests`, `HitTestTests`; существующие `DisplayListBuilderTests`, `TreePixelTests`, `GlyphAtlasTests`, `ImageTests`, `TextPixelTests` без изменений.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Render/ScrollOffsets.swift Sources/Blink/Tree/HitTest.swift Sources/Blink/Core/Rect.swift Sources/Blink/Render/DisplayList.swift Sources/Blink/Tree/DisplayListBuilder.swift Sources/Blink/Render/SnapshotSource.swift Tests/BlinkTests/ScrollRenderTests.swift Tests/BlinkTests/HitTestTests.swift
git commit -m "feat: смещения скроллов на render thread, prepare-only вне clip, hit-test по snapshot'у" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 4: `Scene` и скроллы — смещения в дерево, наблюдатель геометрии, `scrollDidChange`; декларативный `ScrollView`

**Files:**
- Modify: `Sources/Blink/Tree/Scene.swift`
- Create: `Sources/Blink/View/ScrollView.swift`
- Test: `Tests/BlinkTests/ScrollViewTests.swift`

**Interfaces:**
- Consumes (Tasks 1–3): `RenderTree.scrolls/freedScrollIDs/setScrollOffset/setScroll/scroll(_:)`, `ScrollPayload.node/id`, `ScrollOffsets.version/offset/remove/set`, `SnapshotSource.scrollOffsets/scrolls`, `FrameSnapshot.ScrollInfo.sameGeometry(_:_:)`, `Axis`; Reconciler: `match/place/children/finish/parentNode/prevNode` (internal).
- Produces:
  - `Scene.scrollOffsets: ScrollOffsets` (nonisolated; то же, что `source.scrollOffsets`)
  - `Scene.observeScrolls(_ f: (@Sendable () -> Void)?)` (nonisolated) — зовётся на UIActor из `commit`, когда геометрия скроллов опубликованного snapshot'а изменилась
  - `Scene.scrollDidChange()` (nonisolated) — main: смещение записано, нужен commit; коалесцируется
  - `commit()`: в начале `syncScrolls()` (ScrollOffsets → дерево), после layout — удаление смещений `freedScrollIDs`, после publish — наблюдатель
  - `struct ScrollView<Content: View>: PrimitiveView { init(_ axis: Axis = .vertical, @ViewBuilder content: () -> Content) }`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ScrollViewTests.swift`:

```swift
import Testing
import Synchronization
@testable import Blink

private struct Feed: View {
  var count: Int
  var body: some View {
    ScrollView {
      ForEach(0..<count) { _ in Rectangle(fill: .white).frame(height: 50) }
    }
  }
}

private final class Counter: Sendable {
  private let value = Mutex(0)
  func bump() { value.withLock { $0 += 1 } }
  var count: Int { value.withLock { $0 } }
}

@UIActor private func scrollNode(_ scene: Scene) -> Int32 { scene.tree.children(of: scene.root)[0] }

@Test @UIActor func scrollViewBuildsScrollNodeWithStackedContent() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 60))
  #expect(scene.commit())
  let s = scrollNode(scene)
  #expect(scene.tree.nodes[Int(s)].kind == .scroll && scene.tree.scroll(s).contentSize == SIMD2(100, 3000))
  #expect(scene.tree.layoutProps[Int(s)].flexGrow == 1)
  #expect(scene.source.scrolls.count == 1 && scene.source.scrolls[0].contentSize == SIMD2(100, 3000))
  #expect(!scene.commit())
}

@Test @UIActor func commitPicksUpScrollOffsetsAndRecullsSnapshot() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 60))
  scene.commit()
  let s = scrollNode(scene)
  var frame = FrameBatches()
  let ctx = FrameContext(targetTime: 0)
  _ = scene.source.nextFrame(into: &frame, context: ctx)
  #expect(frame.rects.count == 6)                                       // [−200, 300): полосы 0…5
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 1000))
  #expect(scene.commit())                                               // только смещение: layout нет, snapshot новый
  #expect(scene.tree.scroll(s).offset == SIMD2(0, 1000) && scene.source.scrolls[0].offset == SIMD2(0, 1000))
  _ = scene.source.nextFrame(into: &frame, context: ctx)
  #expect(frame.rects.count == 10)                                      // [800, 1300)
  #expect(!scene.commit())
}

@Test @UIActor func scrollObserverFiresOnGeometryChangesOnly() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let calls = Counter()
  scene.observeScrolls { calls.bump() }
  scene.setContent(Feed(count: 60)); scene.commit()
  #expect(calls.count == 1)                                             // скролл появился
  scene.scrollOffsets.set(scene.tree.scroll(scrollNode(scene)).id, SIMD2(0, 500)); scene.commit()
  #expect(calls.count == 1)                                             // смещение — не геометрия
  scene.setContent(Feed(count: 10)); scene.commit()
  #expect(calls.count == 2)                                             // контент теперь 500 pt
  scene.setContent(Rectangle(fill: .white)); scene.commit()
  #expect(calls.count == 3 && scene.source.scrolls.isEmpty)
}

@Test @UIActor func removedScrollDropsItsOffset() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 60)); scene.commit()
  let id = scene.tree.scroll(scrollNode(scene)).id
  scene.scrollOffsets.set(id, SIMD2(0, 300)); scene.commit()
  scene.setContent(Rectangle(fill: .white)); scene.commit()
  #expect(scene.scrollOffsets.offset(id) == nil && scene.tree.freedScrollIDs.isEmpty)
}

@Test @UIActor func scrollDidChangeCommitsOnUIActor() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 60)); scene.commit()
  let s = scrollNode(scene)
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 700))
  scene.scrollDidChange(); scene.scrollDidChange()                      // второй вызов коалесцируется
  var seen = false
  for _ in 0..<200 where !seen {
    try? await Task.sleep(for: .milliseconds(5))
    seen = scene.tree.scroll(s).offset == SIMD2(0, 700)
  }
  #expect(seen)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`ScrollView`, `scrollOffsets`, `observeScrolls`, `scrollDidChange` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Scene.swift` — в начало файла `import Synchronization` уже есть. Новые хранимые свойства рядом с `statsLock`:

```swift
  /// Версия ScrollOffsets, уже перенесённая в дерево.
  private var syncedScrollVersion: UInt64 = 0
  /// Геометрия скроллов, о которой уже сообщили наблюдателю (решение 9).
  private var notifiedScrolls = ContiguousArray<FrameSnapshot.ScrollInfo>()
  private nonisolated let scrollObserver = Mutex<(@Sendable () -> Void)?>(nil)
  /// main уже завёл Task с commit'ом по сдвигу скролла, и тот ещё не начался.
  private nonisolated let scrollCommitPending = Atomic<Bool>(false)
```

Новые методы:

```swift
  /// Смещения скроллов (решение 2): пишет host view с main, читают render thread и commit.
  public nonisolated var scrollOffsets: ScrollOffsets { source.scrollOffsets }

  /// Кого звать, когда геометрия скроллов в опубликованном snapshot'е изменилась: появились, исчезли, переехали,
  /// сменили размер контента (решение 9). Зовётся на UIActor из commit; прыжок на main — забота наблюдателя.
  public nonisolated func observeScrolls(_ f: (@Sendable () -> Void)?) { scrollObserver.withLock { $0 = f } }

  /// Main thread: UIScrollView сдвинулся, ScrollOffsets уже записан. Commit на UIActor пересоберёт culling и окно
  /// List. Пока предыдущий запрос не дошёл до актора, новые Task не заводятся (main зовёт это на каждом кадре скролла).
  public nonisolated func scrollDidChange() {
    guard !scrollCommitPending.exchange(true, ordering: .acquiringAndReleasing) else { return }
    Task { @UIActor [self] in
      scrollCommitPending.store(false, ordering: .releasing)
      commit()
    }
  }

  /// ScrollOffsets → payload'ы дерева (culling, окно List). Версия не менялась — ничего; без аллокаций.
  private func syncScrolls() {
    let v = scrollOffsets.version
    guard v != syncedScrollVersion else { return }
    syncedScrollVersion = v
    var i = 0
    while i < tree.scrolls.count {
      let s = tree.scrolls[i]
      i += 1
      if s.node != RenderTree.none, let o = scrollOffsets.offset(s.id) { tree.setScrollOffset(s.node, o) }
    }
  }

  /// Смещения удалённых скроллов больше не нужны (решение 2): id в дереве не переиспользуются.
  private func dropFreedScrolls() {
    guard !tree.freedScrollIDs.isEmpty else { return }
    var i = 0
    while i < tree.freedScrollIDs.count {
      scrollOffsets.remove(tree.freedScrollIDs[i])
      i += 1
    }
    tree.freedScrollIDs.removeAll(keepingCapacity: true)
  }

  /// После publish: геометрия скроллов изменилась — запомнить копию (не делить буфер с `back`, иначе следующий reset
  /// аллоцирует) и позвать наблюдателя вне замка.
  private func notifyScrollsIfChanged() {
    guard !FrameSnapshot.ScrollInfo.sameGeometry(back.scrolls, notifiedScrolls) else { return }
    notifiedScrolls.removeAll(keepingCapacity: true)
    notifiedScrolls.append(contentsOf: back.scrolls)
    scrollObserver.withLock { $0 }?()
  }
```

`commit()` целиком:

```swift
  @discardableResult
  public func commit() -> Bool {
    syncScrolls()
    if rootElement != ElementStore.none && elements.isDirty(rootElement) {
      measure(.build) { withReconciler { $0.rebuildDirty() } }
    }
    let dirty = tree.isDirty(root)
    if dirty {
      measure(.layout) { tree.layout(root: root, constraints: .tight(viewport)) }
    }
    dropFreedScrolls()
    guard dirty || tree.paintGeneration != publishedPaint else { return false }
    measure(.snapshot) {
      SnapshotBuilder.build(tree, root: root, viewport: viewport, into: &back)
      generation &+= 1
      back.generation = generation
    }
    publishedPaint = tree.paintGeneration
    source.publish(back)
    notifyScrollsIfChanged()
    // ponytail: окно, в котором render thread внутри nextFrame ещё держит буфер, куда UI сейчас начнёт писать, —
    // одна COW-копия за кадр. Лечится третьим буфером или publish(inout), возвращающим предыдущий snapshot.
    swap(&front, &back)
    return true
  }
```

Doc-комментарий класса дополнить: «commit() сначала переносит смещения скроллов из ScrollOffsets в дерево (решение 2): сдвиг скролла — изменение, которое пересобирает snapshot без layout».

`Sources/Blink/View/ScrollView.swift`:

```swift
/// Прокручиваемый контейнер (спек §7, решение 1): нода .scroll, дети — стек по оси (как VStack/HStack без spacing),
/// по main-оси не ограничены. Сам занимает предложенное; в стеке — свободное место (flexGrow 1). Прокрутку ведёт
/// скрытый UIScrollView host view'а (BlinkHostView.attach(scene:)), смещение живёт в ScrollOffsets.
public struct ScrollView<Content: View>: PrimitiveView {
  public var axis: Axis
  public let content: Content

  public init(_ axis: Axis = .vertical, @ViewBuilder content: () -> Content) {
    self.axis = axis
    self.content = content()
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .scroll) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setScroll(n, axis: view.axis)
    r.tree.setLayout(n, LayoutProps(flexGrow: 1))
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `ScrollViewTests`; `SceneTests`, `SceneDeclarativeTests` без изменений.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Scene.swift Sources/Blink/View/ScrollView.swift Tests/BlinkTests/ScrollViewTests.swift
git commit -m "feat: Scene переносит смещения скроллов в дерево и сообщает о геометрии; ScrollView" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 5: `List` — окно строк, кэш высот, prefetch; сведение окна в `commit`

**Files:**
- Create: `Sources/Blink/View/List.swift`
- Modify: `Sources/Blink/Tree/Scene.swift` (`commit` с проходами, `markListsNeedingRows`, накопление времени стадий)
- Test: `Tests/BlinkTests/ListTests.swift`

**Interfaces:**
- Consumes (Tasks 1, 4): `RenderTree.makeList/setListCount/setListWindow/listRange/list(_:)/setScroll/lists`, `ListPayload.node/owner/first/built`, `Scene.syncScrolls/dropFreedScrolls/notifyScrollsIfChanged` (Task 4); `ForEach(_:id:content:)`, `Reconciler.match/place/children/finish/container/nearestNode/nodeBefore/parentNode/prevNode/env/store`, `ElementBox.rebuild(_:element:)`, `ElementStore.markNeedsBuild`.
- Produces:
  - `struct List<Data: RandomAccessCollection, ID: Hashable, Content: View>: PrimitiveView` с `init(_ data: Data, id: KeyPath<Data.Element, ID>, estimatedRowHeight: Float = 44, @ViewBuilder row: @escaping (Data.Element) -> Content)`, вариантами для `Identifiable` и `Range<Int>`
  - `struct _ListRow<Content: View>: PrimitiveView` (одна `.zstack`-нода на строку)
  - `final class ListBox<Data, ID, Content>: ElementBox` (`view`, `list: Int32`, `rebuild` окна без родителя)
  - `Reconciler.reconcileList(_ box:, _ e:)`
  - `Scene.commit`: после layout сверяет окна `List` с `listRange` (≤ 3 прохода, потом `schedule()`); время `.build`/`.layout` копится по проходам и пишется в статистику один раз

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ListTests.swift`:

```swift
import Testing
@testable import Blink

private struct Row: View, Equatable {
  let i: Int
  var body: some View { Text("row \(i)").frame(height: 20) }
}

private struct Feed: View {
  var count: Int
  var body: some View { List(0..<count, estimatedRowHeight: 20) { Row(i: $0) } }
}

@UIActor private func nodes(_ scene: Scene) -> (scroll: Int32, list: Int32) {
  let s = scene.tree.children(of: scene.root)[0]
  return (s, scene.tree.children(of: s)[0])
}

/// Экран 100 pt = 5 строк по 20; в покое окно — экран плюс экран снизу (сверху упёрлись в 0): строки 0..<11.
@Test @UIActor func listBuildsOnlyTheWindowAroundTheViewport() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 100_000))
  #expect(scene.commit())
  let (s, l) = nodes(scene)
  #expect(scene.tree.nodes[Int(l)].kind == .list)
  #expect(scene.tree.list(l).first == 0 && scene.tree.list(l).built == 11 && scene.tree.children(of: l).count == 11)
  #expect(scene.tree.scroll(s).contentSize.y == 2_000_000)
  #expect(scene.tree.count == 3 + 11 * 3)                                 // root, scroll, list; строка — zstack, frame, text
  #expect(!scene.commit())
}

/// Вниз на 50 000: окно [49 950, 50 250] → строки 2497..<2513; строки прошлого окна освобождены.
@Test @UIActor func scrollingMovesTheWindowAndKeepsNodeCountBounded() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 100_000))
  scene.commit()
  let (s, l) = nodes(scene)
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 50_000))
  #expect(scene.commit())
  #expect(scene.tree.list(l).first == 2497 && scene.tree.list(l).built == 16)
  #expect(scene.tree.count == 3 + 16 * 3 && scene.tree.list(l).base == 49_940)
  let rows = scene.tree.children(of: l)
  #expect(scene.tree.frames[Int(rows[0])].origin.y == 0 && scene.tree.frames[Int(rows[1])].origin.y == 20)
  let text = scene.tree.children(of: scene.tree.children(of: rows[0])[0])[0]   // zstack → frame → text
  #expect(scene.tree.texts[Int(scene.tree.nodes[Int(text)].payload)].props.string == "row 2497")
}

private struct Tall: View, Equatable {
  let i: Int
  var body: some View { Rectangle(fill: .white).frame(height: i % 2 == 0 ? 10 : 50) }
}

/// Оценка 20, на деле 10/50 через строку. Первое окно по оценке — 0..<11; после замера сумма первых 8 строк уже
/// 240 > 200, окно сжимается до 0..<8. Высоты строк 8…10 остаются в кэше.
@Test @UIActor func measuredHeightsReplaceTheEstimate() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(List(0..<1000, estimatedRowHeight: 20) { Tall(i: $0) })
  scene.commit()
  let (s, l) = nodes(scene)
  #expect(scene.tree.list(l).first == 0 && scene.tree.list(l).built == 8)
  #expect(scene.tree.scroll(s).contentSize.y == 20_090)                  // 11 измеренных строк + 989 по оценке
  #expect(scene.tree.list(l).heights.heights[9] == 50)
}

private struct Toggle: View, Equatable {
  let i: Int
  @State fileprivate var on = false
  nonisolated static func == (a: Self, b: Self) -> Bool { a.i == b.i }
  var body: some View { Rectangle(fill: on ? .white : .black).frame(height: 20) }
}

/// @State строки живёт, пока строка в окне; ушла из окна — элемент удалён, вернулась — состояние с нуля.
@Test @UIActor func rowStateSurvivesWhileRowStaysInWindow() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(List(0..<1000, estimatedRowHeight: 20) { Toggle(i: $0) })
  scene.commit()
  let (s, l) = nodes(scene)
  func rect(_ k: Int) -> Int32 { scene.tree.children(of: scene.tree.children(of: scene.tree.children(of: l)[k])[0])[0] }
  // Элементы: корень — сам List, его ребёнок — ForEach, дети ForEach — _ListRow, ребёнок _ListRow — Toggle.
  let forEach = scene.elements.children(of: scene.rootElement)[0]
  let toggle = scene.elements.children(of: scene.elements.children(of: forEach)[3])[0]
  (scene.elements.boxes[Int(toggle)] as! ViewBox<Toggle>).view.on = true
  scene.commit()
  #expect(scene.tree.paint[Int(rect(3))].fill == .white)
  let id = scene.tree.scroll(s).id
  scene.scrollOffsets.set(id, SIMD2(0, 40)); scene.commit()               // окно 0..<15: строка 3 осталась
  #expect(scene.tree.list(l).first == 0 && scene.tree.paint[Int(rect(3))].fill == .white)
  scene.scrollOffsets.set(id, SIMD2(0, 10_000)); scene.commit()           // строка 3 ушла
  scene.scrollOffsets.set(id, SIMD2(0, 0)); scene.commit()                // вернулась — новый элемент
  #expect(scene.tree.list(l).first == 0 && scene.tree.paint[Int(rect(3))].fill == .black)
}

@Test @UIActor func shrinkingDataShrinksHeightsAndWindow() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed(count: 100_000)); scene.commit()
  scene.setContent(Feed(count: 5)); scene.commit()
  let (s, l) = nodes(scene)
  #expect(scene.tree.list(l).built == 5 && scene.tree.list(l).heights.count == 5 && scene.tree.scroll(s).contentSize.y == 100)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`List` не определён).

- [ ] **Step 3: Implement**

`Sources/Blink/View/List.swift`:

```swift
/// Виртуализированный вертикальный список (спек §7, решение 5): элементы строятся только для окна строк вокруг
/// видимой части плюс prefetch по направлению прокрутки; высоты всех строк — в кэше (RowHeights), ещё не
/// построенные — по оценке. Строки окна сопоставляются по id, как в ForEach; ушедшая из окна строка удаляется вместе
/// со своим @State. Строкам лучше быть Equatable: сдвиг окна проходит по всем строкам окна.
public struct List<Data: RandomAccessCollection, ID: Hashable, Content: View>: PrimitiveView {
  public let data: Data
  let id: KeyPath<Data.Element, ID>
  let estimatedRowHeight: Float
  let row: (Data.Element) -> Content

  public init(_ data: Data, id: KeyPath<Data.Element, ID>, estimatedRowHeight: Float = 44,
              @ViewBuilder row: @escaping (Data.Element) -> Content) {
    self.data = data; self.id = id; self.estimatedRowHeight = estimatedRowHeight; self.row = row
  }
  public init(_ data: Data, estimatedRowHeight: Float = 44, @ViewBuilder row: @escaping (Data.Element) -> Content)
    where Data.Element: Identifiable, ID == Data.Element.ID {
    self.init(data, id: \.id, estimatedRowHeight: estimatedRowHeight, row: row)
  }
  public init(_ range: Range<Int>, estimatedRowHeight: Float = 44, @ViewBuilder row: @escaping (Int) -> Content)
    where Data == Range<Int>, ID == Int {
    self.init(range, id: \.self, estimatedRowHeight: estimatedRowHeight, row: row)
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .scroll) { ListBox(view) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: ListBox<Data, ID, Content>.self)
    box.view = view
    r.reconcileList(box, e)
  }
}

/// Обёртка строки: ровно одна нода на строку (.zstack, прижата к левому верхнему углу) — layout .list меряет и ставит
/// строки по нодам-детям, а view строки может дать и ноль, и несколько нод.
public struct _ListRow<Content: View>: PrimitiveView {
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .zstack, content: view.content)
  }
}

/// Бокс элемента List: значение view (для пересборки окна без родителя) и его .list-нода.
final class ListBox<Data: RandomAccessCollection, ID: Hashable, Content: View>: ElementBox {
  var view: List<Data, ID, Content>
  var list: Int32 = RenderTree.none
  init(_ v: List<Data, ID, Content>) { view = v }

  /// Scene помечает элемент, когда нужное окно строк разошлось с построенным (скролл, замер высот).
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    let saved = (r.parentNode, r.prevNode, r.env)
    r.parentNode = r.nearestNode(above: e)
    r.prevNode = r.nodeBefore(e)
    r.env = r.store.elements[Int(e)].env
    r.reconcileList(self, e)
    (r.parentNode, r.prevNode, r.env) = saved
  }
}

extension Reconciler {
  /// Тело List: scroll-нода элемента, под ней .list-нода, окно строк по tree.listRange, строки — ForEach по срезу
  /// данных в обёртках _ListRow.
  mutating func reconcileList<D: RandomAccessCollection, ID: Hashable, C: View>(_ box: ListBox<D, ID, C>, _ e: Int32) {
    let v = box.view
    let scroll = store.elements[Int(e)].node
    tree.setScroll(scroll, axis: .vertical)
    tree.setLayout(scroll, LayoutProps(flexGrow: 1))
    place(scroll)
    if box.list == RenderTree.none {
      box.list = tree.makeList(count: v.data.count, estimate: v.estimatedRowHeight)
      tree.appendChild(box.list, to: scroll)
    }
    tree.setListCount(box.list, v.data.count)
    let rows = tree.listRange(box.list)
    let lo = v.data.index(v.data.startIndex, offsetBy: rows.lowerBound)
    let hi = v.data.index(lo, offsetBy: rows.count)
    let row = v.row
    let saved = (parentNode, prevNode)
    parentNode = box.list; prevNode = RenderTree.none
    children(of: e) { r in r.child(ForEach(v.data[lo..<hi], id: v.id) { _ListRow(content: row($0)) }) }
    (parentNode, prevNode) = saved
    tree.setListWindow(box.list, first: rows.lowerBound, built: rows.count, owner: e)
    finish(e)
  }
}
```

`Sources/Blink/Tree/Scene.swift` — `measure` разбить на две функции и добавить `markListsNeedingRows`:

```swift
  /// Время body в секундах, под signpost'ом стадии. Запись в статистику — отдельно: commit копит время проходов.
  private func timed(_ stage: FrameStats.Stage, _ body: () -> Void) -> Double {
    let t0 = ContinuousClock.now
    Signposts.interval(stage, body)
    let d = (ContinuousClock.now - t0).components
    return Double(d.seconds) + Double(d.attoseconds) / 1e18
  }

  private func record(_ stage: FrameStats.Stage, _ seconds: Double) {
    statsLock.withLock { $0.record(stage, seconds: seconds) }
  }

  private func measure(_ stage: FrameStats.Stage, _ body: () -> Void) { record(stage, timed(stage, body)) }

  /// После layout (решение 5): List, чьё построенное окно не совпадает с нужным под текущий offset и размер скролла,
  /// помечается на пересборку. true — пометил хотя бы один. Без аллокаций.
  private func markListsNeedingRows() -> Bool {
    var marked = false
    var i = 0
    while i < tree.lists.count {
      let l = tree.lists[i]
      i += 1
      guard l.node != RenderTree.none, l.owner != ElementStore.none else { continue }
      let want = tree.listRange(l.node)
      if want.lowerBound != Int(l.first) || want.count != Int(l.built) {
        elements.markNeedsBuild(l.owner)
        marked = true
      }
    }
    return marked
  }
```

`commit()` целиком:

```swift
  @discardableResult
  public func commit() -> Bool {
    syncScrolls()
    // Проходы build → layout, пока окна List не сойдутся с нужными: окно считается по размеру скролла и высотам
    // строк, а их знает только layout. Обычно 1 проход; сдвиг скролла или замер строк не по оценке — 2.
    var laidOut = false, built = false
    var buildTime = 0.0, layoutTime = 0.0
    var pass = 0
    while true {
      if rootElement != ElementStore.none && elements.isDirty(rootElement) {
        buildTime += timed(.build) { withReconciler { $0.rebuildDirty() } }
        built = true
      }
      if tree.isDirty(root) {
        layoutTime += timed(.layout) { tree.layout(root: root, constraints: .tight(viewport)) }
        laidOut = true
      }
      pass += 1
      guard markListsNeedingRows() else { break }
      // Не сошлось за 3 прохода (высоты строк сильно расходятся с оценкой) — дособерём следующим commit'ом.
      if pass == 3 { schedule(); break }
    }
    if built { record(.build, buildTime) }
    if laidOut { record(.layout, layoutTime) }
    dropFreedScrolls()
    guard laidOut || tree.paintGeneration != publishedPaint else { return false }
    measure(.snapshot) {
      SnapshotBuilder.build(tree, root: root, viewport: viewport, into: &back)
      generation &+= 1
      back.generation = generation
    }
    publishedPaint = tree.paintGeneration
    source.publish(back)
    notifyScrollsIfChanged()
    // ponytail: окно, в котором render thread внутри nextFrame ещё держит буфер, куда UI сейчас начнёт писать, —
    // одна COW-копия за кадр. Лечится третьим буфером или publish(inout), возвращающим предыдущий snapshot.
    swap(&front, &back)
    return true
  }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `ListTests`; `SceneTests.commitPublishesOnlyWhenSomethingChanged` (статистика `.layout`/`.snapshot` > 0) и остальные без изменений.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/List.swift Sources/Blink/Tree/Scene.swift Tests/BlinkTests/ListTests.swift
git commit -m "feat: виртуализированный List (окно строк, кэш высот, prefetch) и сведение окна в commit" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 6: Жесты — `onTapGesture`/`onLongPressGesture`/`onDrag`, реестр целей, `Scene.dispatch`

**Files:**
- Create: `Sources/Blink/View/Gestures.swift`
- Modify: `Sources/Blink/View/ElementStore.swift` (`gestures`, `register`, `free`)
- Modify: `Sources/Blink/Tree/Scene.swift` (`dispatch`, `handle`)
- Test: `Tests/BlinkTests/GestureTests.swift`

**Interfaces:**
- Consumes (Tasks 2–5): `PaintProps(hitID:hitMask:)`, `GestureMask`, `SnapshotSource.hitTest(_:mask:)`, `Scene.scrollOffsets`, `List`, `RenderTree.scroll(_:)`; Reconciler internal API (`match/place/children/finish/parentNode/prevNode/store/tree`).
- Produces:
  - `struct GestureEvent: Equatable, Sendable { enum Kind: UInt8 { tap, longPress, dragChanged, dragEnded }; kind; target: UInt32; location: SIMD2<Float>; translation: SIMD2<Float>; init(kind:target:location:translation: = .zero) }`, `GestureEvent.Kind.mask: GestureMask`
  - `struct DragValue: Equatable, Sendable { location: SIMD2<Float>; translation: SIMD2<Float> }`
  - `View.onTapGesture(perform:)`, `View.onLongPressGesture(perform:)`, `View.onDrag(changed:ended:)` → `_GestureModifier<Self>`
  - `final class GestureBox: ElementBox { id: UInt32; handle(_ e: GestureEvent) }`
  - `ElementStore.gestures: [UInt32: GestureBox]`, `ElementStore.register(_ g: GestureBox)`
  - `Scene.dispatch(_ e: GestureEvent)` (nonisolated, Task на UIActor), `Scene.handle(_ e: GestureEvent)` (internal, UIActor)

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/GestureTests.swift`:

```swift
import Testing
@testable import Blink

/// Кнопка 40×40 в левом верхнем углу (tap) внутри области 100×100 (long press).
private struct Panel: View {
  @State fileprivate var taps = 0
  @State fileprivate var holds = 0
  var body: some View {
    VStack(alignment: .leading) {
      Rectangle(fill: taps == 0 ? .black : .white).frame(width: 40, height: 40)
        .onTapGesture { taps += 1 }
    }
    .frame(width: 100, height: 100)
    .onLongPressGesture { holds += 1 }
  }
}

@Test @UIActor func tapAndLongPressReachTheirHandlers() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Panel())
  scene.commit()
  let tap = scene.source.hitTest(SIMD2(10, 10), mask: .tap)
  let hold = scene.source.hitTest(SIMD2(10, 10), mask: .longPress)
  #expect(tap != nil && hold != nil && tap != hold)
  #expect(scene.source.hitTest(SIMD2(70, 70), mask: .tap) == nil)
  #expect(scene.source.hitTest(SIMD2(70, 70), mask: .longPress) == hold)
  scene.handle(GestureEvent(kind: .tap, target: tap!, location: SIMD2(10, 10)))
  scene.handle(GestureEvent(kind: .longPress, target: hold!, location: SIMD2(70, 70)))
  let panel = (scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<Panel>).view
  #expect(panel.taps == 1 && panel.holds == 1)
  scene.commit()
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0))
  #expect(frame.rects.contains { $0.color0 == SIMD4(1, 1, 1, 1) })       // кнопка побелела
}

@Test @UIActor func eventForRemovedTargetIsDropped() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Panel())
  scene.commit()
  let tap = scene.source.hitTest(SIMD2(10, 10), mask: .tap)!
  #expect(scene.elements.gestures[tap] != nil)
  scene.setContent(Rectangle(fill: .black))
  scene.commit()
  #expect(scene.elements.gestures.isEmpty)
  scene.handle(GestureEvent(kind: .tap, target: tap, location: .zero))   // никого не зовёт и не падает
}

@UIActor private final class DragLog {
  var changed: [DragValue] = []
  var ended: [DragValue] = []
}

private struct Draggable: View {
  let log: DragLog
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50)
      .onDrag(changed: { log.changed.append($0) }, ended: { log.ended.append($0) })
  }
}

@Test @UIActor func dragEventsCarryTranslation() {
  let log = DragLog()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Draggable(log: log))
  scene.commit()
  let id = scene.source.hitTest(SIMD2(5, 5), mask: .drag)!
  #expect(scene.source.hitTest(SIMD2(5, 5), mask: .tap) == nil)
  scene.handle(GestureEvent(kind: .dragChanged, target: id, location: SIMD2(15, 5), translation: SIMD2(10, 0)))
  scene.handle(GestureEvent(kind: .dragEnded, target: id, location: SIMD2(25, 5), translation: SIMD2(20, 0)))
  #expect(log.changed == [DragValue(location: SIMD2(15, 5), translation: SIMD2(10, 0))])
  #expect(log.ended == [DragValue(location: SIMD2(25, 5), translation: SIMD2(20, 0))])
}

private struct PickList: View {
  @State fileprivate var picked = -1
  var body: some View {
    List(0..<1000, estimatedRowHeight: 20) { i in
      Rectangle(fill: picked == i ? .white : .black).frame(height: 20).onTapGesture { picked = i }
    }
  }
}

/// Смещение 405: точка y 10 на экране — content y 415 — строка 20.
@Test @UIActor func tapInScrolledListHitsTheRowUnderTheFinger() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(PickList())
  scene.commit()
  let s = scene.tree.children(of: scene.root)[0]
  scene.scrollOffsets.set(scene.tree.scroll(s).id, SIMD2(0, 405))
  scene.commit()
  let target = scene.source.hitTest(SIMD2(50, 10), mask: .tap)!
  scene.handle(GestureEvent(kind: .tap, target: target, location: SIMD2(50, 10)))
  #expect((scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<PickList>).view.picked == 20)
}

@Test @UIActor func dispatchDeliversOnUIActor() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Panel())
  scene.commit()
  let tap = scene.source.hitTest(SIMD2(10, 10), mask: .tap)!
  scene.dispatch(GestureEvent(kind: .tap, target: tap, location: SIMD2(10, 10)))
  var taps = 0
  for _ in 0..<200 where taps == 0 {
    try? await Task.sleep(for: .milliseconds(5))
    taps = (scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<Panel>).view.taps
  }
  #expect(taps == 1)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`onTapGesture`, `GestureEvent`, `Scene.handle` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/View/Gestures.swift`:

```swift
/// Событие жеста от host view (решение 8): цель — id из hit-test'а (PaintProps.hitID), координаты — сцены.
public struct GestureEvent: Equatable, Sendable {
  public enum Kind: UInt8, Sendable {
    case tap, longPress, dragChanged, dragEnded
    /// Какой маской искать цель в hit-test'е.
    public var mask: GestureMask {
      switch self {
      case .tap: .tap
      case .longPress: .longPress
      case .dragChanged, .dragEnded: .drag
      }
    }
  }
  public var kind: Kind
  public var target: UInt32
  public var location: SIMD2<Float>
  public var translation: SIMD2<Float>     // drag: от начала жеста; иначе 0
  public init(kind: Kind, target: UInt32, location: SIMD2<Float>, translation: SIMD2<Float> = .zero) {
    self.kind = kind; self.target = target; self.location = location; self.translation = translation
  }
}

/// Значение перетаскивания для onDrag: точка пальца (координаты сцены) и сдвиг от начала жеста.
public struct DragValue: Equatable, Sendable {
  public var location: SIMD2<Float>
  public var translation: SIMD2<Float>
}

/// Бокс элемента-модификатора жеста: обработчики из последнего rebuild и id цели (ElementStore.register).
final class GestureBox: ElementBox {
  var id: UInt32 = 0
  var tap: (@UIActor () -> Void)?
  var longPress: (@UIActor () -> Void)?
  var dragChanged: (@UIActor (DragValue) -> Void)?
  var dragEnded: (@UIActor (DragValue) -> Void)?

  func handle(_ e: GestureEvent) {
    let v = DragValue(location: e.location, translation: e.translation)
    switch e.kind {
    case .tap: tap?()
    case .longPress: longPress?()
    case .dragChanged: dragChanged?(v)
    case .dragEnded: dragEnded?(v)
    }
  }
}

/// Цель жестов (решение 7): нода .zstack вокруг content с hitID/hitMask в paint. Каждый модификатор — своя нода и
/// свой id; вложенные цели делят жесты по маске, из вложенных побеждает внутренняя.
public struct _GestureModifier<Content: View>: PrimitiveView {
  let mask: GestureMask
  let tap: (@UIActor () -> Void)?
  let longPress: (@UIActor () -> Void)?
  let dragChanged: (@UIActor (DragValue) -> Void)?
  let dragEnded: (@UIActor (DragValue) -> Void)?
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { GestureBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: GestureBox.self)
    if created { r.store.register(box) }
    box.tap = view.tap
    box.longPress = view.longPress
    box.dragChanged = view.dragChanged
    box.dragEnded = view.dragEnded
    let n = r.store.elements[Int(e)].node
    r.tree.setPaint(n, PaintProps(hitID: box.id, hitMask: view.mask))
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  public func onTapGesture(perform action: @escaping @UIActor () -> Void) -> _GestureModifier<Self> {
    .init(mask: .tap, tap: action, longPress: nil, dragChanged: nil, dragEnded: nil, content: self)
  }

  public func onLongPressGesture(perform action: @escaping @UIActor () -> Void) -> _GestureModifier<Self> {
    .init(mask: .longPress, tap: nil, longPress: action, dragChanged: nil, dragEnded: nil, content: self)
  }

  /// Перетаскивание: цель берётся в точке касания и держит жест до конца. ponytail: внутри скролла UIKit может отдать
  /// жест UIScrollView (решение 8).
  public func onDrag(changed: @escaping @UIActor (DragValue) -> Void,
                     ended: @escaping @UIActor (DragValue) -> Void = { _ in }) -> _GestureModifier<Self> {
    .init(mask: .drag, tap: nil, longPress: nil, dragChanged: changed, dragEnded: ended, content: self)
  }
}
```

`Sources/Blink/View/ElementStore.swift` — хранимые свойства рядом с `layouts`:

```swift
  /// Цели жестов по id (PaintProps.hitID, решение 7): Scene.handle находит обработчик. id не переиспользуются
  /// (UInt32 с переносом, 0 пропускается): событие, дошедшее до удалённой цели, просто теряется.
  var gestures: [UInt32: GestureBox] = [:]
  var nextGestureID: UInt32 = 0
```

метод:

```swift
  /// Выдать боксу id цели и записать его в реестр (при создании элемента-модификатора жеста).
  mutating func register(_ g: GestureBox) {
    nextGestureID &+= 1
    if nextGestureID == 0 { nextGestureID = 1 }
    g.id = nextGestureID
    gestures[g.id] = g
  }
```

в `free(_:)` заменить строки `boxes[n]?.willFree()` и `if let env = boxes[n] as? EnvironmentBox { … }` на:

```swift
    if let b = boxes[n] {
      b.willFree()
      // Динамические касты только здесь: удаление элемента — путь структурных изменений, не горячий.
      switch b {
      case let env as EnvironmentBox: freeEnvironments.append(env.slot)
      case let g as GestureBox: gestures[g.id] = nil
      default: break
      }
    }
```

`Sources/Blink/Tree/Scene.swift`:

```swift
  /// С любого потока (host view на main): доставить событие жеста на UIActor. Цель могла исчезнуть, пока событие
  /// шло, — тогда оно теряется.
  public nonisolated func dispatch(_ e: GestureEvent) {
    Task { @UIActor [self] in handle(e) }
  }

  /// UIActor: обработчик цели e.target (internal — тесты зовут без прыжка). Обработчик пишет @State → invalidate →
  /// commit по обычному расписанию.
  func handle(_ e: GestureEvent) { elements.gestures[e.target]?.handle(e) }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `GestureTests`; `ElementStoreTests`/`EnvironmentTests` без изменений.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Gestures.swift Sources/Blink/View/ElementStore.swift Sources/Blink/Tree/Scene.swift Tests/BlinkTests/GestureTests.swift
git commit -m "feat: жесты tap/long press/drag — цели в snapshot'е, реестр по id, доставка на UIActor" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 7: Host view — зеркало `UIScrollView`, распознаватели жестов, `attach(scene:)`

**Files:**
- Modify: `Sources/Blink/Render/HostView.swift`
- Test: `Tests/BlinkTests/HostScrollTests.swift` (под `#if canImport(UIKit)`: идёт только в `TEST-IOS`)

**Interfaces:**
- Consumes (Tasks 3–6): `Scene.source/scrollOffsets/observeScrolls/scrollDidChange/dispatch`, `SnapshotSource.scrolls/hitTest(_:mask:)`, `FrameSnapshot.ScrollInfo.{id, axis, parent, origin, frame, contentSize}`, `ScrollOffsets.set/offset`, `GestureEvent`, `GestureEvent.Kind.mask`, `Axis`.
- Produces:
  - `BlinkHostView.attach(scene: Scene) throws -> FrameLoop` — рендер плюс ввод
  - `BlinkHostView.attach(_ source: FrameSource)` — как раньше, но сначала отцепляет прошлую сцену (её `UIScrollView` убираются, смещения остаются в `ScrollOffsets`)
  - `BlinkHostView.scene: Scene?` (weak, только чтение), `scrollViews: [UInt32: BlinkScrollView]` (internal, только чтение), `syncScrollViews()` (internal), `deliver(_ kind: GestureEvent.Kind, at p: CGPoint)` (internal)
  - `final class BlinkScrollView: UIScrollView { let id: UInt32 }`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/HostScrollTests.swift`:

```swift
#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

private struct Feed: View {
  var count: Int
  var body: some View { ScrollView { ForEach(0..<count) { _ in Rectangle(fill: .white).frame(height: 50) } } }
}

private struct Carousel: View {
  var body: some View {
    ScrollView {
      Rectangle(fill: .black).frame(height: 70)
      ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }.frame(height: 40)
    }
  }
}

private struct Button: View {
  @State fileprivate var taps = 0
  var body: some View {
    Rectangle(fill: taps == 0 ? .black : .white).frame(width: 40, height: 40).onTapGesture { taps += 1 }
  }
}

/// Ждёт (≤ 1 с), пока условие на UIActor не станет истинным: commit'ы из scrollDidChange и события из dispatch
/// приходят Task'ами.
private func eventually(_ cond: @escaping @UIActor () -> Bool) async -> Bool {
  for _ in 0..<200 {
    if await Task(operation: { @UIActor in cond() }).value { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return false
}

/// Контент строится внутри замыкания на UIActor: view-значение, созданное на main, в Swift 6 туда не передать.
@MainActor
private func host(_ content: @escaping @UIActor @Sendable (Scene) -> Void) async throws -> (BlinkHostView, Scene, FrameLoop) {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
  let scene = Scene(viewport: SIMD2(100, 100))
  await Task { @UIActor in content(scene); scene.commit() }.value
  let loop = try view.attach(scene: scene)
  return (view, scene, loop)
}

@MainActor
@Test func hostMirrorsScrollNodesAsScrollViews() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Feed(count: 60)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.scrollViews.count == 1 && sv.superview === view)
  #expect(sv.frame == CGRect(x: 0, y: 0, width: 100, height: 100) && sv.contentSize == CGSize(width: 100, height: 3000))
  #expect(sv.contentInsetAdjustmentBehavior == .never && sv.alwaysBounceVertical)
  sv.contentOffset = CGPoint(x: 0, y: 700)                              // как палец: делегат → ScrollOffsets → commit
  #expect(scene.scrollOffsets.offset(sv.id) == SIMD2(0, 700))
  #expect(await eventually { scene.tree.scroll(scene.tree.children(of: scene.root)[0]).offset == SIMD2(0, 700) })
}

@MainActor
@Test func nestedScrollViewLivesInsideItsParent() async throws {
  let (view, _, loop) = try await host { $0.setContent(Carousel()) }
  defer { loop.stop() }
  #expect(view.scrollViews.count == 2)
  let outer = try #require(view.scrollViews.values.first { $0.superview === view })
  let inner = try #require(view.scrollViews.values.first { $0.superview === outer })
  #expect(inner.frame == CGRect(x: 0, y: 70, width: 100, height: 40) && inner.contentSize == CGSize(width: 300, height: 40))
  #expect(inner.alwaysBounceHorizontal && !inner.alwaysBounceVertical)
}

@MainActor
@Test func vanishedScrollIsRemovedAndReattachRestoresOffset() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Feed(count: 60)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  let id = sv.id
  sv.contentOffset = CGPoint(x: 0, y: 300)
  // Переподключение (демо переключает сцены): старые UIScrollView уходят, новые берут смещение из ScrollOffsets.
  loop.stop()
  let loop2 = try view.attach(scene: scene)
  defer { loop2.stop() }
  #expect(sv.superview == nil && view.scrollViews[id]?.contentOffset == CGPoint(x: 0, y: 300))
  await Task { @UIActor in scene.setContent(Rectangle(fill: .white)); scene.commit() }.value
  view.syncScrollViews()
  #expect(view.scrollViews.isEmpty && scene.scrollOffsets.offset(id) == nil)
}

@MainActor
@Test func deliverHitTestsAndDispatchesTapToUIActor() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Button()) }
  defer { loop.stop() }
  view.deliver(.tap, at: CGPoint(x: 90, y: 90))                          // мимо кнопки
  view.deliver(.tap, at: CGPoint(x: 10, y: 10))
  #expect(await eventually { (scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<Button>).view.taps == 1 })
}

@MainActor
@Test func plainAttachDropsSceneInput() async throws {
  let (view, _, loop) = try await host { $0.setContent(Feed(count: 60)) }
  loop.stop()
  let loop2 = try view.attach(StaticSource())                            // StaticSource — из HostViewTests.swift
  defer { loop2.stop() }
  #expect(view.scene == nil && view.scrollViews.isEmpty)
}
#endif
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST-IOS`
Expected: FAIL — ошибки компиляции (`attach(scene:)`, `scrollViews`, `deliver`, `BlinkScrollView` не определены). На macOS (`TEST`) файл не компилируется в тесты вовсе.

- [ ] **Step 3: Implement**

`Sources/Blink/Render/HostView.swift` целиком:

```swift
#if canImport(UIKit)
import UIKit
import QuartzCore

/// Host view (спек §3): CAMetalLayer, куда рисует FrameLoop; для сцены — ещё и ввод (решения 8, 9): скрытые
/// UIScrollView по скроллам последнего snapshot'а и распознаватели tap / long press / pan с hit-test'ом по snapshot'у.
/// Только main thread.
open class BlinkHostView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
  open override class var layerClass: AnyClass { CAMetalLayer.self }
  public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
  /// weak: владеет циклом вызывающий attach. Нужен, чтобы отдавать ему contentsScale с main thread —
  /// render thread не имеет права читать это свойство слоя сам.
  private weak var loop: FrameLoop?
  /// Сцена, чей ввод обслуживает view (attach(scene:)); nil — только рисуем (attach(_:)).
  public private(set) weak var scene: Scene?
  /// Зеркало скроллов (решение 9): UIScrollView по ScrollInfo.id.
  private(set) var scrollViews: [UInt32: BlinkScrollView] = [:]
  /// Цель текущего drag (0 — нет): берётся в точке касания, держится до конца жеста.
  private var dragTarget: UInt32 = 0
  private var gesturesInstalled = false
  private lazy var pan: UIPanGestureRecognizer = {
    let p = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    p.delegate = self
    return p
  }()

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = true
    metalLayer.device = MTLCreateSystemDefaultDevice()
    metalLayer.pixelFormat = Renderer.colorFormat
    metalLayer.framebufferOnly = true
    metalLayer.maximumDrawableCount = 3
    metalLayer.presentsWithTransaction = false
  }

  public required init?(coder: NSCoder) { fatalError("BlinkHostView: только программно") }

  open override func didMoveToWindow() {
    super.didMoveToWindow()
    if let scale = window?.screen.nativeScale { metalLayer.contentsScale = scale }
    loop?.setContentsScale(metalLayer.contentsScale)
    setNeedsLayout()
  }

  open override func layoutSubviews() {
    super.layoutSubviews()
    let s = metalLayer.contentsScale
    metalLayer.drawableSize = CGSize(width: bounds.width * s, height: bounds.height * s)
    loop?.setContentsScale(s)
  }

  /// Создаёт Renderer и FrameLoop, запускает цикл. Вызывающий держит FrameLoop. Ввод прошлой сцены отцепляется:
  /// её UIScrollView убираются (смещения остаются в ScrollOffsets и вернутся при следующем attach(scene:)).
  public func attach(_ source: FrameSource) throws -> FrameLoop {
    detachScene()
    guard let device = metalLayer.device else { throw MetalError.noDevice }
    let renderer = try Renderer(context: MetalContext(device: device))
    let loop = FrameLoop(layer: metalLayer, renderer: renderer, source: source)
    self.loop = loop
    loop.start()
    return loop
  }

  /// Как attach(_:), плюс ввод сцены: скрытые UIScrollView по её скроллам и жесты с hit-test'ом.
  public func attach(scene: Scene) throws -> FrameLoop {
    let loop = try attach(scene.source)
    self.scene = scene
    scene.observeScrolls { [weak self] in Task { @MainActor [weak self] in self?.syncScrollViews() } }
    installGestures()
    syncScrollViews()
    return loop
  }

  private func detachScene() {
    scene?.observeScrolls(nil)
    scene = nil
    dragTarget = 0
    for (_, v) in scrollViews { v.removeFromSuperview() }
    scrollViews.removeAll()
  }

  // MARK: - Скроллы (решение 9)

  /// Привести UIScrollView к скроллам последнего snapshot'а: создать недостающие (со смещением из ScrollOffsets, если
  /// скролл уже прокручивали), вложить во view родительского скролла, выставить frame, contentSize и bounce по оси,
  /// удалить исчезнувшие. Смещения исчезнувших не трогаем: скролл мог выпасть из snapshot'а по culling'у; смещения
  /// удалённых из дерева убирает Scene. Родитель в snapshot'е всегда раньше ребёнка (pre-order).
  func syncScrollViews() {
    guard let scene else { return }
    let infos = scene.source.scrolls
    var alive = Set<UInt32>()
    for info in infos {
      let v: BlinkScrollView
      let fresh = scrollViews[info.id] == nil
      if let old = scrollViews[info.id] {
        v = old
      } else {
        v = BlinkScrollView(id: info.id)
        v.delegate = self
        scrollViews[info.id] = v
      }
      let parent: UIView = info.parent >= 0 ? (scrollViews[infos[Int(info.parent)].id] ?? self) : self
      if v.superview !== parent { parent.insertSubview(v, at: 0) }   // ниже оверлеев host'а и индикаторов родителя
      let f = CGRect(x: info.origin.x, y: info.origin.y, width: CGFloat(info.frame.size.x), height: CGFloat(info.frame.size.y))
      if v.frame != f { v.frame = f }
      let cs = CGSize(width: CGFloat(info.contentSize.x), height: CGFloat(info.contentSize.y))
      if v.contentSize != cs { v.contentSize = cs }
      v.alwaysBounceVertical = info.axis == .vertical
      v.alwaysBounceHorizontal = info.axis == .horizontal
      if fresh, let o = scene.scrollOffsets.offset(info.id) { v.contentOffset = CGPoint(x: o.x, y: o.y) }
      alive.insert(info.id)
    }
    for (id, v) in scrollViews where !alive.contains(id) {
      v.removeFromSuperview()
      scrollViews[id] = nil
    }
  }

  public func scrollViewDidScroll(_ v: UIScrollView) {
    guard let v = v as? BlinkScrollView, let scene else { return }
    scene.scrollOffsets.set(v.id, SIMD2(Double(v.contentOffset.x), Double(v.contentOffset.y)))
    scene.scrollDidChange()
  }

  // MARK: - Жесты (решение 8)

  private func installGestures() {
    guard !gesturesInstalled else { return }
    gesturesInstalled = true
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
    addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:))))
    addGestureRecognizer(pan)
  }

  @objc private func handleTap(_ g: UITapGestureRecognizer) { deliver(.tap, at: g.location(in: self)) }

  @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
    if g.state == .began { deliver(.longPress, at: g.location(in: self)) }
  }

  /// Hit-test по последнему snapshot'у и текущим смещениям → событие на UIActor. internal: тесты зовут напрямую.
  func deliver(_ kind: GestureEvent.Kind, at p: CGPoint) {
    guard let scene else { return }
    let q = SIMD2(Float(p.x), Float(p.y))
    guard let id = scene.source.hitTest(q, mask: kind.mask) else { return }
    scene.dispatch(GestureEvent(kind: kind, target: id, location: q))
  }

  /// Цель drag — в точке касания (текущая точка − перемещение), до начала движения. Нет цели — pan не начинается и
  /// не мешает скроллам. UIView зовёт этот же метод и для чужих распознавателей: их отдаём super.
  open override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
    guard g === pan, let scene else { return super.gestureRecognizerShouldBegin(g) }
    let p = pan.location(in: self), t = pan.translation(in: self)
    dragTarget = scene.source.hitTest(SIMD2(Float(p.x - t.x), Float(p.y - t.y)), mask: .drag) ?? 0
    return dragTarget != 0
  }

  @objc private func handlePan(_ g: UIPanGestureRecognizer) {
    guard let scene, dragTarget != 0 else { return }
    let kind: GestureEvent.Kind
    switch g.state {
    case .began, .changed: kind = .dragChanged
    case .ended, .cancelled, .failed: kind = .dragEnded
    default: return
    }
    let p = g.location(in: self), t = g.translation(in: self)
    scene.dispatch(GestureEvent(kind: kind, target: dragTarget, location: SIMD2(Float(p.x), Float(p.y)),
                                translation: SIMD2(Float(t.x), Float(t.y))))
    if kind == .dragEnded { dragTarget = 0 }
  }
}

/// Скрытый UIScrollView scroll-ноды (спек §7): прозрачный, без контента — только физика, bounce, индикаторы и жесты.
/// Смещение уходит в ScrollOffsets через делегата (BlinkHostView).
public final class BlinkScrollView: UIScrollView {
  public let id: UInt32

  init(id: UInt32) {
    self.id = id
    super.init(frame: .zero)
    backgroundColor = .clear
    isOpaque = false
    contentInsetAdjustmentBehavior = .never
  }

  required init?(coder: NSCoder) { fatalError("BlinkScrollView: только программно") }
}
#endif
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST-IOS`
Expected: PASS — все тесты, включая `HostScrollTests` и прежние `HostViewTests`. Затем `TEST` — PASS (на macOS файл пустой).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Render/HostView.swift Tests/BlinkTests/HostScrollTests.swift
git commit -m "feat: host view — скрытые UIScrollView по скроллам сцены, жесты с hit-test'ом, attach(scene:)" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 8: Картинки — LRU под бюджетом, отложенное освобождение слотов, очередь декода, `Image(named:)`

**Files:**
- Modify: `Sources/Blink/Render/TextureTable.swift` (`retire`/`recycle`/`freeSlots`/`availableSlots` вместо `unregister`)
- Modify: `Sources/Blink/Render/ImageStore.swift` (целиком: состояния с кадрами, LRU, `beginFrame`, `DecodeQueue`, `DecodeInbox`)
- Modify: `Sources/Blink/Render/SnapshotSource.swift` (`images?.beginFrame()` перед сборкой кадра)
- Modify: `Sources/Blink/View/Primitives.swift` (`Image(named:)`)
- Modify: `Tests/BlinkTests/ImageTests.swift` (тест про исчерпанные слоты — новое поведение)
- Test: `Tests/BlinkTests/ImageEvictionTests.swift`

**Interfaces:**
- Consumes: `ImageDecoder.decode(_:maxPixel:)`, `ImageRegistry.shared.source(_:)`, `DecodedImage`, `TextureTable.tryRegister`, `Signposts.diagnostics`.
- Produces:
  - `TextureTable.reuseDelay: UInt64 = 4`, `retire(_ slot: UInt32, frame: UInt64)`, `recycle(frame: UInt64)`, `freeSlots: Int`, `availableSlots: Int` (свободные + возвращающиеся); `unregister` удалён
  - `ImageStore.budget: Int` (public var, 64 МБ), `ImageStore.slotReserve = 4`, `beginFrame()`, `status(_:) -> Status` (`.absent/.loading/.ready/.failed`, для тестов), `frame`, `bytes`; `resolve`/`drain` — прежние сигнатуры
  - `DecodeQueue` (`workers = 2`, `staleFrames: UInt64 = 30`, `request/touch/advance(to:)/cancelAll`), `DecodeInbox`
  - `SnapshotSource.nextFrame` зовёт `context.images?.beginFrame()` только когда кадр действительно строится

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ImageEvictionTests.swift`:

```swift
import Testing
import Foundation
import Metal
import ImageIO
import CoreGraphics
@testable import Blink

/// side×side PNG одного серого.
private func png(_ side: Int, _ gray: CGFloat) -> Data {
  let space = CGColorSpaceCreateDeviceRGB()
  let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
  ctx.setFillColor(CGColor(colorSpace: space, components: [gray, gray, gray, 1])!)
  ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  CGImageDestinationFinalize(dest)
  return data as Data
}

/// Сливает inbox, пока ни одна из картинок не останется в загрузке (≤ 2 с): декод идёт в фоне. Тест играет роль
/// render thread'а — обращения к store последовательны.
private func settle(_ store: ImageStore, _ ids: [ImageID]) async {
  for _ in 0..<400 {
    store.drain()
    if ids.allSatisfy({ store.status($0) != .loading }) { return }
    try? await Task.sleep(for: .milliseconds(5))
  }
}

/// Бюджет — три картинки 16×16 (по 1024 байта): четвёртая выталкивает давно неиспользованную, её слот возвращается
/// через reuseDelay кадров, а сама картинка при следующем появлении декодируется заново.
@Test func storeEvictsLeastRecentlyUsedOverBudgetAndRecyclesSlotsLater() async throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let store = ImageStore(device: ctx.device, textures: table)
  store.budget = 3 * 1024
  let ids = (0..<4).map { ImageRegistry.shared.id(for: .data(png(16, CGFloat($0) * 0.2 + 0.1))) }
  store.beginFrame()                                                       // кадр 1: просим все четыре
  for id in ids { #expect(store.resolve(id, maxPixel: 16) == nil) }
  await settle(store, ids)
  #expect(ids.allSatisfy { store.status($0) == .ready } && store.bytes == 4 * 1024 && table.freeSlots == 60)
  store.beginFrame()                                                       // кадр 2: все нужны были на кадре 1 — никого
  #expect(store.bytes == 4 * 1024)
  for id in ids.dropFirst() { _ = store.resolve(id, maxPixel: 16) }        // первая больше не нужна
  store.beginFrame()                                                       // кадр 3: вытесняется первая
  #expect(store.status(ids[0]) == .absent && store.bytes == 3 * 1024)
  #expect(table.freeSlots == 60 && table.availableSlots == 61)             // слот отставлен, но ещё не свободен
  for _ in 0..<3 { store.beginFrame() }                                    // кадры 4…6
  #expect(table.freeSlots == 60)
  store.beginFrame()                                                       // кадр 7 = 3 + reuseDelay
  #expect(table.freeSlots == 61)
  #expect(store.resolve(ids[0], maxPixel: 16) == nil && store.status(ids[0]) == .loading)
}

/// Запрос, который 40 кадров никто не подтверждал, не становится текстурой: его выбрасывает очередь (если воркер
/// не успел начать) или drain (если декод уже пришёл).
@Test func staleRequestNeverBecomesATexture() async throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let store = ImageStore(device: ctx.device, textures: table)
  let id = ImageRegistry.shared.id(for: .data(png(8, 0.5)))
  store.beginFrame()
  _ = store.resolve(id, maxPixel: 8)
  for _ in 0..<40 { store.beginFrame() }
  await settle(store, [id])
  #expect(store.status(id) == .absent && table.freeSlots == 64 && store.bytes == 0)
}

@Test func retiredSlotComesBackAfterReuseDelay() throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let slot = table.register(PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255]))
  let free = table.freeSlots
  table.retire(slot, frame: 10)
  #expect(table.freeSlots == free && table.availableSlots == free + 1)
  table.recycle(frame: 13)
  #expect(table.freeSlots == free)
  table.recycle(frame: 14)
  #expect(table.freeSlots == free + 1 && table.availableSlots == free + 1)
}

@Test @UIActor func missingBundleImageBecomesEmptySource() {
  #expect(Image(named: "definitely-missing.png").source == .data(Data()))
}
```

В `Tests/BlinkTests/ImageTests.swift` заменить тест `imageWithoutFreeTextureSlotFailsInsteadOfTrapping` на:

```swift
/// Слоты TextureTable кончились (они общие с атласом глифов): декод выбрасывается без трапа, а картинка запросится
/// заново при следующем появлении — слоты освобождает вытеснение (решение 10 плана 5).
@Test func imageWithoutFreeTextureSlotIsRetriedInsteadOfTrapping() async throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let store = ImageStore(device: ctx.device, textures: table)
  let dummy = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255])
  for _ in 0..<TextureTable.capacity { _ = table.register(dummy) }
  let id = ImageRegistry.shared.id(for: .data(makePNG()))
  #expect(store.resolve(id, maxPixel: 8) == nil)
  var drained = false, attempts = 0
  while attempts < 100, !drained {
    try await Task.sleep(for: .milliseconds(20))
    drained = store.drain()
    attempts += 1
  }
  #expect(drained && store.status(id) == .absent)
  #expect(store.resolve(id, maxPixel: 8) == nil && store.status(id) == .loading)   // запрошена снова
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`retire`, `beginFrame`, `status`, `budget` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Render/TextureTable.swift` — убрать `unregister` и ponytail про переиспользование слотов на лету; добавить:

```swift
  /// Кадров в полёте ≤ 3, и FrameLoop строит кадр до ожидания семафора: слот, отставленный при сборке кадра N,
  /// снова свободен при сборке кадра N + reuseDelay — кадры, которые могли его читать, к этому времени завершены.
  public static let reuseDelay: UInt64 = 4
  /// Отставленные слоты с их текстурами: запись argument buffer'а и сама текстура нужны кадрам в полёте.
  private var retired: ContiguousArray<(slot: UInt32, frame: UInt64, texture: MTLTexture)> = []

  /// Освободить слот не сразу (решение 10 плана 5). bind больше не делает useResource для него: строящийся кадр эту
  /// текстуру не рисует; текстура живёт в `retired`, пока слот не вернётся.
  public func retire(_ slot: UInt32, frame: UInt64) {
    guard let t = textures[Int(slot)] else { return }
    textures[Int(slot)] = nil
    retired.append((slot, frame, t))
  }

  /// Начало сборки кадра `frame`: слоты, отставленные reuseDelay и больше кадров назад, снова свободны.
  public func recycle(frame: UInt64) {
    var i = 0
    while i < retired.count {
      if frame &- retired[i].frame >= TextureTable.reuseDelay {
        free.append(retired[i].slot)
        retired.remove(at: i)
      } else {
        i += 1
      }
    }
  }

  public var freeSlots: Int { free.count }
  /// Свободные и возвращающиеся: столько слотов будет через reuseDelay кадров, если ничего не регистрировать.
  public var availableSlots: Int { free.count + retired.count }
```

Комментарий над `buffer` сократить до: «Один shared буфер без версий: запись в слот на лету безопасна, потому что слот либо новый, либо отставлен на reuseDelay кадров (`retire`), и кадры в полёте его не читают».

`Sources/Blink/Render/ImageStore.swift` целиком:

```swift
import Metal
import Synchronization
import os   // Logger: интерполяция OSLogMessage требует импорта в файле вызова

/// Картинки на render thread (решение 8 плана 4, решение 10 плана 5): по первому запросу — декод в фоне (DecodeQueue),
/// результат через inbox, в начале кадра — текстура и слот TextureTable. Пока не готово — квад не рисуется.
/// Память: декодированное живёт в текстурах, пока его не вытеснит LRU по кадру последнего использования — когда байт
/// больше `budget` или слотов (свободных и возвращающихся) меньше `slotReserve`. Картинку, нужную на прошлом кадре, не
/// вытесняем: она на экране. Вытесненная при следующем появлении декодируется заново. Владеет Renderer.
public final class ImageStore: @unchecked Sendable {
  enum Status: Equatable { case absent, loading, ready, failed }
  private enum State {
    case loading(wanted: UInt64)                                   // кадр, на котором картинку последний раз просили
    case ready(slot: UInt32, size: SIMD2<Float>, bytes: Int, used: UInt64)
    case failed
  }

  static let slotReserve = 4
  /// Сколько байт декодированных картинок держать в текстурах. ponytail: одна цифра на процесс; реакция на memory
  /// warning — когда понадобится.
  public var budget = 64 << 20

  private var states: [ImageID: State] = [:]                     // только render thread
  private let inbox: DecodeInbox
  private let queue: DecodeQueue
  private let device: MTLDevice
  private let textures: TextureTable
  /// Номер строящегося кадра (beginFrame): LRU, свежесть запросов, возврат слотов.
  private(set) var frame: UInt64 = 0
  private(set) var bytes = 0
  private var warnedNoSlot = false

  init(device: MTLDevice, textures: TextureTable) {
    self.device = device
    self.textures = textures
    let inbox = DecodeInbox()
    self.inbox = inbox
    queue = DecodeQueue { id, outcome in inbox.post(id, outcome) }
  }

  deinit { queue.cancelAll() }

  func status(_ id: ImageID) -> Status {
    switch states[id] {
    case nil: .absent
    case .loading: .loading
    case .ready: .ready
    case .failed: .failed
    }
  }

  /// Слот и размер в px, либо nil (грузится / не декодировалась). Первое обращение ставит декод в очередь; каждое
  /// следующее — подтверждает, что картинка ещё нужна.
  func resolve(_ id: ImageID, maxPixel: Int) -> (slot: UInt32, size: SIMD2<Float>)? {
    switch states[id] {
    case .ready(let slot, let size, let bytes, _):
      states[id] = .ready(slot: slot, size: size, bytes: bytes, used: frame)
      return (slot, size)
    case .loading:
      states[id] = .loading(wanted: frame)
      queue.touch(id, frame: frame)
      return nil
    case .failed:
      return nil
    case nil:
      states[id] = .loading(wanted: frame)
      queue.request(id, source: ImageRegistry.shared.source(id), maxPixel: maxPixel, frame: frame)
      return nil
    }
  }

  /// Начало сборки кадра (SnapshotSource, перед DisplayListBuilder): номер кадра, возврат отставленных слотов,
  /// вытеснение сверх бюджета и резерва слотов.
  func beginFrame() {
    frame &+= 1
    queue.advance(to: frame)
    textures.recycle(frame: frame)
    evict()
  }

  /// Начало кадра: готовые декоды → текстуры (replace(region:) на свежей текстуре — GPU её ещё не видел). Тихий кадр
  /// (пустой inbox) не аллоцирует. true — из inbox что-то забрали: SnapshotSource пересоберёт кадр и без новой
  /// generation (иначе декод, пришедший на статичной сцене, никогда не попадёт на экран).
  @discardableResult
  func drain() -> Bool {
    let ready = inbox.take()
    for (id, outcome) in ready {
      guard case .loading(let wanted)? = states[id] else { continue }     // уже не ждём
      switch outcome {
      case .dropped:
        states[id] = nil                                                  // устарел в очереди: запросится при появлении
      case .decoded(nil):
        states[id] = .failed
      case .decoded(let img?):
        // Пока декодировалось, строка уехала за край prefetch'а: текстуру не заводим.
        if frame &- wanted >= DecodeQueue.staleFrames { states[id] = nil; continue }
        guard let t = upload(img), let slot = textures.tryRegister(t) else {
          if !warnedNoSlot {
            warnedNoSlot = true
            Signposts.diagnostics.error("ImageStore: нет слота TextureTable — картинка запросится заново")
          }
          states[id] = nil
          continue
        }
        let b = img.width * img.height * 4
        bytes += b
        states[id] = .ready(slot: slot, size: SIMD2(Float(img.width), Float(img.height)), bytes: b, used: frame)
      }
    }
    return !ready.isEmpty
  }

  private func upload(_ img: DecodedImage) -> MTLTexture? {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: img.width, height: img.height, mipmapped: false)
    desc.usage = .shaderRead
    guard let t = device.makeTexture(descriptor: desc) else { return nil }
    img.bytes.withUnsafeBytes {
      t.replace(region: MTLRegionMake2D(0, 0, img.width, img.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: img.width * 4)
    }
    return t
  }

  /// LRU (решение 10 плана 5): пока байт больше бюджета или слотов (свободных и возвращающихся) меньше резерва —
  /// вытеснить готовую картинку с самым давним `used`, не трогая нужные на прошлом кадре. ponytail: линейный поиск —
  /// готовых картинок не больше слотов TextureTable (64).
  private func evict() {
    while bytes > budget || textures.availableSlots < ImageStore.slotReserve {
      var victim: ImageID?
      var oldest = UInt64.max
      for (id, s) in states {
        if case .ready(_, _, _, let used) = s, used &+ 1 < frame, used < oldest { victim = id; oldest = used }
      }
      guard let v = victim, case .ready(let slot, _, let b, _)? = states[v] else { return }
      textures.retire(slot, frame: frame)
      bytes -= b
      states[v] = nil
    }
  }
}

/// Результаты фонового декода → render thread.
final class DecodeInbox: Sendable {
  private let items = Mutex<[(ImageID, DecodeQueue.Outcome)]>([])

  func post(_ id: ImageID, _ o: DecodeQueue.Outcome) { items.withLock { $0.append((id, o)) } }

  /// Забрать всё; пустой inbox не аллоцирует.
  func take() -> [(ImageID, DecodeQueue.Outcome)] {
    items.withLock { l in
      if l.isEmpty { return [] }
      let r = l
      l.removeAll()
      return r
    }
  }
}

/// Очередь фонового декода (решение 10 плана 5): LIFO — свежий запрос (то, что сейчас въезжает на экран) первым; не
/// больше `workers` декодов одновременно; запрос, который render thread не подтверждал `staleFrames` кадров (строка
/// уехала за край prefetch'а), выбрасывается без декода.
final class DecodeQueue: Sendable {
  enum Outcome: Sendable { case decoded(DecodedImage?), dropped }
  static let workers = 2
  static let staleFrames: UInt64 = 30

  private struct Request {
    var id: ImageID
    var source: ImageSource
    var maxPixel: Int
  }
  private struct State {
    var stack: [Request] = []
    var running = 0
    var wanted: [ImageID: UInt64] = [:]
    var frame: UInt64 = 0
  }
  private let state = Mutex(State())
  private let deliver: @Sendable (ImageID, Outcome) -> Void

  init(deliver: @escaping @Sendable (ImageID, Outcome) -> Void) { self.deliver = deliver }

  /// Render thread: новый запрос; воркер заводится, если их меньше `workers`.
  func request(_ id: ImageID, source: ImageSource, maxPixel: Int, frame: UInt64) {
    let spawn = state.withLock { s -> Bool in
      s.stack.append(Request(id: id, source: source, maxPixel: maxPixel))
      s.wanted[id] = frame
      guard s.running < DecodeQueue.workers else { return false }
      s.running += 1
      return true
    }
    if spawn { Task.detached(priority: .userInitiated) { self.work() } }
  }

  /// Render thread: картинка всё ещё нужна (resolve по загружающейся).
  func touch(_ id: ImageID, frame: UInt64) {
    state.withLock { s in if s.wanted[id] != nil { s.wanted[id] = frame } }
  }

  /// Render thread: номер строящегося кадра — от него считается свежесть запросов.
  func advance(to frame: UInt64) { state.withLock { $0.frame = frame } }

  /// Store уходит: недекодированное выбросить; воркеры доделают текущий декод и выйдут.
  func cancelAll() {
    state.withLock { s in
      s.stack.removeAll()
      s.wanted.removeAll()
    }
  }

  private func work() {
    while true {
      let next = state.withLock { s -> (Request, Bool)? in
        guard let r = s.stack.popLast() else {
          s.running -= 1
          return nil
        }
        let wanted = s.wanted.removeValue(forKey: r.id) ?? 0
        return (r, s.frame &- wanted < DecodeQueue.staleFrames)
      }
      guard let next else { return }
      let (r, fresh) = next
      deliver(r.id, fresh ? .decoded(ImageDecoder.decode(r.source, maxPixel: r.maxPixel)) : .dropped)
    }
  }
}
```

`Sources/Blink/Render/SnapshotSource.swift` — в `nextFrame` после `r.scrollVersion = version`:

```swift
      context.images?.beginFrame()      // номер кадра, возврат слотов, вытеснение — только когда кадр строится
```

`Sources/Blink/View/Primitives.swift` — `import os` рядом с `import Foundation` (Logger) и `Image(named:bundle:)`:

```swift
  /// Ресурс бандла по имени с расширением ("logo.png"). Нет такого — лог и пустой источник: картинка не рисуется
  /// (раньше молча уходили в путь относительно текущей папки процесса).
  public nonisolated init(named name: String, bundle: Bundle = .main) {
    if let url = bundle.url(forResource: name, withExtension: nil) {
      source = .file(url)
    } else {
      Signposts.diagnostics.error("Image(named:): ресурса \(name, privacy: .public) нет в \(bundle.bundlePath, privacy: .public)")
      source = .data(Data())
    }
  }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `ImageEvictionTests` и обновлённый `ImageTests`; `imageQuadAppearsAfterDecodeAndFits`, `decodedImageReachesScreenWithoutNewGeneration`, `failedDecodeIsNotRetried` без изменений. Затем `TEST-IOS` — PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Render/TextureTable.swift Sources/Blink/Render/ImageStore.swift Sources/Blink/Render/SnapshotSource.swift Sources/Blink/View/Primitives.swift Tests/BlinkTests/ImageTests.swift Tests/BlinkTests/ImageEvictionTests.swift
git commit -m "feat: картинки — LRU под бюджетом, отложенное освобождение слотов, LIFO-очередь декода" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 9: Бенчмарк «список 100k при скролле» и replay со скроллом и тапом

**Files:**
- Create: `Tests/BlinkBenchmarks/ListBenchmark.swift`
- Create: `Tests/BlinkTests/ScrollReplayTests.swift`

**Interfaces:**
- Consumes (Tasks 1–8): `List`, `Scene.scrollOffsets/commit/handle`, `RenderTree.scroll/list/children`, `SnapshotSource.nextFrame/hitTest`, `GestureEvent`, `onTapGesture`, `FrameSnapshot.scrolls/hits`, `MallocCounter`, `MetalContext.make`, `Renderer`.
- Produces: печать `list 100k scroll: …` и `list 100k render: …` в `BENCH`; asserts: окно ограничено, кадр «только offset» — 0 malloc в Release, бюджеты — только на устройстве.

- [ ] **Step 1: Write the benchmark and the replay test**

`Tests/BlinkBenchmarks/ListBenchmark.swift`:

```swift
import XCTest
import Foundation
import Metal
@testable import Blink

/// Спек §12: список 100k элементов при скролле. Строка — Equatable: сдвиг окна не пересчитывает body оставшихся строк.
struct BenchRow: View, Equatable {
  let i: Int
  var body: some View {
    HStack(spacing: 8) {
      Text("Row \(i)")
      Spacer()
      Text("\(i % 997)")
    }
    .padding(Insets(top: 6, leading: 12, bottom: 6, trailing: 12))
  }
}

struct BenchList: View {
  var body: some View { List(0..<100_000, estimatedRowHeight: 32) { BenchRow(i: $0) } }
}

/// Свободная функция: XCTestCase не Sendable, в Task { @UIActor } его не захватить.
private func seconds(_ body: () -> Void) -> Double {
  let t0 = ContinuousClock.now
  body()
  let d = (ContinuousClock.now - t0).components
  return Double(d.seconds) + Double(d.attoseconds) / 1e18
}

final class ListBenchmark: XCTestCase {
  /// UIActor: кадр прокрутки = новое смещение → commit (перенос смещения, сдвиг окна, новые строки, layout, snapshot).
  /// 30 pt за кадр (3600 pt/с при 120 Гц — быстрый флинг): почти на каждом кадре в окно въезжает строка.
  func testList100kScrollUIActor() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      let cold = seconds { scene.setContent(BenchList()); scene.commit() }
      let scroll = scene.tree.children(of: scene.root)[0]
      let list = scene.tree.children(of: scroll)[0]
      let id = scene.tree.scroll(scroll).id
      var y = 0.0
      for _ in 0..<60 { y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit() }   // прогрев
      var frames: [Double] = []
      var allocs: [Int] = []
      for k in 0..<240 {
        y += 30
        scene.scrollOffsets.set(id, SIMD2(0, y))
        if k % 8 == 0 {
          let n = MallocCounter.mallocs { scene.commit() }
          allocs.append(n)
        } else {
          frames.append(seconds { scene.commit() })
        }
      }
      frames.sort()
      allocs.sort()
      let median = frames[frames.count / 2], worst = frames[frames.count - 1]
      let l = scene.tree.list(list)
      print("list 100k scroll: cold \(cold * 1000) ms, frame median \(median * 1000) ms, max \(worst * 1000) ms, allocs median \(allocs[allocs.count / 2]) per frame, window \(l.built) rows from \(l.first), nodes \(scene.tree.count)")
      XCTAssertEqual(l.heights.count, 100_000)
      XCTAssertGreaterThan(l.first, 200)                                   // уехали на 9000 pt
      XCTAssertLessThan(scene.tree.count, 1000, "окно List не ограничено")
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(median, 0.004, "list 100k: UIActor > 4 ms на кадр прокрутки")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  /// Render thread: кадр после commit'а (новый snapshot) и кадр «только offset» (UIActor не успел: тот же snapshot,
  /// новый сдвиг). Последний — 0 malloc в Release: сдвиги в переиспользуемом буфере, глифы строк за краем уже
  /// размещены prefetch'ем.
  func testList100kScrollRenderSide() throws {
    let ctx = try MetalContext.make()
    let renderer = try Renderer(context: ctx)
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(BenchList())
      scene.commit()
      let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
      var frame = FrameBatches()
      let fc = FrameContext(targetTime: 0, scale: 3, glyphs: renderer.glyphs, images: renderer.images)
      var y = 0.0
      for _ in 0..<60 {                                                      // прогрев: глифы в атласе, capacity буферов
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit()
        _ = scene.source.nextFrame(into: &frame, context: fc)
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
        _ = scene.source.nextFrame(into: &frame, context: fc)
      }
      var afterCommit: [Double] = [], offsetOnly: [Double] = []
      for _ in 0..<120 {
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit()
        afterCommit.append(seconds { _ = scene.source.nextFrame(into: &frame, context: fc) })
        y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
        offsetOnly.append(seconds { _ = scene.source.nextFrame(into: &frame, context: fc) })
      }
      y += 30; scene.scrollOffsets.set(id, SIMD2(0, y))
      let allocs = MallocCounter.mallocs { _ = scene.source.nextFrame(into: &frame, context: fc) }
      afterCommit.sort(); offsetOnly.sort()
      let commitMedian = afterCommit[afterCommit.count / 2], offsetMedian = offsetOnly[offsetOnly.count / 2]
      print("list 100k render: nextFrame after commit median \(commitMedian * 1000) ms, offset-only median \(offsetMedian * 1000) ms, allocs \(allocs) per offset-only frame, quads \(frame.quads.count)")
      XCTAssertGreaterThan(frame.quads.count, 100)                          // строки на экране есть
      #if !DEBUG
      XCTAssertEqual(allocs, 0, "кадр «только offset» аллоцирует на render thread")
      #endif
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(commitMedian, 0.003, "list 100k: render thread > 3 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }
}
```

`Tests/BlinkTests/ScrollReplayTests.swift`:

```swift
import Testing
@testable import Blink

/// Спек §12: replay со скроллом — скрипт (смещение, тап) → кадры → snapshot'ы; два прогона с нуля дают одно и то же.
private struct PickList: View {
  @State fileprivate var picked = -1
  var body: some View {
    List(0..<500, estimatedRowHeight: 24) { i in
      HStack {
        Text("item \(i)")
        Spacer()
        Text(i == picked ? "✓" : "")
      }
      .frame(height: i % 3 == 0 ? 30 : 20)
      .onTapGesture { picked = i }
    }
  }
}

private struct ScrollReplay: Equatable {
  var ops: [[FrameSnapshot.Op]] = []
  var scrolls: [[FrameSnapshot.ScrollInfo]] = []
  var hits: [[UInt32]] = []
  var picked: [Int] = []
}

@UIActor private func replay() -> ScrollReplay {
  let scene = Scene(viewport: SIMD2(120, 200))
  scene.setContent(PickList())
  scene.commit()
  let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
  let script: [(y: Double, tap: SIMD2<Float>?)] = [(0, nil), (300, SIMD2(10, 50)), (1200, nil), (900, SIMD2(10, 10)), (900, nil)]
  var out = ScrollReplay()
  var snap = FrameSnapshot()
  for step in script {
    scene.scrollOffsets.set(id, SIMD2(0, step.y))
    scene.commit()
    if let p = step.tap, let target = scene.source.hitTest(p, mask: .tap) {
      scene.handle(GestureEvent(kind: .tap, target: target, location: p))
      scene.commit()
    }
    SnapshotBuilder.build(scene.tree, root: scene.root, viewport: scene.viewport, into: &snap)
    out.ops.append(Array(snap.ops))
    out.scrolls.append(Array(snap.scrolls))
    out.hits.append(snap.hits.map(\.id))
    out.picked.append((scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<PickList>).view.picked)
  }
  return out
}

@Test @UIActor func scrollReplayIsDeterministic() {
  let a = replay(), b = replay()
  #expect(a == b)
  #expect(a.scrolls[1][0].offset == SIMD2(0, 300) && a.scrolls[2][0].anchor.y > 0)
  #expect(a.picked[0] == -1 && a.picked[1] >= 0 && a.picked[3] != a.picked[1])   // тапы попали в строки
  #expect(a.ops[4] == a.ops[3] && a.hits[4] == a.hits[3])                         // то же смещение — тот же кадр
}
```

- [ ] **Step 2: Run the replay test and the benchmarks**

Run: `TEST`
Expected: PASS, включая `scrollReplayIsDeterministic`.

Run: `BENCH`
Expected: PASS; в выводе строки `list 100k scroll: …` и `list 100k render: …` (`allocs 0 per offset-only frame`); прежние бенчмарки печатают свои числа и зелёные. Если кадр «только offset» аллоцирует — найти источник (capacity буферов, неразмещённый текст), а не ослаблять assert.

- [ ] **Step 3: Commit**

```bash
git add Tests/BlinkBenchmarks/ListBenchmark.swift Tests/BlinkTests/ScrollReplayTests.swift
git commit -m "test: бенчмарк списка 100k при скролле и replay со скроллом и тапом" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 10: Демо — пятая сцена «list 100k», `attach(scene:)`, переключение тапом двумя пальцами

**Files:**
- Create: `Demo/Sources/ListDemo.swift`
- Modify: `Demo/Sources/AppDelegate.swift`

**Interfaces:**
- Consumes (Tasks 4–8): `List`, `onTapGesture`, `Image(url:)`, `Text`, `.font`, `.lineLimit`, `.flexGrow`, `.padding`, `.frame`, `Scene`, `BlinkHostView.attach(scene:)` / `attach(_:)`, `Scene.stats`.
- Produces: сцена `list 100k` в демо (ручная проверка на устройстве).

- [ ] **Step 1: Write the demo scene**

`Demo/Sources/ListDemo.swift`:

```swift
import Foundation
import CoreGraphics
import ImageIO
import Blink

/// Строка списка: аватар (одна из 48 картинок), заголовок, описание в одну или две строки, галочка. Equatable по
/// (index, checked, avatar): сдвиг окна не пересчитывает body оставшихся строк, тап — только тронутой.
struct ListRowView: View, Equatable {
  let index: Int
  let checked: Bool
  let avatar: URL
  var body: some View {
    HStack(spacing: 10) {
      Image(url: avatar).frame(width: 40, height: 40)
      VStack(alignment: .leading, spacing: 2) {
        Text("Row \(index)").font(Font(size: 16, weight: 600))
        Text(ListRowView.detail(index)).lineLimit(2).font(Font(size: 13))
      }
      .flexGrow(1)
      Text(checked ? "✓" : " ").font(Font(size: 18, weight: 700))
    }
    .padding(Insets(top: 8, leading: 12, bottom: 8, trailing: 12))
  }

  /// Каждая третья строка — короткая, остальные переносятся на вторую строку: высоты расходятся с оценкой.
  static func detail(_ i: Int) -> String {
    i % 3 == 0 ? "Короткое описание"
      : "Описание подлиннее: строка \(i) переносится на вторую строку, и высота строки расходится с оценкой"
  }
}

/// Шапка под оверлеем и список на остаток экрана; отмеченные строки — состояние экрана, а не строки: строка, ушедшая
/// из окна List, теряет свой @State, а галочка должна пережить прокрутку.
struct ListScreen: View {
  let avatars: [URL]
  @State private var checked: Set<Int> = []
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: RGBA(r: 0.12, g: 0.12, b: 0.16)).frame(height: 170)
      List(0..<100_000, estimatedRowHeight: 64) { i in
        ListRowView(index: i, checked: checked.contains(i), avatar: avatars[i % avatars.count])
          .onTapGesture { if checked.contains(i) { checked.remove(i) } else { checked.insert(i) } }
      }
    }
    .foregroundColor(RGBA(r: 0.92, g: 0.92, b: 0.95))
  }
}

/// Сцена статична: commit'ы приходят от скролла (scrollDidChange) и тапов (dispatch → @State). Тика нет.
@UIActor final class ListDemo {
  nonisolated let scene: Scene
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1), root: .zstack)
  }

  func start() {
    guard !started else { return }
    started = true
    scene.setContent(ListScreen(avatars: ListDemo.makeAvatars()))
  }

  /// Сцена держит состояние между показами: при возврате список на том же месте (смещение — в ScrollOffsets).
  func stop() {}

  /// 48 PNG 96×96 с разными оттенками во временной папке: file-URL — тот же путь декода, что у настоящих картинок,
  /// и больше разных картинок, чем помещается на экран, — есть что вытеснять.
  nonisolated static func makeAvatars() -> [URL] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("blink-avatars", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (0..<48).map { k in
      let url = dir.appendingPathComponent("\(k).png")
      if FileManager.default.fileExists(atPath: url.path) { return url }
      let ctx = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 96 * 4,
                          space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
      let h = CGFloat(k) / 48
      ctx.setFillColor(CGColor(red: 0.5 + 0.5 * sin(h * 6.28), green: 0.5 + 0.5 * sin(h * 6.28 + 2.1),
                               blue: 0.5 + 0.5 * sin(h * 6.28 + 4.2), alpha: 1))
      ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: 96, height: 96))
      let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
      CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
      CGImageDestinationFinalize(dest)
      return url
    }
  }
}
```

- [ ] **Step 2: Wire the fifth scene**

`Demo/Sources/AppDelegate.swift`:

- Doc-комментарий `DemoViewController`: «Пять сцен по тапу двумя пальцами (одиночный тап принадлежит сцене): дерево 2k нод (императивно), та же сетка через View (4081 нод), 2k текстовых лейблов, список 100k строк, 20k rect в DisplayList».
- `private enum Mode: CaseIterable { case tree, declarative, text, list, stress }`.
- Свойство `private let list = ListDemo(viewport: SIMD2(393, 852))`.
- `isolated deinit`: `let tree = tree, decl = decl, text = text, list = list` и `Task { @UIActor in tree.stop(); decl.stop(); text.stop(); list.stop() }`.
- `viewDidLoad`: распознаватель переключения —

```swift
    let tap = UITapGestureRecognizer(target: self, action: #selector(toggleScene))
    tap.numberOfTouchesRequired = 2
    view.addGestureRecognizer(tap)
```

- `viewDidLayoutSubviews`: `let tree = tree, decl = decl, text = text, list = list` и `Task { @UIActor in tree.scene.viewport = vp; decl.scene.viewport = vp; text.scene.viewport = vp; list.scene.viewport = vp }`.
- `attachScene()` целиком:

```swift
  /// Новый FrameLoop на каждое переключение: FrameLoop не умеет start() после stop(). Список подключается с вводом
  /// (скрытые UIScrollView, тапы), остальные сцены — только рендер.
  private func attachScene() {
    loop?.stop()
    let tree = tree, decl = decl, text = text, list = list, mode = mode
    Task { @UIActor in
      if mode == .tree { tree.start() } else { tree.stop() }
      if mode == .declarative { decl.start() } else { decl.stop() }
      if mode == .text { text.start() } else { text.stop() }
      if mode == .list { list.start() }
    }
    let host = view as! BlinkHostView
    switch mode {
    case .tree: loop = try! host.attach(tree.scene.source)
    case .declarative: loop = try! host.attach(decl.scene.source)
    case .text: loop = try! host.attach(text.scene.source)
    case .list: loop = try! host.attach(scene: list.scene)
    case .stress: loop = try! host.attach(stress)
    }
  }
```

- `refreshOverlay()` — ветка:

```swift
    case .list:
      let u = list.scene.stats
      label.text = String(format: " list 100k  fps %.0f\(cfg)\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          r.fps, ms(u.average(.build)), ms(u.p99(.build)), ms(u.average(.layout)), ms(u.p99(.layout)),
                          ms(u.average(.snapshot)), ms(u.p99(.snapshot)), ms(r.average(.encode)), ms(r.p99(.encode)))
```

(`list.start()` идёт Task'ом на UIActor, а `attach(scene:)` синхронизирует зеркало скроллов сразу: на самом первом показе скроллов ещё нет, их принесёт наблюдатель после первого commit'а.)

- [ ] **Step 3: Build the demo**

Run: `DEMO`
Expected: `** BUILD SUCCEEDED **` (с `-quiet` — без ошибок). Затем `TEST` и `TEST-IOS` — PASS (демо не трогает пакет, прогон — контроль, что ничего не сломано).

- [ ] **Step 4: Commit**

```bash
git add Demo/Sources/ListDemo.swift Demo/Sources/AppDelegate.swift
git commit -m "feat: демо — сцена list 100k с тапами и скрытым UIScrollView, переключение тапом двумя пальцами" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

## Приёмка

1. `TEST`, `TEST-IOS`, `BENCH` зелёные; в `BENCH` — `list 100k scroll: …` (медиана кадра прокрутки на Mac заметно меньше 4 мс, окно ограничено) и `list 100k render: … allocs 0 per offset-only frame`; прежние бенчмарки не хуже прошлой приёмки (text 2k warm render 0 allocs, quiet commit 0 allocs).
2. `DEMO` собирается.
3. На устройстве (шаг пользователя): iPhone 16 Pro, Release, сцена `list 100k` — быстрый флинг держит 120 fps, UIActor (build + layout + snapshot) ≤ 4 мс, render (encode) ≤ 3 мс; тап по строке ставит галочку, прокрутка её не теряет; скролл не дёргается, когда UIActor занят; картинки подгружаются и не кончаются через 60 строк. Там же — отложенная проверка `text 2k` (первая аппаратная проверка textured quads).
