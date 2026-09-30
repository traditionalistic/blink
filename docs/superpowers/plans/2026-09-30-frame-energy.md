# Frame Pacing and Energy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 23 делает кадры Blink измеримыми и дешёвыми: метрики ресурсов (CPU, память, GPU) в оверлее демо,
счётчики пропущенных и поздних кадров, переход render thread'а к UIActor без аллокации на кадр, сон display link'а в
покое и в фоне.

**Architecture:** Render thread отмечает, успел ли commit к кадру, для которого его заказали; UIActor будится одним
долгоживущим потребителем вместо `Task` на vsync; `FrameLoop` ставит `CAMetalDisplayLink` на паузу после нескольких
пустых колбэков и снимает её по «будильнику» — публикации snapshot'а, запросу анимаций, смещению скролла, готовой
картинке, смене масштаба и размера. В фоне цикл спит всегда.

**Tech Stack:** Swift 6 (strict concurrency, `Synchronization.Atomic`/`Mutex`), QuartzCore (`CAMetalDisplayLink`),
CoreFoundation run loop, UIKit, Swift Testing, XCTest-бенчмарки.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (кадр §1, потоки §2, анимации §9).

Подпроекты 1–22 в `main`. Замер плана 22 на симуляторе (Release, хост тестов тихий): `CAMetalDisplayLink` даёт
48–49 колбэков/с против 60–61 у `CADisplayLink`, Blink строит кадр на каждом колбэке (хоп на UIActor 16–26 мкс, commit
21–26 мкс, ожидание inflight ~1 мкс, максимальный разрыв колбэков 29 мс) — постоянные счётчики этого плана обязаны
показать то же на устройстве. Основание — аудит `docs/superpowers/analysis/2026-09-30-swiftui-uikit-parity.md`
(п. 2 и приложение B «Ответ на вопрос про 120 Гц»).

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac. Код UIKit — под `#if canImport(UIKit)`.
- Swift 6, strict concurrency. Новых `nonisolated(unsafe)` и `@unchecked Sendable` нет (кроме уже существующих
  `FrameLoop`/`RenderThread`).
- Аллокации: прежние asserts не меняются; тихий commit и прокрутка `list 100k` — 0 / 125; кадр без изменений — 0.
  Новые счётчики не аллоцируют на кадре.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс. Asserts времени — только на устройстве.
- Ни один кадр не теряется из-за сна: любое изменение, видимое на экране, показывается не позже следующего vsync после
  будильника (тестами).
- Команды `TEST`, `TEST-IOS`, `DEMO`, `MAESTRO` — как в плане 14 (`docs/superpowers/plans/2026-09-26-environment-geometry.md`,
  Global Constraints). `BENCH` — `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -enableCodeCoverage NO -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|Hz|passed|failed|error"`.
  Счёт тестов — из `.xcresult`, дословно. Maestro и `TEST-IOS` одновременно не гонять. Симулятор —
  `3F6FAC20-AB7F-4176-9E6A-711D6A01F826`, если на нём не запущено `ru.khidi1.app`; иначе
  `874F2CF2-9EC5-44D8-8C8F-EE4216736E93`.
- Устройство: только iPhone 16 Pro (xctrace `00008140-001A390A1E28401C`); не подключено — долг, не блок.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`.
- Стиль: doc-комментарии по-русски; `ponytail:` для осознанных потолков; `rm`/`cp` — только `/bin/rm`, `/bin/cp`.

## Решения по спеку

0. **Метрики ресурсов** (просьба пользователя 2026-09-30: «в табличку в демоприложении добавим метрики использования
   памяти и процессора и по возможности ГПУ»).
   - `public struct ResourceUsage: Sendable` в `Sources/Blink/Diagnostics/ResourceUsage.swift` и
     `public final class ResourceSampler` (не `Sendable`; владелец — main): `sample() -> ResourceUsage` —
     `cpuPercent` (процесс, % одного ядра: Δ(`getrusage(RUSAGE_SELF)` user+system) / Δ стены × 100, первый вызов — 0),
     `footprintBytes` (`task_info(TASK_VM_INFO).phys_footprint` — цифра Xcode и jetsam), `availableBytes`
     (`os_proc_available_memory()` на iOS, 0 на Mac), `gpuAllocatedBytes` (`MTLDevice.currentAllocatedSize` устройства,
     переданного в `init(device:)`; nil — 0). Ни одной аллокации на вызов (бенч).
   - Время кадра на GPU: `FrameLoop` в уже существующем completion-обработчике command buffer'а пишет
     `gpuEndTime - gpuStartTime` в `FrameStats` новой стадией `.gpu` (без нового блока на кадр: тот же обработчик,
     замыкание — одно на весь срок, без цикла удержания `FrameLoop`). `FrameStats.gpuLoad` — доля занятого GPU:
     сумма `.gpu` за окно / длительность окна по `frameTimes` (0…1).
   - `FrameLoop.device` (public, `MTLDevice`) — для `ResourceSampler`.
   - Оверлей демо (`Demo/Sources/AppDelegate.swift`, `refreshOverlay`, 4 раза в секунду — таймер уже есть): у всех
     сцен последней строкой `cpu 34%  mem 182 MB (free 2.9 GB)  gpu 1.20 ms 14%  vram 96 MB`. Общесистемной загрузки
     GPU iOS приложению не даёт — загрузка по времени своих command buffer'ов.

1. **Счётчики кадров** (`FrameStats`, без аллокаций на кадре):
   - `presented` — кадров отдано на показ (есть: `frameCompleted`), `missed` — колбэков, в которых кадр был заказан
     (хук звали на прошлом колбэке под время этого кадра), а commit под это время не отметился; `callbacks` — всего
     колбэков display link'а (для счёта пробуждений в покое).
   - Отметка commit'а: `Scene.commit` в конце (и тихий, и с публикацией) пишет в `SnapshotSource` атомик
     `committedFrameTime = now`. Render thread: заказ под `t` на колбэке N; на колбэке N+1 `committedFrameTime < t` →
     `missed += 1`.
   - Поздний показ (`late`): только если `FrameLoop.measuresPresentation == true` (оверлей, бенч) —
     `drawable.addPresentedHandler`, `presentedTime > targetPresentationTimestamp + 0.5 × frameInterval` → `late += 1`.
     Выключено — ни одного лишнего блока на кадр.
   - Публично: `FrameStats.presentedCount`, `missedCount`, `lateCount`, `callbackCount` (монотонные `Int`), плюс
     `hopLatency` (среднее и максимум: от вызова хука на render thread до начала commit'а на UIActor) — стадия
     `FrameStats.Stage.hop`, пишется только на vsync-commit'е.
   - `TimelineCadenceBenchmark` печатает вторую строку `link callbacks <n> Hz, missed <m>, hop avg <µs> max <µs>`.
   - Оверлей демо: строка `missed <n>/s late <m>/s` рядом с fps.
2. **Проверка ключа 120 Гц:** `BlinkHostView.didMoveToWindow`, один раз на процесс: iPhone,
   `screen.maximumFramesPerSecond > 60`, в `Bundle.main` нет `CADisableMinimumFrameDurationOnPhone == true` →
   `os_log(.fault)` «Blink: без CADisableMinimumFrameDurationOnPhone в Info.plist iPhone ограничит кадры 60 Гц».
3. **Переход на UIActor без аллокации:** `Scene.vsync(t)` вместо `Task { @UIActor }` на кадр будит один долгоживущий
   потребитель — `Task` на UIActor, созданный при первом vsync, который в цикле паркуется на `withUnsafeContinuation`;
   render thread резюмирует его (слот под `Mutex`, флаг «уже будили» — как `frameCommitPending`). Сцена освобождается —
   потребитель выходит (слабая ссылка, отмена). Бенч: аллокации на анимированный кадр в пути vsync → commit — на одну
   меньше, чем до задачи (цель: 0 на пути хопа).
   - `TimelineView(.animation(minimumInterval:))` (аудит плана 22): сцена публикует атомиком ближайшее время
     пересборки таймлайнов; `vsync(t)` не будит UIActor, если нет анимаций/клавиатуры и `t` раньше этого времени.
   - Скролл во время анимации: `scrollDidChange` не заводит Task, пока `source.isAnimating` — vsync-commit начинается с
     `syncScrolls`. Commit, выключающий анимации, проверяет `scrollOffsets.version` против последнего
     синхронизированного и, если отстал, планирует ещё один commit (иначе окно List осталось бы старым).
4. **Сон display link'а:**
   - Пустой колбэк — `nextFrame` вернул false, `!animating`, в последнем display list нет видео, у картинок нет
     следующего кадра анимации (`nextImageFrame` бесконечен), очередь декода пуста. После 4 пустых колбэков подряд
     render thread ставит `link.isPaused = true`.
   - Будильник `FrameLoop.wake()` (с любого потока): атомик-счётчик пробуждений + если на паузе —
     `CFRunLoopPerformBlock` в run loop render thread'а + `CFRunLoopWakeUp`, там `isPaused = false`. Гонка «решил
     спать ↔ пришёл будильник»: после `isPaused = true` render thread перечитывает счётчик пробуждений (seqCst) и,
     если он сдвинулся, сразу снимает паузу.
   - Кто будит: `SnapshotSource.publish`, `setAnimating(true)`, `ScrollOffsets` при изменении (запись с main),
     готовая декодированная картинка, `setContentsScale`, `layoutSubviews` (новый размер drawable), attach.
     `SnapshotSource` получает будильник от `FrameLoop` через слот (`Mutex`), как `onFrame`.
   - Фон: `BlinkHostView` на `didEnterBackground` → `loop.suspend()` (пауза, будильники игнорируются, GPU не трогаем),
     на `willEnterForeground` → `loop.resume()` (+ wake).
   - ponytail: видео в display list держит цикл бодрым даже на паузе плеера; апгрейд — KVO `timeControlStatus`.
5. **Замеры** (печать; assert — только на устройстве, где помечено):
   - `idle wakeups <n>/s` — колбэков за 1 с покоя в хосте на экране: до — ≈ частота дисплея, после — ≤ 4.
   - `wake latency <ms>` — от изменения `@State` до `presented` в покое: ≤ 2 кадров (assert на устройстве ≤ 17 мс).
   - `vsync hop allocs <n>/frame` — на анимированном кадре.
   - каденс `TimelineView` (план 22) после сна не падает: те же ≥ 0.9 × max на устройстве.

---

### Task 1: Метрики ресурсов в оверлее

**Files:** create `Sources/Blink/Diagnostics/ResourceUsage.swift`; modify `Sources/Blink/Diagnostics/FrameStats.swift`
(стадия `.gpu`, `gpuLoad`), `Sources/Blink/Render/FrameLoop.swift` (время GPU, `device`), `Demo/Sources/AppDelegate.swift`
(строка оверлея); тесты `Tests/BlinkTests/ResourceUsageTests.swift`, `FrameStatsTests` (дописать); бенч в
`Tests/BlinkBenchmarks/EncodeBenchmark.swift` — `resource sample` (аллокации на вызов, время).

- [ ] Тесты: `cpuPercent` растёт под нагрузкой (занять ядро на 200 мс — ≥ 50 %), 0 на первом вызове; `footprintBytes`
  растёт после выделения и заполнения 64 МБ; `gpuAllocatedBytes` растёт после создания буфера 16 МБ на устройстве;
  `FrameStats.gpuLoad` по синтетическим записям (`.gpu` 4 мс при кадрах через 8 мс → 0.5).
- [ ] Реализация по решению 0. `TEST`, `TEST-IOS`, `BENCH` (`resource sample: allocs 0`), `DEMO` (скриншот оверлея на
  симуляторе — строка видна у сцен tree, chat, feed).
- [ ] Commit `feat: метрики ресурсов — CPU, память, время и загрузка GPU, память Metal — в оверлее демо`.

### Task 2: Счётчики кадров и проверка ключа

**Files:** `Sources/Blink/Diagnostics/FrameStats.swift`, `Sources/Blink/Render/FrameLoop.swift`,
`Sources/Blink/Render/SnapshotSource.swift`, `Sources/Blink/Tree/Scene.swift` (отметка commit'а),
`Sources/Blink/Render/HostView.swift` (проверка ключа), `Demo/Sources/AppDelegate.swift` (строка оверлея),
тесты `Tests/BlinkTests/FrameStatsTests.swift` (есть — дописать) и host-тест в `Tests/BlinkTests/HostViewTests.swift`.

- [ ] Тесты: `FrameStats` считает presented/missed/late/callbacks; headless `SnapshotSource` — заказ под t без отметки
  commit'а даёт `missed`, с отметкой — нет; тихий commit (без публикации) тоже отмечается.
- [ ] Реализация по решениям 1–2. `measuresPresentation` — `public var` на `FrameLoop` (атомик).
- [ ] `TEST`, `TEST-IOS`, `BENCH` (прежние строки без роста аллокаций), `DEMO`.
- [ ] Commit `feat: счётчики кадров — пропущенные дедлайны UIActor, поздний показ, колбэки; проверка ключа 120 Гц`.

### Task 3: Хоп на UIActor без аллокации и скролл во время анимации

**Files:** `Sources/Blink/Tree/Scene.swift`, тесты `Tests/BlinkTests/` (сцена: vsync-commit'ы идут, потребитель
выходит с освобождением сцены), бенч `Tests/BlinkBenchmarks/AnimationBenchmark.swift` (`vsync hop allocs`).

- [ ] Тесты: 100 vsync подряд на анимированной сцене — 100 tick'ов с правильными временами (последнее время побеждает
  при коалесцировании); сцена освобождена — потребитель завершился (weak-ссылка nil, задача не висит);
  `scrollDidChange` во время анимации не даёт второго commit'а на кадр, а после конца анимации отставший скролл
  добирается commit'ом.
- [ ] Реализация по решению 3. Axiom-аудит concurrency после задачи (контроллер).
- [ ] `TEST`, `TEST-IOS`, `BENCH`: `vsync hop allocs` печатается, меньше прежнего.
- [ ] Commit `perf: vsync → UIActor одним потребителем без Task на кадр; скролл во время анимации — в vsync-commit`.

### Task 4: Сон display link'а в покое и в фоне

**Files:** `Sources/Blink/Render/FrameLoop.swift`, `Sources/Blink/Render/SnapshotSource.swift`,
`Sources/Blink/Render/ScrollOffsets.swift`, `Sources/Blink/Render/ImageStore.swift` (будильник на готовую картинку),
`Sources/Blink/Render/HostView.swift` (размер, масштаб, фон), тесты в `Tests/BlinkTests/HostViewTests.swift` (на
симуляторе, с настоящим окном), бенч `Tests/BlinkBenchmarks/TimelineCadenceBenchmark.swift` (дописать замеры решения 5).

- [ ] Тесты (симулятор, хост на экране): 0.2 с покоя → цикл на паузе, колбэков за следующие 0.5 с ≤ 2; смена `@State`
  → кадр показан (presented +1) не позже 2 кадров; смещение `ScrollOffsets` с main → кадр; картинка декодировалась →
  кадр; анимация 0.3 с идёт с обычной частотой и после неё цикл засыпает; `didEnterBackground` → колбэков нет даже при
  смене `@State`; `willEnterForeground` → кадр со свежим состоянием.
- [ ] Реализация по решению 4. Axiom-аудит concurrency после задачи (контроллер).
- [ ] Замеры решения 5 — в `TimelineCadenceBenchmark` (idle wakeups, wake latency). `TEST-IOS`, `BENCH`, `DEMO`,
  `MAESTRO chat chat.yaml`, `MAESTRO feed feed.yaml` (прокрутка, анимации — ничего не замерзает).
- [ ] Спек: подраздел про сон цикла и счётчики (§1 или §2 — по структуре); «Отложено» — KVO видео, адаптивная частота.
- [ ] Commit `perf: display link спит в покое и в фоне — будильники на публикацию, анимации, скролл, картинки, размер`.
