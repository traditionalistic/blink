# Environment and Geometry Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 14 — блокеры 2, 5, 6 и пункты 7, 9 из `docs/superpowers/analysis/2026-09-26-chat-readiness.md`: safe area (корень в безопасной области, `.ignoresSafeArea`, `.safeAreaInset(edge:)`, фоны до края экрана, отступы контента скроллов под бары), тёмная тема (`colorScheme`), рамка view в сцене (`.onGeometryChange`), модальная блокировка ввода (заслоны, предки-цели, `.contentShape()`, `.allowsHitTesting`, host не отдаёт касания UIKit-зеркалам под оверлеем), `delay`/`repeatCount`/`repeatForever` у анимаций. Демо `chat`: бары с материалом до краёв экрана, лента под барами, контекстное меню по долгому нажатию, «печатает…», тёмная и светлая тема.

**Architecture:** Safe area — физические вставки host'а в сцене; корень раскладывается в viewport без них (низ — safe area или клавиатура). `.ignoresSafeArea` и `.safeAreaInset` — `.padding`-ноды с записью в side-массиве `RenderTree.safeAreas`; после layout проход `settleSafeArea` смотрит свежие рамки в сцене и ставит ноде отрицательный отступ на глубину safe area на краях, которых она касается (ignore), или отдаёт высоту бара вертикальным скроллам содержимого, касающимся края, как отступ контента (`ScrollPayload.margins`, UIKit — `contentInset`), а без скроллов — отступ содержимому (inset); изменился отступ — ещё проход commit'а. Фон с `ignoresSafeAreaEdges` растягивает snapshot до края экрана на касающихся краях. Геометрия — записи snapshot'а у помеченных нод (рамка в координатах сцены с учётом прокрутки), оценка после publish, как у наблюдателей скролла. Hit-test: верхний hit-op под точкой решает (его маска подходит — он; иначе ближайший объемлющий с подходящей маской; иначе никто), host в `hitTest(_:with:)` отдаёт касание себе, если над UIScrollView зеркала или островом нарисовано hit-testable. Повтор и задержка анимации — локальное время цикла в `Animation.value/velocity/isSettled`.

**Tech Stack:** Swift 6 (strict concurrency), UIKit (safeAreaInsets, traits, UIScrollView.contentInset, hitTest), Metal (без изменений шейдеров), Swift Testing, XCTest-бенчмарки, xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (§3 потоки: UIActor/main/render; §5 layout: constraints вниз, размеры вверх, кэш; §7 ввод и скролл: hit-test по snapshot'у, скрытые UIScrollView; §8 декларативный слой: окружение, модификаторы; §9 анимации). Подпроекты 1–13 в `main` (88cb86b): `RenderTree` (side-массивы с free list, `layoutPadding`, `markNeedsLayout`, `NodeFlags`), `Scene.commit` (проходы build → layout → settleLists → окна List), `SnapshotBuilder.visit/visitScroll`, `HitTester.hit`, `BlinkHostView` (зеркало скроллов/островов, traits, клавиатура), `ScrollPayload/ListPayload` (якорь, край, `shift`, `settleList`, `listTarget`), `ScrollGeometry`, `SceneHooks` (`pendingObservers`, очередь), `_GestureModifier`, `_MaterialModifier`, `Animation`/`AnimationTable`, демо `chat` (`ChatDemo.swift`), бенчмарк `chat 1k`.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency; новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `DisplayListBuilder.build`, `BatchBuilder.build`, `HitTester.hit`/`HitTester.topmost` — функции входа.
- Аллокации: прежние asserts не меняются (тихий commit 0 malloc, `list 100k a11y` тихий commit 0, `anim 2k *`/`transitions 200` 0 на кадр, `text 2k` warm 0, `clip 2k` 0, `effects 2k` 0, `chat 1k` — как было). `settleSafeArea`, записи геометрии, оценка наблюдателей — без аллокаций при сохранённых ёмкостях; при отсутствии записей safe area и наблюдателей — ни одного лишнего прохода по массивам, кроме O(число скроллов).
- `MemoryLayout<PaintProps>.stride == 128` (новое поле — в padding-байтах после `clipsChildren`).
- Числа: касание края — ±0.5 pt; порог поправки скролла 0.01 pt (как в плане 13); число проходов build→layout в commit'е — до 4 (было 3).
- Safe area сцены — физические вставки: `Insets.leading` — левый край экрана, `trailing` — правый (как `UIEdgeInsets.left/right`); `Edge.Set` у модификаторов — логические (leading/trailing зеркалятся в RTL).
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс; asserts времени — только `#if os(iOS) && !targetEnvironment(simulator)`.
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`; `MAESTRO <scene> <flow> [args…]` = `SIM=3F6FAC20-AB7F-4176-9E6A-711D6A01F826; xcrun simctl boot $SIM 2>/dev/null; xcrun simctl install $SIM Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app && xcrun simctl launch --terminate-running-process $SIM dev.blink.BlinkDemo -BlinkScene <scene> [args…] && maestro --device $SIM test Demo/Maestro/<flow>` (из scratch-каталога вне репозитория; при перегрузке машины — `MAESTRO_DRIVER_STARTUP_TIMEOUT=240000`; Maestro и `TEST-IOS` одновременно не гонять). `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. Счёт тестов — из последнего `.xcresult` (`xcrun xcresulttool get test-results summary --path <.build/dd*/Logs/Test/…xcresult>`), дословно. `MallocCounter` — только из XCTest и никогда внутри autoclosure `XCTAssert…`. Шелл: `rm` и `cp` интерактивные — `/bin/rm`, `/bin/cp`.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с падающим тестом не коммитить.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях; из `Reconciler` не звать не-mutating методы `tree`; `@State` в тестах — `private` (хук репозитория); SourceKit-диагностика устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Safe area сцены.** `Scene.setSafeArea(_: Insets)` (физические вставки; host — из `safeAreaInsetsDidChange` и в `attach(scene:)`, `detach` возвращает `.zero`, как клавиатуру). Корень раскладывается в `viewport − safe area`, низ — `max(safe.bottom, keyboardInset)`; origin корня — `(safe.leading, safe.top)` (`RenderTree.layout(root:constraints:origin:)`). Snapshot несёт `safeArea` кадра (низ — уже с клавиатурой).
2. **`.ignoresSafeArea(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all)`.** Нода `.padding` с записью `.ignore` в `RenderTree.safeAreas` (payload ноды; слот освобождается с нодой). После layout `settleSafeArea` берёт рамку ноды в сцене (сумма origin'ов до корня; предок-скролл — расширения нет, ponytail) и на каждом запрошенном крае, которого рамка касается (±0.5 pt от края безопасной области), расширяет ноду до края экрана: верх/лево/право — если в regions есть `.container`; низ — до `viewport − max(container ? 0 : safe.bottom, keyboard ? 0 : kb)`. Расширение — отрицательный отступ padding'а: ребёнок получает constraints шире на глубину и встаёт в (−left, −top), размер самой ноды — `constrain(child − e)`: гибкое содержимое растёт, место в раскладке прежнее. Фиксированный размер ставят СНАРУЖИ (`.ignoresSafeArea().frame(height: 44)`), как у SwiftUI. RTL: физические края → leading/trailing отступа по флагу ноды. Отступ сменился — нода перераскладывается следующим проходом commit'а.
3. **Фон до края экрана.** `PaintProps.safeAreaEdges: Edge.Set` (в padding-байтах, stride 128). `.background(_ color:cornerRadius:ignoresSafeAreaEdges: = .all)` и `.background(_ material:cornerRadius:ignoresSafeAreaEdges: = .all)`: при `cornerRadius > 0` не растягивается (как `.background(_:in:)` SwiftUI). `SnapshotBuilder` у ноды вне скролла и без трансформа растягивает `.rect`- и `.backdrop`-op до края экрана на крае, которого рамка касается (±0.5 pt от края безопасной области кадра). Clip детей и hit-область — по рамке.
4. **Отступы контента скролла.** `ScrollPayload.margins: SIMD2<Float>` (верх, низ; только вертикальные скроллы, горизонтальные — ponytail). UIScrollView: `contentInset.top = leading` (у List `leading` уже включает верхний отступ), `contentInset.bottom = margins.y`, `verticalScrollIndicatorInsets = (margins.x, margins.y)`. List: вся математика края и якоря — в видимой части под барами: `y' = y + mt`, экран `extent − mt − mb` (`updateListAnchor`, `settleList`, `listTarget`, `setListAnchor`); окно строк — по всей рамке (строки под полупрозрачным баром видны). ScrollView: стоит у верха (`offset.y ≤ −oldTop + 0.5`) — смена верхнего отступа сдвигает смещение поправкой (`shift`), контент не уходит под бар; `scrollTo(edge:)` — `−mt` / `contentSize − extent + mb`. `ScrollGeometry.contentInsets` (верх, низ); `isAtTop`, `distanceToBottom` их учитывают.
5. **`.safeAreaInset(edge: VerticalEdge, spacing: Float = 0) { bar }`** — `ZStack(alignment: .top/.bottom)` из обёртки содержимого (`.padding`-нода с записью `.inset`) и бара (следующий живой сосед обёртки). settle: высота бара + spacing (бар высоты 0 — 0) → вертикальным скроллам содержимого, касающимся края (спуск только в детей, касающихся края; в скролл не заходит), — в margins того края; скроллов нет — отступ обёртки на этом крае (содержимое над баром). `.ignoresSafeArea` тоже отдаёт свою глубину в margins касающихся скроллов своего содержимого (как `contentInsetAdjustmentBehavior` UIKit): список под статус-баром в покое начинается под ним. Margins пересчитываются с нуля на каждом settle (сумма вкладов).
6. **colorScheme.** `EnvironmentValues.colorScheme: ColorScheme` (`.light`/`.dark`) из `traitCollection.userInterfaceStyle` (`UITraitUserInterfaceStyle` в `registerForTraitChanges`); host владеет им, как направлением. `Material.darkTint`: пресеты с тёмной тонировкой; `_MaterialModifier` берёт тонировку по окружению (Reduce Transparency — непрозрачная версия выбранной).
7. **onGeometryChange.** `.onGeometryChange(for:of:action:)` — `action(new)` и `action(old, new)`; `GeometryProxy { size, frame }`, `frame` — в координатах сцены (экрана host'а), с учётом прокрутки под смещением UIActor. Нода `.zstack` с флагом `NodeFlags.watchesGeometry` (64); `SnapshotBuilder` пишет `FrameSnapshot.geometry` (нода, рамка); ноды под трансформом — ограничивающий прямоугольник образа в своём скролле (ponytail). После publish Scene даёт наблюдателю его рамку; действие — на первом значении (old == new) и на каждой смене, через `SceneHooks.pendingObservers`. Нет записи (опасити 0, призрак, не построена) — значение не меняется.
8. **Hit-testing.** Заслоны и цели — hit-op'ы в painter's order. Верхний hit-op под точкой решает: его маска пересекается с запрошенной — он; иначе — ближайший объемлющий hit-op (предок: `HitTarget.end` — индекс op'а сразу за поддеревом) с подходящей маской; иначе — nil: цели ниже заслонены. `.contentShape()` — заслон без жестов (`hitID = HitTarget.occluder` = `UInt32.max`, маска `.occluder`). `.allowsHitTesting(false)` — `NodeFlags.noHits` (128): поддерево без hit-op'ов, его острова и UIScrollView зеркала без касаний (`IslandItem.interactive`, `ScrollInfo.interactive` → `isUserInteractionEnabled`). `BlinkHostView.hitTest(_:with:)`: UIKit нашёл UIScrollView зеркала или остров, а верхний hit-op под точкой нарисован над ними (после `popScroll` скролла; с индексом ≥ `IslandItem.order` острова) → касание host'у: оверлей блокирует прокрутку и поля под собой. Заливки без жестов не заслоняют (ponytail — `.contentShape()`).
9. **Задержка и повтор анимаций.** `Animation.delay(_:)`, `.repeatCount(_:autoreverses: = true)`, `.repeatForever(autoreverses: = true)`; поля `delay`, `repeats` (1 — без повтора, `Int.max` — вечно), `autoreverses`. `value`/`velocity`/`isSettled` считают локальное время цикла; повтор — только у кривых (`curve`/`easing`), у пружины — `precondition`. Конец конечного повтора — цель (запись снимается, presentation = to), как у SwiftUI. Вечные записи ноды снимаются в `beginRemoval` (presentation → цель): иначе уходящая нода не осела бы никогда.
10. **Демо `chat`.** Шапка (имя, «в сети» / «печатает…» с тремя точками) — `safeAreaInset(edge: .top)`, материал до края экрана; композер — `safeAreaInset(edge: .bottom)`; лента `.ignoresSafeArea(.container, edges: .top)` — строки уходят под статус-бар и бары; «↓» над композером; долгое нажатие на пузырь — меню: затемнение (`ignoresSafeArea`, тап закрывает), копия пузыря на его месте (рамка — `onGeometryChange` в книжку рамок вне @State), панель «Ответить / Копировать / Удалить» (материал, `.contentShape()`); лента и поле под меню не принимают касаний. Цвета — по `colorScheme`. «Печатает…» — `repeatForever` + `delay` каскадом, 1.5 с перед каждым входящим.

## Отложено (не в этом плане)

`.safeAreaInset` по бокам (leading/trailing) и отступы горизонтальных скроллов; бары `.safeAreaInset` одного края не складываются (оба у края, отступы контента суммируются), а `.safeAreaInset` внутри `.ignoresSafeArea` ставит бар под системную вставку — порядок `List(…).ignoresSafeArea(edges: .top).safeAreaInset(edge: .top) { … }` (апгрейд — вложенный бар сдвигать на отступы внешних записей того же края); `ignoresSafeArea` и растяжение фона внутри скроллов и под трансформом/смещением (касание края — по раскладке без `.offset`); острова (UIView) над Metal-оверлеем не затемняются — только не принимают касаний; именованные системы координат и `GeometryProxy.safeAreaInsets`; повтор пружины и `.speed`; заслон обычной заливкой без `.contentShape()`; `accessibilityViewIsModal` оверлея (VoiceOver — в конце всего); вложенный скролл под заслоном внутри внешнего (касание уходит host'у целиком); sticky-заголовки и пейджинг (подпроект 16).

Из финальной волны: host отдаёт viewport и safe area двумя прыжками на UIActor — при повороте один кадр может смешать
их (M2; апгрейд — `Scene.setGeometry(viewport:safeArea:)` одним прыжком из `layoutSubviews`); касание List, начатое до
открытия модального оверлея, продолжает прокрутку под ним (M7; `isUserInteractionEnabled` посреди касания не
проверен); фон «касается» края safe area и тогда, когда он за краем — внутри полосы статус-бара тянется до 0 (M8);
полоса статус-бара недостижима для заслонов внутри безопасной области (`.contentShape()` бара кончается у её края) —
апгрейд вместе с модификаторами после `.ignoresSafeArea` (hit-op и геометрия обёртки следуют за расширением ребёнка);
сквозной `flexGrow` через обёртки-модификаторы (`.flexGrow(1).opacity(x)` ≡ `.opacity(x).flexGrow(1)`: стек читает
flex через цепочку однодетных обёрток, а flex-обёртка передаёт ребёнку жёсткий main-constraint — подпроект 16).
`.frame(maxWidth: .infinity)` не растягивает view, как в SwiftUI (frame Blink — Flutter-ограничение, а не предложение
размера: без flexGrow ребёнок остаётся своей ширины; шапка демо растянута `Spacer()`'ами, пункты меню принимают тап
только по ширине текста) — растяжение до предложенного max и сквозной flexGrow — одна задача раскладки подпроекта 16.

## File Structure

```
Sources/Blink/Tree/SafeArea.swift        (create) Edge.Set, VerticalEdge, SafeAreaRegions, SafeAreaPayload, setSafeArea/settleSafeArea, sceneFrame, edgeScrolls, extendedToScreen
Sources/Blink/Tree/RenderTree.swift      (modify) safeAreas + freeSafeAreas, free(.padding), NodeFlags.watchesGeometry/.noHits, setWatchesGeometry, setHitTesting, beginRemoval (вечные анимации)
Sources/Blink/Tree/Layout.swift          (modify) layout(root:constraints:origin:)
Sources/Blink/Tree/Scene.swift           (modify) safeArea, setSafeArea, область корня, проход settleSafeArea, cap 4, snapshot safeArea, оценка геометрии
Sources/Blink/Tree/Props.swift           (modify) PaintProps.safeAreaEdges, GestureMask.occluder
Sources/Blink/Tree/FrameSnapshot.swift   (modify) safeArea, geometry, ScrollInfo.margins/interactive, HitTarget.end, IslandItem.order/interactive, растяжение фона, interactive в visit
Sources/Blink/Tree/Scroll.swift          (modify) ScrollPayload.margins, setScrollMargins, List-математика с отступами, ScrollGeometry.contentInsets
Sources/Blink/Tree/HitTest.swift         (modify) topmost + предки
Sources/Blink/Tree/Animation.swift       (modify) delay, repeats, autoreverses
Sources/Blink/Tree/AnimationTable.swift  (modify) снятие вечных записей ноды
Sources/Blink/View/SafeAreaModifiers.swift        (create) _SafeAreaModifier, _SafeAreaInsetModifier, ignoresSafeArea, safeAreaInset
Sources/Blink/View/Geometry.swift        (create) GeometryProxy, GeometryObserver, GeometryBox, _GeometryModifier, onGeometryChange
Sources/Blink/View/HitTesting.swift      (create) contentShape(), allowsHitTesting(_:), _HitTestingModifier
Sources/Blink/View/Environment.swift     (modify) ColorScheme, colorScheme
Sources/Blink/View/Modifiers.swift       (modify) background(… ignoresSafeAreaEdges:), Material.darkTint, _MaterialModifier по схеме
Sources/Blink/View/ScrollObservers.swift (modify) PendingObserver — база AnyScrollObserver
Sources/Blink/View/Lifecycle.swift       (modify) pendingObservers: PendingObserver; реестр геометрии
Sources/Blink/View/ScrollController.swift (modify) края ScrollView с отступами
Sources/Blink/Render/HostView.swift      (modify) safe area, userInterfaceStyle, contentInset/индикатор, interactive, hitTest
Sources/Blink/Render/SnapshotSource.swift (modify) isCovered(scroll:island:at:)
Tests/BlinkTests/ SafeAreaTests, ScrollMarginsTests, ColorSchemeTests, GeometryChangeTests, OcclusionTests, AnimationRepeatTests (create);
                   HostSafeAreaTests (create, iOS); HitTestTests, HostScrollTests, HostIslandTests (modify при необходимости)
Tests/BlinkBenchmarks/ChatBenchmark.swift (modify) safe area, inset, ignore
Demo/Sources/ChatDemo.swift (modify); Demo/Maestro/chat.yaml (modify)
docs/superpowers/specs/2026-09-18-blink-architecture-design.md (modify) §5, §7, §8, §9
```

---

### Task 1: Safe area сцены, `.ignoresSafeArea`, фон до края экрана

**Files:**
- Create: `Sources/Blink/Tree/SafeArea.swift`, `Sources/Blink/View/SafeAreaModifiers.swift`, `Tests/BlinkTests/SafeAreaTests.swift`, `Tests/BlinkTests/HostSafeAreaTests.swift`
- Modify: `Sources/Blink/Tree/RenderTree.swift` (side-массив, free), `Sources/Blink/Tree/Layout.swift` (origin корня), `Sources/Blink/Tree/Scene.swift` (safeArea, область корня, проход settle, cap 4, snapshot), `Sources/Blink/Tree/Props.swift` (`safeAreaEdges`), `Sources/Blink/Tree/FrameSnapshot.swift` (`safeArea`, растяжение), `Sources/Blink/View/Modifiers.swift` (`ignoresSafeAreaEdges`), `Sources/Blink/Render/HostView.swift` (safe area)

**Interfaces:**
- Consumes: `RenderTree.setLayout(_:_:)`, `markNeedsLayout`, `live(_:)`, `frames`, `nodes`, `layoutPadding` (отрицательный отступ уже работает арифметикой), `Scene.commit` (цикл проходов), `Scene.keyboardInset`, `SnapshotBuilder.visit`, `_GroupModifier`, `_MaterialModifier`, `Edge` (`View/Transition.swift`).
- Produces: `Edge.Set` (`top`, `leading`, `bottom`, `trailing`, `all`, `horizontal`, `vertical`), `VerticalEdge` (`top`, `bottom`), `SafeAreaRegions` (`container`, `keyboard`, `all`), `SafeAreaPayload { node, mode }`, `SafeAreaPayload.Mode.ignore(edges:regions:)`, `RenderTree.safeAreas`, `RenderTree.setSafeArea(_:_:)`, `RenderTree.hasSafeAreaWork`, `@discardableResult RenderTree.settleSafeArea(viewport:safe:keyboard:margins:) -> Bool`, `RenderTree.sceneFrame(_:) -> Rect?`, `RenderTree.layout(root:constraints:origin:)`, `Scene.safeArea`, `Scene.setSafeArea(_:)`, `FrameSnapshot.safeArea`, `SnapshotBuilder.build(_:root:viewport:safeArea:accessibility:into:)`, `PaintProps.safeAreaEdges`, `View.ignoresSafeArea(_:edges:)`, `_SafeAreaModifier`, `.background(_:cornerRadius:ignoresSafeAreaEdges:)` (RGBA и Material).

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/SafeAreaTests.swift`:

```swift
import Testing
@testable import Blink

private let phone = SIMD2<Float>(390, 844)
private let notch = Insets(top: 59, leading: 0, bottom: 34, trailing: 0)
private let red = RGBA(r: 1, g: 0, b: 0, a: 1)
private let blue = RGBA(r: 0, g: 0, b: 1, a: 1)

@UIActor private func rects(_ s: Scene) -> [Rect] { s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame) }

@UIActor private func scene(_ v: some View, safe: Insets = notch, keyboard: Float = 0) -> Scene {
  let s = Scene(viewport: phone)
  s.setSafeArea(safe)
  if keyboard > 0 { s.setKeyboardInset(keyboard, duration: 0) }
  s.setContent(v)
  s.commit()
  return s
}

@Test @UIActor func rootIsLaidOutInsideTheSafeArea() {
  #expect(rects(scene(Rectangle(fill: .white))) == [Rect(x: 0, y: 59, width: 390, height: 751)])
}

@Test @UIActor func ignoresSafeAreaExtendsFlexibleContentToTheScreenEdges() {
  #expect(rects(scene(Rectangle(fill: .white).ignoresSafeArea())) == [Rect(x: 0, y: 0, width: 390, height: 844)])
}

@Test @UIActor func onlyEdgesTouchingTheSafeAreaExtendAndTheSlotKeepsItsSize() {
  let s = scene(VStack(spacing: 0) {
    Rectangle(fill: .white).ignoresSafeArea().frame(height: 100)
    Rectangle(fill: .black).ignoresSafeArea().frame(height: 100)
    Spacer()
  })
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 390, height: 159), Rect(x: 0, y: 159, width: 390, height: 100)])
}

@Test @UIActor func keyboardRegionDecidesTheBottomEdge() {
  let cases: [(SafeAreaRegions, Float, Float)] = [(.all, 0, 844), (.container, 0, 544), (.keyboard, 59, 810)]
  for (regions, top, bottom) in cases {
    let r = rects(scene(Rectangle(fill: .white).ignoresSafeArea(regions), keyboard: 300))
    #expect(r.first?.origin.y == top && r.first?.maxY == bottom, "\(regions)")
  }
}

@Test @UIActor func insideAScrollNothingExtends() {
  let s = scene(ScrollView { Rectangle(fill: .white).ignoresSafeArea().frame(height: 100) })
  #expect(rects(s).first?.size.y == 100)
}

@Test @UIActor func rightToLeftMapsLeadingToThePhysicalRightEdge() {
  let s = Scene(viewport: SIMD2(844, 390))
  s.setSafeArea(Insets(top: 0, leading: 59, bottom: 21, trailing: 59))     // ландшафт: физические лево/право
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Rectangle(fill: .white).ignoresSafeArea(edges: .leading))
  s.commit()
  #expect(rects(s) == [Rect(x: 59, y: 0, width: 785, height: 369)])
}

@Test @UIActor func backgroundReachesTheScreenEdgeItTouchesUnlessRounded() {
  let s = scene(VStack(spacing: 0) {
    Rectangle(fill: .clear).frame(height: 44).background(red)
    Spacer()
    Rectangle(fill: .clear).frame(height: 50).background(blue, cornerRadius: 8)
  })
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 390, height: 103), Rect(x: 0, y: 760, width: 390, height: 50)])
}

@Test @UIActor func backgroundKeepsItsFrameWhenEdgesAreNotIgnored() {
  let s = scene(VStack(spacing: 0) { Rectangle(fill: .clear).frame(height: 44).background(red, ignoresSafeAreaEdges: []); Spacer() })
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 44)])
}

@Test @UIActor func materialBackdropExtendsTogetherWithItsTint() {
  let s = scene(VStack(spacing: 0) { Spacer(); Rectangle(fill: .clear).frame(height: 60).background(.bar) })
  let backdrops = s.source.snapshot.ops.filter { $0.kind == .backdrop }.map(\.frame)
  #expect(backdrops == [Rect(x: 0, y: 750, width: 390, height: 94)])
  #expect(rects(s) == [Rect(x: 0, y: 750, width: 390, height: 94)])
}

@Test @UIActor func theSameSafeAreaIsQuiet() {
  let s = scene(Rectangle(fill: .white))
  let g = s.source.snapshot.generation
  s.setSafeArea(notch)
  s.commit()
  #expect(s.source.snapshot.generation == g)
}

@Test @UIActor func changingTheSafeAreaRelaysOutInOneCommit() {
  let s = scene(Rectangle(fill: .white).ignoresSafeArea(edges: .bottom), safe: .zero)
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 390, height: 844)])
  s.setSafeArea(notch)
  s.commit()
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 785)])
}

@Test @UIActor func removingTheModifierFreesItsRecord() {
  struct V: View { let on: Bool; var body: some View { if on { Rectangle(fill: .white).ignoresSafeArea() } else { Rectangle(fill: .white) } } }
  let s = scene(V(on: true))
  #expect(s.tree.hasSafeAreaWork)
  s.setContent(V(on: false)); s.commit()
  #expect(!s.tree.hasSafeAreaWork)
  #expect(rects(s) == [Rect(x: 0, y: 59, width: 390, height: 751)])
}
```

`Tests/BlinkTests/HostSafeAreaTests.swift` (iOS; `#if canImport(UIKit)`): host view внутри окна с `UIViewController`, у которого `additionalSafeAreaInsets = UIEdgeInsets(top: 20, left: 0, bottom: 10, right: 0)`; ждём `scene.safeArea` равной `Insets(top: Float(view.safeAreaInsets.top), leading: Float(view.safeAreaInsets.left), bottom: Float(view.safeAreaInsets.bottom), trailing: Float(view.safeAreaInsets.right))` и `view.safeAreaInsets.top >= 20` (`#expect(await eventually { … })`); после `view.detach()` — `scene.safeArea == .zero`. Окно и контроллер — как в оконных тестах `HostScrollTests` (там же — разборка: остановить `FrameLoop`, снять окно).

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — `setSafeArea`, `ignoresSafeArea`, `hasSafeAreaWork`, `ignoresSafeAreaEdges`, `SafeAreaRegions` не определены.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/SafeArea.swift`:

```swift
extension Edge {
  /// Набор краёв (как `Edge.Set` SwiftUI). leading/trailing — логические: в RTL leading — правый край.
  public struct Set: OptionSet, Sendable, Hashable {
    public var rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let top = Set(rawValue: 1)
    public static let leading = Set(rawValue: 2)
    public static let bottom = Set(rawValue: 4)
    public static let trailing = Set(rawValue: 8)
    public static let all: Set = [.top, .leading, .bottom, .trailing]
    public static let horizontal: Set = [.leading, .trailing]
    public static let vertical: Set = [.top, .bottom]
  }
}

/// Край по вертикали (`.safeAreaInset(edge:)`).
public enum VerticalEdge: Sendable, Equatable { case top, bottom }

/// Что безопасная область вычитает (как `SafeAreaRegions` SwiftUI): чёлку, скругления и home indicator — `.container`,
/// клавиатуру — `.keyboard`.
public struct SafeAreaRegions: OptionSet, Sendable, Hashable {
  public var rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let container = SafeAreaRegions(rawValue: 1)
  public static let keyboard = SafeAreaRegions(rawValue: 2)
  public static let all: SafeAreaRegions = [.container, .keyboard]
}

/// Запись safe area у .padding-ноды (решения 2, 5 плана 14). Отступ ноды пишет settleSafeArea, не reconcile.
public struct SafeAreaPayload: Sendable {
  public enum Mode: Equatable, Sendable {
    /// `.ignoresSafeArea`: расширить до края экрана на касающихся краях.
    case ignore(edges: Edge.Set, regions: SafeAreaRegions)
  }
  public internal(set) var node: Int32
  public internal(set) var mode: Mode
}

extension RenderTree {
  /// Запись safe area на .padding-ноде: payload — слот в safeAreas (со своим free list). Изменилась — needsLayout.
  public mutating func setSafeArea(_ i: Int32, _ mode: SafeAreaPayload.Mode) {
    let n = Int(i)
    precondition(nodes[n].kind == .padding, "setSafeArea на ноде \(nodes[n].kind)")
    let slot = nodes[n].payload
    if slot == RenderTree.none {
      let p = SafeAreaPayload(node: i, mode: mode)
      if let s = freeSafeAreas.popLast() { safeAreas[Int(s)] = p; nodes[n].payload = s }
      else { safeAreas.append(p); nodes[n].payload = Int32(safeAreas.count - 1) }
      markNeedsLayout(i)
    } else if safeAreas[Int(slot)].mode != mode {
      safeAreas[Int(slot)].mode = mode
      markNeedsLayout(i)
    }
  }

  /// Нужен ли проход settleSafeArea: есть записи. (Task 2 добавит: или у скролла остались отступы — запись удалили,
  /// их надо снять.)
  public var hasSafeAreaWork: Bool { safeAreas.count > freeSafeAreas.count }

  /// Рамка ноды в координатах сцены по раскладке (без `.offset` и трансформов); nil — нода внутри скролла.
  public func sceneFrame(_ i: Int32) -> Rect? {
    var r = frames[Int(i)]
    var p = nodes[Int(i)].parent
    while p != RenderTree.none {
      let k = Int(p)
      if nodes[k].kind == .scroll || nodes[k].kind == .list { return nil }
      r.origin += frames[k].origin
      p = nodes[k].parent
    }
    return r
  }

  /// После layout (решения 2, 5 плана 14): отступы нод safe area и отступы контента скроллов по свежим рамкам. `safe` —
  /// физические вставки сцены (без клавиатуры), `keyboard` — её вставка. margins — скретч по слотам scrolls. true —
  /// отступ какой-то ноды сменился (нужен ещё проход layout). Без аллокаций при сохранённых ёмкостях.
  @discardableResult
  public mutating func settleSafeArea(viewport: SIMD2<Float>, safe: Insets, keyboard: Float,
                                      margins scratch: inout ContiguousArray<SIMD2<Float>>) -> Bool {
    scratch.removeAll(keepingCapacity: true)
    scratch.append(contentsOf: repeatElement(SIMD2<Float>.zero, count: scrolls.count))
    var changed = false
    var k = 0
    while k < safeAreas.count {
      let e = safeAreas[k]
      k += 1
      let n = e.node
      guard n != RenderTree.none, nodes[Int(n)].flags.contains(.laidOut), !nodes[Int(n)].flags.contains(.ghost) else { continue }
      var want = Insets.zero
      if let f = sceneFrame(n) {
        switch e.mode {
        case .ignore(let edges, let regions):
          let rtl = nodes[Int(n)].flags.contains(.rightToLeft)
          let e = ignoredDepth(f, edges: edges, regions: regions, rtl: rtl, viewport: viewport, safe: safe, keyboard: keyboard)
          want = Insets(top: -e.top, leading: -(rtl ? e.trailing : e.leading), bottom: -e.bottom,
                        trailing: -(rtl ? e.leading : e.trailing))
          // Task 2: глубина верха/низа — в отступы скроллов содержимого, касающихся этих краёв.
        }
      }
      if layoutProps[Int(n)].padding != want {
        var l = layoutProps[Int(n)]
        l.padding = want
        setLayout(n, l)
        changed = true
      }
    }
    // Task 2: применить scratch к scrolls (setScrollMargins).
    return changed
  }

  /// Глубина расширения по физическим краям (leading — левый): край, которого рамка касается (±0.5 pt от края безопасной
  /// области), — до края экрана; низ — до края области без проигнорированных регионов.
  private func ignoredDepth(_ f: Rect, edges: Edge.Set, regions: SafeAreaRegions, rtl: Bool, viewport: SIMD2<Float>,
                            safe: Insets, keyboard: Float) -> Insets {
    let container = regions.contains(.container)
    let left: Edge.Set = rtl ? .trailing : .leading, right: Edge.Set = rtl ? .leading : .trailing
    let bottomInset = max(safe.bottom, keyboard)
    let keep = max(container ? 0 : safe.bottom, regions.contains(.keyboard) ? 0 : keyboard)
    var e = Insets.zero
    if edges.contains(.top), container, f.origin.y <= safe.top + 0.5 { e.top = max(0, f.origin.y) }
    if edges.contains(left), container, f.origin.x <= safe.leading + 0.5 { e.leading = max(0, f.origin.x) }
    if edges.contains(right), container, f.maxX >= viewport.x - safe.trailing - 0.5 { e.trailing = max(0, viewport.x - f.maxX) }
    if edges.contains(.bottom), f.maxY >= viewport.y - bottomInset - 0.5 { e.bottom = max(0, viewport.y - keep - f.maxY) }
    return e
  }
}

extension Rect {
  /// Рамка заливки, растянутая до края экрана на краях из edges, которых она касается (решение 3 плана 14). safe —
  /// вставки кадра (низ — с клавиатурой), физические.
  func extendedToScreen(_ edges: Edge.Set, rtl: Bool, safe: Insets, viewport: SIMD2<Float>) -> Rect {
    let left: Edge.Set = rtl ? .trailing : .leading, right: Edge.Set = rtl ? .leading : .trailing
    var lo = origin, hi = SIMD2(maxX, maxY)
    if edges.contains(.top), lo.y <= safe.top + 0.5 { lo.y = min(lo.y, 0) }
    if edges.contains(left), lo.x <= safe.leading + 0.5 { lo.x = min(lo.x, 0) }
    if edges.contains(.bottom), hi.y >= viewport.y - safe.bottom - 0.5 { hi.y = max(hi.y, viewport.y) }
    if edges.contains(right), hi.x >= viewport.x - safe.trailing - 0.5 { hi.x = max(hi.x, viewport.x) }
    return Rect(origin: lo, size: hi - lo)
  }
}
```

Doc `Scene.commit`/цикла проходов: «до 4 проходов (окна List и safe area)».

`RenderTree.swift`: `public internal(set) var safeAreas: ContiguousArray<SafeAreaPayload> = []`, `var freeSafeAreas: ContiguousArray<Int32> = []` рядом с другими side-массивами; в `free(_:)` — `case .padding: safeAreas[Int(payload)].node = RenderTree.none; freeSafeAreas.append(payload)`; doc `Node.payload` дополнить («.padding → safeAreas»).

`Layout.swift`: `layout(root:constraints:)` → `layout(root:constraints:origin: SIMD2<Float> = .zero)`: `frames[Int(root)].origin = origin` (doc: «Origin корня — `origin` (safe area сцены, решение 1 плана 14)»).

`Scene.swift`:

```swift
  /// Safe area host'а (решение 1 плана 14): физические вставки (leading — левый край). Корень раскладывается без них.
  public private(set) var safeArea = Insets.zero
  /// Скретч отступов скроллов для settleSafeArea (без аллокаций после прогрева).
  private var safeAreaMargins = ContiguousArray<SIMD2<Float>>()

  /// Host (main → UIActor): безопасная область экрана. Та же — ничего.
  public func setSafeArea(_ insets: Insets) {
    guard insets != safeArea else { return }
    safeArea = insets
    tree.markNeedsLayout(root)
    schedule()
  }

  /// Вставки кадра (низ — safe area или клавиатура, что выше).
  private var frameInsets: Insets {
    Insets(top: safeArea.top, leading: safeArea.leading, bottom: max(safeArea.bottom, keyboardInset), trailing: safeArea.trailing)
  }
```

В `commit` цикл проходов:

```swift
      var passLaidOut = false
      if tree.isDirty(root) {
        let i = frameInsets
        let size = SIMD2(max(0, viewport.x - i.leading - i.trailing), max(0, viewport.y - i.top - i.bottom))
        layoutTime += timed(.layout) { tree.layout(root: root, constraints: .tight(size), origin: SIMD2(i.leading, i.top)) }
        laidOut = true
        passLaidOut = true
      }
      // Safe area (решения 2, 5 плана 14): отступы по свежим рамкам; сменился отступ — ещё проход.
      if passLaidOut, tree.hasSafeAreaWork {
        tree.settleSafeArea(viewport: viewport, safe: safeArea, keyboard: keyboardInset, margins: &safeAreaMargins)
      }
      settleLists()
      pass += 1
      guard markListsNeedingRows() || tree.isDirty(root) else { break }
      // Не сошлось за 4 прохода (окна List и safe area) — дособерём следующим commit'ом.
      if pass == 4 { schedule(); break }
```

`SnapshotBuilder.build(tree, root:, viewport:, safeArea: frameInsets, accessibility:, into:)`.

`Props.swift`: в `PaintProps` сразу после `clipsChildren` — `public var safeAreaEdges: Edge.Set` (doc: «Края, где заливка и подложка тянутся до края экрана, если нода его касается (решение 3 плана 14); [] — нет»); параметр init `safeAreaEdges: Edge.Set = []`.

`FrameSnapshot.swift`: `public var safeArea = Insets.zero` (doc: вставки кадра, физические, низ — с клавиатурой); `build(…, safeArea: Insets = .zero, …)` пишет `out.safeArea = safeArea` после `reset`. В `visit` — перед подложкой:

```swift
    // Фон до края экрана (решение 3 плана 14): вне скролла и без трансформа, на краях, которых нода касается.
    var paintFrame = frame
    if p.safeAreaEdges.rawValue != 0, scroll < 0, xform == 0 {
      paintFrame = frame.extendedToScreen(p.safeAreaEdges, rtl: tree.nodes[n].flags.contains(.rightToLeft),
                                          safe: out.safeArea, viewport: out.viewport)
    }
```

и `paintFrame` вместо `frame` в `Op` подложки и в `Op` `.rect` (culling — прежний, по `bound`/`box`).

`Modifiers.swift`:

```swift
  public func background(_ color: RGBA, cornerRadius: Float = 0, ignoresSafeAreaEdges edges: Edge.Set = .all) -> _GroupModifier<Self> {
    .init(paint: PaintProps(fill: color, radii: SIMD4(repeating: cornerRadius), safeAreaEdges: cornerRadius > 0 ? [] : edges),
          content: self)
  }
```

`_MaterialModifier` получает `edges: Edge.Set` и пишет `safeAreaEdges: view.radius > 0 ? [] : view.edges` в обе ветки paint; `background(_ material:cornerRadius:ignoresSafeAreaEdges: = .all)`. Doc обоих: «Касается края безопасной области — заливка тянется до края экрана (как у SwiftUI); скруглённая — нет».

`Sources/Blink/View/SafeAreaModifiers.swift`:

```swift
/// `.ignoresSafeArea` (решение 2 плана 14): .padding-нода, отступ которой ставит Scene после layout. Reconcile layout не
/// пишет — иначе каждая пересборка сбрасывала бы отступ, и commit делал бы лишний проход.
public struct _SafeAreaModifier<Content: View>: PrimitiveView {
  let mode: SafeAreaPayload.Mode
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .padding) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setSafeArea(n, view.mode)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Как `.ignoresSafeArea` у SwiftUI (решение 2 плана 14): на краях, которых view касается, её содержимое тянется до
  /// края экрана. Гибкое содержимое растёт, место view в раскладке прежнее; фиксированный размер ставьте снаружи:
  /// `.ignoresSafeArea().frame(height: 44)`. ponytail: внутри скролла и по `.offset`/трансформу касание не ищется.
  public func ignoresSafeArea(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all) -> _SafeAreaModifier<Self> {
    .init(mode: .ignore(edges: edges, regions: regions), content: self)
  }
}
```

`HostView.swift`:

```swift
  open override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    syncSafeArea()
  }

  /// Main: safe area → сцене (решение 1 плана 14), физически: left → leading.
  private func syncSafeArea() {
    guard let scene else { return }
    let i = safeAreaInsets
    let insets = Insets(top: Float(i.top), leading: Float(i.left), bottom: Float(i.bottom), trailing: Float(i.right))
    Task { @UIActor in scene.setSafeArea(insets) }
  }
```

`attach(scene:)` зовёт `syncSafeArea()` рядом с `syncEnvironment()`; `detachScene` — `Task { @UIActor in old.setSafeArea(.zero) }` рядом со сбросом клавиатуры.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`. Expected: PASS все, прежние тоже (safe area по умолчанию `.zero` — раскладка прежняя). `MemoryLayout<PaintProps>.stride == 128` держится. Затем `DEMO` (сборка; другие сцены теперь раскладываются под чёлкой — визуально ниже, это ожидаемо).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink Tests/BlinkTests
git commit -m "feat: safe area сцены, ignoresSafeArea и фон до края экрана" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 2: Отступы контента скроллов и `.safeAreaInset(edge:)`

**Files:**
- Create: `Tests/BlinkTests/ScrollMarginsTests.swift`
- Modify: `Sources/Blink/Tree/SafeArea.swift` (режим `.inset`, вклады в margins), `Sources/Blink/Tree/Scroll.swift` (margins, List-математика, геометрия), `Sources/Blink/Tree/FrameSnapshot.swift` (`ScrollInfo.margins`, `leading`), `Sources/Blink/View/SafeAreaModifiers.swift` (`safeAreaInset`), `Sources/Blink/View/ScrollController.swift` (края ScrollView), `Sources/Blink/Render/HostView.swift` (contentInset, индикатор), `Tests/BlinkTests/HostScrollTests.swift` (тест зеркала), `Tests/BlinkBenchmarks/ChatBenchmark.swift`

**Interfaces:**
- Consumes: Task 1 (`settleSafeArea`, `sceneFrame`, `SafeAreaPayload`, `_SafeAreaModifier`, `VerticalEdge`), план 13 (`updateListAnchor`, `settleList`, `listTarget`, `setListAnchor`, `reaimListRequest`, `scrollGeometry`, `shift`, `markScrollJump`).
- Produces: `SafeAreaPayload.Mode.inset(edge:spacing:)`, `ScrollPayload.margins: SIMD2<Float>` (x — верх, y — низ), `RenderTree.setScrollMargins(_:_:)`, `FrameSnapshot.ScrollInfo.margins` (в `sameGeometry`), `ScrollGeometry.contentInsets: SIMD2<Double>` (init-параметр со значением по умолчанию `.zero`), `View.safeAreaInset(edge:spacing:content:)`, `_SafeAreaInsetModifier`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ScrollMarginsTests.swift`:

```swift
import Testing
@testable import Blink

private let white = Rectangle(fill: .white)
@UIActor private func rows(_ n: Int) -> some View { List(0..<n, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) } }
@UIActor private func scrollNode(_ s: Scene) -> Int32 { s.tree.scrolls.first { $0.node != RenderTree.none }!.node }
@UIActor private func rects(_ s: Scene) -> [Rect] { s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame) }

private struct Chat: View {
  let bar: Float
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .defaultScrollAnchor(.bottom)
      .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: bar) }
  }
}

@Test @UIActor func bottomInsetBecomesTheListsBottomMarginAndThePinHoldsAboveTheBar() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Chat(bar: 30))
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).margins == SIMD2(0, 30))
  let g = s.tree.scrollGeometry(sc)
  #expect(g.contentInsets == SIMD2(0, 30) && g.isAtBottom && g.distanceToBottom == 0 && g.contentOffset.y == 830)
  s.setContent(Chat(bar: 80)); s.commit()                          // композер вырос — лента прижата над ним
  let h = s.tree.scrollGeometry(sc)
  #expect(s.tree.scroll(sc).margins == SIMD2(0, 80) && h.isAtBottom && h.contentOffset.y == 880)
}

@Test @UIActor func topInsetStartsTheListBelowTheBar() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(rows(50).safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: 30) })
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).offset.y == -30)
  #expect(s.tree.scrollGeometry(sc).isAtTop)
  let info = s.source.snapshot.scrolls[0]
  #expect(info.leading == 30 && info.margins == SIMD2(30, 0))
}

@Test @UIActor func withoutAScrollTheContentSitsAboveTheBar() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(white.safeAreaInset(edge: .bottom, spacing: 10) { Rectangle(fill: .black).frame(height: 30) })
  s.commit()
  #expect(rects(s) == [Rect(x: 0, y: 0, width: 100, height: 160), Rect(x: 0, y: 170, width: 100, height: 30)])
}

@Test @UIActor func ignoringTheTopSafeAreaKeepsRowsBelowTheStatusBar() {
  let s = Scene(viewport: SIMD2(100, 300))
  s.setSafeArea(Insets(top: 50, leading: 0, bottom: 0, trailing: 0))
  s.setContent(rows(50).ignoresSafeArea(edges: .top))
  for _ in 0..<3 { s.commit() }
  let sc = scrollNode(s)
  #expect(s.tree.sceneFrame(sc) == Rect(x: 0, y: 0, width: 100, height: 300))
  #expect(s.tree.scroll(sc).margins == SIMD2(50, 0) && s.tree.scroll(sc).offset.y == -50)
}

@Test @UIActor func insetAndIgnoredDepthAddUp() {
  let s = Scene(viewport: SIMD2(100, 300))
  s.setSafeArea(Insets(top: 50, leading: 0, bottom: 0, trailing: 0))
  s.setContent(rows(50).ignoresSafeArea(edges: .top).safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: 40) })
  for _ in 0..<3 { s.commit() }
  #expect(s.tree.scroll(scrollNode(s)).margins == SIMD2(90, 0))
}

private struct Pane: View {
  let bar: Float
  let controller: ScrollController
  var body: some View {
    ScrollView { Rectangle(fill: .white).frame(height: 1000) }
      .scrollController(controller)
      .safeAreaInset(edge: .top) { Rectangle(fill: .black).frame(height: bar) }
      .safeAreaInset(edge: .bottom) { Rectangle(fill: .black).frame(height: 30) }
  }
}

@Test @UIActor func scrollViewAtTheTopStaysAtTheTopWhenTheMarginChanges() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Pane(bar: 30, controller: c)); s.commit(); s.commit()
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).offset.y == -30)
  s.setContent(Pane(bar: 60, controller: c)); s.commit()
  #expect(s.tree.scroll(sc).offset.y == -60)
  s.scrollOffsets.set(s.tree.scroll(sc).id, SIMD2(0, 200), shift: s.tree.scroll(sc).shift); s.commit()   // main уже применил поправку
  s.setContent(Pane(bar: 30, controller: c)); s.commit()
  #expect(s.tree.scroll(sc).offset.y == 200)                        // прокрученный — остаётся где был
}

@Test @UIActor func scrollViewEdgesAccountForTheMargins() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Pane(bar: 30, controller: c)); s.commit(); s.commit()
  c.scrollTo(edge: .bottom); s.commit()
  #expect(s.tree.scroll(scrollNode(s)).offset.y == 1000 - 200 + 30)
  c.scrollTo(edge: .top); s.commit()
  #expect(s.tree.scroll(scrollNode(s)).offset.y == -30)
}

@Test @UIActor func aZeroHeightBarGivesNoMarginAndThePinFollows() {
  let s = Scene(viewport: SIMD2(100, 200))
  s.setContent(Chat(bar: 30))
  for _ in 0..<3 { s.commit() }
  s.setContent(Chat(bar: 0)); s.commit()
  let sc = scrollNode(s)
  #expect(s.tree.scroll(sc).margins == .zero && s.tree.scroll(sc).offset.y == 800)
}
```

В `HostScrollTests.swift` (iOS): `host(size: SIMD2(100, 200)) { $0.setContent(rows(50).safeAreaInset(edge: .top) { bar 20 }.safeAreaInset(edge: .bottom) { bar 30 }) }` — у UIScrollView зеркала `contentInset.top == 20`, `contentInset.bottom == 30`, `verticalScrollIndicatorInsets == UIEdgeInsets(top: 20, left: 0, bottom: 30, right: 0)`, `contentOffset.y == -20` (`eventuallyOnMain`).

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`. Expected: FAIL — `safeAreaInset`, `margins`, `contentInsets` не определены.

- [ ] **Step 3: Implement**

`SafeAreaPayload.Mode` — добавить `case inset(edge: VerticalEdge, spacing: Float)`. В `settleSafeArea`:

```swift
        case .ignore(let edges, let regions):
          … // как в Task 1, плюс вклад в отступы скроллов:
          let child = live(nodes[Int(n)].firstChild)
          if child != RenderTree.none {
            if e.top > 0 { _ = edgeScrolls(child, top: true, amount: e.top, into: &scratch) }
            if e.bottom > 0 { _ = edgeScrolls(child, top: false, amount: e.bottom, into: &scratch) }
          }
        case .inset(let edge, let spacing):
          let bar = live(nodes[Int(n)].nextSibling)
          let h = bar == RenderTree.none || frames[Int(bar)].size.y <= 0 ? 0 : frames[Int(bar)].size.y + spacing
          let child = live(nodes[Int(n)].firstChild)
          let found = h > 0 && child != RenderTree.none && edgeScrolls(child, top: edge == .top, amount: h, into: &scratch)
          if h > 0, !found { if edge == .top { want.top = h } else { want.bottom = h } }
```

Вкладов у `.inset` нет, если рамки нет (`sceneFrame` nil — внутри скролла): бар всё равно поверх, отступа нет (ponytail в doc модификатора). После цикла:

```swift
    var s = 0
    while s < scrolls.count {
      if scrolls[s].node != RenderTree.none, scrolls[s].margins != scratch[s] { setScrollMargins(scrolls[s].node, scratch[s]) }
      s += 1
    }
```

и хелпер:

```swift
  /// Вертикальные скроллы поддерева c, касающиеся края (top — верх c, иначе низ): им amount в отступ этого края. Спуск —
  /// только в детей, касающихся края (±0.5 pt в координатах родителя); в скролл не заходит, горизонтальный пропускает.
  /// true — нашёлся хоть один. Без аллокаций (рекурсия по глубине дерева).
  mutating func edgeScrolls(_ c: Int32, top: Bool, amount m: Float, into scratch: inout ContiguousArray<SIMD2<Float>>) -> Bool {
    let n = Int(c)
    if nodes[n].kind == .scroll {
      let p = Int(nodes[n].payload)
      guard scrolls[p].axis == .vertical else { return false }
      if top { scratch[p].x += m } else { scratch[p].y += m }
      return true
    }
    let h = frames[n].size.y
    var found = false
    var k = live(nodes[n].firstChild)
    while k != RenderTree.none {
      let f = frames[Int(k)]
      if top ? f.origin.y <= 0.5 : f.maxY >= h - 0.5 { found = edgeScrolls(k, top: top, amount: m, into: &scratch) || found }
      k = live(nodes[Int(k)].nextSibling)
    }
    return found
  }
```

`hasSafeAreaWork` — ещё и «у живого скролла `margins != .zero`» (индексный `while` по `scrolls`): записи удалены, а отступы остались — снять.

`Scroll.swift`: `ScrollPayload.margins: SIMD2<Float> = .zero` (doc: «Отступы контента по вертикали (решение 4 плана 14): x — сверху, y — снизу; пишет settleSafeArea. Видимая часть под барами — [верх + x, низ − y]»).

```swift
  /// Отступы контента скролла s (решение 4 плана 14). ScrollView у верха остаётся у верха — смещение едет поправкой
  /// (shift), контент не уходит под бар; List доводит settleList по якорю и краю.
  public mutating func setScrollMargins(_ s: Int32, _ m: SIMD2<Float>) {
    let p = Int(nodes[Int(s)].payload)
    let old = scrolls[p].margins
    guard old != m else { return }
    scrolls[p].margins = m
    let c = nodes[Int(s)].firstChild
    let isList = c != RenderTree.none && nodes[Int(c)].kind == .list
    if !isList, scrolls[p].axis == .vertical, scrolls[p].offset.y <= -Double(old.x) + 0.5 {
      let d = -Double(m.x) - scrolls[p].offset.y
      if abs(d) >= 0.01 { scrolls[p].offset.y += d; scrolls[p].shift.y += d }
    }
    paintGeneration &+= 1
  }
```

List-математика (все четыре функции) — через один хелпер:

```swift
  /// Видимая часть List под барами (решение 4 плана 14): высота без отступов и верхний отступ. Координаты y' = y + top —
  /// от верха видимой части; края и якорь считаются в них, как раньше без отступов.
  private func listViewport(_ i: Int32) -> (extent: Double, top: Double) {
    let s = nodes[Int(i)].parent
    let m = scrolls[Int(nodes[Int(s)].payload)].margins
    return (Double(frames[Int(s)].size.y) - Double(m.x) - Double(m.y), Double(m.x))
  }
```

- `updateListAnchor`: `let (extent, top) = listViewport(i)`; `let y = offset.y + l.lead + top`; дальше без изменений (lo/hi/край/якорь в y').
- `settleList`: те же `extent`, `top`; `let d = want - (scrolls[sp].offset.y + l.lead + top)`.
- `listTarget`: `extent` — из `listViewport`, в конце `return min(max(y, lo), max(lo, total - extent)) - top` (результат — y верха рамки, как раньше: вызывающие вычитают `lead`).
- `setListAnchor`: `let y = listTarget(i, row:, anchorY:) + top` (сравнения с `hi`/`lo` — в y').
- `reaimListRequest`: `extent` для порога — видимая высота из `listViewport`; цель — `listTarget(…) - l.lead` как раньше.
- `scrollGeometry`: `contentInsets: SIMD2(Double(m.x), Double(m.y))` в обе ветки.

`ScrollGeometry`: `public var contentInsets: SIMD2<Double>` (x — верх, y — низ); `init(…, contentInsets: SIMD2<Double> = .zero)`; `distanceToBottom = contentSize.y + contentInsets.y - containerSize.y - contentOffset.y`; `isAtTop = contentOffset.y <= -contentInsets.x + 1`. Doc полей — «отступы контента (бары, safe area)».

`FrameSnapshot.ScrollInfo`: `public var margins: SIMD2<Float> = .zero` (в `sameGeometry`); `visitScroll`: `margins = sp.margins`; `leading` у List — `lead + top + (bottomAnchored ? max(0, extent' − total) : 0)`, где `extent' = frame.size[m] − margins.x − margins.y`, `top = margins.x`; у ScrollView — `Double(margins.x)`.

`HostView.syncScrollViews`: `let inset = UIEdgeInsets(top: CGFloat(info.leading), left: 0, bottom: CGFloat(info.margins.y), right: 0)`; `let indicators = UIEdgeInsets(top: CGFloat(info.margins.x), left: 0, bottom: CGFloat(info.margins.y), right: 0)`; `if v.verticalScrollIndicatorInsets != indicators { v.verticalScrollIndicatorInsets = indicators }` — внутри заглушённой геометрии (`mirroring`), как `contentInset`.

`ScrollController.scrollEdge` (ScrollView): `case .top: t.y = -Double(sp.margins.x)`, `case .bottom: t.y = max(-Double(sp.margins.x), Double(sp.contentSize.y - size.y + sp.margins.y))`.

`View/SafeAreaModifiers.swift`:

```swift
/// `.safeAreaInset(edge:)` (решение 5 плана 14): бар у края поверх содержимого; вертикальные скроллы содержимого,
/// касающиеся края, получают высоту бара отступом контента (лента уходит под бар), без скроллов — содержимое над баром.
public struct _SafeAreaInsetModifier<Content: View, Bar: View>: View {
  let edge: VerticalEdge
  let spacing: Float
  let content: Content
  let bar: Bar
  public var body: some View {
    ZStack(alignment: edge == .top ? .top : .bottom) {
      _SafeAreaModifier(mode: .inset(edge: edge, spacing: spacing), content: content)
      bar
    }
  }
}

extension View {
  /// Как `.safeAreaInset(edge:spacing:content:)` у SwiftUI — только верх и низ. ponytail: внутри скролла отступа нет
  /// (бар поверх).
  public func safeAreaInset<Bar: View>(edge: VerticalEdge, spacing: Float = 0,
                                       @ViewBuilder content: () -> Bar) -> _SafeAreaInsetModifier<Self, Bar> {
    .init(edge: edge, spacing: spacing, content: self, bar: content())
  }
}
```

`ChatBenchmark.swift`: сцене `chat 1k` — `setSafeArea(Insets(top: 59, leading: 0, bottom: 34, trailing: 0))`, у List — `.ignoresSafeArea(edges: .top)` и `.safeAreaInset(edge: .bottom) { Rectangle(fill: .white).frame(height: 60) }`; asserts аллокаций не меняются.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, `TEST-IOS`, `BENCH`. Expected: PASS; тесты плана 13 (якорь, край, контроллер, геометрия, зеркало) не меняются — без отступов формулы прежние; строки BENCH аллокаций прежние, `chat 1k` печатается.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink Tests
git commit -m "feat: safeAreaInset и отступы контента скроллов под бары" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 3: colorScheme и тёмные материалы

**Files:**
- Create: `Tests/BlinkTests/ColorSchemeTests.swift`
- Modify: `Sources/Blink/View/Environment.swift`, `Sources/Blink/View/Modifiers.swift` (`Material.darkTint`, `_MaterialModifier`), `Sources/Blink/Render/HostView.swift` (trait), `Tests/BlinkTests/HostEnvironmentTests.swift`

**Interfaces:**
- Consumes: `EnvironmentValues`, `Scene.updateEnvironment`, `BlinkHostView.syncEnvironment`, `_MaterialModifier` (Task 1 — с `edges`).
- Produces: `public enum ColorScheme: UInt8, Sendable { case light, dark }`, `EnvironmentValues.colorScheme` (по умолчанию `.light`), `Material.darkTint: RGBA?`, `Material.tint(for: ColorScheme) -> RGBA`.

- [ ] **Step 1: Write the failing tests**

```swift
import Testing
@testable import Blink

@Test @UIActor func darkSchemePicksTheMaterialsDarkTint() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.colorScheme = .dark }
  s.setContent(Rectangle(fill: .clear).background(.bar))
  s.commit()
  let dark = try #require(Material.bar.darkTint)
  #expect(s.source.snapshot.paint.first?.fill == dark)
}

@Test @UIActor func reduceTransparencyMakesTheDarkTintOpaque() throws {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.colorScheme = .dark; $0.accessibilityReduceTransparency = true }
  s.setContent(Rectangle(fill: .clear).background(.regular))
  s.commit()
  let t = try #require(Material.regular.darkTint)
  #expect(s.source.snapshot.paint.first?.fill == RGBA(r: t.r, g: t.g, b: t.b, a: 1))
}

@Test @UIActor func customMaterialWithoutDarkTintKeepsItsTint() {
  let m = Material(radius: 10, tint: RGBA(r: 0.2, g: 0.2, b: 0.2, a: 0.5))
  #expect(m.tint(for: .dark) == m.tint)
}
```

`HostEnvironmentTests.swift` (iOS): `view.overrideUserInterfaceStyle = .dark` → `#expect(await eventually { scene.environment.colorScheme == .dark })`; `.light` → обратно.

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`. Expected: FAIL — `colorScheme`, `darkTint` не определены.

- [ ] **Step 3: Implement**

`Environment.swift`: `public enum ColorScheme: UInt8, Sendable { case light, dark }`; в `EnvironmentValues` — `public var colorScheme = ColorScheme.light` (doc: «Тема (решение 6 плана 14): host пишет из `userInterfaceStyle`; материалы берут тонировку по ней»). Doc `Scene.updateEnvironment`: host владеет и colorScheme.

`Modifiers.swift`:

```swift
public struct Material: Equatable, Sendable {
  public var radius: Float
  public var saturation: Float
  public var tint: RGBA
  /// Тонировка в тёмной теме (решение 6 плана 14); nil — та же, что в светлой.
  public var darkTint: RGBA?
  public init(radius: Float, saturation: Float = 1.8, tint: RGBA, darkTint: RGBA? = nil) { … }
  public func tint(for scheme: ColorScheme) -> RGBA { scheme == .dark ? darkTint ?? tint : tint }
  public static let ultraThin = Material(radius: 12, tint: RGBA(r: 1, g: 1, b: 1, a: 0.25), darkTint: RGBA(r: 0.08, g: 0.08, b: 0.1, a: 0.3))
  public static let thin = Material(radius: 16, tint: RGBA(r: 1, g: 1, b: 1, a: 0.4), darkTint: RGBA(r: 0.1, g: 0.1, b: 0.12, a: 0.45))
  public static let regular = Material(radius: 20, tint: RGBA(r: 1, g: 1, b: 1, a: 0.55), darkTint: RGBA(r: 0.11, g: 0.11, b: 0.13, a: 0.6))
  public static let thick = Material(radius: 24, tint: RGBA(r: 1, g: 1, b: 1, a: 0.7), darkTint: RGBA(r: 0.12, g: 0.12, b: 0.14, a: 0.75))
  public static let bar = Material(radius: 20, tint: RGBA(r: 0.97, g: 0.97, b: 0.98, a: 0.8), darkTint: RGBA(r: 0.1, g: 0.1, b: 0.11, a: 0.8))
}
```

(ponytail в doc: тёмные тонировки — на глаз, калибровочная ручка.) `_MaterialModifier._reconcile`: `let env = r.store.environments[Int(r.env)]`; `let t = view.material.tint(for: env.colorScheme)`; дальше как было.

`HostView.swift`: в `registerForTraitChanges` — `UITraitUserInterfaceStyle.self`; в `syncEnvironment` — `let scheme: ColorScheme = traitCollection.userInterfaceStyle == .dark ? .dark : .light` и `e.colorScheme = scheme`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, `TEST-IOS`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git commit -am "feat: colorScheme из traits и тёмные материалы" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 4: `.onGeometryChange` — рамка view в сцене

**Files:**
- Create: `Sources/Blink/View/Geometry.swift`, `Tests/BlinkTests/GeometryChangeTests.swift`
- Modify: `Sources/Blink/Tree/RenderTree.swift` (`NodeFlags.watchesGeometry`, `setWatchesGeometry`), `Sources/Blink/Tree/FrameSnapshot.swift` (`geometry`), `Sources/Blink/Tree/Scene.swift` (оценка после publish), `Sources/Blink/View/ScrollObservers.swift` (`PendingObserver`), `Sources/Blink/View/Lifecycle.swift` (`pendingObservers`, `geometry`)

**Interfaces:**
- Consumes: `SceneHooks.pendingObservers`/`drain`, `ElementBox.willFree`, `Reconciler.match/place/children/finish`, `Scene.commit` (после `evaluateScrollWatchers`), `FrameSnapshot.ScrollInfo.delta`.
- Produces: `GeometryProxy { size: SIMD2<Float>, frame: Rect }`, `View.onGeometryChange(for:of:action:)` (два варианта), `_GeometryModifier`, `GeometryBox`, `PendingObserver` (база наблюдателей; `AnyScrollObserver: PendingObserver`), `SceneHooks.geometry: [Int32: GeometryBox]`, `FrameSnapshot.GeometryItem { node: Int32, frame: Rect }`, `FrameSnapshot.geometry`, `NodeFlags.watchesGeometry` (64), `RenderTree.setWatchesGeometry(_:_:)`.

- [ ] **Step 1: Write the failing tests**

```swift
import Testing
@testable import Blink

@UIActor private final class Log {
  var frames: [Rect] = []
  var pairs: [String] = []
}

private struct Column: View {
  let log: Log
  let top: Float
  let color: RGBA
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: color).frame(height: top)
      Rectangle(fill: .black).frame(height: 10)
        .onGeometryChange(for: Rect.self, of: { $0.frame }) { log.frames.append($0) }
      Spacer()
    }
  }
}

@Test @UIActor func actionFiresWithTheInitialFrameAndOnEveryChange() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Column(log: log, top: 20, color: .white)); s.commit()
  #expect(log.frames == [Rect(x: 0, y: 20, width: 100, height: 10)])
  s.setContent(Column(log: log, top: 30, color: .white)); s.commit()
  #expect(log.frames.last == Rect(x: 0, y: 30, width: 100, height: 10) && log.frames.count == 2)
  s.setContent(Column(log: log, top: 30, color: RGBA(r: 1, g: 0, b: 0, a: 1))); s.commit()   // кадр новый, рамка та же
  #expect(log.frames.count == 2)
}

@Test @UIActor func oldAndNewVariantStartsWithEqualValues() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack(spacing: 0) {         // в стеке: у корня tight-constraints растянули бы обёртку на весь экран
    Rectangle(fill: .white).frame(height: 40)
      .onGeometryChange(for: Float.self, of: { $0.size.y }) { old, new in log.pairs.append("\(old)→\(new)") }
    Spacer()
  })
  s.commit()
  #expect(log.pairs == ["40.0→40.0"])
}

@Test @UIActor func frameInsideAScrollFollowsTheScrollOffset() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(ScrollView {
    Rectangle(fill: .white).frame(height: 50)
    Rectangle(fill: .black).frame(height: 10).onGeometryChange(for: Rect.self, of: { $0.frame }) { log.frames.append($0) }
    Rectangle(fill: .white).frame(height: 500)
  })
  s.commit()
  #expect(log.frames.last?.origin.y == 50)
  let id = s.tree.scrolls.first { $0.node != RenderTree.none }!.id
  s.scrollOffsets.set(id, SIMD2(0, 20)); s.commit()
  #expect(log.frames.last?.origin.y == 30)
}

@Test @UIActor func frameIsInSceneCoordinatesUnderTheSafeArea() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 200))
  s.setSafeArea(Insets(top: 40, leading: 0, bottom: 0, trailing: 0))
  s.setContent(Column(log: log, top: 0, color: .white)); s.commit()
  #expect(log.frames.last?.origin.y == 40)
}

@Test @UIActor func removingTheViewUnregistersItsWatcher() {
  struct V: View { let log: Log; let on: Bool; var body: some View {
    if on { Rectangle(fill: .white).onGeometryChange(for: Rect.self, of: { $0.frame }) { log.frames.append($0) } }
    else { Rectangle(fill: .white) }
  } }
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(V(log: log, on: true)); s.commit()
  #expect(s.hooks.geometry.count == 1)
  s.setContent(V(log: log, on: false)); s.commit()
  #expect(s.hooks.geometry.isEmpty && s.source.snapshot.geometry.isEmpty)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`. Expected: FAIL — `onGeometryChange`, `hooks.geometry`, `snapshot.geometry` не определены.

- [ ] **Step 3: Implement**

`ScrollObservers.swift`: `@UIActor class PendingObserver { func fire() {} }`; `AnyScrollObserver: PendingObserver` (прежний `fire()` — override). `Lifecycle.swift`: `var pendingObservers: ContiguousArray<PendingObserver>`; `var geometry: [Int32: GeometryBox] = [:]` (doc: «Наблюдатели рамок по ноде (решение 7 плана 14)»).

`RenderTree.swift`: `NodeFlags.watchesGeometry = NodeFlags(rawValue: 64)` (doc: «SnapshotBuilder пишет рамку ноды в `geometry` (решение 7 плана 14)»); `public mutating func setWatchesGeometry(_ i: Int32, _ on: Bool)` — ставит/снимает флаг, при смене `paintGeneration &+= 1`.

`FrameSnapshot.swift`:

```swift
  /// Рамка наблюдаемой ноды (решение 7 плана 14): в координатах сцены под смещениями UIActor.
  public struct GeometryItem: Equatable, Sendable {
    public var node: Int32
    public var frame: Rect
  }
  public internal(set) var geometry: ContiguousArray<GeometryItem> = []   // + reset
```

В `visit`, после вычисления `box` и до `hit`-op'а:

```swift
    // Геометрия (решение 7 плана 14): рамка (под трансформом — образ в своём скролле) минус сдвиги объемлющих скроллов.
    if live, tree.nodes[n].flags.contains(.watchesGeometry) {
      var f = box
      var k = scroll
      while k >= 0 { f.origin -= out.scrolls[Int(k)].delta(out.scrolls[Int(k)].offset); k = out.scrolls[Int(k)].parent }
      out.geometry.append(FrameSnapshot.GeometryItem(node: i, frame: f))
    }
```

`Sources/Blink/View/Geometry.swift`:

```swift
/// Геометрия view для `.onGeometryChange` (решение 7 плана 14): размер и рамка в координатах сцены (экрана host'а).
public struct GeometryProxy: Equatable, Sendable {
  public var frame: Rect
  public var size: SIMD2<Float> { frame.size }
  public init(frame: Rect) { self.frame = frame }
}

@UIActor class AnyGeometryObserver: PendingObserver {
  func evaluate(_ g: GeometryProxy) -> Bool { false }
}

/// Наблюдатель со значением T: первое значение — действие с old == new, дальше — на каждой смене.
@UIActor final class GeometryObserver<T: Equatable>: AnyGeometryObserver {
  var of: @UIActor (GeometryProxy) -> T
  var action: @UIActor (T, T) -> Void
  private var last: T?
  private var change: (T, T)?
  init(of: @escaping @UIActor (GeometryProxy) -> T, action: @escaping @UIActor (T, T) -> Void) { self.of = of; self.action = action }
  override func evaluate(_ g: GeometryProxy) -> Bool {
    let v = of(g)
    defer { last = v }
    if let old = last {
      guard old != v else { return false }
      change = (old, v)
    } else {
      change = (v, v)
    }
    return true
  }
  override func fire() {
    guard let (old, new) = change else { return }
    change = nil
    action(old, new)
  }
}

/// Бокс `.onGeometryChange`: наблюдатель и регистрация по ноде в SceneHooks; отписывается при удалении элемента.
@UIActor final class GeometryBox: ElementBox {
  var node: Int32 = RenderTree.none
  var observer: AnyGeometryObserver?
  weak var hooks: SceneHooks?
  override func willFree() { hooks?.geometry[node] = nil }
}

/// Нода .zstack с флагом watchesGeometry вокруг content (как обёртка жеста).
public struct _GeometryModifier<Content: View, T: Equatable>: PrimitiveView {
  let of: @UIActor (GeometryProxy) -> T
  let action: @UIActor (T, T) -> Void
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { GeometryBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: GeometryBox.self)
    let n = r.store.elements[Int(e)].node
    if let o = box.observer as? GeometryObserver<T> { o.of = view.of; o.action = view.action }
    else { box.observer = GeometryObserver(of: view.of, action: view.action) }
    if created {
      box.node = n
      box.hooks = r.hooks
      r.hooks?.geometry[n] = box
      r.tree.setWatchesGeometry(n, true)
    }
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Как `.onGeometryChange(for:of:action:)` у SwiftUI: of — выжимка из геометрии, action(old, new) — на первом значении
  /// (old == new) и на каждой смене, после commit'а. Рамка — в координатах сцены с учётом прокрутки. Действие, пишущее
  /// @State на каждом кадре прокрутки, пересобирает view каждый кадр — частые значения держите вне @State (класс в @State).
  public func onGeometryChange<T: Equatable>(for _: T.Type, of: @escaping @UIActor (GeometryProxy) -> T,
                                             action: @escaping @UIActor (T, T) -> Void) -> _GeometryModifier<Self, T> {
    .init(of: of, action: action, content: self)
  }
  public func onGeometryChange<T: Equatable>(for type: T.Type, of: @escaping @UIActor (GeometryProxy) -> T,
                                             action: @escaping @UIActor (T) -> Void) -> _GeometryModifier<Self, T> {
    onGeometryChange(for: type, of: of) { _, new in action(new) }
  }
}
```

`Scene.swift` — после `evaluateScrollWatchers()`:

```swift
  /// После publish (решение 7 плана 14): наблюдатели рамок по записям кадра; сменилось — действие в очередь. Без
  /// наблюдателей — ничего; без аллокаций (словарь по ноде).
  private func evaluateGeometryWatchers() {
    guard !hooks.geometry.isEmpty else { return }
    var i = 0
    while i < back.geometry.count {
      let g = back.geometry[i]
      i += 1
      if let b = hooks.geometry[g.node], let o = b.observer, o.evaluate(GeometryProxy(frame: g.frame)) {
        hooks.pendingObservers.append(o)
      }
    }
  }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, `TEST-IOS`. Expected: PASS; тесты наблюдателей скролла не меняются.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink Tests/BlinkTests
git commit -m "feat: onGeometryChange — рамка view в сцене" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 5: Заслоны, предки-цели, `.contentShape()`, `.allowsHitTesting`, блокировка UIKit-зеркал

**Files:**
- Create: `Sources/Blink/View/HitTesting.swift`, `Tests/BlinkTests/OcclusionTests.swift`
- Modify: `Sources/Blink/Tree/Props.swift` (`GestureMask.occluder`), `Sources/Blink/Tree/RenderTree.swift` (`NodeFlags.noHits`, `setHitTesting`), `Sources/Blink/Tree/FrameSnapshot.swift` (`HitTarget.end`, `occluder`, `IslandItem.order/interactive`, `ScrollInfo.interactive`, `interactive` в `visit`/`visitScroll`), `Sources/Blink/Tree/HitTest.swift`, `Sources/Blink/Render/SnapshotSource.swift` (`isCovered`), `Sources/Blink/Render/HostView.swift` (`hitTest`, interactive), `Tests/BlinkTests/HitTestTests.swift`, `Tests/BlinkTests/HostIslandTests.swift` / `HostScrollTests.swift` (iOS)

**Interfaces:**
- Consumes: `SnapshotBuilder.visit`, `HitTester.hit`, `BlinkHostView.syncScrollViews/syncIslands/islandViews/scrollViews`, `_GroupModifier`.
- Produces: `GestureMask.occluder` (8), `FrameSnapshot.HitTarget.end: Int32`, `HitTarget.occluder: UInt32` (`UInt32.max`), `HitTester.topmost(_:deltas:at:) -> Int?` (индекс op'а), `FrameSnapshot.IslandItem.order: Int32`, `.interactive: Bool`, `ScrollInfo.interactive: Bool` (в `sameGeometry`), `NodeFlags.noHits` (128), `RenderTree.setHitTesting(_:_:)`, `View.contentShape()`, `View.allowsHitTesting(_:)`, `_HitTestingModifier`, `SnapshotSource.isCovered(scroll:island:at:) -> Bool`, `BlinkHostView.hitTest(_:with:)` override.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/OcclusionTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Log { var names: [String] = [] }

@UIActor private func fire(_ s: Scene, _ kind: GestureEvent.Kind, at p: SIMD2<Float>) {
  if let id = s.source.hitTest(p, mask: kind.mask) { s.handle(GestureEvent(kind: kind, target: id, location: p)) }
}

@UIActor private func scene(_ v: some View) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100)); s.setContent(v); s.commit(); return s
}

@Test @UIActor func aTargetAboveBlocksTargetsBelowItForOtherGestures() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onDrag { _ in log.names.append("card") }
    Rectangle(fill: .black).frame(width: 40, height: 40).onTapGesture { log.names.append("badge") }
  })
  fire(s, .dragChanged, at: SIMD2(50, 50))        // под значком — драг не проходит к карточке
  fire(s, .dragChanged, at: SIMD2(5, 5))          // мимо значка — карточка
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["card", "badge"])
}

@Test @UIActor func anAncestorTakesTheGestureItsChildDoesNotHandle() {
  let log = Log()
  let s = scene(Rectangle(fill: .white).onTapGesture { log.names.append("button") }.padding(10)
    .onDrag { _ in log.names.append("row") })
  fire(s, .dragChanged, at: SIMD2(50, 50))
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["row", "button"])
}

@Test @UIActor func contentShapeBlocksWithoutGestures() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onTapGesture { log.names.append("below") }
    Rectangle(fill: .clear).frame(width: 40, height: 40).contentShape()
  })
  fire(s, .tap, at: SIMD2(50, 50))
  fire(s, .tap, at: SIMD2(5, 5))
  #expect(log.names == ["below"])
}

@Test @UIActor func allowsHitTestingFalseLetsTouchesThrough() {
  let log = Log()
  let s = scene(ZStack {
    Rectangle(fill: .white).onTapGesture { log.names.append("below") }
    Rectangle(fill: .black).onTapGesture { log.names.append("above") }.allowsHitTesting(false)
  })
  fire(s, .tap, at: SIMD2(50, 50))
  #expect(log.names == ["below"])
  #expect(s.source.snapshot.hits.count == 1)                     // у выключенного поддерева hit-op'а нет
}

@Test @UIActor func disabledScrollIsNotInteractive() {
  let s = scene(ScrollView { Rectangle(fill: .white).frame(height: 500) }.allowsHitTesting(false))
  #expect(s.source.snapshot.scrolls.first?.interactive == false)
}

@Test @UIActor func hitTargetEndCoversTheSubtree() {
  let s = scene(Rectangle(fill: .white).onTapGesture {}.padding(10).onDrag { _ in })
  let ops = s.source.snapshot.ops
  let hits = ops.indices.filter { ops[$0].kind == .hit }
  #expect(hits.count == 2)
  let outer = s.source.snapshot.hits[Int(ops[hits[0]].paint)]
  #expect(outer.end > Int32(hits[1]) && outer.end <= Int32(ops.count))
}
```

`HitTestTests.swift`: тесты, закреплявшие старое правило «цель с подходящей маской под другой целью всё равно находится», переписать под решение 8 (записать в отчёте, какие и почему).

iOS (`HostScrollTests.swift` или новый файл рядом): `host(size: SIMD2(100, 200)) { $0.setContent(ZStack { ScrollView { Rectangle(fill: .white).frame(height: 1000) }; Rectangle(fill: .black).frame(height: 50).onTapGesture {} }) }`; дождаться UIScrollView зеркала `sv`; `view.hitTest(CGPoint(x: 50, y: 100), with: nil) === view` (под плашкой по центру, 75…125), `view.hitTest(CGPoint(x: 50, y: 10), with: nil) === sv`. Тот же сценарий с островом из `HostIslandTests` под плашкой: касание острова под плашкой — host, вне её — остров. `ScrollView{…}.allowsHitTesting(false)` → `sv.isUserInteractionEnabled == false`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`. Expected: FAIL — `contentShape`, `allowsHitTesting`, `end`, `interactive` не определены; `aTargetAboveBlocks…` находит карточку.

- [ ] **Step 3: Implement**

`Props.swift`: `public static let occluder = GestureMask(rawValue: 8)` (doc: «Заслон без жестов (`.contentShape()`, решение 8 плана 14): hit-op есть, ни одной маске жеста не отвечает»).

`FrameSnapshot.swift`: `HitTarget` — `public var end: Int32` (doc: «Индекс op'а сразу за поддеревом цели: hit-op'ы с индексом в (свой, end) — её потомки (решение 8 плана 14)»), `public static let occluder: UInt32 = .max`. `visit` получает параметр `interactive: Bool` (корень — `true`; `visitScroll` — тоже): `let interactive = interactive && !tree.nodes[n].flags.contains(.noHits)`; hit-op — только при `interactive`. Конец поддерева цели:

```swift
    var hitIndex = -1
    if live, interactive, p.hitID != 0, !p.hitMask.isEmpty, box.intersects(clip) {
      out.ops.append(Op(kind: .hit, …))
      out.hits.append(FrameSnapshot.HitTarget(id: p.hitID, mask: p.hitMask, end: 0))
      hitIndex = out.hits.count - 1
    }
    // На уровне функции, ДО defer'а группы: defer'ы — LIFO, этот отработает последним — после детей и popGroup.
    defer { if hitIndex >= 0 { out.hits[hitIndex].end = Int32(out.ops.count) } }
```

(`defer` внутри `if` отработал бы сразу на выходе из блока — только на уровне функции.) `IslandItem`: `public var order: Int32` (= `Int32(out.ops.count)` в момент записи), `public var interactive: Bool`. `ScrollInfo.interactive = true` по умолчанию; `visitScroll` пишет флаг; в `sameGeometry`.

`RenderTree.swift`: `NodeFlags.noHits = NodeFlags(rawValue: 128)` (doc: «`.allowsHitTesting(false)`: поддерево без hit-op'ов, острова и скроллы без касаний»); `setHitTesting(_ i: Int32, _ enabled: Bool)` — флаг, при смене `paintGeneration &+= 1`.

`HitTest.swift`:

```swift
  /// Индекс верхнего hit-op'а (цель или заслон), содержащего p, с учётом clip'ов, сдвигов скроллов и трансформов; nil —
  /// ничего hit-testable (решение 8 плана 14). Прежний цикл `hit`, только без фильтра по маске.
  public static func topmost(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>> = [], at p: SIMD2<Float>) -> Int? { … }

  /// Цель жеста mask в p (решение 8 плана 14): верхний hit-op решает — его маска подходит — он; иначе ближайший
  /// объемлющий (hit-op с индексом раньше и `end` дальше) с подходящей маской; иначе nil — цели ниже заслонены.
  public static func hit(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>> = [], at p: SIMD2<Float>,
                         mask: GestureMask) -> UInt32? {
    guard let top = topmost(s, deltas: deltas, at: p) else { return nil }
    let t = s.hits[Int(s.ops[top].paint)]
    if !t.mask.isDisjoint(with: mask) { return t.id }
    var found: UInt32?
    var i = 0
    while i < top {
      let op = s.ops[i]
      if op.kind == .hit {
        let a = s.hits[Int(op.paint)]
        if a.end > Int32(top), !a.mask.isDisjoint(with: mask) { found = a.id }   // pre-order: позже — глубже
      }
      i += 1
    }
    return found
  }
```

Doc-комментарий `HitTester`: снять ponytail «ноды без целей не заслоняют» → «заливки без жестов не заслоняют — `.contentShape()`».

`View/HitTesting.swift`:

```swift
/// `.allowsHitTesting(_:)` (решение 8 плана 14): нода .zstack с флагом noHits.
public struct _HitTestingModifier<Content: View>: PrimitiveView {
  let enabled: Bool
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, _) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setHitTesting(n, view.enabled)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Как `.allowsHitTesting` у SwiftUI: false — поддерево не принимает касаний (жесты, острова, прокрутка), касание идёт
  /// тому, что под ним.
  public func allowsHitTesting(_ enabled: Bool) -> _HitTestingModifier<Self> { .init(enabled: enabled, content: self) }

  /// Заслон (решение 8 плана 14): рамка view принимает касания без жестов — цели под ней их не получают (модальная
  /// панель, подложка меню). В Blink hit-область — всегда рамка, форма не нужна.
  public func contentShape() -> _GroupModifier<Self> {
    .init(paint: PaintProps(hitID: HitTarget.occluder, hitMask: .occluder), content: self)
  }
}
```

(`HitTarget` — `FrameSnapshot.HitTarget`; при необходимости typealias.)

`SnapshotSource.swift`:

```swift
  /// Main (host hitTest, решение 8 плана 14): нарисовано ли hit-testable над UIScrollView скролла `scroll` (после его
  /// popScroll) или над островом `island` (op'ы с индексом ≥ его order) в точке p — тогда касание host'у.
  public func isCovered(scroll: UInt32?, island: UInt32?, at p: SIMD2<Float>) -> Bool {
    let s = latest.withLock { $0 }
    var deltas = ContiguousArray<SIMD2<Float>>()
    _ = scrollOffsets.deltas(for: s.scrolls, into: &deltas)
    guard let top = HitTester.topmost(s, deltas: deltas, at: p) else { return false }
    if let island {
      guard let item = s.islands.first(where: { $0.id == island }) else { return false }
      return top >= Int(item.order)
    }
    guard let scroll, let k = s.scrolls.firstIndex(where: { $0.id == scroll }) else { return false }
    guard let pop = s.ops.firstIndex(where: { $0.kind == .popScroll && $0.paint == Int32(k) }) else { return false }
    return top > pop
  }
```

`HostView.swift`:

```swift
  /// Модальная блокировка (решение 8 плана 14): UIKit нашёл UIScrollView зеркала или остров, а над ним нарисовано
  /// hit-testable — касание host'у (его распознаватели найдут цель по snapshot'у), прокрутка и поле под оверлеем молчат.
  /// ponytail: вложенный скролл под заслоном внутри внешнего — касание уходит host'у целиком (внешний тоже не едет).
  open override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let v = super.hitTest(point, with: event)
    guard let scene, let v, v !== self else { return v }
    let q = SIMD2(Float(point.x), Float(point.y))
    var u: UIView? = v
    while let w = u, w !== self {
      if let sv = w as? BlinkScrollView { return scene.source.isCovered(scroll: sv.id, island: nil, at: q) ? self : v }
      if let id = islandViews.first(where: { $0.value.view === w })?.key {
        return scene.source.isCovered(scroll: nil, island: id, at: q) ? self : v
      }
      u = w.superview
    }
    return v
  }
```

`syncScrollViews`: `if v.isUserInteractionEnabled != info.interactive { v.isUserInteractionEnabled = info.interactive }`; `syncIslands`: `slot.view.isUserInteractionEnabled = item.interactive`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, `TEST-IOS`. Expected: PASS (с переписанными под решение 8 старыми тестами — перечислить в отчёте).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink Tests/BlinkTests
git commit -m "feat: заслоны и предки в hit-test, contentShape, allowsHitTesting, блокировка зеркал под оверлеем" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 6: `delay`, `repeatCount`, `repeatForever`

**Files:**
- Create: `Tests/BlinkTests/AnimationRepeatTests.swift`
- Modify: `Sources/Blink/Tree/Animation.swift`, `Sources/Blink/Tree/AnimationTable.swift` (снятие вечных записей), `Sources/Blink/Tree/RenderTree.swift` (`beginRemoval`)

**Interfaces:**
- Consumes: `Animation.value/velocity/isSettled`, `AnimationTable` (записи по ноде, `write`, `refreshAnimatingFlag`), `RenderTree.beginRemoval`.
- Produces: `Animation.delay(_:) -> Animation`, `.repeatCount(_:autoreverses:) -> Animation`, `.repeatForever(autoreverses:) -> Animation`, `Animation.repeatsForever: Bool`, `RenderTree.dropForeverAnimations(_:)`.

- [ ] **Step 1: Write the failing tests**

```swift
import Testing
@testable import Blink

private let from = SIMD4<Float>(0, 0, 0, 0), to = SIMD4<Float>(10, 0, 0, 0)

@Test func delayHoldsTheStartValue() {
  let a = Animation.linear(duration: 1).delay(0.5)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 0.25) == from)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 1).x == 5)
  #expect(!a.isSettled(from: from, to: to, velocity: .zero, at: 1.4))
  #expect(a.isSettled(from: from, to: to, velocity: .zero, at: 1.5))
}

@Test func repeatCountAutoreversesAndSettlesAfterAllCycles() {
  let a = Animation.linear(duration: 1).repeatCount(3, autoreverses: true)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 0.25).x == 2.5)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 1.25).x == 7.5)    // обратный ход
  #expect(a.value(from: from, to: to, velocity: .zero, at: 2.25).x == 2.5)
  #expect(!a.isSettled(from: from, to: to, velocity: .zero, at: 2.9))
  #expect(a.isSettled(from: from, to: to, velocity: .zero, at: 3))
}

@Test func repeatWithoutAutoreverseRestartsFromTheStart() {
  let a = Animation.linear(duration: 1).repeatCount(2, autoreverses: false)
  #expect(a.value(from: from, to: to, velocity: .zero, at: 1.25).x == 2.5)
}

@Test func repeatForeverNeverSettlesAndItsVelocityFlipsOnTheWayBack() {
  let a = Animation.linear(duration: 1).repeatForever()
  #expect(a.repeatsForever && !a.isSettled(from: from, to: to, velocity: .zero, at: 1000))
  #expect(a.velocity(from: from, to: to, velocity: .zero, at: 0.5).x > 0)
  #expect(a.velocity(from: from, to: to, velocity: .zero, at: 1.5).x < 0)
}

@Test @UIActor func aForeverAnimationKeepsTheTreeAnimatingUntilReplaced() {
  var t = RenderTree()
  let n = t.makeNode(.rect, paint: PaintProps(fill: .white))
  t.setPaint(n, PaintProps(fill: .white, opacity: 0.2), animation: .linear(duration: 0.5).repeatForever(), time: 0)
  t.tickAnimations(at: 100)
  #expect(t.isAnimating)
  t.setPaint(n, PaintProps(fill: .white, opacity: 1), animation: nil, time: 100)
  #expect(!t.isAnimating)
}

@Test @UIActor func aGhostDropsItsForeverAnimationsAndLeaves() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let n = t.makeNode(.rect, paint: PaintProps(fill: .white))
  t.insertChild(n, into: root, after: RenderTree.none)
  t.setPaint(n, PaintProps(fill: .white, opacity: 0.2), animation: .linear(duration: 0.5).repeatForever(), time: 0)
  t.beginRemoval(n)
  #expect(t.nodes[Int(n)].kind == .free)            // вечная запись снята — ждать нечего, нода ушла сразу
}
```

(Имена `isAnimating`, `insertChild(_:into:after:)` — сверить с `RenderTree`; при расхождении взять существующие.)

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`. Expected: FAIL — `delay`, `repeatCount`, `repeatForever`, `repeatsForever` не определены.

- [ ] **Step 3: Implement**

`Animation.swift`:

```swift
  /// Задержка старта, с (решение 9 плана 14): до неё значение — from.
  public private(set) var delay: Double = 0
  /// Сколько раз пройти кривую: 1 — без повтора, Int.max — вечно.
  public private(set) var repeats = 1
  /// Чётные проходы — обратно.
  public private(set) var autoreverses = false

  public func delay(_ seconds: Double) -> Animation { var a = self; a.delay = max(0, seconds); return a }
  /// Как `repeatCount(_:autoreverses:)` у SwiftUI; только у кривых (у пружины повтора нет — precondition).
  public func repeatCount(_ n: Int, autoreverses: Bool = true) -> Animation {
    precondition(n >= 1, "repeatCount: n ≥ 1")
    precondition(duration != nil, "повтор — только у кривых, не у пружины")
    var a = self; a.repeats = n; a.autoreverses = autoreverses; return a
  }
  /// Как `repeatForever(autoreverses:)` у SwiftUI: не оседает никогда — снимается сменой значения или уходом ноды.
  public func repeatForever(autoreverses: Bool = true) -> Animation { repeatCount(.max, autoreverses: autoreverses) }
  public var repeatsForever: Bool { repeats == .max }

  /// Длительность одного прохода кривой; у пружины — nil.
  var duration: Double? {
    switch kind {
    case .curve(_, _, _, _, let d), .easing(_, let d): d
    case .spring: nil
    }
  }

  /// Время внутри текущего прохода (решение 9 плана 14): минус задержка, по модулю прохода, обратный ход — зеркально;
  /// после последнего прохода — конец последнего (обратного — начало).
  func local(_ t: Double) -> Double {
    let t = t - delay
    guard repeats > 1, let d = duration, d > 0, t > 0 else { return t }
    if repeats != .max, t >= Double(repeats) * d { return autoreverses && repeats % 2 == 0 ? 0 : d }
    let k = (t / d).rounded(.down)
    let u = t - k * d
    return autoreverses && Int(k) % 2 == 1 ? d - u : u
  }
```

`value(…at t:)` начинается с `let t = local(t)`; `velocity` уже зовёт `value` — не трогать (центральная разность по внешнему времени сама даёт знак обратного хода; `max(0, t)` там — по внешнему времени). `isSettled(…at:value:)`: для кривых — `repeatsForever ? false : t - delay >= Double(repeats) * d`; для пружины — `let t = t - delay` перед прежними проверками (и `t < 0` → false).

`RenderTree`/`AnimationTable`: `mutating func dropForeverAnimations(_ i: Int32)` — снять записи ноды i с `animation.repeatsForever`, записав presentation = `to` (как у осевшей записи в tick'е), и обновить флаг `.animating` (`refreshAnimatingFlag`). `beginRemoval(_:)`: первой строкой `if nodes[n].flags.contains(.animating) { dropForeverAnimations(i) }` (doc: решение 9 плана 14 — иначе призрак не осел бы никогда; вечные анимации потомков призрака идут, пока он доигрывает, и уходят вместе с ним).

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`. Expected: PASS; прежние тесты анимаций не меняются (delay 0, repeats 1 — `local(t) == t`).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink Tests/BlinkTests
git commit -m "feat: delay, repeatCount и repeatForever у анимаций" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 7: Демо `chat` на safe area, меню, «печатает…», темы; Maestro; спек

**Files:**
- Modify: `Demo/Sources/ChatDemo.swift`, `Demo/Maestro/chat.yaml`, `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (§5, §7, §8, §9)

**Interfaces:**
- Consumes: Tasks 1–6 (`ignoresSafeArea`, `safeAreaInset`, `background(… ignoresSafeAreaEdges:)`, `colorScheme`, `Material.darkTint`, `onGeometryChange`, `contentShape`, `allowsHitTesting`, `repeatForever`, `delay`), план 13 (`ScrollController`, `onScrollGeometryChange`, `defaultScrollAnchor`, `ChatFeed`, `ChatDemo`).
- Produces: демо и flow; обновлённый спек.

- [ ] **Step 1: Демо**

`ChatDemo.swift` (дух прежнего экрана сохраняется; убрать `Rectangle().frame(height: 150)` «под оверлеем» — шапка теперь у верха безопасной области):

- `ChatPalette.of(_ scheme: ColorScheme)` — фон, входящие, исходящие, текст, вторичный текст для `.light` и `.dark`; `Bubble` получает палитру. Корневой `ZStack` — `.background(palette.background)` (до всех краёв по умолчанию), `.foregroundColor(palette.text)`.
- Лента: `List(messages, estimatedRowHeight: 44) { m in Bubble(…).onGeometryChange(for: Rect.self, of: { $0.frame }) { book.frames[m.id] = $0 }.onLongPressGesture { openMenu(m) }.onAppear { … } }`, `.defaultScrollAnchor(.bottom)`, `.scrollController(scroller)`, `.onScrollGeometryChange(… distanceToBottom < 40 …)`, `.ignoresSafeArea(.container, edges: .top)`, `.safeAreaInset(edge: .top) { header }`, `.safeAreaInset(edge: .bottom) { composer.onGeometryChange(for: Float.self, of: { $0.size.y }) { composerHeight = $0 } }`. `book` — `@State private var book = FrameBook()`, `@UIActor final class FrameBook { var frames: [Int: Rect] = [:] }` (запись не пересобирает экран на каждом кадре прокрутки).
- Шапка: `VStack(spacing: 2) { Text("Blink").font(Font(size: 17, weight: 600)); typing ? TypingDots(color:) : Text("в сети") }.frame(maxWidth: .infinity).padding(Insets(top: 8, leading: 16, bottom: 8, trailing: 16)).background(.bar)`.
- `TypingDots`: три круга 7×7 (`Rectangle(fill:radius: 3.5)`), `.opacity(on ? 1 : 0.3)`, `.animation(.easeInOut(duration: 0.45).repeatForever().delay(Double(i) * 0.15), value: on)`, `.onAppear { on = true }`; рядом `Text("печатает")`.
- Композер: как был, фон `.background(.bar)` (материал до низа экрана), нижний отступ 10 вместо 34 (home indicator теперь — safe area); поле `.opacity(menu == nil ? 1 : 0.35)` (острова над Metal-затемнением не темнеют — ponytail «Отложено»).
- «↓»: в корневом `ZStack(alignment: .bottomTrailing)`, `.padding(Insets(bottom: composerHeight + 12, trailing: 16))`, `accessibilityLabel("Вниз")`, `scrollTo(edge: .bottom, animated: true)`.
- Меню (`@State private var menu: ChatMenu?`, `struct ChatMenu: Equatable { let message: ChatMessage; let frame: Rect }`; `@State private var origin = SIMD2<Float>.zero` — из `.onGeometryChange(for: SIMD2<Float>.self, of: { $0.frame.origin })` корневого ZStack): поверх ленты `ZStack(alignment: .topLeading) { затемнение; копия пузыря; панель }` —
  - затемнение: `Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0.35)).ignoresSafeArea().onTapGesture { closeMenu() }`;
  - копия: `Bubble(message:, palette:).frame(width: f.size.x, height: f.size.y).offset(x: f.origin.x - origin.x, y: f.origin.y - origin.y)` с `scaleEffect` 1.03 под пружиной (есть с плана 8);
  - панель: `VStack(spacing: 0) { item("Ответить"); item("Копировать"); item("Удалить", destructive) }.frame(width: 200).background(.regular, cornerRadius: 14).contentShape().offset(…)` — под пузырём, если помещается над композером, иначе над ним; `item` — `Text(…).padding(12).frame(maxWidth: .infinity).onTapGesture { … closeMenu() }`; «Удалить» — `withAnimation { messages.removeAll { $0.id == m.id } }`;
  - появление/уход — `withAnimation(.spring(response: 0.3, dampingFraction: 0.8))` и `.transition(.opacity)`.
- `ChatFeed`: добавить `var typing: (@UIActor (Bool) -> Void)?`; `ChatDemo.start()` — цикл: `sleep 2.5 с → typing(true) → sleep 1.5 с → deliver() → typing(false)`; `ChatScreen.onAppear` подписывает оба.

- [ ] **Step 2: Проверка сборки и вида**

Run: `DEMO`. Затем `xcrun simctl launch … -BlinkScene chat`, скриншот (`xcrun simctl io <SIM> screenshot`) в scratch: шапка у верха под статус-баром с материалом до края, лента под барами, композер у низа с материалом до края экрана. Тёмная тема: `xcrun simctl ui <SIM> appearance dark` — цвета палитры тёмные, материал тёмный; вернуть `light`. (Simulator не рисует текст/картинки без bindless — проверяются заливки и материалы.)

- [ ] **Step 3: Maestro**

`Demo/Maestro/chat.yaml` — к прежним шагам добавить: `longPressOn` по видимому сообщению (текст из `ChatScreen.text(_:)`, например `"Ок · 1053"` — сверить с тем, что видно после открытия), `assertVisible: "Копировать"`, `tapOn: "Копировать"`, `assertNotVisible: "Копировать"`; ещё раз `longPressOn` → `tapOn` по затемнению (точка вне панели и пузыря, `point: "50%,15%"`) → `assertNotVisible: "Копировать"`. Прогнать `MAESTRO chat chat.yaml` и `MAESTRO list list-a11y.yaml` (вторым — регрессия safe area на другой сцене) из scratch-каталога.

- [ ] **Step 4: Спек**

`docs/superpowers/specs/2026-09-18-blink-architecture-design.md`:
- §5 Layout — safe area сцены (корень в безопасной области; `ignoresSafeArea` — отрицательный отступ после layout по касанию края; `safeAreaInset` — бар и отступы контента скроллов; проход settle в commit'е, до 4 проходов).
- §7 Ввод и скролл — заслоны и предки в hit-test'е, `.contentShape()`, `.allowsHitTesting`, host `hitTest` над зеркалами/островами; `ScrollPayload.margins` → `contentInset`.
- §8 Декларативный слой — `colorScheme`, `onGeometryChange` (записи snapshot'а, оценка после publish), фон с `ignoresSafeAreaEdges`.
- §9 Анимации — `delay`, `repeatCount`, `repeatForever`; вечные записи снимаются у призрака.

- [ ] **Step 5: Commit**

```bash
git add Demo docs/superpowers/specs
git commit -m "feat: демо-чат — бары под safe area, контекстное меню, печатает…, тёмная тема; спек §5, §7–§9" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```
