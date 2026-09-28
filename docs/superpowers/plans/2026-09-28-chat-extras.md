# Chat Extras Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 20 закрывает остаток §3.5–3.8 из `docs/superpowers/analysis/2026-09-27-chat-readiness-final.md`:
- keyframe-анимации (полёт реакции по параболе, пульсация);
- свой шейдер по текстуре поддерева (`.layerEffect`) и встроенное растворение «Танос»;
- Liquid Glass (`.glassEffect`) в Metal;
- клавиатура iPad: отстыкованная и плавающая, сцена не во весь экран.

**Architecture:**
- **Keyframes.** Новый вид `Animation` — таймлайн: дорожки по компонентам SIMD4 свойства, каждая со своими ключами
  (linear/cubic/spring/move). Модификатор `.keyframeAnimator(trigger:)` — обёртка `.zstack`: при смене trigger ставит
  записи `AnimationTable` на свои `opacity`/`offset`/`transform`. Кадры идут tick'ом, без пересборки view.
- **Layer effect.** Новая нода `.effect` (один ребёнок, как обёртка) с side-массивом: функция, параметры (анимируются,
  новое `AnimatableProperty.effect`), запас выборки. Snapshot кладёт группу (слой плана 12) с рамкой, раздутой на запас;
  композит слоя — pipeline с фрагментной функцией эффекта вместо `layer_fragment`.
- **Glass.** Подложка (как `Material`, план 12) с малым размытием; композит — свой фрагмент: преломление у края по
  SDF формы, блик по кромке, тон. Содержимое рисуется поверх обычным образом.
- **Клавиатура.** Кадр из уведомлений — через координатное пространство экрана; отстыкованную ведёт
  `keyboardLayoutGuide` (`followsUndockedKeyboard`), плавающая отступа не даёт.

**Tech Stack:** Swift 6 (strict concurrency), Metal (`Shaders.metal`, функции эффектов из библиотеки приложения),
UIKit (`UIKeyboardLayoutGuide`), Swift Testing, XCTest-бенчмарки, xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md`:
- §6 примитивы, слои и подложки (план 12), §6.1 (план 19);
- §9 анимации (`Animation`, `AnimationTable`, повтор и задержка плана 14);
- §7 ввод: клавиатура (план 10, решение 6).

Подпроекты 1–19 в `main`. Используются:
- `Animation` (`Kind`, `local`, `value`, `velocity`, `duration`, повтор), `AnimationTable`, `AnimatableProperty` (20 случаев,
  ключ — 5 бит), `RenderTree.setOffset/setTransform/setPaint` с анимацией;
- `_TransformModifier`, `_OffsetModifier`, `Angle`, `.rotationEffect`, `.scaleEffect`;
- слои: `.pushGroup/.popGroup`, `FrameSnapshot.EffectInfo`, `DisplayList` layers, `Renderer` (`layerBlend`, `capture`,
  `Sampling`), `_MaterialModifier`, `Material`, `ClipShape`, Reduce Transparency;
- `BlinkHostView.keyboardWillChange`, `overlap(ofKeyboard:in:)`, `Scene.setKeyboardInset(_:duration:)`.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac. `UIGlassEffect` не используется
  (glass — свой Metal, работает и на iOS 18).
- Swift 6, strict concurrency. Новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `DisplayListBuilder.build`, `BatchBuilder.build`, `HitTester` — функции входа.
- Аллокации: прежние asserts не меняются; тихий commit и прокрутка `list 100k` — 0 / 125; тик keyframe-анимации — без
  аллокаций (таймлайн аллоцируется только на старте).
- Размеры: `RectInstance` 112, `PaintProps` stride 144, `Node` 28, `Uniforms` 32, `GradientStop` 32, `Sampling` 64 — тестами.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс. Asserts времени — только на устройстве.
- Команды `TEST`, `TEST-IOS`, `DEMO`, `MAESTRO` — как в плане 14 (`docs/superpowers/plans/2026-09-26-environment-geometry.md`,
  Global Constraints). `BENCH` — только с `-enableCodeCoverage NO`:
  `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -enableCodeCoverage NO -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|passed|failed|error"`.
  Счёт тестов — из `.xcresult` (`xcrun xcresulttool get test-results summary --path …`), дословно. Maestro и
  `TEST-IOS` одновременно не гонять. Пиксельные тесты — только на Mac.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с
  падающим тестом не коммитить.
- Стиль: doc-комментарии по-русски; `ponytail:` для осознанных потолков; индексные `while` на горячих путях;
  `rm`/`cp` — только `/bin/rm`, `/bin/cp`; SourceKit устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Keyframe-анимации.**
   - API как у SwiftUI, но свойства — не key path значения, а свойства обёртки:
     `.keyframeAnimator(trigger: some Equatable, repeating: Bool = false) { KeyframeTrack(.offsetY) { … } … }`.
     `KeyframeProperty`: `opacity, offsetX, offsetY, scale, scaleX, scaleY, rotation` (градусы, по часовой, как
     `rotationEffect(.degrees)`).
   - Ключи: `LinearKeyframe(_ v: Float, duration:)`, `CubicKeyframe(_ v: Float, duration:)` (сплайн Катмулла — Рома через
     соседей, скорость непрерывна), `SpringKeyframe(_ v: Float, duration:, spring: Animation = .spring())` (пружина от
     значения и скорости начала отрезка к v, обрезанная по duration), `MoveKeyframe(_ v: Float)` (скачок, 0 с).
   - Обёртка `_KeyframeModifier` — `.zstack`, как у `.offset`: без анимации — тождество. Смена trigger (и появление при
     `repeating`) ставит по записи `AnimationTable` на свойство обёртки: `opacity` → paint, `offsetX/Y` → `.offset`
     (компоненты 0/1), `scale*/rotation` → `.transform` (компоненты 0/1/2; поворот в радианах внутри). Дорожки одного
     свойства — одна запись: `Animation.Kind.keyframes(KeyframeTimeline)` держит до 4 дорожек по компонентам, у каждой
     свои ключи и времена; длительность — наибольшая.
   - Первый отрезок — от текущего presentation (со скоростью 0 для cubic). Модель обёртки — конечные значения дорожек
     (компоненты без дорожки — прежняя модель): по концу обёртка остаётся в них (как у SwiftUI, значение — последнее).
   - `repeating: true` — `repeatForever(autoreverses: false)` по длительности таймлайна.
   - Reduce Motion: дорожки смещения, масштаба и поворота — сразу в конечные значения; opacity играет.
   - `Animation` остаётся Equatable/Sendable; таймлайн — значение с массивами (аллокация только на старте).
2. **Эффект слоя (свой шейдер).**
   - `.layerEffect(_ e: LayerEffect)`; `LayerEffect(function: String, parameters: SIMD4<Float> = .zero,
     maxSampleOffset: SIMD2<Float> = .zero)` — функция из библиотеки Metal приложения (`device.makeDefaultLibrary()`);
     встроенный `LayerEffect.dissolve(progress: Float, seed: Float = 0)` — «Танос»: шум по ячейкам 2–3 pt, частицы
     улетают вверх-вправо с разбросом и гаснут; запас выборки встроенный (≈ 80 pt).
   - Нода `.effect` (новый `NodeKind`, один ребёнок, раскладка как у `.zstack` с одним ребёнком), payload — side-массив
     `RenderTree.effects` (функция как id в таблице имён, параметры, запас). Параметры анимируются:
     `AnimatableProperty.effect` (21-й случай; ключ таблицы — 5 бит, хватает): `withAnimation { progress = 1 }`.
   - Snapshot: группа (слой плана 12) с рамкой ноды, раздутой на `maxSampleOffset`; `EffectInfo` получает id функции
     и параметры. Culling — по раздутой рамке.
   - Renderer: pipeline на имя функции, кэш; вершинная — `quad_vertex`. Сигнатура фрагментной функции эффекта
     (задокументировать в doc-комментарии `LayerEffect` дословно):
     `fragment float4 f(BlinkLayerVarying in [[stage_in]], texture2d<float> layer [[texture(0)]], constant BlinkLayerEffect& e [[buffer(6)]])`,
     где `BlinkLayerVarying` — тот же layout, что `QuadVarying`, а `BlinkLayerEffect { float4 parameters; float2 size;
     float2 inset; float time; }` (size — рамка слоя в points, inset — запас; uv [0, 1] — по раздутой рамке; результат —
     premultiplied). Функции нет в библиотеке — обычный композит и `assertionFailure` в Debug.
   - Встроенный `dissolve` живёт в `Shaders.metal` Blink; функции приложения — в его библиотеке.
   - ponytail: эффект — только на композите слоя: эффект внутри эффекта — два прохода; повёрнутая группа — по bbox.
3. **Liquid Glass.**
   - `.glassEffect(_ glass: Glass = .regular, in shape: ClipShape = .capsule)` — как у SwiftUI iOS 26. `Glass`:
     `.regular`, `.clear`, `.tint(_ c: RGBA)` (цепочкой: `.regular.tint(c)`).
   - Подложка как у `Material` (план 12): захват под рамкой, малое размытие (regular σ 3 pt, clear σ 1), насыщенность
     1.3. Композит — свой фрагмент (`glass_fragment`): преломление — выборка подложки со сдвигом вдоль нормали SDF формы
     внутрь, сильнее у края (линза), блик — тонкая светлая кромка, ярче сверху-слева, тон — `tint` поверх. Параметры —
     в `EffectInfo` и свободных полях `Sampling`.
   - Reduce Transparency — сплошная заливка тоном, как у `Material`. Тёмная тема — свой тон кромки.
   - ponytail: без «жидкого» слияния соседних стёкол (`GlassEffectContainer`) и без реакции на касание (`interactive`).
4. **Клавиатура iPad.**
   - Кадр клавиатуры из уведомления — `convert(end, from: window?.screen.coordinateSpace)` (сцена не во весь экран —
     Slide Over, Split View, Stage Manager): ponytail плана 10 снимается.
   - Отстыкованная: host держит невидимый view, прибитый к `keyboardLayoutGuide.topAnchor` с
     `followsUndockedKeyboard = true` и `usesBottomSafeArea = false`; его рамка в `layoutSubviews` → перекрытие
     `max(0, bounds.maxY − guide.minY)`. Ведёт guide, если ширина его рамки ≥ 90 % ширины host'а; уже — плавающая
     клавиатура, перекрытие 0 (ponytail: эвристика ширины). Пристыкованная — по-прежнему уведомления (кривая и
     длительность); смена от guide без уведомления — длительность 0 (идёт за пальцем).
   - Чистая функция `BlinkHostView.keyboardInset(guide: CGRect, bounds: CGRect) -> CGFloat` — тестами.
5. **Демо.**
   - Реакция: двойной тап — ❤️ летит по параболе к углу пузыря (`offsetX` linear, `offsetY` cubic вверх-вниз, `scale`
     spring-пульс), затем встаёт в угол.
   - «Удалить»: растворение `LayerEffect.dissolve` (`withAnimation(.linear(duration: 0.8))`), затем удаление строки
     (переход плана 19).
   - Glass: кнопка «Вниз» и круглые кнопки композера — `.glassEffect()`.
   - iPad: композер следует за отстыкованной клавиатурой — проверка на устройстве.

## Отложено (не в этом плане)

- `GlassEffectContainer` (слияние стёкол), `interactive` стекло.
- Keyframe-дорожки для цвета и layout-свойств.
- Эффект-переход (`AnyTransition` со своим шейдером).
- Точная кривая отстыкованной клавиатуры.

## File Structure

```
Sources/Blink/Tree/Animation.swift          (modify) Kind.keyframes, KeyframeTimeline, AnimatableProperty.effect
Sources/Blink/View/Keyframes.swift           (create) KeyframeTrack, ключи, builder, .keyframeAnimator, _KeyframeModifier
Sources/Blink/Tree/RenderTree.swift, Layout.swift, AnimationTable.swift (modify) NodeKind.effect, effects side-массив, запись .effect
Sources/Blink/View/Effects.swift             (create) LayerEffect, .layerEffect, Glass, .glassEffect
Sources/Blink/Tree/FrameSnapshot.swift, DisplayListBuilder.swift, Render/DisplayList.swift, Render/BatchBuilder.swift (modify) слой эффекта, стекло
Sources/Blink/Render/Renderer.swift, Shaders.metal (modify) pipeline эффектов, dissolve, glass_fragment
Sources/Blink/Render/HostView.swift          (modify) клавиатура: экран, keyboardLayoutGuide
Tests/BlinkTests/ KeyframeTests, LayerEffectTests, GlassPixelTests, (iOS) HostKeyboardTests (create/modify)
Tests/BlinkBenchmarks/AnimationBenchmark.swift, EffectsBenchmark.swift (modify)
Demo/Sources/ChatDemo.swift ; Demo/Maestro/chat.yaml
docs/superpowers/specs/2026-09-18-blink-architecture-design.md (modify) §6.2, §7.2, §9.2
```

---

### Task 1: Keyframe-анимации

- **Interfaces:** `KeyframeProperty`, `LinearKeyframe`, `CubicKeyframe`, `SpringKeyframe`, `MoveKeyframe`,
  `KeyframeTrack(_:content:)`, result builders, `View.keyframeAnimator(trigger:repeating:tracks:)`,
  `Animation.Kind.keyframes(KeyframeTimeline)`.
- **Tests** (`KeyframeTests`, Scene с часами):
  - linear 0 → 100 → 0 за 0.5 + 0.5: в 0.25 — 50, в 0.5 — 100, в 1.0 — 0;
  - cubic: значения в ключах точные, между — гладко (разности производных на стыке малы);
  - spring-ключ: к концу отрезка у цели в пределах допуска;
  - move: скачок;
  - две дорожки одного свойства (offsetX linear 1 с, offsetY 2 ключа по 0.3 с) — независимые времена;
  - смена trigger перезапускает, та же — нет; `repeating` — по кругу (в t и t + длительность — одно значение);
  - Reduce Motion — смещение сразу в конечное значение, opacity играет;
  - тик — 0 аллокаций (XCTest-бенч `keyframes 100 nodes`: тик на 100 нод — время и allocs).
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: keyframe-анимации — .keyframeAnimator, дорожки linear/cubic/spring/move`.

### Task 2: Эффект слоя и растворение

- **Interfaces:** `LayerEffect`, `.layerEffect(_:)`, `LayerEffect.dissolve(progress:seed:)`, `NodeKind.effect`,
  `RenderTree.effects`, `AnimatableProperty.effect`, `EffectInfo` (функция, параметры), Metal `BlinkLayerEffect`.
- **Tests:**
  - snapshot: группа с раздутой рамкой, параметры в `EffectInfo`; анимация `progress` 0 → 1 под `withAnimation`;
  - пиксели (Mac): `dissolve(progress: 0)` — как без эффекта; `1` — прозрачно в рамке; `0.5` — часть пикселей за
    рамкой (частицы вылетели), часть рамки пустая;
  - функция приложения (тестовая функция в тестовой библиотеке Metal или встроенная тестовая в `Shaders.metal`) —
    композит идёт через неё (например, инверсия цвета);
  - неизвестная функция — обычный композит (Release-путь);
  - без эффекта — ops и allocs прежние (BENCH).
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: .layerEffect — свой шейдер по текстуре поддерева, растворение «Танос»`.

### Task 3: Liquid Glass

- **Interfaces:** `Glass` (`.regular`, `.clear`, `.tint`), `.glassEffect(_:in:)`, `glass_fragment`, поля в
  `EffectInfo`/`Sampling`.
- **Tests:**
  - snapshot: подложка с формой и параметрами стекла;
  - пиксели (Mac): полосы под стеклом — у края сдвинуты внутрь (преломление) сильнее, чем в центре; кромка светлее
    центра; `.tint(red)` — краснее; Reduce Transparency — сплошной тон;
  - `Sampling` 64 байта.
- **Run:** `TEST`, `TEST-IOS`, `BENCH`. Commit `feat: .glassEffect — стекло с преломлением и бликом в Metal`.

### Task 4: Клавиатура iPad

- **Interfaces:** `BlinkHostView.keyboardInset(guide:bounds:)`, трекер `keyboardLayoutGuide`, перевод кадра из
  координат экрана.
- **Tests** (iOS, `HostKeyboardTests`):
  - чистая функция: пристыкованная (guide снизу во всю ширину) — высота; отстыкованная (поднята, во всю ширину) —
    перекрытие до её верха; плавающая (узкая) — 0; скрыта — 0;
  - host не во весь экран (рамка окна сдвинута) — перекрытие из уведомления по пересчитанному кадру верное;
  - смена рамки трекера без уведомления → `scene.keyboardInset` с длительностью 0.
- **Run:** `TEST`, `TEST-IOS`. Commit `feat: клавиатура iPad — отстыкованная по keyboardLayoutGuide, плавающая, сцена не во весь экран`.

### Task 5: Демо, бенчмарк, спек

- **Демо:** всё из решения 5.
- **Maestro** `chat.yaml`: двойной тап по пузырю — ❤️ на месте после полёта; «Удалить» — сообщение пропало после
  растворения.
- **Спек:** §9.2 — keyframes; §6.2 — эффект слоя и стекло; §7.2 — клавиатура iPad.
- Анализ: §3.5–3.8 — закрыты планом 20 (API и как пользоваться).
- **Run:** `DEMO`, `MAESTRO chat/chat-a11y/chat-profile`, `BENCH`. Commit
  `feat: демо-чат — полёт реакции, растворение удалённого, стекло; спек §6.2, §7.2, §9.2`.
