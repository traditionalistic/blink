# Chat Parity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 19 «паритет с оригиналом» закрывает пробелы §3.1–3.4 из
`docs/superpowers/analysis/2026-09-27-chat-readiness-final.md`:
- анимация вставки и удаления строк `List`: переходы строк, призраки удалённых, съезд соседей (FLIP окна);
- фаза скролла, `scrollTo(y:)`/`scrollTo(x:)`, доводка к цели (`ScrollTargetBehavior` как у SwiftUI);
- липкие заголовки в `ScrollView` и `List`;
- многоцветные и радиальный градиенты, градиент в пространстве сцены, круглые концы дуги.

**Architecture:**
- **Строки List.** Переход строки — `.transition` самого внешнего модификатора её содержимого; его применяет обёртка
  `_ListRow` к своей ноде: при вставке id под анимацией и при удалении id под анимацией (нода строки остаётся призраком
  в `.list`). FLIP строк считается в координатах UIScrollView плюс сдвиг смещения скролла за commit (доводка якоря):
  соседи съезжают, новая строка у прижатого к низу списка въезжает снизу вместе со всеми.
- **Скролл.** Фаза пишется main'ом в `ScrollOffsets` рядом со смещением и доходит до `ScrollGeometry`. Доводка —
  протокол `ScrollTargetBehavior`, который main зовёт синхронно в `scrollViewWillEndDragging`; поведение и точки
  `.viewAligned` UIActor кладёт в реестр под замком.
- **Липкие заголовки.** Флаг ноды `.sticky`; snapshot выносит липкие поддеревья в конец контента скролла и оборачивает
  op'ами `.pushSticky/.popSticky`. Сдвиг «прилипания» считает render thread (и hit-test) по свежему смещению скролла —
  заголовок не дрожит между commit'ами. List держит построенной строку текущего заголовка, даже если она вне окна.
- **Градиенты.** `RectInstance.gradientAxis: Float` становится битовым полем `style: UInt32` (размер 112 прежний):
  вид градиента, пространство сцены, круглые концы, индекс таблицы стопов. Стопы — интернированная таблица дерева,
  которую кадр отдаёт шейдеру буфером.

**Tech Stack:** Swift 6 (strict concurrency), Metal (`Shaders.metal`), UIKit (`UIScrollViewDelegate`), Swift Testing,
XCTest-бенчмарки, xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md`:
- §6 примитивы и батчинг (RectInstance, SDF, дуга плана 17);
- §7 ввод и скролл (зеркало UIScrollView, ScrollOffsets, окно List, якорь, доводка);
- §9 анимации (переходы и FLIP плана 9, призраки).

Подпроекты 1–18 в `main` (7515f5a). Используются:
- `Reconciler.freeNodes/place/applyTransition`, `_TransitionModifier`, `TransitionBox`, `RenderTree.beginRemoval`,
  `recordLayoutAnimation/applyLayoutAnimations` (`LayoutFlip`);
- `List`, `_ListRow`, `ListBox`, `reconcileList`, `syncRows`, `layoutList`, `ListPayload`, `settleList`, `listRange`;
- `ScrollOffsets`, `ScrollPayload`, `ScrollGeometry`, `ScrollBox.configure`, `ScrollController`, `BlinkHostView`
  (делегат UIScrollView, `syncScrollViews`, `animateRequest`);
- `SnapshotBuilder.visitScroll`, `FrameSnapshot.ScrollInfo`, `DisplayListBuilder`, `HitTester`, `screenTransforms`;
- `PaintProps`, `RectInstance`, `rect_fragment`, `sd_arc`, `LinearGradient`, `AngularGradient`, `ShapeView`.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency. Новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `DisplayListBuilder.build`, `BatchBuilder.build`, `HitTester` —
  функции входа (снимок, сдвиги скроллов, время).
- Аллокации: прежние asserts не меняются. Прокрутка `list 100k` и тихий commit — 0; всё новое (множества id вставки и
  удаления, записи FLIP списка, липкие) — только под анимацией, при наличии липких или при смене данных.
- Размеры: `RectInstance` 112 байт, `PaintProps` stride 144, `Node` stride 28, `Uniforms` 32 — тестами.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс. Asserts времени — только на устройстве.
- Команды `TEST`, `TEST-IOS`, `DEMO`, `MAESTRO` — как в плане 14 (`docs/superpowers/plans/2026-09-26-environment-geometry.md`,
  Global Constraints). `BENCH` — только с `-enableCodeCoverage NO`:
  `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -enableCodeCoverage NO -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|passed|failed|error"`.
  Счёт тестов — из `.xcresult` (`xcrun xcresulttool get test-results summary --path …`), дословно. Maestro и
  `TEST-IOS` одновременно не гонять.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с
  падающим тестом не коммитить.
- Стиль:
  - doc-комментарии по-русски;
  - осознанные потолки помечаются `ponytail:` с путём апгрейда;
  - на горячих путях — индексные `while`-циклы;
  - `rm`/`cp` — только `/bin/rm`, `/bin/cp`;
  - SourceKit устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Анимация строк List.**
   - Работает только в анимированной транзакции (`withAnimation`, `.animation(_:value:)`) и только у разложенного
     `List`. Без анимации всё как сейчас. Reduce Motion — FLIP нет (как у остальных контейнеров), переход — растворение.
   - `syncRows` под анимацией сравнивает id целиком (без короткого пути «те же число и края») и отдаёт множества
     `inserted` и `removed` id (дописка снизу — новый хвост, подгрузка сверху — новая голова, прочее — по словарям). Без
     анимации — прежние короткие пути.
   - **Переход строки** — `TransitionBox` первого элемента с нодой вниз от `_ListRow` (самый внешний модификатор
     содержимого строки; `.transition` глубже в строке не в счёт — как правило внешнего модификатора плана 9).
     - Вставка: `_ListRow(content:, inserted:)` — id ∈ `inserted` и элемент создан под анимацией → `insertion` на
       ноду `_ListRow` (`applyTransition` сразу, затем к тождеству с якорем insertion). Внутренний
       `_TransitionModifier` не срабатывает, как и сейчас (его родитель `_ListRow` ещё не разложен).
     - Удаление: до ForEach `reconcileList` собирает элементы `_ListRow` строк окна с id ∈ `removed` в
       `Reconciler.listGhosts` (дети элемента ForEach ↔ `ForEachBox.ids` по порядку). `freeNodes` для такого элемента
       под анимацией: `removal` на ноду `_ListRow` и `beginRemoval` — нода строки остаётся призраком в `.list`. Без
       перехода (или тождество) — удаляется сразу, соседи съезжают.
     - Строки, ушедшие из окна или пришедшие в него прокруткой, — сразу, без переходов.
   - **Призраки строк** в `.list`: layout их пропускает (как сейчас), frames — от base окна; `layoutList` держит их на
     месте в координатах UIScrollView: сменилось `base − lead` с прошлого layout — frames призраков сдвигаются на
     разницу (новое поле `ListPayload`, последнее `base − lead`).
   - **FLIP строк.** `recordLayoutAnimation`, дойдя до `.list`, не останавливается молча, а записывает список:
     `LayoutFlip` на каждого разложенного ребёнка (живого и призрака) с origin.y в координатах UIScrollView
     (`base + frame.y − lead`) и запись `ListFlip { list, offset }` со смещением скролла по y; подъём на `.list`
     кончается. `reconcileList` под анимацией при сменившихся данных зовёт `recordLayoutAnimation(list)` до ForEach.
     `applyLayoutAnimations` для каждого `ListFlip`: `L = offsetNew − offsetOld` (доводка якоря за commit); ребёнок с
     записью получает сдвиг `(usOld − usNew) + L`, без записи (новые строки, пришедшие в окно, призраки этого прохода —
     у них запись есть) — `L`; ненулевой сдвиг — анимация смещения ноды `_ListRow` к модели, как у обычного FLIP.
   - Что выходит (тесты задачи 1 проверяют каждую строку):
     - прижатый к низу у низа, дописка снизу — все строки, включая новую, едут вверх на её высоту (новая въезжает снизу);
     - удаление в середине — строки ниже съезжают вверх, призрак растворяется на месте;
     - удаление выше якоря — строки выше съезжают вниз;
     - вставка в начало у верха (не прижатый к низу) — прежние съезжают вниз, новая приходит сверху;
     - строка выросла под анимацией (новый текст) — строки ниже съезжают.
   - ponytail: `L` едет смещением каждой строки окна (десятки анимаций за вставку); апгрейд — анимируемый сдвиг
     `anchor` скролла в snapshot'е.
2. **Фаза скролла, прокрутка к смещению, доводка.**
   - `public enum ScrollPhase: Sendable, Equatable { case idle, interacting, decelerating, animating }` и
     `isScrolling` (≠ idle). Main: `scrollViewWillBeginDragging` → `.interacting`; `didEndDragging(willDecelerate:)` →
     `.decelerating`/`.idle`; `didEndDecelerating` → `.idle`; `animateRequest` → `.animating`;
     `didEndScrollingAnimation` → `.idle`. Пишется `ScrollOffsets.setPhase(id, _:)` (version растёт); `Scene.syncScrolls`
     переносит фазу в `ScrollPayload.phase` (сеттер поднимает paintGeneration — commit публикует, наблюдатели видят).
     `ScrollGeometry.phase`.
   - `.onScrollPhaseChange(_ action: @UIActor (ScrollPhase, ScrollPhase) -> Void)` у `List` и `ScrollView` — через
     `onScrollGeometryChange(for: ScrollPhase.self, of: \.phase)`.
   - `ScrollController.scrollTo(y: Double, animated: Bool = false)` и `scrollTo(x:animated:)` — в координатах
     `ScrollGeometry.contentOffset` (у List — от верха строки 0; у ScrollView — как у UIScrollView), зажато в
     допустимое. Без анимации — `shiftScroll` и прыжок (инерция стоп); у List ещё `updateListAnchor`. С анимацией —
     `requestScroll`; у List строки «в ожидании» нет, якорь после — по смещению (как после пальца).
   - `ScrollTargetBehavior` — протокол, как у SwiftUI:
     `func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext)`;
     `ScrollTarget { var offset: SIMD2<Double> }` в координатах `ScrollGeometry.contentOffset`; контекст —
     `originalTarget`, `velocity` (pt/с), `contentSize`, `containerSize`, `contentInsets`, `axis`. Встроенные:
     - `.paging` — как сейчас (`isPagingEnabled`), `updateTarget` ничего не делает;
     - `.viewAligned` — только `ScrollView`: ближайший край ребёнка контента по оси (по направлению скорости —
       следующий); у List — ничего (ponytail: строк за окном UIActor не знает);
     - свои типы.
   - Зовётся на main синхронно в `scrollViewWillEndDragging(_:withVelocity:targetContentOffset:)` — чистая функция
     (документировать). Реестр `Scene.scrollTargets: Mutex<[UInt32: ScrollTargetEntry]>` (поведение и точки
     `.viewAligned`): UIActor пишет в `ScrollBox.configure` и после layout (точки — по рамкам детей, только у
     `.viewAligned`, только при смене). `ScrollInfo.lead` (у List — `lead`, у ScrollView — 0) для перевода координат.
     Цель зажимается в допустимое.
3. **Липкие заголовки.**
   - `NodeFlags` — `UInt16` (Node stride 28 держится тестом), новый флаг `.sticky`.
   - `.stickyHeader()` — обёртка `.zstack` с флагом, внутри вертикального `ScrollView`/`List` (в другом месте — ничего).
     Заголовок прилипает к верху видимой части под барами (`margins.x`), пока его обычное место выше; следующий липкий
     того же скролла выталкивает его (предел — верх следующего минус своя высота); у последнего предела нет.
   - `List.stickyHeaders(where: @escaping (Data.Element) -> Bool)` — строки, для которых true, — заголовки (флаг на
     ноде `_ListRow`). Текущий заголовок — последняя строка-заголовок не ниже строки у верха видимой части. List строит
     её всегда: вне окна — отдельным первым ребёнком `.list` (`ListPayload.stickyRow`, −1 — нет); `layoutList` меряет
     её и ставит на её место в контенте (`prefix(row) − base`). Поиск — назад от строки у верха (ponytail: O(длина
     секции) на смену окна; апгрейд — кэш по версии данных).
   - Snapshot: липкое поддерево в скролле обходится после остальных детей скролла (рисуется поверх строк), в ops
     `.pushSticky(paint: индекс в FrameSnapshot.stickies)` … `.popSticky`.
     `StickyInfo { scroll: Int32, top: Float, viewportTop: Float, limit: Float }` — в op-пространстве скролла при
     смещении UIActor. Сдвиг: `clamp(viewportTop − top + delta_scroll.y, 0, limit)`. Culling липкого — по диапазону его
     секции, а не по обычному месту.
   - `.pushSticky` понимают везде, где `.pushScroll`: `DisplayListBuilder`, `HitTester`, `screenTransforms`.
     ponytail: VoiceOver читает липкий заголовок после строк своего скролла, рамка элемента — обычное место.
4. **Градиенты и концы дуги.**
   - `RectInstance.gradientAxis: Float` → `style: UInt32` (offset 88, stride 112): биты 0–2 — вид (0 нет, 1 линейный
     по x, 2 по y, 3 угловой обводки, 4 радиальный), бит 3 — пространство сцены, бит 4 — круглые концы дуги, биты 8–31 —
     индекс заголовка градиента в буфере стопов + 1 (0 — два цвета color0 → color1).
   - `PaintProps` (stride 144 держится): `gradientAxis` получает 4 (радиальный); в хвостовой паддинг — `gradient: Int32`
     (id в таблице дерева, 0 — нет) и `gradientFlags: UInt8` (сцена, круглые концы).
   - Таблица: `RenderTree.gradients` — плоский массив `GradientStop { color: SIMD4<Float>, location: Float }` с
     заголовком на градиент (параметры радиального и число стопов), интернирование словарём по значению (ponytail:
     таблица не сжимается). Snapshot отдаёт её ссылкой (COW), DisplayList — буфером шейдеру (buffer 5).
   - API:
     - `LinearGradient(colors: [RGBA], axis:)` — ≥ 2 цветов, равномерно; `LinearGradient(stops: [Gradient.Stop], axis:)`;
     - `AngularGradient(colors:)`/`(stops:)` — любое число;
     - `RadialGradient(colors:|stops:, center: UnitPoint = .center, startRadius: Float = 0, endRadius: Float)` —
       `.fill` и `.background`;
     - `LinearGradient(…, space: .scene)` — t по точке фрагмента в сцене на весь её размер (`Uniforms.pad2` →
       размер сцены; ponytail: окно — вся сцена);
     - `StrokeStyle(lineWidth:, lineCap: .butt | .round)`; `.stroke(_:style:)`, `.strokeBorder(_:style:)` для цвета и
       `AngularGradient`.
   - Два цвета — прежний быстрый путь (анимируется); больше и радиальный — через таблицу (не анимируются, встают сразу).
   - Стопы в шейдере premultiplied; mix — в premultiplied (ponytail плана 17 про тёмную середину снимается для таблицы).
   - Круглые концы: только у дуги (`span < 1`): покрытие — максимум клина и двух дисков радиуса `lineWidth/2` на средней
     линии кольца в концах дуги.
5. **Демо.**
   - Чат:
     - новое сообщение въезжает снизу (`.transition(.opacity)` на пузыре плюс FLIP окна);
     - «Удалить» в меню — строка растворяется, соседи съезжают;
     - липкие заголовки дат (`stickyHeaders(where:)`), строки-даты в данных;
     - градиент исходящих пузырей в пространстве сцены;
     - многоцветное кольцо сторис;
     - круглые концы кольца загрузки.
   - Профиль по тапу на заголовок шапки: `ScrollView` с шапкой-героем, которая доводится к «свёрнута/развёрнута» своим
     `ScrollTargetBehavior`, и липкими вкладками (`.stickyHeader()`); кнопка «Вниз» чата прячется, пока лента в фазе
     `.interacting`.

## Отложено (не в этом плане)

- Keyframe-анимации.
- Хук своего шейдера по текстуре поддерева («Танос»).
- Отстыкованная клавиатура iPad.
- Liquid Glass.
- `.viewAligned` у List.
- Переходы глубже внешнего модификатора строки.
- Анимация многоцветных градиентов.
- Липкие горизонтальные заголовки.

## File Structure

```
Sources/Blink/View/List.swift               (modify) _ListRow(inserted:), listGhosts, syncRows под анимацией, stickyHeaders(where:), окно + липкая строка
Sources/Blink/View/Reconciler.swift          (modify) listGhosts, freeNodes для строк, rowTransition
Sources/Blink/Tree/RenderTree.swift          (modify) ListFlip, recordLayoutAnimation/applyLayoutAnimations для .list, NodeFlags UInt16 + .sticky
Sources/Blink/Tree/Scroll.swift              (modify) ScrollPhase, ScrollGeometry.phase, ScrollPayload.phase, ListPayload (ghost anchor, stickyRow), ScrollTargetBehavior
Sources/Blink/Tree/Layout.swift              (modify) layoutList: призраки, липкая строка
Sources/Blink/Render/ScrollOffsets.swift     (modify) фаза
Sources/Blink/Tree/Scene.swift               (modify) syncScrolls фаза, scrollTargets, точки viewAligned
Sources/Blink/View/ScrollController.swift    (modify) scrollTo(x:/y:)
Sources/Blink/View/ScrollView.swift, ScrollObservers.swift (modify) onScrollPhaseChange, scrollTargetBehavior(some), .stickyHeader()
Sources/Blink/Render/HostView.swift          (modify) фаза, scrollViewWillEndDragging
Sources/Blink/Tree/FrameSnapshot.swift       (modify) ScrollInfo.lead, stickies, pushSticky/popSticky, gradients
Sources/Blink/Tree/DisplayListBuilder.swift, Tree/HitTest.swift, Render/DisplayList.swift (modify) липкие; стопы
Sources/Blink/Tree/Props.swift, Render/Instances.swift, Render/Shaders.metal, Render/Renderer.swift, Render/BatchBuilder.swift (modify) градиенты, концы
Sources/Blink/View/Shapes.swift, Modifiers.swift (modify) градиенты, StrokeStyle
Tests/BlinkTests/ ListRowAnimationTests, ScrollPhaseTests, ScrollTargetTests, StickyHeaderTests, GradientPixelTests (create)
Tests/BlinkBenchmarks/ListBenchmark.swift     (modify) анимированная вставка
Demo/Sources/ChatDemo.swift (+ ChatProfile.swift) ; Demo/Maestro/chat.yaml, chat-profile.yaml
docs/superpowers/specs/2026-09-18-blink-architecture-design.md (modify) §6, §7, §9
```

---

### Task 1: Анимация вставки и удаления строк List

- **Interfaces:**
  - `_ListRow(content:, inserted: Bool)`;
  - `Reconciler.listGhosts: ContiguousArray<Int32>`, `Reconciler.rowTransition(_ e: Int32) -> AnyTransition?`;
  - `RenderTree.ListFlip { list: Int32, offset: Double }`, `listFlips`; `recordLayoutAnimation` на `.list`;
  - `ListPayload` — последнее `base − lead` для призраков.
- **Tests** (`ListRowAnimationTests`, Scene с часами, `withAnimation(.linear(duration: 1))`):
  - вставка в середину: строки ниже — `offsets.y == −h` в начале и 0 в конце, новая с `.transition(.opacity)` —
    opacity 0 → 1;
  - удаление в середине с `.transition(.opacity)`: призрак — ребёнок `.list` с флагом `.ghost`, opacity → 0,
    освобождается после конца; строки ниже — `+h` → 0;
  - удаление без `.transition`: нода уходит сразу, соседи едут;
  - прижатый к низу у низа, дописка: каждая строка окна, включая новую, — `+h` → 0; смещение скролла — у низа;
  - удаление выше якоря: строки выше — `−h` → 0, строки ниже на экране не двигаются (сумма сдвигов 0);
  - строка выросла под анимацией: строки ниже едут;
  - прокрутка под анимацией без смены данных: пришедшие/ушедшие строки окна — без переходов и без призраков;
  - без анимации: ни смещений, ни призраков (прежние тесты List не меняются);
  - Reduce Motion: смещений нет, переход — растворение.
- **Implement** — по решению 1. Порядок: FLIP списка в `RenderTree` → `syncRows`/`listGhosts`/`_ListRow` →
  призраки в `layoutList`.
- **Run:** `TEST`, `TEST-IOS`, `BENCH` (`list 100k` прокрутка 0 allocs). Commit
  `feat: анимация вставки и удаления строк List — переходы, призраки, FLIP окна`.

### Task 2: Фаза скролла, scrollTo(x:/y:), доводка к цели

- **Interfaces:** `ScrollPhase`, `ScrollGeometry.phase`, `ScrollOffsets.setPhase(_:_:)`, `.onScrollPhaseChange`,
  `ScrollController.scrollTo(x:animated:)`/`scrollTo(y:animated:)`, протокол `ScrollTargetBehavior`, `ScrollTarget`,
  `ScrollTargetBehaviorContext`, `.paging`, `.viewAligned`, `scrollTargetBehavior(_: some ScrollTargetBehavior)` у
  List и ScrollView, `Scene.scrollTargets`, `ScrollInfo.lead`, чистая функция
  `ScrollTargetResolver.resolve(entry, info, proposed, velocity) -> SIMD2<Double>` (US-координаты), которую зовёт host.
- **Tests:**
  - Mac: фаза через `ScrollOffsets.setPhase` → commit → `onScrollPhaseChange(old, new)` один раз; `scrollTo(y:)` у
    List и ScrollView без анимации (смещение, якорь, jump) и с анимацией (request, target); зажим в допустимое;
    `resolve` для своего поведения (привязка к 0/180), `.viewAligned` (край ребёнка по скорости), координаты List (lead);
  - iOS (`HostScrollTests`): делегат `scrollViewWillBeginDragging`/`didEndDragging`/`didEndDecelerating` → фазы в
    ScrollOffsets; `scrollViewWillEndDragging` меняет `targetContentOffset` по поведению; `.paging` — как раньше.
- **Implement** — по решению 2. Прежнее `enum ScrollTargetBehavior` уходит; `.scrollTargetBehavior(.paging)`
  компилируется как раньше.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: фаза скролла, scrollTo(x:/y:), ScrollTargetBehavior с доводкой`.

### Task 3: Липкие заголовки

- **Interfaces:** `NodeFlags: UInt16`, `.sticky`; `View.stickyHeader()`; `List.stickyHeaders(where:)`;
  `ListPayload.stickyRow`; `FrameSnapshot.StickyInfo`, `stickies`, `Op.Kind.pushSticky/.popSticky`.
- **Tests** (`StickyHeaderTests`):
  - ScrollView: заголовок в середине контента, смещение выше его места → snapshot-сдвиг 0, ниже → прилип к
    `margins.x`; следующий липкий выталкивает; `DisplayListBuilder` с `scrollDeltas` двигает прилипший вместе с
    дельтой (без нового snapshot'а); hit-test попадает в прилипший; липкий рисуется после строк (ops позже);
  - List 1000 строк, заголовок каждые 100: прокрутка на строку 450 → строка 400 построена вне окна и прилипла;
    строка 500 выталкивает; прокрутка назад — строка 400 возвращается в окно без дубля (ForEach по id);
  - `MemoryLayout<Node>.stride == 28`;
  - без липких — ops и allocs прежние (BENCH).
- **Implement** — по решению 3.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: липкие заголовки — .stickyHeader() и List.stickyHeaders(where:)`.

### Task 4: Градиенты и круглые концы дуги

- **Interfaces:** `RectInstance.style: UInt32`; `PaintProps.gradient`, `gradientFlags`; `RenderTree.gradients`;
  `Gradient.Stop`, `LinearGradient(colors:|stops:, axis:, space:)`, `AngularGradient(colors:|stops:)`,
  `RadialGradient`, `GradientSpace { local, scene }`, `StrokeStyle`, `LineCap`; `.stroke/.strokeBorder(_:style:)`.
- **Tests** (Mac, пиксели — `PixelHarness`):
  - линейный 3 цвета: середина — второй цвет;
  - радиальный: центр — первый цвет, край — последний;
  - угловой 4 цвета по обводке: цвета в четвертях;
  - сцена: два прямоугольника на разной высоте с одним `LinearGradient(space: .scene)` — разные цвета, один и тот же
    цвет в одной точке сцены;
  - круглые концы: точка за концом дуги в пределах `lineWidth/2` закрашена, у `.butt` — нет;
  - два цвета — прежние тесты `gradientAxis`/`fill2` зелёные; strides 112/144/32;
  - интернирование: тот же градиент — тот же id.
- **Implement** — по решению 4; `BatchBuilder.isOpaque` — по `style`.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: многоцветные и радиальный градиенты, градиент сцены, круглые концы дуги`.

### Task 5: Демо, бенчмарк, спек

- **Демо:** всё из решения 5.
- **Бенчмарк** `list insert animated`: вставка строки под анимацией в List 1k у низа — время build+layout+snapshot и
  allocs (печать, без assert'а); прежние asserts прежние.
- **Maestro:**
  - `chat.yaml`: отправка — сообщение видно; «Удалить» в меню — сообщение пропало; заголовок даты виден после прокрутки
    вверх;
  - `chat-profile.yaml`: открыть профиль, прокрутить — вкладки видны (прилипли), закрыть.
- **Спек:**
  - §6 — градиенты, таблица стопов, концы дуги;
  - §7 — фаза, `scrollTo(x:/y:)`, `ScrollTargetBehavior`, липкие;
  - §9 — анимация строк List.
- Анализ `2026-09-27-chat-readiness-final.md`: §3.1–3.4 отметить закрытыми (ссылка на план 19).
- **Run:** `DEMO`, `MAESTRO chat/chat-a11y/chat-profile/list-a11y/form-a11y`, `BENCH`. Commit
  `feat: демо-чат — анимация ленты, липкие даты, градиент сцены, профиль с доводкой; спек §6, §7, §9`.
