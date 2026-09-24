# Transitions & Implicit Animation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 9 — то, что планы 6 и 8 отложили в анимациях: переходы при вставке и удалении (`.transition(.opacity)`, `.scale`, `.move(edge:)`, `.offset`, `.slide`, `.asymmetric`, `.combined`), неявная анимация `.animation(_:value:)` и анимация раскладки — соседи вставленной, удалённой или переставленной ноды едут на новые места, а не прыгают. Бенчмарк «200 уходов + 200 сдвигов», восьмая сцена демо «transitions».

**Architecture:** Уходящая нода под анимацией становится **призраком** (`NodeFlags.ghost`): её элемент удалён сразу, а render-поддерево остаётся в дереве — layout её пропускает (последний frame остаётся), snapshot рисует без целей жестов, accessibility и островов, и когда её анимации осядут, tick освобождает поддерево. Переход — состояние (`TransitionState`: opacity, масштаб с якорем, смещение, сдвиг в долях своего frame), которое пишется в обёртку `.zstack` элемента `.transition`: при вставке под анимацией нода стартует из состояния insertion и едет к тождеству, при удалении — едет в состояние removal призраком. `.animation(_:value:)` — элемент без ноды, подменяющий анимацию прохода для поддерева, когда value изменилось. Анимация раскладки — FLIP: когда список детей контейнера меняется под анимацией, до layout запоминаются origin'ы детей, после layout сдвинувшиеся получают смещение на разницу и едут к модели.

**Tech Stack:** Swift 6 (strict concurrency), SIMD, Swift Testing, XCTest-бенчмарки с `MallocCounter`, xcodegen, Maestro 2.6 (симулятор).

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (разделы 2, 4, 5, 8, 9, 12). Подпроекты 1–8 в `main` (4049a17): `RenderTree` (`transforms`, `offsets`, `AnimationTable`, `tickAnimations`), `Layout`, `SnapshotBuilder` (трансформы, accessibility, острова), `Reconciler` (`match`, `place`, `removeElement`, `freeNodes`, `animation`, `time`, транзакции), `withAnimation`, модификаторы (`_OffsetModifier`, `_TransformModifier` — образец обёртки), `Transform2D`/`Affine2D`, бенчмарки, демо с семью сценами.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency; новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `HitTester.hit`, layout, `tickAnimations` остаются функциями входа (дерево, время).
- Аллокации: прежние asserts не меняются (тихий commit 0 malloc, `anim 2k paint`/`anim 2k transform` 0 allocs на кадр, кадр render-стороны «только offset» 0 malloc, `text 2k` warm 0, `list 100k a11y` тихий commit 0); новый бенчмарк — кадр UIActor во время 200 уходов с переходом и 200 FLIP-сдвигов 0 malloc (Release).
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс; asserts времени — только `#if os(iOS) && !targetEnvironment(simulator)`.
- Размеры: `Node` остаётся 28 байт (`NodeFlags.ghost` = бит 16 того же `UInt8`), `MemoryLayout<PaintProps>.stride` остаётся 112; `Transform2D` получает `translation: SIMD2<Float>` (side-массив по ноде, растёт до 32 байт).
- Числа: `AnimatableProperty.count = 18` (`.translation` — последний, значение `SIMD4(translation.x, translation.y, 0, 0)`); `.move(edge:)` — сдвиг на свой размер: leading `(−1, 0)`, trailing `(1, 0)`, top `(0, −1)`, bottom `(0, 1)`; `.scale` — масштаб 0 от центра.
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`. `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. `-quiet` прячет сводку: счёт тестов — из последнего `.xcresult` (`xcrun xcresulttool get test-results summary --path <.build/dd*/Logs/Test/…xcresult>`). `MallocCounter` — только из XCTest и никогда внутри autoclosure `XCTAssert…`.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях; SourceKit-диагностика устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Сдвиг в долях своего frame.** `Transform2D.translation` — сдвиг на долю собственного размера (`affine(in:)` добавляет `translation · frame.size`): переходу `.move(edge:)` нужен размер ноды, которого при вставке ещё нет (его знает только layout), — доля разрешается в snapshot'е. Анимируется отдельным свойством `.translation`; `setTransform` ведёт две части — масштаб с поворотом и сдвиг.
2. **Призраки.** `NodeFlags.ghost`: уходящая под анимацией нода остаётся в дереве, пока идут её анимации. Layout пропускает призраков (их frame остаётся последним, в координатах родителя; соседи раскладываются без них), snapshot рисует их, но без hit-op'ов, записей accessibility и островов; `Reconciler.place` их пропускает. `RenderTree.beginRemoval(_:)`: нет анимаций — освободить сразу, иначе пометить призраком и переложить родителя. `tickAnimations` освобождает призрака, когда осела его последняя анимация (после цикла по записям). ponytail: строки List не уходят с переходом (верхняя нода строки — обёртка `_ListRow`, не `.transition`); UIView острова в уходящем поддереве снимается сразу.
3. **Переходы.** `AnyTransition` — пара состояний `TransitionState` (insertion, removal): opacity, масштаб с якорем, смещение (точки), сдвиг (доли frame); `.identity`, `.opacity`, `.scale`, `.scale(scale:anchor:)`, `.move(edge:)`, `.offset(x:y:)`, `.slide`, `.asymmetric(insertion:removal:)`, `.combined(with:)`. `.transition(_:)` — обёртка `.zstack` с `TransitionBox`. Вставка: новая нода под анимацией прохода встаёт в insertion (без анимации) и едет к тождеству с якорем insertion. Удаление: под анимацией прохода `freeNodes` ведёт ноду обёртки в removal и делает её призраком; без анимации — удаление сразу. Правило «новые ноды появляются сразу» (решение 7 плана 6) для переходов нарушается намеренно.
4. **Неявная анимация** `.animation(_:value:)` — элемент без ноды с `ValueBox`: value отличается от прошлого прохода — поддерево реконсилируется под `animation` (nil — без анимации даже внутри `withAnimation`); то же — под анимацией прохода. Своя транзакция элемента внутри (withAnimation на его @State) по-прежнему ближе и побеждает.
5. **Анимация раскладки (FLIP).** `Reconciler.place` (нода вставлена или переставлена) и удаление ноды под анимацией записывают родителя: `RenderTree.recordLayoutAnimation` запоминает origin'ы разложенных живых детей его и каждого предка (раз за проход; подъём стоит на корне, `.list`, неразложенной или уже записанной ноде — новому контейнеру не от чего ехать), так что сосед раскрывающейся карточки и перецентрованный контейнер тоже едут. `Scene.commit` после layout зовёт `applyLayoutAnimations`: ребёнок, чей origin сдвинулся, получает смещение на разницу (presentation остаётся на старом месте) и едет к модели смещения с анимацией записи. Освобождённая нода убирается из записей. ponytail: строки List не участвуют (их frames — от base окна, который сам едет); размер контейнера (его фон) меняется скачком — анимируются только положения детей; FLIP делит канал смещения с `.offset` и переходами (неанимированная смена `.offset` снимает сдвиг, FLIP заменяет идущую кривую пользовательского смещения).
6. **Демо**: восьмая сцена `transitions` — кнопки «Добавить», «Удалить», «Баннер»; карточки списка приходят `.move(edge: .leading)` с opacity и уходят `.scale` с opacity, соседи съезжают (FLIP) под `.animation(.spring, value: items)`; баннер выезжает сверху (`.move(edge: .top)` + opacity) под `withAnimation`. Maestro-флоу тапает кнопки по подписям и снимает кадры (Maestro ждёт оседания экрана — кадры после перехода; движение проверяется на устройстве).

## Отложено (не в этом плане)

Переходы строк List; `matchedGeometryEffect`; переходы содержимого (кроссфейд текста); анимация размера контейнера при структурных изменениях; переходы островов (UIView); `.transition` вне анимации (как у SwiftUI — без эффекта); `.animation(_:)` без value; `Transaction`-модификаторы (`transaction { }`), `disablesAnimations`; переход по умолчанию — у SwiftUI view без `.transition` приходит и уходит с `.opacity`, в Blink — сразу (соседи съезжают); `.transition` не внешним модификатором вставляемой view (`.transition(.opacity).padding()`) — без эффекта (у SwiftUI переход протягивается как trait); FLIP не знает границ `.animation(_:value:)` — соседи вне поддерева тоже едут, а дети соседнего контейнера, перецентрованные внутри него, прыгают.

## File Structure

```
Sources/Blink/
  Tree/Transform.swift             (modify) Transform2D.translation
  Tree/Animation.swift             (modify) AnimatableProperty.translation, count 18
  Tree/AnimationTable.swift        (modify) get/present/write/modelTransform для .translation; tick освобождает призраков
  Tree/RenderTree.swift            (modify) NodeFlags.ghost, setTransform в две части, beginRemoval, settledGhosts,
                                            recordLayoutAnimation/applyLayoutAnimations, free снимает записи FLIP
  Tree/Layout.swift                (modify) призраки вне раскладки
  Tree/FrameSnapshot.swift         (modify) призраки без hit/accessibility/островов
  Tree/Scene.swift                 (modify) applyLayoutAnimations после layout
  View/Reconciler.swift            (modify) place пропускает призраков и пишет FLIP; freeNodes — переход ухода; applyTransition
  View/Transition.swift            Edge, TransitionState, AnyTransition, TransitionBox, _TransitionModifier, .transition
  View/ImplicitAnimation.swift     ValueBox, _AnimationModifier, .animation(_:value:)
Tests/BlinkTests/
  TransformTests.swift (modify), GhostTests.swift, TransitionTests.swift, ImplicitAnimationTests.swift, LayoutAnimationTests.swift
Tests/BlinkBenchmarks/
  TransitionBenchmark.swift
Demo/Sources/
  TransitionsDemo.swift            TransitionsScreen, TransitionsDemo
  AppDelegate.swift                (modify) восьмая сцена
Demo/Maestro/
  transitions.yaml
```

---

### Task 1: Сдвиг в долях frame — `Transform2D.translation`

**Files:**
- Modify: `Sources/Blink/Tree/Transform.swift`, `Sources/Blink/Tree/Animation.swift`, `Sources/Blink/Tree/AnimationTable.swift`, `Sources/Blink/Tree/RenderTree.swift`
- Test: `Tests/BlinkTests/TransformTests.swift`

**Interfaces:**
- Consumes: `Transform2D`, `RenderTree.setTransform`, `modelTransform`, `present`, `write`, `AnimationTable`.
- Produces: `Transform2D.translation: SIMD2<Float>` (init-параметр `translation: SIMD2<Float> = .zero` последним; `isIdentity` учитывает его); `AnimatableProperty.translation`, `count == 18`; `setTransform` анимирует `.transform` и `.translation` независимо.

- [ ] **Step 1: Write the failing tests**

В `Tests/BlinkTests/TransformTests.swift` добавить:

```swift
@Test func translationShiftsByFractionsOfTheFrame() {
  let box = Rect(x: 10, y: 20, width: 40, height: 10)
  let a = Transform2D(translation: SIMD2(-1, 0.5)).affine(in: box)
  #expect(a.bounds(box) == Rect(x: -30, y: 25, width: 40, height: 10))    // на ширину влево, на полвысоты вниз
  #expect(!Transform2D(translation: SIMD2(0.1, 0)).isIdentity)
  let both = Transform2D(scale: SIMD2(2, 2), translation: SIMD2(1, 0)).affine(in: box)
  #expect(both.bounds(box) == Rect(x: 30, y: 15, width: 80, height: 20)) // ×2 вокруг центра (30, 25), затем +40 по x
}

@Test func translationAndScaleAnimateAsSeparateEntries() {
  var t = RenderTree()
  let n = t.makeNode(.rect)
  let target = Transform2D(scale: SIMD2(2, 2), translation: SIMD2(-1, 0))
  t.setTransform(n, target, animation: .linear(duration: 1), time: 0)
  #expect(t.animations.count == 2 && t.modelTransform(n) == target)
  t.tickAnimations(at: 0.5)
  #expect(abs(t.transforms[Int(n)].translation.x + 0.5) < 1e-4 && abs(t.transforms[Int(n)].scale.x - 1.5) < 1e-4)
  t.setTransform(n, Transform2D(scale: SIMD2(2, 2)), animation: .linear(duration: 1), time: 0.5)   // сдвиг назад — только он
  #expect(t.animations.count == 2 && t.modelTransform(n).translation == .zero)
  t.tickAnimations(at: 2)
  #expect(t.transforms[Int(n)] == Transform2D(scale: SIMD2(2, 2)) && !t.isAnimating)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `Transform2D.translation`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Transform.swift` — в `Transform2D`:

```swift
  /// Сдвиг в долях своего frame (решение 1 плана 9): (−1, 0) — на свою ширину влево. Переходу `.move(edge:)` нужен
  /// размер ноды, которого при вставке ещё нет, — доля разрешается здесь, по frame.
  public var translation: SIMD2<Float>
```

init — последний параметр `translation: SIMD2<Float> = .zero`; `isIdentity` — `scale == SIMD2(1, 1) && rotation == 0 && translation == .zero`; в `affine(in:)` сдвиг — `t: c - (c0 * c.x + c1 * c.y) + translation * frame.size`, doc — «p ↦ c + R·S·(p − c) + translation·size».

`Sources/Blink/Tree/Animation.swift` — `case offset, transform` → `case offset, transform, translation`; `count` → `18`; doc перечисления дополнить сдвигом трансформа.

`Sources/Blink/Tree/AnimationTable.swift`:
- комментарий к `key` — «count == 18»; к `hasAny` — «до 18 поисков», последний проверяемый случай — `.translation`;
- в extension `AnimatableProperty` (в этом же файле, рядом с `present`) — чтение части трансформа:

```swift
extension AnimatableProperty {
  /// Часть трансформа (решение 1 плана 9): масштаб с поворотом или сдвиг.
  func get(_ t: Transform2D) -> SIMD4<Float> {
    switch self {
    case .transform: SIMD4(t.scale.x, t.scale.y, t.rotation, 0)
    case .translation: SIMD4(t.translation.x, t.translation.y, 0, 0)
    default: preconditionFailure("\(self) — не часть Transform2D")
    }
  }
}
```

- `modelTransform` — подставлять цели обеих частей:

```swift
  public func modelTransform(_ i: Int32) -> Transform2D {
    var m = transforms[Int(i)]
    guard nodes[Int(i)].flags.contains(.animating) else { return m }
    if let t = animations.target(i, .transform) { m.scale = SIMD2(t.x, t.y); m.rotation = t.z }
    if let t = animations.target(i, .translation) { m.translation = SIMD2(t.x, t.y) }
    return m
  }
```

- `present`: `case .transform, .translation: return p.get(transforms[Int(i)])`;
- `write`: `case .translation: transforms[n].translation = SIMD2(v.x, v.y)` (рядом с `.transform`).

`Sources/Blink/Tree/RenderTree.swift` — ветку с анимацией в `setTransform(_:_:animation:time:)` после `guard model != t` заменить на две части и добавить помощник:

```swift
    let model = modelTransform(i)
    guard model != t else { return }
    transforms[n].anchor = t.anchor
    setTransformPart(i, .transform, from: model, to: t, animation: animation, time: time)
    setTransformPart(i, .translation, from: model, to: t, animation: animation, time: time)
    refreshAnimatingFlag(i)
    paintGeneration &+= 1
  }

  /// Одна часть трансформа (решение 1 плана 9): цель равна модели — ничего; иначе анимация от presentation или запись
  /// сразу со снятием идущей.
  private mutating func setTransformPart(_ i: Int32, _ p: AnimatableProperty, from model: Transform2D, to t: Transform2D,
                                         animation: Animation?, time: Double) {
    let target = p.get(t)
    guard target != p.get(model) else { return }
    if let animation, animations.start(i, p, current: present(i, p), to: target, animation: animation, time: time) {
      nodes[Int(i)].flags.insert(.animating)
    } else {
      animations.cancel(i, p)
      write(i, p, target)
    }
  }
```

(прежняя строка `guard modelTransform(i) != t else { return }` уходит — её заменяет `let model …`/`guard model != t`).

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая новые и прежние `TransformTests`, `AnimationTests` (проверку числа свойств обновить, если она считает их явно), `SnapshotTransformTests`, `TransformViewTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Transform.swift Sources/Blink/Tree/Animation.swift Sources/Blink/Tree/AnimationTable.swift Sources/Blink/Tree/RenderTree.swift Tests/BlinkTests/TransformTests.swift
git commit -m "feat: сдвиг трансформа в долях своего frame — отдельное анимируемое свойство" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 2: Призраки уходящих нод

**Files:**
- Modify: `Sources/Blink/Tree/RenderTree.swift` (`NodeFlags.ghost`, `settledGhosts`, `beginRemoval`), `Sources/Blink/Tree/AnimationTable.swift` (`tickAnimations`), `Sources/Blink/Tree/Layout.swift`, `Sources/Blink/Tree/FrameSnapshot.swift`, `Sources/Blink/View/Reconciler.swift` (`place`)
- Test: `Tests/BlinkTests/GhostTests.swift`

**Interfaces:**
- Consumes: `RenderTree` (`removeSubtree`, `markNeedsLayout`, `refreshAnimatingFlag`, `tickAnimations`), `SnapshotBuilder.visit/visitScroll` (параметры `access`, `muted`, `xform`), `Reconciler.place`.
- Produces: `NodeFlags.ghost`; `RenderTree.beginRemoval(_ i: Int32)`; layout, snapshot и `place` пропускают призраков как описано в решении 2; `tickAnimations` освобождает осевших призраков.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/GhostTests.swift`:

```swift
import Testing
@testable import Blink

/// Столбец из трёх полос 100×20 с целями тапа 1…3.
private func column() -> (tree: RenderTree, root: Int32, bars: [Int32]) {
  var t = RenderTree()
  let root = t.makeNode(.vstack)
  var bars: [Int32] = []
  for k in 0..<3 {
    let b = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 20), maxSize: SIMD2(100, 20)),
                       paint: PaintProps(fill: .white, hitID: UInt32(k + 1), hitMask: .tap))
    t.appendChild(b, to: root); bars.append(b)
  }
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, bars)
}

private func snap(_ t: RenderTree, _ root: Int32) -> FrameSnapshot {
  var s = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), accessibility: true, into: &s)
  return s
}

@Test func ghostLeavesLayoutKeepsDrawingWithoutTargetsAndIsFreedWhenSettled() {
  let c = column()
  var t = c.tree
  var p = t.paint[Int(c.bars[1])]
  p.opacity = 0
  t.setPaint(c.bars[1], p, animation: .linear(duration: 1), time: 0)
  t.beginRemoval(c.bars[1])
  #expect(t.nodes[Int(c.bars[1])].flags.contains(.ghost))
  t.layout(root: c.root, constraints: .tight(SIMD2(100, 100)))
  #expect(t.frames[Int(c.bars[2])].origin.y == 20)                       // третья встала на место второй
  #expect(t.frames[Int(c.bars[1])].origin.y == 20)                       // призрак — на своём последнем месте
  t.tickAnimations(at: 0.5)
  let s = snap(t, c.root)
  #expect(s.ops.contains { $0.node == c.bars[1] && $0.kind == .rect && abs($0.opacity - 0.5) < 1e-4 })
  #expect(!s.ops.contains { $0.node == c.bars[1] && $0.kind == .hit })   // призрак не цель
  #expect(!s.accessibility.contains { $0.node == c.bars[1] })
  #expect(HitTester.hit(s, at: SIMD2(50, 30), mask: .tap) == 3)
  t.tickAnimations(at: 1)
  #expect(t.nodes[Int(c.bars[1])].kind == .free && t.children(of: c.root) == [c.bars[0], c.bars[2]])
}

@Test func removalWithoutAnimationsFreesAtOnce() {
  let c = column()
  var t = c.tree
  t.beginRemoval(c.bars[0])
  #expect(t.nodes[Int(c.bars[0])].kind == .free && t.children(of: c.root) == [c.bars[1], c.bars[2]])
}

/// Одиночный контейнер (padding) с призраком и живым ребёнком: раскладывается живой, assert о втором ребёнке молчит.
@Test func singleChildContainersIgnoreGhosts() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let pad = t.makeNode(.padding, layout: LayoutProps(padding: Insets(all: 5)))
  let old = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(10, 10), maxSize: SIMD2(10, 10)))
  let new = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(30, 30), maxSize: SIMD2(30, 30)))
  t.appendChild(pad, to: root); t.appendChild(old, to: pad)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setOffset(old, SIMD2(0, 10), animation: .linear(duration: 1), time: 0)
  t.beginRemoval(old)
  t.insertChild(new, into: pad, after: RenderTree.none)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  #expect(t.frames[Int(pad)].size == SIMD2(40, 40) && t.frames[Int(new)].origin == SIMD2(5, 5))
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `NodeFlags.ghost`, `beginRemoval`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/RenderTree.swift`:
- в `NodeFlags` после `animating`:

```swift
  /// Уходящая нода (решение 2 плана 9): элемента уже нет, render-поддерево доигрывает переход ухода. Layout её
  /// пропускает, snapshot рисует без целей, accessibility и островов; осевшая — освобождается tick'ом.
  public static let ghost              = NodeFlags(rawValue: 16)
```

- scratch рядом с `animations`: `var settledGhosts: ContiguousArray<Int32> = []   // tick: осевшие призраки, освобождаются после цикла`;
- метод после `removeSubtree`:

```swift
  /// Уход с переходом (решение 2 плана 9): нода с идущими анимациями становится призраком — соседи раскладываются без
  /// неё, а она доигрывает анимации и освобождается tick'ом; без анимаций (переход ничего не меняет) — освобождается
  /// сразу.
  public mutating func beginRemoval(_ i: Int32) {
    let n = Int(i)
    guard nodes[n].flags.contains(.animating) else { removeSubtree(i); return }
    nodes[n].flags.insert(.ghost)
    if nodes[n].parent != RenderTree.none { markNeedsLayout(nodes[n].parent) }
  }
```

`Sources/Blink/Tree/AnimationTable.swift` — в `tickAnimations`: в ветке `if done` после `refreshAnimatingFlag(e.node)`:

```swift
        if nodes[Int(e.node)].flags.contains(.ghost), !nodes[Int(e.node)].flags.contains(.animating) {
          settledGhosts.append(e.node)                     // освобождение меняет записи — после цикла
        }
```

после цикла (перед `if paintChanged …`):

```swift
    // Осевшие призраки (решение 2 плана 9): их поддеревья уходят из дерева; родитель перекладывается.
    var g = 0
    while g < settledGhosts.count {
      let node = settledGhosts[g]
      g += 1
      if nodes[Int(node)].flags.contains(.ghost) { removeSubtree(node); paintChanged = true }
    }
    settledGhosts.removeAll(keepingCapacity: true)
```

`Sources/Blink/Tree/Layout.swift` — помощник в `extension RenderTree` и обходы детей:

```swift
  /// Первый ребёнок начиная с c, который участвует в раскладке: призраки уходящих нод (решение 2 плана 9) — нет,
  /// их frame остаётся последним.
  @inline(__always) func live(_ c: Int32) -> Int32 {
    var c = c
    while c != RenderTree.none && nodes[Int(c)].flags.contains(.ghost) { c = nodes[Int(c)].nextSibling }
    return c
  }
```

- `layoutPadding` и `layoutFrame`: `let child = live(nodes[n].firstChild)`, assert — `live(nodes[Int(child)].nextSibling) == RenderTree.none`;
- `layoutZStack`, `layoutStack` (все три прохода), `layoutList`: `var child = live(nodes[n].firstChild)` и шаг `child = live(nodes[k].nextSibling)` (в `layoutZStack` — и во втором цикле).

`Sources/Blink/Tree/FrameSnapshot.swift` — в `visit` параметр `live: Bool` (после `muted`; из `build` — `true`), в начале тела после `let frame …`:

```swift
    // Призрак (решение 2 плана 9): рисуется, но без целей жестов, accessibility и островов — вместе с поддеревом.
    let live = live && !tree.nodes[n].flags.contains(.ghost)
```

и: hit-op — только при `live`; `let access = access == noAccess || !live ? noAccess : accessibility(…)`; остров (`.island`) — только при `live`; рекурсия и `visitScroll` — передают `live`; в `visitScroll` — параметр `live: Bool`, рекурсия с ним.

`Sources/Blink/View/Reconciler.swift` — в `place(_:)` пропускать призраков при поиске ожидаемой ноды:

```swift
  /// Ставит ноду n под parentNode сразу после prevNode; переносит, только если она не там. Призраки уходящих нод
  /// (решение 2 плана 9) не в счёт: место n — после prevNode среди живых.
  mutating func place(_ n: Int32) {
    var expected = prevNode == RenderTree.none ? tree.nodes[Int(parentNode)].firstChild : tree.nodes[Int(prevNode)].nextSibling
    while expected != RenderTree.none && tree.nodes[Int(expected)].flags.contains(.ghost) {
      expected = tree.nodes[Int(expected)].nextSibling
    }
    if expected != n {
      if tree.nodes[Int(n)].parent != RenderTree.none { tree.detachChild(n) }
      tree.insertChild(n, into: parentNode, after: prevNode)
    }
    prevNode = n
  }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `GhostTests` и прежние `LayoutTests`, `StackLayoutTests`, `SnapshotTests`, `ReconcilerTests`, `ListTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/RenderTree.swift Sources/Blink/Tree/AnimationTable.swift Sources/Blink/Tree/Layout.swift Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/View/Reconciler.swift Tests/BlinkTests/GhostTests.swift
git commit -m "feat: призраки уходящих нод — вне раскладки, без целей, освобождаются, когда осели" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 3: Переходы — `AnyTransition` и `.transition`

**Files:**
- Create: `Sources/Blink/View/Transition.swift`
- Modify: `Sources/Blink/View/Reconciler.swift` (`applyTransition`, `freeNodes`)
- Test: `Tests/BlinkTests/TransitionTests.swift`

**Interfaces:**
- Consumes: Task 1 — `Transform2D(translation:)`; Task 2 — `RenderTree.beginRemoval`; `UnitPoint` (TransformModifiers.swift), `Reconciler.match/place/children/finish/animation/time`, `tree.modelPaint`, `setPaint/setOffset/setTransform(…animation:time:)`.
- Produces: `enum Edge { top, leading, bottom, trailing }`; `struct TransitionState` (`opacity`, `scale`, `anchor`, `offset`, `shift`, `isIdentity`); `struct AnyTransition` (`insertion`, `removal`, `.identity`, `.opacity`, `.scale`, `.scale(scale:anchor:)`, `.move(edge:)`, `.offset(x:y:)`, `.slide`, `.asymmetric(insertion:removal:)`, `combined(with:)`); `View.transition(_:)` → `_TransitionModifier<Self>`; `Reconciler.applyTransition(_:_:animation:)`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/TransitionTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Полоса 20×20 сверху и под ней — вторая (цель тапа) с переходом, пока show.
private struct Pair: View {
  var show: Bool
  var transition: AnyTransition = .opacity
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 20, height: 20)
      if show { Rectangle(fill: .white).frame(width: 20, height: 20).onTapGesture {}.transition(transition) }
    }
  }
}

@UIActor private func scene(_ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  return s
}

/// Нижняя полоса в snapshot'е: op rect'а с origin.y 20 (смещение и opacity уже учтены).
@UIActor private func lower(_ s: Scene) -> FrameSnapshot.Op? {
  s.source.snapshot.ops.first { $0.kind == .rect && $0.frame.origin.y == 20 }
}

@Test @UIActor func insertionAnimatesFromTheActiveState() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true)) }
  s.commit()
  #expect(lower(s) == nil)                                              // opacity 0 — не рисуется
  clock.now = 0.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  clock.now = 1.1; s.commit()
  #expect(lower(s)?.opacity == 1 && !s.tree.isAnimating)
}

@Test @UIActor func removalLeavesAGhostThatFadesWithoutTargets() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: true)); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: false)) }
  s.commit()
  #expect(s.tree.count == nodes && s.tree.nodes.contains { $0.flags.contains(.ghost) })   // элемента нет, нода осталась
  clock.now = 0.5; s.commit()
  #expect(abs((lower(s)?.opacity ?? 0) - 0.5) < 1e-4)
  #expect(!s.source.snapshot.ops.contains { $0.kind == .hit })          // призрак не цель
  clock.now = 1.1; s.commit()
  #expect(lower(s) == nil && s.tree.count == nodes - 4 && !s.tree.isAnimating)   // обёртка, жест, frame, rect
}

@Test @UIActor func withoutAnimationTransitionsDoNothing() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false)); s.commit()
  let nodes = s.tree.count
  s.setContent(Pair(show: true)); s.commit()
  #expect(lower(s)?.opacity == 1)
  s.setContent(Pair(show: false)); s.commit()
  #expect(s.tree.count == nodes && lower(s) == nil)
}

/// .move(edge: .leading): при вставке — на свою ширину (20) левее, к тождеству. Screen-преобразование берём из snapshot'а.
@Test @UIActor func moveEdgeUsesTheNodesOwnSize() throws {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: false, transition: .move(edge: .leading))); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true, transition: .move(edge: .leading))) }
  s.commit()
  clock.now = 0.5; s.commit()
  let snap = s.source.snapshot
  let op = try #require(snap.ops.first { $0.kind == .rect && $0.transform != 0 })
  var screen = ContiguousArray<Affine2D>(), shifts = ContiguousArray<SIMD2<Float>>()
  snap.screenTransforms(deltas: [], into: &screen, shifts: &shifts)
  #expect(screen[Int(op.transform)].bounds(op.frame) == Rect(x: -10, y: 20, width: 20, height: 20))
}

@Test func transitionCombinatorsComposeStates() {
  let t = AnyTransition.move(edge: .top).combined(with: .opacity)
  #expect(t.insertion == TransitionState(opacity: 0, shift: SIMD2(0, -1)) && t.removal == t.insertion)
  let a = AnyTransition.asymmetric(insertion: .opacity, removal: .scale(scale: 0.5, anchor: .top))
  #expect(a.insertion == TransitionState(opacity: 0))
  #expect(a.removal == TransitionState(scale: SIMD2(0.5, 0.5), anchor: SIMD2(0.5, 0)))
  #expect(AnyTransition.slide.insertion.shift == SIMD2(-1, 0) && AnyTransition.slide.removal.shift == SIMD2(1, 0))
  #expect(AnyTransition.identity.insertion.isIdentity && !AnyTransition.scale.removal.isIdentity)
}

/// Быстро убрать и вернуть: призрак доигрывает, новая нода встаёт на место живых — рядом с ним.
@Test @UIActor func reinsertionDuringRemovalPlacesTheNewNodeAmongLiveOnes() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Pair(show: true)); s.commit()
  let nodes = s.tree.count
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: false)) }
  s.commit()
  clock.now = 0.2
  withAnimation(.linear(duration: 1)) { s.setContent(Pair(show: true)) }
  s.commit()
  #expect(s.tree.count == nodes + 4)                                    // призрак + новая
  clock.now = 3; s.commit()
  #expect(s.tree.count == nodes && lower(s)?.opacity == 1)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `AnyTransition`, `TransitionState`, `.transition`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/Transition.swift`:

```swift
/// Край для `.move(edge:)` (решение 3 плана 9).
public enum Edge: Sendable { case top, leading, bottom, trailing }

/// Состояние перехода (решение 3 плана 9): откуда нода приходит или куда уходит. opacity умножает поддерево, scale —
/// вокруг anchor (доли frame), offset — в точках, shift — в долях своего frame. Тождество ничего не меняет.
public struct TransitionState: Equatable, Sendable {
  public var opacity: Float
  public var scale: SIMD2<Float>
  public var anchor: SIMD2<Float>
  public var offset: SIMD2<Float>
  public var shift: SIMD2<Float>
  public init(opacity: Float = 1, scale: SIMD2<Float> = SIMD2(1, 1), anchor: SIMD2<Float> = SIMD2(0.5, 0.5),
              offset: SIMD2<Float> = .zero, shift: SIMD2<Float> = .zero) {
    self.opacity = opacity; self.scale = scale; self.anchor = anchor; self.offset = offset; self.shift = shift
  }
  public var isIdentity: Bool { opacity == 1 && scale == SIMD2(1, 1) && offset == .zero && shift == .zero }

  /// Оба сразу: opacity и масштаб перемножаются, смещения складываются, якорь — у того, кто масштабирует.
  func combined(with o: TransitionState) -> TransitionState {
    TransitionState(opacity: opacity * o.opacity, scale: scale * o.scale,
                    anchor: scale == SIMD2(1, 1) ? o.anchor : anchor, offset: offset + o.offset, shift: shift + o.shift)
  }
}

/// Переход вставки и удаления (решение 3 плана 9) — как AnyTransition у SwiftUI. Работает только в анимированной
/// транзакции (withAnimation, `.animation(_:value:)`): без анимации нода приходит и уходит сразу.
public struct AnyTransition: Equatable, Sendable {
  public var insertion: TransitionState
  public var removal: TransitionState
  public init(insertion: TransitionState, removal: TransitionState) { self.insertion = insertion; self.removal = removal }

  static func symmetric(_ s: TransitionState) -> AnyTransition { AnyTransition(insertion: s, removal: s) }

  public static let identity = symmetric(TransitionState())
  public static let opacity = symmetric(TransitionState(opacity: 0))
  public static let scale = scale(scale: 0)
  public static func scale(scale s: Float, anchor: UnitPoint = .center) -> AnyTransition {
    symmetric(TransitionState(scale: SIMD2(s, s), anchor: SIMD2(anchor.x, anchor.y)))
  }
  /// Приход с края и уход к нему — на свой размер.
  public static func move(edge: Edge) -> AnyTransition {
    let shift: SIMD2<Float> = switch edge {
    case .leading: SIMD2(-1, 0)
    case .trailing: SIMD2(1, 0)
    case .top: SIMD2(0, -1)
    case .bottom: SIMD2(0, 1)
    }
    return symmetric(TransitionState(shift: shift))
  }
  public static func offset(x: Float = 0, y: Float = 0) -> AnyTransition { symmetric(TransitionState(offset: SIMD2(x, y))) }
  /// Приходит слева, уходит вправо.
  public static let slide = asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .trailing))
  public static func asymmetric(insertion: AnyTransition, removal: AnyTransition) -> AnyTransition {
    AnyTransition(insertion: insertion.insertion, removal: removal.removal)
  }
  public func combined(with other: AnyTransition) -> AnyTransition {
    AnyTransition(insertion: insertion.combined(with: other.insertion), removal: removal.combined(with: other.removal))
  }
}

/// Бокс элемента перехода: переход последнего прохода — его состояние ухода нужно, когда элемент удаляют.
final class TransitionBox: ElementBox {
  var transition = AnyTransition.identity
}

/// Переход поддерева (решение 3 плана 9): обёртка .zstack. Новая под анимацией прохода — встаёт в insertion и едет к
/// тождеству (с якорем insertion); уходящая под анимацией — едет в removal призраком (Reconciler.freeNodes). Обёртка —
/// как у opacity/offset: tight-constraints родителя ребёнку приходят ослабленными.
public struct _TransitionModifier<Content: View>: PrimitiveView {
  let transition: AnyTransition
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { TransitionBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: TransitionBox.self)
    box.transition = view.transition
    let n = r.store.elements[Int(e)].node
    let insertion = view.transition.insertion
    if created, let animation = r.animation, !insertion.isIdentity {
      r.applyTransition(n, insertion, animation: nil)
      r.applyTransition(n, TransitionState(anchor: insertion.anchor), animation: animation)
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
  public func transition(_ t: AnyTransition) -> _TransitionModifier<Self> { .init(transition: t, content: self) }
}
```

`Sources/Blink/View/Reconciler.swift`:
- метод рядом с `setPaint/setLayout`:

```swift
  /// Состояние перехода на ноду обёртки (решение 3 плана 9): opacity — в paint, offset — смещение ноды, масштаб, якорь и
  /// сдвиг — её трансформ. animation nil — сразу.
  mutating func applyTransition(_ n: Int32, _ s: TransitionState, animation: Animation?) {
    var p = tree.modelPaint(n)
    p.opacity = s.opacity
    tree.setPaint(n, p, animation: animation, time: time)
    tree.setOffset(n, s.offset, animation: animation, time: time)
    tree.setTransform(n, Transform2D(scale: s.scale, anchor: s.anchor, translation: s.shift), animation: animation, time: time)
  }
```

- `freeNodes` — ветку с нодой заменить:

```swift
    if n != RenderTree.none {
      // Уход с переходом (решение 3 плана 9): под анимацией прохода нода обёртки едет в removal и остаётся призраком.
      // Приведение типа — только под анимацией: окно List при прокрутке удаляет строки без неё.
      if let animation, let box = store.boxes[Int(e)] as? TransitionBox, !box.transition.removal.isIdentity {
        applyTransition(n, box.transition.removal, animation: animation)
        tree.beginRemoval(n)
      } else {
        tree.removeSubtree(n)
      }
      return
    }
```

  и doc `removeElement` дополнить: «под анимацией прохода обёртка перехода уходит призраком (решение 3 плана 9)».

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `TransitionTests` и прежние `AnimationViewTests`, `ReconcilerTests`, `ForEachTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Transition.swift Sources/Blink/View/Reconciler.swift Tests/BlinkTests/TransitionTests.swift
git commit -m "feat: переходы вставки и удаления — AnyTransition, .transition, уход призраком" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 4: Неявная анимация `.animation(_:value:)`

**Files:**
- Create: `Sources/Blink/View/ImplicitAnimation.swift`
- Test: `Tests/BlinkTests/ImplicitAnimationTests.swift`

**Interfaces:**
- Consumes: `Reconciler.match/children/finish/animation`, `ElementBox`, Task 3 — `.transition`.
- Produces: `View.animation<V: Equatable>(_ animation: Animation?, value: V) -> _AnimationModifier<Self, V>`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ImplicitAnimationTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Полоса шириной width; цвет — от tag (value анимации — только width).
private struct Bar: View {
  var width: Float
  var tag = 0
  var animation: Animation? = .linear(duration: 1)
  var body: some View {
    Rectangle(fill: tag == 0 ? .white : .black).frame(width: width, height: 10).animation(animation, value: width)
  }
}

private struct Reveal: View {
  var show: Bool
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 20, height: 20)
      if show { Rectangle(fill: .white).frame(width: 20, height: 20).transition(.opacity) }
    }
    .animation(.linear(duration: 1), value: show)
  }
}

@UIActor private func scene(_ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  return s
}

@UIActor private func rect(_ s: Scene) -> FrameSnapshot.Op? { s.source.snapshot.ops.first { $0.kind == .rect } }

@Test @UIActor func changedValueAnimatesItsSubtree() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Bar(width: 20)); s.commit()
  s.setContent(Bar(width: 40)); s.commit()                             // без withAnimation
  clock.now = 0.5; s.commit()
  #expect(rect(s)?.frame.size.x == 30)
  clock.now = 1.1; s.commit()
  #expect(rect(s)?.frame.size.x == 40)
}

@Test @UIActor func unchangedValueLeavesOtherChangesImmediate() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Bar(width: 20)); s.commit()
  s.setContent(Bar(width: 20, tag: 1)); s.commit()
  #expect(s.source.snapshot.paint.first?.fill == .black && !s.tree.isAnimating)
}

@Test @UIActor func nilAnimationDisablesAnOuterTransaction() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Bar(width: 20, animation: nil)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Bar(width: 40, animation: nil)) }
  s.commit()
  #expect(rect(s)?.frame.size.x == 40 && !s.tree.isAnimating)
}

@Test @UIActor func implicitAnimationDrivesTransitions() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Reveal(show: false)); s.commit()
  s.setContent(Reveal(show: true)); s.commit()
  clock.now = 0.5; s.commit()
  #expect(s.source.snapshot.ops.contains { $0.kind == .rect && $0.frame.origin.y == 20 && abs($0.opacity - 0.5) < 1e-4 })
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `View.animation(_:value:)`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/ImplicitAnimation.swift`:

```swift
/// value прошлого прохода у `.animation(_:value:)`.
final class ValueBox<V: Equatable>: ElementBox {
  var value: V
  init(_ v: V) { value = v }
}

/// Неявная анимация (решение 4 плана 9, как `.animation(_:value:)` у SwiftUI): value отличается от прошлого прохода —
/// изменения анимируемых свойств, вставки и удаления в поддереве идут с `animation` (nil — без анимации, даже внутри
/// withAnimation); то же value — поддерево под анимацией прохода. Своя транзакция элемента внутри по-прежнему ближе.
/// Элемент без ноды.
public struct _AnimationModifier<Content: View, V: Equatable>: PrimitiveView {
  let animation: Animation?
  let value: V
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { ValueBox(view.value) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: ValueBox<V>.self)
    let changed = !created && box.value != view.value
    box.value = view.value
    let saved = r.animation
    if changed { r.animation = view.animation }
    r.children(of: e) { $0.child(view.content) }
    r.animation = saved
    r.finish(e)
  }
}

extension View {
  public func animation<V: Equatable>(_ animation: Animation?, value: V) -> _AnimationModifier<Self, V> {
    .init(animation: animation, value: value, content: self)
  }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `ImplicitAnimationTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/ImplicitAnimation.swift Tests/BlinkTests/ImplicitAnimationTests.swift
git commit -m "feat: неявная анимация .animation(_:value:) — поддерево под своей анимацией, когда value изменилось" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 5: Анимация раскладки (FLIP)

**Files:**
- Modify: `Sources/Blink/Tree/RenderTree.swift` (`LayoutFlip`, `flips`, `flipParents`, `recordLayoutAnimation`, `applyLayoutAnimations`, `free`), `Sources/Blink/View/Reconciler.swift` (`place`, `freeNodes`), `Sources/Blink/Tree/Scene.swift` (`commit`)
- Test: `Tests/BlinkTests/LayoutAnimationTests.swift`

**Interfaces:**
- Consumes: `RenderTree` (`frames`, `offsets`, `modelOffset`, `present`, `animations.start`, `refreshAnimatingFlag`), Task 2 — `ghost`; `Reconciler.place/freeNodes/animation/time`; `Scene.commit`.
- Produces: `RenderTree.recordLayoutAnimation(_ parent: Int32, animation: Animation, time: Double)`, `RenderTree.applyLayoutAnimations()`, `RenderTree.hasLayoutAnimations: Bool`; `Scene.commit` применяет их после layout.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/LayoutAnimationTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Столбец полос 20×20 по id.
private struct Rows: View {
  var items: [Int]
  var body: some View {
    VStack(spacing: 0) { ForEach(items, id: \.self) { _ in Rectangle(fill: .white).frame(width: 20, height: 20) } }
  }
}

@UIActor private func scene(_ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  return s
}

/// y нарисованных полос (frame + смещение) по порядку.
@UIActor private func drawn(_ s: Scene) -> [Float] {
  s.source.snapshot.ops.filter { $0.kind == .rect }.map(\.frame.origin.y).sorted()
}

@Test @UIActor func removalSlidesTheRestIntoPlace() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1, 2])) }
  s.commit()
  #expect(drawn(s) == [20, 40])                                         // остались, где были
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [10, 30])
  clock.now = 1.1; s.commit()
  #expect(drawn(s) == [0, 20] && !s.tree.isAnimating)
}

@Test @UIActor func insertionPushesSiblingsSmoothly() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [1, 2])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [0, 1, 2])) }
  s.commit()
  #expect(drawn(s) == [0, 0, 20])                                       // новая сразу на месте, соседи — ещё на старых
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [0, 10, 30])
}

@Test @UIActor func reorderSwapsSmoothly() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Rows(items: [1, 0])) }
  s.commit()
  clock.now = 0.5; s.commit()
  #expect(drawn(s) == [10, 10])                                         // встречаются посередине
}

@Test @UIActor func withoutAnimationNothingSlides() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Rows(items: [0, 1, 2])); s.commit()
  s.setContent(Rows(items: [1, 2])); s.commit()
  #expect(drawn(s) == [0, 20] && !s.tree.isAnimating && !s.tree.hasLayoutAnimations)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `hasLayoutAnimations` (и полосы прыгают).

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/RenderTree.swift` — типы и хранилище рядом с `settledGhosts`:

```swift
  /// Запись анимации раскладки (решение 5 плана 9): origin ребёнка до layout и анимация, с которой ему ехать.
  struct LayoutFlip: Sendable {
    var node: Int32
    var parent: Int32
    var origin: SIMD2<Float>
    var animation: Animation
    var time: Double
  }
  /// Записи FLIP текущего прохода и их родители (раз на родителя). Живут от реконсиляции до applyLayoutAnimations.
  var flips: ContiguousArray<LayoutFlip> = []
  var flipParents: ContiguousArray<Int32> = []

  public var hasLayoutAnimations: Bool { !flips.isEmpty }
```

методы (после `beginRemoval`):

```swift
  /// Список детей parent меняется под анимацией (решение 5 плана 9): запомнить origin'ы его разложенных живых детей —
  /// раз за проход. Строки List не участвуют: их frames отсчитаны от base окна, который сам едет при прокрутке.
  public mutating func recordLayoutAnimation(_ parent: Int32, animation: Animation, time: Double) {
    guard nodes[Int(parent)].kind != .list, !flipParents.contains(parent) else { return }
    flipParents.append(parent)
    var c = nodes[Int(parent)].firstChild
    while c != RenderTree.none {
      let k = Int(c)
      if nodes[k].flags.contains(.laidOut), !nodes[k].flags.contains(.ghost) {
        flips.append(LayoutFlip(node: c, parent: parent, origin: frames[k].origin, animation: animation, time: time))
      }
      c = nodes[k].nextSibling
    }
  }

  /// После layout (решение 5 плана 9): ребёнок, чей origin сдвинулся, получает смещение на разницу — presentation
  /// остаётся на старом месте — и едет к модели смещения. Без аллокаций при сохранённых ёмкостях.
  public mutating func applyLayoutAnimations() {
    var i = 0
    while i < flips.count {
      let f = flips[i]
      i += 1
      let n = Int(f.node)
      guard nodes[n].kind != .free, nodes[n].parent == f.parent, !nodes[n].flags.contains(.ghost) else { continue }
      let delta = f.origin - frames[n].origin
      guard delta != .zero else { continue }
      let model = modelOffset(f.node)                  // до сдвига: без идущей анимации модель — это presentation
      offsets[n] += delta
      if animations.start(f.node, .offset, current: present(f.node, .offset), to: SIMD4(model.x, model.y, 0, 0),
                          animation: f.animation, time: f.time) {
        nodes[n].flags.insert(.animating)
      } else {
        offsets[n] = model
      }
      paintGeneration &+= 1
    }
    flips.removeAll(keepingCapacity: true)
    flipParents.removeAll(keepingCapacity: true)
  }
```

в `free(_:)` перед `nodes[n] = Node(kind: .free, flags: [])`:

```swift
    if !flips.isEmpty { flips.removeAll { $0.node == i } }   // слот уйдёт новой ноде — её чужой origin не касается
```

`Sources/Blink/View/Reconciler.swift`:
- в `place(_:)` в ветке `if expected != n` первой строкой:

```swift
      if let animation { tree.recordLayoutAnimation(parentNode, animation: animation, time: time) }   // решение 5 плана 9
```

- в `freeNodes` в ветке `if n != RenderTree.none` первой строкой:

```swift
      if let animation, tree.nodes[Int(n)].parent != RenderTree.none {
        tree.recordLayoutAnimation(tree.nodes[Int(n)].parent, animation: animation, time: time)   // соседи съедут (FLIP)
      }
```

`Sources/Blink/Tree/Scene.swift` — в `commit()` после цикла `while true { … }` (до `transactions.removeAll`):

```swift
    // Анимация раскладки (решение 5 плана 9): после последнего layout сдвинувшиеся дети едут со старых мест.
    if tree.hasLayoutAnimations { tree.applyLayoutAnimations() }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `LayoutAnimationTests`, `TransitionTests`, прежние `ForEachTests`, `ListTests`, `SceneAnimationTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/RenderTree.swift Sources/Blink/View/Reconciler.swift Sources/Blink/Tree/Scene.swift Tests/BlinkTests/LayoutAnimationTests.swift
git commit -m "feat: анимация раскладки (FLIP) — соседи вставленной, удалённой и переставленной ноды едут, а не прыгают" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 6: Бенчмарк «200 уходов + 200 сдвигов»

**Files:**
- Create: `Tests/BlinkBenchmarks/TransitionBenchmark.swift`

**Interfaces:**
- Consumes: Tasks 2–5; `MallocCounter`, `withAnimation`, `Scene.clock`.
- Produces: строка `transitions 200: …` в `BENCH`; assert 0 malloc на кадре UIActor во время перехода (Release).

- [ ] **Step 1: Write the benchmark**

`Tests/BlinkBenchmarks/TransitionBenchmark.swift`:

```swift
import XCTest
@testable import Blink

/// Часы сцены, которые двигает бенчмарк.
@UIActor private final class TransitionClock { var now = 0.0 }

/// Полоса 4 pt с переходом opacity.
private struct FadeRow: View, Equatable {
  let i: Int
  var body: some View { Rectangle(fill: .white).frame(height: 4).transition(.opacity) }
}

private struct FadeList: View {
  var items: [Int]
  var body: some View { VStack(spacing: 0) { ForEach(items, id: \.self) { FadeRow(i: $0) } } }
}

final class TransitionBenchmark: XCTestCase {
  /// Подпроект 9: из 400 полос уходят 200 чётных (призраки гаснут), 200 нечётных съезжают на их места (FLIP). Кадр
  /// UIActor = tick призраков и смещений + layout + snapshot — 0 malloc в Release. Пружина за 300 кадров не оседает.
  func testTransitions200() async {
    let (median, allocs, ghosts, published) = await Task { @UIActor () -> (Double, Int, Int, Bool) in
      let clock = TransitionClock()
      let scene = Scene(viewport: SIMD2(393, 852))
      scene.clock = { clock.now }
      scene.setContent(FadeList(items: Array(0..<400)))
      scene.commit()
      let odd = (0..<400).filter { $0 % 2 == 1 }
      withAnimation(.spring(response: 4, dampingFraction: 0.3)) { scene.setContent(FadeList(items: odd)) }
      scene.commit()
      let ghosts = scene.tree.nodes.reduce(0) { $0 + ($1.flags.contains(.ghost) ? 1 : 0) }
      for _ in 0..<60 { clock.now += 1.0 / 120; scene.commit() }                        // прогрев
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
      return (frames[frames.count / 2], allocs, ghosts, published)
    }.value
    print("transitions 200: \(ghosts) ghosts + 200 slides, frame median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(ghosts, 200)
    XCTAssertTrue(published, "кадр перехода не опубликовал snapshot")
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "кадр перехода аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "transitions 200: UIActor > 4 ms")
    #endif
  }
}
```

- [ ] **Step 2: Run the benchmarks**

Run: `BENCH`
Expected: все бенчмарки проходят; есть строка `transitions 200: 200 ghosts + 200 slides, …, allocs 0 per frame`; прежние строки не хуже прошлой приёмки.

- [ ] **Step 3: Commit**

```bash
git add Tests/BlinkBenchmarks/TransitionBenchmark.swift
git commit -m "test: бенчмарк transitions 200 — призраки и FLIP без аллокаций на кадре" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 7: Демо — сцена «transitions» и Maestro

**Files:**
- Create: `Demo/Sources/TransitionsDemo.swift`, `Demo/Maestro/transitions.yaml`
- Modify: `Demo/Sources/AppDelegate.swift`

**Interfaces:**
- Consumes: Tasks 3–5 — `.transition`, `AnyTransition`, `.animation(_:value:)`, FLIP; `withAnimation`; `ZStack`, `Text`, `.onTapGesture`, `.flexGrow`.
- Produces: сцена `transitions` (`-BlinkScene transitions`; тап двумя пальцами — по кругу tree → declarative → text → list → anim → form → transitions → stress); Maestro-флоу.

- [ ] **Step 1: Write the demo scene**

`Demo/Sources/TransitionsDemo.swift`:

```swift
import Blink

/// Кнопка сцены: плашка с подписью, тап — действие. Подпись — элемент accessibility (Maestro тапает по ней).
struct DemoButton: View {
  let title: String
  let action: @UIActor () -> Void
  var body: some View {
    ZStack {
      Rectangle(fill: RGBA(r: 0.25, g: 0.3, b: 0.5), radius: 10)
      Text(title)
    }
    .frame(height: 44)
    .onTapGesture { action() }
    .flexGrow(1)
  }
}

/// Шапка под оверлеем, три кнопки, баннер (выезжает сверху под withAnimation) и столбец карточек: приходят слева с
/// opacity, уходят сжатием, соседи съезжают (FLIP) — всё под `.animation(.spring, value: items)`.
struct TransitionsScreen: View {
  @State private var items: [Int] = [0, 1, 2]
  @State private var next = 3
  @State private var banner = true

  var body: some View {
    VStack(spacing: 12) {
      Rectangle(fill: RGBA(r: 0.12, g: 0.12, b: 0.16)).frame(height: 150)
      HStack(spacing: 12) {
        DemoButton(title: "Добавить") { items.insert(next, at: 0); next += 1 }
        DemoButton(title: "Удалить") { if !items.isEmpty { items.removeLast() } }
        DemoButton(title: "Баннер") { withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { banner.toggle() } }
      }
      if banner {
        Rectangle(fill: RGBA(r: 0.95, g: 0.6, b: 0.25), radius: 14).frame(height: 60)
          .transition(.move(edge: .top).combined(with: .opacity))
      }
      VStack(spacing: 8) {
        ForEach(items, id: \.self) { i in
          Rectangle(fill: TransitionsScreen.color(i), radius: 10).frame(height: 44)
            .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                    removal: .scale.combined(with: .opacity)))
        }
      }
      .animation(.spring(response: 0.45, dampingFraction: 0.75), value: items)
    }
    .padding(16)
    .foregroundColor(RGBA(r: 0.95, g: 0.95, b: 0.97))
  }

  static func color(_ i: Int) -> RGBA {
    let h = Float(i % 8) / 8
    return RGBA(r: 0.4 + 0.5 * h, g: 0.7 - 0.4 * h, b: 0.9 - 0.3 * h)
  }
}

/// Сцена статична: commit'ы — от тапов и vsync'ов идущих анимаций.
@UIActor final class TransitionsDemo {
  nonisolated let scene: Scene
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  func start() {
    guard !started else { return }
    started = true
    scene.setContent(TransitionsScreen())
  }

  func stop() {}
}
```

`Demo/Sources/AppDelegate.swift` — как у сцены `form`:
- doc `DemoViewController`: «Восемь сцен … форма с островами UIKit и accessibility, переходы (вставка, удаление, сдвиг соседей), 20k rect в DisplayList.»; doc `attachScene` — list, anim, form и transitions подключаются с вводом;
- `Mode`: `case tree, declarative, text, list, anim, form, transitions, stress`;
- свойство `private let transitions = TransitionsDemo(viewport: SIMD2(393, 852))`;
- `isolated deinit`, `viewDidLayoutSubviews`, `attachScene()` — `transitions` в списки захвата, `transitions.stop()` в deinit, `transitions.scene.viewport = vp`, `if mode == .transitions { transitions.start() }`, `case .transitions: loop = try! host.attach(scene: transitions.scene)`;
- `refreshOverlay()`, перед `case .stress:`:

```swift
    case .transitions:
      let u = transitions.scene.stats
      label.text = String(format: " transitions  fps %.0f\(cfg)\n animate  avg %.2f  p99 %.2f ms\n build    avg %.2f  p99 %.2f ms\n layout   avg %.2f  p99 %.2f ms\n snapshot avg %.2f  p99 %.2f ms\n encode   avg %.2f  p99 %.2f ms",
                          r.fps, ms(u.average(.animate)), ms(u.p99(.animate)), ms(u.average(.build)), ms(u.p99(.build)),
                          ms(u.average(.layout)), ms(u.p99(.layout)), ms(u.average(.snapshot)), ms(u.p99(.snapshot)),
                          ms(r.average(.encode)), ms(r.p99(.encode)))
```

- [ ] **Step 2: Write the Maestro flow**

`Demo/Maestro/transitions.yaml`:

```yaml
# Сцена transitions на симуляторе (подпроект 9): кнопки — по подписям accessibility Blink; кадры — посреди переходов.
# Запуск: SIM=3F6FAC20-AB7F-4176-9E6A-711D6A01F826; xcrun simctl launch --terminate-running-process $SIM dev.blink.BlinkDemo -BlinkScene transitions
#         maestro --device $SIM test Demo/Maestro/transitions.yaml
appId: dev.blink.BlinkDemo
---
- extendedWaitUntil:
    visible: "Добавить"
    timeout: 10000
- tapOn: "Добавить"
- takeScreenshot: transitions-insert
- tapOn: "Удалить"
- takeScreenshot: transitions-remove
- tapOn: "Баннер"
- takeScreenshot: transitions-banner
```

- [ ] **Step 3: Build and run on the simulator**

Run: `DEMO`; затем `SIM=3F6FAC20-AB7F-4176-9E6A-711D6A01F826; xcrun simctl boot $SIM 2>/dev/null; xcrun simctl install $SIM Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app && xcrun simctl launch --terminate-running-process $SIM dev.blink.BlinkDemo -BlinkScene transitions` и `maestro --device $SIM test Demo/Maestro/transitions.yaml` (из scratch-каталога вне репозитория — скриншоты не коммитить).
Expected: BUILD SUCCEEDED; флоу зелёный; на скриншотах видны карточки в движении (смещённые или полупрозрачные), баннер в полёте. Приложить пути и описание в отчёт. На симуляторе текст Blink не рисуется (нет bindless) — подписи кнопок не видны, но Maestro находит их через accessibility.

- [ ] **Step 4: Commit**

```bash
git add Demo/Sources/TransitionsDemo.swift Demo/Sources/AppDelegate.swift Demo/Maestro/transitions.yaml
git commit -m "feat: демо — сцена transitions: приход, уход, сдвиг соседей, баннер; Maestro-флоу" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

## Приёмка

1. `TEST`, `TEST-IOS`, `BENCH` зелёные; в `BENCH` — `transitions 200: 200 ghosts + 200 slides, …, allocs 0 per frame`; прежние бенчмарки не хуже прошлой приёмки.
2. `DEMO` собирается; Maestro-флоу зелёный (кнопки достижимы, переходы завершаются без сбоев); движение в полёте проверяется на устройстве (п. 3).
3. На устройстве (шаг пользователя): iPhone 16 Pro, Release, сцена `transitions` — карточки приходят слева с проявлением, уходят сжатием, соседи плавно съезжают; баннер выезжает сверху и уезжает; 120 fps во время переходов; тапы по кнопкам работают и во время анимаций.
