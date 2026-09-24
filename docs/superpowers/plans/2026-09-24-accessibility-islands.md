# Accessibility & Islands Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 7 спека (§11): accessibility сцены Blink — host view отдаёт элементы с подписью, traits и frame из snapshot'а, пересобирает их на main с throttle; UIKit-острова — аналог `UIViewRepresentable`: настоящие `UIView`, которые host кладёт на main по frames из snapshot'а, поверх Metal. Плюс седьмая сцена демо «form» (UITextField и UISwitch в ScrollView) и Maestro-флоу, которые читают дерево accessibility Blink.

**Architecture:** Accessibility собирается тем же чистым `SnapshotBuilder` в side-массив `FrameSnapshot.accessibility` — но только когда сцене её включили (host включает на первом запросе `accessibilityElements`). Элементы — тексты, цели тапа и ноды модификаторов `.accessibility*`; внутри элемента всё это — его части, `resolve` сливает их на main. Frame записи — в координатах её контейнера: сцены или контента `UIScrollView` зеркала, так что прокрутка не пересобирает элементы. Острова — лист `.island` с id в `IslandRegistry` (Mutex): UIActor пишет туда содержимое при реконсиляции, snapshot кладёт видимые острова в `FrameSnapshot.islands`, host на main создаёт/обновляет/кладёт `UIView` в контейнер. Всё, что main зеркалит UIKit'ом (скроллы, острова, accessibility), синхронизирует один наблюдатель `Scene.observeMirror`.

**Tech Stack:** Swift 6 (strict concurrency), Synchronization (`Mutex`, `Atomic`), UIKit (`UIAccessibilityElement`, `UIAccessibility`, `UIView`) только под `#if canImport(UIKit)`, Swift Testing, XCTest-бенчмарки с `MallocCounter`, xcodegen, Maestro 2.6 (симулятор).

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (разделы 3, 5, 8, 11, 12, 13.7). Подпроекты 1–6 в `main` (31779dd): `RenderTree`, `Layout`, `FrameSnapshot`/`SnapshotBuilder`, `SnapshotSource`, `FrameLoop`, `Scene`, `Reconciler`, `ElementStore`, модификаторы, жесты, `ScrollView`, `List`, анимации, `BlinkHostView` со скрытыми `UIScrollView`, бенчмарки, `MallocCounter`, демо с шестью сценами.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac. UIKit — только под `#if canImport(UIKit)` (`UIViewRepresentable`, зеркало в `BlinkHostView`, `HostAccessibility.swift`). Ядро — `AccessibilityProps`, записи snapshot'а, `resolve`, `_Island`, `IslandRegistry` — без UIKit и тестируется на Mac.
- Swift 6, strict concurrency. Общее состояние UIActor ↔ main: `IslandRegistry` — под `Mutex`, флаг «accessibility включена» и флаг «прыжок на main заведён» — `Atomic`. Новых `nonisolated(unsafe)` и `@unchecked Sendable` нет. Значение острова уходит на main как `Sendable` (замыкания `@UIActor` — Sendable по SE-0434; проверено `swiftc -swift-version 6 -typecheck`).
- Чистота (спек §2): `SnapshotBuilder.build` остаётся чистой — включённость accessibility это её вход; `FrameSnapshot.AccessibilityItem.resolve` — чистая.
- Аллокации: с выключенной accessibility прежние asserts не меняются — тихий `commit()` 0 malloc, `anim 2k paint` 0 allocs на кадр, кадр render-стороны «только offset» 0 malloc, `text 2k` warm render 0 allocs. С включённой accessibility тихий `commit()` — тоже 0 malloc (Task 6 assert).
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс, main ≤ 1 мс; пересборка accessibility на main — не чаще `AccessibilityTuning.rebuildInterval`. Asserts времени — только `#if os(iOS) && !targetEnvironment(simulator)`.
- Размеры: `Node` остаётся 28 байт (`NodeKind.island` — новый case того же `UInt8`), `MemoryLayout<PaintProps>.stride` остаётся 112. Accessibility модификатора — side-массив `RenderTree.accessibility` по `payload` ноды `.zstack`.
- Числа: `AccessibilityTuning.rebuildInterval = 0.1` с; разделитель подписей частей `", "`; id островов пропускают `0` и `UInt32.max`.
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`; `MAESTRO <scene> <flow>` = `SIM=3F6FAC20-AB7F-4176-9E6A-711D6A01F826; xcrun simctl boot $SIM 2>/dev/null; xcrun simctl install $SIM Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app && xcrun simctl launch --terminate-running-process $SIM dev.blink.BlinkDemo -BlinkScene <scene> && maestro --device $SIM test Demo/Maestro/<flow>`. `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. `MallocCounter` — только из XCTest и никогда внутри autoclosure `XCTAssert…`. `HostViewTests`/`HostScrollTests`/новые `Host*Tests` идут только в `TEST-IOS` (`platform=macOS` — без UIKit).
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях (`SnapshotBuilder`); SourceKit-диагностика устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Accessibility модификатора — в дереве.** `AccessibilityProps` (label, value, hint, traits, hidden) лежит в side-массиве `RenderTree.accessibility`; нода модификатора — `.zstack`, её `payload` — слот (как `texts` у `.text`). `setAccessibility(_:_:)` сравнивает и поднимает `paintGeneration` (snapshot без layout); `nil` снимает слот — нода прозрачна. Освобождение ноды возвращает слот.
2. **Элементы и части.** Элемент — текст (подпись — строка, trait `staticText`), цель тапа (`hitMask ∋ .tap`, trait `button`), нода модификатора. Внутри элемента те же ноды — его **части**: текст даёт подпись (без traits), цель тапа — `button`, модификатор — свои поля. Явная подпись ноды (элемента или части) заменяет подписи всего внутри неё: тексты её поддерева не пишутся, у вложенных модификаторов подпись снята, а traits, value и hint вложенных целей тапа и модификаторов остаются (`HStack { Text("Delete") }.accessibilityLabel("Remove").onTapGesture {}` — «Remove», кнопка). Модификаторы подряд сливаются в одну ноду (перегрузки на `_AccessibilityModifier`: поля — последнее заданное, traits — объединение), так что порядок в цепочке итога не меняет. `resolve` сливает части во владельца: пустая подпись владельца — подписи частей через `", "`; value и hint — первое непустое; traits — объединение. Скрытая нода (`hidden`) гасит поддерево для accessibility (рисуется и принимает касания как обычно). Картинки без подписи — не элементы. Culling — как у hit-op: по frame и текущему clip.
3. **Accessibility по запросу.** `SnapshotBuilder.build(…, accessibility:)` собирает записи только при `true`; `Scene.enableAccessibility()` (с любого потока) включает сборку навсегда и планирует commit, который пересобирает snapshot даже без изменений дерева. Host включает на первом запросе `accessibilityElements` — это VoiceOver, Voice Control, XCTest и Maestro. Без ассистивных технологий сцена не платит ничего. Frame записи — в координатах контейнера: сцены (host view) или контента `UIScrollView` скролла (`op + anchor − scrollFrame.origin`, та же формула, что `ScrollInfo.origin` вложенного скролла): UIKit сам учитывает `contentOffset`, прокрутка не двигает записи. ponytail: выключенный посреди сессии VoiceOver сборку не выключает.
4. **Контейнеры.** Скролл в accessibility — запись `.scroll`: на main это `BlinkScrollView` зеркала, его `accessibilityElements` — элементы его контента. Так VoiceOver сам докручивает `UIScrollView` до элемента в фокусе, а жест тремя пальцами листает страницу — новые строки List появляются после commit'а. ponytail: VoiceOver не переходит к строке List за пределами окна snapshot'а (окно + 2 экрана) без прокрутки — апгрейд: `accessibilityScroll` с догрузкой окна.
5. **Зеркало accessibility на main.** `BlinkHostView` пересобирает `UIAccessibilityElement`'ы по последнему snapshot'у не чаще раза в 0.1 с (отложенная пересборка догоняет). Объект элемента переиспользуется по (нода, контейнер) — фокус VoiceOver держится за объект; состав или порядок сменились — `UIAccessibility.post(.layoutChanged)`. Активация (двойной тап VoiceOver) — тап в центре элемента через hit-test сцены, как палец (`deliver(.tap, at:)`).
6. **Наблюдатель зеркала.** `Scene.observeScrolls` → `Scene.observeMirror`: зовётся, когда сменилась геометрия скроллов, острова кадра или содержимое островов в реестре, а пока accessibility включена — на каждый опубликованный snapshot. Host коалесцирует прыжок на main флагом `Atomic`: одна задача на пачку уведомлений. `syncMirror()` синхронизирует скроллы, острова и (с throttle) accessibility по одному прочитанному snapshot'у.
7. **Острова** (спек §5, §11). Протокол ядра `_Island: PrimitiveView, Sendable` (`@MainActor _makeView() -> AnyObject`, `_updateView(_:)`); на iOS `UIViewRepresentable` (`makeUIView()`, `updateUIView(_:)`) реализует его. Лист `NodeKind.island` заполняет constraints (как `.image`; размер — `.frame()`), `payload` — id острова. `IslandRegistry` сцены (`Mutex`): `IslandBox` элемента берёт id на создании, каждая реконсиляция кладёт новое содержимое (версия растёт), освобождение элемента удаляет запись. Snapshot кладёт видимые острова в `FrameSnapshot.islands` (id, контейнер, origin, size, opacity) — Metal их не рисует. Host на main: view создаётся, когда остров впервые попал в кадр, `_updateView` — когда версия выросла, view лежит в контейнере (host или `UIScrollView` — прокрутка двигает его сама), ушедший из кадра прячется с состоянием, удалённый из реестра снимается. Распознаватели host'а не берут касания внутри островов. Острова верхнего уровня лежат в host'е в порядке отрисовки snapshot'а. ponytail: острова всегда поверх Metal (спек), `.clipped()` их не режет, intrinsic size нет, во время анимации view может отстать от Metal на кадр, острова внутри одного скролла держат порядок первого появления.
8. **Демо**: седьмая сцена «form» — ScrollView с `UITextField` и дюжиной строк «текст + `UISwitch`» (острова), заголовок с trait `header`, счётчик включённых; сцена list получает trait `selected` у отмеченных строк и скрытую от VoiceOver галочку. Два Maestro-флоу читают дерево accessibility Blink: тапают переключатель по `accessibilityIdentifier`, печатают в поле, находят строки List по подписи и проверяют `selected`.

## Отложено (не в этом плане)

Dynamic Type (масштаб шрифтов по настройке); Reduce Motion для `withAnimation`; accessibility actions (adjustable, custom actions, escape) и rotor; догрузка окна List по навигации VoiceOver; accessibility сцен без ввода (`attach(_:)` без сцены); выключение сборки, когда VoiceOver выключили; intrinsic size островов (`sizeThatFits` на main); обрезка островов `.clipped()` и Metal поверх острова; Coordinator/контекст у `UIViewRepresentable`, `UIViewControllerRepresentable`; отступ под клавиатуру для полей ввода; синхронизация кадра острова с Metal во время анимации; активация элемента — тап в его центре (цель тапа не в центре широкого элемента промахнётся); UISwitch на iOS 26 рисуется 63×28 при рамке острова 51×31 — вместе с intrinsic size островов.

## File Structure

```
Sources/Blink/
  Tree/Accessibility.swift           AccessibilityTraits, AccessibilityProps, AccessibilityTuning, FrameSnapshot.AccessibilityItem (+ resolve)
  Tree/RenderTree.swift              (modify) accessibility side-массив, setAccessibility, NodeKind.island, makeIsland/setIsland, free
  Tree/Layout.swift                  (modify) .island
  Tree/FrameSnapshot.swift           (modify) accessibility, islands, build(accessibility:), containerOrigin
  Tree/Scene.swift                   (modify) enableAccessibility, observeMirror, islands, notifyMirror
  Render/SnapshotSource.swift        (modify) snapshot
  Render/HostView.swift              (modify) syncMirror, контейнер accessibility, острова, касания островов
  Render/HostAccessibility.swift     BlinkAccessibilityElement, AccessibilityTraits.uiKit, AccessibilityKey, rebuildAccessibility (iOS)
  View/AccessibilityModifiers.swift  _AccessibilityModifier, accessibilityLabel/Value/Hint/AddTraits/Element/Hidden
  View/Island.swift                  _Island, IslandRegistry, IslandBox, Reconciler.island
  View/UIViewRepresentable.swift     UIViewRepresentable (iOS)
  View/Reconciler.swift              (modify) islands
Tests/BlinkTests/
  AccessibilitySnapshotTests.swift, AccessibilityViewTests.swift, IslandTests.swift,
  HostTestSupport.swift (iOS), HostAccessibilityTests.swift (iOS), HostIslandTests.swift (iOS)
  ScrollViewTests.swift, HostScrollTests.swift (modify)
Tests/BlinkBenchmarks/
  ListBenchmark.swift                (modify) скролл с accessibility
Demo/Sources/
  FormDemo.swift                     TextFieldIsland, SwitchIsland, FormScreen, FormDemo
  ListDemo.swift, AppDelegate.swift  (modify)
Demo/Maestro/
  form-a11y.yaml, list-a11y.yaml
```

---

### Task 1: Accessibility в дереве и snapshot'е

**Files:**
- Create: `Sources/Blink/Tree/Accessibility.swift`
- Modify: `Sources/Blink/Tree/RenderTree.swift` (side-массив `accessibility`, `setAccessibility`, `free`, doc `Node.payload`)
- Modify: `Sources/Blink/Tree/FrameSnapshot.swift` (`accessibility`, `reset`, `build(…, accessibility:)`, `visit`, `visitScroll`, `containerOrigin`)
- Test: `Tests/BlinkTests/AccessibilitySnapshotTests.swift`

**Interfaces:**
- Consumes: `RenderTree` (`makeNode`, `makeText`, `makeScroll`, `makeList`, `setListWindow`, `setScrollOffset`, `layout`), `SnapshotBuilder.build`, `PaintProps.hitID/hitMask`, `GestureMask.tap`.
- Produces:
  - `struct AccessibilityTraits: OptionSet` — `.button, .header, .selected, .image, .staticText, .link`
  - `struct AccessibilityProps: Equatable, Sendable` — `label, value, hint: String`, `traits`, `hidden: Bool`; `init(label: = "", value: = "", hint: = "", traits: = [], hidden: = false)`
  - `enum AccessibilityTuning { static let rebuildInterval: Double = 0.1 }`
  - `FrameSnapshot.AccessibilityItem` — `kind: Kind (.element, .part, .scroll, .island)`, `node, owner, container, index: Int32`, `origin: SIMD2<Double>`, `size: SIMD2<Float>`, `props`; `static func resolve(_: ContiguousArray<AccessibilityItem>) -> [AccessibilityItem]`
  - `FrameSnapshot.accessibility: ContiguousArray<AccessibilityItem>`
  - `SnapshotBuilder.build(_:root:viewport:accessibility: Bool = false, into:)`
  - `RenderTree.accessibility: ContiguousArray<AccessibilityProps>`, `RenderTree.setAccessibility(_ i: Int32, _ p: AccessibilityProps?)`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/AccessibilitySnapshotTests.swift`:

```swift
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
  #expect(Item.resolve(s.accessibility).map(\.props) == [AccessibilityProps(label: "Hello", traits: .staticText),
                                                         AccessibilityProps(label: "OK", traits: .button)])
}

/// Нода модификатора: явная подпись побеждает части; value и hint — первое непустое; traits объединяются;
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
  #expect(s.accessibility.map(\.kind) == [.element, .part, .part])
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
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `AccessibilityProps`, `FrameSnapshot.accessibility`, `setAccessibility`, параметра `accessibility:` у `build`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Accessibility.swift`:

```swift
/// Роли и состояния элемента accessibility (решение 2 плана 7). На iOS host переводит их в UIAccessibilityTraits.
@frozen public struct AccessibilityTraits: OptionSet, Hashable, Sendable {
  public var rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }
  public static let button     = AccessibilityTraits(rawValue: 1)
  public static let header     = AccessibilityTraits(rawValue: 2)
  public static let selected   = AccessibilityTraits(rawValue: 4)
  public static let image      = AccessibilityTraits(rawValue: 8)
  public static let staticText = AccessibilityTraits(rawValue: 16)
  public static let link       = AccessibilityTraits(rawValue: 32)
}

/// Accessibility ноды модификатора (решение 1 плана 7): что ассистивные технологии узнают об элементе. Пустая строка —
/// не задано. hidden — поддерево для accessibility не существует (рисуется и принимает касания как обычно).
public struct AccessibilityProps: Equatable, Sendable {
  public var label: String
  public var value: String
  public var hint: String
  public var traits: AccessibilityTraits
  public var hidden: Bool
  public init(label: String = "", value: String = "", hint: String = "", traits: AccessibilityTraits = [],
              hidden: Bool = false) {
    self.label = label; self.value = value; self.hint = hint; self.traits = traits; self.hidden = hidden
  }
}

public enum AccessibilityTuning {
  /// Host пересобирает элементы accessibility на main не чаще раза в столько секунд (спек §11, решение 5 плана 7).
  public static let rebuildInterval: Double = 0.1
}

extension FrameSnapshot {
  /// Запись accessibility кадра (решения 2–4 плана 7) в pre-order обхода — это и порядок чтения VoiceOver.
  public struct AccessibilityItem: Equatable, Sendable {
    public enum Kind: UInt8, Sendable {
      /// Элемент: текст вне элемента, цель тапа, нода модификатора accessibility.
      case element
      /// Часть элемента `owner` (текст, цель тапа, модификатор внутри него): сливается во владельца в `resolve`.
      case part
      /// Контейнер: UIScrollView скролла `scrolls[index]`; записи его контента — с `container == index`.
      case scroll
      /// Остров с id `UInt32(bitPattern: index)`: его UIView.
      case island
    }
    public var kind: Kind
    /// Слот ноды — ключ, по которому main переиспользует объект элемента (фокус VoiceOver держится за объект).
    public var node: Int32
    /// .part: индекс владельца в `accessibility`; иначе −1.
    public var owner: Int32
    /// Индекс скролла в `scrolls`, в чьём контенте лежит запись; −1 — сцена (host view).
    public var container: Int32
    /// Левый верхний угол в координатах контейнера: сцены или контента UIScrollView (решение 3 плана 7).
    public var origin: SIMD2<Double>
    public var size: SIMD2<Float>
    /// .scroll: индекс в `scrolls`; .island: id острова; иначе −1.
    public var index: Int32
    public var props: AccessibilityProps

    /// Части — в своих владельцев (решение 2 плана 7): пустая подпись владельца собирается из подписей частей через
    /// ", "; value и hint — первое непустое (владелец, затем части по порядку); traits объединяются. Частей в ответе
    /// нет. Чистая; main зовёт её при пересборке элементов, не на каждом кадре.
    public static func resolve(_ items: ContiguousArray<AccessibilityItem>) -> [AccessibilityItem] {
      var out: [AccessibilityItem] = []
      var slot = [Int](repeating: -1, count: items.count)   // индекс записи-элемента в out
      var parts: [[String]] = []                             // подписи частей по индексу в out
      for (k, item) in items.enumerated() {
        guard item.kind == .part else {
          slot[k] = out.count
          out.append(item)
          parts.append([])
          continue
        }
        let o = slot[Int(item.owner)]
        guard o >= 0 else { continue }
        out[o].props.traits.formUnion(item.props.traits)
        if out[o].props.value.isEmpty { out[o].props.value = item.props.value }
        if out[o].props.hint.isEmpty { out[o].props.hint = item.props.hint }
        if !item.props.label.isEmpty { parts[o].append(item.props.label) }
      }
      for o in out.indices where out[o].props.label.isEmpty && !parts[o].isEmpty {
        out[o].props.label = parts[o].joined(separator: ", ")
      }
      return out
    }
  }
}
```

`Sources/Blink/Tree/RenderTree.swift`:

Doc у `Node.payload` заменить на:

```swift
  /// Данные ноды вне SoA-массивов: .text → индекс в tree.texts, .image → ImageID с флагом fit (Task 4/6), .scroll/.list →
  /// scrolls/lists, .zstack → accessibility модификатора (решение 1 плана 7); иначе none.
```

Хранимые свойства — рядом с `texts`/`freeTexts`:

```swift
  /// Side-массив accessibility модификаторов (решение 1 плана 7): нода .zstack ссылается через Node.payload.
  public internal(set) var accessibility: ContiguousArray<AccessibilityProps> = []
  var freeAccessibility: ContiguousArray<Int32> = []
```

Метод — после `setImage`:

```swift
  /// Accessibility модификатора (решение 1 плана 7) у ноды .zstack: слот в `accessibility` по payload, nil — снять (нода
  /// прозрачна). Пишет только если изменилось; меняет snapshot (paintGeneration), не layout.
  public mutating func setAccessibility(_ i: Int32, _ p: AccessibilityProps?) {
    let n = Int(i)
    precondition(nodes[n].kind == .zstack, "setAccessibility на ноде \(nodes[n].kind)")
    let slot = nodes[n].payload
    if let p {
      if slot == RenderTree.none {
        if let s = freeAccessibility.popLast() { accessibility[Int(s)] = p; nodes[n].payload = s }
        else { accessibility.append(p); nodes[n].payload = Int32(accessibility.count - 1) }
      } else {
        guard accessibility[Int(slot)] != p else { return }
        accessibility[Int(slot)] = p
      }
    } else {
      guard slot != RenderTree.none else { return }
      accessibility[Int(slot)] = AccessibilityProps()          // слот во free list не держит строки
      freeAccessibility.append(slot)
      nodes[n].payload = RenderTree.none
    }
    paintGeneration &+= 1
  }
```

В `free(_:)` — ветка в `switch nodes[n].kind` (рядом с `.list`):

```swift
      case .zstack:
        accessibility[Int(payload)] = AccessibilityProps()
        freeAccessibility.append(payload)
```

`Sources/Blink/Tree/FrameSnapshot.swift`:

Свойство — после `hits`:

```swift
  /// Accessibility кадра (решения 2–4 плана 7): пусто, пока сцене не включили accessibility.
  public internal(set) var accessibility: ContiguousArray<AccessibilityItem> = []
```

В `reset()` добавить `accessibility.removeAll(keepingCapacity: true)`.

`SnapshotBuilder` — doc `build` дополнить строкой «`accessibility` — собрать записи accessibility (решение 3 плана 7); выключено — ни записей, ни поиска.», `build`, `visit` и `visitScroll` заменить целиком, добавить `accessibility(…)`, `containerOrigin` и `noAccess`:

```swift
  public static func build(_ tree: RenderTree, root: Int32, viewport: SIMD2<Float>, accessibility: Bool = false,
                           into out: inout FrameSnapshot) {
    out.reset()
    out.viewport = viewport
    visit(tree, root, origin: .zero, opacity: 1, clip: Rect(origin: .zero, size: viewport), scroll: -1,
          access: accessibility ? -1 : noAccess, into: &out)
  }

  /// `access` у visit: −1 — записи accessibility свободны (элемент верхнего уровня), ≥ 0 — индекс владельца (части),
  /// noAccess — не писать (accessibility выключена или поддерево скрыто).
  private static let noAccess: Int32 = -2

  private static func visit(_ tree: RenderTree, _ i: Int32, origin: SIMD2<Float>, opacity: Float, clip: Rect,
                            scroll: Int32, access: Int32, into out: inout FrameSnapshot) {
    let n = Int(i)
    let p = tree.paint[n]
    let a = opacity * p.opacity
    if a <= 0 { return }
    // Смещение ноды (решение 3 плана 6): сдвигает её frame и через origin детей — всё поддерево; layout его не видит.
    let frame = tree.frames[n].offset(by: origin + tree.offsets[n])
    if p.hitID != 0, !p.hitMask.isEmpty, frame.intersects(clip) {
      out.ops.append(Op(kind: .hit, node: i, paint: Int32(out.hits.count), opacity: a, frame: frame))
      out.hits.append(FrameSnapshot.HitTarget(id: p.hitID, mask: p.hitMask))
    }
    // Accessibility (решение 2 плана 7): нода, ставшая элементом, — владелец записей своих детей.
    let access = access == noAccess ? noAccess
      : accessibility(tree, i, frame: frame, clip: clip, scroll: scroll, access: access, into: &out)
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
      visitScroll(tree, i, frame: frame, opacity: a, clip: clip, parent: scroll, access: access, into: &out)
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
      visit(tree, c, origin: frame.origin, opacity: a, clip: childClip, scroll: scroll, access: access, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    if p.clipsChildren { out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: childClip)) }
  }

  /// Запись accessibility ноды i (решение 2 плана 7) → `access` для её детей. Элемент — текст, цель тапа, нода
  /// модификатора; внутри элемента (access ≥ 0) они же — части владельца: текст без traits, цель тапа — `button`,
  /// модификатор — свои поля. Скрытая нода гасит поддерево. Скролл и остров пишут visitScroll и ветка .island.
  /// Culling — как у hit-op: запись только при пересечении frame с clip, иначе дети остаются при прежнем владельце.
  private static func accessibility(_ tree: RenderTree, _ i: Int32, frame: Rect, clip: Rect, scroll: Int32,
                                    access: Int32, into out: inout FrameSnapshot) -> Int32 {
    let n = Int(i)
    let node = tree.nodes[n]
    var props = AccessibilityProps()
    switch node.kind {
    case .text:
      guard node.payload != RenderTree.none else { return access }
      props.label = tree.texts[Int(node.payload)].props.string
      if props.label.isEmpty { return access }
      if access < 0 { props.traits = .staticText }
    case .zstack where node.payload != RenderTree.none:
      props = tree.accessibility[Int(node.payload)]
      if props.hidden { return noAccess }
    case .scroll, .list:
      return access
    default:
      let p = tree.paint[n]
      guard p.hitID != 0, p.hitMask.contains(.tap) else { return access }
      props.traits = .button
    }
    guard frame.intersects(clip) else { return access }
    let item = FrameSnapshot.AccessibilityItem(kind: access < 0 ? .element : .part, node: i, owner: access < 0 ? -1 : access,
                                              container: scroll,
                                              origin: containerOrigin(frame, scroll < 0 ? nil : out.scrolls[Int(scroll)]),
                                              size: frame.size, index: -1, props: props)
    out.accessibility.append(item)
    return access < 0 ? Int32(out.accessibility.count - 1) : access
  }

  /// Левый верхний угол frame в координатах контейнера на main (решение 3 плана 7): сцены (скролла нет) или контента
  /// UIScrollView скролла `s`, где contentOffset учитывает сам UIKit. Та же формула даёт ScrollInfo.origin вложенного
  /// скролла. Разность в Double: anchor у List доходит до ~10^6.
  private static func containerOrigin(_ frame: Rect, _ s: FrameSnapshot.ScrollInfo?) -> SIMD2<Double> {
    guard let s else { return SIMD2<Double>(frame.origin) }
    return SIMD2<Double>(frame.origin - s.frame.origin) + s.anchor
  }

  /// Scroll (решения 3, 4): clip по своему frame (всегда, флаг clipsChildren не нужен), pushScroll, дети — в
  /// op-пространстве скролла; culling — по видимой части контента под offset UIActor плюс snapshotOverscan экранов
  /// по main-оси. У List (единственный ребёнок .list) обходятся сразу строки: их frames — от base, он же anchor.
  /// Свободный для accessibility скролл — запись-контейнер .scroll (решение 4 плана 7).
  private static func visitScroll(_ tree: RenderTree, _ i: Int32, frame: Rect, opacity a: Float, clip: Rect,
                                  parent: Int32, access: Int32, into out: inout FrameSnapshot) {
    let n = Int(i)
    let viewport = clip.intersection(frame)
    if viewport.isEmpty { return }
    let sp = tree.scrolls[Int(tree.nodes[n].payload)]
    let m = Int(sp.axis.rawValue)
    let first = tree.nodes[n].firstChild
    let list = first != RenderTree.none && tree.nodes[Int(first)].kind == .list ? first : RenderTree.none
    var anchor = SIMD2<Double>.zero
    if list != RenderTree.none { anchor[m] = tree.lists[Int(tree.nodes[Int(list)].payload)].base }
    // ponytail: frame уже включает смещения предков, и origin вместе с ним. Анимируемое смещение вокруг ScrollView
    // меняет геометрию скролла каждый кадр — наблюдатель скроллов (зеркало UIScrollView на main) зовётся на каждом.
    // Апгрейд-путь: смещение предков в отдельном поле ScrollInfo вне sameGeometry, а зеркало двигать transform'ом.
    let origin = containerOrigin(frame, parent < 0 ? nil : out.scrolls[Int(parent)])
    let index = Int32(out.scrolls.count)
    out.scrolls.append(FrameSnapshot.ScrollInfo(id: sp.id, axis: sp.axis, parent: parent, frame: frame, origin: origin,
                                                contentSize: sp.contentSize, anchor: anchor, offset: sp.offset))
    if access == -1 {
      out.accessibility.append(FrameSnapshot.AccessibilityItem(kind: .scroll, node: i, owner: -1, container: parent,
                                                                origin: origin, size: frame.size, index: index,
                                                                props: AccessibilityProps()))
    }
    out.ops.append(Op(kind: .pushClip, node: i, paint: -1, opacity: a, frame: viewport))
    out.ops.append(Op(kind: .pushScroll, node: i, paint: index, opacity: a, frame: frame))
    var visible = viewport.offset(by: SIMD2<Float>(sp.offset - anchor))
    let pad = frame.size[m] * ScrollTuning.snapshotOverscan
    visible.origin[m] -= pad
    visible.size[m] += 2 * pad
    var c = list != RenderTree.none ? tree.nodes[Int(list)].firstChild : first
    while c != RenderTree.none {
      visit(tree, c, origin: frame.origin, opacity: a, clip: visible, scroll: index, access: access, into: &out)
      c = tree.nodes[Int(c)].nextSibling
    }
    out.ops.append(Op(kind: .popScroll, node: i, paint: index, opacity: a, frame: frame))
    out.ops.append(Op(kind: .popClip, node: i, paint: -1, opacity: a, frame: viewport))
  }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `AccessibilitySnapshotTests` и прежние `SnapshotTests`/`SnapshotScrollTests`/`ReplayTests` (accessibility по умолчанию выключена, op'ы не изменились).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Accessibility.swift Sources/Blink/Tree/RenderTree.swift Sources/Blink/Tree/FrameSnapshot.swift Tests/BlinkTests/AccessibilitySnapshotTests.swift
git commit -m "feat: accessibility в дереве и snapshot'е — элементы, части, контейнеры скроллов, resolve" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 2: Модификаторы accessibility, включение по запросу, наблюдатель зеркала

**Files:**
- Create: `Sources/Blink/View/AccessibilityModifiers.swift`
- Modify: `Sources/Blink/Tree/Scene.swift` (`accessibilityWanted`, `enableAccessibility`, `isAccessibilityEnabled`, `publishedAccessibility`, `commit`, `observeScrolls` → `observeMirror`, `notifyScrollsIfChanged` → `notifyMirror`)
- Modify: `Sources/Blink/Render/SnapshotSource.swift` (`snapshot`)
- Modify: `Sources/Blink/Render/HostView.swift` (вызов `observeMirror`, doc у `attach(scene:)`)
- Modify: `Tests/BlinkTests/ScrollViewTests.swift` (`observeScrolls` → `observeMirror`)
- Test: `Tests/BlinkTests/AccessibilityViewTests.swift`

**Interfaces:**
- Consumes: Task 1 — `AccessibilityProps`, `RenderTree.setAccessibility`, `SnapshotBuilder.build(…, accessibility:)`, `FrameSnapshot.AccessibilityItem.resolve`; `Reconciler.match/place/children/finish`.
- Produces:
  - `View.accessibilityLabel(_:)`, `accessibilityValue(_:)`, `accessibilityHint(_:)`, `accessibilityAddTraits(_:)`, `accessibilityElement()`, `accessibilityHidden(_: Bool = true)` → `_AccessibilityModifier<Self>`
  - `Scene.enableAccessibility()` (nonisolated), `Scene.isAccessibilityEnabled: Bool` (nonisolated)
  - `Scene.observeMirror(_: (@Sendable () -> Void)?)` вместо `observeScrolls`; в этой задаче зовётся на смену геометрии скроллов и на каждый опубликованный snapshot при включённой accessibility
  - `SnapshotSource.snapshot: FrameSnapshot` (public, с любого потока)

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/AccessibilityViewTests.swift`:

```swift
import Testing
import Synchronization
@testable import Blink

private final class Calls: Sendable {
  private let n = Mutex(0)
  func bump() { n.withLock { $0 += 1 } }
  var count: Int { n.withLock { $0 } }
}

private struct Profile: View {
  var name: String
  var body: some View {
    VStack {
      Text("Profile").accessibilityAddTraits(.header)
      HStack { Text(name); Text("online") }.accessibilityElement()
      Text("debug").accessibilityHidden()
      Text("visible").accessibilityHidden(false)
      Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}
        .accessibilityLabel("Close").accessibilityHint("Closes profile")
    }
  }
}

@UIActor private func resolved(_ scene: Scene) -> [AccessibilityProps] {
  FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility).map(\.props)
}

@Test @UIActor func modifiersDescribeElementsOnceAccessibilityIsEnabled() {
  let scene = Scene(viewport: SIMD2(200, 400))
  scene.setContent(Profile(name: "Ann"))
  scene.commit()
  #expect(scene.source.snapshot.accessibility.isEmpty && !scene.isAccessibilityEnabled)
  scene.enableAccessibility()
  #expect(scene.isAccessibilityEnabled)
  #expect(scene.commit())                                    // дерево то же, snapshot пересобран уже с accessibility
  #expect(resolved(scene) == [
    AccessibilityProps(label: "Profile", traits: .header),
    AccessibilityProps(label: "Ann, online"),
    AccessibilityProps(label: "visible", traits: .staticText),
    AccessibilityProps(label: "Close", hint: "Closes profile", traits: .button),
  ])
  #expect(!scene.commit())                                   // включение одноразовое: тихий commit тих
  scene.setContent(Profile(name: "Bob"))
  scene.commit()
  #expect(resolved(scene)[1].label == "Bob, online")
}

@Test @UIActor func enablingAccessibilitySchedulesACommit() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Text("Hi"))
  scene.commit()
  scene.enableAccessibility()
  for _ in 0..<200 where scene.source.snapshot.accessibility.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
  #expect(resolved(scene) == [AccessibilityProps(label: "Hi", traits: .staticText)])
}

@Test @UIActor func mirrorObserverFiresOnEveryPublishWhileAccessibilityIsOn() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let calls = Calls()
  scene.observeMirror { calls.bump() }
  scene.setContent(Text("a")); scene.commit()
  #expect(calls.count == 0)                                  // ни скроллов, ни accessibility
  scene.enableAccessibility(); scene.commit()
  #expect(calls.count == 1)
  scene.setContent(Text("b")); scene.commit()
  #expect(calls.count == 2)
  #expect(!scene.commit() && calls.count == 2)               // тихий commit наблюдателя не зовёт
}
```

`Tests/BlinkTests/ScrollViewTests.swift` — в `scrollObserverFiresOnGeometryChangesOnly` заменить `scene.observeScrolls { calls.bump() }` на `scene.observeMirror { calls.bump() }`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `accessibilityLabel`, `enableAccessibility`, `observeMirror`, `SnapshotSource.snapshot`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/AccessibilityModifiers.swift`:

```swift
/// Модификатор accessibility (решение 1 плана 7): нода .zstack с AccessibilityProps. Не скрытая — элемент, который
/// собирает поддерево: тексты и цели тапа внутри — его части, подпись из них, если своей нет (решение 2). Несколько
/// модификаторов подряд — вложенные ноды: внешняя — элемент, внутренние — части, итог тот же, что у одного модификатора
/// со всеми полями. nil — нода прозрачна для accessibility. Обёртка .zstack — как у opacity/offset: tight-constraints
/// родителя ребёнку приходят ослабленными, и он встаёт в top-leading угол.
public struct _AccessibilityModifier<Content: View>: PrimitiveView {
  let props: AccessibilityProps?
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setAccessibility(n, view.props)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  public func accessibilityLabel(_ label: String) -> _AccessibilityModifier<Self> {
    .init(props: AccessibilityProps(label: label), content: self)
  }
  public func accessibilityValue(_ value: String) -> _AccessibilityModifier<Self> {
    .init(props: AccessibilityProps(value: value), content: self)
  }
  public func accessibilityHint(_ hint: String) -> _AccessibilityModifier<Self> {
    .init(props: AccessibilityProps(hint: hint), content: self)
  }
  public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> _AccessibilityModifier<Self> {
    .init(props: AccessibilityProps(traits: traits), content: self)
  }
  /// Поддерево — один элемент с подписью из текстов внутри (как `.accessibilityElement(children: .combine)` у SwiftUI).
  public func accessibilityElement() -> _AccessibilityModifier<Self> { .init(props: AccessibilityProps(), content: self) }
  /// Поддерево не видно ассистивным технологиям; false — модификатор ничего не делает.
  public func accessibilityHidden(_ hidden: Bool = true) -> _AccessibilityModifier<Self> {
    .init(props: hidden ? AccessibilityProps(hidden: true) : nil, content: self)
  }
}
```

`Sources/Blink/Render/SnapshotSource.swift` — после `hitTest`:

```swift
  /// Последний опубликованный snapshot (main: зеркало островов и accessibility, решения 5–7 плана 7). Копия — retain буферов.
  public var snapshot: FrameSnapshot { latest.withLock { $0 } }
```

`Sources/Blink/Tree/Scene.swift`:

`scrollObserver` переименовать в `mirrorObserver`; рядом с ним добавить:

```swift
  /// Accessibility нужна (решение 3 плана 7): host включает на первом запросе дерева accessibility. Выключена — snapshot
  /// её не собирает, и сцена без ассистивных технологий не платит ничего. ponytail: не выключается.
  private nonisolated let accessibilityWanted = Atomic<Bool>(false)
  /// С accessibility ли собран опубликованный snapshot.
  private var publishedAccessibility = false
```

`observeScrolls` заменить на:

```swift
  /// Кого звать, когда устарело то, что main зеркалит UIKit'ом (решение 6 плана 7): геометрия скроллов (появились,
  /// исчезли, переехали, сменили размер контента), острова, а пока accessibility включена — любой новый snapshot.
  /// Зовётся на UIActor из commit; прыжок на main и его коалесцирование — забота наблюдателя.
  public nonisolated func observeMirror(_ f: (@Sendable () -> Void)?) { mirrorObserver.withLock { $0 = f } }

  public nonisolated var isAccessibilityEnabled: Bool { accessibilityWanted.load(ordering: .relaxed) }

  /// С любого потока (host на main, решение 3 плана 7): собирать accessibility в snapshot. Первый вызов планирует
  /// commit — он пересоберёт snapshot, даже если дерево не менялось.
  public nonisolated func enableAccessibility() {
    guard !accessibilityWanted.exchange(true, ordering: .relaxed) else { return }
    Task { @UIActor [self] in commit() }
  }
```

`notifyScrollsIfChanged` заменить на:

```swift
  /// После publish: зеркало на main устарело (решение 6 плана 7) — позвать наблюдателя вне замка. Копия скроллов — не
  /// делить буфер с `back`, иначе следующий reset аллоцирует.
  private func notifyMirror() {
    var changed = publishedAccessibility
    if !FrameSnapshot.ScrollInfo.sameGeometry(back.scrolls, notifiedScrolls) {
      notifiedScrolls.removeAll(keepingCapacity: true)
      notifiedScrolls.append(contentsOf: back.scrolls)
      changed = true
    }
    if changed { mirrorObserver.withLock { $0 }?() }
  }
```

В `commit()`: первой строкой после `defer` — `let accessibility = accessibilityWanted.load(ordering: .relaxed)`; проверку перед snapshot'ом, сборку и хвост заменить на:

```swift
    guard laidOut || tree.paintGeneration != publishedPaint || accessibility != publishedAccessibility else { return false }
    measure(.snapshot) {
      SnapshotBuilder.build(tree, root: root, viewport: viewport, accessibility: accessibility, into: &back)
      generation &+= 1
      back.generation = generation
    }
    publishedPaint = tree.paintGeneration
    publishedAccessibility = accessibility
    source.publish(back)
    // После publish, не раньше: пока опубликованный snapshot ещё ссылается на скролл, render thread вправе
    // упасть на его старое смещение из ScrollOffsets при смене version; после publish — уже не ссылается.
    dropFreedScrolls()
    notifyMirror()
```

(остальное — `swap(&front, &back)`, `return true` и ponytail-комментарий — как было). Doc над `notifiedScrolls` — «Геометрия скроллов, о которой уже сообщили наблюдателю зеркала (решение 9 плана 5, решение 6 плана 7).»

`Sources/Blink/Render/HostView.swift` — в `attach(scene:)` `scene.observeScrolls { … }` → `scene.observeMirror { … }` (тело прежнее), в `detachScene` — `scene?.observeMirror(nil)`; в doc `attach(scene:)` «наблюдателя скроллов (`observeScrolls`)» → «наблюдателя зеркала (`observeMirror`)».

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `AccessibilityViewTests` и `scrollObserverFiresOnGeometryChangesOnly`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/AccessibilityModifiers.swift Sources/Blink/Tree/Scene.swift Sources/Blink/Render/SnapshotSource.swift Sources/Blink/Render/HostView.swift Tests/BlinkTests/ScrollViewTests.swift Tests/BlinkTests/AccessibilityViewTests.swift
git commit -m "feat: модификаторы accessibility, включение по запросу, наблюдатель зеркала" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 3: Зеркало accessibility в `BlinkHostView`

**Files:**
- Create: `Sources/Blink/Render/HostAccessibility.swift`
- Modify: `Sources/Blink/Render/HostView.swift` (хранимые свойства accessibility, `MirrorFlag`, `attach(scene:)`, `detachScene`, `syncMirror`, `syncScrollViews(_:)`, `accessibilityElements`, `deliver` → `Bool`)
- Create: `Tests/BlinkTests/HostTestSupport.swift`
- Modify: `Tests/BlinkTests/HostScrollTests.swift` (удалить приватные `eventually` и `host` — они переезжают в `HostTestSupport.swift`)
- Test: `Tests/BlinkTests/HostAccessibilityTests.swift`

**Interfaces:**
- Consumes: Task 1 — `FrameSnapshot.AccessibilityItem` (+ `resolve`), `AccessibilityTraits`, `AccessibilityTuning.rebuildInterval`; Task 2 — `Scene.observeMirror`, `enableAccessibility`, `isAccessibilityEnabled`, `SnapshotSource.snapshot`; `BlinkHostView.scrollViews`, `deliver`.
- Produces:
  - `BlinkHostView.accessibilityElements` — элементы верхнего уровня и `BlinkScrollView`'ы в порядке чтения; первый запрос зовёт `scene.enableAccessibility()`
  - `BlinkScrollView.accessibilityElements` — элементы его контента
  - `BlinkHostView.syncMirror()` (internal): скроллы + accessibility по одному snapshot'у; Task 5 добавит острова
  - `BlinkHostView.rebuildAccessibility(_: FrameSnapshot)` (internal), `BlinkAccessibilityElement`, `AccessibilityKey`, `AccessibilityTraits.uiKit`
  - `@discardableResult func deliver(_:at:) -> Bool` — нашлась ли цель
  - тест-хелперы (iOS): `eventually(_: @escaping @UIActor () -> Bool)`, `eventuallyOnMain(_: () -> Bool)`, `host(size:_:)`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/HostTestSupport.swift` (приватные `eventually` и `host` удалить из `HostScrollTests.swift` — их вызовы там остаются, теперь на эти):

```swift
#if canImport(UIKit)
import UIKit
@testable import Blink

/// Ждёт (≤ 1 с), пока условие на UIActor не станет истинным: commit'ы из scrollDidChange и события из dispatch
/// приходят Task'ами.
func eventually(_ cond: @escaping @UIActor () -> Bool) async -> Bool {
  for _ in 0..<200 {
    if await Task(operation: { @UIActor in cond() }).value { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return false
}

/// То же для условия на main: зеркало UIKit обновляется прыжком на main после commit'а.
@MainActor func eventuallyOnMain(_ cond: () -> Bool) async -> Bool {
  for _ in 0..<200 {
    if cond() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return false
}

/// Контент строится внутри замыкания на UIActor: view-значение, созданное на main, в Swift 6 туда не передать.
/// Сцену вызывающий держит сам (`BlinkHostView.scene` слабый).
@MainActor
func host(size: SIMD2<Float> = SIMD2(100, 100), _ content: @escaping @UIActor @Sendable (Scene) -> Void) async throws
  -> (BlinkHostView, Scene, FrameLoop) {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: CGFloat(size.x), height: CGFloat(size.y)))
  let scene = Scene(viewport: size)
  await Task { @UIActor in content(scene); scene.commit() }.value
  let loop = try view.attach(scene: scene)
  return (view, scene, loop)
}
#endif
```

`Tests/BlinkTests/HostAccessibilityTests.swift`:

```swift
#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@UIActor private final class TapLog {
  var count = 0
  nonisolated init() {}
}

private struct Panel: View {
  let taps: TapLog
  var body: some View {
    VStack {
      Text("Title").accessibilityAddTraits(.header)
      Rectangle(fill: .white).frame(width: 60, height: 30).onTapGesture { taps.count += 1 }.accessibilityLabel("Go")
      ScrollView { ForEach(0..<30) { i in Text("row \(i)").frame(height: 20) } }.frame(height: 40)
    }
  }
}

@MainActor
@Test func hostExposesSceneElementsAfterTheFirstQuery() async throws {
  let taps = TapLog()
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Panel(taps: taps)) }
  defer { loop.stop() }
  #expect(view.accessibilityElements?.isEmpty == true)                  // первый запрос включает сборку…
  #expect(scene.isAccessibilityEnabled)
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 3 })   // …и после commit'а элементы есть
  let els = view.accessibilityElements ?? []
  let title = try #require(els[0] as? UIAccessibilityElement)
  #expect(title.accessibilityLabel == "Title" && title.accessibilityTraits == .header)
  let go = try #require(els[1] as? UIAccessibilityElement)
  #expect(go.accessibilityLabel == "Go" && go.accessibilityTraits == .button)
  #expect(go.accessibilityFrameInContainerSpace.size == CGSize(width: 60, height: 30))
  let sv = try #require(els[2] as? BlinkScrollView)
  let rows = sv.accessibilityElements ?? []
  #expect(rows.count >= 2 && (rows[0] as? UIAccessibilityElement)?.accessibilityLabel == "row 0")
  let second = try #require((rows[1] as? UIAccessibilityElement)?.accessibilityFrameInContainerSpace)
  #expect(second.minY >= 20 && second.minY < 40)                       // координаты контента скролла
  #expect(go.accessibilityActivate())                                  // двойной тап VoiceOver — тап сцены
  #expect(await eventually { taps.count == 1 })
}

@MainActor
@Test func elementObjectsSurviveRebuilds() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Text("One")) }
  defer { loop.stop() }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { (view.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "One" })
  let first = view.accessibilityElements?.first as AnyObject?
  await Task { @UIActor in scene.setContent(Text("Two")) }.value
  #expect(await eventuallyOnMain { (view.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "Two" })
  #expect(view.accessibilityElements?.first as AnyObject? === first)   // тот же объект: фокус VoiceOver не прыгает
}
#endif
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST-IOS`
Expected: FAIL — `HostScrollTests` не компилируется, пока из него не убраны приватные `eventually`/`host` (двусмысленность с `HostTestSupport`); после этого `hostExposesSceneElementsAfterTheFirstQuery` и `elementObjectsSurviveRebuilds` падают: у host'а `accessibilityElements == nil`, сборка accessibility у сцены не включается.

- [ ] **Step 3: Implement**

`Sources/Blink/Render/HostAccessibility.swift`:

```swift
#if canImport(UIKit)
import UIKit

/// Элемент accessibility одной ноды (решение 5 плана 7). Frame — в пространстве контейнера (host или контент
/// UIScrollView): прокрутку UIKit учитывает сам, элемент от неё не пересобирается. Активация (двойной тап VoiceOver) —
/// тап в центре через hit-test сцены, как палец.
final class BlinkAccessibilityElement: UIAccessibilityElement {
  weak var host: BlinkHostView?

  func apply(_ item: FrameSnapshot.AccessibilityItem) {
    let p = item.props
    accessibilityLabel = p.label.isEmpty ? nil : p.label
    accessibilityValue = p.value.isEmpty ? nil : p.value
    accessibilityHint = p.hint.isEmpty ? nil : p.hint
    accessibilityTraits = p.traits.uiKit
    accessibilityFrameInContainerSpace = CGRect(x: item.origin.x, y: item.origin.y,
                                                width: CGFloat(item.size.x), height: CGFloat(item.size.y))
  }

  override func accessibilityActivate() -> Bool {
    guard let host, let container = accessibilityContainer as? UIView else { return false }
    let f = accessibilityFrameInContainerSpace
    return host.deliver(.tap, at: container.convert(CGPoint(x: f.midX, y: f.midY), to: host))
  }
}

/// Ключ переиспользования элемента: нода и контейнер (переезд в другой скролл — новый объект).
struct AccessibilityKey: Hashable {
  let node: Int32
  let container: ObjectIdentifier
}

extension AccessibilityTraits {
  /// В UIKit (решение 2 плана 7).
  var uiKit: UIAccessibilityTraits {
    var t = UIAccessibilityTraits()
    if contains(.button) { t.insert(.button) }
    if contains(.header) { t.insert(.header) }
    if contains(.selected) { t.insert(.selected) }
    if contains(.image) { t.insert(.image) }
    if contains(.staticText) { t.insert(.staticText) }
    if contains(.link) { t.insert(.link) }
    return t
  }
}

extension BlinkHostView {
  /// Main: элементы accessibility по snapshot'у s (решения 4, 5 плана 7) — по контейнерам: host (`hostElements`) и
  /// UIScrollView скроллов (`accessibilityElements`). Запись в скролле, которого нет в зеркале, пропускается (её frame —
  /// в координатах чужого контейнера). Объекты элементов переиспользуются по (нода, контейнер). Сменились состав или
  /// порядок — layoutChanged: VoiceOver перечитает дерево.
  func rebuildAccessibility(_ s: FrameSnapshot) {
    var lists: [Int32: [Any]] = [:]
    var cache: [AccessibilityKey: BlinkAccessibilityElement] = [:]
    var order: [ObjectIdentifier] = []
    for item in FrameSnapshot.AccessibilityItem.resolve(s.accessibility) {
      let container: UIView
      if item.container < 0 { container = self }
      else if let v = scrollViews[s.scrolls[Int(item.container)].id] { container = v }
      else { continue }
      let entry: AnyObject
      switch item.kind {
      case .element:
        let key = AccessibilityKey(node: item.node, container: ObjectIdentifier(container))
        let e = accessibilityCache[key] ?? BlinkAccessibilityElement(accessibilityContainer: container)
        e.host = self
        e.apply(item)
        cache[key] = e
        entry = e
      case .scroll:
        guard let v = scrollViews[s.scrolls[Int(item.index)].id] else { continue }
        entry = v
      case .island, .part:
        continue                                             // острова — Task 5; частей после resolve нет
      }
      lists[item.container, default: []].append(entry)
      order.append(ObjectIdentifier(entry))
    }
    accessibilityCache = cache
    hostElements = lists[-1] ?? []
    for (k, info) in s.scrolls.enumerated() { scrollViews[info.id]?.accessibilityElements = lists[Int32(k)] ?? [] }
    if order != accessibilityOrder {
      accessibilityOrder = order
      UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }
  }
}
#endif
```

`Sources/Blink/Render/HostView.swift`:

`import Synchronization` к импортам. Хранимые свойства — после `longPress`:

```swift
  /// Прыжок на main от наблюдателя зеркала уже заведён (решение 6 плана 7): с включённой accessibility или идущей
  /// анимацией острова commit зовёт наблюдателя каждый кадр — задача на main одна на пачку.
  private let mirrorPending = MirrorFlag()
  /// Accessibility (решение 5 плана 7): элементы верхнего уровня, объекты элементов по (нода, контейнер) — фокус
  /// VoiceOver держится за объект, — порядок прошлой пересборки (сменился — layoutChanged). Пишет rebuildAccessibility.
  var hostElements: [Any] = []
  var accessibilityCache: [AccessibilityKey: BlinkAccessibilityElement] = [:]
  var accessibilityOrder: [ObjectIdentifier] = []
  /// CACurrentMediaTime последней пересборки accessibility и флаг отложенной (throttle, решение 5 плана 7).
  private var accessibilityBuilt = -Double.infinity
  private var accessibilityDeferred = false
```

`attach(scene:)` заменить на:

```swift
  public func attach(scene: Scene) throws -> FrameLoop {
    let loop = try attach(scene.source)
    self.scene = scene
    let flag = mirrorPending
    scene.observeMirror { [weak self] in
      guard !flag.pending.exchange(true, ordering: .acquiringAndReleasing) else { return }
      Task { @MainActor [weak self] in
        flag.pending.store(false, ordering: .releasing)
        self?.syncMirror()
      }
    }
    installGestures()
    syncMirror()
    if UIAccessibility.isVoiceOverRunning { scene.enableAccessibility() }
    return loop
  }
```

В `detachScene()` после `scrollViews.removeAll()`:

```swift
    hostElements = []
    accessibilityCache = [:]
    accessibilityOrder = []
```

Перед `// MARK: - Скроллы (решение 9)`:

```swift
  // MARK: - Зеркало (решения 5, 6 плана 7)

  /// Main: привести UIKit-зеркало к последнему snapshot'у — скроллы и (не чаще AccessibilityTuning.rebuildInterval,
  /// отложенная пересборка догоняет) accessibility. Snapshot читается один раз: индексы скроллов в записях
  /// accessibility — из него же. internal: тесты зовут напрямую.
  func syncMirror() {
    guard let scene else { return }
    let s = scene.source.snapshot
    syncScrollViews(s.scrolls)
    guard scene.isAccessibilityEnabled else { return }
    let wait = accessibilityBuilt + AccessibilityTuning.rebuildInterval - CACurrentMediaTime()
    if wait > 0 {
      guard !accessibilityDeferred else { return }
      accessibilityDeferred = true
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(wait))
        self?.accessibilityDeferred = false
        self?.syncMirror()
      }
      return
    }
    accessibilityBuilt = CACurrentMediaTime()
    rebuildAccessibility(s)
  }

  /// Accessibility сцены (спек §11): элементы верхнего уровня и скроллы-контейнеры в порядке чтения. Запрос включает
  /// сборку accessibility у сцены (решение 3 плана 7): до первой пересборки список пуст, после неё host постит
  /// layoutChanged. Без сцены — как у UIView.
  open override var accessibilityElements: [Any]? {
    get {
      guard let scene else { return super.accessibilityElements }
      scene.enableAccessibility()
      return hostElements
    }
    set { super.accessibilityElements = newValue }
  }
```

`syncScrollViews()` — сигнатура и первые строки:

```swift
  func syncScrollViews(_ infos: ContiguousArray<FrameSnapshot.ScrollInfo>? = nil) {
    guard let scene else { return }
    let infos = infos ?? scene.source.scrolls
```

(дальше тело прежнее). `deliver` заменить на:

```swift
  /// Hit-test по последнему snapshot'у и текущим смещениям → событие на UIActor; false — цели нет. internal: тесты и
  /// активация элемента accessibility зовут напрямую.
  @discardableResult
  func deliver(_ kind: GestureEvent.Kind, at p: CGPoint) -> Bool {
    guard let scene else { return false }
    let q = SIMD2(Float(p.x), Float(p.y))
    guard let id = scene.source.hitTest(q, mask: kind.mask) else { return false }
    scene.dispatch(GestureEvent(kind: kind, target: id, location: q))
    return true
  }
```

В конец файла, перед `#endif`:

```swift
/// Флаг «прыжок на main заведён» (решение 6 плана 7): отдельный объект, чтобы наблюдатель на UIActor не брал сильную
/// ссылку на view (её освобождение не с main).
private final class MirrorFlag: Sendable {
  let pending = Atomic<Bool>(false)
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `HostAccessibilityTests` и прежние `HostScrollTests`/`HostViewTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Render/HostAccessibility.swift Sources/Blink/Render/HostView.swift Tests/BlinkTests/HostTestSupport.swift Tests/BlinkTests/HostScrollTests.swift Tests/BlinkTests/HostAccessibilityTests.swift
git commit -m "feat: зеркало accessibility в host view — элементы по контейнерам, throttle, активация тапом" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 4: Острова — ядро

**Files:**
- Create: `Sources/Blink/View/Island.swift`
- Modify: `Sources/Blink/Tree/RenderTree.swift` (`NodeKind.island`, `makeIsland`, `setIsland`, doc `Node.payload`)
- Modify: `Sources/Blink/Tree/Layout.swift` (`.island`)
- Modify: `Sources/Blink/Tree/FrameSnapshot.swift` (`IslandItem`, `islands`, `reset`, ветка `.island` в `visit`)
- Modify: `Sources/Blink/View/Reconciler.swift` (`islands`)
- Modify: `Sources/Blink/Tree/Scene.swift` (`islands`, `withReconciler`, `notifyMirror(published:)`, ранний выход `commit`)
- Test: `Tests/BlinkTests/IslandTests.swift`

**Interfaces:**
- Consumes: Task 1 — `containerOrigin`, `FrameSnapshot.AccessibilityItem(.island)`; Task 2 — `observeMirror`, `notifyMirror`; `Reconciler.match/place/finish`, `ElementBox.willFree`.
- Produces:
  - `protocol _Island: PrimitiveView, Sendable` — `@MainActor func _makeView() -> AnyObject`, `@MainActor func _updateView(_ view: AnyObject)`
  - `final class IslandRegistry: Sendable` — `func entry(_ id: UInt32) -> Entry?` (`Entry.content: any _Island`, `Entry.version: UInt64`), `var version: UInt64`; internal `add(_:) -> UInt32`, `update(_:_:)`, `remove(_:)`
  - `Scene.islands: IslandRegistry` (nonisolated)
  - `NodeKind.island`; `RenderTree.makeIsland(id:)`, `setIsland(_:id:)`
  - `FrameSnapshot.IslandItem` (`id: UInt32`, `container: Int32`, `origin: SIMD2<Double>`, `size: SIMD2<Float>`, `opacity: Float`), `FrameSnapshot.islands`
  - `observeMirror` зовётся ещё и на смену `islands` кадра и версии реестра (даже без нового snapshot'а)

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/IslandTests.swift`:

```swift
import Testing
import Synchronization
@testable import Blink

/// Остров без UIKit: на Mac его view — простой объект; реконсиляция и snapshot от UIKit не зависят.
private struct Probe: _Island {
  let tag: Int
  @MainActor func _makeView() -> AnyObject { ProbeView(tag) }
  @MainActor func _updateView(_ view: AnyObject) { (view as! ProbeView).tag = tag }
}

@MainActor private final class ProbeView {
  var tag: Int
  init(_ t: Int) { tag = t }
}

private final class Calls: Sendable {
  private let n = Mutex(0)
  func bump() { n.withLock { $0 += 1 } }
  var count: Int { n.withLock { $0 } }
}

private struct Screen: View {
  var tag: Int
  var show = true
  var body: some View {
    VStack {
      Rectangle(fill: .white).frame(height: 30)
      if show { Probe(tag: tag).frame(width: 50, height: 20) }
    }
  }
}

private struct Feed: View {
  var body: some View { ScrollView { ForEach(0..<50) { i in Probe(tag: i).frame(height: 40) } } }
}

@Test @UIActor func islandLeafRegistersContentAndLandsInSnapshot() throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Screen(tag: 1))
  scene.commit()
  let s = scene.source.snapshot
  #expect(s.islands.count == 1)
  let item = s.islands[0]
  #expect(item.container == -1 && item.size == SIMD2(50, 20) && item.origin.y == 30 && item.opacity == 1)
  let node = try #require(scene.tree.nodes.firstIndex { $0.kind == .island })
  #expect(UInt32(bitPattern: scene.tree.nodes[node].payload) == item.id)
  #expect((scene.islands.entry(item.id)?.content as? Probe)?.tag == 1)
  #expect(!s.ops.contains { $0.node == Int32(node) })                  // Metal остров не рисует
}

@Test @UIActor func contentUpdateNotifiesTheMirrorWithoutANewSnapshot() throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  let calls = Calls()
  scene.observeMirror { calls.bump() }
  scene.setContent(Screen(tag: 1)); scene.commit()
  #expect(calls.count == 1)                                             // остров появился
  let id = scene.source.snapshot.islands[0].id
  let v1 = try #require(scene.islands.entry(id)).version
  scene.setContent(Screen(tag: 2))
  #expect(!scene.commit())                                              // дерево то же — snapshot не пересобран…
  #expect(calls.count == 2)                                             // …но main обязан позвать _updateView
  let e = try #require(scene.islands.entry(id))
  #expect(e.version > v1 && (e.content as? Probe)?.tag == 2)
  #expect(!scene.commit() && calls.count == 2)
}

@Test @UIActor func removingTheIslandDropsItFromTheRegistry() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Screen(tag: 1)); scene.commit()
  let id = scene.source.snapshot.islands[0].id
  scene.setContent(Screen(tag: 1, show: false)); scene.commit()
  #expect(scene.islands.entry(id) == nil && scene.source.snapshot.islands.isEmpty)
}

/// Видимо [0, 100) плюс по 2 экрана запаса: [−200, 300) — строки 0…7; при смещении 1000 — [800, 1300), строки 20…32.
@Test @UIActor func islandsInsideAScrollUseContentCoordinatesAndAreCulled() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Feed()); scene.commit()
  let s = scene.source.snapshot
  #expect(s.islands.count == 8 && s.islands.allSatisfy { $0.container == 0 })
  #expect(s.islands.map(\.origin.y) == (0..<8).map { Double($0 * 40) })
  let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
  scene.scrollOffsets.set(id, SIMD2(0, 1000)); scene.commit()
  let t = scene.source.snapshot
  #expect(t.islands.count == 13 && t.islands.first?.origin.y == 800)
}

@Test @UIActor func islandTakesItsPlaceInAccessibilityOrder() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.enableAccessibility()
  scene.setContent(VStack { Text("Name"); Probe(tag: 1).frame(width: 50, height: 20) })
  scene.commit()
  let s = scene.source.snapshot
  let r = FrameSnapshot.AccessibilityItem.resolve(s.accessibility)
  #expect(r.map(\.kind) == [.element, .island])
  #expect(UInt32(bitPattern: r[1].index) == s.islands[0].id && r[1].origin == s.islands[0].origin)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `_Island`, `Scene.islands`, `FrameSnapshot.islands`, `NodeKind.island`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/Island.swift`:

```swift
import Synchronization

/// Остров (спек §11, решение 7 плана 7) — аналог UIViewRepresentable без UIKit в ядре: значение, которое UIActor отдаёт
/// main, а main строит и обновляет по нему свой view. На iOS реализуется через UIViewRepresentable; тесты на Mac — своими
/// типами. Лист .island заполняет constraints (размер — .frame()), Metal его не рисует: view лежит поверх.
public protocol _Island: PrimitiveView, Sendable {
  @MainActor func _makeView() -> AnyObject
  @MainActor func _updateView(_ view: AnyObject)
}

extension _Island {
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) { r.island(view) }
}

/// Острова сцены (решение 7 плана 7): UIActor пишет содержимое при реконсиляции, main читает при синхронизации зеркала.
/// `version` растёт на каждое изменение — Scene по нему решает, звать ли наблюдателя зеркала.
public final class IslandRegistry: Sendable {
  public struct Entry: Sendable {
    public let content: any _Island
    /// Версия реестра на момент записи: main зовёт _updateView, когда его view видел меньшую.
    public let version: UInt64
  }

  private struct State {
    var entries: [UInt32: Entry] = [:]
    var nextID: UInt32 = 0
    var version: UInt64 = 0
  }

  private let state = Mutex(State())

  public init() {}

  /// Что main должен знать об острове id; nil — остров удалён.
  public func entry(_ id: UInt32) -> Entry? { state.withLock { $0.entries[id] } }

  public var version: UInt64 { state.withLock { $0.version } }

  /// Новый остров → его id. 0 и UInt32.max пропускаются: 0 — «нет», а max в payload ноды совпал бы с RenderTree.none.
  func add(_ content: any _Island) -> UInt32 {
    state.withLock { s in
      repeat { s.nextID &+= 1 } while s.nextID == 0 || s.nextID == .max
      s.version &+= 1
      s.entries[s.nextID] = Entry(content: content, version: s.version)
      return s.nextID
    }
  }

  func update(_ id: UInt32, _ content: any _Island) {
    state.withLock { s in
      s.version &+= 1
      s.entries[id] = Entry(content: content, version: s.version)
    }
  }

  func remove(_ id: UInt32) {
    state.withLock { s in
      guard s.entries.removeValue(forKey: id) != nil else { return }
      s.version &+= 1
    }
  }
}

/// Бокс элемента-острова: id в реестре; освобождение элемента убирает остров (main снимет view).
final class IslandBox: ElementBox {
  let registry: IslandRegistry
  var id: UInt32 = 0
  init(_ registry: IslandRegistry) { self.registry = registry }
  override func willFree() { registry.remove(id) }
}

extension Reconciler {
  /// Лист .island (решение 7 плана 7): создание элемента выдаёт id, каждая реконсиляция кладёт новое содержимое — main
  /// позовёт _updateView.
  mutating func island<V: _Island>(_ view: V) {
    guard let islands else { preconditionFailure("\(V.self): остров вне Scene — у Reconciler нет IslandRegistry") }
    let (e, created) = match(V.self, node: .island) { IslandBox(islands) }
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: IslandBox.self)
    if created { box.id = islands.add(view) } else { islands.update(box.id, view) }
    let n = store.elements[Int(e)].node
    tree.setIsland(n, id: box.id)
    place(n)
    finish(e)
  }
}
```

`Sources/Blink/View/Reconciler.swift` — после `transactions`:

```swift
  /// Острова сцены (решение 7 плана 7). nil — реконсиляция без Scene: остров в ней — ошибка программиста.
  var islands: IslandRegistry?
```

`Sources/Blink/Tree/RenderTree.swift`:

В `NodeKind` после `case list …`:

```swift
  case island                  // лист: UIView поверх Metal (решение 7 плана 7), payload → id острова
```

Doc `Node.payload` дополнить: «, .island → id острова (`Int32(bitPattern:)`)». После `setAccessibility`:

```swift
  /// Лист-остров (решение 7 плана 7): payload — id в IslandRegistry сцены. Заполняет constraints, как .image.
  public mutating func makeIsland(id: UInt32) -> Int32 {
    let n = makeNode(.island)
    setIsland(n, id: id)
    return n
  }

  /// Смена id — только snapshot (paintGeneration).
  public mutating func setIsland(_ i: Int32, id: UInt32) {
    precondition(nodes[Int(i)].kind == .island, "setIsland на ноде \(nodes[Int(i)].kind)")
    let p = Int32(bitPattern: id)
    guard nodes[Int(i)].payload != p else { return }
    nodes[Int(i)].payload = p
    paintGeneration &+= 1
  }
```

`Sources/Blink/Tree/Layout.swift` — в `switch` `layoutNode` после `.image`:

```swift
    case .island: size = c.biggest                  // остров: размер задаёт .frame() (решение 7 плана 7)
```

`Sources/Blink/Tree/FrameSnapshot.swift`:

Тип — после `HitTarget`:

```swift
  /// Остров кадра (решение 7 плана 7): видимый лист .island. Main кладёт его UIView в контейнер (сцена или контент
  /// UIScrollView скролла `container`) по origin/size с прозрачностью opacity.
  public struct IslandItem: Equatable, Sendable {
    public var id: UInt32
    public var container: Int32
    public var origin: SIMD2<Double>
    public var size: SIMD2<Float>
    public var opacity: Float
  }
```

Свойство — после `accessibility`: `public internal(set) var islands: ContiguousArray<IslandItem> = []`; в `reset()` — `islands.removeAll(keepingCapacity: true)`. В `visit` — ветка `switch tree.nodes[n].kind` перед `default: break`:

```swift
    case .island:
      // Остров (решение 7 плана 7): Metal его не рисует — main кладёт UIView поверх. Culling по frame.
      if tree.nodes[n].payload != RenderTree.none, frame.intersects(clip) {
        let origin = containerOrigin(frame, scroll < 0 ? nil : out.scrolls[Int(scroll)])
        out.islands.append(FrameSnapshot.IslandItem(id: UInt32(bitPattern: tree.nodes[n].payload), container: scroll,
                                                    origin: origin, size: frame.size, opacity: a))
        if access == -1 {
          out.accessibility.append(FrameSnapshot.AccessibilityItem(kind: .island, node: i, owner: -1, container: scroll,
                                                                    origin: origin, size: frame.size,
                                                                    index: tree.nodes[n].payload, props: AccessibilityProps()))
        }
      }
      return
```

и в `accessibility(…)` — `case .scroll, .list, .island: return access` (вместо `case .scroll, .list:`). Doc `build` дополнить: «Лист .island — запись в `islands`, не op.»

`Sources/Blink/Tree/Scene.swift`:

Свойства — рядом с `notifiedScrolls`:

```swift
  /// Острова сцены (решение 7 плана 7): реконсиляция пишет, host на main читает.
  public nonisolated let islands = IslandRegistry()
  /// Острова кадра и версия реестра, о которых уже сообщили наблюдателю зеркала.
  private var notifiedIslands = ContiguousArray<FrameSnapshot.IslandItem>()
  private var notifiedIslandsVersion: UInt64 = 0
```

В `withReconciler` после `r.animation = animation` — `r.islands = islands`. `notifyMirror()` заменить на:

```swift
  /// Зеркало на main устарело (решение 6 плана 7) — позвать наблюдателя вне замка: сменилось содержимое островов
  /// (реестр; это бывает и без нового snapshot'а), а если snapshot опубликован — ещё геометрия скроллов, острова кадра
  /// или accessibility включена. Копии — не делить буфер с `back`, иначе следующий reset аллоцирует.
  private func notifyMirror(published: Bool) {
    let version = islands.version
    var changed = version != notifiedIslandsVersion
    notifiedIslandsVersion = version
    if published {
      if publishedAccessibility { changed = true }
      if !FrameSnapshot.ScrollInfo.sameGeometry(back.scrolls, notifiedScrolls) {
        notifiedScrolls.removeAll(keepingCapacity: true)
        notifiedScrolls.append(contentsOf: back.scrolls)
        changed = true
      }
      if back.islands != notifiedIslands {
        notifiedIslands.removeAll(keepingCapacity: true)
        notifiedIslands.append(contentsOf: back.islands)
        changed = true
      }
    }
    if changed { mirrorObserver.withLock { $0 }?() }
  }
```

В `commit()` ранний выход перед snapshot'ом:

```swift
    guard laidOut || tree.paintGeneration != publishedPaint || accessibility != publishedAccessibility else {
      notifyMirror(published: false)
      return false
    }
```

и вызов после `dropFreedScrolls()` — `notifyMirror(published: true)`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `IslandTests`, `AccessibilityViewTests.mirrorObserverFiresOnEveryPublishWhileAccessibilityIsOn` и `scrollObserverFiresOnGeometryChangesOnly`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Island.swift Sources/Blink/View/Reconciler.swift Sources/Blink/Tree/RenderTree.swift Sources/Blink/Tree/Layout.swift Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/Tree/Scene.swift Tests/BlinkTests/IslandTests.swift
git commit -m "feat: острова — лист .island, реестр содержимого, острова кадра в snapshot'е" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 5: Острова на main — `UIViewRepresentable` и зеркало в `BlinkHostView`

**Files:**
- Create: `Sources/Blink/View/UIViewRepresentable.swift`
- Modify: `Sources/Blink/Render/HostView.swift` (`islandViews`, `syncIslands`, `syncMirror`, `detachScene`, `installGestures`, `gestureRecognizer(_:shouldReceive:)`, `ownsTouch(on:)`)
- Modify: `Sources/Blink/Render/HostAccessibility.swift` (ветка `.island`)
- Test: `Tests/BlinkTests/HostIslandTests.swift`

**Interfaces:**
- Consumes: Task 4 — `_Island`, `IslandRegistry.entry`, `FrameSnapshot.islands`, `AccessibilityItem(.island)`; Task 3 — `syncMirror`, `rebuildAccessibility`, тест-хелперы.
- Produces:
  - `protocol UIViewRepresentable: _Island` (iOS) — `associatedtype UIViewType: UIView`, `@MainActor func makeUIView() -> UIViewType`, `@MainActor func updateUIView(_ view: UIViewType)`
  - `BlinkHostView.islandViews: [UInt32: (view: UIView, version: UInt64)]` (internal, `private(set)`), `syncIslands(_:)`, `ownsTouch(on:) -> Bool`
  - распознаватели host'а (tap, long press, pan) не берут касания внутри островов

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/HostIslandTests.swift`:

```swift
#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

private struct Badge: UIViewRepresentable {
  let text: String
  @MainActor func makeUIView() -> UILabel { UILabel() }
  @MainActor func updateUIView(_ v: UILabel) { v.text = text }
}

/// Полоса 30, бейдж 60×20 по центру, скролл высотой 100 с двадцатью бейджами по 40 pt.
private struct Page: View {
  var text: String
  var show = true
  var body: some View {
    VStack {
      Rectangle(fill: .white).frame(height: 30)
      if show { Badge(text: text).frame(width: 60, height: 20) }
      ScrollView { ForEach(0..<20) { i in Badge(text: "row \(i)").frame(height: 40) } }.frame(height: 100)
    }
  }
}

@MainActor private func label(_ view: BlinkHostView, _ text: String) -> UILabel? {
  view.islandViews.values.lazy.compactMap { $0.view as? UILabel }.first { $0.text == text }
}

@MainActor
@Test func islandViewsAreCreatedPlacedAndUpdated() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  let a = try #require(label(view, "A"))
  #expect(a.superview === view && a.frame == CGRect(x: 20, y: 30, width: 60, height: 20) && !a.isHidden)
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.subviews.firstIndex(of: a)! > view.subviews.firstIndex(of: sv)!)   // остров над UIScrollView зеркала
  let row3 = try #require(label(view, "row 3"))
  #expect(row3.superview === sv && row3.frame.minY == 120)                 // координаты контента скролла
  await Task { @UIActor in scene.setContent(Page(text: "B")) }.value
  #expect(await eventuallyOnMain { a.text == "B" })                       // тот же view, updateUIView
  await Task { @UIActor in scene.setContent(Page(text: "B", show: false)) }.value
  #expect(await eventuallyOnMain { a.superview == nil })                  // удалённый из дерева остров снят
}

/// Смещение 600: видимо [600, 700), с запасом [400, 900) — строки 10…19; строка 0 ушла из кадра и спрятана.
@MainActor
@Test func culledIslandHidesAndKeepsItsView() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  let row0 = try #require(label(view, "row 0"))
  let sv = try #require(view.scrollViews.values.first)
  sv.contentOffset = CGPoint(x: 0, y: 600)
  #expect(await eventuallyOnMain { row0.isHidden && label(view, "row 15")?.isHidden == false })
  #expect(row0.superview === sv)
  _ = scene
}

@MainActor
@Test func hostGesturesIgnoreTouchesInsideIslands() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  let a = try #require(label(view, "A"))
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.ownsTouch(on: view) && view.ownsTouch(on: sv) && !view.ownsTouch(on: a))
  _ = scene
}

@MainActor
@Test func islandViewsTakePartInAccessibility() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.contains { ($0 as? UILabel)?.text == "A" } == true })
  let sv = try #require(view.scrollViews.values.first)
  #expect(sv.accessibilityElements?.contains { ($0 as? UILabel)?.text == "row 1" } == true)
  _ = scene
}
#endif
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST-IOS`
Expected: FAIL — не компилируется: нет `UIViewRepresentable`, `islandViews`, `ownsTouch`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/UIViewRepresentable.swift`:

```swift
#if canImport(UIKit)
import UIKit

/// Остров из UIView (спек §11, решение 7 плана 7) — как UIViewRepresentable у SwiftUI: makeUIView — один раз, когда
/// остров впервые попал в кадр; updateUIView — сразу после make и после каждой реконсиляции острова (пересобран его
/// родитель). Обе — на main; значение view строится на UIActor и уходит на main, отсюда Sendable (замыкания `@UIActor`
/// Sendable). Размер задаёт .frame(): intrinsic size у острова нет. View всегда поверх Metal.
public protocol UIViewRepresentable: _Island {
  associatedtype UIViewType: UIView
  @MainActor func makeUIView() -> UIViewType
  @MainActor func updateUIView(_ view: UIViewType)
}

extension UIViewRepresentable {
  @MainActor public func _makeView() -> AnyObject { makeUIView() }
  @MainActor public func _updateView(_ view: AnyObject) { updateUIView(view as! UIViewType) }
}
#endif
```

`Sources/Blink/Render/HostView.swift`:

Свойство — после `scrollViews`:

```swift
  /// Острова (решение 7 плана 7): UIView по id острова и версия содержимого, с которой звали _updateView.
  private(set) var islandViews: [UInt32: (view: UIView, version: UInt64)] = [:]
```

В `syncMirror()` после `syncScrollViews(s.scrolls)` — `syncIslands(s)`; doc: «скроллы, острова и (не чаще …) accessibility». В `detachScene()` после очистки accessibility:

```swift
    for (_, slot) in islandViews { slot.view.removeFromSuperview() }
    islandViews.removeAll()
```

Метод — после `syncScrollViews`:

```swift
  // MARK: - Острова (решение 7 плана 7)

  /// Острова snapshot'а s: view создаётся, когда остров впервые попал в кадр; _updateView — когда в реестре версия новее;
  /// view лежит в своём контейнере (host или UIScrollView скролла — прокрутка двигает его сама) по frame и прозрачности
  /// кадра. Ушедший из кадра (culling) прячется и хранит состояние; удалённый из реестра снимается. Острова верхнего
  /// уровня — над UIScrollView зеркала, под остальными subview host'а (оверлеи). ponytail: порядок между островами
  /// верхнего уровня — порядок их первого появления.
  func syncIslands(_ s: FrameSnapshot) {
    guard let scene else { return }
    var seen = Set<UInt32>()
    for item in s.islands {
      guard let entry = scene.islands.entry(item.id) else { continue }
      let container: UIView
      if item.container < 0 { container = self }
      else if let v = scrollViews[s.scrolls[Int(item.container)].id] { container = v }
      else { continue }
      var slot = islandViews[item.id] ?? (entry.content._makeView() as! UIView, 0)
      if slot.version != entry.version {
        entry.content._updateView(slot.view)
        slot.version = entry.version
      }
      if slot.view.superview !== container {
        if container === self { insertSubview(slot.view, at: subviews.prefix { $0 is BlinkScrollView }.count) }
        else { container.addSubview(slot.view) }
      }
      let f = CGRect(x: item.origin.x, y: item.origin.y, width: CGFloat(item.size.x), height: CGFloat(item.size.y))
      if slot.view.frame != f { slot.view.frame = f }
      slot.view.alpha = CGFloat(item.opacity)
      slot.view.isHidden = false
      islandViews[item.id] = slot
      seen.insert(item.id)
    }
    for (id, slot) in islandViews where !seen.contains(id) {
      if scene.islands.entry(id) == nil {
        slot.view.removeFromSuperview()
        islandViews[id] = nil
      } else {
        slot.view.isHidden = true
      }
    }
  }
```

`installGestures()` — tap с делегатом:

```swift
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    tap.delegate = self
    addGestureRecognizer(tap)
```

(вместо `addGestureRecognizer(UITapGestureRecognizer(…))`). После `gestureRecognizerShouldBegin`:

```swift
  /// Касание внутри острова — его, а не сцены (решение 7 плана 7): иначе тап по UISwitch в строке с onTapGesture
  /// переключил бы и строку. Распознаватели host'а берут касания только самого host'а и UIScrollView зеркала.
  public func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { ownsTouch(on: touch.view) }

  /// internal: тесты зовут без UITouch.
  func ownsTouch(on v: UIView?) -> Bool { v == nil || v === self || v is BlinkScrollView }
```

`Sources/Blink/Render/HostAccessibility.swift` — в `rebuildAccessibility` ветки `switch item.kind` заменить на:

```swift
      case .island:
        guard let v = islandViews[UInt32(bitPattern: item.index)]?.view else { continue }
        entry = v
      case .part:
        continue                                             // частей после resolve нет
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `HostIslandTests`, `HostAccessibilityTests`, `HostScrollTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/UIViewRepresentable.swift Sources/Blink/Render/HostView.swift Sources/Blink/Render/HostAccessibility.swift Tests/BlinkTests/HostIslandTests.swift
git commit -m "feat: UIViewRepresentable — острова на main в контейнерах зеркала, касания островов не уходят сцене" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 6: Бенчмарк «list 100k с accessibility»

**Files:**
- Modify: `Tests/BlinkBenchmarks/ListBenchmark.swift`

**Interfaces:**
- Consumes: `BenchList`, `seconds`, `MallocCounter`; Task 2 — `Scene.enableAccessibility`, `SnapshotSource.snapshot`; Task 1 — `AccessibilityItem.resolve`.
- Produces: строка `list 100k a11y: …` в `BENCH`; assert «тихий commit с accessibility — 0 malloc»; на устройстве — UIActor ≤ 4 мс и resolve ≤ 1 мс.

- [ ] **Step 1: Write the benchmark**

В `ListBenchmark` после `testList100kScrollUIActor`:

```swift
  /// Подпроект 7: тот же скролл с включённой accessibility — snapshot собирает записи строк окна. resolve — то, что main
  /// делает при пересборке элементов (не чаще раза в AccessibilityTuning.rebuildInterval): бюджет main ≤ 1 мс.
  func testList100kScrollAccessibility() {
    let sem = DispatchSemaphore(value: 0)
    Task { @UIActor in
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.enableAccessibility()
      scene.setContent(BenchList())
      scene.commit()
      let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
      var y = 0.0
      for _ in 0..<60 { y += 30; scene.scrollOffsets.set(id, SIMD2(0, y)); scene.commit() }   // прогрев
      var frames: [Double] = [], resolves: [Double] = []
      for _ in 0..<240 {
        y += 30
        scene.scrollOffsets.set(id, SIMD2(0, y))
        frames.append(seconds { scene.commit() })
        let items = scene.source.snapshot.accessibility
        resolves.append(seconds { _ = FrameSnapshot.AccessibilityItem.resolve(items) })
      }
      scene.commit()
      let quiet = MallocCounter.mallocs { _ = scene.commit() }
      XCTAssertEqual(quiet, 0, "тихий commit с accessibility аллоцирует")
      frames.sort(); resolves.sort()
      let items = scene.source.snapshot.accessibility
      let elements = FrameSnapshot.AccessibilityItem.resolve(items).count
      let median = frames[frames.count / 2], resolve = resolves[resolves.count / 2]
      print("list 100k a11y: frame median \(median * 1000) ms, resolve median \(resolve * 1000) ms, \(items.count) items, \(elements) elements, quiet commit allocs \(quiet)")
      XCTAssertGreaterThan(elements, 20)
      #if os(iOS) && !targetEnvironment(simulator)
      XCTAssertLessThan(median, 0.004, "list 100k a11y: UIActor > 4 ms на кадр прокрутки")
      XCTAssertLessThan(resolve, 0.001, "list 100k a11y: resolve > 1 ms (бюджет main)")
      #endif
      sem.signal()
    }
    sem.wait()
  }
```

- [ ] **Step 2: Run the benchmarks**

Run: `BENCH`
Expected: все бенчмарки проходят; есть строка `list 100k a11y: …, quiet commit allocs 0`; медиана кадра — того же порядка, что `list 100k scroll` (сравнить и записать обе в отчёт); прежние строки не хуже прошлой приёмки (`quiet commit allocs 0`, `allocs 0 per offset-only frame`, `anim 2k paint … allocs 0 per frame`, `text 2k … warm … allocs 0`).

- [ ] **Step 3: Commit**

```bash
git add Tests/BlinkBenchmarks/ListBenchmark.swift
git commit -m "test: бенчмарк list 100k с accessibility — кадр UIActor, resolve, тихий commit без аллокаций" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 7: Демо — сцена «form», accessibility списка, Maestro

**Files:**
- Create: `Demo/Sources/FormDemo.swift`
- Modify: `Demo/Sources/AppDelegate.swift` (седьмая сцена)
- Modify: `Demo/Sources/ListDemo.swift` (галочка скрыта от VoiceOver, отмеченная строка — `selected`)
- Create: `Demo/Maestro/form-a11y.yaml`, `Demo/Maestro/list-a11y.yaml`

**Interfaces:**
- Consumes: Task 5 — `UIViewRepresentable`; Task 2 — `accessibilityAddTraits`, `accessibilityHidden`; `BlinkHostView.attach(scene:)`.
- Produces: сцена `form` (аргумент запуска `-BlinkScene form`, тап двумя пальцами — по кругу tree → declarative → text → list → anim → form → stress); два Maestro-флоу.

- [ ] **Step 1: Write the demo scene**

`Demo/Sources/FormDemo.swift`:

```swift
import UIKit
import Blink

/// UISwitch острова: изменение уходит на UIActor замыканием из последнего updateUIView (строка могла пересобраться
/// с новым).
final class BlinkSwitch: UISwitch {
  var onChange: (@UIActor (Bool) -> Void)?
}

struct SwitchIsland: UIViewRepresentable {
  let isOn: Bool
  let label: String
  let id: String
  let onChange: @UIActor (Bool) -> Void

  @MainActor func makeUIView() -> BlinkSwitch {
    let s = BlinkSwitch()
    s.addAction(UIAction { [weak s] _ in
      guard let s, let change = s.onChange else { return }
      let on = s.isOn
      Task { @UIActor in change(on) }
    }, for: .valueChanged)
    return s
  }

  @MainActor func updateUIView(_ s: BlinkSwitch) {
    s.onChange = onChange
    s.accessibilityLabel = label
    s.accessibilityIdentifier = id
    if s.isOn != isOn { s.setOn(isOn, animated: true) }
  }
}

/// UITextField острова (спек §1: ввод текста — остров). Пока пользователь печатает, текст поля — его: update не
/// перетирает набранное значением из состояния, которое на ход UIActor позади.
final class BlinkTextField: UITextField {
  var onChange: (@UIActor (String) -> Void)?
}

struct TextFieldIsland: UIViewRepresentable {
  let text: String
  let placeholder: String
  let id: String
  let onChange: @UIActor (String) -> Void

  @MainActor func makeUIView() -> BlinkTextField {
    let f = BlinkTextField()
    f.borderStyle = .roundedRect
    f.autocorrectionType = .no
    f.addAction(UIAction { [weak f] _ in
      guard let f, let change = f.onChange else { return }
      let t = f.text ?? ""
      Task { @UIActor in change(t) }
    }, for: .editingChanged)
    return f
  }

  @MainActor func updateUIView(_ f: BlinkTextField) {
    f.onChange = onChange
    f.placeholder = placeholder
    f.accessibilityIdentifier = id
    if f.text != text, !f.isFirstResponder { f.text = text }
  }
}

/// Шапка под оверлеем, под ней ScrollView: заголовок (trait header), поле имени, приветствие, дюжина строк «название +
/// переключатель», счётчик включённых. Острова едут вместе с контентом скролла — лежат в его UIScrollView.
struct FormScreen: View {
  static let titles = ["Уведомления", "Звук", "Тёмная тема", "Геолокация", "Автообновление", "Сотовые данные",
                       "Bluetooth", "Синхронизация", "Резервная копия", "Аналитика", "Подсказки", "Жесты"]
  @State private var enabled: Set<Int> = [0]
  @State private var name = ""

  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: RGBA(r: 0.12, g: 0.12, b: 0.16)).frame(height: 170)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("Настройки").font(Font(size: 28, weight: 700)).accessibilityAddTraits(.header)
          TextFieldIsland(text: name, placeholder: "Имя", id: "name-field") { name = $0 }.frame(height: 44)
          Text(name.isEmpty ? "Имя не задано" : "Привет, \(name)!")
          ForEach(0..<FormScreen.titles.count) { i in
            HStack(spacing: 12) {
              Text(FormScreen.titles[i]).flexGrow(1)
              SwitchIsland(isOn: enabled.contains(i), label: FormScreen.titles[i], id: "switch-\(i)") { on in
                if on { enabled.insert(i) } else { enabled.remove(i) }
              }
              .frame(width: 51, height: 31)
            }
            .frame(height: 52)
          }
          Text("Включено: \(enabled.count)")
        }
        .padding(16)
      }
    }
    .foregroundColor(RGBA(r: 0.92, g: 0.92, b: 0.95))
  }
}

/// Сцена статична: commit'ы — от ввода, прокрутки и переключателей.
@UIActor final class FormDemo {
  nonisolated let scene: Scene
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  func start() {
    guard !started else { return }
    started = true
    scene.setContent(FormScreen())
  }

  /// Сцена держит состояние между показами (как list).
  func stop() {}
}
```

`Demo/Sources/AppDelegate.swift` — изменения:
- doc `DemoViewController`: «Семь сцен … анимации (192 плитки, тап, drag), форма с островами UIKit (UITextField, UISwitch) и accessibility, 20k rect в DisplayList.»
- `private enum Mode: String, CaseIterable { case tree, declarative, text, list, anim, form, stress }`
- свойство `private let form = FormDemo(viewport: SIMD2(393, 852))` после `anim`
- `isolated deinit`: `let tree = tree, decl = decl, text = text, list = list, anim = anim, form = form` и `form.stop()` в задаче
- `viewDidLayoutSubviews`: `form` в список захвата и `form.scene.viewport = vp` в задаче
- `attachScene()`: `form` в список захвата, `if mode == .form { form.start() }` в задаче, `case .form: loop = try! host.attach(scene: form.scene)` в `switch`
- `refreshOverlay()`, перед `case .stress:`:

```swift
    case .form:
      let u = form.scene.stats
      label.text = String(format: " form  fps %.0f\(cfg)\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          r.fps, ms(u.average(.build)), ms(u.p99(.build)), ms(u.average(.layout)), ms(u.p99(.layout)),
                          ms(u.average(.snapshot)), ms(u.p99(.snapshot)), ms(r.average(.encode)), ms(r.p99(.encode)))
```

`Demo/Sources/ListDemo.swift`:
- в `ListRowView.body` галочка: `Text(checked ? "✓" : " ").font(Font(size: 18, weight: 700)).accessibilityHidden()`
- в `ListScreen.body` строка:

```swift
        ListRowView(index: i, checked: checked.contains(i), avatar: avatars[i % avatars.count])
          .onTapGesture { if checked.contains(i) { checked.remove(i) } else { checked.insert(i) } }
          .accessibilityAddTraits(checked.contains(i) ? .selected : [])
```

- [ ] **Step 2: Write the Maestro flows**

`Demo/Maestro/form-a11y.yaml`:

```yaml
# Сцена form на симуляторе (подпроект 7): Maestro читает дерево accessibility Blink — тексты сцены и острова UIKit.
# Запуск: MAESTRO form form-a11y.yaml (команда — в Global Constraints плана 2026-09-24-accessibility-islands).
appId: dev.blink.BlinkDemo
---
- extendedWaitUntil:
    visible: "Настройки"
    timeout: 10000
- assertVisible: "Включено: 1"
- tapOn:
    id: "switch-2"
- assertVisible: "Включено: 2"
- tapOn:
    id: "name-field"
- inputText: "Blink"
- assertVisible: "Привет, Blink!"
- takeScreenshot: form-a11y
```

`Demo/Maestro/list-a11y.yaml`:

```yaml
# Сцена list на симуляторе (подпроект 7): строка List — один элемент-кнопка с подписью из своих текстов;
# отмеченная — trait selected. Запуск: MAESTRO list list-a11y.yaml.
appId: dev.blink.BlinkDemo
---
- extendedWaitUntil:
    visible: "Row 2,.*"
    timeout: 10000
- tapOn: "Row 2,.*"
- assertVisible:
    text: "Row 2,.*"
    selected: true
- takeScreenshot: list-a11y
```

- [ ] **Step 3: Build and run on the simulator**

Run: `DEMO`, затем `MAESTRO form form-a11y.yaml` и `MAESTRO list list-a11y.yaml`
Expected: BUILD SUCCEEDED; оба флоу зелёные; скриншоты `form-a11y.png` (переключатель 2 включён, «Привет, Blink!», острова на своих местах внутри скролла) и `list-a11y.png` — приложить пути в отчёт. Если флоу падает — это дефект подпроекта (дерево accessibility или острова), а не флоу: разобрать по выводу Maestro (`maestro hierarchy` показывает дерево, которое видит XCTest).

- [ ] **Step 4: Commit**

```bash
git add Demo/Sources/FormDemo.swift Demo/Sources/AppDelegate.swift Demo/Sources/ListDemo.swift Demo/Maestro/form-a11y.yaml Demo/Maestro/list-a11y.yaml
git commit -m "feat: демо — сцена form с островами UIKit, accessibility списка, Maestro-флоу по дереву accessibility" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

## Приёмка

1. `TEST`, `TEST-IOS`, `BENCH` зелёные; в `BENCH` — `list 100k a11y: …, quiet commit allocs 0` с медианой кадра того же порядка, что `list 100k scroll`; прежние бенчмарки не хуже прошлой приёмки (quiet commit 0 allocs, list 100k render 0 allocs per offset-only frame, text 2k warm render 0 allocs, anim 2k paint 0 allocs per frame).
2. `DEMO` собирается; `MAESTRO form form-a11y.yaml` и `MAESTRO list list-a11y.yaml` зелёные — XCTest видит подписи Blink, тапает остров по `accessibilityIdentifier`, печатает в остров-поле, находит строку List по подписи и видит её `selected`.
3. На устройстве (шаг пользователя): iPhone 16 Pro, Release, сцена `form` — острова едут со скроллом без дрожи и отставания, переключатели и поле работают, тап по переключателю не переключает ничего в сцене; 120 fps при прокрутке, UIActor ≤ 4 мс, render ≤ 3 мс. С VoiceOver: в `form` — порядок «Настройки, заголовок» → поле → приветствие → названия и переключатели → счётчик, двойной тап переключает; в `list` — строка читается «Row N, описание, кнопка», двойной тап отмечает («выбрано»), жест тремя пальцами листает, новые строки читаются.
