# Feed Parity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 21 закрывает пробелы фреймворка, найденные сравнением с лентой Stratoapp
(`docs/superpowers/analysis/2026-09-29-feed-readiness.md`, §3), и проверяет Blink живой сценой `feed` — лентой по образцу
Stratoapp (`docs/superpowers/analysis/2026-09-29-stratoapp-feed-inventory.md`).

**Architecture:** Десять задач фреймворка идут по подсистемам (текст, раскладка, картинки, видео, скролл и жесты,
наблюдатели, анимация, фигуры, эффекты); две последние собирают демо-ленту на всём этом и меряют её. Новые API —
с именами SwiftUI, где аналог есть; свои имена (`scrollEdgeHandoff`, `onTruncationChange`, `fadeIn`, `contentShadow`) —
только там, где у SwiftUI аналога нет.

**Tech Stack:** Swift 6 (strict concurrency), CoreText, ImageIO, UIKit (`UIImage(systemName:)`, `UIScrollView`), Metal,
Swift Testing, XCTest-бенчмарки, xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (текст §4, раскладка §3, картинки и медиа
§6/§6.1, эффекты §6.2, ввод §7/§7.1–7.2, скролл §8, анимации §9/§9.1–9.2, доступность §10).

Подпроекты 1–20 в `main` (405b86e). Доказательства с file:line по каждому пробелу — в анализе, §2 и §3; исполнитель
читает соответствующий пункт анализа перед задачей.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac. Код UIKit — под
  `#if canImport(UIKit)`; на Mac — аналог AppKit, где он нужен тестам (например `NSImage(systemSymbolName:)`).
- Swift 6, strict concurrency. Новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `DisplayListBuilder.build`, `BatchBuilder.build`, `HitTester` — функции входа.
- Аллокации: прежние asserts не меняются; тихий commit и прокрутка `list 100k` — 0 / 125; кадр без изменений
  (только смещение) — 0; новые наблюдатели и затухания не аллоцируют на кадре.
- Размеры: `RectInstance` 112, `PaintProps` stride 144, `Node` 28, `Uniforms` 32, `GradientStop` 32, `Sampling` 64 — тестами.
  Не хватает места в `PaintProps` — боковая таблица дерева (как стопы градиента), не новое поле.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс. Asserts времени — только на устройстве.
- Команды `TEST`, `TEST-IOS`, `DEMO`, `MAESTRO` — как в плане 14 (`docs/superpowers/plans/2026-09-26-environment-geometry.md`,
  Global Constraints). `BENCH` — только с `-enableCodeCoverage NO`:
  `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -enableCodeCoverage NO -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|passed|failed|error"`.
  Счёт тестов — из `.xcresult` (`xcrun xcresulttool get test-results summary --path …`), дословно. Maestro и
  `TEST-IOS` одновременно не гонять. Пиксельные тесты — только на Mac. Симулятор — `3F6FAC20-AB7F-4176-9E6A-711D6A01F826`,
  если на нём не запущено чужое приложение `ru.khidi1.app`; иначе `874F2CF2-9EC5-44D8-8C8F-EE4216736E93` (в командах
  подставить его id).
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с
  падающим тестом не коммитить.
- Стиль: doc-комментарии по-русски; `ponytail:` для осознанных потолков; индексные `while` на горячих путях;
  `rm`/`cp` — только `/bin/rm`, `/bin/cp`; SourceKit устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Свои шрифты** (анализ §3 п. 1).
   - `Font.custom(_ family: String, size: Float, weight: Float = 400, relativeTo: TextStyle? = nil, italic: Bool = false)`;
     в `Font` — `family: String?` (входит в `Hashable`, ключ таблицы шрифтов). Вес и курсив спанов работают как у
     системного.
   - `makeCTFont`: при `family` — дескриптор `kCTFontFamilyNameAttribute` + `kCTFontTraitsAttribute[kCTFontWeightTrait]`
     → `CTFontCreateWithFontDescriptor`. Семейство не найдено (CoreText вернул другое) — системный шрифт и одно
     сообщение `os_log` на семейство.
   - Курсив: если у семейства есть курсивное начертание (`CTFontCreateCopyWithSymbolicTraits(.italic)`), оно; иначе
     синтетический — матрица сдвига `c = 0.2126` (tan 12°), как у Stratoapp.
   - Dynamic Type (`relativeTo`) — как у системного. Регистрация файлов шрифта — приложение
     (`CTFontManagerRegisterFontsForURL`); демо берёт системное семейство «Avenir Next» вместо Manrope.
2. **Раскладка** (анализ §3 п. 4, 17, 22).
   - `ContentMode { fit, fill }`. `.aspectRatio(_ ratio: Float, contentMode: ContentMode = .fit)` (ratio = ширина / высота):
     ребёнку предлагается наибольший (`.fit`) или наименьший покрывающий (`.fill`) прямоугольник с этим соотношением в
     предложении; по неограниченной оси (строка `List`) — из ограниченной. Обе оси неограничены — размер ребёнка.
   - `Image.scaledToFill()` (и у `AnimatedImage`): картинка покрывает рамку, лишнее срезается по центру через uv, как
     `VideoLayer` с `.fill`; `.clipped()` не нужен.
   - `.layoutPriority(_ p: Double)`: если сумма детей ограниченного стека по главной оси больше места, дети с меньшим
     приоритетом перемеряются с остатком (`Text` усекается «…»). Стек, где никто не задал приоритет, раскладывается
     как сейчас.
   - `.overlay(alignment: Alignment = .center) { … }` и `.background(alignment: Alignment = .center) { … }`: размер —
     по базе, накладка получает предложение размером базы и выравнивается в ней.
3. **Иконки** (п. 5).
   - `Image(systemName: String)`, `Image(_ name: String, bundle: Bundle?)` из asset catalog (прежний `Image(named:)` —
     файл в бандле — остаётся), `.renderingMode(_ mode: TemplateRenderingMode)` с `.template`/`.original`.
   - Символ по умолчанию — шаблон (как у SwiftUI), картинка каталога — оригинал. Шаблон растеризуется белым, цвет —
     `foregroundColor` окружения в `tint` квада (`quad_fragment` уже умножает на `tint`; шейдер не меняется).
   - Собственный размер символа — `UIImage(systemName:withConfiguration:)` с размером и весом шрифта окружения,
     кэш по (имя, размер, вес). Растеризация — на фоне декода, в пиксельный размер рамки (`UIGraphicsImageRenderer`).
   - `ImageSource`: новые случаи `.symbol(name:pointSize:weight:)`, `.asset(name:bundlePath:)`.
4. **Готовность картинки** (п. 6, 18).
   - `Image(...).fadeIn(duration: Double = 0.2)` (и `AnimatedImage`): если картинка была не готова, когда её квад
     впервые попал в кадр, после декода она проявляется за `duration`. Только render thread: время готовности в
     `ImageStore`, множитель opacity квада в `DisplayListBuilder`, `nextImageFrame` до конца затухания. Готовая заранее
     (prefetch в overscan) появляется сразу.
   - Передекод: запрос в 1.5× больше декодированного разрешения → новый декод, старая текстура показывается до
     готовности новой.
   - Фаза загрузки для приложения (`AsyncImage`) — отложено.
5. **Видео по плееру** (п. 3). `VideoRegistry` ведёт запись по `ObjectIdentifier(player)` со счётчиком ссылок: сколько
   бы `VideoLayer` ни показывали один `AVPlayer`, у него один output и один последний кадр; второй слой рисует кадр
   сразу, в том числе на паузе. Снятие последнего слоя снимает output. API не меняется.
6. **Вложенный скролл и drag** (п. 2, 8, 11).
   - `.scrollBounceBehavior(_ b: ScrollBounceBehavior)` — `.automatic` (как сейчас), `.always`, `.basedOnSize`
     (резинка, только если контент больше контейнера); по оси самого скролла.
   - `.scrollEdgeHandoff(_ edges: Edge.Set = .all)` на `ScrollView`/`List`: у перечисленного края (leading/trailing —
     логические, RTL), когда смещение у края (допуск 0.5 pt) и палец тянет наружу, скролл не начинает свой pan, если
     есть объемлющая drag-цель (`.onDrag`) с этой осью или без оси — жест получает она. Решение — чистая функция
     (тестируется на Mac), вызов — из `BlinkScrollView.gestureRecognizerShouldBegin`.
   - Касание на заслоне над внутренним скроллом уходит ближайшему незакрытому скроллу-предку, а не host'у целиком
     (ponytail `HostView.swift` у `isCovered`).
   - `DragValue.velocity: SIMD2<Float>` (pt/с, `pan.velocity(in:)`) и `predictedEndTranslation`
     (`translation + velocity · 0.998 / (1 − 0.998) / 1000`, как проекция `UIScrollView.decelerationRate.normal`).
7. **Наблюдатели** (п. 10, 19).
   - `.onScrollVisibilityChange(threshold: Double = 0.5) { visible in }` — доля рамки в видимой части ближайшего
     скролла пересекла порог; считается после publish в проходе geometry watchers. Первый вызов — только когда видно;
     удаление ноды вызова не даёт.
   - `Text(...).onTruncationChange { truncated in }` — шейпер сообщает, упёрся ли текст в `lineLimit`; вызов после
     commit при смене.
8. **Анимация** (п. 7, 12).
   - `withAnimation(_:completionCriteria:_:completion:)`, `AnimationCompletionCriteria { logicallyComplete, removed }`:
     completion — на UIActor, когда все записи `AnimationTable` (включая переходы, призраки, FLIP, keyframes), заведённые
     в этой транзакции, прошли свою длительность (`logicallyComplete`) или сняты (`removed`). Без анимаций — на
     следующем commit. Бесконечный повтор completion не даёт. Тик — без аллокаций.
   - FLIP листа: смена props текста или картинки под анимацией (не Reduce Motion), меняющая размер, пишет FLIP как
     `place` — строки `List` ниже съезжают плавно.
   - Демо-чат: удаление после «Таноса» — через completion вместо `Task.sleep` (ponytail плана 20 снимается).
9. **Фигуры** (п. 14, 15).
   - `StrokeStyle(lineWidth:lineCap:dash: [Float] = [], dashPhase: Float = 0)`: штрих по длине дуги у `Circle` (с `trim`
     и без); у остальных фигур `dash` не применяется (ponytail в doc). Берутся первые два значения (штрих, пробел).
   - `LinearGradient(colors:/stops:, startPoint: UnitPoint, endPoint: UnitPoint, space:)` — произвольное направление;
     прежние `axis:` — частные случаи. `.stroke(_ g: LinearGradient, style:)` у фигур, как `AngularGradient`.
   - `EnvironmentValues.accessibilityDifferentiateWithoutColor` из `UIAccessibility.shouldDifferentiateWithoutColor`
     (и уведомления), как Reduce Transparency.
10. **Эффекты** (п. 16, 20).
    - `.contentShadow(color:radius:x:y:)` — тень по альфе содержимого: поддерево в слой, под ним — размытая альфа слоя
      цветом со сдвигом (шаг `.blur` плана 12). Прежний `.shadow` (по радиусам обёртки, дешёвый) не меняется.
    - `LayerEffect(function:bundle:parameters:maxSampleOffset:)`: функция из `default.metallib` данного бандла
      (`device.makeDefaultLibrary(bundle:)`), кэш по (бандл, имя).
    - Встроенный `LayerEffect.alphaThreshold(_ t: Float = 0.5, smoothing: Float = 0.04, margin: Float)` (margin —
      запас выборки ≥ 3σ размытия внутри) для «липких» капель: `content.blur(radius:).layerEffect(.alphaThreshold(...))`.
11. **Демо-лента** — сцена `feed` (`Demo/Sources/FeedDemo.swift`, режим `feed` в `AppDelegate`): лента по инвентарю
    Stratoapp на API выше. Состав — в задачах 11–12. Шрифт — «Avenir Next»; картинки и видео — генерируются, как
    `DemoMedia` чата.

## Отложено (не в этом плане)

- `.scrollPosition` (позиция вложенного скролла переживает окно `List`): обход — страница в модели + `scrollTo(x:)` в
  `.onAppear`, как у Stratoapp (`FeedVisibleMediaTracker`).
- `.contentTransition(.numericText)` — разряды отдельными `Text` с переходами.
- `.accessibilityElement(children: .contain)`, `accessibilityRepresentation`, действие на контейнере без слияния.
- Свои `EnvironmentKey`, `@Observable`; фаза загрузки `AsyncImage`; `dash` у фигур кроме `Circle`;
  `.scrollBounceBehavior(.never)`; ленивый горизонтальный список.

## File Structure

```
Sources/Blink/Text/FontTable.swift, Shaper.swift       (modify) Font.family, custom, синтетический курсив, флаг усечения
Sources/Blink/Tree/Layout.swift, Props.swift, RenderTree.swift (modify) aspectRatio, layoutPriority, overlay/background
Sources/Blink/View/Modifiers.swift, Primitives.swift    (modify) .aspectRatio, .layoutPriority, .overlay, Image: fill/symbol/asset/renderingMode/fadeIn
Sources/Blink/Text/Images.swift, Render/ImageStore.swift (modify) ImageSource.symbol/.asset, растеризация, готовность, передекод
Sources/Blink/Render/VideoStore.swift                    (modify) запись по плееру, счётчик ссылок
Sources/Blink/Render/HostView.swift, SnapshotSource.swift, View/Gestures.swift, View/ScrollView.swift, View/List.swift, Tree/Scroll.swift (modify) bounce, handoff, заслон, скорость
Sources/Blink/View/ScrollObservers.swift, Tree/Scene.swift (modify) onScrollVisibilityChange, onTruncationChange
Sources/Blink/View/Transaction.swift, Tree/AnimationTable.swift, View/Reconciler.swift (modify) completion, FLIP листа
Sources/Blink/View/Shapes.swift, Render/Shaders.metal, View/Environment.swift (modify) dash, направление градиента, DWC
Sources/Blink/View/Effects.swift, Render/Renderer.swift, Tree/DisplayListBuilder.swift (modify) contentShadow, бандл, alphaThreshold
Tests/BlinkTests/ FontTests, AspectRatioTests, SymbolImageTests, ImageFadeTests, VideoHandoffTests, ScrollHandoffTests,
  (iOS) HostScrollTests, VisibilityTests, CompletionTests, ListRowAnimationTests, StrokeDashTests, GradientPixelTests,
  ContentShadowPixelTests, LayerEffectTests (create/modify)
Tests/BlinkBenchmarks/FeedBenchmark.swift (create)
Demo/Sources/FeedDemo.swift, FeedMedia.swift (create), AppDelegate.swift, ChatDemo.swift (modify); Demo/Maestro/feed.yaml, feed-a11y.yaml (create)
docs/superpowers/specs/2026-09-18-blink-architecture-design.md (modify); docs/superpowers/analysis/2026-09-29-feed-readiness.md (modify)
```

---

### Task 1: Свои шрифты

- **Interfaces:** `Font.family`, `Font.custom(_:size:weight:relativeTo:italic:)`, синтетический курсив в `makeCTFont`.
- **Tests** (`FontTests`, Mac и iOS):
  - «Avenir Next» 17: ширина строки отличается от системного 17; вес 700 шире 400;
  - семейство без курсива (исполнитель находит системное на обеих платформах): курсив наклонён — матрица шрифта
    или контур глифа «l» (верх правее низа);
  - неизвестное семейство — та же ширина, что у системного;
  - спаны `Text + Text` с `.bold()` в своём семействе — вес меняется, семейство то же;
  - `Font` с разными `family` — разные ключи таблицы.
- **Run:** `TEST`, `TEST-IOS`. Commit `feat: свои шрифты — Font.custom, синтетический курсив`.

### Task 2: Раскладка — aspectRatio, fill, layoutPriority, overlay

- **Interfaces:** `ContentMode`, `.aspectRatio(_:contentMode:)`, `Image.scaledToFill()`, `AnimatedImage.scaledToFill()`,
  `.layoutPriority(_:)`, `.overlay(alignment:content:)`, `.background(alignment:content:)`.
- **Tests:**
  - aspectRatio: в строке `List` шириной 390 при ratio 4/5 — высота 487.5; `.fit` в 300×300 при 2:1 — 300×150;
    `.fill` в 300×300 при 2:1 — 600×300;
  - fill: uv квада картинки 400×200 в рамке 100×100 — центральная половина по x; `fit` — прежний;
  - layoutPriority: `HStack { Text(длинное).lineLimit(1); badge }` в 200 pt — badge целиком, текст усечён, сумма ≤ 200;
    без приоритетов — прежняя раскладка (регрессия);
  - overlay: размер — базы; накладка `.topTrailing` в углу базы; background под базой.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: раскладка — aspectRatio, scaledToFill, layoutPriority, overlay`.

### Task 3: Иконки — SF Symbols, asset catalog, шаблон

- **Interfaces:** `Image(systemName:)`, `Image(_:bundle:)`, `TemplateRenderingMode`, `.renderingMode(_:)`,
  `ImageSource.symbol`, `.asset`.
- **Tests:**
  - собственный размер `Image(systemName: "heart")` при шрифте 17 — ненулевой, растёт с размером шрифта;
  - растр символа (CPU, до GPU): непрозрачные пиксели есть, цвет белый; `tint` квада = `foregroundColor` окружения;
    `.original` у каталога — `tint` 1;
  - неизвестное имя — пустой квад без падения, одно сообщение в лог;
  - пиксели (Mac): красное сердце на белом — красное.
- **Run:** `TEST`, `TEST-IOS`. Commit `feat: иконки — Image(systemName:), asset catalog, renderingMode(.template)`.

### Task 4: Готовность картинки — затухание и передекод

- **Interfaces:** `Image.fadeIn(duration:)`, `AnimatedImage.fadeIn(duration:)`, время готовности в `ImageStore`,
  множитель opacity в `DisplayListBuilder`, передекод по размеру.
- **Tests:**
  - картинка не готова при первом кадре → после готовности opacity квада растёт 0 → 1 за `duration` (часы кадров),
    `nextImageFrame` стоит до конца;
  - готовая до первого показа — opacity 1 сразу;
  - без `fadeIn` — прежнее поведение;
  - запрос 72 pt после декода под 34 pt → второй декод; до его готовности квад со старой текстурой;
  - кадр без затуханий — 0 аллокаций (BENCH, прежние строки).
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: картинки — fadeIn после декода, передекод крупнее`.

### Task 5: Видео — один источник на плеер

- **Interfaces:** `VideoRegistry.add/remove` со счётчиком по `ObjectIdentifier(player)`.
- **Tests:**
  - два `VideoLayer` одного плеера — одна запись, один output на item'е;
  - второй слой, добавленный после первого кадра, в первом же кадре рисует тот же кадр (и на паузе);
  - снятие первого — второй продолжает, output жив; снятие обоих — output снят;
  - `media video` бенч — прежние числа.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: видео — один источник кадров на AVPlayer для нескольких VideoLayer`.

### Task 6: Вложенный скролл и drag

- **Interfaces:** `ScrollBounceBehavior`, `.scrollBounceBehavior(_:)`, `.scrollEdgeHandoff(_:)`, флаги в `ScrollPayload` →
  `ScrollInfo` → `BlinkScrollView`, чистая функция отдачи у края, подъём заслона к скроллу-предку,
  `DragValue.velocity`, `DragValue.predictedEndTranslation`.
- **Tests:**
  - чистая функция (Mac): у leading-края, палец вправо, есть объемлющий drag по x → отдать; не у края → нет; палец
    влево → нет; нет drag-цели → нет; RTL — края меняются;
  - (iOS) `HostScrollTests`: `alwaysBounceHorizontal` по поведению; заслон над внутренним скроллом → hit-test
    возвращает внешний `BlinkScrollView`;
  - (iOS) `.onDrag` получает `velocity` из pan'а, `predictedEndTranslation` — по формуле.
- **Run:** `TEST`, `TEST-IOS`. Commit `feat: вложенный скролл — bounce, отдача у края, заслон, скорость drag`.

### Task 7: Наблюдатели — видимость в скролле и усечение текста

- **Interfaces:** `.onScrollVisibilityChange(threshold:_:)`, `Text.onTruncationChange(_:)`, флаг усечения в раскладке
  текста.
- **Tests:**
  - строка `List` уезжает: 60 % видно → true, 40 % → false, повтор того же — без вызова; вне скролла — видимость
    по сцене;
  - первый вызов только при видимости; удаление ноды — без вызова;
  - `lineLimit(2)` на 5 строк → true; `lineLimit(0)` → false; смена текста на короткий → false;
  - тихий commit с наблюдателями — 0 аллокаций.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: наблюдатели — onScrollVisibilityChange, onTruncationChange`.

### Task 8: Анимация — completion и FLIP листа

- **Interfaces:** `AnimationCompletionCriteria`, `withAnimation(_:completionCriteria:_:completion:)`, группа транзакции в
  записях `AnimationTable`, FLIP при смене размера листа.
- **Tests:**
  - linear 0.3 с: completion после 0.3 с, не раньше; spring — `logicallyComplete` по длительности, `removed` — по снятию;
  - переход удаления (призрак) — completion после призрака; без анимаций — на следующем commit;
  - `repeatForever` — completion не приходит; Reduce Motion — сразу;
  - `lineLimit(2)` → `lineLimit(0)` под анимацией в строке `List`: строки ниже едут от старых мест (по образцу
    `rowGrowingUnderAnimationSlidesRowsBelow`);
  - тик — 0 аллокаций.
- **Демо-чат:** «Удалить» — удаление в completion растворения.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`, `MAESTRO chat`. Commit `feat: анимация — completion у withAnimation, FLIP при смене размера листа`.

### Task 9: Фигуры — штрих, направление градиента, Differentiate Without Color

- **Interfaces:** `StrokeStyle.dash/dashPhase`, `LinearGradient(startPoint:endPoint:)`, `.stroke(LinearGradient, …)`,
  `EnvironmentValues.accessibilityDifferentiateWithoutColor`.
- **Tests (пиксели на Mac):**
  - кольцо `dash [8, 16]`: по окружности чередуются штрих и пробел нужной длины; `trim` + dash;
  - диагональный градиент (`.topLeading` → `.bottomTrailing`): угол ≈ первый цвет, противоположный ≈ последний,
    центр — середина; прежний `axis:` — пиксели те же;
  - обводка кольца линейным градиентом;
  - окружение: host передаёт настройку (iOS).
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: фигуры — пунктир, градиент любого направления и обводка им, Differentiate Without Color`.

### Task 10: Эффекты — тень по альфе, шейдер из бандла, порог альфы

- **Interfaces:** `.contentShadow(color:radius:x:y:)`, `LayerEffect(function:bundle:…)`, `LayerEffect.alphaThreshold(…)`,
  `blink_alpha_threshold` в `Shaders.metal`.
- **Tests (пиксели на Mac):**
  - `contentShadow` у круга: пиксели под сдвинутым кругом вне самого круга — тёмные, по углам рамки — фон;
  - два круга 28 pt на расстоянии 6 pt, `blur(8)` + `alphaThreshold` — точка между ними непрозрачна (слились);
    на расстоянии 40 pt — прозрачна; края кругов резкие (порог);
  - функция из бандла тестов/модуля находится; неизвестная — обычный композит.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: эффекты — contentShadow, LayerEffect из бандла, alphaThreshold`.

### Task 11: Демо-лента — ядро и бенчмарк

- **Сцена `feed`:**
  - глобальный шрифт — «Avenir Next»;
  - навбар из стеклянных кнопок: профиль, пилюля-вордмарк, колокол с бейджем, «+»; прячется при скролле вниз
    (72 pt, `offset`), под Reduce Motion — прозрачностью;
  - лента сторис: горизонтальный `ScrollView`, аватары 72 pt, кольца сегментами диагональным градиентом,
    просмотренные — серые, пунктир под DWC;
    - своя сторис с кольцом загрузки;
    - оттяжка за начало — «липкая» капля (`blur` + `alphaThreshold`) и тост «новая история»;
  - посты (60, генерируются):
    - шапка 56 pt: аватар 34 pt `scaledToFill`, имя с бейджем через `layoutPriority`, адрес, `ellipsis`;
    - медиа по соотношению в пределах [1/1.91, 16/9] с `scaledToFill` и `fadeIn`;
    - карусель: пейджинг, точки окном по 5, счётчик «N / M» на стекле, если в карусели только фото;
    - видео с автоплеем по `onScrollVisibilityChange` и кнопкой звука (символ, стекло 32 pt), одна GIF;
  - двойной тап — сердце: keyframes и `contentShadow`;
  - действия: символы `heart`/`bubble.right`/`paperplane`/`bookmark`, шаблон, лайк — красным; счётчики в формате K/M;
  - описание:
    - жирное имя, хэштеги цветом, упоминания ссылкой (тап — тост);
    - `lineLimit(2)`, «ещё» по `onTruncationChange`, раскрытие пружиной;
  - метаданные: «Посмотреть комментарии (N)» и относительная дата;
  - пагинация сентинелом: +20 постов, футер-спиннер;
  - pull-to-refresh «липкой» каплей по резинке `List` и фазе, новые посты в начало;
  - скелетон-шиммер 0.8 с на холодном старте → crossfade;
  - нижнее затухание к краю;
  - идентификаторы `feed.*`.
- **Бенчмарк** `FeedBenchmark` («feed 60 posts»): сборка + commit; кадр прокрутки на UIActor и render, аллокации
  кадра только смещения — 0. Asserts времени — на устройстве (UIActor кадр ≤ 1 мс, display list ≤ 1 мс).
- **Maestro** `feed.yaml`:
  - сцена открылась, лента листается;
  - двойной тап — «нравится N+1»;
  - «ещё» раскрывает текст;
  - свайп карусели — счётчик «2 / N»;
  - pull-to-refresh — новый пост сверху.
- **Run:** `DEMO`, `MAESTRO feed`, `BENCH`. Commit `feat: демо-лента — сцена feed по образцу Stratoapp, бенчмарк feed`.

### Task 12: Демо-лента — взаимодействия, доступность, спек

- **Pinch-zoom:**
  - медиа поднимается в корневой оверлей по рамке из `.onGeometryChange`;
  - затемнение до 0.8, масштаб в пределах [1, 4];
  - видео — тем же плеером (handoff задачи 5);
  - возврат — пружиной, подмена обратно — в completion.
- **Открытие поста** (тап по медиа): hero-полёт в полноэкранный просмотр.
  - Закрытие — `.onDrag(axis: .horizontal)` с сопротивлением 0.55. Коммит — 28 % ширины или скорость 800 pt/с.
  - Карусель в просмотре отдаёт край жесту закрытия (`scrollEdgeHandoff`).
- **Шторка комментариев:** детенты 0.5 и 5/6, `List` комментариев. У верха списка жест уходит шторке.
- **Меню ⋯:** стеклянная карточка у кнопки.
- **Доступность:**
  - действие «Обновить» на пилюле-вордмарке;
  - значение кольца загрузки — «45 %»;
  - Maestro `feed-a11y.yaml`: идентификаторы и действия.
- **Спек:** новые подразделы — текст и шрифты, картинки и иконки, фигуры и эффекты, вложенный скролл и drag,
  наблюдатели, completion. Номера — по структуре спека.
- **Анализ:** в `2026-09-29-feed-readiness.md` — обновление «закрыто подпроектом 21» по пунктам §3, отложенное
  перечислить.
- **Run:** `DEMO`, `MAESTRO feed/feed-a11y/chat`, `BENCH`. Commit `feat: демо-лента — зум, hero, шторка, доступность; спек`.
