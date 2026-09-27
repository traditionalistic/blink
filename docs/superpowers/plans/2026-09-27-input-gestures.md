# Input, Gestures and Layout Parity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 16 закрывает блокер 4 и пункты 8 и 12 из `docs/superpowers/analysis/2026-09-26-chat-readiness.md` и два пробела раскладки, отложенных планом 14:
- самоизмеряемые острова (поле ввода композера растёт по мере набора);
- жесты: двойной тап, long press → drag одним жестом, drag с блокировкой направления внутри скролла, pinch;
- пейджинг, индикаторы и выключение прокрутки у ScrollView;
- `.frame(minWidth:maxWidth:…, alignment:)` с семантикой SwiftUI (`.frame(maxWidth: .infinity)` растягивает);
- сквозной `flexGrow` через обёртки-модификаторы.

Демо-чат получает:
- свайп для ответа;
- ❤️ по двойному тапу;
- кнопку записи голоса «держи и веди влево — отмена»;
- растущее поле;
- просмотр фото с пейджингом и pinch-зумом.

**Architecture:**
- **Раскладка.** Frame-нода несёт флаги «задан min/max по оси». По заданной оси размер — `clamp(предложение, min ?? ребёнок, max ?? ребёнок)`. Ребёнок получает предложение, зажатое в [min, max], свободно и выравнивается `alignment` (по умолчанию центр, как у SwiftUI). Без флагов по оси — прежний проход constraints насквозь (`.flexGrow`). Стек читает `flexGrow` через цепочку однодетных обёрток (zstack-модификаторы, padding), а такая обёртка отдаёт flex-ребёнку constraints без ослабления.
- **Острова.** Остров может измерять себя на main (`sizeThatFits` у `UIViewRepresentable`). Host меряет его после `updateUIView` и по `BlinkIsland.invalidateSize(_:)` и шлёт размер сцене. Лист `.island` с размером раскладывается по нему, без размера — заполняет, как раньше.
- **Жесты.** Новые распознаватели host'а (двойной тап, pinch), продолжение long press в drag и `onDrag(axis:)`. Цель берётся hit-test'ом по маске в точке начала. Прокрутка UIScrollView ждёт провала drag-жеста host'а, когда под пальцем есть цель drag, то есть палец внутри строки со свайпом.
- **Прокрутка.** Флаги `ScrollPayload` для пейджинга, индикаторов и выключения идут в зеркало UIScrollView.

**Tech Stack:** Swift 6 (strict concurrency), UIKit (UITapGestureRecognizer, UILongPressGestureRecognizer, UIPinchGestureRecognizer, UIPanGestureRecognizer, UIScrollView, UITextView), Metal (без изменений), Swift Testing, XCTest-бенчмарки, xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md`:
- §5 layout — constraints вниз, размеры вверх, кэш;
- §7 ввод — hit-test по snapshot'у, распознаватели host'а, скрытые UIScrollView;
- §11 острова.

Подпроекты 1–15 уже в `main`. Используемые из них части:
- раскладка: `RenderTree.layoutFrame/layoutStack/layoutZStack/layoutPadding`, `LayoutProps`;
- модификаторы: `_FrameModifier` (`frame`, `flexGrow`);
- жесты: `_GestureModifier`, `GestureBox`, `GestureMask`, `GestureEvent`;
- hit-test: `HitTester` (правило плана 14);
- host: `BlinkHostView` (tap / longPress / pan с `gestureRecognizerShouldBegin`, `ownsTouch`, `syncScrollViews`, `syncIslands`);
- острова: `IslandRegistry`, `_Island`, `UIViewRepresentable`;
- прокрутка: `ScrollPayload`, `ScrollInfo.sameGeometry`;
- демо: демо-чат (`ChatDemo.swift`).

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency; новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `layout`, `SnapshotBuilder.build`, `HitTester` — функции входа.
- Аллокации: прежние asserts не меняются (тихий commit 0 malloc, `text 2k`/`text rich 2k` warm 0, `anim 2k *`, `list 100k a11y`, `clip 2k`, `effects 2k`, `chat 1k`). Раскладка — без аллокаций, индексные циклы.
- Смена семантики frame (решение 1) может сдвинуть существующие раскладки. Каждый изменённый тест исполнитель перечисляет в отчёте с причиной (SwiftUI-паритет). Демо и Maestro-flows должны пройти.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс; asserts времени — только на устройстве (исключение `chat 1k` prepend на Mac — как было).
- Команды — как в плане 14 (`TEST`, `TEST-IOS`, `DEMO`, `MAESTRO`): `docs/superpowers/plans/2026-09-26-environment-geometry.md`, Global Constraints. `BENCH` — без покрытия кода (с ним Release инструментирован, и оптимизатор оставляет копии `RenderTree` в layout: времена раскладки на Mac завышены в 2.4–4 раза; решение ревью задачи 2): `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -enableCodeCoverage NO -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|passed|failed|error"`. Реальные касания XCTest не синтезирует. Распознаватели проверяются вызовом delegate-методов и обработчиков, как в `HostViewTests`. Сценарии — Maestro (`swipe`, `longPressOn`, `doubleTapOn`, pinch Maestro не умеет — только unit).
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с падающим тестом не коммитить.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях; `@State` в тестах — `private`; `rm`/`cp` — `/bin/rm`, `/bin/cp`; SourceKit устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Frame как у SwiftUI.**
   - `LayoutProps.frameFlags: UInt8`, биты: minX, maxX, minY, maxY.
   - Флаги ставят:
     - `.frame(width:height:alignment: = .center)` — min и max по заданной оси;
     - `.frame(minWidth:maxWidth:minHeight:maxHeight:alignment: = .center)` — только переданные: nil — не задан. Параметры становятся `Float?`, прежние вызовы с числами компилируются.
   - `.flexGrow` флагов не ставит.
   - По оси с флагами:
     - предложение p = `c.max`, если конечно, иначе «нет» (unbounded);
     - ребёнку — `[0, clamp(p ?? ∞, min, max)]`, минимум ребёнка 0: SwiftUI предлагает, а не навязывает;
     - размер frame = `clamp(p ?? child, minSpecified ? min : child, maxSpecified ? max : child)`, при min > max побеждает min, затем `c.constrain`;
     - ребёнок ставится по `alignment` внутри размера frame.
   - По оси без флагов — прежнее поведение: constraints насквозь, ребёнок в 0.
   - RTL: horizontal alignment зеркалится общим `mirrorChildren`.
2. **Сквозной flexGrow.**
   - Эффективный flexGrow ребёнка стека — его собственный, иначе эффективный flexGrow единственного живого ребёнка у обёртки: `.zstack` с одним живым ребёнком, `.padding`, `.frame` без флагов.
   - Такая обёртка с flex-ребёнком передаёт ему свои constraints без ослабления: у zstack — `c` вместо `loose`, у padding — как сейчас.
   - `.flexGrow(1).opacity(x)` ≡ `.opacity(x).flexGrow(1)` — и для `Text`, и для острова.
3. **Самоизмеряемые острова.**
   - `UIViewRepresentable` получает `@MainActor func sizeThatFits(_ proposal: SIMD2<Float>, uiView: UIViewType) -> SIMD2<Float>?` (по умолчанию nil — заполняет). `_Island` — `_sizeThatFits`.
   - Host зовёт его:
     - после `_updateView`;
     - когда у острова сменилась предложенная ширина;
     - по `BlinkIsland.invalidateSize(_ view: UIView)` — статический вызов, который ищет host вверх по superview.
   - Предложение — `(предложенная ширина, ∞)`: `c.max.x` листа из layout (`IslandItem.proposal`), ∞ — ширина host'а (поправка ревью задачи 2: ширина рамки запирала остров по ширине текста в первом ответе). Результат уходит `scene.setIslandSize(id, size)` (UIActor).
   - `RenderTree`: размер острова по id. Лист `.island` с размером — `c.constrain(size)`, без размера — `c.biggest`.
   - Смена размера — relayout следующего commit'а (кадр задержки, ponytail).
   - Удаление острова снимает размер.
4. **Жесты.**
   - **Двойной тап.** `GestureMask.doubleTap` (16), `.onTapGesture(count: 2) { }`. Host: `UITapGestureRecognizer(numberOfTapsRequired = 2)`, цель — hit-test маской `.doubleTap`. Одиночный тап ждёт провала двойного, только если под пальцем есть цель двойного тапа: delegate `gestureRecognizer(_:shouldRequireFailureOf:)`. Без цели двойной тап не принимает касание (`shouldReceive`), и одиночный не задерживается.
   - **Long press → drag.** `.onLongPressGesture(minimumDuration: 0.5, perform:, onChanged: (DragValue) -> Void, onEnded: (DragValue) -> Void)` — продолжение того же long press. Новые `GestureEvent.Kind`: `.longPressChanged`, `.longPressEnded`. Цель берётся при `.began` и держится до конца. `translation` отсчитывается от точки `.began`.
   - **Drag с осью.** `.onDrag(axis: Axis? = nil, changed:, ended:)`. Цель с осью начинает жест, только если сдвиг в начале больше по её оси (`gestureRecognizerShouldBegin`). UIScrollView зеркала ждёт провала pan'а host'а, когда в точке касания есть цель drag: delegate `gestureRecognizer(_:shouldBeRequiredToFailBy:)` для пары (pan host'а, pan UIScrollView). Свайп строки в вертикальном List работает, вертикальная прокрутка с той же строки — тоже: горизонтальная цель проваливается. Цель без оси внутри скролла забирает жест целиком (ponytail).
   - **Pinch.** `GestureMask.pinch` (32), `.onPinch(changed: (PinchValue) -> Void, ended:)`, `PinchValue { scale: Float, center: SIMD2<Float> }`. Host: `UIPinchGestureRecognizer`, цель — hit-test в центре касаний при начале. Одновременно с pan'ом host'а той же цели (`shouldRecognizeSimultaneouslyWith`) — зум с перемещением.
   - Маски и события — через существующий `GestureBox` (новые обработчики); accessibility не меняется.
5. **Прокрутка.**
   - `ScrollView`/`List` модификаторы:
     - `.scrollTargetBehavior(.paging)`;
     - `.scrollIndicators(.hidden | .visible)`;
     - `.scrollDisabled(_:)`.
   - `ScrollPayload` и `ScrollInfo` получают `paging`, `indicators`, `disabled` (в `sameGeometry`).
   - Зеркало ставит `isPagingEnabled`, `showsVertical/HorizontalScrollIndicator`, `isScrollEnabled`.
6. **Демо.**
   - Композер — `UITextView`-остров с `sizeThatFits` (до 5 строк, дальше прокрутка внутри).
   - Свайп пузыря влево (`onDrag(axis: .horizontal)`) — ответ: сдвиг с пружинным возвратом; порог 60 pt — полоса «Ответ на: …» над композером.
   - Двойной тап — ❤️ на пузыре.
   - Кнопка микрофона (когда поле пустое):
     - long press — запись (таймер);
     - drag влево > 100 pt — отмена;
     - отпустил — «голосовое» сообщение (пузырь-заглушка с длительностью).
   - Сообщение-фото (сгенерированная градиентная картинка): тап — полноэкранный просмотр, горизонтальный пейджинг по фото, pinch — зум (`scaleEffect`), тап по фону — закрыть.

## Отложено (не в этом плане)

- Sticky-заголовки секций List: плавающую дату делает приложение наложением по `visibleRows`.
- Множественное касание сложнее pinch'а (rotation).
- Контекстные меню UIKit (`UIContextMenuInteraction`) — меню делает приложение, как в плане 14.
- Drag-and-drop между view.
- Жесты внутри островов — их UIKit сам.
- Измерение острова по высоте с шириной из стека в одном кадре: кадр задержки.
- Pinch в Maestro.
- Выступ фиксированной рамки (M4 ревью задачи 1): рамка больше предложения родителя зажимается `c.constrain`, выступ
  ребёнка центрирует внутренняя рамка — `alignment` внешней его не ставит (`Rectangle.frame(width: 100).frame(width: 50,
  alignment: .leading)`: rect на x −25, у SwiftUI 0). Апгрейд — отдавать размер больше constraints и ставить выступ
  по alignment родителя.

## File Structure

```
Sources/Blink/Tree/Props.swift            (modify) LayoutProps.frameFlags, GestureMask.doubleTap/.pinch
Sources/Blink/Tree/Layout.swift           (modify) layoutFrame (SwiftUI), effectiveFlex, zstack/padding forwarding, .island по размеру
Sources/Blink/Tree/RenderTree.swift       (modify) размеры островов (islandSizes), снятие при free
Sources/Blink/Tree/Scene.swift            (modify) setIslandSize
Sources/Blink/Tree/Scroll.swift           (modify) ScrollPayload.paging/indicators/disabled
Sources/Blink/Tree/FrameSnapshot.swift    (modify) ScrollInfo поля
Sources/Blink/View/Modifiers.swift        (modify) frame(…alignment:) с Float?
Sources/Blink/View/Gestures.swift         (modify) count: 2, longPress onChanged/onEnded, onDrag(axis:), onPinch, GestureEvent kinds, PinchValue
Sources/Blink/View/UIViewRepresentable.swift (modify) sizeThatFits, BlinkIsland.invalidateSize
Sources/Blink/View/Island.swift           (modify) _sizeThatFits
Sources/Blink/View/ScrollView.swift, List.swift (modify) scrollTargetBehavior, scrollIndicators, scrollDisabled
Sources/Blink/Render/HostView.swift       (modify) распознаватели, delegate-правила, измерение островов, флаги зеркала
Tests/BlinkTests/ FrameParityTests, FlexLookThroughTests, IslandSizingTests (iOS), GestureKindsTests, ScrollOptionsTests (create); LayoutTests и др. (modify по решению 1)
Demo/Sources/ChatDemo.swift (modify); Demo/Maestro/chat.yaml (modify)
docs/superpowers/specs/2026-09-18-blink-architecture-design.md (modify) §5, §7, §11
```

---

### Task 1: Frame как у SwiftUI и сквозной flexGrow

**Files:**
- Modify: `Sources/Blink/Tree/Props.swift`, `Sources/Blink/Tree/Layout.swift`, `Sources/Blink/View/Modifiers.swift`
- Test: `Tests/BlinkTests/FrameParityTests.swift`, `Tests/BlinkTests/FlexLookThroughTests.swift` (create); существующие тесты раскладки — по решению 1, со списком изменений в отчёте

**Interfaces:**
- Consumes: `layoutFrame`, `layoutStack`, `layoutZStack`, `live(_:)`, `mirrorChildren`.
- Produces:
  - `LayoutProps.frameFlags: UInt8` и `LayoutProps.FrameFlag` (`minX`, `maxX`, `minY`, `maxY`);
  - `View.frame(width: Float? = nil, height: Float? = nil, alignment: Alignment = .center)`;
  - `View.frame(minWidth: Float? = nil, maxWidth: Float? = nil, minHeight: Float? = nil, maxHeight: Float? = nil, alignment: Alignment = .center)`;
  - `RenderTree.effectiveFlexGrow(_:) -> Float`.

- [ ] **Step 1: Write the failing tests**

```swift
import Testing
@testable import Blink

@UIActor private func frames(_ v: some View, _ size: SIMD2<Float> = SIMD2(300, 200)) -> [Rect] {
  let s = Scene(viewport: size); s.setContent(v); s.commit()
  return s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame)
}
private let white = RGBA.white, black = RGBA(r: 0, g: 0, b: 0, a: 1)

@Test @UIActor func maxWidthInfinityTakesTheProposal() {
  // Фон рамки — заливка обёртки поверх frame: frame на всю ширину стека, фон — по нему.
  let r = frames(VStack(spacing: 0) {
    Rectangle(fill: .clear).frame(width: 40, height: 20).frame(maxWidth: .infinity).background(white)
    Spacer()
  })
  #expect(r.first == Rect(x: 0, y: 0, width: 300, height: 20))
}

@Test @UIActor func fixedFrameCentersASmallerChild() {
  let r = frames(ZStack(alignment: .topLeading) {
    Rectangle(fill: black).frame(width: 20, height: 20).frame(width: 100, height: 60)
  })
  #expect(r == [Rect(x: 40, y: 20, width: 20, height: 20)])
}

@Test @UIActor func frameAlignmentPlacesTheChild() {
  let r = frames(ZStack(alignment: .topLeading) {
    Rectangle(fill: black).frame(width: 20, height: 20).frame(width: 100, height: 60, alignment: .bottomTrailing)
  })
  #expect(r == [Rect(x: 80, y: 40, width: 20, height: 20)])
}

@Test @UIActor func finiteMaxWidthHugsInAStackMainAxisAndCapsInItsCrossAxis() {
  // По main-оси HStack предложение неограничено — frame обнимает ребёнка; по cross-оси VStack — min(предложение, max).
  let h = frames(HStack(spacing: 0) { Rectangle(fill: black).frame(width: 50, height: 10).frame(maxWidth: 280).background(white); Spacer() })
  #expect(h.first?.size.x == 50)
  let v = frames(VStack(spacing: 0) { Rectangle(fill: black).frame(width: 50, height: 10).frame(maxWidth: 280).background(white); Spacer() })
  #expect(v.first?.size.x == 280)
}

@Test @UIActor func minWidthWinsOverASmallerChild() {
  let r = frames(HStack(spacing: 0) { Rectangle(fill: black).frame(width: 30, height: 10).frame(minWidth: 100).background(white); Spacer() })
  #expect(r.first?.size.x == 100)
}

@Test @UIActor func flexGrowWithoutFlagsStillPassesTheShareThrough() {
  let r = frames(HStack(spacing: 0) { Rectangle(fill: black).flexGrow(1); Rectangle(fill: white).frame(width: 100) })
  #expect(r.first?.size.x == 200)
}
```

`FlexLookThroughTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private func widths(_ v: some View) -> [Float] {
  let s = Scene(viewport: SIMD2(300, 100)); s.setContent(v); s.commit()
  return s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame.size.x)
}

@Test @UIActor func flexGrowReachesThroughPaintOnlyModifiers() {
  let a = widths(HStack(spacing: 0) { Rectangle(fill: .white).flexGrow(1).opacity(0.5); Rectangle(fill: .white).frame(width: 100) })
  let b = widths(HStack(spacing: 0) { Rectangle(fill: .white).opacity(0.5).flexGrow(1); Rectangle(fill: .white).frame(width: 100) })
  #expect(a == b && a.first == 200)
}

@Test @UIActor func aFlexTextThroughABackgroundGetsTheWholeShare() {
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(HStack(spacing: 0) { Text("x").flexGrow(1).background(.white); Rectangle(fill: .white).frame(width: 100) })
  s.commit()
  #expect(s.source.snapshot.ops.first { $0.kind == .rect }?.frame.size.x == 200)   // фон обёртки — на всю долю
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`. Ожидается FAIL: сейчас `.frame(maxWidth: .infinity)` не растягивает, fixed frame ставит ребёнка в 0 и растягивает его, `.opacity` после `.flexGrow` прячет flex.

- [ ] **Step 3: Implement**

`Props.swift`:
- в `LayoutProps` — `public var frameFlags: UInt8` и параметр init `frameFlags: UInt8 = 0`;
- `public enum FrameFlag { public static let minX: UInt8 = 1, maxX: UInt8 = 2, minY: UInt8 = 4, maxY: UInt8 = 8 }`.

`Modifiers.swift`: оба `frame` строят `LayoutProps(minSize:maxSize:alignment:frameFlags:)`. `alignment` — `Alignment.simd`. Незаданные оси: min 0, max ∞, флаг не ставится.

`Layout.swift`, `layoutFrame` — для каждой оси k:

```swift
    let l = layoutProps[n]
    let f = l.frameFlags
    guard f != 0 else { /* прежний код: enforcing(min:max:), ребёнок в 0 */ }
    var cc = c                            // по осям без флагов — как было
    for k in 0..<2 {                      // индексный while в коде
      let minBit: UInt8 = k == 0 ? 1 : 4, maxBit: UInt8 = k == 0 ? 2 : 8
      guard f & (minBit | maxBit) != 0 else { continue }
      let lo = f & minBit != 0 ? l.minSize[k] : 0, hi = f & maxBit != 0 ? l.maxSize[k] : .infinity
      let p = c.max[k]
      cc.min[k] = 0
      cc.max[k] = min(max(p, lo), hi)     // p = ∞ и hi = ∞ → ∞ (неограниченно)
    }
    let cs = layoutNode(child, cc)
    var size = cs
    for k in 0..<2 {
      let minBit: UInt8 = k == 0 ? 1 : 4, maxBit: UInt8 = k == 0 ? 2 : 8
      guard f & (minBit | maxBit) != 0 else { continue }
      let p = c.max[k].isFinite ? c.max[k] : cs[k]
      let lo = f & minBit != 0 ? l.minSize[k] : cs[k], hi = f & maxBit != 0 ? l.maxSize[k] : cs[k]
      size[k] = max(lo, min(p, hi))      // clamp(p, lo, hi); при lo > hi побеждает lo
    }
    size = c.constrain(size)
    frames[Int(child)].origin = (size - cs) * l.alignment   // по осям без флагов alignment не нужен: size == cs
```

По оси без флагов размер берётся из `cc.constrain(cs)`, как раньше: `size[k] = cs[k]` с учётом `enforcing`. Если ребёнка нет — `c.biggest` по осям с флагом max и `lo` по осям только с min. Точный вариант выбирает исполнитель, по SwiftUI: frame без ребёнка занимает `clamp(p, min, max)`.

**Сквозной flex:**

```swift
  /// Эффективный flexGrow ребёнка стека (решение 2 плана 16): свой или единственного живого ребёнка обёртки — .zstack с
  /// одним живым ребёнком, .padding, .frame без флагов. Без аллокаций.
  func effectiveFlexGrow(_ i: Int32) -> Float {
    var k = i
    while true {
      let g = layoutProps[Int(k)].flexGrow
      if g > 0 { return g }
      let kind = nodes[Int(k)].kind
      guard kind == .zstack || kind == .padding || (kind == .frame && layoutProps[Int(k)].frameFlags == 0) else { return 0 }
      let c = live(nodes[Int(k)].firstChild)
      guard c != RenderTree.none, live(nodes[Int(c)].nextSibling) == RenderTree.none else { return 0 }
      k = c
    }
  }
```

- В `layoutStack` `layoutProps[k].flexGrow` заменяется на `effectiveFlexGrow(child)` — в обоих проходах.
- `layoutZStack`: если у ноды один живой ребёнок и `effectiveFlexGrow(child) > 0`, ребёнку идут `c`, а не `loose`.
- Payload `.zstack` (accessibility, scroll?) на flex не влияет. Нода `.scroll` — не обёртка: у неё своя flexGrow 1 по умолчанию.

Существующие тесты, которые закрепляли прежнюю семантику frame, переписываются на решение 1 (SwiftUI) — каждый со строкой в отчёте. Так же — демо: `FormDemo` `.frame(minHeight: 52)`, `ChatDemo` `.frame(maxWidth: 280)` и обходные `Spacer()` шапки. Шапку вернуть на `.frame(maxWidth: .infinity)`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, `TEST-IOS`, `BENCH` (раскладка 2k, `declarative 2k`, `chat 1k` — строки аллокаций прежние, времена в пределах шума), `DEMO`, `MAESTRO chat chat.yaml`, `MAESTRO form form-a11y.yaml`, `MAESTRO list list-a11y.yaml`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink Tests Demo
git commit -m "feat: frame как у SwiftUI (min/max/alignment, maxWidth: .infinity растягивает) и сквозной flexGrow через обёртки" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 2: Самоизмеряемые острова

**Files:**
- Modify: `Sources/Blink/View/UIViewRepresentable.swift`, `Sources/Blink/View/Island.swift`, `Sources/Blink/Tree/RenderTree.swift`, `Sources/Blink/Tree/Layout.swift`, `Sources/Blink/Tree/Scene.swift`, `Sources/Blink/Render/HostView.swift`
- Test: `Tests/BlinkTests/IslandSizingTests.swift` (create; macOS-часть — дерево и сцена, iOS-часть — host)

**Interfaces:**
- Consumes: `IslandRegistry`, `_Island`, `Reconciler.island`, `BlinkHostView.syncIslands`, `RenderTree.setIsland`.
- Produces:
  - `UIViewRepresentable.sizeThatFits(_:uiView:) -> SIMD2<Float>?` (по умолчанию nil);
  - `_Island._sizeThatFits(_ proposal: SIMD2<Float>, view: AnyObject) -> SIMD2<Float>?` (по умолчанию nil);
  - `BlinkIsland.invalidateSize(_ view: UIView)`;
  - `Scene.setIslandSize(_ id: UInt32, _ size: SIMD2<Float>?)` (UIActor);
  - `RenderTree.setIslandSize(id:size:)`;
  - лист `.island` раскладывается по размеру.

- [ ] **Step 1: Write the failing tests**

macOS (`IslandSizingTests`) — тестовый остров `_Island` без UIKit, как в `IslandTests`:
- `setIslandSize(id, (200, 44))` → лист острова в `VStack` получает 44 по высоте, а ширину — по `c.constrain`;
- `nil` → снова заполняет;
- удаление острова снимает размер: новый остров с тем же id — невозможно, id не переиспользуются; проверяется, что запись ушла из таблицы.

iOS — в `HostIslandTests` или новом файле:
- `UIViewRepresentable` на `UILabel` с `sizeThatFits` → `label.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))`;
- после attach и sync сцена получает высоту текста метки (`eventually`);
- смена текста метки + `BlinkIsland.invalidateSize(label)` → новая высота доходит до сцены, и лист острова перераскладывается.

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`, `TEST-IOS`. Expected: FAIL.

- [ ] **Step 3: Implement**

- `RenderTree`: `islandSizes: [UInt32: SIMD2<Float>]`.
  - Ключ — id острова, а не нода: host знает id.
  - При смене размера нода острова помечается `markNeedsLayout`. Найти ноду по id — линейный поиск по нодам `.island`, редкий, или словарь id → нода, который ведёт `setIsland`. Выбрать словарь.
  - Удаление: `free(.island)` чистит обе записи.
- `layoutNode`, `case .island`: `if let s = islandSizes[id] { size = c.constrain(s) } else { size = c.biggest }`. Нужен id из payload.
  - Если словарь на горячем пути мешает бенчмаркам, флаг в `NodeFlags` не заводить: бит свободен только в `UInt16`-расширении. Взять side-массив по payload-слоту (решение исполнителя с обоснованием).
- `Scene.setIslandSize` — `precondition(!committing)`, запись в дерево, `schedule()`.
- Host:
  - после `_updateView` и при смене ширины рамки острова: `if let s = entry.content._sizeThatFits(SIMD2(Float(frame.width), .infinity), view:)`, сравнить с последним отправленным (словарь на main);
  - изменилось — `Task { @UIActor in scene.setIslandSize(id, s) }`.
  - `BlinkIsland.invalidateSize(view)`: подняться по superview до `BlinkHostView`, найти остров по view (обратная карта `ObjectIdentifier` → id из плана 14) и перемерить.
- ponytail: кадр задержки между сменой текста и раскладкой.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, `TEST-IOS`, `BENCH` (аллокации прежние).

- [ ] **Step 5: Commit**

```bash
git commit -am "feat: самоизмеряемые острова — sizeThatFits, invalidateSize, лист острова по размеру" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 3: Двойной тап, long press → drag, drag с осью, pinch

**Files:**
- Modify: `Sources/Blink/Tree/Props.swift` (маски), `Sources/Blink/View/Gestures.swift`, `Sources/Blink/Render/HostView.swift`
- Test: `Tests/BlinkTests/GestureKindsTests.swift` (create; macOS — модификаторы, hit-test и обработчики через `scene.handle`), `Tests/BlinkTests/HostViewTests.swift` (iOS — delegate-правила распознавателей вызовом методов)

**Interfaces:**
- Consumes: `GestureBox`, `_GestureModifier`, `GestureEvent`, `HitTester` (маски), `BlinkHostView` (`gestureRecognizerShouldBegin`, `shouldReceive`, `ownsTouch`, `pan`, `longPress`), зеркала `BlinkScrollView`.
- Produces:
  - `GestureMask.doubleTap` (16), `.pinch` (32);
  - `GestureEvent.Kind` `.doubleTap`, `.longPressChanged`, `.longPressEnded`, `.pinchChanged`, `.pinchEnded`;
  - `GestureEvent.scale: Float`;
  - `PinchValue`;
  - `View.onTapGesture(count:perform:)`, `View.onLongPressGesture(minimumDuration:perform:onChanged:onEnded:)`, `View.onDrag(axis:changed:ended:)`, `View.onPinch(changed:ended:)`.

- [ ] **Step 1: Write the failing tests**

macOS:
- `onTapGesture(count: 2)` даёт hit-op с маской `.doubleTap`. Событие `.doubleTap` зовёт обработчик. Одиночный тап той же view — отдельный обработчик (две маски у одной цели, если заданы оба).
- `onLongPressGesture(onChanged:onEnded:)`: `.longPress`, затем `.longPressChanged` с `translation` (40, 0), затем `.longPressEnded` — обработчики получают значения в этом порядке.
- `onPinch`: `.pinchChanged` со scale 1.5, затем `.pinchEnded` — `PinchValue.scale` 1.5.
- `onDrag(axis: .horizontal)` — маска `.drag`, ось хранится в `GestureBox` и видна host'у: `scene.dragAxis(of: id)` — nonisolated, из снимка. Ось нужна на main, поэтому её несёт `HitTarget` (`axis: UInt8`, 0 нет, 1 x, 2 y) — решение исполнителя; хранится в snapshot'е.

iOS (delegate-методы напрямую, как в `HostViewTests`):
- `gestureRecognizerShouldBegin(pan)` с целью `axis: .horizontal`: при вертикальном начальном сдвиге — false, при горизонтальном — true. Сдвиг эмулируется подклассом pan'а с переопределённым `translation(in:)`; если это невозможно — функцией-решателем `BlinkHostView.panShouldBegin(target:translation:)`, которую тестируют напрямую.
- `gestureRecognizer(hostPan, shouldBeRequiredToFailBy: scrollPan)` — true, когда в точке касания цель drag, иначе false.
- Одиночный тап требует провала двойного, только если в точке цель `.doubleTap`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`. Expected: FAIL.

- [ ] **Step 3: Implement**

- `GestureBox`: обработчики `doubleTap`, `longPressChanged`, `longPressEnded`, `pinchChanged`, `pinchEnded` и `dragAxis: Axis?`. `handle` — по kind.
- `_GestureModifier` — поля под новые обработчики. Удобно разделить на несколько модификаторов: каждый модификатор — своя цель, как сейчас.
- `HitTarget.axis` — ось drag для pan'а host'а на main.
- Host:
  - **Двойной тап.** `doubleTap = UITapGestureRecognizer(numberOfTapsRequired: 2)`, delegate host.
    - `shouldReceive` двойного: есть цель `.doubleTap` в точке касания.
    - `gestureRecognizer(tap, shouldRequireFailureOf: doubleTap)`: цель `.doubleTap` в `tap.location(in:)`.
  - **Long press.** `handleLongPress`:
    - `.began` — цель (hit-test `.longPress`), запомнить её и точку;
    - `.changed` — `.longPressChanged` с `translation = p − start`;
    - `.ended` / `.cancelled` — `.longPressEnded`, сброс.
    - `allowableMovement` — `.greatestFiniteMagnitude`, только после распознавания: UIKit не даёт менять его посреди жеста. Значит `allowableMovement` остаётся 10 до `.began`, после начала движение распознаватель не отменяет — проверить на симуляторе. Если отменяет — ponytail и заметка в отчёте.
  - **Pan.** `gestureRecognizerShouldBegin(pan)`: цель по маске `.drag`. Если у цели есть ось — проверить `|translation[ось]| > |translation[другая]|`.
    - `gestureRecognizer(_:shouldBeRequiredToFailBy:)`: для (pan host'а, `panGestureRecognizer` любого `BlinkScrollView`) — true, если в точке начала касания есть цель drag. Точку берут из `pan.location` при первом касании: запомнить в `touchesBegan` подкласса `BlinkPanGestureRecognizer`.
  - **Pinch.** `UIPinchGestureRecognizer`:
    - цель — hit-test `.pinch` в `location(in:)` (центр касаний) при `.began`;
    - `.changed` / `.ended` — события со `scale`;
    - `shouldRecognizeSimultaneouslyWith` для pinch и pan host'а — true.

`ownsTouch`: новые распознаватели берут те же касания, что старые (host и зеркала).

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, `TEST-IOS`, `DEMO`.

- [ ] **Step 5: Commit**

```bash
git commit -am "feat: двойной тап, long press с продолжением в drag, drag с осью внутри скролла, pinch" -m "Co-Authored-By: <модель> <noreply@anthropic.com>"
```

---

### Task 4: Пейджинг, индикаторы, выключение прокрутки

**Files:**
- Modify: `Sources/Blink/Tree/Scroll.swift`, `Sources/Blink/Tree/FrameSnapshot.swift`, `Sources/Blink/View/ScrollView.swift`, `Sources/Blink/View/List.swift`, `Sources/Blink/Render/HostView.swift`
- Test: `Tests/BlinkTests/ScrollOptionsTests.swift` (create; macOS — payload/snapshot), `Tests/BlinkTests/HostScrollTests.swift` (iOS — зеркало)

**Interfaces:**
- Produces:
  - `ScrollTargetBehavior { .viewAligned?, .paging }` — только `.paging` и `.none`;
  - `ScrollIndicatorVisibility { .automatic, .visible, .hidden }`;
  - `.scrollTargetBehavior(_:)`, `.scrollIndicators(_:)`, `.scrollDisabled(_:)` у `ScrollView` и `List`;
  - поля `ScrollPayload` и `ScrollInfo` `paging`, `indicators`, `disabled` (в `sameGeometry`).

- [ ] **Step 1–5:**
  - **Тесты (macOS).** Флаги доходят до `ScrollInfo`.
  - **Тесты (iOS).** У зеркала `isPagingEnabled`, `showsHorizontalScrollIndicator == false` при `.hidden` и `isScrollEnabled == false` при `.scrollDisabled(true)`.
  - **Реализация.** Модификаторы — методы `ScrollView`/`List`, как `defaultScrollAnchor`. Флаги пишутся в payload при reconcile, зеркало ставит их в заглушённом блоке геометрии.
  - **Прогон.** `TEST`, `TEST-IOS`.
  - **Коммит.** `feat: пейджинг, видимость индикаторов и выключение прокрутки у ScrollView/List`.

---

### Task 5: Демо-чат — свайп-ответ, ❤️, запись голоса, растущее поле, просмотр фото; Maestro; спек

**Files:**
- Modify: `Demo/Sources/ChatDemo.swift`, `Demo/Maestro/chat.yaml`, `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (§5, §7, §11)

- [ ] **Step 1: Демо** (решение 6)
  - **Композер.** Остров `ChatTextView: UIViewRepresentable` на `UITextView`:
    - `isScrollEnabled` — только после 5 строк;
    - `sizeThatFits` → `textView.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))`, высота зажата до 5 строк;
    - в `textViewDidChange` — `onChange` и `BlinkIsland.invalidateSize(textView)`;
    - `accessibilityIdentifier "chat-field"` сохраняется: Maestro `inputText` работает и с UITextView.
  - **Свайп-ответ.** `Bubble` + `.onDrag(axis: .horizontal)`:
    - `offset x = min(0, t.x)` с сопротивлением после 60 pt;
    - отпустил — `withAnimation(.spring) { offset = 0 }`;
    - если сдвиг был больше 60 — `replyTo = m`;
    - над композером полоса «Ответ: <текст>» с ✕.
  - **❤️.** `.onTapGesture(count: 2) { liked.toggle(m.id) }`, значок ❤️ у пузыря с `.transition(.scale)`.
  - **Кнопка микрофона** — когда `draft` пуст, вместо «↑»:
    - `.onLongPressGesture(minimumDuration: 0.3, perform: start, onChanged: { v in cancelArmed = v.translation.x < -100 }, onEnded: { _ in cancelArmed ? cancel() : sendVoice() })`;
    - во время записи композер показывает «● 0:03 ← отмена» с таймером (Task на `@State`);
    - голосовое — пузырь «🎤 0:03».
  - **Фото.**
    - Каждое 7-е сообщение истории — фото: картинка 200×140 из `ImageRegistry`, сгенерированная один раз — градиент через CGContext в демо.
    - Тап — просмотр `ZStack` поверх всего: чёрный фон `ignoresSafeArea`, тап — закрыть.
    - Внутри `ScrollView(.horizontal) { HStack { фото… } }.scrollTargetBehavior(.paging)`, каждое фото во всю ширину.
    - `.onPinch` → `scaleEffect(scale)`, отпустил — пружина к 1.
- [ ] **Step 2: Проверка вида.** `DEMO`, запуск `-BlinkScene chat`, скриншоты в scratch: растущее поле после ввода 3 строк, полоса ответа, ❤️, запись, просмотр фото.
- [ ] **Step 3: Maestro.** К прежним шагам `chat.yaml` добавить:
  - ввод многострочного текста — поле растёт, проверка по скриншоту;
  - `swipe` влево по сообщению → `assertVisible: "Ответ"`;
  - `doubleTapOn` по сообщению → `assertVisible: "❤️"`;
  - тап по фото → просмотр → тап по фону → закрыт.

  Прогнать `MAESTRO chat chat.yaml`, `list list-a11y.yaml`, `form form-a11y.yaml`.
- [ ] **Step 4: Спек.**
  - §5 — frame как у SwiftUI и сквозной flex;
  - §7 — новые жесты и правила распознавателей, опции прокрутки;
  - §11 — самоизмеряемые острова.
- [ ] **Step 5: Commit** `feat: демо-чат — растущее поле, свайп-ответ, ❤️ двойным тапом, запись голоса, просмотр фото; спек §5, §7, §11`.
