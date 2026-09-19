# Declarative Layer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `View`/`@ViewBuilder`, `ElementStore` на массивах, реконсиляция по позиции и типу (по id в `ForEach`), `@State`/`Binding`, `Environment` v1, коалесцирование мутаций в один `commit()` на `UIActor`, бенчмарк build-стадии и replay-тест; демо — та же сетка 40×50, но описанная декларативно.

**Architecture:** `View` — `@UIActor`-протокол (как `MainActor` `View` в SwiftUI под Swift 6): `body`, result builder и обёртки свойств изолированы на акторе, task-local контекст не нужен. Реконсиляция — статический диспатч через требование `View._reconcile(_:_:)`: примитивы и структурные view (TupleView, условия, ForEach, модификаторы) переопределяют его, composite-view получают реализацию по умолчанию (body → дети). `Reconciler` — value-тип (`ElementStore` + `RenderTree` + курсор), Scene вносит его через `swap` без копий. Элементы — SoA-массивы с `Int32`-индексами и связным списком детей; `ElementBox` (класс) есть только у composite-элементов (значение view + StateBox'ы) и у `ForEach` (ids). Render-ноды ставятся под родительскую ноду курсором `insertChild(after:)`: неизменённая нода стоит на месте за O(1). `@State` привязывается к персистентному `StateBox` через `Mirror` при каждом rebuild composite-элемента (один раз на элемент, если у типа нет динамических свойств). Мутация состояния → `Scene.invalidate(element:)` → `needsBuild` вверх по элементам → один отложенный `commit()` на следующем ходу актора.

**Tech Stack:** Swift 6 (strict concurrency, parameter packs в `@ViewBuilder`, `Mirror`), SwiftPM (`-cross-module-optimization` в Release для специализации генериков под типы приложения), Swift Testing, XCTest-бенчмарки с `MallocCounter`, xcodegen для демо.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (разделы 2, 3, 8, 12, 13.2). Подпроекты 1–2 в `main` (eba71d8): `RenderTree`, `Layout`, `FrameSnapshot`, `SnapshotSource`, `UIActor`, `Scene`, `TreeBenchmark`, `MallocCounter`.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac; никакого AppKit/UIKit в `Sources/Blink/View`.
- Swift 6, strict concurrency. `View`, `ViewBuilder`, `State`, `Binding`, `Environment`, `Reconciler`, `ElementBox` — изолированы на `UIActor`. Никаких `nonisolated(unsafe)`, `@unchecked Sendable` на новых типах.
- Чистота (спек §2): реконсиляция — `(inout Reconciler, View)`: без времени, Mutex, глобалов. Единственная «грязь» — `StateBox.set` вызывает `Scene.invalidate(element:)` (это край: мутация от пользователя).
- Никаких `any View` (спек §8): диспатч через `static func _reconcile`, специализация генериков. Экзистенциалы допустимы только в `Mirror`-привязке `@State` (`any _DynamicProperty`) и в `StateBox.value: Any` — не на кадровом пути.
- Данные: `ElementStore` — SoA `ContiguousArray`, `Int32`, `ElementStore.none == -1`, дети через `firstChild/lastChild/nextSibling`, free list без compaction; классы только `ElementBox` (composite/ForEach) и `StateBox`.
- Аллокации: «тихий» `commit()` (нет dirty-элементов) — 0 malloc (Task 9 assert). Полный rebuild аллоцирует (Mirror, замыкания ForEach, боксы новых элементов) — бенчмарк печатает счётчик и время; бюджет на устройстве: build 2k ячеек (4081 нод) ≤ 2.0 мс, суммарно с layout + snapshot ≤ 4 мс (спек §1).
- Бюджет частичного rebuild: изменение одного `@State` в листе сетки не трогает соседей: пересобирается только элемент с `needsBuild` (тест считает вызовы `body`).
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|passed|failed|error"`. `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. `MallocCounter` только из XCTest.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём.

## Решения по спеку (зафиксировано до исполнения)

1. `View` — `@UIActor protocol`. Спек §8 говорит о task-local контексте для `@State`; изоляция на акторе даёт то же (body всегда на UIActor) без task-local и без прокидывания store в обёртки. Спайк: `@UIActor protocol View` + `@UIActor @resultBuilder enum ViewBuilder` с `buildBlock<each C: View>` компилируется в Swift 6, single-view `buildBlock<V>` предпочитается pack-версии.
2. Диспатч реконсиляции — `static func _reconcile(_:_:)` в протоколе `View` с default-реализацией для composite; `_isEqual` с constrained default `where Self: Equatable` (спайк: выбирается `==`). Пользователь эти методы не пишет.
3. `@State`: значение живёт в `StateBox` (класс, `value: Any`) у элемента; обёртка держит `Ref` (класс) и привязывается к боксу через `Mirror` перед каждым вызовом `body`. ponytail: `Any`-бокс и `Mirror`; элемент без динамических свойств помечается после первого прохода и `Mirror` больше не зовётся; типизированные боксы и кэш офсетов полей — когда бенч покажет.
4. Пропуск поддерева: composite не `needsBuild` и `_isEqual(old, new)` → body не вызывается; если `hasDirtyChild` — спускаемся только в dirty-элементы через их боксы (`rebuildDirty`), не пересчитывая тела предков. Non-Equatable composite при rebuild родителя пересчитывается всегда (как SwiftUI без POD-сравнения). ponytail: сравнение памяти для POD-view — v2.
5. Порядок render-нод: курсор `(parentNode, prevNode)`; `place(n)` переносит ноду только если она не стоит сразу после `prevNode` (`insertChild(after:)`/`detachChild` — Task 1). Последняя нода пропущенного поддерева считается обходом (`lastNode(of:)`, O(поддерево)); ponytail: кэшировать в `Element`.
6. `ForEach` по `ID: Hashable` (`Identifiable`, `id:` key path, `Range<Int>`); при той же последовательности id — по позиции без словаря; иначе словарь `[ID: Int32]` внутри `ForEachBox<ID>` (без `AnyHashable`), `removeAll(keepingCapacity:)`.
7. Модификаторы v1 создают ноды: `.padding` → `.padding`, `.frame`/`.flexGrow` → `.frame`, `.opacity`/`.clipped` → `.zstack` с paint. Сетка 40×50 декларативно = 4081 нод против 2081 у императивной. ponytail: слияние `LayoutProps` модификатора в ноду ребёнка-примитива — когда layout-бюджет упрётся.
8. `Environment` v1 — `EnvironmentValues { font, foregroundColor, layoutDirection }`, таблица `ElementStore.environments`, `.environment(\.key, value)` и `@Environment(\.key)`. `layoutDirection` только переносится; зеркалирование layout — подпроект 5/7 (первые потребители: List, accessibility). Слоты удалённых модификаторов не переиспользуются (ponytail).
9. Коалесцирование: `Scene.invalidate(element:)` ставит `needsBuild` и планирует один `Task { @UIActor in commit() }` через флаг `scheduled`. Запись `@State` во время `body` попадает в `pending` и применяется после прохода (ещё один commit). Vsync-планировщик — подпроект 6.
10. `Scene.setContent(_:)` — корневая view; корневой элемент под `Scene.root`. Императивный API `scene.tree` остаётся (демо/тесты подпроекта 2); реконсиляция забирает `tree`/`elements` через `swap` и возвращает — без COW.
11. `-cross-module-optimization` в Release для таргета `Blink` (`unsafeFlags`, зависимость по пути): генерики реконсилятора специализируются под view приложения. Бенч `DeclarativeBenchmark` объявляет view в тест-модуле — это и есть кросс-модульный случай.
12. Переименование `RenderTree.layout` → `layoutProps` и `insertChild/detachChild` — Task 1 (отложено финальным ревью подпроекта 2).

## Отложено (не в этом плане)

Сравнение памяти POD-view; кэш `lastNode`; типизированные StateBox; `ObservableObject`/`@Observable`; `@Binding` как обёртка (есть `Binding` тип и `$state`); `.background/.overlay`; `GeometryReader`; preference keys; `onAppear`; `id()`; `Group`; вложенные `ForEach` с секциями; vsync-планировщик кадров (подпроект 6); зеркалирование RTL (5/7); текстовые примитивы (4); `List`/скролл/hit-test (5); replay по записанным входам жестов (5) — здесь replay по скриптовым мутациям.

## File Structure

```
Sources/Blink/
  Tree/RenderTree.swift           (modify) layout → layoutProps, insertChild(_:into:after:), detachChild(_:)
  Tree/Layout.swift               (modify) layoutProps
  Tree/Scene.swift                (modify) elements, rootElement, setContent, invalidate, build-стадия
  View/ElementStore.swift         Element, ElementFlags, ElementStore, ElementBox
  View/View.swift                 View, PrimitiveView, Never, EmptyView, ViewBuilder, TupleView, _ConditionalContent, Optional
  View/Reconciler.swift           Reconciler: match/place/children/composite/rebuildDirty/lastNode
  View/Primitives.swift           Rectangle, Spacer, HStack, VStack, ZStack, Alignment
  View/Modifiers.swift            padding, frame, flexGrow, opacity, clipped
  View/State.swift                StateBox, _DynamicProperty, PropertyBinder, State, Binding
  View/ForEach.swift              ForEach, ForEachBox
  View/Environment.swift          EnvironmentValues, Font, LayoutDirection, environment(_:_:), Environment
Tests/BlinkTests/
  RenderTreeTests.swift           (modify) insert/detach
  ElementStoreTests.swift
  ReconcilerTests.swift
  PrimitiveTests.swift
  StateTests.swift
  ForEachTests.swift
  EnvironmentTests.swift
  SceneDeclarativeTests.swift
  ReplayTests.swift
Tests/BlinkBenchmarks/
  DeclarativeBenchmark.swift      full rebuild 2k, partial rebuild, quiet commit 0 malloc (view в тест-модуле)
Demo/Sources/
  DeclarativeDemo.swift           Grid: View + драйвер
  AppDelegate.swift               (modify) три сцены по двойному тапу, строка build в оверлее
Package.swift                     (modify) -cross-module-optimization (Release)
```

---

### Task 1: `layoutProps`, `insertChild(_:into:after:)`, `detachChild(_:)`

**Files:**
- Modify: `Sources/Blink/Tree/RenderTree.swift`, `Sources/Blink/Tree/Layout.swift`
- Modify: `Tests/BlinkTests/RenderTreeTests.swift`, `Tests/BlinkBenchmarks/TreeBenchmark.swift`, `Demo/Sources/TreeDemo.swift` (только `.layout[` → `.layoutProps[`)

**Interfaces:**
- Consumes: `RenderTree.appendChild/removeSubtree/markNeedsLayout` (подпроект 2).
- Produces: `RenderTree.layoutProps` (бывший `layout`), `insertChild(_ child: Int32, into parent: Int32, after prev: Int32)` (prev == none → в начало), `detachChild(_ i: Int32)` (отцепить поддерево, слоты не освобождать; родитель → needsLayout). `appendChild` и `removeSubtree` выражены через них.

- [ ] **Step 1: Переименовать массив**

```bash
cd /Users/ivan/projects/blink
sed -i '' 's/\.layout\[/.layoutProps[/g' Tests/BlinkTests/RenderTreeTests.swift Tests/BlinkBenchmarks/TreeBenchmark.swift Demo/Sources/TreeDemo.swift
sed -i '' 's/public internal(set) var layout: ContiguousArray<LayoutProps>/public internal(set) var layoutProps: ContiguousArray<LayoutProps>/; s/layout\[i\] = l/layoutProps[i] = l/; s/layout\.append(l)/layoutProps.append(l)/; s/guard layout\[Int(i)\] != p/guard layoutProps[Int(i)] != p/; s/^    layout\[Int(i)\] = p/    layoutProps[Int(i)] = p/' Sources/Blink/Tree/RenderTree.swift
sed -i '' 's/let props = layout\[n\]/let props = layoutProps[n]/' Sources/Blink/Tree/Layout.swift
grep -rn "\.layout\[\|var layout:" Sources Tests Demo/Sources   # пусто
```

- [ ] **Step 2: Тесты insert/detach**

Добавить в `Tests/BlinkTests/RenderTreeTests.swift`:

```swift
@Test func insertChildAtFrontMiddleEnd() {
  var t = RenderTree()
  let root = t.makeNode(.hstack)
  let a = t.makeNode(.rect), b = t.makeNode(.rect), c = t.makeNode(.rect), d = t.makeNode(.rect)
  t.insertChild(b, into: root, after: RenderTree.none)      // [b]
  t.insertChild(a, into: root, after: RenderTree.none)      // [a b]
  t.insertChild(d, into: root, after: b)                    // [a b d]  (после последнего → lastChild)
  t.insertChild(c, into: root, after: b)                    // [a b c d]
  #expect(t.children(of: root) == [a, b, c, d])
  #expect(t.nodes[Int(root)].firstChild == a && t.nodes[Int(root)].lastChild == d)
  #expect(t.nodes[Int(c)].parent == root && t.isDirty(c))
}

@Test func detachKeepsSubtreeAndReattaches() {
  var t = RenderTree()
  let root = t.makeNode(.hstack), other = t.makeNode(.vstack)
  t.appendChild(other, to: root)
  let a = t.makeNode(.rect), b = t.makeNode(.frame), inner = t.makeNode(.rect), c = t.makeNode(.rect)
  t.appendChild(a, to: root); t.appendChild(b, to: root); t.appendChild(inner, to: b); t.appendChild(c, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.detachChild(b)
  #expect(t.children(of: root) == [other, a, c])
  #expect(t.nodes[Int(b)].parent == RenderTree.none && t.nodes[Int(b)].nextSibling == RenderTree.none)
  #expect(t.children(of: b) == [inner] && t.freeList.isEmpty)   // поддерево цело, ничего не освобождено
  #expect(t.isDirty(root))
  t.insertChild(b, into: other, after: RenderTree.none)
  #expect(t.children(of: other) == [b] && t.nodes[Int(b)].parent == other)
  t.detachChild(a); t.insertChild(a, into: root, after: c)      // перенос в конец
  #expect(t.children(of: root) == [other, c, a] && t.nodes[Int(root)].lastChild == a)
}
```

- [ ] **Step 3: Прогнать — падает** (`TEST`: `insertChild`/`detachChild` не найдены).

- [ ] **Step 4: Реализация**

В `Sources/Blink/Tree/RenderTree.swift` заменить `appendChild` и `removeSubtree` на:

```swift
  /// Добавляет в конец списка детей. Ребёнок грязный с рождения; предки получают hasDirtyDescendant.
  public mutating func appendChild(_ child: Int32, to parent: Int32) {
    insertChild(child, into: parent, after: nodes[Int(parent)].lastChild)
  }

  /// Вставляет child под parent сразу после prev (prev == none → в начало). Ребёнок не должен быть в дереве.
  public mutating func insertChild(_ child: Int32, into parent: Int32, after prev: Int32) {
    let c = Int(child), p = Int(parent)
    precondition(nodes[c].parent == RenderTree.none, "нода \(child) уже в дереве")
    precondition(child != parent, "нода \(child) не может быть своим ребёнком")
    nodes[c].parent = parent
    if prev == RenderTree.none {
      nodes[c].nextSibling = nodes[p].firstChild
      nodes[p].firstChild = child
    } else {
      nodes[c].nextSibling = nodes[Int(prev)].nextSibling
      nodes[Int(prev)].nextSibling = child
    }
    if nodes[c].nextSibling == RenderTree.none { nodes[p].lastChild = child }
    markNeedsLayout(child)
  }

  /// Отцепляет поддерево от родителя, не освобождая слоты (перенос в другое место). Родитель перекладывается.
  /// ponytail: без prevSibling — O(соседей); добавить prevSibling, если реконсиляция широких списков упрётся.
  public mutating func detachChild(_ i: Int32) {
    let n = Int(i)
    let parent = nodes[n].parent
    precondition(parent != RenderTree.none, "нода \(i) не в дереве")
    let p = Int(parent)
    var prev = RenderTree.none, s = nodes[p].firstChild
    while s != i { prev = s; s = nodes[Int(s)].nextSibling }
    let next = nodes[n].nextSibling
    if prev == RenderTree.none { nodes[p].firstChild = next } else { nodes[Int(prev)].nextSibling = next }
    if nodes[p].lastChild == i { nodes[p].lastChild = prev }
    nodes[n].parent = RenderTree.none
    nodes[n].nextSibling = RenderTree.none
    markNeedsLayout(parent)
  }

  /// Отцепляет поддерево и возвращает его слоты во freeList (дети раньше родителя). Родитель перекладывается.
  public mutating func removeSubtree(_ i: Int32) {
    if nodes[Int(i)].parent != RenderTree.none { detachChild(i) }
    free(i)
  }
```

- [ ] **Step 5: `TEST` зелёный, `TEST-IOS` зелёный** (демо-таргет трогает `TreeDemo.swift`: `xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet` после `cd Demo && xcodegen generate`).

- [ ] **Step 6: Commit** — `refactor: layoutProps rename, insertChild and detachChild on RenderTree`

---

### Task 2: ElementStore

**Files:**
- Create: `Sources/Blink/View/ElementStore.swift`
- Create: `Tests/BlinkTests/ElementStoreTests.swift`

**Interfaces:**
- Consumes: `RenderTree.none`, `UIActor`.
- Produces: `ElementFlags { needsBuild, hasDirtyChild, dirty }`, `Element { typeID: ObjectIdentifier, node, parent, firstChild, lastChild, nextSibling, flags, env }`, `ElementBox` (класс, `rebuild(_:element:)`), `ElementStore { none, elements, boxes, environments, freeList, count, make(typeID:node:box:env:) -> Int32, insertChild(_:into:after:), detach(_:), remove(_:), markNeedsBuild(_:), isDirty(_:), children(of:), pushEnvironment(_:) -> Int32 }`. `environments[0]` — значения по умолчанию (`EnvironmentValues` появится в Task 7; до него — `environments: ContiguousArray<EnvironmentValues>` нельзя объявить, поэтому в этой задаче поле объявляется как `ContiguousArray<Int>`-заглушка? Нет: Task 2 сразу вводит пустую структуру `EnvironmentValues` в `ElementStore.swift`, Task 7 переносит её в `Environment.swift` и наполняет.)

- [ ] **Step 1: Тесты**

`Tests/BlinkTests/ElementStoreTests.swift`:

```swift
import Testing
@testable import Blink

private struct A {}; private struct B {}

@Test @UIActor func elementLinksInsertDetachRemove() {
  var s = ElementStore()
  let idA = ObjectIdentifier(A.self), idB = ObjectIdentifier(B.self)
  let root = s.make(typeID: idA, node: 7, box: nil, env: 0)
  let x = s.make(typeID: idB, node: RenderTree.none, box: nil, env: 0)
  let y = s.make(typeID: idB, node: 3, box: nil, env: 0)
  let z = s.make(typeID: idA, node: RenderTree.none, box: nil, env: 0)
  s.insertChild(y, into: root, after: ElementStore.none)
  s.insertChild(x, into: root, after: ElementStore.none)
  s.insertChild(z, into: root, after: y)
  #expect(s.children(of: root) == [x, y, z])
  #expect(s.elements[Int(root)].firstChild == x && s.elements[Int(root)].lastChild == z)
  #expect(s.elements[Int(y)].parent == root && s.elements[Int(y)].typeID == idB && s.elements[Int(y)].node == 3)
  #expect(s.count == 4)

  s.detach(y)
  #expect(s.children(of: root) == [x, z] && s.elements[Int(y)].parent == ElementStore.none && s.count == 4)
  s.insertChild(y, into: z, after: ElementStore.none)
  #expect(s.children(of: z) == [y])

  s.remove(z)                                   // z и его ребёнок y во freeList, дети раньше родителя
  #expect(s.children(of: root) == [x] && s.freeList == [y, z] && s.count == 2)
  let reused = s.make(typeID: idA, node: RenderTree.none, box: nil, env: 0)
  #expect(reused == z && s.elements[Int(reused)].flags == .needsBuild && s.elements[Int(reused)].firstChild == ElementStore.none)
}

@Test @UIActor func markNeedsBuildPropagatesAndStopsEarly() {
  var s = ElementStore()
  let id = ObjectIdentifier(A.self)
  let root = s.make(typeID: id, node: RenderTree.none, box: nil, env: 0)
  let mid = s.make(typeID: id, node: RenderTree.none, box: nil, env: 0)
  let leaf = s.make(typeID: id, node: RenderTree.none, box: nil, env: 0)
  s.insertChild(mid, into: root, after: ElementStore.none); s.insertChild(leaf, into: mid, after: ElementStore.none)
  for e in [root, mid, leaf] { s.elements[Int(e)].flags = [] }
  s.markNeedsBuild(leaf)
  #expect(s.elements[Int(leaf)].flags == .needsBuild)
  #expect(s.elements[Int(mid)].flags == .hasDirtyChild && s.elements[Int(root)].flags == .hasDirtyChild)
  #expect(s.isDirty(root) && s.isDirty(mid))
  s.elements[Int(root)].flags = []                 // предок «случайно» чист — ранний выход на mid не должен туда дойти
  s.markNeedsBuild(leaf)
  #expect(s.elements[Int(root)].flags == [])       // ранний выход на mid (уже помечен): это и есть инвариант «помечен ⇒ все предки помечены»
}

@Test @UIActor func environmentsStartWithDefaultSlot() {
  var s = ElementStore()
  #expect(s.environments.count == 1)
  let slot = s.pushEnvironment(EnvironmentValues())
  #expect(slot == 1 && s.environments.count == 2)
}
```

- [ ] **Step 2: Прогнать — падает** (`ElementStore` не найден).

- [ ] **Step 3: Реализация**

`Sources/Blink/View/ElementStore.swift`:

```swift
/// Окружение (спек §8, Environment v1). Task 7 наполняет; здесь — чтобы у ElementStore был слот 0.
public struct EnvironmentValues: Equatable, Sendable {
  public init() {}
}

/// Dirty-состояние элемента: тот же инвариант, что у NodeFlags — помечен ⇒ помечены все предки,
/// снимает флаги только Reconciler.
@frozen public struct ElementFlags: OptionSet, Sendable {
  public var rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let needsBuild    = ElementFlags(rawValue: 1)   // body этого элемента пересчитать
  public static let hasDirtyChild = ElementFlags(rawValue: 2)   // в поддереве есть needsBuild
  public static let dirty: ElementFlags = [.needsBuild, .hasDirtyChild]
}

/// Узел Element-дерева (спек §8): тип view (сопоставление по позиции), своя render-нода (или none у
/// структурных/composite), связный список детей, dirty-флаги, окружение. 40 байт.
@frozen public struct Element: Sendable {
  public var typeID: ObjectIdentifier
  public var node: Int32
  public var parent: Int32 = ElementStore.none
  public var firstChild: Int32 = ElementStore.none
  public var lastChild: Int32 = ElementStore.none
  public var nextSibling: Int32 = ElementStore.none
  public var flags: ElementFlags = .needsBuild
  public var env: Int32
  public init(typeID: ObjectIdentifier, node: Int32, env: Int32) { self.typeID = typeID; self.node = node; self.env = env }
}

/// Класс на элемент есть только там, где нужно хранить значение view (composite: body и @State) или ids (ForEach).
/// Структурные view и примитивы боксов не имеют.
@UIActor open class ElementBox {
  public nonisolated init() {}
  /// Пересобрать элемент по его сохранённому значению (после мутации @State). Реализует ViewBox (Reconciler.swift).
  func rebuild(_ r: inout Reconciler, element: Int32) { preconditionFailure("у элемента нет пересобираемого body") }
}

/// SoA-хранилище элементов. Живёт на UIActor (внутри Scene); не Sendable — держит боксы.
@UIActor public struct ElementStore {
  public static let none: Int32 = -1

  public internal(set) var elements: ContiguousArray<Element> = []
  public internal(set) var boxes: ContiguousArray<ElementBox?> = []
  public internal(set) var environments: ContiguousArray<EnvironmentValues> = [EnvironmentValues()]   // 0 = по умолчанию
  public internal(set) var freeList: ContiguousArray<Int32> = []

  public nonisolated init() {}

  public var count: Int { elements.count - freeList.count }

  public mutating func make(typeID: ObjectIdentifier, node: Int32, box: ElementBox?, env: Int32) -> Int32 {
    let e = Element(typeID: typeID, node: node, env: env)
    if let slot = freeList.popLast() {
      elements[Int(slot)] = e; boxes[Int(slot)] = box
      return slot
    }
    elements.append(e); boxes.append(box)
    return Int32(elements.count - 1)
  }

  /// Вставка после prev (none → в начало). parent == none — корень, списка нет.
  public mutating func insertChild(_ child: Int32, into parent: Int32, after prev: Int32) {
    let c = Int(child)
    precondition(elements[c].parent == ElementStore.none, "элемент \(child) уже в дереве")
    guard parent != ElementStore.none else { return }
    let p = Int(parent)
    elements[c].parent = parent
    if prev == ElementStore.none {
      elements[c].nextSibling = elements[p].firstChild
      elements[p].firstChild = child
    } else {
      elements[c].nextSibling = elements[Int(prev)].nextSibling
      elements[Int(prev)].nextSibling = child
    }
    if elements[c].nextSibling == ElementStore.none { elements[p].lastChild = child }
  }

  /// Отцепить поддерево (слоты целы). ponytail: O(соседей), без prevSibling.
  public mutating func detach(_ i: Int32) {
    let n = Int(i)
    let parent = elements[n].parent
    guard parent != ElementStore.none else { return }
    let p = Int(parent)
    var prev = ElementStore.none, s = elements[p].firstChild
    while s != i { prev = s; s = elements[Int(s)].nextSibling }
    let next = elements[n].nextSibling
    if prev == ElementStore.none { elements[p].firstChild = next } else { elements[Int(prev)].nextSibling = next }
    if elements[p].lastChild == i { elements[p].lastChild = prev }
    elements[n].parent = ElementStore.none
    elements[n].nextSibling = ElementStore.none
  }

  /// Отцепить и освободить поддерево (дети раньше родителя, боксы отпускаются). Render-ноды — забота Reconciler.
  public mutating func remove(_ i: Int32) {
    detach(i)
    free(i)
  }

  private mutating func free(_ i: Int32) {
    let n = Int(i)
    var c = elements[n].firstChild
    while c != ElementStore.none { let next = elements[Int(c)].nextSibling; free(c); c = next }
    elements[n] = Element(typeID: ObjectIdentifier(Never.self), node: RenderTree.none, env: 0)
    elements[n].flags = []
    boxes[n] = nil
    freeList.append(i)
  }

  /// needsBuild на элементе, hasDirtyChild вверх; стоп на первом уже помеченном предке.
  public mutating func markNeedsBuild(_ i: Int32) {
    elements[Int(i)].flags.insert(.needsBuild)
    var p = elements[Int(i)].parent
    while p != ElementStore.none {
      let n = Int(p)
      if elements[n].flags.contains(.hasDirtyChild) { return }
      elements[n].flags.insert(.hasDirtyChild)
      p = elements[n].parent
    }
  }

  public func isDirty(_ i: Int32) -> Bool { !elements[Int(i)].flags.isDisjoint(with: .dirty) }

  public mutating func pushEnvironment(_ v: EnvironmentValues) -> Int32 {
    environments.append(v)
    return Int32(environments.count - 1)
  }

  /// Не для горячего пути (аллоцирует).
  public func children(of i: Int32) -> [Int32] {
    var out: [Int32] = []
    var c = elements[Int(i)].firstChild
    while c != ElementStore.none { out.append(c); c = elements[Int(c)].nextSibling }
    return out
  }
}
```

- [ ] **Step 4: `TEST` зелёный.**

- [ ] **Step 5: Commit** — `feat: ElementStore SoA elements with dirty tracking`

---

### Task 3: View, ViewBuilder, структурные view, Reconciler, Rectangle и VStack

**Files:**
- Create: `Sources/Blink/View/View.swift`, `Sources/Blink/View/Reconciler.swift`, `Sources/Blink/View/Primitives.swift`
- Create: `Tests/BlinkTests/ReconcilerTests.swift`

**Interfaces:**
- Consumes: `ElementStore`, `ElementBox`, `ElementFlags` (Task 2); `RenderTree.makeNode/insertChild/detachChild/removeSubtree/setLayout/setPaint/children(of:)` (Task 1); `LayoutProps(minSize:maxSize:alignment:padding:spacing:flexGrow:)`, `PaintProps(fill:fill2:gradientAxis:radii:borderColor:borderWidth:shadowColor:shadowBlur:shadowOffset:opacity:clipsChildren:)`, `RGBA`.
- Produces: `View` (`Body`, `body`, `_reconcile`, `_isEqual`), `PrimitiveView`, `Never: View`, `Optional: View`, `EmptyView`, `TupleView<each T>`, `_ConditionalContent<A, B>`, `ViewBuilder`; `Reconciler { store, tree, rootElement, init(scene:), setRoot(_:under:), rebuildDirty(), child(_:), match(_:node:box:), place(_:), children(of:_:), leaf(_:kind:layout:paint:), container(_:kind:layout:paint:content:), composite(_:), rebuild(_:_:), descendDirty(_:), removeElement(_:), finish(_:), nearestNode(above:), nodeBefore(_:), lastNode(of:) }`; `ViewBox<V>`; `Rectangle(fill:radii:)`, `VStack(alignment:spacing:content:)`, `HorizontalAlignment`, `VerticalAlignment`, `Alignment`. `ElementFlags.branchB` (бит 8) для `_ConditionalContent`.

- [ ] **Step 1: Тесты**

`Tests/BlinkTests/ReconcilerTests.swift`:

```swift
import Testing
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), green = RGBA(r: 0, g: 1, b: 0), blue = RGBA(r: 0, g: 0, b: 1)

private struct Pair: View {
  var second: Bool
  var body: some View {
    VStack {
      Rectangle(fill: red)
      if second { Rectangle(fill: green) } else { VStack { Rectangle(fill: blue) } }
    }
  }
}

private struct Optionals: View {
  var show: Bool
  var body: some View {
    VStack {
      if show { Rectangle(fill: red) }
      Rectangle(fill: blue)
    }
  }
}

@Test @UIActor func buildsNodesInOrder() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Pair(second: true), under: root)
  let vs = r.tree.children(of: root)
  #expect(vs.count == 1 && r.tree.nodes[Int(vs[0])].kind == .vstack)
  let kids = r.tree.children(of: vs[0])
  #expect(kids.map { r.tree.nodes[Int($0)].kind } == [.rect, .rect])
  #expect(r.tree.paint[Int(kids[0])].fill == red && r.tree.paint[Int(kids[1])].fill == green)
  #expect(r.rootElement != ElementStore.none && !r.store.isDirty(r.rootElement))
  // элементы: Pair (composite, без ноды) → VStack (нода) → TupleView → [Rectangle, _ConditionalContent → Rectangle]
  let pairKids = r.store.children(of: r.rootElement)
  #expect(pairKids.count == 1 && r.store.elements[Int(pairKids[0])].node == vs[0])
  let tuple = r.store.children(of: pairKids[0])[0]
  #expect(r.store.elements[Int(tuple)].node == RenderTree.none && r.store.children(of: tuple).count == 2)
}

@Test @UIActor func rebuildKeepsNodesAndUpdatesOnlyChangedPaint() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Pair(second: true), under: root)
  let vs = r.tree.children(of: root)[0]
  let before = r.tree.children(of: vs)
  let gen = r.tree.paintGeneration
  r.setRoot(Pair(second: true), under: root)      // те же значения: те же ноды, paintGeneration не растёт
  #expect(r.tree.children(of: vs) == before && r.tree.paintGeneration == gen && r.tree.freeList.isEmpty)
  #expect(r.store.freeList.isEmpty)
}

@Test @UIActor func branchFlipReplacesNodeInPlace() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Pair(second: true), under: root)
  let vs = r.tree.children(of: root)[0]
  let firstRect = r.tree.children(of: vs)[0]
  r.setRoot(Pair(second: false), under: root)
  let kids = r.tree.children(of: vs)
  #expect(kids.count == 2 && kids[0] == firstRect)                    // первый rect остался на месте
  #expect(r.tree.nodes[Int(kids[1])].kind == .vstack)                  // ветка else на второй позиции
  #expect(r.tree.children(of: kids[1]).map { r.tree.paint[Int($0)].fill } == [blue])
  #expect(r.tree.freeList.count == 1)                                  // green rect освобождён
  r.setRoot(Pair(second: true), under: root)
  let back = r.tree.children(of: vs)
  #expect(back[0] == firstRect && r.tree.nodes[Int(back[1])].kind == .rect && r.tree.freeList.count == 2)   // vstack + blue
}

@Test @UIActor func optionalInsertsBeforeSiblingWithoutMovingIt() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Optionals(show: false), under: root)
  let vs = r.tree.children(of: root)[0]
  let blueNode = r.tree.children(of: vs)[0]
  r.setRoot(Optionals(show: true), under: root)
  let kids = r.tree.children(of: vs)
  #expect(kids.count == 2 && kids[1] == blueNode && r.tree.paint[Int(kids[0])].fill == red)
  r.setRoot(Optionals(show: false), under: root)
  #expect(r.tree.children(of: vs) == [blueNode])
}

@Test @UIActor func rootTypeChangeReplacesEverything() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Pair(second: true), under: root)
  r.setRoot(Optionals(show: true), under: root)
  #expect(r.store.elements[Int(r.rootElement)].typeID == ObjectIdentifier(Optionals.self))
  #expect(r.tree.children(of: root).count == 1)
  #expect(r.tree.count == 1 + 1 + 2)      // root + vstack + 2 rect: старые ноды во freeList
}

@Test @UIActor func emptyBuilderMakesContainerWithoutChildren() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(VStack {}, under: root)
  let vs = r.tree.children(of: root)[0]
  #expect(r.tree.nodes[Int(vs)].kind == .vstack && r.tree.children(of: vs).isEmpty)
}
```

- [ ] **Step 2: Прогнать — падает** (`View` не найден).

- [ ] **Step 3: View.swift**

```swift
/// Декларативный слой (спек §8). View изолированы на UIActor (решение 1): body, ViewBuilder и обёртки
/// свойств выполняются на акторе, task-local контекст не нужен.
@UIActor public protocol View {
  associatedtype Body: View
  @ViewBuilder var body: Body { get }
  /// Точка реконсиляции — не для пользователей. Примитивы и структурные view переопределяют;
  /// composite-view (с body) получают реализацию по умолчанию: элемент без ноды, body → дети.
  static func _reconcile(_ view: Self, _ r: inout Reconciler)
  /// Equatable-view, равная старой и не помеченная needsBuild, пропускает поддерево (спек §8).
  static func _isEqual(_ a: Self, _ b: Self) -> Bool
}

extension View {
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.composite(view) }
  public static func _isEqual(_ a: Self, _ b: Self) -> Bool { false }
}
extension View where Self: Equatable {
  public static func _isEqual(_ a: Self, _ b: Self) -> Bool { a == b }
}

extension Never: View {
  public var body: Never { fatalError("Never.body") }
}

/// Примитив или структурная view: тела нет, всё в _reconcile.
public protocol PrimitiveView: View where Body == Never {}
extension PrimitiveView {
  public var body: Never { fatalError("\(Self.self): примитив без body") }
}

/// Пустой блок builder'а. Занимает позицию элементом без ноды, чтобы сопоставление соседей не сдвигалось.
public struct EmptyView: PrimitiveView {
  public nonisolated init() {}
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: nil) { nil }
    r.finish(e)
  }
}

/// Несколько детей в блоке builder'а. Элемент без ноды; дети сопоставляются по позиции.
public struct TupleView<each T: View>: PrimitiveView {
  public let value: (repeat each T)
  public init(_ value: (repeat each T)) { self.value = value }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: nil) { nil }
    r.children(of: e) { r in
      for child in repeat each view.value { r.child(child) }
    }
    r.finish(e)
  }
}

/// if/else в builder'е. Смена ветки — новая идентичность поддерева (как в SwiftUI), даже если типы веток совпадают.
public struct _ConditionalContent<A: View, B: View>: PrimitiveView {
  enum Storage { case first(A), second(B) }
  let storage: Storage
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { nil }
    let isB: Bool
    if case .second = view.storage { isB = true } else { isB = false }
    if !created && r.store.elements[Int(e)].flags.contains(.branchB) != isB {
      r.removeChildren(of: e)
    }
    if isB { r.store.elements[Int(e)].flags.insert(.branchB) } else { r.store.elements[Int(e)].flags.remove(.branchB) }
    r.children(of: e) { r in
      switch view.storage {
      case .first(let a): r.child(a)
      case .second(let b): r.child(b)
      }
    }
    r.finish(e)
  }
}

/// `if` без else. nil → детей нет, старый ребёнок уходит как leftover.
extension Optional: View where Wrapped: View {
  public var body: Never { fatalError("Optional.body") }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: nil) { nil }
    r.children(of: e) { r in if let v = view { r.child(v) } }
    r.finish(e)
  }
}

@UIActor @resultBuilder public enum ViewBuilder {
  public static func buildBlock() -> EmptyView { EmptyView() }
  public static func buildBlock<V: View>(_ v: V) -> V { v }
  public static func buildBlock<each C: View>(_ c: repeat each C) -> TupleView<repeat each C> { TupleView((repeat each c)) }
  public static func buildEither<A: View, B: View>(first: A) -> _ConditionalContent<A, B> { .init(storage: .first(first)) }
  public static func buildEither<A: View, B: View>(second: B) -> _ConditionalContent<A, B> { .init(storage: .second(second)) }
  public static func buildOptional<V: View>(_ v: V?) -> V? { v }
  public static func buildExpression<V: View>(_ v: V) -> V { v }
}
```

В `Sources/Blink/View/ElementStore.swift` добавить к `ElementFlags`:

```swift
  public static let branchB       = ElementFlags(rawValue: 8)   // _ConditionalContent: активна ветка else
```

и в `free(_:)` флаги уже обнуляются (`elements[n].flags = []`), в `make` — `Element.init` ставит `.needsBuild` без `branchB`.

- [ ] **Step 4: Reconciler.swift**

```swift
/// Один проход реконсиляции (спек §2, §8): чистая функция над (ElementStore, RenderTree) через inout.
/// Курсор элементов: parentElement — чьих детей сопоставляем, prevElement — последний сопоставленный,
/// cursor — следующий старый ребёнок для пробы по позиции. Курсор нод: parentNode — под какую render-ноду
/// ставим ноды, prevNode — после какой. Неизменённая нода, стоящая на месте, стоит O(1).
@UIActor public struct Reconciler {
  public var store = ElementStore()
  public var tree = RenderTree()
  public internal(set) var rootElement: Int32 = ElementStore.none
  var rootNode: Int32 = RenderTree.none
  /// Куда StateBox шлёт invalidate. nil в тестах чистой реконсиляции.
  unowned let scene: Scene?

  var parentElement: Int32 = ElementStore.none
  var prevElement: Int32 = ElementStore.none
  var cursor: Int32 = ElementStore.none
  var parentNode: Int32 = RenderTree.none
  var prevNode: Int32 = RenderTree.none
  var env: Int32 = 0

  public init(scene: Scene? = nil) { self.scene = scene }

  // MARK: - Вход

  /// Ставит/обновляет корневую view под render-нодой node. Тот же тип → обновление значения; другой → замена.
  public mutating func setRoot<V: View>(_ v: V, under node: Int32) {
    rootNode = node
    parentElement = ElementStore.none; prevElement = ElementStore.none; cursor = rootElement
    parentNode = node; prevNode = RenderTree.none; env = 0
    child(v)
    rootElement = prevElement
    removeLeftovers()
  }

  /// Пересобирает только элементы с needsBuild (после мутаций @State); тела предков не пересчитываются.
  public mutating func rebuildDirty() {
    guard rootElement != ElementStore.none, store.isDirty(rootElement) else { return }
    if store.elements[Int(rootElement)].flags.contains(.needsBuild) {
      store.boxes[Int(rootElement)]!.rebuild(&self, element: rootElement)
    } else {
      descendDirty(rootElement)
    }
  }

  // MARK: - Диспатч и сопоставление

  @inlinable public mutating func child<V: View>(_ v: V) { V._reconcile(v, &self) }

  /// Сопоставление по позиции и типу: на курсоре тот же тип → переиспользуем; иначе старый удаляем,
  /// новый создаём (с нодой kind, если задан) и вставляем после prevElement. Курсор сдвигается.
  mutating func match<V: View>(_: V.Type, node kind: NodeKind?, box: () -> ElementBox?) -> (element: Int32, created: Bool) {
    let id = ObjectIdentifier(V.self)
    if cursor != ElementStore.none {
      let e = cursor
      cursor = store.elements[Int(e)].nextSibling
      if store.elements[Int(e)].typeID == id {
        prevElement = e
        store.elements[Int(e)].env = env
        return (e, false)
      }
      removeElement(e)
    }
    let n = kind.map { tree.makeNode($0) } ?? RenderTree.none
    let e = store.make(typeID: id, node: n, box: box(), env: env)
    store.insertChild(e, into: parentElement, after: prevElement)
    prevElement = e
    return (e, true)
  }

  /// Ставит ноду n под parentNode сразу после prevNode; переносит, только если она не там.
  mutating func place(_ n: Int32) {
    let expected = prevNode == RenderTree.none ? tree.nodes[Int(parentNode)].firstChild : tree.nodes[Int(prevNode)].nextSibling
    if expected != n {
      if tree.nodes[Int(n)].parent != RenderTree.none { tree.detachChild(n) }
      tree.insertChild(n, into: parentNode, after: prevNode)
    }
    prevNode = n
  }

  /// Дети элемента e: сохранить курсор, обойти body, удалить несопоставленных старых, восстановить курсор.
  mutating func children(of e: Int32, _ body: (inout Reconciler) -> Void) {
    let saved = (parentElement, prevElement, cursor)
    parentElement = e; prevElement = ElementStore.none; cursor = store.elements[Int(e)].firstChild
    body(&self)
    removeLeftovers()
    (parentElement, prevElement, cursor) = saved
  }

  mutating func removeLeftovers() {
    while cursor != ElementStore.none {
      let next = store.elements[Int(cursor)].nextSibling
      removeElement(cursor)
      cursor = next
    }
  }

  mutating func removeChildren(of e: Int32) {
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none { let next = store.elements[Int(c)].nextSibling; removeElement(c); c = next }
  }

  /// Удаляет элемент с поддеревом: верхние render-ноды поддерева — removeSubtree (родитель → needsLayout),
  /// слоты элементов — во freeList.
  mutating func removeElement(_ e: Int32) {
    freeNodes(e)
    store.remove(e)
  }

  private mutating func freeNodes(_ e: Int32) {
    let n = store.elements[Int(e)].node
    if n != RenderTree.none { tree.removeSubtree(n); return }
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none { freeNodes(c); c = store.elements[Int(c)].nextSibling }
  }

  mutating func finish(_ e: Int32) { store.elements[Int(e)].flags.subtract(.dirty) }

  // MARK: - Примитивы

  /// Лист с нодой kind: props в ноду, нода на место.
  mutating func leaf<V: View>(_: V.Type, kind: NodeKind, layout: LayoutProps = LayoutProps(), paint: PaintProps = PaintProps()) {
    let (e, _) = match(V.self, node: kind) { nil }
    let n = store.elements[Int(e)].node
    tree.setLayout(n, layout)
    tree.setPaint(n, paint)
    place(n)
    finish(e)
  }

  /// Контейнер с нодой kind: content ложится под неё.
  mutating func container<V: View, C: View>(_: V.Type, kind: NodeKind, layout: LayoutProps = LayoutProps(), paint: PaintProps = PaintProps(), content: C) {
    let (e, _) = match(V.self, node: kind) { nil }
    let n = store.elements[Int(e)].node
    tree.setLayout(n, layout)
    tree.setPaint(n, paint)
    place(n)
    let saved = (parentNode, prevNode)
    parentNode = n; prevNode = RenderTree.none
    children(of: e) { $0.child(content) }
    (parentNode, prevNode) = saved
    finish(e)
  }

  // MARK: - Composite

  /// View с body: элемент без ноды, ViewBox хранит значение и StateBox'ы (Task 5).
  /// Не needsBuild и _isEqual → body не вызывается; dirty-потомки пересобираются точечно.
  public mutating func composite<V: View>(_ v: V) {
    let (e, created) = match(V.self, node: nil) { ViewBox(v) }
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: ViewBox<V>.self)
    if !created {
      let flags = store.elements[Int(e)].flags
      if !flags.contains(.needsBuild) && V._isEqual(box.view, v) {
        if flags.contains(.hasDirtyChild) { descendDirty(e) }
        let last = lastNode(of: e)
        if last != RenderTree.none { prevNode = last }
        return
      }
      box.view = v
    }
    rebuild(box, e)
  }

  mutating func rebuild<V: View>(_ box: ViewBox<V>, _ e: Int32) {
    children(of: e) { r in r.child(box.view.body) }
    finish(e)
  }

  /// Спуск по hasDirtyChild: needsBuild-элементы пересобираются через свой бокс, остальные не трогаются.
  mutating func descendDirty(_ e: Int32) {
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none {
      let next = store.elements[Int(c)].nextSibling
      let f = store.elements[Int(c)].flags
      if f.contains(.needsBuild) { store.boxes[Int(c)]!.rebuild(&self, element: c) }
      else if f.contains(.hasDirtyChild) { descendDirty(c) }
      c = next
    }
    store.elements[Int(e)].flags.subtract(.hasDirtyChild)
  }

  // MARK: - Навигация по нодам (для точечного rebuild и пропусков)

  /// Ближайшая render-нода над элементом (или корневая).
  func nearestNode(above e: Int32) -> Int32 {
    var p = store.elements[Int(e)].parent
    while p != ElementStore.none {
      let n = store.elements[Int(p)].node
      if n != RenderTree.none { return n }
      p = store.elements[Int(p)].parent
    }
    return rootNode
  }

  /// Последняя render-нода перед элементом e под его parentNode (none — e первый).
  func nodeBefore(_ e: Int32) -> Int32 {
    var x = e
    while true {
      let p = store.elements[Int(x)].parent
      if p == ElementStore.none { return RenderTree.none }
      var last = RenderTree.none
      var c = store.elements[Int(p)].firstChild
      while c != x {
        let n = lastNode(of: c)
        if n != RenderTree.none { last = n }
        c = store.elements[Int(c)].nextSibling
      }
      if last != RenderTree.none { return last }
      if store.elements[Int(p)].node != RenderTree.none { return RenderTree.none }
      x = p
    }
  }

  /// Последняя render-нода в поддереве элемента (none, если нод нет).
  /// ponytail: O(поддерево); кэшировать в Element, если пропуски Equatable-поддеревьев подорожают.
  func lastNode(of e: Int32) -> Int32 {
    let n = store.elements[Int(e)].node
    if n != RenderTree.none { return n }
    var last = RenderTree.none
    var c = store.elements[Int(e)].firstChild
    while c != ElementStore.none {
      let m = lastNode(of: c)
      if m != RenderTree.none { last = m }
      c = store.elements[Int(c)].nextSibling
    }
    return last
  }
}

/// Бокс composite-элемента: значение view для точечного rebuild и StateBox'ы (Task 5).
final class ViewBox<V: View>: ElementBox {
  var view: V
  var states: [StateBox] = []
  var hasDynamicProperties = true    // после первого Mirror-прохода без динамических свойств → false, Mirror не зовём
  init(_ v: V) { view = v }
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = r.nearestNode(above: e)
    r.prevNode = r.nodeBefore(e)
    r.rebuild(self, e)
    (r.parentNode, r.prevNode) = saved
  }
}
```

`StateBox` появится в Task 5; чтобы Task 3 компилировался, объявить в этом же файле заглушку, которую Task 5 заменит:

```swift
/// Task 5 заменяет на настоящий StateBox (State.swift).
@UIActor public final class StateBox { init() {} }
```

- [ ] **Step 5: Primitives.swift (часть, Task 4 дополнит)**

```swift
public enum HorizontalAlignment: Float, Sendable { case leading = 0, center = 0.5, trailing = 1 }
public enum VerticalAlignment: Float, Sendable { case top = 0, center = 0.5, bottom = 1 }

public struct Alignment: Equatable, Sendable {
  public var horizontal: HorizontalAlignment
  public var vertical: VerticalAlignment
  public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) { self.horizontal = horizontal; self.vertical = vertical }
  public static let center = Alignment(horizontal: .center, vertical: .center)
  public static let topLeading = Alignment(horizontal: .leading, vertical: .top)
  public static let top = Alignment(horizontal: .center, vertical: .top)
  public static let topTrailing = Alignment(horizontal: .trailing, vertical: .top)
  public static let leading = Alignment(horizontal: .leading, vertical: .center)
  public static let trailing = Alignment(horizontal: .trailing, vertical: .center)
  public static let bottomLeading = Alignment(horizontal: .leading, vertical: .bottom)
  public static let bottom = Alignment(horizontal: .center, vertical: .bottom)
  public static let bottomTrailing = Alignment(horizontal: .trailing, vertical: .bottom)
  var simd: SIMD2<Float> { SIMD2(horizontal.rawValue, vertical.rawValue) }
}

/// Заливка прямоугольника (нода .rect). Заполняет ограниченные constraints, сжимается при неограниченных (решение 8 плана 2).
public struct Rectangle: PrimitiveView, Equatable {
  public var paint: PaintProps
  public init(fill: RGBA, radii: SIMD4<Float> = .zero) { paint = PaintProps(fill: fill, radii: radii) }
  public init(fill: RGBA, radius: Float) { self.init(fill: fill, radii: SIMD4(repeating: radius)) }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.leaf(Self.self, kind: .rect, paint: view.paint)
  }
}

/// Вертикальный стек (нода .vstack): alignment — по cross-оси x.
public struct VStack<Content: View>: PrimitiveView {
  public var alignment: HorizontalAlignment
  public var spacing: Float
  public let content: Content
  public init(alignment: HorizontalAlignment = .center, spacing: Float = 0, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.spacing = spacing; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .vstack, layout: LayoutProps(alignment: SIMD2(view.alignment.rawValue, 0), spacing: view.spacing), content: view.content)
  }
}
```

- [ ] **Step 6: `TEST` зелёный** (6 новых тестов; старые тесты не тронуты).

- [ ] **Step 7: Commit** — `feat: View protocol, ViewBuilder, Reconciler core, Rectangle and VStack`

---

### Task 4: HStack, ZStack, Spacer и модификаторы

**Files:**
- Modify: `Sources/Blink/View/Primitives.swift` (добавить HStack, ZStack, Spacer)
- Create: `Sources/Blink/View/Modifiers.swift`
- Create: `Tests/BlinkTests/PrimitiveTests.swift`

**Interfaces:**
- Consumes: `Reconciler.leaf/container` (Task 3), `Insets(all:)`, `LayoutProps`, `PaintProps(opacity:)`, `PaintProps(clipsChildren:)`.
- Produces: `HStack(alignment:spacing:content:)`, `ZStack(alignment:content:)`, `Spacer()`, `View.padding(_ insets:)`, `padding(_ all:)`, `frame(width:height:)`, `frame(minWidth:maxWidth:minHeight:maxHeight:)`, `flexGrow(_:)`, `opacity(_:)`, `clipped()`; типы `_PaddingModifier`, `_FrameModifier`, `_GroupModifier`.

- [ ] **Step 1: Тесты**

`Tests/BlinkTests/PrimitiveTests.swift`:

```swift
import Testing
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), blue = RGBA(r: 0, g: 0, b: 1)

private struct Screen: View {
  var body: some View {
    HStack(alignment: .bottom, spacing: 4) {
      Rectangle(fill: red).frame(width: 10, height: 10)
      Spacer()
      ZStack(alignment: .topLeading) { Rectangle(fill: blue) }
        .padding(3).opacity(0.5).clipped().flexGrow(2)
    }
  }
}

@Test @UIActor func primitivesMapToNodesAndProps() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  let h = r.tree.children(of: root)[0]
  #expect(r.tree.nodes[Int(h)].kind == .hstack && r.tree.layoutProps[Int(h)].spacing == 4 && r.tree.layoutProps[Int(h)].alignment == SIMD2(0, 1))
  let kids = r.tree.children(of: h)
  #expect(kids.map { r.tree.nodes[Int($0)].kind } == [.frame, .spacer, .frame])
  #expect(r.tree.layoutProps[Int(kids[0])].minSize == SIMD2(10, 10) && r.tree.layoutProps[Int(kids[0])].maxSize == SIMD2(10, 10))
  #expect(r.tree.nodes[Int(r.tree.children(of: kids[0])[0])].kind == .rect)
  #expect(r.tree.layoutProps[Int(kids[1])].flexGrow == 1)
  #expect(r.tree.layoutProps[Int(kids[2])].flexGrow == 2)
  // модификаторы снаружи внутрь: frame(flexGrow) → zstack(clipped) → zstack(opacity) → padding → zstack(alignment) → rect
  let clip = r.tree.children(of: kids[2])[0]
  #expect(r.tree.nodes[Int(clip)].kind == .zstack && r.tree.paint[Int(clip)].clipsChildren)
  let op = r.tree.children(of: clip)[0]
  #expect(r.tree.paint[Int(op)].opacity == 0.5 && !r.tree.paint[Int(op)].isVisible)
  let pad = r.tree.children(of: op)[0]
  #expect(r.tree.nodes[Int(pad)].kind == .padding && r.tree.layoutProps[Int(pad)].padding == Insets(all: 3))
  let z = r.tree.children(of: pad)[0]
  #expect(r.tree.nodes[Int(z)].kind == .zstack && r.tree.layoutProps[Int(z)].alignment == .zero)
  #expect(r.tree.paint[Int(r.tree.children(of: z)[0])].fill == blue)
  // и раскладывается: spacing 4 × 2 = 8, frame 10 → свободно 82, spacer 1 : frame 2
  r.tree.layout(root: root, constraints: .tight(SIMD2(100, 50)))
  #expect(r.tree.frames[Int(kids[0])].size == SIMD2(10, 10))
  #expect(abs(r.tree.frames[Int(kids[1])].size.x + r.tree.frames[Int(kids[2])].size.x - 82) < 0.001)
  #expect(abs(r.tree.frames[Int(kids[2])].size.x - Float(82) * 2 / 3) < 0.001)
  #expect(r.tree.frames[Int(kids[0])].origin.y == 40)     // bottom alignment: 50 - 10
}

@Test @UIActor func zstackAlignmentAndFrameBounds() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  // ZStack под loose-constraints корня ужимается до объединения детей (Flutter/SwiftUI): большой rect задаёт
  // размер 100×100, маленький встаёт по .bottomTrailing в (80, 80); frame(min/max) ограничивает ребёнка.
  r.setRoot(ZStack(alignment: .bottomTrailing) {
    Rectangle(fill: red).frame(width: 100, height: 100)
    Rectangle(fill: blue).frame(minWidth: 5, maxWidth: 20, minHeight: 5, maxHeight: 20)
  }, under: root)
  let z = r.tree.children(of: root)[0]
  #expect(r.tree.layoutProps[Int(z)].alignment == SIMD2(1, 1))
  let kids = r.tree.children(of: z)
  #expect(r.tree.layoutProps[Int(kids[1])].minSize == SIMD2(5, 5) && r.tree.layoutProps[Int(kids[1])].maxSize == SIMD2(20, 20))
  r.tree.layout(root: root, constraints: .tight(SIMD2(200, 200)))
  #expect(r.tree.frames[Int(z)].size == SIMD2(100, 100))
  #expect(r.tree.frames[Int(kids[1])].size == SIMD2(20, 20) && r.tree.frames[Int(kids[1])].origin == SIMD2(80, 80))
}
```

- [ ] **Step 2: Прогнать — падает** (`HStack` не найден).

- [ ] **Step 3: Дополнить Primitives.swift**

```swift
/// Горизонтальный стек (нода .hstack): alignment — по cross-оси y.
public struct HStack<Content: View>: PrimitiveView {
  public var alignment: VerticalAlignment
  public var spacing: Float
  public let content: Content
  public init(alignment: VerticalAlignment = .center, spacing: Float = 0, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.spacing = spacing; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .hstack, layout: LayoutProps(alignment: SIMD2(0, view.alignment.rawValue), spacing: view.spacing), content: view.content)
  }
}

/// Наложение (нода .zstack): дети по alignment, размер — объединение детей.
public struct ZStack<Content: View>: PrimitiveView {
  public var alignment: Alignment
  public let content: Content
  public init(alignment: Alignment = .center, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .zstack, layout: LayoutProps(alignment: view.alignment.simd), content: view.content)
  }
}

/// Растяжимый пробел в стеке (нода .spacer, flexGrow 1).
public struct Spacer: PrimitiveView, Equatable {
  public nonisolated init() {}
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.leaf(Self.self, kind: .spacer, layout: LayoutProps(flexGrow: 1))
  }
}
```

- [ ] **Step 4: Modifiers.swift**

```swift
/// Модификаторы v1 оборачивают content в ноду (решение 7): padding → .padding, frame/flexGrow → .frame,
/// opacity/clipped → .zstack с paint. ponytail: слияние LayoutProps в ноду ребёнка-примитива — когда упрётся layout.
public struct _PaddingModifier<Content: View>: PrimitiveView {
  let insets: Insets
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .padding, layout: LayoutProps(padding: view.insets), content: view.content)
  }
}

public struct _FrameModifier<Content: View>: PrimitiveView {
  let layout: LayoutProps
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .frame, layout: view.layout, content: view.content)
  }
}

public struct _GroupModifier<Content: View>: PrimitiveView {
  let paint: PaintProps
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .zstack, paint: view.paint, content: view.content)
  }
}

extension View {
  public func padding(_ insets: Insets) -> _PaddingModifier<Self> { .init(insets: insets, content: self) }
  public func padding(_ all: Float = 16) -> _PaddingModifier<Self> { padding(Insets(all: all)) }

  /// Фиксированный размер по заданным осям (Flutter ConstrainedBox: ребёнок принуждается).
  public func frame(width: Float? = nil, height: Float? = nil) -> _FrameModifier<Self> {
    var l = LayoutProps()
    if let w = width { l.minSize.x = w; l.maxSize.x = w }
    if let h = height { l.minSize.y = h; l.maxSize.y = h }
    return .init(layout: l, content: self)
  }
  public func frame(minWidth: Float = 0, maxWidth: Float = .infinity, minHeight: Float = 0, maxHeight: Float = .infinity) -> _FrameModifier<Self> {
    .init(layout: LayoutProps(minSize: SIMD2(minWidth, minHeight), maxSize: SIMD2(maxWidth, maxHeight)), content: self)
  }
  /// Доля свободного места по main-оси родительского стека.
  public func flexGrow(_ grow: Float = 1) -> _FrameModifier<Self> { .init(layout: LayoutProps(flexGrow: grow), content: self) }

  public func opacity(_ value: Float) -> _GroupModifier<Self> { .init(paint: PaintProps(opacity: value), content: self) }
  public func clipped() -> _GroupModifier<Self> { .init(paint: PaintProps(clipsChildren: true), content: self) }
}
```

- [ ] **Step 5: `TEST` зелёный.**

- [ ] **Step 6: Commit** — `feat: stacks, Spacer and layout/paint modifiers`

---

### Task 5: `@State`, `Binding`, привязка динамических свойств, Equatable-пропуск

**Files:**
- Create: `Sources/Blink/View/State.swift`
- Modify: `Sources/Blink/View/Reconciler.swift` (удалить заглушку `StateBox`; `scene` → `owner`; `bind` в `rebuild`)
- Create: `Tests/BlinkTests/StateTests.swift`

**Interfaces:**
- Consumes: `ViewBox.states/hasDynamicProperties`, `Reconciler.rebuild/composite/rebuildDirty` (Task 3), `ElementStore.markNeedsBuild`.
- Produces: `Invalidating` (class-bound протокол: `invalidate(element:)`; Scene реализует в Task 8), `StateBox`, `_DynamicProperty`, `PropertyBinder`, `State<Value>` (`wrappedValue`, `projectedValue: Binding`), `Binding<Value>(get:set:)`, `Reconciler.init(owner:)`, `Reconciler.bind(_:_:)`.

- [ ] **Step 1: Тесты**

`Tests/BlinkTests/StateTests.swift`:

```swift
import Testing
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), green = RGBA(r: 0, g: 1, b: 0)

@UIActor final class DirtySpy: Invalidating {
  var invalidated: [Int32] = []
  func invalidate(element: Int32) { invalidated.append(element) }
}

@UIActor enum BodyCounter {
  static var counts: [String: Int] = [:]
  static func hit(_ key: String) { counts[key, default: 0] += 1 }
  static func reset() { counts = [:] }
}

private struct Counter: View {
  @State fileprivate var count = 1
  var label: String
  var body: some View {
    BodyCounter.hit("Counter")
    return VStack {
      if count > 1 { Rectangle(fill: green) }
      Rectangle(fill: red)
    }
  }
}

private struct Static: View, Equatable {
  var n: Int
  var body: some View {
    BodyCounter.hit("Static")
    return Rectangle(fill: red)
  }
}

private struct Screen: View {
  var body: some View {
    VStack {
      Static(n: 1)
      Counter(label: "a")
      Counter(label: "b")
    }
  }
}

/// Screen → VStack → TupleView → [Static, Counter, Counter]
@UIActor private func tupleChildren(_ r: Reconciler) -> [Int32] {
  r.store.children(of: r.store.children(of: r.store.children(of: r.rootElement)[0])[0])
}

@Test @UIActor func stateWriteRebuildsOnlyThatElement() {
  BodyCounter.reset()
  let spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  #expect(BodyCounter.counts["Counter"] == 2 && BodyCounter.counts["Static"] == 1)
  let kids = tupleChildren(r)
  #expect(kids.count == 3)
  let boxB = r.store.boxes[Int(kids[2])] as! ViewBox<Counter>
  #expect(boxB.hasDynamicProperties)
  boxB.view.count = 2                       // запись через handle: StateBox → owner.invalidate
  #expect(spy.invalidated == [kids[2]])
  r.store.markNeedsBuild(kids[2])           // то, что сделает Scene.invalidate (Task 8)
  r.rebuildDirty()
  #expect(BodyCounter.counts["Counter"] == 3 && BodyCounter.counts["Static"] == 1)   // пересобрался только b
  let vs = r.tree.children(of: root)[0]
  let bNodes = r.tree.children(of: r.tree.children(of: vs)[2])
  #expect(bNodes.count == 2 && r.tree.paint[Int(bNodes[0])].fill == green)         // green встал перед red
  #expect(!r.store.isDirty(r.rootElement))
}

@Test @UIActor func statePersistsWhenParentRecreatesView() {
  let spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  let kids = tupleChildren(r)
  let box = r.store.boxes[Int(kids[1])] as! ViewBox<Counter>
  box.view.count = 3
  r.store.markNeedsBuild(kids[1]); r.rebuildDirty()
  r.setRoot(Screen(), under: root)          // родитель пересоздал Counter(label:) с count = 1 по умолчанию
  let box2 = r.store.boxes[Int(kids[1])] as! ViewBox<Counter>
  #expect(box2 === box && box2.view.count == 3)      // тот же бокс, значение из StateBox, не initial
  let vs = r.tree.children(of: root)[0]
  #expect(r.tree.children(of: r.tree.children(of: vs)[1]).count == 2)
}

@Test @UIActor func equatableViewSkipsBodyAndKeepsNodeOrder() {
  BodyCounter.reset()
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Screen(), under: root)
  let vs = r.tree.children(of: root)[0]
  let order = r.tree.children(of: vs)
  r.setRoot(Screen(), under: root)
  #expect(BodyCounter.counts["Static"] == 1)          // Equatable и равен → body не вызван
  #expect(BodyCounter.counts["Counter"] == 4)         // non-Equatable → пересчитан
  #expect(r.tree.children(of: vs) == order)           // соседи после пропущенного поддерева не сдвинулись
  let staticBox = r.store.boxes[Int(tupleChildren(r)[0])] as! ViewBox<Static>
  #expect(!staticBox.hasDynamicProperties)            // Mirror больше не зовётся
}

@Test @UIActor func bindingWritesThroughToState() {
  let spy = DirtySpy()
  var r = Reconciler(owner: spy)
  let root = r.tree.makeNode(.zstack)
  let c = Counter(label: "x")
  r.setRoot(c, under: root)
  let b = c.$count
  b.wrappedValue = 7
  #expect(c.count == 7 && spy.invalidated == [r.rootElement])
}

@Test @UIActor func writeBeforeBindingIsIgnored() {
  let c = Counter(label: "y")
  c.count = 9                                          // ещё не в иерархии: некуда писать
  #expect(c.count == 1)
}
```

- [ ] **Step 2: Прогнать — падает** (`Invalidating`, `State` не найдены).

- [ ] **Step 3: State.swift**

```swift
/// Кому StateBox сообщает о мутации. Scene (Task 8) реализует: needsBuild на элемент + планирование commit.
@UIActor public protocol Invalidating: AnyObject {
  func invalidate(element: Int32)
}

/// Персистентное хранилище одного динамического свойства элемента (спек §8: «handle в текущий store»).
/// Живёт в ViewBox.states в порядке объявления свойств. ponytail: value: Any — бокс на запись;
/// типизированный StateBox<T>, когда бенч покажет.
@UIActor public final class StateBox {
  var value: Any
  let element: Int32
  unowned let owner: (any Invalidating)?
  init(_ value: Any, element: Int32, owner: (any Invalidating)?) {
    self.value = value; self.element = element; self.owner = owner
  }
  func set(_ v: Any) {
    value = v
    owner?.invalidate(element: element)
  }
}

/// Свойство view, которому нужен бокс или окружение: @State, @Environment (Task 7).
public protocol _DynamicProperty {
  @UIActor func _bind(_ b: inout PropertyBinder)
}

/// Контекст привязки: выдаёт боксы по порядку объявления, создавая недостающие при первом проходе.
@UIActor public struct PropertyBinder {
  let element: Int32
  unowned let owner: (any Invalidating)?
  var boxes: [StateBox]
  var next = 0
  public internal(set) var environment: EnvironmentValues
  mutating func box(initial: () -> Any) -> StateBox {
    if next == boxes.count { boxes.append(StateBox(initial(), element: element, owner: owner)) }
    defer { next += 1 }
    return boxes[next]
  }
}

/// Состояние view. Обёртка держит Ref (класс), который реконсиляция привязывает к StateBox элемента
/// перед каждым body. До привязки чтение даёт initial, запись игнорируется (view ещё не в иерархии).
@propertyWrapper public struct State<Value>: _DynamicProperty {
  @UIActor final class Ref {
    var box: StateBox?
    let initial: Value
    init(_ v: Value) { initial = v }
  }
  let ref: Ref

  @UIActor public init(wrappedValue: Value) { ref = Ref(wrappedValue) }

  @UIActor public var wrappedValue: Value {
    get {
      if let b = ref.box { return b.value as! Value }
      return ref.initial
    }
    nonmutating set {
      if let b = ref.box { b.set(newValue) }
    }
  }

  @UIActor public var projectedValue: Binding<Value> {
    Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 })
  }

  @UIActor public func _bind(_ b: inout PropertyBinder) {
    ref.box = b.box { ref.initial }
  }
}

/// Ссылка на чужое состояние ($state). Замыкания — не горячий путь.
@propertyWrapper public struct Binding<Value> {
  let getter: @UIActor () -> Value
  let setter: @UIActor (Value) -> Void
  public init(get: @escaping @UIActor () -> Value, set: @escaping @UIActor (Value) -> Void) { getter = get; setter = set }
  @UIActor public var wrappedValue: Value {
    get { getter() }
    nonmutating set { setter(newValue) }
  }
  public var projectedValue: Binding<Value> { self }
}
```

- [ ] **Step 4: Reconciler.swift — owner и bind**

Удалить заглушку `StateBox`. Заменить поле и init:

```swift
  /// Кому StateBox шлёт invalidate (Scene). nil в тестах чистой реконсиляции.
  unowned let owner: (any Invalidating)?

  public init(owner: (any Invalidating)? = nil) { self.owner = owner }
```

Заменить `rebuild` и добавить `bind`:

```swift
  mutating func rebuild<V: View>(_ box: ViewBox<V>, _ e: Int32) {
    bind(box, e)
    children(of: e) { r in r.child(box.view.body) }
    finish(e)
  }

  /// Привязка @State/@Environment к боксам элемента через Mirror (решение 3). Тип без динамических
  /// свойств после первого прохода помечается, и Mirror для него больше не создаётся.
  mutating func bind<V: View>(_ box: ViewBox<V>, _ e: Int32) {
    guard box.hasDynamicProperties else { return }
    var b = PropertyBinder(element: e, owner: owner, boxes: box.states,
                           environment: store.environments[Int(store.elements[Int(e)].env)])
    box.states = []            // буфер уникален у binder'а: append без COW
    var found = false
    for child in Mirror(reflecting: box.view).children {
      if let dp = child.value as? any _DynamicProperty { dp._bind(&b); found = true }
    }
    box.states = b.boxes
    box.hasDynamicProperties = found
  }
```

- [ ] **Step 5: `TEST` зелёный.**

- [ ] **Step 6: Commit** — `feat: State and Binding with Mirror-bound persistent boxes, Equatable skip`

---

### Task 6: `ForEach` по id

**Files:**
- Create: `Sources/Blink/View/ForEach.swift`
- Modify: `Sources/Blink/View/Reconciler.swift` (метод `forEach`)
- Create: `Tests/BlinkTests/ForEachTests.swift`

**Interfaces:**
- Consumes: `Reconciler.match/child/children/removeElement/finish`, `ElementStore.detach/insertChild`, `ElementBox`.
- Produces: `ForEach<Data, ID, Content>` с `init(_:id:content:)`, `init(_:content:)` для `Identifiable`, `init(_ range: Range<Int>, content:)`; `ForEachBox<ID>` (`ids`, `index`).

- [ ] **Step 1: Тесты**

`Tests/BlinkTests/ForEachTests.swift`:

```swift
import Testing
@testable import Blink

private struct Item: Identifiable, Equatable {
  let id: Int
  var color: RGBA
}
private let c1 = RGBA(r: 0.1, g: 0, b: 0), c2 = RGBA(r: 0.2, g: 0, b: 0), c3 = RGBA(r: 0.3, g: 0, b: 0), c9 = RGBA(r: 0.9, g: 0, b: 0)

private struct ListView: View {
  var items: [Item]
  var body: some View {
    VStack { ForEach(items) { i in Rectangle(fill: i.color) } }
  }
}

@UIActor private func rects(_ r: Reconciler, _ root: Int32) -> [Int32] { r.tree.children(of: r.tree.children(of: root)[0]) }
@UIActor private func forEachBox(_ r: Reconciler) -> ForEachBox<Int> {
  // ListView → VStack → ForEach
  r.store.boxes[Int(r.store.children(of: r.store.children(of: r.rootElement)[0])[0])] as! ForEachBox<Int>
}

@Test @UIActor func reorderInsertRemoveKeepNodesPerID() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(ListView(items: [Item(id: 1, color: c1), Item(id: 2, color: c2), Item(id: 3, color: c3)]), under: root)
  let n = rects(r, root)
  #expect(n.count == 3 && r.tree.paint[Int(n[1])].fill == c2)
  r.setRoot(ListView(items: [Item(id: 3, color: c3), Item(id: 1, color: c1), Item(id: 2, color: c2)]), under: root)
  #expect(rects(r, root) == [n[2], n[0], n[1]] && r.tree.freeList.isEmpty)      // те же ноды в новом порядке
  r.setRoot(ListView(items: [Item(id: 3, color: c3), Item(id: 9, color: c9), Item(id: 1, color: c1), Item(id: 2, color: c2)]), under: root)
  let ins = rects(r, root)
  #expect(ins.count == 4 && ins[0] == n[2] && ins[2] == n[0] && ins[3] == n[1] && r.tree.paint[Int(ins[1])].fill == c9)
  r.setRoot(ListView(items: [Item(id: 9, color: c9), Item(id: 2, color: c2)]), under: root)
  #expect(rects(r, root) == [ins[1], n[1]] && r.tree.freeList.count == 2)      // 3 и 1 освобождены
  #expect(forEachBox(r).ids == [9, 2] && forEachBox(r).index.isEmpty)
}

@Test @UIActor func sameIDsTakeFastPathAndUpdateProps() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(ListView(items: [Item(id: 1, color: c1), Item(id: 2, color: c2)]), under: root)
  let n = rects(r, root)
  let gen = r.tree.paintGeneration
  r.setRoot(ListView(items: [Item(id: 1, color: c1), Item(id: 2, color: c9)]), under: root)
  #expect(rects(r, root) == n && r.tree.paint[Int(n[1])].fill == c9 && r.tree.paintGeneration == gen + 1)
  #expect(forEachBox(r).index.isEmpty)     // словарь не строился
}

private struct Grid: View {
  var rows: Int, cols: Int
  var body: some View {
    VStack {
      ForEach(0..<rows) { r in
        HStack { ForEach(0..<cols) { c in Rectangle(fill: RGBA(r: Float(r), g: Float(c), b: 0)) } }
      }
    }
  }
}

@Test @UIActor func nestedRangesBuildGridAndGrowShrink() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(Grid(rows: 2, cols: 3), under: root)
  let vs = r.tree.children(of: root)[0]
  let rows = r.tree.children(of: vs)
  #expect(rows.count == 2 && rows.allSatisfy { r.tree.children(of: $0).count == 3 })
  #expect(r.tree.paint[Int(r.tree.children(of: rows[1])[2])].fill == RGBA(r: 1, g: 2, b: 0))
  r.setRoot(Grid(rows: 3, cols: 2), under: root)
  let rows2 = r.tree.children(of: vs)
  #expect(rows2.count == 3 && rows2[0] == rows[0] && rows2[1] == rows[1])
  #expect(rows2.allSatisfy { r.tree.children(of: $0).count == 2 })
  #expect(r.tree.count == 1 + 1 + 3 + 6)   // живых нод: root, vstack, 3 hstack, 6 rect (освобождённые слоты старых ячеек переиспользованы новым рядом)
}

@Test @UIActor func keyPathIDAndStrings() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(VStack { ForEach(["a", "bb"], id: \.count) { s in Rectangle(fill: RGBA(r: Float(s.count), g: 0, b: 0)) } }, under: root)
  let n = rects(r, root)
  #expect(n.count == 2 && r.tree.paint[Int(n[1])].fill.r == 2)
}
```

- [ ] **Step 2: Прогнать — падает** (`ForEach` не найден).

- [ ] **Step 3: ForEach.swift**

```swift
/// Список по идентичности (спек §8): дети сопоставляются по id, а не по позиции. Элемент без ноды.
public struct ForEach<Data: RandomAccessCollection, ID: Hashable, Content: View>: PrimitiveView {
  public let data: Data
  let id: KeyPath<Data.Element, ID>
  let content: (Data.Element) -> Content

  public init(_ data: Data, id: KeyPath<Data.Element, ID>, @ViewBuilder content: @escaping (Data.Element) -> Content) {
    self.data = data; self.id = id; self.content = content
  }
  public init(_ data: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) where Data.Element: Identifiable, ID == Data.Element.ID {
    self.init(data, id: \.id, content: content)
  }
  public init(_ range: Range<Int>, @ViewBuilder content: @escaping (Int) -> Content) where Data == Range<Int>, ID == Int {
    self.init(range, id: \.self, content: content)
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.forEach(view) }
}

/// ids прошлого прохода и словарь для перестановок (без AnyHashable; removeAll(keepingCapacity:)).
final class ForEachBox<ID: Hashable>: ElementBox {
  var ids: [ID] = []
  var index: [ID: Int32] = [:]
}
```

- [ ] **Step 4: Reconciler.swift — `forEach`**

```swift
  // MARK: - ForEach

  /// Та же последовательность id → сопоставление по позиции без словаря. Иначе: словарь старых id → элемент,
  /// каждый существующий элемент переставляется на позицию курсора, новые создаются, не встретившиеся удаляются.
  mutating func forEach<D: RandomAccessCollection, ID: Hashable, C: View>(_ v: ForEach<D, ID, C>) {
    let (e, _) = match(ForEach<D, ID, C>.self, node: nil) { ForEachBox<ID>() }
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: ForEachBox<ID>.self)
    let saved = (parentElement, prevElement, cursor)
    parentElement = e; prevElement = ElementStore.none; cursor = store.elements[Int(e)].firstChild

    var same = box.ids.count == v.data.count
    if same {
      var i = 0
      for d in v.data { if box.ids[i] != d[keyPath: v.id] { same = false; break }; i += 1 }
    }
    if same {
      for d in v.data { child(v.content(d)) }
    } else {
      box.index.removeAll(keepingCapacity: true)
      var c = cursor, i = 0
      while c != ElementStore.none { box.index[box.ids[i]] = c; i += 1; c = store.elements[Int(c)].nextSibling }
      box.ids.removeAll(keepingCapacity: true)
      for d in v.data {
        let id = d[keyPath: v.id]
        box.ids.append(id)
        if let old = box.index.removeValue(forKey: id) {
          if old != cursor {                       // переставить старый элемент на позицию курсора
            store.detach(old)
            store.insertChild(old, into: e, after: prevElement)
          }
          cursor = old
        } else {
          cursor = ElementStore.none               // нового id не было: match создаст элемент после prevElement
        }
        child(v.content(d))
      }
      for (_, old) in box.index { removeElement(old) }
      box.index.removeAll(keepingCapacity: true)
      cursor = ElementStore.none
    }
    removeLeftovers()
    (parentElement, prevElement, cursor) = saved
    finish(e)
  }
```

Замечание для исполнителя: `match` при `cursor == none` создаёт элемент и вставляет после `prevElement`; при `cursor == old` того же типа — переиспользует и сдвигает `cursor` на `old.nextSibling`, что здесь неважно, потому что `forEach` выставляет `cursor` перед каждым ребёнком заново. Дубликаты id в данных дают лишний элемент (как предупреждение SwiftUI), assert не ставим.

- [ ] **Step 5: `TEST` зелёный.**

- [ ] **Step 6: Commit** — `feat: ForEach keyed by id with positional fast path`

---

### Task 7: Environment v1

**Files:**
- Create: `Sources/Blink/View/Environment.swift`
- Modify: `Sources/Blink/View/ElementStore.swift` (удалить заглушку `EnvironmentValues`)
- Create: `Tests/BlinkTests/EnvironmentTests.swift`

**Interfaces:**
- Consumes: `ElementStore.environments/pushEnvironment`, `Reconciler.env/match/children/finish`, `PropertyBinder.environment`, `_DynamicProperty`.
- Produces: `LayoutDirection`, `Font(size:weight:)`, `EnvironmentValues { font, foregroundColor, layoutDirection }`, `View.environment(_:_:)`, `_EnvironmentModifier<Content, T>`, `@Environment(\.key)`.

- [ ] **Step 1: Тесты**

`Tests/BlinkTests/EnvironmentTests.swift`:

```swift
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
  r.setRoot(Screen(inner: green), under: root)
  let vs = r.tree.children(of: root)[0]
  let kids = r.tree.children(of: vs)                                // [frame, frame, vstack]
  let rect = { (f: Int32) in r.tree.children(of: f)[0] }
  #expect(r.tree.paint[Int(rect(kids[0]))].fill == .white && r.tree.layoutProps[Int(kids[0])].maxSize.y == 17)
  #expect(r.tree.paint[Int(rect(kids[1]))].fill == red)
  let innerFrame = r.tree.children(of: kids[2])[0]
  #expect(r.tree.paint[Int(rect(innerFrame))].fill == green && r.tree.layoutProps[Int(innerFrame)].maxSize.y == 40)
  let slots = r.store.environments.count
  r.setRoot(Screen(inner: red), under: root)
  #expect(r.store.environments.count == slots)                     // слоты модификаторов переиспользованы
  #expect(r.tree.paint[Int(rect(r.tree.children(of: kids[2])[0]))].fill == red)
}
```

- [ ] **Step 2: Прогнать — падает** (`Font`, `Environment` не найдены).

- [ ] **Step 3: Environment.swift** (и удалить `EnvironmentValues` из ElementStore.swift)

```swift
public enum LayoutDirection: UInt8, Sendable { case leftToRight, rightToLeft }

/// Шрифт v1: размер и вес. Shaping и метрики — подпроект 4.
public struct Font: Equatable, Sendable {
  public var size: Float
  public var weight: Float
  public init(size: Float = 17, weight: Float = 400) { self.size = size; self.weight = weight }
}

/// Окружение (спек §8, v1). Слот 0 в ElementStore.environments — значения по умолчанию.
/// ponytail: layoutDirection только переносится; зеркалирование layout — подпроекты 5/7.
public struct EnvironmentValues: Equatable, Sendable {
  public var font = Font()
  public var foregroundColor = RGBA.white
  public var layoutDirection = LayoutDirection.leftToRight
  public nonisolated init() {}
}

/// Переопределяет одно значение окружения для поддерева. Элемент без ноды; свой слот в environments,
/// при rebuild перезаписывается на месте. ponytail: слоты удалённых модификаторов не переиспользуются.
public struct _EnvironmentModifier<Content: View, T>: PrimitiveView {
  let key: WritableKeyPath<EnvironmentValues, T>
  let value: T
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { nil }
    var values = r.store.environments[Int(r.env)]
    values[keyPath: view.key] = view.value
    let slot: Int32
    if created { slot = r.store.pushEnvironment(values) }
    else { slot = r.store.elements[Int(e)].env; r.store.environments[Int(slot)] = values }
    r.store.elements[Int(e)].env = slot          // у модификатора env = слот для детей
    let saved = r.env
    r.env = slot
    r.children(of: e) { $0.child(view.content) }
    r.env = saved
    r.finish(e)
  }
}

extension View {
  public func environment<T>(_ key: WritableKeyPath<EnvironmentValues, T>, _ value: T) -> _EnvironmentModifier<Self, T> {
    .init(key: key, value: value, content: self)
  }
}

/// Чтение окружения в body. Привязывается вместе с @State (снимок значений элемента на момент rebuild).
@propertyWrapper public struct Environment<Value>: _DynamicProperty {
  @UIActor final class Ref { var values = EnvironmentValues() }
  let key: KeyPath<EnvironmentValues, Value>
  let ref = Ref()
  @UIActor public init(_ key: KeyPath<EnvironmentValues, Value>) { self.key = key }
  @UIActor public var wrappedValue: Value { ref.values[keyPath: key] }
  @UIActor public func _bind(_ b: inout PropertyBinder) { ref.values = b.environment }
}
```

Замечание: `match` для переиспользованного элемента пишет `elements[e].env = r.env` (окружение родителя); модификатор сразу переписывает своё поле на слот детей — это ожидаемо.

- [ ] **Step 4: `TEST` зелёный.**

- [ ] **Step 5: Commit** — `feat: Environment v1 with font, foregroundColor, layoutDirection`

---

### Task 8: Scene: `setContent`, `invalidate`, коалесцирование, build-стадия

**Files:**
- Modify: `Sources/Blink/Tree/Scene.swift`
- Create: `Tests/BlinkTests/SceneDeclarativeTests.swift`

**Interfaces:**
- Consumes: `Reconciler(owner:)`, `setRoot/rebuildDirty/rootElement/rootNode`, `ElementStore.markNeedsBuild/isDirty`, `Invalidating`, `FrameStats.Stage.build`, `Signposts` (`.build` уже есть в `Signposts.name`).
- Produces: `Scene: Invalidating`; `Scene.elements`, `rootElement`, `setContent(_:)`, `invalidate(element:)`; `commit()` со стадией `.build`; `ElementStore.init` — `nonisolated` (нужен `Scene.nonisolated init`).

- [ ] **Step 1: Тесты**

`Tests/BlinkTests/SceneDeclarativeTests.swift`:

```swift
import Testing
@testable import Blink

private let red = RGBA(r: 1, g: 0, b: 0), green = RGBA(r: 0, g: 1, b: 0)

private struct Bar: View {
  var width: Float
  var body: some View { Rectangle(fill: red).frame(width: width, height: 10) }
}

private struct Toggle: View {
  @State fileprivate var on = false
  var body: some View { Rectangle(fill: on ? green : red) }
}

/// Пишет в @State внутри body: запись должна уйти в pending и дать ещё один commit, а не зациклить текущий.
private struct SelfWriter: View {
  @State private var n = 0
  var body: some View {
    if n == 0 { n = 1 }
    return Rectangle(fill: n == 1 ? green : red)
  }
}

@Test @UIActor func setContentBuildsLaysOutAndPublishes() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Bar(width: 40))
  #expect(scene.rootElement != ElementStore.none && scene.elements.isDirty(scene.rootElement) == false)
  #expect(scene.commit())
  var frame = FrameBatches()
  #expect(scene.source.nextFrame(into: &frame, targetTime: 0) && frame.rects.count == 1 && frame.rects[0].size == SIMD2(40, 10))
  #expect(!scene.commit())
  scene.setContent(Bar(width: 60))
  #expect(scene.commit() && scene.source.nextFrame(into: &frame, targetTime: 0) && frame.rects[0].size.x == 60)
}

@Test @UIActor func stateWritesCoalesceIntoOneScheduledCommit() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  let toggle = Toggle()
  scene.setContent(toggle)
  scene.commit()
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, targetTime: 0)
  toggle.on = true; toggle.on = false; toggle.on = true          // три записи за один ход актора
  #expect(scene.elements.isDirty(scene.rootElement))
  for _ in 0..<3 { await Task.yield() }                          // плановый commit отработал
  #expect(!scene.elements.isDirty(scene.rootElement))
  #expect(scene.source.nextFrame(into: &frame, targetTime: 0) && frame.rects[0].color0 == green.simd)
  #expect(!scene.source.nextFrame(into: &frame, targetTime: 0))  // ровно одна публикация
}

@Test @UIActor func writeDuringBodyIsDeferredToNextCommit() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(SelfWriter())
  #expect(scene.commit())
  var frame = FrameBatches()
  #expect(scene.source.nextFrame(into: &frame, targetTime: 0) && frame.rects[0].color0 == red.simd)   // body видел n == 0
  for _ in 0..<3 { await Task.yield() }
  #expect(scene.source.nextFrame(into: &frame, targetTime: 0) && frame.rects[0].color0 == green.simd) // отложенная запись
  #expect(!scene.elements.isDirty(scene.rootElement))
}

@Test @UIActor func buildStageIsRecorded() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Bar(width: 1))
  scene.commit()
  scene.invalidate(element: scene.rootElement)
  scene.commit()
  #expect(scene.stats.average(.build) > 0)
}
```

- [ ] **Step 2: Прогнать — падает** (`setContent` не найден).

- [ ] **Step 3: Проверить, что `ElementStore.init` и `ElementBox.init` объявлены `nonisolated`** (Task 2 так и делает: `Scene.nonisolated init` инициализирует `elements = ElementStore()`; иначе компилятор откажет).

- [ ] **Step 4: Scene.swift**

Заменить объявление класса и добавить поля/методы (остальное без изменений):

```swift
/// Владелец дерева на UIActor. commit() — кадр UI-стадий: build dirty-элементов → layout грязного → snapshot →
/// publish в SnapshotSource. Ничего не изменилось → commit() ничего не делает, и render thread не рисует.
@UIActor public final class Scene: Invalidating {
  public var tree: RenderTree
  public let root: Int32
  public var viewport: SIMD2<Float> {
    didSet { if viewport != oldValue { tree.markNeedsLayout(root) } }
  }
  public nonisolated let source: SnapshotSource

  /// Element-дерево декларативного слоя (пусто до setContent). Императивный доступ к tree остаётся.
  public var elements = ElementStore()
  public internal(set) var rootElement: Int32 = ElementStore.none
  private var committing = false
  private var scheduled = false
  private var pending: ContiguousArray<Int32> = []
```

Методы (после `stats`):

```swift
  /// Корневая view. Тот же тип → обновление значения (rebuild), другой → замена. Планирует commit.
  public func setContent<V: View>(_ v: V) {
    withReconciler { $0.setRoot(v, under: root) }
    schedule()
  }

  /// От StateBox: элемент пересобрать на следующем commit. Несколько мутаций за ход актора → один commit.
  /// Запись во время body → pending, применяется после прохода (ещё один commit, не цикл внутри этого).
  public func invalidate(element: Int32) {
    if committing { pending.append(element); return }
    elements.markNeedsBuild(element)
    schedule()
  }

  private func schedule() {
    guard !scheduled else { return }
    scheduled = true
    Task { @UIActor [self] in
      scheduled = false
      commit()
    }
  }

  /// Забирает elements/tree в реконсилятор через swap (без COW) и возвращает.
  private func withReconciler(_ body: (inout Reconciler) -> Void) {
    var r = Reconciler(owner: self)
    swap(&r.store, &elements)
    swap(&r.tree, &tree)
    r.rootElement = rootElement
    r.rootNode = root
    committing = true
    body(&r)
    committing = false
    swap(&r.store, &elements)
    swap(&r.tree, &tree)
    rootElement = r.rootElement
    if !pending.isEmpty {
      for e in pending { elements.markNeedsBuild(e) }
      pending.removeAll(keepingCapacity: true)
      schedule()
    }
  }
```

В `commit()` перед `let dirty = tree.isDirty(root)`:

```swift
    if rootElement != ElementStore.none && elements.isDirty(rootElement) {
      measure(.build) { withReconciler { $0.rebuildDirty() } }
    }
```

- [ ] **Step 5: `TEST` зелёный, `TEST-IOS` зелёный** (Scene — общий код с демо).

- [ ] **Step 6: Commit** — `feat: Scene setContent, invalidate and coalesced build stage`

---

### Task 9: Бенчмарки build-стадии, replay-тест, 0 malloc на тихом commit, CMO

**Files:**
- Create: `Tests/BlinkBenchmarks/DeclarativeBenchmark.swift`
- Create: `Tests/BlinkTests/ReplayTests.swift`
- Modify: `Package.swift` (`-cross-module-optimization` в Release)

**Interfaces:**
- Consumes: `MallocCounter.mallocs(in:)`, `Scene.setContent/commit/stats/elements`, `SnapshotBuilder.build`, `FrameSnapshot.Op: Equatable`, `Reconciler`.
- Produces: `BenchGrid`, `CellGrid` (view в тест-модуле — кросс-модульный случай), числа `build 2k`, `partial rebuild`, `allocs`; replay-детерминизм.

- [ ] **Step 1: Бенчмарк**

`Tests/BlinkBenchmarks/DeclarativeBenchmark.swift`:

```swift
import XCTest
import Foundation
@testable import Blink

/// Зеркало GridScene/TreeDemo декларативно: VStack → 40 × HStack.frame(height: 18) → 50 × Rectangle.flexGrow(1).
/// 4081 нод (frame-обёртка на ячейку — решение 7).
struct BenchGrid: View {
  var phase: Float
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<40) { r in
        HStack(spacing: 2 + 2 * sin(phase * 2 + Float(r) * 0.3)) {
          ForEach(0..<50) { c in
            Rectangle(fill: RGBA(r: 0.3 + Float(c) / 100, g: 0.5, b: 0.2 + Float(r) / 80),
                      radii: c % 4 == 0 ? SIMD4(repeating: 3) : .zero)
              .flexGrow(1)
          }
        }
        .frame(height: 18)
      }
    }
  }
}

/// 2000 composite-ячеек с @State: точечный rebuild одной ячейки.
struct Cell: View {
  @State fileprivate var on = false
  var body: some View {
    CellRegistry.bindings.append($on)
    return Rectangle(fill: on ? RGBA(r: 0, g: 1, b: 0) : RGBA(r: 1, g: 0, b: 0)).flexGrow(1)
  }
}
@UIActor enum CellRegistry {
  static var bindings: [Binding<Bool>] = []
  static var bodies = 0
}
struct CellGrid: View {
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<40) { _ in HStack(spacing: 2) { ForEach(0..<50) { _ in Cell() } }.frame(height: 18) }
    }
  }
}

/// Свободная функция: XCTestCase не Sendable, в Task { @UIActor } его не захватить.
private func median(_ runs: Int, _ body: () -> Void) -> Double {
    var t: [Double] = []
    for _ in 0..<runs {
      let t0 = ContinuousClock.now
      body()
      let d = (ContinuousClock.now - t0).components
      t.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
    }
    return t.sorted()[runs / 2]
}

final class DeclarativeBenchmark: XCTestCase {
  func testFullRebuild2k() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      var phase: Float = 0
      for _ in 0..<3 { scene.setContent(BenchGrid(phase: phase)); scene.commit(); phase += 0.1 }   // прогрев
      XCTAssertEqual(scene.tree.count, 4081)
      let allocs = MallocCounter.mallocs { scene.setContent(BenchGrid(phase: phase)); scene.commit() }
      phase += 0.1
      let total = median(30) { scene.setContent(BenchGrid(phase: phase)); scene.commit(); phase += 0.1 }
      let s = scene.stats
      print("declarative 2k: setContent+commit \(total * 1000) ms, build avg \(s.average(.build) * 1000) ms, layout avg \(s.average(.layout) * 1000) ms, snapshot avg \(s.average(.snapshot) * 1000) ms, allocs \(allocs) per rebuild")
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(s.average(.build), 0.002, "build 2k > 2 ms")
      XCTAssertLessThan(s.average(.build) + s.average(.layout) + s.average(.snapshot), 0.004, "UIActor > 4 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  func testPartialRebuildOneCell() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      CellRegistry.bindings.removeAll()
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.setContent(CellGrid()); scene.commit()
      XCTAssertEqual(CellRegistry.bindings.count, 2000)
      let target = CellRegistry.bindings[1234]
      for _ in 0..<3 { target.wrappedValue.toggle(); scene.commit() }   // прогрев (invalidate → needsBuild → commit)
      let before = CellRegistry.bindings.count
      let allocs = MallocCounter.mallocs { target.wrappedValue.toggle(); scene.commit() }
      XCTAssertEqual(CellRegistry.bindings.count, before + 1, "пересобралась ровно одна ячейка")
      let t = median(30) { target.wrappedValue.toggle(); scene.commit() }
      print("partial rebuild 1 cell of 2k: \(t * 1000) ms, allocs \(allocs)")
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(t, 0.0005, "partial rebuild > 0.5 ms")
      #endif
      sem.signal()
    }
    sem.wait()
  }

  func testQuietCommitZeroMalloc() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      for i in 0..<3 { scene.setContent(BenchGrid(phase: Float(i))); scene.commit() }
      var published = true
      let quiet = MallocCounter.mallocs { published = scene.commit() }
      XCTAssertFalse(published)
      XCTAssertEqual(quiet, 0, "тихий commit с Element-деревом аллоцирует")
      sem.signal()
    }
    sem.wait()
  }
}
```

Замечание: `Task { @UIActor in … }` из XCTest-метода: `MallocCounter` считает только текущий тред — тред очереди `dev.blink.ui`, где и идёт `commit()`; семафор держит XCTest. `Task` внутри `scene.setContent` (`schedule()`) создаётся на том же треде — это аллокация (Task) и она попадает в счётчик `allocs` полного rebuild; в тихий commit — нет (setContent не зовётся).

- [ ] **Step 2: Replay-тест**

`Tests/BlinkTests/ReplayTests.swift`:

```swift
import Testing
@testable import Blink

/// Спек §12: скрипт входов → кадры → snapshot'ы; два прогона с нуля дают одинаковые ops.
private struct Row: View {
  var n: Int
  @State fileprivate var on = false
  var body: some View {
    HStack(spacing: 1) {
      ForEach(0..<n) { i in Rectangle(fill: RGBA(r: Float(i) / 10, g: on ? 1 : 0, b: 0)).flexGrow(1) }
    }.frame(height: 10)
  }
}
private struct Screen: View {
  var rows: [Int]
  var body: some View { VStack(spacing: 2) { ForEach(rows, id: \.self) { Row(n: $0) } } }
}

private struct Replay: Equatable {
  var ops: [[FrameSnapshot.Op]] = []
  var paints: [[PaintProps]] = []
}

@UIActor private func replay() -> Replay {
  let scene = Scene(viewport: SIMD2(64, 64))
  var out = Replay()
  var snap = FrameSnapshot()
  let script: [[Int]] = [[3, 5, 2], [5, 3, 2], [5, 3, 2, 7], [7, 2], [7, 2]]
  for (i, rows) in script.enumerated() {
    scene.setContent(Screen(rows: rows))
    if i == 3 {
      // мутация состояния второго ряда (id 2) вне body: invalidate → needsBuild → тот же commit пересобирает ряд
      let rowElements = scene.elements.children(of: scene.elements.children(of: scene.elements.children(of: scene.rootElement)[0])[0])
      let box = scene.elements.boxes[Int(rowElements[1])] as! ViewBox<Row>
      box.view.on = true
    }
    scene.commit()
    SnapshotBuilder.build(scene.tree, root: scene.root, viewport: scene.viewport, into: &snap)
    out.ops.append(Array(snap.ops)); out.paints.append(Array(snap.paint))
  }
  return out
}

@Test @UIActor func replayIsDeterministic() {
  let a = replay(), b = replay()
  #expect(a == b)
  #expect(a.ops[0].count == 10 && a.ops[3].count == 9)          // rect-op на ячейку: 3+5+2 и 7+2; frame/стеки без заливки op не дают
  #expect(a.ops[0].allSatisfy { $0.kind == .rect })
  #expect(a.paints[2].filter { $0.fill.g == 1 }.isEmpty)          // до мутации зелёных нет
  #expect(a.paints[3].filter { $0.fill.g == 1 }.count == 2)       // ряд id 2 (две ячейки) стал зелёным в том же кадре
  #expect(a.ops[4] == a.ops[3] && a.paints[4] == a.paints[3])     // повтор скрипта без изменений — тот же кадр
}
```

- [ ] **Step 3: `TEST` зелёный; `BENCH` печатает числа. Записать числа Mac Release в отчёт.**

- [ ] **Step 4: CMO**

`Package.swift`:

```swift
    .target(name: "Blink", resources: [.process("Render/Shaders.metal")],
            swiftSettings: [.unsafeFlags(["-cross-module-optimization"], .when(configuration: .release))]),
```

Прогнать `BENCH` ещё раз, записать числа до/после (ожидание: `declarative 2k` и `partial rebuild` заметно быстрее, потому что view объявлены в тест-модуле). Если разницы нет — флаг всё равно остаётся (демо — другой модуль).

- [ ] **Step 5: `TEST-IOS` зелёный** (0 malloc на симуляторе в Debug тоже).

- [ ] **Step 6: Commit** — `test: declarative benchmarks, replay determinism, cross-module optimization`

---

### Task 10: Демо: декларативная сетка, третья сцена, строка build в оверлее

**Files:**
- Create: `Demo/Sources/DeclarativeDemo.swift`
- Modify: `Demo/Sources/AppDelegate.swift`
- Не трогать: `TreeDemo.swift`, `StressScene.swift`, `project.yml`.

**Interfaces:**
- Consumes: `Scene.setContent/commit/stats/source/viewport`, `View`, `VStack/HStack/ForEach/Rectangle/frame/flexGrow`, `BlinkHostView.attach`, `FrameLoop.stop/stats`.
- Produces: `Grid: View` (зеркало `BenchGrid`), `DeclarativeDemo` (`nonisolated let scene`, `start()`, `stop()`), три сцены по двойному тапу: tree → declarative → stress.

- [ ] **Step 1: DeclarativeDemo.swift**

```swift
import Foundation   // sin
import QuartzCore   // CACurrentMediaTime
import Blink

/// Та же сетка 40×50, что TreeDemo, но через View (зеркало BenchGrid в DeclarativeBenchmark): каждый тик —
/// setContent с новой фазой → полный rebuild 4081 нод → layout → snapshot.
struct Grid: View {
  var phase: Float
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<40) { r in
        HStack(spacing: 2 + 2 * sin(phase * 2 + Float(r) * 0.3)) {
          ForEach(0..<50) { c in
            Rectangle(fill: RGBA(r: 0.3 + Float(c) / 100, g: 0.5, b: 0.2 + Float(r) / 80),
                      radii: c % 4 == 0 ? SIMD4(repeating: 3) : .zero)
              .flexGrow(1)
          }
        }
        .frame(height: 18)
      }
    }
  }
}

@UIActor final class DeclarativeDemo {
  nonisolated let scene: Scene
  private var task: Task<Void, Never>?
  private var t0: Double = 0

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1), root: .zstack)
  }

  func start() {
    guard task == nil else { return }
    t0 = CACurrentMediaTime()   // elapsed, не абсолютное время: см. TreeDemo
    // ponytail: тик по Task.sleep 4 мс, как в TreeDemo; setContent сам планирует commit, явный commit() здесь —
    // чтобы стадии попали в этот же тик (плановый commit потом находит чистое дерево и стоит ~0).
    task = Task { @UIActor [self] in
      while !Task.isCancelled {
        scene.setContent(Grid(phase: Float(CACurrentMediaTime() - t0)))
        scene.commit()
        try? await Task.sleep(for: .milliseconds(4), tolerance: .zero)
      }
    }
  }

  func stop() { task?.cancel(); task = nil }
}
```

- [ ] **Step 2: AppDelegate.swift** — заменить `DemoViewController` целиком:

```swift
/// Три сцены по двойному тапу: дерево 2k нод (императивно), та же сетка через View (4081 нод), 20k rect в DisplayList.
final class DemoViewController: UIViewController {
  private enum Mode: CaseIterable { case tree, declarative, stress }
  private var loop: FrameLoop?
  private var overlayTimer: Timer?
  private let stress = StressScene(count: 20_000)
  private let tree = TreeDemo(viewport: SIMD2(393, 852))
  private let decl = DeclarativeDemo(viewport: SIMD2(393, 852))
  private var mode = Mode.tree
  private let label = UILabel()

  isolated deinit {
    overlayTimer?.invalidate(); loop?.stop()
    let tree = tree, decl = decl
    Task { @UIActor in tree.stop(); decl.stop() }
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
    label.frame = CGRect(x: 8, y: view.safeAreaInsets.top + 8, width: 270, height: 92)
    let vp = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
    stress.viewport = vp
    let tree = tree, decl = decl
    Task { @UIActor in tree.scene.viewport = vp; decl.scene.viewport = vp }
  }

  @objc private func toggleScene() {
    let all = Mode.allCases
    mode = all[(all.firstIndex(of: mode)! + 1) % all.count]
    attachScene()
  }

  /// Новый FrameLoop на каждое переключение: FrameLoop не умеет start() после stop().
  private func attachScene() {
    loop?.stop()
    let tree = tree, decl = decl, mode = mode
    Task { @UIActor in
      if mode == .tree { tree.start() } else { tree.stop() }
      if mode == .declarative { decl.start() } else { decl.stop() }
    }
    let source: FrameSource = switch mode {
      case .tree: tree.scene.source
      case .declarative: decl.scene.source
      case .stress: stress
    }
    loop = try! (view as! BlinkHostView).attach(source)
  }

  private func refreshOverlay() {
    guard let r = loop?.stats else { return }
    let ms = { (s: Double) in s * 1000 }
    // fps — min(частота commit'ов, vsync): FrameLoop считает кадр только на новом поколении snapshot'а.
    // encode — один renderer.encode: DisplayListBuilder и BatchBuilder отрабатывают внутри nextFrame до t0.
    switch mode {
    case .tree:
      let u = tree.scene.stats
      label.text = String(format: " tree 2k  fps %.0f\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          r.fps, ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
    case .declarative:
      let u = decl.scene.stats
      label.text = String(format: " view 4k  fps %.0f\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          r.fps, ms(u.average(.build)), ms(u.p99(.build)), ms(u.average(.layout)), ms(u.p99(.layout)),
                          ms(u.average(.snapshot)), ms(u.p99(.snapshot)), ms(r.average(.encode)), ms(r.p99(.encode)))
    case .stress:
      label.text = String(format: " stress 20k  fps %.0f\n encode avg %.2f ms  p99 %.2f ms", r.fps, ms(r.average(.encode)), ms(r.p99(.encode)))
    }
  }
}
```

`AppDelegate` (класс `@main`) не меняется.

- [ ] **Step 3: Симулятор**

```bash
cd Demo && /opt/homebrew/bin/xcodegen generate && cd ..
xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet
xcrun simctl boot 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 2>/dev/null
xcrun simctl install 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app
xcrun simctl launch 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 dev.blink.BlinkDemo
```

Двойной тап (через `axe batch --tap-style physical`, как в подпроекте 2) → скриншот декларативной сцены: та же сетка, оверлей с пятью строками, начиная с `view 4k`.

- [ ] **Step 4: Устройство** (iPhone 16 Pro, Release; рецепт из памяти проекта: `-destination 'platform=iOS,id=00008140-001A390A1E28401C' DEVELOPMENT_TEAM=FZ2U2G8QLN CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates`, затем `xcrun devicectl device install app --device E63BE1DA-32F7-559A-AEBE-74F192A318B1 …` и `process launch`). Ожидание на декларативной сцене: fps 120, build ≤ 2 мс, build + layout + snapshot ≤ 4 мс. Числа читаются с экрана пользователем.

- [ ] **Step 5: Commit** — `feat: BlinkDemo declarative grid scene with build stage overlay`

---

## Проверка плана по спеку

| Требование | Где |
|---|---|
| §8 `View` с `associatedtype Body`, `@ViewBuilder body` | Task 3 |
| §8 примитивы через internal `PrimitiveView`, ноды напрямую | Tasks 3–4 (`leaf/container`) |
| §8 никаких `any View` на горячем пути, generic + специализация | решения 2, 11; Task 9 CMO |
| §8 `ElementStore` value-тип на массивах; элемент хранит тип view, @State, индекс ноды | Task 2 (`Element.typeID/node`, боксы) |
| §8 сравнение по типу и позиции; `ForEach` по id | Task 3 `match`, Task 6 |
| §8 `View: Equatable` → пропуск поддерева | Task 5 (`_isEqual`, тест `equatableViewSkipsBody…`) |
| §8 `@State` через handle в store | Task 5 (`StateBox`, решение 3) |
| §8 мутация → `needsBuild`, коалесцирование | Task 8 (`invalidate`, `schedule`) |
| §8 Environment v1: font, foreground color, layout direction | Task 7 |
| §2 реконсиляция чистая `(ElementStore, View) -> ElementStore` | `Reconciler` через inout, тесты без Scene (Tasks 3–7) |
| §3 UIActor за кадр: 1 применить state, 2 rebuild dirty, 3 layout, 5 snapshot | Task 8 `commit()` (4 — анимации, подпроект 6) |
| §12 signpost/оверлей стадии build | Task 8 `measure(.build)`, Task 10 оверлей |
| §12 unit-тесты reconciliation без Metal | Tasks 2–7 |
| §12 replay-тест | Task 9 |
| §12 assert 0 аллокаций на статичной сцене | Task 9 `testQuietCommitZeroMalloc` |
| §13.2 после 1–3 фреймворк пригоден для интерфейсов из прямоугольников | Task 10 демо |
