# TimelineView Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 22 даёт Blink `TimelineView(.animation)` — пересборку поддерева на каждом кадре дисплея (120 Гц на
ProMotion, 60 — на остальных), переводит кольцо видеокружка чата на него вместо опроса 10 Гц и доказывает частоту
замером на устройстве.

**Architecture:** Сцена держит реестр активных `TimelineView`; на каждом commit'е с новым временем кадра помечает их
элементы `needsBuild` и держит render thread в режиме «просить кадры», пока активный хоть один. Пересобирается только
поддерево `TimelineView`, предки — нет. Контекст несёт время показа кадра (host time, база `CACurrentMediaTime`), так
что клиент синхронизирует значение с внешними часами (видео) без дрожи.

**Tech Stack:** Swift 6 (strict concurrency), UIKit, AVFoundation/CoreMedia (демо), Swift Testing, XCTest-бенчмарки,
xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (анимации §9, commit сцены §8/§9, кадр §1).

Подпроекты 1–21 в `main` (8d6ebae).

**Диагноз, от которого идёт план** (проверен чтением кода, `Demo/Sources/ChatDemo.swift:642-657`): кольцо кружка
получает прогресс опросом раз в 100 мс (`Task.sleep(100 ms)`) и на каждый опрос заводит `withAnimation(.linear(0.1))`.
Опрос всегда приходит позже 100 мс — отрезок успевает закончиться, и кольцо стоит кадр-два; скорость между отрезками
разная; видео 2 с — кольцо идёт ~300 pt/с, и каждая остановка видна. Прогресс лежит в `@State` всего `ChatScreen`:
каждый опрос пересобирает экран чата, и такой commit может не уложиться в кадр 8.3 мс. Частота дисплея ни при чём:
`FrameLoop` просит 80–120 Гц, ключ `CADisableMinimumFrameDurationOnPhone` в Info.plist демо есть.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac. Код UIKit — под `#if canImport(UIKit)`.
- Swift 6, strict concurrency. Новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `DisplayListBuilder.build`, `BatchBuilder.build`, `HitTester` — функции входа.
- Аллокации: прежние asserts не меняются; тихий commit и прокрутка `list 100k` — 0 / 125; кадр без изменений
  (только смещение) — 0. Сцена без `TimelineView` не платит ничего нового на кадре.
- Размеры: `RectInstance` 112, `PaintProps` stride 144, `Node` 28, `Uniforms` 32, `GradientStop` 32, `Sampling` 64 — тестами.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс. Asserts времени — только на устройстве.
- Команды `TEST`, `TEST-IOS`, `DEMO`, `MAESTRO` — как в плане 14 (`docs/superpowers/plans/2026-09-26-environment-geometry.md`,
  Global Constraints). `BENCH` — только с `-enableCodeCoverage NO`:
  `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -enableCodeCoverage NO -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|Hz|passed|failed|error"`.
  Счёт тестов — из `.xcresult` (`xcrun xcresulttool get test-results summary --path …`), дословно. Maestro и
  `TEST-IOS` одновременно не гонять. Симулятор — `3F6FAC20-AB7F-4176-9E6A-711D6A01F826`, если на нём не запущено чужое
  приложение `ru.khidi1.app`; иначе `874F2CF2-9EC5-44D8-8C8F-EE4216736E93` (в командах подставить его id).
- Устройство: только iPhone 16 Pro (xctrace `00008140-001A390A1E28401C`). Не подключено — прогон на устройстве не
  делается и записывается как долг, задача не блокируется.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с
  падающим тестом не коммитить.
- Стиль: doc-комментарии по-русски; `ponytail:` для осознанных потолков; индексные `while` на горячих путях;
  `rm`/`cp` — только `/bin/rm`, `/bin/cp`; SourceKit устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **API — как у SwiftUI, только расписание `.animation`.**
   - `public struct TimelineView<Content: View>: View` (или `PrimitiveView` — на выбор исполнителя, см. решение 3),
     `public init(_ schedule: AnimationTimelineSchedule, @ViewBuilder content: @escaping @UIActor (TimelineViewDefaultContext) -> Content)`.
   - `public struct AnimationTimelineSchedule: Sendable, Equatable` с `minimumInterval: Double?` и `paused: Bool`;
     `public static var animation: AnimationTimelineSchedule` и
     `public static func animation(minimumInterval: Double? = nil, paused: Bool = false) -> AnimationTimelineSchedule`.
     Так компилируются и `TimelineView(.animation) { … }`, и `TimelineView(.animation(paused: !playing)) { … }`.
   - `public struct TimelineViewDefaultContext: Sendable` с `public let date: Date` и `public let time: Double`
     (host time кадра, та же база, что `CACurrentMediaTime()` и `CMClockGetHostTimeClock()`). `date` =
     `Date(timeIntervalSinceNow: time - CACurrentMediaTime())` на Apple-платформах (на Mac — тот же `QuartzCore`).
     `cadence` у SwiftUI — не делаем.
   - `.periodic`, `.everyMinute`, `.explicit` — не делаем (в «Отложено» спека).
2. **Семантика.**
   - Пока `TimelineView` в дереве и не `paused`: на каждом commit'е, где время кадра сдвинулось вперёд (`now > previous`
     в `Scene.commit`), её содержимое пересобирается с `context.time == now` — время показа того кадра, который этот
     commit собирает (на vsync-commit'е это `nextFrameTime` render thread'а).
   - Пока есть хоть одна активная `TimelineView`, сцена просит кадры: `source.setAnimating(...)` в `Scene.commit`
     получает `|| есть активные timeline`. Частота пересборки = частота display link: 120 Гц на ProMotion (с ключом
     plist), 60 — на 60 Гц экране, ниже — если систему ограничил Low Power Mode.
   - `minimumInterval`: пересборка по кадру пропускается, пока `now - времяПрошлойСборки < minimumInterval - 0.001`.
   - `paused: true`: по кадрам не пересобирается и кадры не просит; собирается только вместе с родителем, с
     `context.time` = время этого commit'а. `paused` false → true и обратно действует со следующего commit'а.
   - Пересобирается только элемент `TimelineView` (его содержимое); body предков не зовётся. Equatable-дети внутри
     содержимого пропускаются по `_isEqual`, как везде.
   - Пересборка по кадру идёт без транзакции (`animation: nil`); `.animation(_:value:)` внутри содержимого работает
     как обычно.
   - Удаление `TimelineView` снимает её из реестра (`willFree`); сцена без активных timeline перестаёт просить кадры,
     если нет других анимаций.
   - Headless-сцена (без `FrameLoop`) кадров не получает: пересборка по кадру идёт только на commit'ах с новым временем,
     которые тест заводит сам (так же, как тесты анимаций двигают время сейчас).
3. **Устройство реализации — на выбор исполнителя, с ограничениями.**
   - Реестр — на сцене (`SceneHooks`, как `geometry`/`truncation`), по индексу элемента: слот не переезжает до
     `free`, а `willFree` снимает запись.
   - Пометка — в `Scene.commit` после tick'а анимаций и до цикла build → layout: прямой `elements.markNeedsBuild(e)`
     (не `invalidate(_:)`, который во время прохода откладывает в `pending`).
   - Образец пересборки элемента по сохранённому значению с восстановлением курсоров прохода — `ViewBox.rebuild`
     (`Sources/Blink/View/Reconciler.swift:516-532`); образец бокса с регистрацией в `SceneHooks` —
     `_GeometryModifier`/`GeometryBox` (`Sources/Blink/View/Geometry.swift:50-81`).
   - Цикл без активных timeline не делает ничего нового (проверка пустоты реестра — одна ветка).
4. **Кольцо в демо — по часам видео на время кадра.** `VideoBubble` рисует кольцо внутри
   `TimelineView(.animation(paused: !playing))`: прогресс = время элемента `player.currentItem` на host time
   `context.time` (`CMSyncConvertTime(CMTime(seconds: context.time, preferredTimescale: 1_000_000_000), from: CMClockGetHostTimeClock(), to: item.timebase)`),
   делённое на длительность; нет `timebase` или длительности — `player.currentTime()`. Опрос (`videoPollTask`,
   `startVideoPolling`), `@State videoProgress` у `ChatScreen` и параметр `progress` у `Bubble`/`VideoBubble` удаляются.
   Петля `AVPlayerLooper` — кольцо само прыгает к 0 вместе с видео.
5. **Доказательство частоты — замер.** Бенчмарк каденса в `Tests/BlinkBenchmarks` (только `#if canImport(UIKit)`):
   настоящий `BlinkHostView` на экране, одна `TimelineView(.animation)`, 1 с; печать
   `timeline cadence <builds/s> Hz, presented <frames/s> Hz (display max <UIScreen.maximumFramesPerSecond>)`.
   Assert на устройстве (`#if !targetEnvironment(simulator)`, не Low Power Mode): builds/s ≥ 0.9 × maximumFramesPerSecond.
   На симуляторе — только печать.

---

### Task 1: TimelineView во фреймворке

**Files:**
- Create: `Sources/Blink/View/TimelineView.swift`
- Modify: `Sources/Blink/View/Lifecycle.swift` (`SceneHooks` — реестр), `Sources/Blink/Tree/Scene.swift` (`commit`: пометка и
  `setAnimating`)
- Test: `Tests/BlinkTests/TimelineViewTests.swift`
- Docs: спек — новый подраздел §9.4 «TimelineView (план 22)» после §9.3; в «Отложено» спека — `.periodic`, `.everyMinute`,
  `.explicit`, `cadence`

**Interfaces:**
- Produces: `TimelineView`, `AnimationTimelineSchedule` (`.animation`, `.animation(minimumInterval:paused:)`),
  `TimelineViewDefaultContext` (`date`, `time`) — ровно как в решении 1. Задачи 2 и 3 пользуются только ими.

- [ ] **Step 1: Failing tests** (Swift Testing, headless-сцена, время двигают так же, как существующие тесты анимаций —
  найти образец в `Tests/BlinkTests` по `tickAnimations`/`frameTime`/`vsync`):
  1. активная `TimelineView`: три commit'а с временами t1 < t2 < t3 — содержимое собрано на каждом, `context.time`
     равен t1, t2, t3; счётчик body родителя (composite с `@State`-счётчиком вызовов) не растёт после первого;
  2. `source.isAnimating == true`, пока активная `TimelineView` в дереве; после её удаления (ветка `if` в родителе) —
     false (других анимаций нет);
  3. `paused: true` — commit'ы с новым временем содержимое не пересобирают, `isAnimating == false`; смена `paused` на
     false родителем — со следующего commit'а пересобирается по кадрам;
  4. `minimumInterval: 0.05` — при шаге времени 1/120 содержимое собирается не чаще раза в 50 мс (±1 кадр);
  5. commit без сдвига времени (`now == previous`) содержимое не пересобирает;
  6. `Equatable`-ребёнок с неизменным значением внутри содержимого на кадровой пересборке body не вызывает;
  7. две `TimelineView` в разных ветках — обе пересобираются, удаление одной не трогает другую.
- [ ] **Step 2: Run `TEST`** — FAIL (`TimelineView` не определён).
- [ ] **Step 3: Реализация** по решениям 1–3.
- [ ] **Step 4: Run `TEST`, `TEST-IOS`** — PASS все, прежние тоже.
- [ ] **Step 5: Бенч.** В `Tests/BlinkBenchmarks/AnimationBenchmark.swift` — `timeline frame`: сцена ~ как чат (60 строк
  текста) + одна `TimelineView(.animation)` с `Circle().trim(from: 0, to: p).stroke(...)`, где `p` — из `context.time`;
  среднее время commit'а кадра (tick + build + layout + snapshot) и аллокации на кадр — печать. Assert — только прежние.
  Run `BENCH`: прежние строки не хуже, новая печатается. Число аллокаций на кадр записать в отчёт (цель — 0; если нет,
  назвать, откуда они, `ponytail:` с путём апгрейда).
- [ ] **Step 6: Спек §9.4** (что делает, семантика решения 2, стоимость: пересборка поддерева на каждом кадре — держать
  содержимое маленьким; реестр и пометка — где).
- [ ] **Step 7: Commit** `feat: TimelineView(.animation) — пересборка поддерева на каждом кадре дисплея`.

### Task 2: Замер каденса на устройстве

**Files:**
- Create: `Tests/BlinkBenchmarks/TimelineCadenceBenchmark.swift` (весь файл под `#if canImport(UIKit)`)
- Возможно modify: `Demo/project.yml` — только если файл не попадает в `BlinkBenchmarksDevice` сам (там источники —
  каталог `Tests/BlinkBenchmarks`).

**Interfaces:**
- Consumes: `TimelineView`, `AnimationTimelineSchedule.animation`, `TimelineViewDefaultContext.time` (задача 1).
  Хостинг — как в `Tests/BlinkTests/HostTestSupport.swift` / `HostViewTests.swift` (найти, как там поднимают
  `BlinkHostView` в окне и запускают `FrameLoop`).

- [ ] **Step 1:** XCTest `testTimelineCadence`: `BlinkHostView` на весь экран в окне приложения-хоста (на симуляторе —
  окно теста, как в `HostViewTests`), корень — `TimelineView(.animation)`, содержимое которой считает сборки в
  `@UIActor`-счётчик (класс, не `@State`) и рисует `Circle().trim(to: …)`; ждать 0.3 с разогрева, затем 1.0 с;
  `builds/s` = прирост счётчика / фактическая длительность; `presented/s` — из `FrameLoop.stats` (прирост
  завершённых кадров; найти публичный счётчик в `FrameStats`, при отсутствии — печатать только builds).
  Печать ровно: `timeline cadence <n> Hz, presented <m> Hz (display max <k>)`.
- [ ] **Step 2:** Assert на устройстве, не в Low Power Mode (`ProcessInfo.processInfo.isLowPowerModeEnabled == false`):
  `builds/s ≥ 0.9 × k`. На симуляторе и в Low Power Mode — только печать (и строка `skipped assert: <причина>`).
- [ ] **Step 3: Run `TEST-IOS`** — PASS, строка печатается (на симуляторе ≈ 60). Устройство: если iPhone 16 Pro подключён
  (`xcrun devicectl list devices` — не `unavailable`) — прогон по рецепту из памяти проекта
  `-only-testing:BlinkBenchmarksDevice/TimelineCadenceBenchmark`, число — в отчёт; не подключён — в отчёт «долг:
  устройство недоступно».
- [ ] **Step 4: Commit** `test: каденс TimelineView на экране — сборки и кадры в секунду против частоты дисплея`.

### Task 3: Кольцо видеокружка на TimelineView

**Files:**
- Modify: `Demo/Sources/ChatDemo.swift` (`VideoBubble`, `Bubble`, `ChatScreen`: опрос и `videoProgress`)

**Interfaces:**
- Consumes: `TimelineView`, `AnimationTimelineSchedule.animation(minimumInterval:paused:)`,
  `TimelineViewDefaultContext.time` (задача 1).

- [ ] **Step 1:** По решению 4: кольцо `VideoBubble` — внутри `TimelineView(.animation(paused: !playing))`, прогресс — по
  `item.timebase` на `context.time`. Остальное в `ZStack` (видео, заглушка, тап, доступность) — вне `TimelineView`:
  пересобирается по кадру только кольцо.
- [ ] **Step 2:** Удалить `videoPollTask`, `startVideoPolling()`, `@State videoProgress`, параметр `progress` у `Bubble` и
  `VideoBubble` (и их `==`); `toggleVideo`/`stopVideo` — только `play()`/`pause()` и `videoPlaying`. Doc-комментарий
  `VideoBubble` переписать под новое устройство (кольцо по часам видео на время кадра, 120/60 Гц по дисплею).
- [ ] **Step 3: Run `DEMO`**, затем `MAESTRO chat chat.yaml` (и прочие flows чата из `Demo/Maestro`, если есть) — PASS.
  На симуляторе: сцена `chat`, тап по кружку — видео идёт, кольцо растёт (скриншот раз в ~0.5 с × 3 — длина дуги растёт,
  после петли — снова с нуля); пауза — кольцо стоит.
- [ ] **Step 4: Commit** `fix: кольцо видеокружка — по часам видео на каждом кадре через TimelineView, без опроса 10 Гц`.
