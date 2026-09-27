# Media and Shapes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 17 закрывает пункты 10 и 11 из `docs/superpowers/analysis/2026-09-26-chat-readiness.md`:
- view API для возможностей рендера, которые уже есть: `.shadow`, `.border`, линейный градиент, фигуры `Circle`/`Capsule`/`RoundedRectangle` с `.fill`/`.stroke`;
- дуга обводки (`trim`) и конический градиент в шейдере — кольца прогресса и сторис;
- анимированные картинки (GIF/APNG/WebP) и видео кадрами в Metal.

Наложения поверх медиа и обрезка по кругу (кружки-видео) работают теми же clip'ами и группами, что и у остального Metal-содержимого.

**Architecture:**
- **Фигуры и тень/рамка/градиент.** Это `PaintProps`, которые рендер уже рисует: радиусы, `borderColor/Width`, `shadowColor/Blur/Offset`, `fill2` + `gradientAxis`. Задача — дать к ним view API.
- **Дуга и конический градиент.** Новые поля инстанса в резерве `RectInstance` (`_pad1/_pad2`): доли начала и конца дуги. `gradientAxis == 3` — угловой градиент. Всё это — ветки в `rect_fragment`.
- **Анимированная картинка.** Декод всех кадров (с даунсэмплингом и лимитом байт) в текстуры `ImageStore`. Кадр выбирается на render thread по времени показа. Пока анимированная картинка в кадре, `SnapshotSource.nextFrame` перестраивает DisplayList, как при смене смещения скролла, — UIActor для этого не нужен.
- **Видео.** `AVPlayerItemVideoOutput` (BGRA) и `CVMetalTextureCache` на render thread: новый pixel buffer на время кадра становится текстурой в слоте `TextureTable` и рисуется квадом. Плеером управляет приложение (`AVPlayer`).

**Tech Stack:** Swift 6 (strict concurrency), Metal (шейдеры `Shaders.metal`), ImageIO (кадры и задержки анимированных картинок), AVFoundation (`AVPlayerItemVideoOutput`), CoreVideo (`CVMetalTextureCache`), Swift Testing, XCTest-бенчмарки, xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md`:
- §6 примитивы и батчинг: rect-инстанс с SDF, квады текстур, TextureTable;
- §3 потоки: render thread решает, рисовать ли кадр;
- §10 картинки: декод в фоне, бюджет, вытеснение.

Подпроекты 1–16 в `main` (6fe49ba). Используются:
- `RectInstance`, `QuadInstance`, `rect_fragment`, `quad_fragment`;
- `DisplayListBuilder` (`.rect`, `.image`);
- `ImageStore`, `DecodeQueue`, `TextureTable`, `ImageRegistry`, `Image`;
- `SnapshotSource.nextFrame` (перестройка по версии скроллов);
- `PaintProps`, `Rectangle`, `_GroupModifier`, `ClipShape`.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency. Новых `nonisolated(unsafe)` нет. `@unchecked Sendable` — только для обёрток AVFoundation/CoreVideo с документированным потоком владения, по образцу `ImageStore`.
- Чистота (спек §2): `SnapshotBuilder.build`, `DisplayListBuilder.build`, `BatchBuilder.build` — функции входа; время кадра — вход.
- Аллокации: прежние asserts не меняются. Кадр с анимированной картинкой или видео на тёплом пути — без аллокаций: текстуры переиспользуются, пул и кэш.
- Шейдеры: инстанс `RectInstance` остаётся 112 байт — новые поля только в `_pad1/_pad2` и в кодировке `gradientAxis`. Пиксельные тесты — только на Mac, на симуляторе нет bindless.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс. Asserts времени — только на устройстве.
- `PaintProps` заполнен (128 байт, свободен 1 байт): поля дуги `trimFrom`/`trimTo` (2 × Float) растят его до 144 — решение контроллера до исполнения. Assert stride обновить на 144, BENCH snapshot/declarative/anim сравнить до и после.
- Команды `TEST`, `TEST-IOS`, `DEMO`, `MAESTRO` — как в плане 14 (`docs/superpowers/plans/2026-09-26-environment-geometry.md`, Global Constraints). `BENCH` — только с `-enableCodeCoverage NO`: `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -enableCodeCoverage NO -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|passed|failed|error"`. Схема по умолчанию собирает Release с покрытием, и цифры искажены.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с падающим тестом не коммитить.
- Стиль:
  - doc-комментарии по-русски;
  - осознанные потолки помечаются `ponytail:` с путём апгрейда;
  - на горячих путях — индексные `while`-циклы;
  - `rm`/`cp` — только `/bin/rm`, `/bin/cp`;
  - SourceKit устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Модификаторы и фигуры.**
   - `.shadow(color:radius:x:y:)` — тень формы обёртки: рамка с радиусами обёртки, а не альфа содержимого, как у SwiftUI (ponytail). Скруглённая тень — `.background(color, cornerRadius:).shadow(…)`: тень ставится на ту же ноду, если сверху обёртка заливки, иначе на свою обёртку.
   - `.border(_ color:, width:, cornerRadius: = 0)` — рамка обёртки, поверх содержимого (overlay, как у SwiftUI; решение F1 финального ревью): snapshot рисует рамку контейнера op'ом после детей.
   - `.shadow` после `.frame`/`.padding` над фигурой или любой обёрткой `_GroupModifier` уходит внутрь (`_ShapedShadow`, решение F3 финального ревью); ponytail: у обёртки без заливки тень — по её рамке, вторая `.shadow` через `.frame` заменяет первую.
   - `LinearGradient(colors: [a, b], axis: .horizontal | .vertical)` — только 2 цвета и 2 оси, как умеет рендер; `.background(_ gradient:, cornerRadius:)`.
   - Фигуры — листья `.rect` с радиусами:
     - `Circle()` — радиус половины меньшей стороны, как `.capsule` у `ClipShape`, в квадрате;
     - `Capsule()`;
     - `RoundedRectangle(cornerRadius:)`.
   - Модификаторы фигур `.fill(_ color | gradient)`, `.stroke(_ color, lineWidth:)` и `.strokeBorder(_ color, lineWidth:)` возвращают фигуру (Equatable-лист). Обводка — `borderWidth/borderColor` при прозрачной заливке:
     - `stroke` — по центру контура, как у SwiftUI (решение контроллера после ревью Task 2, M6): половина линии снаружи рамки ноды. Snapshot раздувает paint-frame (после квадрата круга) и ненулевые радиусы на `lineWidth/2` (`PaintProps.centeredStroke`), рамка рисуется внутрь от раздутого края на полную ширину; culling — по раздутой рамке, hit-test — по рамке ноды. Нулевые радиусы остаются острыми (miter).
     - `strokeBorder` — внутрь от контура, линия целиком в рамке ноды.
     - `.fill(a).stroke(b)` — заливка остаётся под обводкой (SwiftUI iOS 17); угловая обводка поверх линейной заливки — побеждает обводка (общие `fill2`/`gradientAxis`), заливка — первым цветом. `.stroke(b).fill(a)` — заливка заменяет краску целиком (решение F6 финального ревью).
2. **Дуга и конический градиент.**
   - `RectInstance._pad1/_pad2` становятся `trimFrom`/`trimTo`, доли от 0 до 1 по часовой от 3 часов (ось +x), как у SwiftUI (решение контроллера после ревью Task 2; было — от 12 часов). `trimTo − trimFrom < 1` включает дугу. Только для фигуры-обводки: у заливки дуга — сектор, ponytail.
   - `gradientAxis == 3` — угловой градиент рамки: `borderColor` на 3 часах, к `fill2` (`color1`) по часовой. Как у SwiftUI, привязан к форме, а не к `trim`: смещения на `trimFrom` нет (решение контроллера после ревью Task 2).
   - Кольцо от 12 часов — как в SwiftUI: `.rotationEffect(.degrees(-90))`.
   - API: `Circle().trim(from:to:)`, `.stroke(AngularGradient(colors: [a, b]), lineWidth:)` (по центру контура) и `.strokeBorder(AngularGradient(…), lineWidth:)` (внутрь). Дуга и угловой градиент работают с обоими: центр формы общий.
   - Анимируются: `trimTo` — новое `AnimatableProperty` (кольцо прогресса), цвета и ширина — как раньше.
   - SDF дуги в `rect_fragment`: клин [from, to] полуплоскостями лучей-концов и биссектрисы дуги (без неё у клина или зазора уже пикселя — «призрак» напротив), альфа 0 вне него. Концы плоские, скругление концов — ponytail.
3. **Анимированные картинки.**
   - `AnimatedImage(_ source: ImageSource)` — лист `.image` с флагом «анимированная» в payload: бит 30.
   - `ImageStore` декодирует все кадры и их задержки (`kCGImagePropertyGIFDictionary`/`APNG`/`WebP`, `DelayTime`). Даунсэмплинг — по `maxPixel`. Лимит: ≤ 120 кадров, вся сетка атласа ≤ 16 МБ, дальше каждый n-й кадр (ponytail). Один оставшийся кадр или файл без словаря анимации — статично.
   - Как построено: все кадры — в один атлас-грид на картинку, одна текстура в одном слоте `TextureTable` (слот на кадр съел бы 256 слотов десятком GIF'ов). `resolve(id, time:)` отдаёт ячейку кадра по `time mod total`.
   - `SnapshotSource.nextFrame`: если прошлый DisplayList рисовал анимированную картинку, кадр перестраивается, когда сменился её индекс кадра по времени показа строящегося кадра (`context.presentationTime`, решение M1 ревью Task 4). Иначе — как раньше.
   - Вне кадра (culling) картинка не тикает. Батарея: картинки нет в кадре — нет перестроек.
4. **Видео.**
   - `VideoLayer(player: AVPlayer, gravity: .fill | .fit)` — лист `.image` с флагом «видео» (бит 29) и id в `VideoRegistry`: процесс-глобальный, как `ImageRegistry`, держит `AVPlayerItemVideoOutput` к `player.currentItem`.
   - На render thread для видео в кадре: `output.itemTime(forHostTime:)` на время показа, затем `hasNewPixelBuffer` → `copyPixelBuffer` → `CVMetalTextureCacheCreateTextureFromImage` (BGRA) → текстура в свежем слоте на каждый новый кадр; прежний отставляется на `TextureTable.reuseDelay` построенных кадров (как построено: argument buffer без версий — перезапись слота на месте подменила бы текстуру кадрам в полёте).
   - Как построено: кадр перестраивается, когда у видео в кадре есть новый pixel buffer (`hasNewPixelBuffer`, один опрос на видео за кадр), а не по `player.rate`: играет — по частоте видео, на паузе — нет. Ассертов времени нет; аллокаций Blink на тёплом пути нет (внутри CoreVideo/AVFoundation — есть, BENCH `media video`).
   - Поворот дорожки (`preferredTransform`) — бит 31 `QuadInstance.slot` (`transposeUV`) и повёрнутый размер кадра; `ImageID ≤ 2^29 − 1` — биты 29–31 payload'а заняты.
   - Последний выданный кадр — в записи реестра (решение F4 финального ревью): новый store (re-attach) и видео, вернувшееся на экран, показывают его и на паузе. Не резолвилось 120 построенных кадров (вне экрана) — слот и буферы отпущены (MA1). Поворот уже известного asset'а (`AVPlayerLooper`) публикуется сразу (F2).
   - Удаление view — output снимается с item'а, запись реестра — тоже.
   - ponytail: звук, AirPlay и PiP — забота приложения (`AVPlayer`).
5. **Демо.**
   - Кольца сторис у аватаров в шапке: конический градиент дугой 0…1, повёрнутый на −90° (`.rotationEffect(.degrees(-90))`) — шов на 12 часах.
   - Кольцо загрузки у исходящего фото: `trim`, анимируется до 1; повёрнуто на −90°, чтобы начинаться сверху.
   - Сообщение-GIF: анимированная картинка, сгенерированная демо при запуске через `CGImageDestination` (12 кадров градиента со смещением).
   - Кружок-видео:
     - видео 2 с, записанное демо при первом запуске через `AVAssetWriter` (кадры CoreGraphics) в tmp;
     - `VideoLayer` внутри `.clipShape(.capsule)` 200×200, по тапу — play/pause;
     - кольцо прогресса вокруг по `currentTime` (повёрнуто на −90°, начало сверху).
   - Карточки: тень и рамка у пузырей-фото.

## Отложено (не в этом плане)

Тень по альфе содержимого (как у SwiftUI) — нужна своя группа-размытие с маской; многоцветные градиенты (> 2 стопов) и радиальный; скругление концов дуги; звук, PiP, AirPlay видео; HDR/10-bit видео; стриминг GIF без полного декода; видео в `List`-строках с переиспользованием плееров (приложение держит плееры само).

## File Structure

```
Sources/Blink/View/Shapes.swift            (create) Circle, Capsule, RoundedRectangle, fill/stroke/trim, LinearGradient, AngularGradient
Sources/Blink/View/Modifiers.swift         (modify) shadow, border, background(gradient)
Sources/Blink/Tree/Props.swift             (modify) PaintProps.trimFrom/trimTo (stride 144)
Sources/Blink/Tree/AnimationTable.swift    (modify) AnimatableProperty.trimTo
Sources/Blink/Render/Instances.swift       (modify) RectInstance trimFrom/trimTo вместо _pad
Sources/Blink/Render/Shaders.metal         (modify) дуга, угловой градиент
Sources/Blink/Tree/DisplayListBuilder.swift (modify) trim/angular в инстанс; кадр анимированной картинки; видео-квад
Sources/Blink/Text/Images.swift            (modify) декод кадров анимированной картинки
Sources/Blink/Render/ImageStore.swift      (modify) кадры, resolve по времени
Sources/Blink/Render/VideoStore.swift      (create) VideoRegistry, VideoOutput, CVMetalTextureCache
Sources/Blink/Render/SnapshotSource.swift  (modify) перестройка кадров для анимированных картинок и видео
Sources/Blink/View/Primitives.swift        (modify) AnimatedImage, VideoLayer
Tests/BlinkTests/ ShapesTests, ArcPixelTests, AnimatedImageTests, VideoTests (create)
Tests/BlinkBenchmarks/MediaBenchmark.swift (create)
Demo/Sources/ChatDemo.swift, Demo/Sources/DemoMedia.swift (create: генерация GIF и видео) ; Demo/Maestro/chat.yaml
docs/superpowers/specs/2026-09-18-blink-architecture-design.md (modify) §6, §10
```

---

### Task 1: Модификаторы тени, рамки, градиента и фигуры

- **Interfaces:**
  - `View.shadow(color: RGBA = .black.opacity 0.33, radius: Float, x: Float = 0, y: Float = 0)`;
  - `View.border(_: RGBA, width: Float = 1, cornerRadius: Float = 0)`;
  - `LinearGradient(colors: [RGBA], axis: Axis)`, где `colors.count == 2` (иначе precondition);
  - `View.background(_: LinearGradient, cornerRadius:)`;
  - `Circle`, `Capsule`, `RoundedRectangle(cornerRadius:)` — `PrimitiveView, Equatable` с `.fill(RGBA|LinearGradient)`, `.stroke(RGBA, lineWidth:)`.
- **Tests (macOS, snapshot `paint`):**
  - у обёртки `.shadow` — `shadowBlur`/`shadowOffset`/`shadowColor`;
  - у обёртки `.border` — `borderWidth`/`borderColor`;
  - у `Circle().fill(red)` в рамке 40×60 радиусы ≥ 20, а пиксельный тест — круг диаметром 40 по центру;
  - у `.stroke(…, lineWidth: 3)` — прозрачная заливка и рамка 3;
  - градиент — `fill2` и `gradientAxis`;
  - пиксели: тень под карточкой на Mac.
- **Implement:**
  - модификаторы — `_GroupModifier` с paint;
  - фигуры — `leaf(.rect)`: `Circle` — `ClipShape.capsule`-радиусы с квадратной рамкой по центру ноды; у `Circle` рамка — квадрат min(w, h) по центру (SDF круга от меньшей стороны, как в SwiftUI).
  - Стоит проверить, не проще ли дать круг шейдером: при `radii ≥ half` rect-SDF и так даёт капсулу.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: shadow, border, градиенты и фигуры Circle/Capsule/RoundedRectangle`.

### Task 2: Дуга и угловой градиент в шейдере

- **Interfaces:**
  - `RectInstance.trimFrom/trimTo`;
  - `gradientAxis 3`;
  - `PaintProps.trimFrom/trimTo` (stride 144, см. Global Constraints);
  - `AnimatableProperty.trimTo` — последний case, `count` +1;
  - `Circle().trim(from:to:)`, `.stroke(AngularGradient(colors:), lineWidth:)`.
- **Tests:**
  - пиксели на Mac: дуга 0…0.25 — закрашен только правый нижний квадрант кольца (от 3 часов), под `.rotationEffect(.degrees(-90))` — правый верхний; 0…1 — полное кольцо;
  - угловой градиент: на 3 часах `color0`, на 9 — середина;
  - анимация `trimTo` через `withAnimation` едет — запись в `AnimationTable`.
- **Implement:**
  - `rect_fragment`: при `trimTo − trimFrom < 1` — маска клина дуги (полуплоскости концов и биссектрисы) со сглаживанием 1 px на концах;
  - `gradientAxis 3`: `mix(borderColor, color1, angle)`, angle = `atan2(y, x)` → [0, 1) от 3 часов;
  - DisplayListBuilder переносит поля.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: дуга обводки (trim) и угловой градиент в шейдере`.

### Task 3: Анимированные картинки

- **Interfaces:**
  - `AnimatedImage(_ source: ImageSource, fit: Bool = true)`;
  - `ImagePayload` — бит анимации;
  - `ImageStore.resolve(_:maxPixel:time:)`;
  - `DecodedImage` — кадры и задержки;
  - `SnapshotSource.nextFrame` — перестройка при смене кадра.
- **Tests (macOS):**
  - декодер GIF, созданного в тесте `CGImageDestination`'ом (3 кадра, задержки 0.1/0.2/0.3), даёт 3 кадра и задержки;
  - `resolve(time:)` на 0.05/0.15/0.45 отдаёт кадры 0/1/2 (с циклом);
  - `nextFrame` с анимированной картинкой в кадре возвращает true при переходе времени через границу кадра и false внутри кадра;
  - тёплые кадры — 0 аллокаций (Release, бенч).
- **Implement:** по решению 3.
  - Кадры — отдельные текстуры в `TextureTable`: слот на кадр, бюджет байт общий с картинками.
  - Вытеснение — целиком картинки.
  - `SnapshotSource` хранит «ближайшее время смены кадра» из прошлого DisplayList (min по видимым анимированным). `nextFrame` перестраивает кадр, если `context.nextFrameTime ≥` этого времени.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: анимированные картинки (GIF/APNG/WebP) кадрами в Metal`.

### Task 4: Видео

- **Interfaces:**
  - `VideoLayer(player: AVPlayer, gravity: VideoGravity = .fill)`;
  - `VideoRegistry` (id ↔ output);
  - `VideoStore` на render thread (`CVMetalTextureCache`, слот на видео);
  - `SnapshotSource` — перестройка, пока играет видео в кадре.
- **Tests (iOS и macOS, AVFoundation есть на обоих):**
  - видео 0.5 с, записанное в тесте `AVAssetWriter`'ом (кадры сплошных цветов: красный, потом синий), `player.play()`. Через некоторое время DisplayList содержит квад видео со слотом, и текстура заполнена. На Mac пиксельный цвет в центре — красный, потом синий: ждать через `eventually`;
  - удаление view снимает output и запись.
- **Implement:** по решению 4.
  - `@unchecked Sendable`-обёртка `VideoOutput` с doc о владении: создаёт UIActor, читает только render thread.
  - `CVMetalTextureCacheFlush` раз в N кадров.
- **Run:** `TEST`, `TEST-IOS`, `BENCH` (тёплый кадр видео — 0 аллокаций в Release, если измеримо). Commit `feat: видео кадрами в Metal (AVPlayerItemVideoOutput + CVMetalTextureCache)`.

### Task 5: Демо, бенчмарк, спек

- **Демо:** всё из решения 5. `DemoMedia.swift` генерирует GIF и видео в tmp при первом запуске.
- **Бенчмарк** `media`: 20 анимированных картинок и 1 видео в кадре — DisplayList тёплого кадра: время и аллокации.
- **Maestro** `chat.yaml`: тап по кружку-видео — play/pause, проверка по `accessibilityLabel` «Видео, пауза/играет».
- **Спек:**
  - §6 — дуга и угловой градиент, фигуры;
  - §10 — анимированные картинки и видео, перестройка кадров без UIActor.
- **Run:** `DEMO`, `MAESTRO chat/list/form`, `BENCH`. Commit `feat: демо-чат — кольца сторис, прогресс загрузки, GIF, кружок-видео; спек §6, §10`.
