# Animations Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Анимации в Blink (спек §9): таблица анимаций свойств `PaintProps`/`LayoutProps` и смещения ноды, кривые (linear, easeIn/Out/InOut) и пружина по замкнутой формуле затухающего осциллятора, tick — функция (дерево, время) перед snapshot'ом, `withAnimation {}`, модификатор `.offset`, кадры анимации по vsync render thread'а; заодно — коалесцирование drag-событий (долг подпроекта 5), бенчмарк «2k анимаций», шестая сцена демо.

**Architecture:** В массивах дерева лежит presentation — то, что рисуется сейчас; цели идущих анимаций — в `AnimationTable` внутри `RenderTree` (одна запись на ноду×свойство). Сеттеры `setPaint/setLayout/setOffset` сравнивают новое значение с моделью (presentation, где у анимируемых свойств подставлены цели): та же цель — no-op, новая под анимацией — запись в таблице от текущего presentation со скоростью прежней анимации, без анимации — сразу. `Scene.commit` в начале вызывает `tree.tickAnimations(at:)`: presentation всех записей на время кадра, paint → `paintGeneration`, layout-свойства → `markNeedsLayout`. Пока таблица не пуста, render thread на каждом vsync просит UIActor пересобрать snapshot под время показа следующего кадра. `withAnimation` ставит UIActor-глобальную транзакцию; `Scene.invalidate` запоминает её за элементом, пересборка элемента ведёт изменения своих нод с этой анимацией.

**Tech Stack:** Swift 6 (strict concurrency), SIMD, Synchronization (`Mutex`, `Atomic`), QuartzCore (`CACurrentMediaTime`, `CAMetalDisplayLink.Update.targetPresentationTimestamp`), Swift Testing, XCTest-бенчмарки с `MallocCounter`, xcodegen.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (разделы 2, 3, 4, 9, 12, 13.6). Подпроекты 1–5 в `main` (187e259): `RenderTree`, `Layout`, `FrameSnapshot`/`SnapshotBuilder`, `SnapshotSource`, `FrameLoop`, `Scene`, `Reconciler`, `ElementStore`, `State`, модификаторы, жесты, `List`, `ScrollView`, бенчмарки, `MallocCounter`, демо с пятью сценами.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac. UIKit — только под `#if canImport(UIKit)`; `QuartzCore` (для `CACurrentMediaTime`) можно в `Tree/Scene.swift` — он есть и на macOS.
- Swift 6, strict concurrency. Состояние, которое читают несколько потоков (хук кадров в `SnapshotSource`, очередь событий жестов в `Scene`) — под `Mutex`, флаги и время vsync — `Atomic`. Новых `nonisolated(unsafe)` нет. `Transaction.animation` — UIActor-изолированное статическое свойство.
- Чистота (спек §2): `Animation.value(...)` и `RenderTree.tickAnimations(at:)` — функции входа (таблица, время) без скрытого состояния; `SnapshotBuilder.build` остаётся чистой; время читает только `Scene` (clock или vsync). Replay-тест с анимациями детерминирован (Task 7).
- Аллокации: тихий `commit()` — 0 malloc (существующий assert); кадр анимации (tick + snapshot при идущих paint-анимациях) — 0 malloc в Release (Task 7 assert); кадр render-стороны «только offset» — 0 malloc (существующий assert). Сеттеры без анимации и на ноде без анимаций идут прежним быстрым путём.
- Бюджет на устройстве (спек §1, §12): сцена с анимациями — UIActor (animate + build + layout + snapshot) ≤ 4 мс, render ≤ 3 мс; asserts только `#if os(iOS) && !targetEnvironment(simulator)`.
- Размеры: `Node` остаётся 28 байт (`NodeFlags.animating` = бит 8 в существующем `UInt8`), `MemoryLayout<PaintProps>.stride` остаётся 112; смещение — отдельный side-массив `offsets` (8 байт на ноду).
- Числа: `Animation.settleEpsilon = 1e-3` (|отклонение| от цели), `Animation.velocityEpsilon = 1e-2` (ед/с), `Animation.maxSpringDuration = 10` с, `Animation.default = .spring(response: 0.5, dampingFraction: 0.825)`, длительность кривых по умолчанию 0.35 с; кривые — CSS cubic-bezier: easeIn (0.42, 0, 1, 1), easeOut (0, 0, 0.58, 1), easeInOut (0.42, 0, 0.58, 1), linear (0, 0, 1, 1); шаг численной производной — 1e-3 с; оценка периода кадра в `FrameLoop` — начальная 1/120 с, EMA с коэффициентом 0.2 по разнице `targetPresentationTimestamp` в пределах (0.002, 0.1) с.
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`. `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. `MallocCounter` — только из XCTest и никогда внутри autoclosure `XCTAssert…` (считать в локальную переменную). Число тестов в `TEST` включает XCTest-бенчмарки.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях (for-in по ContiguousArray в Debug аллоцирует; `allCases` синтезированного `CaseIterable` — вычисляемое свойство, аллоцирует массив); SourceKit-диагностика устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Presentation в дереве, цели в таблице.** Массивы `paint`, `layoutProps`, `offsets` хранят то, что рисуется сейчас; `AnimationTable` (поле `RenderTree.animations`) — записи `(нода, свойство) → from, to, скорость, старт, анимация` с индексом-словарём. Модель ноды = presentation, где у анимируемых свойств подставлены цели (`modelPaint/modelLayout/modelOffset`). Сеттеры сравнивают с моделью: та же цель — no-op (идущая анимация не перезапускается), иначе — анимация от текущего presentation или запись сразу. Флаг `NodeFlags.animating` даёт сеттерам на неанимированной ноде прежний быстрый путь. Освобождение ноды снимает её записи.
2. **Анимируемые свойства** — 16: `PaintProps` fill, fill2, borderColor, shadowColor, radii, shadowOffset, borderWidth, shadowBlur, opacity; `LayoutProps` minSize, maxSize, padding, spacing, alignment, flexGrow; смещение ноды. Значение — `SIMD4<Float>`. Компоненты, равные у старого и нового значения, проходят как есть (две ∞ в maxSize не дают NaN); если меняется не-конечная компонента (∞ → 50) — анимации нет, значение пишется сразу. Неанимируемые поля paint (`gradientAxis`, `clipsChildren`, `hitID`, `hitMask`) пишутся сразу всегда.
3. **Смещение** — side-массив `RenderTree.offsets` (спек §4 «transforms», пока только перенос): `SnapshotBuilder` сдвигает frame ноды и всё её поддерево (hit-op'ы, culling, скроллы — вместе с ним), layout не трогает. Декларативный `.offset(x:y:)` — нода `.zstack` со смещением. ponytail: масштаб и поворот — отдельным подпроектом (нужны трансформы в инстансах и шейдерах).
4. **Кривые** — CSS cubic-bezier (Ньютон 8 шагов, бисекция как запасной путь), завершение — по длительности. **Пружина** — замкнутая формула `x'' + 2ζω0 x' + ω0² x = 0`, `ω0 = 2π/response` (недо-, критическое и передемпфированное затухание), завершение — когда |x| < 1e-3 и численная |v| < 1e-2, но не позже 10 с. **Перенаправление**: новая цель у идущей анимации — старт из текущего presentation со скоростью прежней (численная производная, шаг 1e-3 с); пружина её использует, кривая — нет.
5. **Tick** — `RenderTree.tickAnimations(at:)` в начале `Scene.commit` (до пересборки и layout): спек §3 перечисляет «layout → tick → snapshot», но tick пишет и layout-свойства, поэтому layout идёт после него, а пересборка после tick'а перенаправляет анимации уже от свежего presentation. Закончившиеся записи пишут ровно цель и уходят; новая стадия статистики `.animate`.
6. **Время и кадры.** Часы — `CACurrentMediaTime` (та же шкала, что у `CAMetalDisplayLink`); `Scene.clock` подменяется в тестах. Пока анимации идут, `Scene` ставит `SnapshotSource.setAnimating(true)`, и render thread на каждом `nextFrame` зовёт хук `onFrame` со временем показа следующего кадра (`targetPresentationTimestamp` + оценка периода); `Scene.vsync` коалесцирует запросы (как `scrollDidChange`) и делает commit под это время. Кадр от commit'а UIActor показывается следующим vsync'ом — анимация считается на момент его показа.
7. **Транзакции.** `withAnimation(_:_:)` ставит `Transaction.animation` на время body. `Scene.invalidate` запоминает анимацию за элементом; `Reconciler.rebuildDirty` пересобирает элемент под его анимацией; `setContent` внутри `withAnimation` анимирует весь проход. Анимируются только изменения нод, существовавших до прохода: новые ноды появляются сразу. ponytail: переходы вставки/удаления, неявный `.animation(_:value:)`, анимация размера шрифта (и вместе с ней вытеснение `FontTable`) — позже.
8. **Drag-события коалесцируются** (долг подпроекта 5): очередь недоставленных событий под `Mutex` и одна задача-разборщик на UIActor за раз; `dragChanged` той же цели, что последнее событие в очереди, заменяет его, остальное дописывается в конец — порядок сохраняется, между ходами UIActor от пачки `dragChanged` доходит последний. (Исполнение: слот на одно событие + задача на событие из первой версии плана терял порядок — задача первого `dragChanged` забирала событие следующего жеста; ruling R8.)
9. **Демо**: шестая сцена «anim» — 192 плитки меняют цвет, радиус, размер и подъём каждые 1.2 с под очередной кривой easings.net (Task 9, добавлен по просьбе пользователя), тап переключает плитку пружиной, карточку можно тянуть, отпущенная возвращается пружиной; оверлей показывает стадию `animate`.

## Отложено (не в этом плане)

Масштаб и поворот (трансформы в инстансах и шейдерах); переходы при вставке и удалении нод; неявный `.animation(_:value:)`; анимация размера шрифта и вытеснение `FontTable`; скорость жеста в пружину при отпускании; keyframes; колбэки завершения; пользовательские `Animatable`-типы; анимированная программная прокрутка; сэмплинг касаний перед кадром и `predictedTouches`. По итогам исполнения: задача на каждый vsync во время анимации (render-сторона не 0 malloc, пока анимации идут); двойной commit при прокрутке во время анимации (scroll-задача + vsync-задача); перешейпинг текста каждый кадр при анимированной ширине.

## File Structure

```
Sources/Blink/
  Tree/Animation.swift             Animation (кривые, пружина, value/velocity/isSettled), AnimatableProperty (get/set), Easing (30 кривых easings.net, Task 9)
  Tree/AnimationTable.swift        AnimationTable; RenderTree: isAnimating, tickAnimations(at:), model*, present/write
  Tree/RenderTree.swift            (modify) NodeFlags.animating, offsets, animations, анимируемые setPaint/setLayout, setOffset, free
  Tree/FrameSnapshot.swift         (modify) смещение ноды в SnapshotBuilder.visit
  Tree/Scene.swift                 (modify) clock, vsync, tick в commit, транзакции, коалесцирование drag
  Render/FrameSource.swift         (modify) FrameContext.nextFrameTime
  Render/FrameLoop.swift           (modify) время показа следующего кадра
  Render/SnapshotSource.swift      (modify) onFrame, setAnimating
  Diagnostics/FrameStats.swift     (modify) Stage.animate
  Diagnostics/Signposts.swift      (modify) имя стадии animate
  View/Transaction.swift           Transaction, withAnimation
  View/Reconciler.swift            (modify) animation, time, transactions, rebuildElement, setPaint/setLayout с created
  View/Modifiers.swift             (modify) _OffsetModifier, offset(x:y:)
  View/Gestures.swift              (modify) setPaint через Reconciler
Tests/BlinkTests/
  AnimationTests.swift, AnimationTableTests.swift, SnapshotOffsetTests.swift, SceneAnimationTests.swift,
  AnimationViewTests.swift, DragCoalescingTests.swift, AnimationReplayTests.swift, EasingTests.swift
Tests/BlinkBenchmarks/
  AnimationBenchmark.swift
Demo/Sources/
  AnimDemo.swift                   AnimTile, AnimScreen, AnimDemo
  AppDelegate.swift                (modify) шестая сцена
```

---

### Task 1: `Animation` (кривые, пружина) и `AnimatableProperty`

**Files:**
- Create: `Sources/Blink/Tree/Animation.swift`
- Test: `Tests/BlinkTests/AnimationTests.swift`

**Interfaces:**
- Consumes: `PaintProps`, `LayoutProps`, `RGBA` (`.simd`), `Insets`.
- Produces:
  - `struct Animation: Equatable, Sendable` — `static func linear(duration: Double = 0.35)`, `easeIn(duration:)`, `easeOut(duration:)`, `easeInOut(duration:)`, `spring(response: Double = 0.5, dampingFraction: Double = 0.825)`, `static let default`; internal `value(from:to:velocity:at:) -> SIMD4<Float>`, `velocity(from:to:velocity:at:) -> SIMD4<Float>`, `isSettled(from:to:velocity:at:) -> Bool`; `static let settleEpsilon = 1e-3`, `velocityEpsilon = 1e-2`, `maxSpringDuration = 10.0`, `derivativeStep = 1e-3`
  - `enum AnimatableProperty: UInt8, CaseIterable, Hashable, Sendable` — `fill, fill2, borderColor, shadowColor, radii, shadowOffset, borderWidth, shadowBlur, opacity, minSize, maxSize, padding, spacing, alignment, flexGrow, offset`; `static let count: UInt8 = 16`, `static let paintCases`, `static let layoutCases`, `var isLayout: Bool`, `get(_: PaintProps)`, `set(_: inout PaintProps, _:)`, `get(_: LayoutProps)`, `set(_: inout LayoutProps, _:)`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/AnimationTests.swift`:

```swift
import Testing
@testable import Blink

private func v(_ x: Float) -> SIMD4<Float> { SIMD4(x, 0, 0, 0) }

@Test func linearAndEasingCurves() {
  let lin = Animation.linear(duration: 1)
  #expect(lin.value(from: v(0), to: v(10), velocity: .zero, at: 0) == v(0))
  #expect(abs(lin.value(from: v(0), to: v(10), velocity: .zero, at: 0.5).x - 5) < 1e-4)
  #expect(lin.value(from: v(0), to: v(10), velocity: .zero, at: 2) == v(10))
  let io = Animation.easeInOut(duration: 1)
  #expect(abs(io.value(from: v(0), to: v(10), velocity: .zero, at: 0.5).x - 5) < 1e-3)   // симметрична
  #expect(io.value(from: v(0), to: v(10), velocity: .zero, at: 0.25).x < 2.5)             // медленный старт
  var last: Float = -1
  for k in 0...20 {
    let x = io.value(from: v(0), to: v(10), velocity: .zero, at: Double(k) / 20).x
    #expect(x >= last)
    last = x
  }
  #expect(Animation.easeIn(duration: 1).value(from: v(0), to: v(10), velocity: .zero, at: 0.5).x < 5)
  #expect(Animation.easeOut(duration: 1).value(from: v(0), to: v(10), velocity: .zero, at: 0.5).x > 5)
  #expect(!io.isSettled(from: v(0), to: v(10), velocity: .zero, at: 0.99))
  #expect(io.isSettled(from: v(0), to: v(10), velocity: .zero, at: 1))
}

@Test func criticallyDampedSpringApproachesWithoutOvershootAndSettles() {
  let s = Animation.spring(response: 0.5, dampingFraction: 1)
  var t = 0.0
  var settledAt: Double?
  while t < 3 {
    #expect(s.value(from: v(0), to: v(1), velocity: .zero, at: t).x <= 1 + 1e-5)
    if settledAt == nil, s.isSettled(from: v(0), to: v(1), velocity: .zero, at: t) { settledAt = t }
    t += 1.0 / 120
  }
  #expect(settledAt != nil && settledAt! < 2)
  #expect(!s.isSettled(from: v(0), to: v(1), velocity: .zero, at: 0))
}

/// ζ = 0.3: пик перерегулирования e^{−πζ/√(1−ζ²)} ≈ 0.37.
@Test func underdampedSpringOvershoots() {
  let s = Animation.spring(response: 0.5, dampingFraction: 0.3)
  var peak: Float = 0
  for k in 0..<240 { peak = max(peak, s.value(from: v(0), to: v(1), velocity: .zero, at: Double(k) / 120).x) }
  #expect(peak > 1.2)
}

@Test func overdampedSpringIsMonotonicAndSettles() {
  let s = Animation.spring(response: 0.5, dampingFraction: 2)
  var last: Float = -1
  for k in 0..<600 {
    let x = s.value(from: v(0), to: v(1), velocity: .zero, at: Double(k) / 120).x
    #expect(x >= last && x <= 1 + 1e-5)
    last = x
  }
  #expect(s.isSettled(from: v(0), to: v(1), velocity: .zero, at: 5))
}

@Test func springStartsWithGivenVelocityAndVelocityMatchesDerivative() {
  let s = Animation.spring(response: 0.5, dampingFraction: 0.8)
  #expect(abs(s.velocity(from: v(0), to: v(1), velocity: v(5), at: 0).x - 5) < 0.2)
  let t = 0.1, h = 1e-4
  let num = (s.value(from: v(0), to: v(1), velocity: .zero, at: t + h).x
             - s.value(from: v(0), to: v(1), velocity: .zero, at: t - h).x) / Float(2 * h)
  #expect(abs(s.velocity(from: v(0), to: v(1), velocity: .zero, at: t).x - num) < 0.05 * abs(num))
}

/// Равные компоненты (две ∞ у maxSize) проходят как есть: без NaN, и пружина всё равно успокаивается.
@Test func equalComponentsPassThroughEvenIfInfinite() {
  let from = SIMD4<Float>(100, .infinity, 0, 0), to = SIMD4<Float>(200, .infinity, 0, 0)
  for a in [Animation.linear(duration: 1), Animation.spring()] {
    let x = a.value(from: from, to: to, velocity: .zero, at: 0.3)
    #expect(x.y == .infinity && x.x > 100 && x.x < 250)
  }
  #expect(Animation.spring().isSettled(from: from, to: to, velocity: .zero, at: 5))
}

@Test func animatablePropertiesRoundTrip() {
  let comps: [AnimatableProperty: Int] = [.fill: 4, .fill2: 4, .borderColor: 4, .shadowColor: 4, .radii: 4, .shadowOffset: 2,
                                          .borderWidth: 1, .shadowBlur: 1, .opacity: 1, .minSize: 2, .maxSize: 2, .padding: 4,
                                          .spacing: 1, .alignment: 2, .flexGrow: 1]
  #expect(AnimatableProperty.paintCases.count + AnimatableProperty.layoutCases.count + 1 == Int(AnimatableProperty.count))
  let x = SIMD4<Float>(1, 2, 3, 4)
  for (prop, n) in comps {
    var want = SIMD4<Float>.zero
    for k in 0..<n { want[k] = x[k] }
    if prop.isLayout {
      var l = LayoutProps()
      prop.set(&l, x)
      #expect(prop.get(l) == want, "\(prop)")
    } else {
      var p = PaintProps()
      prop.set(&p, x)
      #expect(prop.get(p) == want, "\(prop)")
    }
  }
  #expect(AnimatableProperty.minSize.isLayout && !AnimatableProperty.fill.isLayout && !AnimatableProperty.offset.isLayout)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`Animation`, `AnimatableProperty` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Animation.swift`:

```swift
import Foundation   // exp, cos, sin

/// Как значение идёт к цели (спек §9, решение 4): кубическая Безье за фиксированное время или пружина по замкнутой
/// формуле затухающего осциллятора. Значения — SIMD4<Float>: цвет, радиусы, отступы, точка укладываются в 4 компоненты.
public struct Animation: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    /// CSS cubic-bezier: концы (0,0) и (1,1), контрольные точки (x1, y1), (x2, y2).
    case curve(x1: Double, y1: Double, x2: Double, y2: Double, duration: Double)
    /// response — период незатухающих колебаний (с), dampingFraction — ζ (1 — критическое затухание).
    case spring(response: Double, dampingFraction: Double)
  }
  let kind: Kind

  public static func linear(duration: Double = 0.35) -> Animation {
    Animation(kind: .curve(x1: 0, y1: 0, x2: 1, y2: 1, duration: duration))
  }
  public static func easeIn(duration: Double = 0.35) -> Animation {
    Animation(kind: .curve(x1: 0.42, y1: 0, x2: 1, y2: 1, duration: duration))
  }
  public static func easeOut(duration: Double = 0.35) -> Animation {
    Animation(kind: .curve(x1: 0, y1: 0, x2: 0.58, y2: 1, duration: duration))
  }
  public static func easeInOut(duration: Double = 0.35) -> Animation {
    Animation(kind: .curve(x1: 0.42, y1: 0, x2: 0.58, y2: 1, duration: duration))
  }
  public static func spring(response: Double = 0.5, dampingFraction: Double = 0.825) -> Animation {
    precondition(response > 0 && dampingFraction > 0, "пружина: response и dampingFraction должны быть > 0")
    return Animation(kind: .spring(response: response, dampingFraction: dampingFraction))
  }
  /// Пружина почти без отскока — как `.default` у SwiftUI.
  public static let `default` = Animation.spring()

  /// Порог «на месте»: |отклонение от цели| (0.001 pt, 0.001 доли цвета).
  static let settleEpsilon = 1e-3
  /// Порог «стоит»: |скорость|, единиц в секунду.
  static let velocityEpsilon = 1e-2
  /// Пружина с экстремальными параметрами не должна висеть вечно.
  static let maxSpringDuration = 10.0
  /// Шаг численной производной (скорость для перенаправления и остановки пружины).
  static let derivativeStep = 1e-3

  /// Значение через t секунд после старта: from → to, v0 — начальная скорость (единиц/с; её учитывает только пружина).
  /// Компоненты, равные у from и to, возвращаются как есть — две ∞ не дают NaN (решение 2).
  func value(from: SIMD4<Float>, to: SIMD4<Float>, velocity v0: SIMD4<Float>, at t: Double) -> SIMD4<Float> {
    let raw: SIMD4<Float>
    switch kind {
    case .curve(let x1, let y1, let x2, let y2, let d):
      let p = Float(Animation.bezier(x1, y1, x2, y2, at: d > 0 ? min(1, max(0, t / d)) : 1))
      raw = from + (to - from) * p
    case .spring(let response, let zeta):
      let x = Animation.springDisplacement(x0: SIMD4<Double>(from - to), v0: SIMD4<Double>(v0),
                                           response: response, zeta: zeta, t: max(0, t))
      raw = to + SIMD4<Float>(x)
    }
    return raw.replacing(with: to, where: from .== to)
  }

  /// Скорость в момент t: центральная разность с шагом derivativeStep (в t = 0 — односторонняя).
  func velocity(from: SIMD4<Float>, to: SIMD4<Float>, velocity v0: SIMD4<Float>, at t: Double) -> SIMD4<Float> {
    let t0 = max(0, t - Animation.derivativeStep), t1 = t + Animation.derivativeStep
    let d = (value(from: from, to: to, velocity: v0, at: t1) - value(from: from, to: to, velocity: v0, at: t0)) / Float(t1 - t0)
    return d.replacing(with: .zero, where: from .== to)
  }

  /// Закончилась ли: кривая — по длительности; пружина — когда и отклонение, и скорость ниже порогов (но не позже
  /// maxSpringDuration).
  func isSettled(from: SIMD4<Float>, to: SIMD4<Float>, velocity v0: SIMD4<Float>, at t: Double) -> Bool {
    switch kind {
    case .curve(_, _, _, _, let d):
      return t >= d
    case .spring:
      if t >= Animation.maxSpringDuration { return true }
      let x = (value(from: from, to: to, velocity: v0, at: t) - to).replacing(with: .zero, where: from .== to)
      let v = velocity(from: from, to: to, velocity: v0, at: t)
      let e = Float(Animation.settleEpsilon), ev = Float(Animation.velocityEpsilon)
      return (x * x).max() < e * e && (v * v).max() < ev * ev
    }
  }

  /// Отклонение от цели x(t) осциллятора x'' + 2ζω0 x' + ω0² x = 0, x(0) = x0, x'(0) = v0, ω0 = 2π / response.
  static func springDisplacement(x0: SIMD4<Double>, v0: SIMD4<Double>, response: Double, zeta: Double, t: Double) -> SIMD4<Double> {
    let w0 = 2 * Double.pi / response
    if zeta < 1 {
      let wd = w0 * (1 - zeta * zeta).squareRoot()
      return exp(-zeta * w0 * t) * (x0 * cos(wd * t) + (v0 + zeta * w0 * x0) / wd * sin(wd * t))
    }
    if zeta == 1 {
      return exp(-w0 * t) * (x0 + (v0 + w0 * x0) * t)
    }
    let s = (zeta * zeta - 1).squareRoot()
    let r1 = -w0 * (zeta - s), r2 = -w0 * (zeta + s)
    let c2 = (v0 - r1 * x0) / (r2 - r1)
    return (x0 - c2) * exp(r1 * t) + c2 * exp(r2 * t)
  }

  /// y(x) кубической Безье с концами (0,0) и (1,1): параметр s из x(s) = x — Ньютоном (8 шагов), если он не сошёлся
  /// до 1e-6 — бисекцией.
  static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, at x: Double) -> Double {
    if x <= 0 { return 0 }
    if x >= 1 { return 1 }
    func bx(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * x1 + 3 * (1 - s) * s * s * x2 + s * s * s }
    func by(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * y1 + 3 * (1 - s) * s * s * y2 + s * s * s }
    func dx(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * x1 + 6 * (1 - s) * s * (x2 - x1) + 3 * s * s * (1 - x2) }
    var s = x
    for _ in 0..<8 {
      let d = dx(s)
      if abs(d) < 1e-6 { break }
      let next = s - (bx(s) - x) / d
      if next < 0 || next > 1 { break }
      s = next
    }
    if abs(bx(s) - x) > 1e-6 {
      var lo = 0.0, hi = 1.0
      for _ in 0..<40 {
        s = (lo + hi) / 2
        if bx(s) < x { lo = s } else { hi = s }
      }
    }
    return by(s)
  }
}

/// Что анимируется (спек §9, решение 2): поля PaintProps, LayoutProps и смещение ноды. Значение — SIMD4<Float>,
/// неиспользуемые компоненты — 0.
@frozen public enum AnimatableProperty: UInt8, CaseIterable, Hashable, Sendable {
  case fill, fill2, borderColor, shadowColor, radii, shadowOffset, borderWidth, shadowBlur, opacity
  case minSize, maxSize, padding, spacing, alignment, flexGrow
  case offset

  /// Число случаев — для индексных циклов: синтезированный allCases — вычисляемое свойство, аллоцирует массив.
  public static let count: UInt8 = 16
  public static let paintCases: [AnimatableProperty] = [.fill, .fill2, .borderColor, .shadowColor, .radii, .shadowOffset,
                                                        .borderWidth, .shadowBlur, .opacity]
  public static let layoutCases: [AnimatableProperty] = [.minSize, .maxSize, .padding, .spacing, .alignment, .flexGrow]

  public var isLayout: Bool {
    switch self {
    case .minSize, .maxSize, .padding, .spacing, .alignment, .flexGrow: true
    default: false
    }
  }

  public func get(_ p: PaintProps) -> SIMD4<Float> {
    switch self {
    case .fill: p.fill.simd
    case .fill2: p.fill2.simd
    case .borderColor: p.borderColor.simd
    case .shadowColor: p.shadowColor.simd
    case .radii: p.radii
    case .shadowOffset: SIMD4(p.shadowOffset.x, p.shadowOffset.y, 0, 0)
    case .borderWidth: SIMD4(p.borderWidth, 0, 0, 0)
    case .shadowBlur: SIMD4(p.shadowBlur, 0, 0, 0)
    case .opacity: SIMD4(p.opacity, 0, 0, 0)
    default: preconditionFailure("\(self) — не свойство PaintProps")
    }
  }

  public func set(_ p: inout PaintProps, _ v: SIMD4<Float>) {
    switch self {
    case .fill: p.fill = RGBA(r: v.x, g: v.y, b: v.z, a: v.w)
    case .fill2: p.fill2 = RGBA(r: v.x, g: v.y, b: v.z, a: v.w)
    case .borderColor: p.borderColor = RGBA(r: v.x, g: v.y, b: v.z, a: v.w)
    case .shadowColor: p.shadowColor = RGBA(r: v.x, g: v.y, b: v.z, a: v.w)
    case .radii: p.radii = v
    case .shadowOffset: p.shadowOffset = SIMD2(v.x, v.y)
    case .borderWidth: p.borderWidth = v.x
    case .shadowBlur: p.shadowBlur = v.x
    case .opacity: p.opacity = v.x
    default: preconditionFailure("\(self) — не свойство PaintProps")
    }
  }

  public func get(_ l: LayoutProps) -> SIMD4<Float> {
    switch self {
    case .minSize: SIMD4(l.minSize.x, l.minSize.y, 0, 0)
    case .maxSize: SIMD4(l.maxSize.x, l.maxSize.y, 0, 0)
    case .padding: SIMD4(l.padding.top, l.padding.leading, l.padding.bottom, l.padding.trailing)
    case .spacing: SIMD4(l.spacing, 0, 0, 0)
    case .alignment: SIMD4(l.alignment.x, l.alignment.y, 0, 0)
    case .flexGrow: SIMD4(l.flexGrow, 0, 0, 0)
    default: preconditionFailure("\(self) — не свойство LayoutProps")
    }
  }

  public func set(_ l: inout LayoutProps, _ v: SIMD4<Float>) {
    switch self {
    case .minSize: l.minSize = SIMD2(v.x, v.y)
    case .maxSize: l.maxSize = SIMD2(v.x, v.y)
    case .padding: l.padding = Insets(top: v.x, leading: v.y, bottom: v.z, trailing: v.w)
    case .spacing: l.spacing = v.x
    case .alignment: l.alignment = SIMD2(v.x, v.y)
    case .flexGrow: l.flexGrow = v.x
    default: preconditionFailure("\(self) — не свойство LayoutProps")
    }
  }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `AnimationTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Animation.swift Tests/BlinkTests/AnimationTests.swift
git commit -m "feat: Animation — кривые Безье и пружина по замкнутой формуле; анимируемые свойства" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 2: `AnimationTable`, смещения, анимируемые сеттеры и tick в `RenderTree`

**Files:**
- Create: `Sources/Blink/Tree/AnimationTable.swift`
- Modify: `Sources/Blink/Tree/RenderTree.swift` (`NodeFlags.animating`, `offsets`, `animations`, `makeNode`, `free`, `setLayout`, `setPaint`, новый `setOffset`)
- Test: `Tests/BlinkTests/AnimationTableTests.swift`

**Interfaces:**
- Consumes (Task 1): `Animation` (`value/velocity/isSettled`), `AnimatableProperty` (`count`, `paintCases`, `layoutCases`, `isLayout`, `get/set`).
- Produces:
  - `NodeFlags.animating` (rawValue 8)
  - `RenderTree.offsets: ContiguousArray<SIMD2<Float>>` (по ноде, `.zero` у новой), `RenderTree.animations: AnimationTable`, `RenderTree.isAnimating: Bool`
  - `RenderTree.setPaint(_ i: Int32, _ p: PaintProps, animation: Animation? = nil, time: Double = 0)`, `setLayout(_:_:animation:time:)`, `setOffset(_ i: Int32, _ o: SIMD2<Float>, animation: Animation? = nil, time: Double = 0)` — прежние вызовы без анимации компилируются без изменений
  - `RenderTree.modelPaint(_:) -> PaintProps`, `modelLayout(_:) -> LayoutProps`, `modelOffset(_:) -> SIMD2<Float>`
  - `RenderTree.tickAnimations(at time: Double)`
  - `struct AnimationTable { count, isEmpty, target(_:_:), hasAny(_:), start(...) -> Bool, cancel(_:_:), removeAll(node:), removeEntry(at:) }`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/AnimationTableTests.swift`:

```swift
import Testing
@testable import Blink

private let gray = RGBA(r: 0.5, g: 0.5, b: 0.5)

/// Корень и одна rect-нода с чёрной заливкой.
private func scene() -> (RenderTree, root: Int32, node: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let n = t.makeNode(.rect, paint: PaintProps(fill: .black))
  t.appendChild(n, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, n)
}

@Test func animatedPaintKeepsPresentationAndTicksToTarget() {
  var (t, _, n) = scene()
  t.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 10)
  #expect(t.paint[Int(n)].fill == .black && t.modelPaint(n).fill == .white)
  #expect(t.isAnimating && t.nodes[Int(n)].flags.contains(.animating))
  let g = t.paintGeneration
  t.tickAnimations(at: 10.5)
  #expect(t.paint[Int(n)].fill == gray && t.paintGeneration == g + 1)
  t.tickAnimations(at: 11)
  #expect(t.paint[Int(n)].fill == .white && !t.isAnimating && !t.nodes[Int(n)].flags.contains(.animating))
}

@Test func sameTargetDoesNotRestartAndRetargetStartsFromCurrent() {
  var (t, _, n) = scene()
  t.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  t.tickAnimations(at: 0.5)
  t.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0.5)   // та же цель — no-op
  t.tickAnimations(at: 1)
  #expect(t.paint[Int(n)].fill == .white && !t.isAnimating)                          // закончилась по старому графику
  t.setPaint(n, PaintProps(fill: .black), animation: .linear(duration: 1), time: 2)
  t.tickAnimations(at: 2.5)
  #expect(t.paint[Int(n)].fill == gray)
  t.setPaint(n, PaintProps(fill: RGBA(r: 1, g: 0, b: 0)), animation: .linear(duration: 1), time: 2.5)   // новая цель
  t.tickAnimations(at: 3)
  #expect(t.paint[Int(n)].fill == RGBA(r: 0.75, g: 0.25, b: 0.25))                 // от серого, а не от чёрного
}

@Test func writeWithoutAnimationCancelsAndKeepsOtherFields() {
  var (t, _, n) = scene()
  t.setPaint(n, PaintProps(fill: .white, opacity: 0.5), animation: .linear(duration: 1), time: 0)
  t.setPaint(n, PaintProps(fill: RGBA(r: 1, g: 0, b: 0), opacity: 0.5, hitID: 3, hitMask: .tap))
  #expect(t.paint[Int(n)].fill == RGBA(r: 1, g: 0, b: 0) && t.paint[Int(n)].hitID == 3)
  #expect(t.animations.count == 1 && t.modelPaint(n).opacity == 0.5)                 // opacity ещё едет
  t.tickAnimations(at: 1)
  #expect(!t.isAnimating && t.paint[Int(n)] == PaintProps(fill: RGBA(r: 1, g: 0, b: 0), opacity: 0.5, hitID: 3, hitMask: .tap))
}

@Test func layoutAnimationMarksLayoutOnTick() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let f = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 10), maxSize: SIMD2(10, 10)))
  t.appendChild(f, to: root)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setLayout(f, LayoutProps(minSize: SIMD2(50, 10), maxSize: SIMD2(50, 10)), animation: .linear(duration: 1), time: 0)
  #expect(t.layoutProps[Int(f)].minSize.x == 10)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  #expect(!t.isDirty(root))
  t.tickAnimations(at: 0.5)
  #expect(t.layoutProps[Int(f)].minSize == SIMD2(30, 10) && t.isDirty(root))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  #expect(t.frames[Int(f)].size == SIMD2(30, 10))
}

/// Меняется ∞-компонента — анимации нет, значение сразу. Меняется конечная при равных ∞ — едет, ∞ не портится.
@Test func infiniteComponentsJumpOrPassThrough() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let f = t.makeNode(.frame)
  t.appendChild(f, to: root)
  t.setLayout(f, LayoutProps(maxSize: SIMD2(50, .infinity)), animation: .linear(duration: 1), time: 0)
  #expect(t.layoutProps[Int(f)].maxSize.x == 50 && !t.isAnimating)
  t.setLayout(f, LayoutProps(maxSize: SIMD2(150, .infinity)), animation: .linear(duration: 1), time: 0)
  t.tickAnimations(at: 0.5)
  #expect(t.layoutProps[Int(f)].maxSize == SIMD2(100, .infinity))
}

@Test func freeingNodeDropsItsAnimations() {
  var (t, root, n) = scene()
  t.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  t.removeSubtree(n)
  #expect(!t.isAnimating)
  let m = t.makeNode(.rect, paint: PaintProps(fill: .black))                          // тот же слот
  t.appendChild(m, to: root)
  #expect(m == n && !t.nodes[Int(m)].flags.contains(.animating) && t.offsets[Int(m)] == .zero)
  t.tickAnimations(at: 0.5)
  #expect(t.paint[Int(m)].fill == .black)
}

@Test func offsetSetterAndAnimation() {
  var (t, root, n) = scene()
  let g = t.paintGeneration
  t.setOffset(n, SIMD2(10, 0))
  #expect(t.offsets[Int(n)] == SIMD2(10, 0) && t.paintGeneration == g + 1 && !t.isDirty(root))
  t.setOffset(n, SIMD2(30, 0), animation: .linear(duration: 1), time: 0)
  #expect(t.offsets[Int(n)] == SIMD2(10, 0) && t.modelOffset(n) == SIMD2(30, 0))
  t.tickAnimations(at: 0.5)
  #expect(t.offsets[Int(n)] == SIMD2(20, 0) && !t.isDirty(root))
}

/// Перенаправление пружины сохраняет скорость: сразу после смены цели значение ещё продолжает двигаться вперёд.
@Test func springRetargetKeepsVelocity() {
  var (t, _, n) = scene()
  let s = Animation.spring(response: 0.5, dampingFraction: 1)
  t.setOffset(n, SIMD2(100, 0), animation: s, time: 0)
  t.tickAnimations(at: 0.1)
  let x = t.offsets[Int(n)].x
  #expect(x > 0 && x < 100)
  t.setOffset(n, .zero, animation: s, time: 0.1)
  t.tickAnimations(at: 0.11)
  #expect(t.offsets[Int(n)].x > x)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`animation:`/`time:` у сеттеров, `setOffset`, `offsets`, `tickAnimations`, `NodeFlags.animating` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/RenderTree.swift`:

- В `NodeFlags` после `laidOut`:

```swift
  /// У ноды есть записи в AnimationTable: presentation в массивах ≠ модели (решение 1). Сеттеры без этого флага и без
  /// анимации идут прежним быстрым путём.
  public static let animating          = NodeFlags(rawValue: 8)
```

- Хранимые свойства рядом с `paintGeneration`:

```swift
  /// Смещение ноды и её поддерева (решение 3): не влияет на layout, SnapshotBuilder сдвигает frame. По ноде.
  public internal(set) var offsets: ContiguousArray<SIMD2<Float>> = []
  /// Идущие анимации (решение 1): цели и параметры; presentation — в самих массивах дерева.
  public internal(set) var animations = AnimationTable()
```

- В `makeNode`: в ветке переиспользования слота добавить `offsets[i] = .zero`, в ветке append — `offsets.append(.zero)`.
- В `free(_:)` перед `nodes[n] = Node(kind: .free, flags: [])`:

```swift
    if nodes[n].flags.contains(.animating) { animations.removeAll(node: i) }
```

- `setLayout` и `setPaint` заменить, `setOffset` добавить:

```swift
  /// Пишет только если изменилось относительно модели (презентация с целями идущих анимаций, решение 1): равные props
  /// не делают ноду грязной, та же цель не перезапускает анимацию. animation != nil — изменённые свойства едут от
  /// текущего presentation (анимации в tickAnimations), nil — пишутся сразу, идущие анимации изменённых свойств снимаются.
  public mutating func setLayout(_ i: Int32, _ p: LayoutProps, animation: Animation? = nil, time: Double = 0) {
    let n = Int(i)
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard layoutProps[n] != p else { return }
      layoutProps[n] = p
      markNeedsLayout(i)
      return
    }
    let model = modelLayout(i)
    guard model != p else { return }
    var present = layoutProps[n]
    var k = 0
    while k < AnimatableProperty.layoutCases.count {
      let prop = AnimatableProperty.layoutCases[k]
      k += 1
      let target = prop.get(p)
      guard target != prop.get(model) else { continue }
      if let animation, animations.start(i, prop, current: prop.get(present), to: target, animation: animation, time: time) {
        nodes[n].flags.insert(.animating)
      } else {
        animations.cancel(i, prop)
        prop.set(&present, target)
      }
    }
    layoutProps[n] = present
    refreshAnimatingFlag(i)
    markNeedsLayout(i)
  }

  /// Paint не трогает layout-флаги: Scene пересобирает snapshot по paintGeneration. Сравнение и анимация — как у
  /// setLayout; неанимируемые поля (gradientAxis, clipsChildren, hitID, hitMask) пишутся сразу (решение 2).
  public mutating func setPaint(_ i: Int32, _ p: PaintProps, animation: Animation? = nil, time: Double = 0) {
    let n = Int(i)
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard paint[n] != p else { return }
      paint[n] = p
      paintGeneration &+= 1
      return
    }
    let model = modelPaint(i)
    guard model != p else { return }
    var present = paint[n]
    var k = 0
    while k < AnimatableProperty.paintCases.count {
      let prop = AnimatableProperty.paintCases[k]
      k += 1
      let target = prop.get(p)
      guard target != prop.get(model) else { continue }
      if let animation, animations.start(i, prop, current: prop.get(present), to: target, animation: animation, time: time) {
        nodes[n].flags.insert(.animating)
      } else {
        animations.cancel(i, prop)
        prop.set(&present, target)
      }
    }
    present.gradientAxis = p.gradientAxis
    present.clipsChildren = p.clipsChildren
    present.hitID = p.hitID
    present.hitMask = p.hitMask
    paint[n] = present
    refreshAnimatingFlag(i)
    paintGeneration &+= 1
  }

  /// Смещение ноды (решение 3): layout не трогает, snapshot пересобирается по paintGeneration.
  public mutating func setOffset(_ i: Int32, _ o: SIMD2<Float>, animation: Animation? = nil, time: Double = 0) {
    let n = Int(i)
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard offsets[n] != o else { return }
      offsets[n] = o
      paintGeneration &+= 1
      return
    }
    guard modelOffset(i) != o else { return }
    let target = SIMD4<Float>(o.x, o.y, 0, 0)
    if let animation, animations.start(i, .offset, current: present(i, .offset), to: target, animation: animation, time: time) {
      nodes[n].flags.insert(.animating)
    } else {
      animations.cancel(i, .offset)
      offsets[n] = o
    }
    refreshAnimatingFlag(i)
    paintGeneration &+= 1
  }
```

`Sources/Blink/Tree/AnimationTable.swift`:

```swift
/// Идущие анимации (спек §9, решение 1): одна запись на (нода, свойство). Живёт в RenderTree, как textCache:
/// освобождение ноды снимает её записи, tick — функция (дерево, время) → presentation в массивах дерева.
public struct AnimationTable: Sendable {
  struct Entry: Sendable {
    var node: Int32
    var property: AnimatableProperty
    var from: SIMD4<Float>
    var to: SIMD4<Float>
    var velocity: SIMD4<Float>
    var start: Double
    var animation: Animation
  }

  private(set) var entries: ContiguousArray<Entry> = []
  /// (нода, свойство) → индекс в entries. Удаление — перенос последней записи на место удалённой.
  private var index: [UInt32: Int32] = [:]

  public init() {}

  public var count: Int { entries.count }
  public var isEmpty: Bool { entries.isEmpty }

  private static func key(_ node: Int32, _ p: AnimatableProperty) -> UInt32 {
    UInt32(bitPattern: node) << 5 | UInt32(p.rawValue)
  }

  /// Цель идущей анимации свойства ноды или nil.
  func target(_ node: Int32, _ p: AnimatableProperty) -> SIMD4<Float>? {
    guard let i = index[Self.key(node, p)] else { return nil }
    return entries[Int(i)].to
  }

  /// Осталась ли у ноды хоть одна анимация (16 поисков: зовётся, только когда запись снимается).
  func hasAny(_ node: Int32) -> Bool {
    var r: UInt8 = 0
    while r < AnimatableProperty.count {
      if index[Self.key(node, AnimatableProperty(rawValue: r)!)] != nil { return true }
      r += 1
    }
    return false
  }

  /// Новая анимация или перенаправление идущей (решение 4): старт из current (presentation) в момент time; у
  /// перенаправленной — со скоростью, которую прежняя имела в этот момент. false — меняется не-конечная компонента
  /// (например, ∞ → 50 в maxSize): анимировать нечего, вызывающий пишет значение сразу.
  mutating func start(_ node: Int32, _ p: AnimatableProperty, current: SIMD4<Float>, to: SIMD4<Float>,
                      animation: Animation, time: Double) -> Bool {
    let finite = ((current - current) .== .zero) .& ((to - to) .== .zero)   // x − x = 0 только у конечных
    if any((current .!= to) .& .!finite) { return false }
    let k = Self.key(node, p)
    if let i = index[k] {
      let e = entries[Int(i)]
      let v0 = e.animation.velocity(from: e.from, to: e.to, velocity: e.velocity, at: time - e.start)
      entries[Int(i)] = Entry(node: node, property: p, from: current, to: to, velocity: v0, start: time, animation: animation)
    } else {
      index[k] = Int32(entries.count)
      entries.append(Entry(node: node, property: p, from: current, to: to, velocity: .zero, start: time, animation: animation))
    }
    return true
  }

  mutating func cancel(_ node: Int32, _ p: AnimatableProperty) {
    guard let i = index[Self.key(node, p)] else { return }
    removeEntry(at: Int(i))
  }

  mutating func removeAll(node: Int32) {
    var r: UInt8 = 0
    while r < AnimatableProperty.count {
      cancel(node, AnimatableProperty(rawValue: r)!)
      r += 1
    }
  }

  /// Снять запись i: на её место — последняя, её индекс правится. Без аллокаций.
  mutating func removeEntry(at i: Int) {
    let e = entries[i]
    index.removeValue(forKey: Self.key(e.node, e.property))
    let last = entries.count - 1
    if i != last {
      entries[i] = entries[last]
      index[Self.key(entries[i].node, entries[i].property)] = Int32(i)
    }
    entries.removeLast()
  }
}

extension RenderTree {
  public var isAnimating: Bool { !animations.isEmpty }

  /// Tick (спек §9, решение 5): presentation всех идущих анимаций на момент time → в массивы дерева. Paint и смещение —
  /// paintGeneration, layout-свойства — markNeedsLayout. Закончившиеся пишут ровно цель и уходят из таблицы.
  /// Функция (таблица, время): другого состояния не читает. Без аллокаций.
  public mutating func tickAnimations(at time: Double) {
    var i = 0
    var paintChanged = false
    while i < animations.entries.count {
      let e = animations.entries[i]
      let t = time - e.start
      let done = e.animation.isSettled(from: e.from, to: e.to, velocity: e.velocity, at: t)
      write(e.node, e.property, done ? e.to : e.animation.value(from: e.from, to: e.to, velocity: e.velocity, at: t))
      if e.property.isLayout { markNeedsLayout(e.node) } else { paintChanged = true }
      if done {
        animations.removeEntry(at: i)
        refreshAnimatingFlag(e.node)
      } else {
        i += 1
      }
    }
    if paintChanged { paintGeneration &+= 1 }
  }

  /// Модель paint: presentation, где у анимируемых свойств — цели (решение 1).
  public func modelPaint(_ i: Int32) -> PaintProps {
    var m = paint[Int(i)]
    guard nodes[Int(i)].flags.contains(.animating) else { return m }
    var k = 0
    while k < AnimatableProperty.paintCases.count {
      let prop = AnimatableProperty.paintCases[k]
      k += 1
      if let t = animations.target(i, prop) { prop.set(&m, t) }
    }
    return m
  }

  public func modelLayout(_ i: Int32) -> LayoutProps {
    var m = layoutProps[Int(i)]
    guard nodes[Int(i)].flags.contains(.animating) else { return m }
    var k = 0
    while k < AnimatableProperty.layoutCases.count {
      let prop = AnimatableProperty.layoutCases[k]
      k += 1
      if let t = animations.target(i, prop) { prop.set(&m, t) }
    }
    return m
  }

  public func modelOffset(_ i: Int32) -> SIMD2<Float> {
    guard nodes[Int(i)].flags.contains(.animating), let t = animations.target(i, .offset) else { return offsets[Int(i)] }
    return SIMD2(t.x, t.y)
  }

  func present(_ i: Int32, _ p: AnimatableProperty) -> SIMD4<Float> {
    if p == .offset {
      let o = offsets[Int(i)]
      return SIMD4(o.x, o.y, 0, 0)
    }
    return p.isLayout ? p.get(layoutProps[Int(i)]) : p.get(paint[Int(i)])
  }

  mutating func write(_ i: Int32, _ p: AnimatableProperty, _ v: SIMD4<Float>) {
    let n = Int(i)
    if p == .offset { offsets[n] = SIMD2(v.x, v.y) }
    else if p.isLayout { p.set(&layoutProps[n], v) }
    else { p.set(&paint[n], v) }
  }

  /// Флаг animating снимается, когда у ноды не осталось записей.
  mutating func refreshAnimatingFlag(_ i: Int32) {
    if nodes[Int(i)].flags.contains(.animating), !animations.hasAny(i) { nodes[Int(i)].flags.remove(.animating) }
  }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `AnimationTableTests`; прежние (`RenderTreeTests`, `SceneTests`, бенчмарки с `testSceneCommitZeroMalloc`) без изменений.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/AnimationTable.swift Sources/Blink/Tree/RenderTree.swift Tests/BlinkTests/AnimationTableTests.swift
git commit -m "feat: AnimationTable — цели анимаций, presentation в дереве, tick; смещение ноды" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 3: Смещение ноды в snapshot'е

**Files:**
- Modify: `Sources/Blink/Tree/FrameSnapshot.swift` (`SnapshotBuilder.visit`)
- Test: `Tests/BlinkTests/SnapshotOffsetTests.swift`

**Interfaces:**
- Consumes (Task 2): `RenderTree.offsets`, `RenderTree.setOffset`.
- Produces: frame ноды в snapshot'е = frame из layout + origin родителя + `offsets[n]`; поддерево сдвигается вместе с ней (дети считаются от сдвинутого origin), hit-op'ы и culling — по сдвинутому frame.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/SnapshotOffsetTests.swift`:

```swift
import Testing
@testable import Blink

/// Группа (zstack) с квадратом 20×20 внутри; у квадрата — цель тапа.
private func tree() -> (RenderTree, root: Int32, group: Int32, square: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let g = t.makeNode(.zstack)
  let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 20), maxSize: SIMD2(20, 20)),
                     paint: PaintProps(fill: .white, hitID: 4, hitMask: .tap))
  t.appendChild(g, to: root); t.appendChild(r, to: g)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, g, r)
}

@Test func offsetMovesNodeAndSubtreeWithoutLayout() {
  var (t, root, g, _) = tree()
  t.setOffset(g, SIMD2(30, 40))
  #expect(!t.isDirty(root))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.filter { $0.kind == .rect }.map(\.frame) == [Rect(x: 30, y: 40, width: 20, height: 20)])
  #expect(snap.ops.filter { $0.kind == .hit }.map(\.frame) == [Rect(x: 30, y: 40, width: 20, height: 20)])
  #expect(HitTester.hit(snap, at: SIMD2(35, 45), mask: .tap) == 4)
  #expect(HitTester.hit(snap, at: SIMD2(5, 5), mask: .tap) == nil)
}

@Test func offsetParticipatesInCulling() {
  var (t, root, _, r) = tree()
  t.setOffset(r, SIMD2(200, 0))                                   // за правым краем viewport
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  #expect(snap.ops.isEmpty)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — `offsetMovesNodeAndSubtreeWithoutLayout` и `offsetParticipatesInCulling` (смещение пока не учитывается).

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/FrameSnapshot.swift`, в `SnapshotBuilder.visit` строку

```swift
    let frame = tree.frames[n].offset(by: origin)
```

заменить на

```swift
    // Смещение ноды (решение 3 плана 6): сдвигает её frame и через origin детей — всё поддерево; layout его не видит.
    let frame = tree.frames[n].offset(by: origin + tree.offsets[n])
```

и дополнить doc-комментарий `build`: «Смещение ноды (`RenderTree.offsets`) сдвигает её frame и поддерево».

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты (смещения по умолчанию нулевые, прежние snapshot-тесты не меняются).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/FrameSnapshot.swift Tests/BlinkTests/SnapshotOffsetTests.swift
git commit -m "feat: смещение ноды сдвигает её и поддерево в snapshot'е" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 4: `Scene` — tick в commit, часы, кадры по vsync; стадия `animate`

**Files:**
- Modify: `Sources/Blink/Diagnostics/FrameStats.swift` (`Stage.animate`)
- Modify: `Sources/Blink/Diagnostics/Signposts.swift` (имя стадии)
- Modify: `Sources/Blink/Render/FrameSource.swift` (`FrameContext.nextFrameTime`)
- Modify: `Sources/Blink/Render/FrameLoop.swift` (время показа следующего кадра)
- Modify: `Sources/Blink/Render/SnapshotSource.swift` (`onFrame`, `setAnimating`)
- Modify: `Sources/Blink/Tree/Scene.swift` (`clock`, `vsync`, tick в `commit`)
- Test: `Tests/BlinkTests/SceneAnimationTests.swift`

**Interfaces:**
- Consumes (Tasks 1–2): `RenderTree.isAnimating`, `tickAnimations(at:)`, `setPaint(_:_:animation:time:)`.
- Produces:
  - `FrameStats.Stage.animate` (последний case: build, layout, snapshot, encode, present, animate)
  - `FrameContext.nextFrameTime: Double` (init-параметр `nextFrameTime: Double = 0`, последний)
  - `SnapshotSource.onFrame(_ f: (@Sendable (Double) -> Void)?)` (public), `SnapshotSource.setAnimating(_ on: Bool)` (internal)
  - `Scene.clock: @UIActor () -> Double` (public var, по умолчанию `CACurrentMediaTime()`), `Scene.vsync(_ t: Double)` (internal nonisolated)
  - `Scene.commit()`: в начале — `now = frameTime ?? clock()`, `tickAnimations(at: now)` под стадией `.animate`; на выходе (defer) — `source.setAnimating(tree.isAnimating)`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/SceneAnimationTests.swift`:

```swift
import Testing
import Synchronization
@testable import Blink

private final class Times: Sendable {
  private let value = Mutex<[Double]>([])
  func add(_ t: Double) { value.withLock { $0.append(t) } }
  var all: [Double] { value.withLock { $0 } }
}

/// Полоса 100×10 с чёрной заливкой под корнем сцены.
@UIActor private func bar(_ scene: Scene) -> Int32 {
  let n = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 10), maxSize: SIMD2(100, 10)),
                              paint: PaintProps(fill: .black))
  scene.tree.appendChild(n, to: scene.root)
  return n
}

/// Часы, которые двигает тест (класс, а не захваченная var: UIActor-замыкание в Swift 6 — Sendable).
@UIActor private final class Clock { var now = 0.0 }

@Test @UIActor func commitTicksAnimationsOnSceneClock() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let clock = Clock()
  clock.now = 100
  scene.clock = { clock.now }
  let n = bar(scene)
  scene.commit()
  scene.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: clock.now)
  clock.now = 100.5
  #expect(scene.commit())
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0))
  #expect(abs(frame.rects[0].color0.x - 0.5) < 1e-4)
  clock.now = 101
  #expect(scene.commit() && !scene.tree.isAnimating)
  #expect(scene.stats.average(.animate) > 0)
  #expect(!scene.commit())
}

@Test func sourceAsksForFramesOnlyWhileAnimating() {
  let source = SnapshotSource()
  let times = Times()
  source.onFrame { times.add($0) }
  var frame = FrameBatches()
  _ = source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 5))
  source.setAnimating(true)
  _ = source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 7))
  source.setAnimating(false)
  _ = source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 9))
  #expect(times.all == [7])
}

/// render thread (nextFrame) просит кадр на время показа следующего кадра — commit на UIActor считает анимацию на него.
@Test @UIActor func animationFramesAreDrivenByVsyncTime() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { 0 }
  let n = bar(scene)
  scene.commit()
  scene.tree.setPaint(n, PaintProps(fill: .white), animation: .linear(duration: 1), time: 0)
  scene.commit()                                                    // t = 0: ещё чёрный, source просит кадры
  var frame = FrameBatches()
  _ = scene.source.nextFrame(into: &frame, context: FrameContext(targetTime: 0, nextFrameTime: 0.25))
  var r: Float = 0
  for _ in 0..<200 where r == 0 {
    try? await Task.sleep(for: .milliseconds(5))
    r = scene.tree.paint[Int(n)].fill.r
  }
  #expect(abs(r - 0.25) < 1e-4)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`Scene.clock`, `.animate`, `nextFrameTime`, `onFrame`, `setAnimating` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Diagnostics/FrameStats.swift`: `public enum Stage: Int, CaseIterable, Sendable { case build, layout, snapshot, encode, present, animate }`.

`Sources/Blink/Diagnostics/Signposts.swift`, в `name(_:)`: `case .animate: "animate"`.

`Sources/Blink/Render/FrameSource.swift` — в `FrameContext` поле и параметр init (последний, со значением по умолчанию):

```swift
  /// Когда покажут кадр, который UIActor соберёт в ответ на этот vsync (время показа этого + период, шкала
  /// CACurrentMediaTime). Под него Scene считает анимации (решение 6 плана 6); 0 — неизвестно (headless).
  public var nextFrameTime: Double
```

`init(targetTime: Double, scale: Float = 1, glyphs: GlyphAtlas? = nil, images: ImageStore? = nil, loop: UInt64 = 0, nextFrameTime: Double = 0)` с присваиванием `self.nextFrameTime = nextFrameTime`.

`Sources/Blink/Render/FrameLoop.swift` — хранимые свойства рядом с `frame`:

```swift
  /// Время показа прошлого кадра и оценка периода (только render thread): время показа следующего кадра уходит в
  /// FrameContext.nextFrameTime — под него UIActor считает анимации (решение 6 плана 6).
  private var lastPresentation: Double = 0
  private var frameInterval: Double = 1.0 / 120
```

в начале `metalDisplayLink(_:needsUpdate:)` вместо создания `context`:

```swift
    let presentation = update.targetPresentationTimestamp
    let d = presentation - lastPresentation
    if lastPresentation > 0, d > 0.002, d < 0.1 { frameInterval += (d - frameInterval) * 0.2 }
    lastPresentation = presentation
    let context = FrameContext(targetTime: update.targetTimestamp, scale: contentsScale, glyphs: renderer.glyphs,
                               images: renderer.images, loop: loopID, nextFrameTime: presentation + frameInterval)
```

`Sources/Blink/Render/SnapshotSource.swift` — хранимые свойства и методы:

```swift
  /// Анимации (решение 6 плана 6): пока сцена анимирует, render thread на каждом nextFrame зовёт onFrame со временем
  /// показа следующего кадра, и UIActor пересобирает snapshot под него. Флаг — Atomic: читается каждый vsync без замка.
  private let animating = Atomic<Bool>(false)
  private let frameHook = Mutex<(@Sendable (Double) -> Void)?>(nil)

  /// Кого звать на vsync, пока setAnimating(true): Scene ставит себя в init.
  public func onFrame(_ f: (@Sendable (Double) -> Void)?) { frameHook.withLock { $0 = f } }

  /// UIActor (Scene.commit): идут ли анимации.
  func setAnimating(_ on: Bool) { animating.store(on, ordering: .relaxed) }
```

и первой строкой `nextFrame(into:context:)`:

```swift
    if animating.load(ordering: .relaxed), let f = frameHook.withLock({ $0 }) { f(context.nextFrameTime) }
```

`Sources/Blink/Tree/Scene.swift`:

- `import QuartzCore` рядом с `import Synchronization`.
- Хранимые свойства:

```swift
  /// Часы анимаций в секундах на шкале CACurrentMediaTime — той же, что у CAMetalDisplayLink (решение 6 плана 6).
  /// Тесты подставляют свои.
  public var clock: @UIActor () -> Double = { CACurrentMediaTime() }
  /// Время показа кадра, под который vsync попросил этот commit; nil — commit не от vsync, время — clock().
  private var frameTime: Double?
  /// Последнее время vsync (биты Double) и флаг «Task с commit'ом по vsync уже заведён» — как у scrollDidChange.
  private nonisolated let vsyncTime = Atomic<UInt64>(0)
  private nonisolated let frameCommitPending = Atomic<Bool>(false)
```

- В конце `init` (после `self.viewport = viewport`):

```swift
    source.onFrame { [weak self] t in self?.vsync(t) }
```

- Новый метод:

```swift
  /// Render thread (SnapshotSource.onFrame), пока идут анимации: пересобрать snapshot под время показа следующего кадра.
  /// Коалесцируется: пока Task не начался, новые не заводятся, а время берётся последнее.
  nonisolated func vsync(_ t: Double) {
    vsyncTime.store(t.bitPattern, ordering: .relaxed)
    guard !frameCommitPending.exchange(true, ordering: .acquiringAndReleasing) else { return }
    Task { @UIActor [self] in
      frameCommitPending.store(false, ordering: .releasing)
      frameTime = Double(bitPattern: vsyncTime.load(ordering: .relaxed))
      commit()
    }
  }
```

- `commit()`: первые строки тела (до `syncScrolls()`) заменить на:

```swift
    defer { source.setAnimating(tree.isAnimating) }   // пока анимации идут, render thread просит кадры (решение 6 плана 6)
    let now = frameTime ?? clock()
    frameTime = nil
    syncScrolls()
    // Tick до пересборки и layout (решение 5 плана 6): layout должен увидеть анимированные layout-свойства, а пересборка
    // этого прохода — перенаправлять анимации от свежего presentation.
    if tree.isAnimating { measure(.animate) { tree.tickAnimations(at: now) } }
```

Остальное тело `commit()` не меняется (`now` понадобится Task 5).

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `SceneAnimationTests`; `TreeBenchmark.testSceneCommitZeroMalloc` (тихий commit — 0 malloc) без изменений.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Diagnostics/FrameStats.swift Sources/Blink/Diagnostics/Signposts.swift Sources/Blink/Render/FrameSource.swift Sources/Blink/Render/FrameLoop.swift Sources/Blink/Render/SnapshotSource.swift Sources/Blink/Tree/Scene.swift Tests/BlinkTests/SceneAnimationTests.swift
git commit -m "feat: tick анимаций в Scene.commit, кадры по vsync render thread'а, стадия animate" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 5: `withAnimation`, транзакции, анимированная реконсиляция, `.offset`

**Files:**
- Create: `Sources/Blink/View/Transaction.swift`
- Modify: `Sources/Blink/View/Reconciler.swift` (`animation`, `time`, `transactions`, `rebuildElement`, `setPaint/setLayout` с `created`; `rebuildDirty`, `descendDirty`, `leaf`, `container`, `text`)
- Modify: `Sources/Blink/View/Gestures.swift` (`_GestureModifier._reconcile` пишет paint через `r.setPaint(..., created:)`)
- Modify: `Sources/Blink/View/Modifiers.swift` (`_OffsetModifier`, `offset(x:y:)`)
- Modify: `Sources/Blink/Tree/Scene.swift` (`transactions`, `withReconciler(time:animation:_:)`, `setContent`, `invalidate`, `invalidate(element:)`, вызов пересборки в `commit`)
- Test: `Tests/BlinkTests/AnimationViewTests.swift`

**Interfaces:**
- Consumes (Tasks 1–4): `Animation`, `RenderTree.setPaint/setLayout/setOffset(_:_:animation:time:)`, `RenderTree.isAnimating/offsets`, `Scene.clock`, `Scene.animationStartTime()`, `now` в `Scene.commit()` (монотонное: `max(frameTime ?? clock(), lastTick)`).
- Produces:
  - `enum Transaction { static var animation: Animation? }` (UIActor; public get, internal set), `func withAnimation<Result>(_ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result` (UIActor, `@discardableResult`)
  - `Reconciler.animation: Animation?`, `Reconciler.time: Double`, `Reconciler.transactions: [Int32: Animation]`, `Reconciler.rebuildElement(_:)`, `Reconciler.setPaint(_:_:created:)`, `Reconciler.setLayout(_:_:created:)`
  - `View.offset(x: Float = 0, y: Float = 0) -> _OffsetModifier<Self>`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/AnimationViewTests.swift`:

```swift
import Testing
@testable import Blink

private let gray = RGBA(r: 0.5, g: 0.5, b: 0.5)

/// Часы, которые двигает тест (класс, а не захваченная var: UIActor-замыкание в Swift 6 — Sendable).
@UIActor private final class Clock { var now = 0.0 }

private struct Swatch: View {
  @State fileprivate var on = false
  var body: some View { Rectangle(fill: on ? .white : .black).frame(width: on ? 80 : 40, height: 20) }
}

private struct Mover: View {
  var x: Float
  var body: some View { Rectangle(fill: .white).frame(width: 10, height: 10).offset(x: x) }
}

private struct Appear: View {
  var show: Bool
  var body: some View { VStack { if show { Rectangle(fill: .white).frame(height: 10) } } }
}

@UIActor private func scene<V: View>(_ v: V, _ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(v)
  s.commit()
  return s
}

@Test @UIActor func withAnimationAnimatesStateChangeOfExistingNodes() {
  let clock = Clock(), swatch = Swatch()
  let s = scene(swatch, clock)
  let frame = s.tree.children(of: s.root)[0], rect = s.tree.children(of: frame)[0]
  withAnimation(.linear(duration: 1)) { swatch.on = true }         // запись через общий StateBox → invalidate
  s.commit()                                                        // пересборка в t = 0: анимации стартовали
  #expect(s.tree.paint[Int(rect)].fill == .black && s.tree.isAnimating)
  clock.now = 0.5
  s.commit()
  #expect(s.tree.paint[Int(rect)].fill == gray && s.tree.frames[Int(frame)].size == SIMD2(60, 20))
  clock.now = 1
  s.commit()
  #expect(s.tree.paint[Int(rect)].fill == .white && s.tree.frames[Int(frame)].size == SIMD2(80, 20))
  #expect(!s.tree.isAnimating)
}

@Test @UIActor func changeWithoutAnimationJumps() {
  let swatch = Swatch()
  let s = scene(swatch, Clock())
  let rect = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  swatch.on = true
  s.commit()
  #expect(s.tree.paint[Int(rect)].fill == .white && !s.tree.isAnimating)
}

@Test @UIActor func withAnimationNilInsideDisablesAnimation() {
  let swatch = Swatch()
  let s = scene(swatch, Clock())
  let rect = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  withAnimation(.linear(duration: 1)) { withAnimation(nil) { swatch.on = true } }
  #expect(Transaction.animation == nil)
  s.commit()
  #expect(s.tree.paint[Int(rect)].fill == .white && !s.tree.isAnimating)
}

@Test @UIActor func setContentUnderWithAnimationAnimatesOffset() {
  let clock = Clock()
  let s = scene(Mover(x: 0), clock)
  let group = s.tree.children(of: s.root)[0]
  func rectX() -> Float {
    var snap = FrameSnapshot()
    SnapshotBuilder.build(s.tree, root: s.root, viewport: s.viewport, into: &snap)
    return snap.ops.first { $0.kind == .rect }!.frame.origin.x
  }
  let x0 = rectX()                                                  // выравнивание корня — не забота теста
  withAnimation(.linear(duration: 1)) { s.setContent(Mover(x: 100)) }
  clock.now = 0.5
  s.commit()
  #expect(s.tree.offsets[Int(group)] == SIMD2(50, 0))
  #expect(rectX() == x0 + 50)
}

@Test @UIActor func newNodesAppearWithoutAnimation() {
  let s = scene(Appear(show: false), Clock())
  withAnimation(.linear(duration: 1)) { s.setContent(Appear(show: true)) }
  #expect(!s.tree.isAnimating)
  let vstack = s.tree.children(of: s.root)[0]
  let rect = s.tree.children(of: s.tree.children(of: vstack)[0])[0]
  #expect(s.tree.paint[Int(rect)].fill == .white)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`withAnimation`, `Transaction`, `offset(x:)` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/View/Transaction.swift`:

```swift
/// Анимация текущей транзакции (спек §9, решение 7): её ставит withAnimation на время body. UIActor-изолирована.
@UIActor public enum Transaction {
  public internal(set) static var animation: Animation?
}

/// Изменения @State (и setContent) внутри body анимируются: ближайшая пересборка ведёт изменённые анимируемые
/// свойства существовавших нод к новым значениям с этой анимацией. nil — явно без анимации (внутри внешнего
/// withAnimation).
@UIActor @discardableResult
public func withAnimation<Result>(_ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
  let saved = Transaction.animation
  Transaction.animation = animation
  defer { Transaction.animation = saved }
  return try body()
}
```

`Sources/Blink/View/Reconciler.swift`:

- Хранимые свойства рядом с `envChanged`:

```swift
  /// Анимация текущей транзакции (решение 7 плана 6): изменения анимируемых свойств существующих нод едут к новым
  /// значениям; новые ноды появляются сразу. nil — без анимации.
  var animation: Animation?
  /// Время старта анимаций этого прохода (часы Scene).
  var time: Double = 0
  /// Анимации транзакций по элементам (Scene.invalidate внутри withAnimation): пересборка элемента — под своей.
  var transactions: [Int32: Animation] = [:]
```

- Новые методы (раздел «Примитивы»):

```swift
  /// Пересобрать элемент через его бокс под анимацией его транзакции, если она была; вложенные — под ней же.
  mutating func rebuildElement(_ e: Int32) {
    let saved = animation
    if let a = transactions[e] { animation = a }
    store.boxes[Int(e)]!.rebuild(&self, element: e)
    animation = saved
  }

  /// Props ноды: у только что созданной — сразу (появляется в конечном виде), у существующей — под анимацией прохода.
  mutating func setPaint(_ n: Int32, _ p: PaintProps, created: Bool) {
    tree.setPaint(n, p, animation: created ? nil : animation, time: time)
  }

  mutating func setLayout(_ n: Int32, _ l: LayoutProps, created: Bool) {
    tree.setLayout(n, l, animation: created ? nil : animation, time: time)
  }
```

- В `rebuildDirty()` вызов `store.boxes[Int(rootElement)]!.rebuild(&self, element: rootElement)` заменить на `rebuildElement(rootElement)`; в `descendDirty(_:)` вызов `store.boxes[Int(c)]!.rebuild(&self, element: c)` — на `rebuildElement(c)`.
- `leaf`, `container`, `text` — брать `created` из `match` и писать props через новые методы:

```swift
  mutating func leaf<V: View>(_: V.Type, kind: NodeKind, layout: LayoutProps? = nil, paint: PaintProps? = nil) {
    let (e, created) = match(V.self, node: kind) { nil }
    let n = store.elements[Int(e)].node
    if let layout { setLayout(n, layout, created: created) }
    if let paint { setPaint(n, paint, created: created) }
    place(n)
    finish(e)
  }

  mutating func container<V: View, C: View>(_: V.Type, kind: NodeKind, layout: LayoutProps? = nil, paint: PaintProps? = nil, content: C) {
    let (e, created) = match(V.self, node: kind) { nil }
    let n = store.elements[Int(e)].node
    if let layout { setLayout(n, layout, created: created) }
    if let paint { setPaint(n, paint, created: created) }
    place(n)
    let saved = (parentNode, prevNode)
    parentNode = n; prevNode = RenderTree.none
    children(of: e) { $0.child(content) }
    (parentNode, prevNode) = saved
    finish(e)
  }

  mutating func text<V: View>(_: V.Type, _ props: TextProps, color: RGBA) {
    let (e, created) = match(V.self, node: .text) { nil }
    let n = store.elements[Int(e)].node
    tree.setText(n, props)
    setPaint(n, PaintProps(fill: color), created: created)
    place(n)
    finish(e)
  }
```

(doc-комментарии `leaf`/`container`/`text` сохранить.)

`Sources/Blink/View/Gestures.swift`, в `_GestureModifier._reconcile`: `r.tree.setPaint(n, PaintProps(hitID: box.id, hitMask: view.mask))` → `r.setPaint(n, PaintProps(hitID: box.id, hitMask: view.mask), created: created)`.

`Sources/Blink/View/Modifiers.swift` — после `_GroupModifier`:

```swift
/// Смещение поддерева (решение 3 плана 6): нода .zstack со смещением — layout не трогает, анимируется.
public struct _OffsetModifier<Content: View>: PrimitiveView {
  let offset: SIMD2<Float>
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setOffset(n, view.offset, animation: created ? nil : r.animation, time: r.time)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}
```

и в `extension View`:

```swift
  /// Сдвиг поддерева без влияния на layout (как .offset у SwiftUI); анимируется.
  public func offset(x: Float = 0, y: Float = 0) -> _OffsetModifier<Self> { .init(offset: SIMD2(x, y), content: self) }
```

`Sources/Blink/Tree/Scene.swift`:

- Хранимое свойство:

```swift
  /// Анимации транзакций по элементам (решение 7 плана 6): invalidate внутри withAnimation; забираются ближайшим проходом.
  private var transactions: [Int32: Animation] = [:]
```

- `withReconciler` получает время и анимацию прохода и передаёт реконсилятору транзакции (заменить сигнатуру и начало/конец тела; проверка `pending` в конце — без изменений):

```swift
  /// Забирает elements/tree/transactions в реконсилятор через swap (без COW) и возвращает. time — старт анимаций прохода,
  /// animation — анимация всего прохода (setContent внутри withAnimation).
  private func withReconciler(time: Double, animation: Animation?, _ body: (inout Reconciler) -> Void) {
    // Внутри прохода self.elements/tree пустые: вложенный setContent/commit реконсилировал бы пустой store,
    // а его `committing = false` погасил бы флаг внешнего прохода.
    precondition(!committing, "реентерантная реконсиляция: setContent/commit из body")
    var r = Reconciler(owner: self)
    swap(&r.store, &elements)
    swap(&r.tree, &tree)
    swap(&r.transactions, &transactions)
    r.rootElement = rootElement
    r.rootNode = root
    r.time = time
    r.animation = animation
    committing = true
    body(&r)
    committing = false
    swap(&r.store, &elements)
    swap(&r.tree, &tree)
    swap(&r.transactions, &transactions)
    rootElement = r.rootElement
    // ... блок `if !pending.isEmpty { ... }` без изменений
  }
```

- `setContent`: `measure(.build) { withReconciler(time: animationStartTime(), animation: Transaction.animation) { $0.setRoot(v, under: root) } }` (`animationStartTime()` — из Task 4, fix round: `max(clock(), lastTick)`, время анимаций монотонно).
- `invalidate(_ box:)`: после `elements.markNeedsBuild(box.element)` — `if let a = Transaction.animation { transactions[box.element] = a }`; то же в `invalidate(element:)` после `elements.markNeedsBuild(element)` (с `element`).
- В `commit()` пересборка: `buildTime += timed(.build) { withReconciler(time: now, animation: nil) { $0.rebuildDirty() } }`; сразу после цикла build→layout (перед snapshot) — `transactions.removeAll(keepingCapacity: true)`: проход пересобрал все грязные элементы и забрал их транзакции. Чистим здесь, а не в `withReconciler`: `setContent` может не дойти до грязного элемента (равное значение, поддерево пропущено), и его транзакция должна дожить до commit'а.

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `AnimationViewTests`; прежние тесты реконсиляции, List, жестов и `testSceneCommitZeroMalloc` без изменений.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Transaction.swift Sources/Blink/View/Reconciler.swift Sources/Blink/View/Gestures.swift Sources/Blink/View/Modifiers.swift Sources/Blink/Tree/Scene.swift Tests/BlinkTests/AnimationViewTests.swift
git commit -m "feat: withAnimation — транзакции по элементам, анимированная реконсиляция, модификатор offset" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 6: Коалесцирование drag-событий

> **Исполнено иначе (ruling R8):** слот на одно событие ниже терял порядок между жестами — задача первого `dragChanged` забирала событие следующего жеста. В коде — очередь `gestureInbox` под `Mutex` с одним разборщиком (решение 8). Код задачи ниже оставлен как история.

**Files:**
- Modify: `Sources/Blink/Tree/Scene.swift` (`pendingDrag`, `dispatch`, `flushDrag`)
- Test: `Tests/BlinkTests/DragCoalescingTests.swift`

**Interfaces:**
- Consumes: `GestureEvent`, `Scene.handle(_:)` (подпроект 5).
- Produces: `Scene.dispatch(_:)` с прежней сигнатурой: подряд идущие `dragChanged` между ходами UIActor доставляются одним (последним); любое другое событие сперва доставляет ждущий `dragChanged`, порядок событий сохраняется.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/DragCoalescingTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class EventLog { var events: [String] = [] }

private struct Card: View {
  let log: EventLog
  var body: some View {
    Rectangle(fill: .white).frame(width: 50, height: 50)
      .onDrag(changed: { log.events.append("changed \($0.translation.x)") },
              ended: { log.events.append("ended \($0.translation.x)") })
  }
}

@UIActor private func card(_ log: EventLog) -> (Scene, UInt32) {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Card(log: log))
  scene.commit()
  return (scene, scene.source.hitTest(SIMD2(5, 5), mask: .drag)!)
}

private func drag(_ kind: GestureEvent.Kind, _ id: UInt32, _ x: Float) -> GestureEvent {
  GestureEvent(kind: kind, target: id, location: SIMD2(5 + x, 5), translation: SIMD2(x, 0))
}

/// Ждём, пока доставки придут (dispatch прыгает на UIActor задачей), и ещё немного — лишние успели бы тоже.
@UIActor private func settle(_ log: EventLog, count: Int) async {
  for _ in 0..<200 where log.events.count < count { try? await Task.sleep(for: .milliseconds(5)) }
  try? await Task.sleep(for: .milliseconds(20))
}

@Test @UIActor func dragChangedEventsCoalesceToTheLatest() async {
  let log = EventLog()
  let (scene, id) = card(log)
  for k in 1...10 { scene.dispatch(drag(.dragChanged, id, Float(k))) }   // десять событий за один ход UIActor
  scene.dispatch(drag(.dragEnded, id, 15))
  await settle(log, count: 2)
  #expect(log.events == ["changed 10.0", "ended 15.0"])
}

@Test @UIActor func eventsKeepTheirOrderAcrossGestures() async {
  let log = EventLog()
  let (scene, id) = card(log)
  scene.dispatch(drag(.dragChanged, id, 1))
  scene.dispatch(drag(.dragEnded, id, 2))
  scene.dispatch(drag(.dragChanged, id, 3))                              // следующий жест
  await settle(log, count: 3)
  #expect(log.events == ["changed 1.0", "ended 2.0", "changed 3.0"])
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — `dragChangedEventsCoalesceToTheLatest` (приходят все десять `changed`); `eventsKeepTheirOrderAcrossGestures` проходит и на старом коде — это страховка порядка.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Scene.swift` — хранимое свойство рядом с `scrollObserver`:

```swift
  /// Последний недоставленный dragChanged (решение 8 плана 6): main кладёт, UIActor забирает. Пока он лежит, следующий
  /// только заменяет его — одна задача на пачку событий между ходами UIActor, а не задача на каждое.
  private nonisolated let pendingDrag = Mutex<GestureEvent?>(nil)
```

`dispatch` заменить целиком и добавить `flushDrag`:

```swift
  /// С любого потока (host view на main): доставить событие жеста на UIActor. Цель могла исчезнуть, пока событие
  /// шло, — тогда оно теряется. dragChanged коалесцируются (решение 8 плана 6): пальцу важна последняя точка, а
  /// задача на каждое событие копила бы очередь, пока UIActor занят кадром.
  public nonisolated func dispatch(_ e: GestureEvent) {
    if e.kind == .dragChanged {
      let idle = pendingDrag.withLock { slot in
        defer { slot = e }
        return slot == nil
      }
      if idle { Task { @UIActor [self] in flushDrag() } }
      return
    }
    // Ждущий dragChanged забираем здесь же и доставляем первым: порядок changed → ended сохраняется, а следующий
    // жест начинает с пустого слота (его dragChanged заведёт свою задачу уже после этой).
    let prior = pendingDrag.withLock { $0.take() }
    Task { @UIActor [self] in
      if let prior { handle(prior) }
      handle(e)
    }
  }

  /// UIActor: доставить ждущий dragChanged, если его ещё не забрало другое событие.
  private func flushDrag() {
    if let e = pendingDrag.withLock({ $0.take() }) { handle(e) }
  }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `DragCoalescingTests` и прежние `GestureTests`/`HostScrollTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Scene.swift Tests/BlinkTests/DragCoalescingTests.swift
git commit -m "feat: dragChanged коалесцируются до последнего между ходами UIActor" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 7: Бенчмарк «2k анимаций» и replay с анимациями

**Files:**
- Create: `Tests/BlinkBenchmarks/AnimationBenchmark.swift`
- Test: `Tests/BlinkTests/AnimationReplayTests.swift`

**Interfaces:**
- Consumes: `GridScene.build` (TreeBenchmark), `MallocCounter`, `Scene.clock`, `RenderTree.setPaint/setLayout(_:_:animation:time:)`, `RenderTree.animations.entries`, `RenderTree.isAnimating`, `withAnimation`, `.offset(x:y:)`.
- Produces: строки BENCH `anim 2k paint: …` и `anim 200 layout: …`; replay-тест детерминизма.

- [ ] **Step 1: Write the benchmark and the replay test**

`Tests/BlinkBenchmarks/AnimationBenchmark.swift`:

```swift
import XCTest
@testable import Blink

/// Часы сцены, которые двигает бенчмарк (класс: UIActor-замыкание clock — Sendable, var не захватить).
@UIActor private final class BenchClock { var now = 0.0 }

final class AnimationBenchmark: XCTestCase {
  static let viewport = SIMD2<Float>(393, 852)
  static let spring = Animation.spring(response: 4, dampingFraction: 0.3)   // за 300 кадров не оседает

  /// Спек §12: 2k анимаций — у каждой из 2000 ячеек сетки едут fill и opacity (4000 записей). Кадр UIActor = commit:
  /// tick всех записей + snapshot (layout не грязный). Часы — ровно 1/120 с на кадр.
  func testPaintAnimations2k() async {
    let (median, worst, allocs, entries, published) = await Task { @UIActor () -> (Double, Double, Int, Int, Bool) in
      let clock = BenchClock()
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      scene.clock = { clock.now }
      let rows = GridScene.build(into: &scene.tree, root: scene.root, rows: 40, cols: 50)
      scene.commit()
      for h in rows {
        for cell in scene.tree.children(of: h) {
          var p = scene.tree.paint[Int(cell)]
          p.fill = RGBA(r: 1 - p.fill.r, g: 0.2, b: 1 - p.fill.b)
          p.opacity = 0.4
          scene.tree.setPaint(cell, p, animation: Self.spring, time: 0)
        }
      }
      let entries = scene.tree.animations.entries.count
      for _ in 0..<60 { clock.now += 1.0 / 120; scene.commit() }                  // прогрев
      var frames: [Double] = []
      frames.reserveCapacity(240)
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        frames.append(ContinuousClock().measure { scene.commit() } / .seconds(1))
      }
      clock.now += 1.0 / 120
      var published = false
      let allocs = MallocCounter.mallocs { published = scene.commit() }
      frames.sort()
      return (frames[frames.count / 2], frames[frames.count - 1], allocs, entries, published)
    }.value
    print("anim 2k paint: \(entries) animations, frame median \(median * 1000) ms, max \(worst * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(entries, 4000)
    XCTAssertTrue(published, "кадр анимации не опубликовал snapshot")
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "кадр paint-анимаций аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "anim 2k: UIActor > 4 ms на кадр")
    #endif
  }

  /// 200 рядов меняют ширину пружиной (minSize и maxSize — 400 записей): кадр = tick + relayout + snapshot.
  func testLayoutAnimations200() async {
    let (median, allocs, entries) = await Task { @UIActor () -> (Double, Int, Int) in
      let clock = BenchClock()
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      scene.clock = { clock.now }
      var bars: [Int32] = []
      for _ in 0..<200 {
        let f = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 4), maxSize: SIMD2(100, 4)))
        let r = scene.tree.makeNode(.rect, paint: PaintProps(fill: .white))
        scene.tree.appendChild(f, to: scene.root); scene.tree.appendChild(r, to: f)
        bars.append(f)
      }
      scene.commit()
      for f in bars {
        scene.tree.setLayout(f, LayoutProps(minSize: SIMD2(300, 4), maxSize: SIMD2(300, 4)), animation: Self.spring, time: 0)
      }
      let entries = scene.tree.animations.entries.count
      for _ in 0..<60 { clock.now += 1.0 / 120; scene.commit() }
      var frames: [Double] = []
      frames.reserveCapacity(240)
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        frames.append(ContinuousClock().measure { scene.commit() } / .seconds(1))
      }
      clock.now += 1.0 / 120
      let allocs = MallocCounter.mallocs { scene.commit() }
      frames.sort()
      return (frames[frames.count / 2], allocs, entries)
    }.value
    print("anim 200 layout: \(entries) animations, frame median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(entries, 400)
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "кадр layout-анимаций аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "anim 200 layout: UIActor > 4 ms на кадр")
    #endif
  }
}
```

`Tests/BlinkTests/AnimationReplayTests.swift`:

```swift
import Testing
@testable import Blink

/// Спек §2, §12: replay с анимациями — скрипт (время, setContent под withAnimation) → кадры → snapshot'ы;
/// два прогона с нуля дают одно и то же, а конец — ровно цели без анимации.
@UIActor private final class Clock { var now = 0.0 }

private struct Row: View, Equatable {
  let i: Int
  let step: Int
  var body: some View {
    let on = (i + step) % 2 == 0
    return Rectangle(fill: on ? .white : .black, radius: on ? 8 : 0)
      .frame(width: on ? 100 : 60, height: 20)
      .offset(x: on ? 10 : 0)
  }
}

private struct Rows: View {
  let step: Int
  var body: some View { VStack(spacing: 4) { ForEach(0..<6) { Row(i: $0, step: step) } } }
}

private struct AnimReplay: Equatable {
  var ops: [[FrameSnapshot.Op]] = []
  var animating: [Bool] = []
}

@UIActor private func ops(_ scene: Scene) -> [FrameSnapshot.Op] {
  var snap = FrameSnapshot()
  SnapshotBuilder.build(scene.tree, root: scene.root, viewport: scene.viewport, into: &snap)
  return Array(snap.ops)
}

/// Шаг 1 — пружиной в t = 0.1, шаг 2 (обратно к шагу 0) — easeInOut 0.3 с в t = 0.25, перенаправляя идущую пружину.
@UIActor private func replay() -> AnimReplay {
  let clock = Clock()
  let scene = Scene(viewport: SIMD2(200, 200))
  scene.clock = { clock.now }
  scene.setContent(Rows(step: 0))
  scene.commit()
  let script: [(t: Double, step: Int?, animation: Animation?)] = [
    (0.1, 1, .spring(response: 0.3, dampingFraction: 0.6)), (0.15, nil, nil), (0.2, nil, nil),
    (0.25, 2, .easeInOut(duration: 0.3)), (0.3, nil, nil), (0.4, nil, nil), (0.6, nil, nil), (5, nil, nil),
  ]
  var out = AnimReplay()
  for s in script {
    clock.now = s.t
    if let step = s.step { withAnimation(s.animation) { scene.setContent(Rows(step: step)) } }
    scene.commit()
    out.ops.append(ops(scene))
    out.animating.append(scene.tree.isAnimating)
  }
  return out
}

@Test @UIActor func animationReplayIsDeterministic() {
  let a = replay(), b = replay()
  #expect(a == b)
  #expect(a.ops[1] != a.ops[0] && a.ops[2] != a.ops[1] && a.ops[5] != a.ops[4])     // между кадрами значения едут
  #expect(a.animating[0...5].allSatisfy { $0 } && !a.animating[6] && !a.animating[7])
  let still = Scene(viewport: SIMD2(200, 200))
  still.setContent(Rows(step: 2))
  still.commit()
  #expect(a.ops[7] == ops(still))                                                   // конец — ровно цели
}
```

- [ ] **Step 2: Run to see the replay test pass and the benchmark numbers**

Run: `TEST`
Expected: PASS — `animationReplayIsDeterministic` (Tasks 1–5 уже дают всё нужное), `AnimationBenchmark` проходит в Debug (asserts на аллокации — только Release).

Run: `BENCH`
Expected: строки `anim 2k paint: 4000 animations, frame median … ms, … allocs 0 per frame` и `anim 200 layout: 400 animations, … allocs 0 per frame`; прежние строки BENCH не хуже прошлой приёмки. Если Release показывает аллокации — найти их (`MallocCounter` вокруг `tree.tickAnimations(at:)` отдельно от snapshot'а) и убрать в коде Tasks 1–4, а не ослаблять assert.

- [ ] **Step 3: Commit**

```bash
git add Tests/BlinkBenchmarks/AnimationBenchmark.swift Tests/BlinkTests/AnimationReplayTests.swift
git commit -m "test: бенчмарк 2k анимаций (0 malloc на кадр) и детерминированный replay с анимациями" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 8: Демо — сцена «anim»

**Files:**
- Create: `Demo/Sources/AnimDemo.swift`
- Modify: `Demo/Sources/AppDelegate.swift` (шестая сцена, строка оверлея `animate`)

**Interfaces:**
- Consumes: `withAnimation`, `Animation.easing(_:duration:)`, `Easing` (Task 9), `Animation.spring`, `.offset(x:y:)`, `onTapGesture`, `onDrag`, `@State`, `FrameStats.Stage.animate`, `BlinkHostView.attach(scene:)`.
- Produces: сцена `anim` (аргумент запуска `-BlinkScene anim`).

- [ ] **Step 1: Write the demo scene**

`Demo/Sources/AnimDemo.swift`:

```swift
import Synchronization
import Blink

/// Плитка: цвет, радиус, размер и подъём зависят от on — всё анимируемое. Внешняя рамка ячейки фиксирована,
/// поэтому размер плитки не двигает соседей.
struct AnimTile: View, Equatable {
  let on: Bool
  var body: some View {
    Rectangle(fill: on ? RGBA(r: 0.95, g: 0.45, b: 0.3) : RGBA(r: 0.25, g: 0.5, b: 0.9), radius: on ? 14 : 3)
      .frame(width: on ? 28 : 18, height: on ? 28 : 18)
      .offset(y: on ? -4 : 0)
  }
}

/// Шапка меняет высоту и радиус, 192 плитки — всё по фазе (кривая easings.net из AnimDemo); тап переключает плитку пружиной;
/// карточку тянут пальцем, отпущенная возвращается пружиной. offset снаружи onDrag: цель жеста едет вместе с карточкой.
struct AnimScreen: View {
  var phase: Bool
  @State private var flipped: Set<Int> = []
  @State private var drag = SIMD2<Float>.zero

  var body: some View {
    VStack(spacing: 12) {
      Rectangle(fill: phase ? RGBA(r: 0.2, g: 0.25, b: 0.45) : RGBA(r: 0.4, g: 0.2, b: 0.3), radius: phase ? 24 : 8)
        .frame(height: phase ? 150 : 110)
      VStack(spacing: 4) {
        ForEach(0..<16) { r in
          HStack(spacing: 4) {
            ForEach(0..<12) { c in
              AnimTile(on: phase != flipped.contains(r * 12 + c))
                .frame(width: 28, height: 28)
                .onTapGesture {
                  withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { flipped.formSymmetricDifference([r * 12 + c]) }
                }
            }
          }
        }
      }
      Rectangle(fill: .white, radius: 16)
        .frame(width: 160, height: 90)
        .onDrag(changed: { drag = $0.translation },
                ended: { _ in withAnimation(.spring(response: 0.45, dampingFraction: 0.5)) { drag = .zero } })
        .offset(x: drag.x, y: drag.y)
    }
    .padding(16)
  }
}

/// Каждые 1.2 с — setContent с другой фазой под очередную из 30 кривых easings.net (0.8 с); кадры между тиками —
/// vsync'и сцены (решение 6). Имя кривой оверлей читает с main — индекс в Atomic.
@UIActor final class AnimDemo {
  nonisolated let scene: Scene
  nonisolated let easingIndex = Atomic<UInt8>(0)
  private var task: Task<Void, Never>?
  private var phase = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  /// Кривая текущей фазы (для оверлея).
  nonisolated var easing: Easing { Easing(rawValue: easingIndex.load(ordering: .relaxed))! }

  func start() {
    guard task == nil else { return }
    scene.setContent(AnimScreen(phase: phase))      // тот же тип — обновление значения, @State плиток сохраняется
    task = Task { @UIActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1.2))
        // weak: без stop() цикл иначе держал бы себя вечно (задача владеет self, self — задачей).
        guard let self, !Task.isCancelled else { return }
        phase.toggle()
        let next = (easingIndex.load(ordering: .relaxed) + 1) % UInt8(Easing.allCases.count)
        easingIndex.store(next, ordering: .relaxed)
        withAnimation(.easing(easing, duration: 0.8)) { scene.setContent(AnimScreen(phase: phase)) }
      }
    }
  }

  func stop() { task?.cancel(); task = nil }
}
```

- [ ] **Step 2: Wire the scene into the demo**

`Demo/Sources/AppDelegate.swift`:

- doc-комментарий `DemoViewController`: «Шесть сцен по тапу двумя пальцами …, список 100k строк, анимации (192 плитки, тап, drag), 20k rect в DisplayList.»
- `private enum Mode: String, CaseIterable { case tree, declarative, text, list, anim, stress }`
- поле `private let anim = AnimDemo(viewport: SIMD2(393, 852))` после `list`;
- `isolated deinit`: `let tree = tree, decl = decl, text = text, list = list, anim = anim` и `anim.stop()` в задаче;
- `viewDidLayoutSubviews`: высота оверлея `92` → `106`; `anim` в списке захвата и `anim.scene.viewport = vp` в задаче;
- `attachScene`: `anim` в списке захвата; в задаче `if mode == .anim { anim.start() } else { anim.stop() }`; в switch — `case .anim: loop = try! host.attach(scene: anim.scene)` (ввод: тапы и drag);
- `refreshOverlay` — новая ветка:

```swift
    case .anim:
      let u = anim.scene.stats
      label.text = String(format: " anim \(anim.easing)  fps %.0f\(cfg)\n animate  avg %.2f  p99 %.2f ms\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          r.fps, ms(u.average(.animate)), ms(u.p99(.animate)), ms(u.average(.build)), ms(u.p99(.build)),
                          ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
```

- [ ] **Step 3: Build and look at it**

Run: `DEMO`
Expected: BUILD SUCCEEDED.

Затем на симуляторе: `xcrun simctl install 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app && xcrun simctl launch 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 dev.blink.BlinkDemo -BlinkScene anim`, два скриншота с интервалом ~0.4 с (`xcrun simctl io 3F6FAC20-AB7F-4176-9E6A-711D6A01F826 screenshot …`): плитки и шапка в разных промежуточных состояниях, оверлей показывает ненулевой `animate`. Приложить пути скриншотов к отчёту.

- [ ] **Step 4: Commit**

```bash
git add Demo/Sources/AnimDemo.swift Demo/Sources/AppDelegate.swift
git commit -m "feat(demo): сцена anim — фаза под кривыми easings.net по кругу, тап-пружина, drag с возвратом, стадия animate в оверлее" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 9: Кривые easings.net (запрос пользователя во время исполнения)

Исполняется сразу после Task 3 (не зависит от Tasks 4–8; Task 8 использует `Easing`).

**Files:**
- Modify: `Sources/Blink/Tree/Animation.swift` (`enum Easing`, `Animation.Kind.easing`, `Animation.easing(_:duration:)`, ветки в `value`/`isSettled`)
- Test: `Tests/BlinkTests/EasingTests.swift`

**Interfaces:**
- Consumes (Task 1): `Animation` (`Kind`, `value`, `isSettled`).
- Produces:
  - `public enum Easing: UInt8, CaseIterable, Sendable` — 30 случаев с именами easings.net: `easeIn/easeOut/easeInOut` × `Sine, Quad, Cubic, Quart, Quint, Expo, Circ, Back, Elastic, Bounce` (`easeInSine … easeInOutBounce`); `public func progress(_ x: Double) -> Double` (x — доля длительности в [0, 1]; 0 → 0, 1 → 1)
  - `Animation.easing(_ e: Easing, duration: Double = 0.35) -> Animation` — использование: `withAnimation(.easing(.easeOutBack, duration: 0.5)) { … }`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/EasingTests.swift`:

```swift
import Testing
import Foundation   // cos
@testable import Blink

private let families: [(in: Easing, out: Easing, inOut: Easing)] = [
  (.easeInSine, .easeOutSine, .easeInOutSine), (.easeInQuad, .easeOutQuad, .easeInOutQuad),
  (.easeInCubic, .easeOutCubic, .easeInOutCubic), (.easeInQuart, .easeOutQuart, .easeInOutQuart),
  (.easeInQuint, .easeOutQuint, .easeInOutQuint), (.easeInExpo, .easeOutExpo, .easeInOutExpo),
  (.easeInCirc, .easeOutCirc, .easeInOutCirc), (.easeInBack, .easeOutBack, .easeInOutBack),
  (.easeInElastic, .easeOutElastic, .easeInOutElastic), (.easeInBounce, .easeOutBounce, .easeInOutBounce),
]

/// Все 30 кривых: концы 0 → 0 и 1 → 1, inOut проходит середину в 0.5, out — зеркало in: out(x) = 1 − in(1 − x).
@Test func allThirtyEasingsFromEasingsNet() {
  #expect(Easing.allCases.count == 30 && families.count == 10)
  for e in Easing.allCases {
    #expect(abs(e.progress(0)) < 1e-9 && abs(e.progress(1) - 1) < 1e-9, "\(e)")
  }
  for f in families {
    #expect(abs(f.inOut.progress(0.5) - 0.5) < 1e-9, "\(f.inOut)")
    for k in 0...20 {
      let x = Double(k) / 20
      #expect(abs(f.out.progress(x) - (1 - f.in.progress(1 - x))) < 1e-9, "\(f.out) at \(x)")
    }
  }
}

/// Контрольные значения по формулам easings.net.
@Test func easingReferenceValues() {
  #expect(abs(Easing.easeInQuad.progress(0.5) - 0.25) < 1e-12)
  #expect(abs(Easing.easeOutCubic.progress(0.5) - 0.875) < 1e-12)
  #expect(abs(Easing.easeInOutQuart.progress(0.25) - 0.03125) < 1e-12)
  #expect(abs(Easing.easeInExpo.progress(0.5) - 0.03125) < 1e-12)                   // 2^−5
  #expect(abs(Easing.easeOutBounce.progress(1 / 2.75) - 1) < 1e-12)                  // первый удар об пол
  #expect(abs(Easing.easeInSine.progress(1.0 / 3) - (1 - cos(Double.pi / 6))) < 1e-12)
  #expect(abs(Easing.easeInOutCirc.progress(0.25) - (1 - (0.75).squareRoot()) / 2) < 1e-12)
}

/// За [0, 1] выходят только Back (≈ 10 %) и Elastic — как на графиках сайта.
@Test func overshootOnlyForBackAndElastic() {
  func range(_ e: Easing) -> (lo: Double, hi: Double) {
    var lo = 0.0, hi = 1.0
    for k in 0...1000 {
      let p = e.progress(Double(k) / 1000)
      lo = min(lo, p); hi = max(hi, p)
    }
    return (lo, hi)
  }
  #expect(range(.easeInBack).lo < -0.09 && range(.easeOutBack).hi > 1.09)
  #expect(range(.easeInElastic).lo < -0.3 && range(.easeOutElastic).hi > 1.3)
  let overshooting: [Easing] = [.easeInBack, .easeOutBack, .easeInOutBack, .easeInElastic, .easeOutElastic, .easeInOutElastic]
  for e in Easing.allCases where !overshooting.contains(e) {
    let r = range(e)
    #expect(r.lo >= -1e-9 && r.hi <= 1 + 1e-9, "\(e)")
  }
}

@Test func easingAnimationRunsForItsDuration() {
  let a = Animation.easing(.easeOutCubic, duration: 2)
  let from = SIMD4<Float>.zero, to = SIMD4<Float>(8, 0, 0, 0)
  #expect(abs(a.value(from: from, to: to, velocity: SIMD4<Float>.zero, at: 1).x - 7) < 1e-4)   // 8 × 0.875
  #expect(a.value(from: from, to: to, velocity: SIMD4<Float>.zero, at: 3) == to)
  #expect(!a.isSettled(from: from, to: to, velocity: SIMD4<Float>.zero, at: 1.99))
  #expect(a.isSettled(from: from, to: to, velocity: SIMD4<Float>.zero, at: 2))
  #expect(a == .easing(.easeOutCubic, duration: 2) && a != .easing(.easeOutQuad, duration: 2))
  #expect(Animation.easing(.easeOutBack).value(from: from, to: to, velocity: SIMD4<Float>.zero, at: 0.2).x > 8)   // перелёт
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — ошибки компиляции (`Easing`, `Animation.easing` не определены).

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Animation.swift`:

- В `Animation.Kind` новый случай после `curve`:

```swift
    /// Кривая easings.net за duration секунд (точная формула, не приближение Безье: Elastic и Bounce им не выражаются).
    case easing(Easing, duration: Double)
```

- Фабрика рядом с `easeInOut(duration:)`:

```swift
  /// Любая из 30 кривых easings.net: `withAnimation(.easing(.easeOutBack, duration: 0.5)) { … }`.
  public static func easing(_ e: Easing, duration: Double = 0.35) -> Animation {
    Animation(kind: .easing(e, duration: duration))
  }
```

- В `value(from:to:velocity:at:)` ветка после `.curve`:

```swift
    case .easing(let e, let d):
      let p = Float(e.progress(d > 0 ? min(1, max(0, t / d)) : 1))
      raw = from + (to - from) * p
```

- В `isSettled` ветку кривой расширить: `case .curve(_, _, _, _, let d), .easing(_, let d): return t >= d`.

- В конец файла:

```swift
/// Кривые easings.net (10 семейств × in / out / inOut) по формулам сайта. Back и Elastic выходят за [0, 1] —
/// перелёт, как у пружины; остальные монотонны внутри [0, 1].
public enum Easing: UInt8, CaseIterable, Sendable {
  case easeInSine, easeOutSine, easeInOutSine
  case easeInQuad, easeOutQuad, easeInOutQuad
  case easeInCubic, easeOutCubic, easeInOutCubic
  case easeInQuart, easeOutQuart, easeInOutQuart
  case easeInQuint, easeOutQuint, easeInOutQuint
  case easeInExpo, easeOutExpo, easeInOutExpo
  case easeInCirc, easeOutCirc, easeInOutCirc
  case easeInBack, easeOutBack, easeInOutBack
  case easeInElastic, easeOutElastic, easeInOutElastic
  case easeInBounce, easeOutBounce, easeInOutBounce

  /// Прогресс в доле длительности x ∈ [0, 1]: 0 → 0, 1 → 1.
  public func progress(_ x: Double) -> Double {
    let c1 = 1.70158, c2 = c1 * 1.525, c3 = c1 + 1
    let c4 = 2 * Double.pi / 3, c5 = 2 * Double.pi / 4.5
    switch self {
    case .easeInSine: return 1 - cos(x * .pi / 2)
    case .easeOutSine: return sin(x * .pi / 2)
    case .easeInOutSine: return -(cos(.pi * x) - 1) / 2
    case .easeInQuad: return x * x
    case .easeOutQuad: return 1 - (1 - x) * (1 - x)
    case .easeInOutQuad: return x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
    case .easeInCubic: return x * x * x
    case .easeOutCubic: return 1 - pow(1 - x, 3)
    case .easeInOutCubic: return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    case .easeInQuart: return pow(x, 4)
    case .easeOutQuart: return 1 - pow(1 - x, 4)
    case .easeInOutQuart: return x < 0.5 ? 8 * pow(x, 4) : 1 - pow(-2 * x + 2, 4) / 2
    case .easeInQuint: return pow(x, 5)
    case .easeOutQuint: return 1 - pow(1 - x, 5)
    case .easeInOutQuint: return x < 0.5 ? 16 * pow(x, 5) : 1 - pow(-2 * x + 2, 5) / 2
    case .easeInExpo: return x == 0 ? 0 : pow(2, 10 * x - 10)
    case .easeOutExpo: return x == 1 ? 1 : 1 - pow(2, -10 * x)
    case .easeInOutExpo:
      if x == 0 || x == 1 { return x }
      return x < 0.5 ? pow(2, 20 * x - 10) / 2 : (2 - pow(2, -20 * x + 10)) / 2
    case .easeInCirc: return 1 - (1 - x * x).squareRoot()
    case .easeOutCirc: return (1 - (x - 1) * (x - 1)).squareRoot()
    case .easeInOutCirc:
      return x < 0.5 ? (1 - (1 - 4 * x * x).squareRoot()) / 2 : ((1 - pow(-2 * x + 2, 2)).squareRoot() + 1) / 2
    case .easeInBack: return c3 * x * x * x - c1 * x * x
    case .easeOutBack: return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
    case .easeInOutBack:
      return x < 0.5
        ? pow(2 * x, 2) * ((c2 + 1) * 2 * x - c2) / 2
        : (pow(2 * x - 2, 2) * ((c2 + 1) * (x * 2 - 2) + c2) + 2) / 2
    case .easeInElastic:
      if x == 0 || x == 1 { return x }
      return -pow(2, 10 * x - 10) * sin((x * 10 - 10.75) * c4)
    case .easeOutElastic:
      if x == 0 || x == 1 { return x }
      return pow(2, -10 * x) * sin((x * 10 - 0.75) * c4) + 1
    case .easeInOutElastic:
      if x == 0 || x == 1 { return x }
      return x < 0.5
        ? -(pow(2, 20 * x - 10) * sin((20 * x - 11.125) * c5)) / 2
        : pow(2, -20 * x + 10) * sin((20 * x - 11.125) * c5) / 2 + 1
    case .easeInBounce: return 1 - Easing.bounceOut(1 - x)
    case .easeOutBounce: return Easing.bounceOut(x)
    case .easeInOutBounce:
      return x < 0.5 ? (1 - Easing.bounceOut(1 - 2 * x)) / 2 : (1 + Easing.bounceOut(2 * x - 1)) / 2
    }
  }

  /// easeOutBounce: четыре параболы — удар об пол и три затухающих отскока.
  private static func bounceOut(_ x: Double) -> Double {
    let n1 = 7.5625, d1 = 2.75
    if x < 1 / d1 { return n1 * x * x }
    if x < 2 / d1 { let y = x - 1.5 / d1; return n1 * y * y + 0.75 }
    if x < 2.5 / d1 { let y = x - 2.25 / d1; return n1 * y * y + 0.9375 }
    let y = x - 2.625 / d1
    return n1 * y * y + 0.984375
  }
}
```

(doc-комментарий `Animation` дополнить: «…кубическая Безье или кривая easings.net за фиксированное время, или пружина…».)

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `EasingTests` и прежние `AnimationTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Animation.swift Tests/BlinkTests/EasingTests.swift
git commit -m "feat: 30 кривых easings.net — Animation.easing(_:duration:)" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

## Приёмка

1. `TEST`, `TEST-IOS`, `BENCH` зелёные; в `BENCH` — `anim 2k paint: 4000 animations, … allocs 0 per frame` и `anim 200 layout: 400 animations, … allocs 0 per frame` (медианы на Mac заметно меньше 4 мс); прежние бенчмарки не хуже прошлой приёмки (quiet commit 0 allocs, list 100k render 0 allocs per offset-only frame, text 2k warm render 0 allocs).
2. `DEMO` собирается; сцена `anim` на симуляторе анимируется, оверлей показывает имя текущей кривой easings.net (скриншоты Task 8).
3. На устройстве (шаг пользователя): iPhone 16 Pro, Release, сцена `anim` — 120 fps во время смены фазы, UIActor (animate + build + layout + snapshot) ≤ 4 мс, render (encode) ≤ 3 мс; тап по плитке — пружина, быстрые тапы перенаправляют её без рывка; карточка идёт за пальцем без отставания в очередь событий и возвращается пружиной; между фазами кадры не рисуются (fps в оверлее падает до частоты тиков — сцена статична).
