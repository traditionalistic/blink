# Transforms Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 8 — трансформы нод, которые спек закладывал с самого начала (§4 «transforms», §7 «hit-test по frames + transforms»), а план 6 отложил: масштаб и поворот вокруг якоря в дереве, в snapshot'е, в инстансах и шейдерах, в hit-test'е; анимация трансформа; модификаторы `.scaleEffect` и `.rotationEffect`; бенчмарк «2k трансформов»; демо — плитки поворачиваются по фазе, карточка наклоняется за пальцем.

**Architecture:** Трансформ — свойство ноды (`Transform2D`: масштаб, поворот, якорь в долях frame) в side-массиве `RenderTree.transforms`; layout его не видит. `SnapshotBuilder` для ноды с нетождественным трансформом добавляет запись в дерево преобразований `FrameSnapshot.transforms` (`Transform {local, parent, scroll, cull, outer}`: своё `T(c)·R·S·T(−c)` в op-пространстве скролла ноды, запись предка, скролл, композиция с предками того же скролла, ближайшая запись из внешнего скролла), а op'ы ноды и поддерева несут её индекс; сами frames остаются в прежних координатах. Culling, clip, accessibility и острова считают по ограничивающему прямоугольнику образа в op-пространстве текущего скролла; clip-op несёт внешнюю часть цепочки. Экранные преобразования считаются в кадр со сдвигами скроллов (`screenTransforms`): render thread кладёт их в `DisplayList.transforms`, инстансы несут индекс, вершинные шейдеры применяют преобразование, SDF и AA считаются в локальных точках. Hit-test берёт те же экранные преобразования и применяет обратное. Масштаб и поворот — одно анимируемое свойство `.transform`.

**Tech Stack:** Swift 6 (strict concurrency), SIMD, Metal Shading Language, Swift Testing, XCTest-бенчмарки с `MallocCounter`, пиксельные тесты `PixelHarness`, xcodegen.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (разделы 2, 4, 6, 7, 9, 12). Подпроекты 1–7 в `main` (1e9dfc5): `RenderTree`, `Layout`, `FrameSnapshot`/`SnapshotBuilder` (с accessibility и островами), `HitTester`, `DisplayList`/`DisplayListBuilder`, `BatchBuilder`, `Renderer` + `Shaders.metal`, `AnimationTable`/`Animation`, модификаторы (`_OffsetModifier` — образец обёртки), бенчмарки, `MallocCounter`, демо с семью сценами.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac (Metal-пиксельные тесты идут на Mac; bindless-квады на симуляторе пропускаются, как раньше).
- Swift 6, strict concurrency; новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `HitTester.hit`, `DisplayListBuilder.build`, `BatchBuilder.build` остаются функциями входа; `Affine2D`/`Transform2D` — value-типы без состояния.
- Аллокации: прежние asserts не меняются (тихий commit 0 malloc, `anim 2k paint` 0 allocs на кадр, кадр render-стороны «только offset» 0 malloc, `text 2k` warm render 0 allocs, `list 100k a11y` тихий commit 0); новый бенчмарк — кадр UIActor с 2000 анимируемыми трансформами 0 malloc и кадр render thread (`nextFrame`) с 2000 преобразований 0 malloc, оба в Release.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс; asserts времени — только `#if os(iOS) && !targetEnvironment(simulator)`.
- Размеры: `Node` остаётся 28 байт, `MemoryLayout<PaintProps>.stride` остаётся 112; `RectInstance` — stride 112 (`transform: UInt32` на смещении 96, затем три `Float` паддинга), `QuadInstance` — stride 64 (`transform: UInt32` на 56 вместо `_pad: SIMD2<Float>`, `_pad: Float` на 60), `Affine2D` — 24 байта (`c0` 0, `c1` 8, `t` 16), `Uniforms` — 16. Буфер преобразований — vertex buffer index 3 у обоих пайплайнов.
- Числа: `AnimatableProperty.count = 17` (`.transform` — последний, значение `SIMD4(scale.x, scale.y, rotation, 0)`); якорь по умолчанию `(0.5, 0.5)`; поворот в радианах, положительный — по часовой (ось y вниз); вырожденное преобразование — `|det| ≤ 1e-12` (нет обратного); в шейдере масштаб для AA — `max(sqrt(|det|), 1e-4)`.
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`. `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. `-quiet` прячет сводку: счёт тестов брать из последнего `.xcresult` (`xcrun xcresulttool get test-results summary --path <.build/dd*/Logs/Test/…xcresult>`). `MallocCounter` — только из XCTest и никогда внутри autoclosure `XCTAssert…`.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях; SourceKit-диагностика устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Трансформ ноды — не матрица, а параметры.** Спек §4 держал `simd_float3x3` на ноду; здесь `Transform2D` (масштаб, поворот, якорь в долях frame) в side-массиве `RenderTree.transforms`: якорь зависит от frame, который знает только layout, а анимировать удобно параметры. Матрицу считает snapshot. Layout трансформ не видит — соседи не двигаются (как `offset`).
2. **Snapshot — дерево преобразований** (исполнение: ruling задачи 2). `FrameSnapshot.transforms: [FrameSnapshot.Transform]`, индекс 0 — корень; запись — `local = T(c)·R(θ)·S(s)·T(−c)` в op-пространстве скролла ноды (`c = frame.origin + anchor·frame.size`, frame — после смещения ноды), `parent` — запись ближайшего трансформированного предка, `scroll` — скролл, в op-пространстве которого лежит нода, `cull` — композиция с предками того же скролла. `Op.transform` — индекс записи; op'ы ноды и всего поддерева несут его, frames остаются в прежних координатах. Экранное преобразование инстанса `G_k = G_parent ∘ T(−c_k)·local_k·T(c_k)` (`c_k` — суммарный сдвиг скролла ноды и его предков) считается в кадр со сдвигами скроллов (`FrameSnapshot.screenTransforms`): статическую композицию через границу скролла не собрать — сдвиг между ними известен только в момент кадра (иначе контент под трансформированным предком ScrollView уезжал бы на (I − M)·δ).
3. **Culling, clip, accessibility, острова** — по ограничивающему прямоугольнику образа (`Affine2D.bounds`) в op-пространстве текущего скролла (`cull`: предки из внешних скроллов на него не влияют). `clipsChildren` под поворотом режет по этому прямоугольнику. Clip-op несёт индекс внешней части цепочки (`Transform.outer` — ближайшая запись из другого скролла; то, что вошло в `cull`, уже в его frame): hit-test и scissor берут экранный прямоугольник `G.bounds(frame − сдвиг)`. Скролл, трансформированный на своём уровне (явный признак, не `box == frame` — зеркальный flip даёт тот же прямоугольник), режет scissor по образу, а контент культит по всей нетрансформированной рамке. ponytail: повёрнутый clip — стенсил (v2); зеркало `UIScrollView`, контейнер accessibility скролла, UIView острова и элементы accessibility не поворачиваются — ставятся по нетрансформированной рамке или ограничивающему прямоугольнику.
4. **Рендер.** Инстанс несёт индекс преобразования (`RectInstance.transform`, `QuadInstance.transform`) — тот же, что у op'а. `DisplayListBuilder` в начале кадра заполняет `DisplayList.transforms` экранными преобразованиями (`screenTransforms` со сдвигами скроллов кадра); инстансы лежат в op-пространстве минус суммарный сдвиг, и G_k переводит их в экран. Вершинные шейдеры применяют преобразование; SDF и AA считаются в локальных точках, пиксель в них — `1 / (scale · sqrt|det M|)`. Повёрнутый или скошенный rect не идёт в непрозрачный проход (там нет AA); осевое преобразование (масштаб, зеркало: `c0.y == 0 && c1.x == 0`) остаётся непрозрачным — дробные края без AA там и так у нетрансформированных rect'ов (ruling финального ревью).
5. **Hit-test** — обратное экранное преобразование: `q = G_k⁻¹(p) + t` (t — сдвиг скроллов у op'а) → проверка frame. Вырожденное преобразование (масштаб 0) — не цель; такая нода и не рисуется (пустой ограничивающий прямоугольник).
6. **Анимация.** Одно анимируемое свойство `.transform` = `SIMD4(scale.x, scale.y, rotation, 0)` — масштаб и поворот одной записью, компоненты независимы; якорь пишется сразу. `setTransform(_:_:animation:time:)` и `modelTransform(_:)` — как у смещения.
7. **Декларативный слой:** `Angle` (`.degrees`, `.radians`), `UnitPoint` (`.center`, `.topLeading`, …), `.scaleEffect(_:anchor:)`, `.scaleEffect(x:y:anchor:)`, `.rotationEffect(_:anchor:)` — нода `.zstack` с `Transform2D` (тот же шаблон обёртки, что у `.offset`). Вложенные модификаторы — вложенные ноды, внешний применяется последним. Цель жеста внутри модификатора трансформа следует за образом; снаружи — хит по нетрансформированной рамке обёртки.
8. **Демо**: сцена `anim` — плитка поворачивается на 45° вместе с фазой (и тапом), карточка наклоняется на `drag.x / 12` градусов и увеличивается до 1.06, пока её тянут; возврат — пружиной.

## Отложено (не в этом плане)

Сдвиг-перекос, 3D и перспектива; повёрнутый clip (стенсил); зеркало `UIScrollView` и контейнер accessibility скролла внутри трансформа (остаются нетрансформированными); поворот и масштаб UIView островов — `UIView.transform` с аффинным преобразованием, переданным на main (сейчас остров встаёт в ограничивающий прямоугольник образа или в нетрансформированную рамку); анизотропный AA при неравномерном масштабе (`fwidth(d)` во фрагменте, запас вершин по осям); AA края квадов (повёрнутая картинка — ступеньки); растеризация глифов в масштабе трансформа (увеличенный текст мылится, как у CALayer); декод картинок в масштабе трансформа; `.transformEffect` с произвольной матрицей; слияние цепочки модификаторов трансформа в одну ноду; анимация якоря.

## File Structure

```
Sources/Blink/
  Tree/Transform.swift             Affine2D, Transform2D
  Tree/RenderTree.swift            (modify) transforms, setTransform, makeNode
  Tree/Animation.swift             (modify) AnimatableProperty.transform, count 17
  Tree/AnimationTable.swift        (modify) modelTransform, present/write .transform, комментарии про count
  Tree/FrameSnapshot.swift         (modify) Transform, transforms, screenTransforms, Op.transform, visit/visitScroll xform, culling по образу
  Tree/HitTest.swift               (modify) обратное преобразование
  Render/Instances.swift           (modify) RectInstance.transform + паддинг, QuadInstance.transform
  Render/Shaders.metal             (modify) Affine, применение в вершинных шейдерах, AA в локальных точках
  Render/DisplayList.swift         (modify) transforms, loadTransforms, addTransform
  Tree/DisplayListBuilder.swift    (modify) индексы преобразований у инстансов, culling текста/картинок по образу
  Render/BatchBuilder.swift        (modify) FrameBatches.transforms, трансформированный rect — не непрозрачный
  Render/Renderer.swift            (modify) кольцо буферов преобразований, vertex buffer 3
  View/TransformModifiers.swift    Angle, UnitPoint, _TransformModifier, scaleEffect, rotationEffect
Tests/BlinkTests/
  TransformTests.swift, SnapshotTransformTests.swift, TransformViewTests.swift
  InstancesTests.swift, DisplayListBuilderTests.swift, BatchBuilderTests.swift, RendererPixelTests.swift, QuadPixelTests.swift (modify)
Tests/BlinkBenchmarks/
  AnimationBenchmark.swift         (modify) anim 2k transform
Demo/Sources/
  AnimDemo.swift                   (modify) поворот плиток, наклон карточки
```

---

### Task 1: `Affine2D`, `Transform2D`, трансформы в дереве и их анимация

**Files:**
- Create: `Sources/Blink/Tree/Transform.swift`
- Modify: `Sources/Blink/Tree/RenderTree.swift` (`transforms`, `makeNode`, `setTransform`)
- Modify: `Sources/Blink/Tree/Animation.swift` (`AnimatableProperty.transform`, `count`)
- Modify: `Sources/Blink/Tree/AnimationTable.swift` (`modelTransform`, `present`, `write`, комментарии про 16 свойств)
- Test: `Tests/BlinkTests/TransformTests.swift`

**Interfaces:**
- Consumes: `Rect`, `RenderTree` (`makeNode`, `paintGeneration`, `animations`, `refreshAnimatingFlag`, `present`/`write`), `Animation`.
- Produces:
  - `struct Affine2D: Equatable, Sendable` — `c0, c1, t: SIMD2<Float>`, `static let identity`, `linear(_:)`, `apply(_:)`, `concatenating(_:)` (self ∘ o), `inverted() -> Affine2D?`, `bounds(_: Rect) -> Rect`
  - `struct Transform2D: Equatable, Sendable` — `scale: SIMD2<Float>`, `rotation: Float`, `anchor: SIMD2<Float>`, `static let identity`, `isIdentity`, `affine(in: Rect) -> Affine2D`
  - `RenderTree.transforms: ContiguousArray<Transform2D>`, `setTransform(_:_:)`, `setTransform(_:_:animation:time:)`, `modelTransform(_:) -> Transform2D`
  - `AnimatableProperty.transform`, `AnimatableProperty.count == 17`

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/TransformTests.swift`:

```swift
import Testing
@testable import Blink

private func close(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool { abs(a.x - b.x) < 1e-4 && abs(a.y - b.y) < 1e-4 }

@Test func affineAppliesComposesInvertsAndBounds() throws {
  let box = Rect(x: 10, y: 10, width: 20, height: 20)
  let a = Transform2D(scale: SIMD2(2, 2)).affine(in: box)                // вокруг центра (20, 20)
  #expect(a.apply(SIMD2(10, 10)) == SIMD2(0, 0) && a.apply(SIMD2(20, 20)) == SIMD2(20, 20))
  #expect(a.bounds(box) == Rect(x: 0, y: 0, width: 40, height: 40))
  let r = Transform2D(rotation: .pi / 2, anchor: .zero).affine(in: Rect(x: 0, y: 0, width: 10, height: 10))
  #expect(close(r.apply(SIMD2(10, 0)), SIMD2(0, 10)))                   // по часовой при оси y вниз
  let inv = try #require(a.inverted())
  #expect(close(inv.apply(a.apply(SIMD2(3, 7))), SIMD2(3, 7)))
  let both = r.concatenating(a)                                          // сначала масштаб, потом поворот
  #expect(close(both.apply(SIMD2(10, 10)), r.apply(a.apply(SIMD2(10, 10)))))
  #expect(Transform2D(scale: .zero).affine(in: box).inverted() == nil)
  #expect(Transform2D.identity.isIdentity && Transform2D(anchor: .zero).isIdentity && !Transform2D(rotation: 0.1).isIdentity)
}

@Test func transformAnimatesScaleAndRotationAndWritesAnchorAtOnce() {
  var t = RenderTree()
  let n = t.makeNode(.rect)
  #expect(t.transforms[Int(n)] == .identity)
  let target = Transform2D(scale: SIMD2(2, 2), rotation: 1, anchor: .zero)
  t.setTransform(n, target, animation: .linear(duration: 1), time: 0)
  #expect(t.transforms[Int(n)].anchor == .zero && t.transforms[Int(n)].scale == SIMD2(1, 1))   // едет от presentation
  #expect(t.modelTransform(n) == target && t.isAnimating)
  t.tickAnimations(at: 0.5)
  #expect(abs(t.transforms[Int(n)].scale.x - 1.5) < 1e-4 && abs(t.transforms[Int(n)].rotation - 0.5) < 1e-4)
  t.tickAnimations(at: 1)
  #expect(t.transforms[Int(n)] == target && !t.isAnimating)
  let g = t.paintGeneration
  t.setTransform(n, target)                                                // та же модель — no-op
  #expect(t.paintGeneration == g)
  t.setTransform(n, .identity)
  #expect(t.transforms[Int(n)] == .identity && t.paintGeneration == g + 1)
}

@Test func freedSlotStartsWithIdentityTransform() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let n = t.makeNode(.rect)
  t.appendChild(n, to: root)
  t.setTransform(n, Transform2D(rotation: 1), animation: .linear(duration: 1), time: 0)
  t.removeSubtree(n)
  #expect(!t.isAnimating)
  let m = t.makeNode(.rect)
  #expect(m == n && t.transforms[Int(m)] == .identity)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `Transform2D`, `Affine2D`, `RenderTree.transforms`, `setTransform`, `modelTransform`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Transform.swift`:

```swift
import Foundation   // cos, sin

/// Аффинное преобразование плоскости (решение 2 плана 8): p ↦ c0·p.x + c1·p.y + t — столбцы линейной части и сдвиг.
/// Зеркало `Affine` в Shaders.metal, 24 байта.
@frozen public struct Affine2D: Equatable, Sendable {
  public var c0: SIMD2<Float>
  public var c1: SIMD2<Float>
  public var t: SIMD2<Float>
  public init(c0: SIMD2<Float>, c1: SIMD2<Float>, t: SIMD2<Float>) { self.c0 = c0; self.c1 = c1; self.t = t }
  public static let identity = Affine2D(c0: SIMD2(1, 0), c1: SIMD2(0, 1), t: .zero)

  /// Линейная часть — без сдвига.
  @inlinable public func linear(_ v: SIMD2<Float>) -> SIMD2<Float> { c0 * v.x + c1 * v.y }
  @inlinable public func apply(_ p: SIMD2<Float>) -> SIMD2<Float> { linear(p) + t }

  /// self ∘ o: сначала o, потом self.
  public func concatenating(_ o: Affine2D) -> Affine2D {
    Affine2D(c0: linear(o.c0), c1: linear(o.c1), t: apply(o.t))
  }

  /// Обратное преобразование; nil — вырожденное (масштаб 0 по какой-то оси, решение 5).
  public func inverted() -> Affine2D? {
    let det = c0.x * c1.y - c1.x * c0.y
    guard abs(det) > 1e-12 else { return nil }
    let i0 = SIMD2(c1.y, -c0.y) / det, i1 = SIMD2(-c1.x, c0.x) / det
    return Affine2D(c0: i0, c1: i1, t: -(i0 * t.x + i1 * t.y))
  }

  /// Ограничивающий прямоугольник образа r: culling, clip, accessibility, острова (решение 3).
  public func bounds(_ r: Rect) -> Rect {
    let a = apply(r.origin), b = apply(SIMD2(r.maxX, r.y)), c = apply(SIMD2(r.x, r.maxY)), d = apply(r.origin + r.size)
    let lo = pointwiseMin(pointwiseMin(a, b), pointwiseMin(c, d))
    let hi = pointwiseMax(pointwiseMax(a, b), pointwiseMax(c, d))
    return Rect(origin: lo, size: hi - lo)
  }
}

/// Трансформ ноды (решение 1 плана 8): масштаб и поворот вокруг якоря — доли её frame, (0.5, 0.5) — центр. Layout его
/// не видит; рисование, culling и hit-test — видят. Поворот в радианах, положительный — по часовой (ось y вниз).
@frozen public struct Transform2D: Equatable, Sendable {
  public var scale: SIMD2<Float>
  public var rotation: Float
  public var anchor: SIMD2<Float>
  public init(scale: SIMD2<Float> = SIMD2(1, 1), rotation: Float = 0, anchor: SIMD2<Float> = SIMD2(0.5, 0.5)) {
    self.scale = scale; self.rotation = rotation; self.anchor = anchor
  }
  public static let identity = Transform2D()

  /// Якорь у тождества ни на что не влияет.
  @inlinable public var isIdentity: Bool { scale == SIMD2(1, 1) && rotation == 0 }

  /// p ↦ c + R·S·(p − c), c — якорь в frame.
  public func affine(in frame: Rect) -> Affine2D {
    let c = frame.origin + anchor * frame.size
    let cs = cos(rotation), sn = sin(rotation)
    let c0 = SIMD2(cs, sn) * scale.x, c1 = SIMD2(-sn, cs) * scale.y
    return Affine2D(c0: c0, c1: c1, t: c - (c0 * c.x + c1 * c.y))
  }
}
```

`Sources/Blink/Tree/Animation.swift` — в `AnimatableProperty`: `case offset` → `case offset, transform`; `count` → `17`, doc рядом с `count` не трогать.

`Sources/Blink/Tree/AnimationTable.swift`:
- комментарий к `key` — «property 5 бит (нужно 5, count == 17)»; к `hasAny` — «до 17 поисков», «все 17 поисков»;
- `modelTransform` — после `modelOffset`:

```swift
  /// Модель трансформа: presentation с целью идущей анимации масштаба и поворота (решение 6 плана 8).
  public func modelTransform(_ i: Int32) -> Transform2D {
    var m = transforms[Int(i)]
    guard nodes[Int(i)].flags.contains(.animating), let t = animations.target(i, .transform) else { return m }
    m.scale = SIMD2(t.x, t.y)
    m.rotation = t.z
    return m
  }
```

- `present` и `write` заменить на:

```swift
  func present(_ i: Int32, _ p: AnimatableProperty) -> SIMD4<Float> {
    switch p {
    case .offset:
      let o = offsets[Int(i)]
      return SIMD4(o.x, o.y, 0, 0)
    case .transform:
      let t = transforms[Int(i)]
      return SIMD4(t.scale.x, t.scale.y, t.rotation, 0)
    default:
      return p.isLayout ? p.get(layoutProps[Int(i)]) : p.get(paint[Int(i)])
    }
  }

  mutating func write(_ i: Int32, _ p: AnimatableProperty, _ v: SIMD4<Float>) {
    let n = Int(i)
    switch p {
    case .offset: offsets[n] = SIMD2(v.x, v.y)
    case .transform:
      transforms[n].scale = SIMD2(v.x, v.y)
      transforms[n].rotation = v.z
    default:
      if p.isLayout { p.set(&layoutProps[n], v) } else { p.set(&paint[n], v) }
    }
  }
```

`Sources/Blink/Tree/RenderTree.swift`:
- свойство рядом с `offsets`:

```swift
  /// Трансформ ноды и её поддерева (решение 1 плана 8): масштаб и поворот вокруг якоря; layout не видит. По ноде.
  public internal(set) var transforms: ContiguousArray<Transform2D> = []
```

- в `makeNode`: в ветке свободного слота `transforms[i] = .identity` (рядом с `offsets[i] = .zero`), в ветке append — `transforms.append(.identity)`;
- после `setOffset(_:_:animation:time:)`:

```swift
  /// Без анимации: как setLayout(_:_:).
  public mutating func setTransform(_ i: Int32, _ t: Transform2D) { setTransform(i, t, animation: nil, time: 0) }

  /// Трансформ ноды (решение 6 плана 8): layout не трогает, snapshot пересобирается по paintGeneration. Масштаб и
  /// поворот — одно анимируемое свойство `.transform`, якорь пишется сразу. `time` — как у setLayout: часы
  /// tickAnimations, у сцены — `Scene.animationStartTime()`.
  public mutating func setTransform(_ i: Int32, _ t: Transform2D, animation: Animation?, time: Double) {
    let n = Int(i)
    if animation == nil && !nodes[n].flags.contains(.animating) {
      guard transforms[n] != t else { return }
      transforms[n] = t
      paintGeneration &+= 1
      return
    }
    guard modelTransform(i) != t else { return }
    transforms[n].anchor = t.anchor
    let target = SIMD4<Float>(t.scale.x, t.scale.y, t.rotation, 0)
    if let animation, animations.start(i, .transform, current: present(i, .transform), to: target, animation: animation,
                                       time: time) {
      nodes[n].flags.insert(.animating)
    } else {
      animations.cancel(i, .transform)
      transforms[n] = t
    }
    refreshAnimatingFlag(i)
    paintGeneration &+= 1
  }
```

- doc у `paintGeneration`: «…смещения ноды (setOffset), трансформа (setTransform) и на каждом tickAnimations, где едет paint-, offset- или transform-свойство…».

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`
Expected: PASS — все тесты, включая `TransformTests` и прежние `AnimationTests`/`AnimationTableTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Transform.swift Sources/Blink/Tree/RenderTree.swift Sources/Blink/Tree/Animation.swift Sources/Blink/Tree/AnimationTable.swift Tests/BlinkTests/TransformTests.swift
git commit -m "feat: Transform2D и Affine2D — масштаб и поворот ноды вокруг якоря, анимируемые одной записью" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 2: Трансформы в snapshot'е и hit-test'е

> **Исполнено иначе (ruling задачи 2):** плоский список аффинных преобразований ниже неверен для трансформированного предка прокрученного ScrollView — контент уезжал на (I − M)·δ, hit-test попадал не в ту строку. В коде — дерево записей `FrameSnapshot.Transform {local, parent, scroll, cull, outer}` и `screenTransforms` (решения 2–5); `outer` — ближайшая запись из внешнего скролла: clip-op несёт её, когда запись ноды на уровне скролла clip'а (остальное уже в его frame через `cull`), и саму запись, когда она из внешнего скролла. Код задачи ниже оставлен как история первого шага.

**Files:**
- Modify: `Sources/Blink/Tree/FrameSnapshot.swift` (`transforms`, `reset`, `Op.transform`, `visit`, `visitScroll`)
- Modify: `Sources/Blink/Tree/HitTest.swift`
- Test: `Tests/BlinkTests/SnapshotTransformTests.swift`

**Interfaces:**
- Consumes: Task 1 — `Transform2D.affine(in:)`, `isIdentity`, `Affine2D.concatenating/bounds/inverted/apply`, `RenderTree.transforms`, `setTransform`.
- Produces:
  - `FrameSnapshot.transforms: ContiguousArray<Affine2D>` — `[.identity]` у пустого snapshot'а и после `reset()`
  - `FrameSnapshot.Op.transform: Int32` (0 — тождество); `Op.init(kind:node:paint:opacity:frame:transform: = 0)`
  - `HitTester.hit` учитывает преобразования

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/SnapshotTransformTests.swift`:

```swift
import Testing
@testable import Blink

/// Корень 100×100 выравнивает по центру: цель 20×20 (40…60) с hitID 5 и белой заливкой.
private func centered(_ transform: Transform2D) -> (tree: RenderTree, root: Int32, target: Int32) {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let target = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 20), maxSize: SIMD2(20, 20)),
                          paint: PaintProps(fill: .white, hitID: 5, hitMask: .tap))
  t.appendChild(target, to: root)
  t.setTransform(target, transform)
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  return (t, root, target)
}

private func snap(_ t: RenderTree, _ root: Int32, accessibility: Bool = false) -> FrameSnapshot {
  var s = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), accessibility: accessibility, into: &s)
  return s
}

@Test func transformedNodeKeepsItsFrameAndCarriesTheAffine() throws {
  let c = centered(Transform2D(scale: SIMD2(2, 2)))
  let s = snap(c.tree, c.root, accessibility: true)
  let rect = try #require(s.ops.first { $0.kind == .rect })
  #expect(rect.node == c.target && rect.frame == Rect(x: 40, y: 40, width: 20, height: 20) && rect.transform == 1)
  #expect(s.transforms.count == 2 && s.transforms[0] == .identity)
  #expect(s.transforms[1].bounds(rect.frame) == Rect(x: 30, y: 30, width: 40, height: 40))
  #expect(s.ops.first { $0.kind == .hit }?.transform == 1)
  let element = try #require(s.accessibility.first)                    // accessibility — по образу
  #expect(element.origin == SIMD2(30, 30) && element.size == SIMD2(40, 40))
  #expect(snap(centered(.identity).tree, centered(.identity).root).transforms == [.identity])
}

@Test func hitTestInvertsTheTransform() {
  let scaled = centered(Transform2D(scale: SIMD2(2, 2)))
  let s = snap(scaled.tree, scaled.root)
  #expect(HitTester.hit(s, at: SIMD2(33, 33), mask: .tap) == 5)        // вне исходных 40…60, внутри образа 30…70
  #expect(HitTester.hit(s, at: SIMD2(28, 50), mask: .tap) == nil)
  let rotated = centered(Transform2D(rotation: .pi / 4))
  let r = snap(rotated.tree, rotated.root)
  #expect(HitTester.hit(r, at: SIMD2(50, 37), mask: .tap) == 5)        // верх ромба: |dx| + |dy| = 13 < 14.1
  #expect(HitTester.hit(r, at: SIMD2(41, 41), mask: .tap) == nil)      // угол исходного квадрата — вне ромба
  let zero = centered(Transform2D(scale: .zero))
  let z = snap(zero.tree, zero.root)
  #expect(z.ops.isEmpty && HitTester.hit(z, at: SIMD2(50, 50), mask: .tap) == nil)   // вырожденный: ни op'ов, ни цели
}

/// Обёртка (zstack по размеру ребёнка) и ребёнок, оба ×2 вокруг общего центра (50, 50): вместе ×4.
@Test func nestedTransformsCompose() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack, layout: LayoutProps(alignment: SIMD2(0.5, 0.5)))
  let wrap = t.makeNode(.zstack)
  let leaf = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(20, 20), maxSize: SIMD2(20, 20)), paint: PaintProps(fill: .white))
  t.appendChild(wrap, to: root); t.appendChild(leaf, to: wrap)
  t.setTransform(wrap, Transform2D(scale: SIMD2(2, 2)))
  t.setTransform(leaf, Transform2D(scale: SIMD2(2, 2)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  let s = snap(t, root)
  let rect = try #require(s.ops.first { $0.kind == .rect })
  #expect(s.transforms.count == 3 && rect.transform == 2)
  #expect(s.transforms[2].bounds(rect.frame) == Rect(x: 10, y: 10, width: 80, height: 80))
}

/// Скролл 100×100, строки по 50 pt с целями 1…10; строка 3 (op-пространство 150…200) сжата вдвое вокруг центра (50, 175):
/// образ 25…75 × 162.5…187.5; при смещении 150 на экране — 25…75 × 12.5…37.5.
@Test func scrollShiftComesBeforeTheInverse() {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  var rows: [Int32] = []
  for k in 0..<10 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)),
                       paint: PaintProps(fill: .white, hitID: UInt32(k + 1), hitMask: .tap))
    t.appendChild(r, to: s); rows.append(r)
  }
  t.setTransform(rows[3], Transform2D(scale: SIMD2(0.5, 0.5)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 150))
  let snap = snap(t, root)
  #expect(HitTester.hit(snap, at: SIMD2(50, 25), mask: .tap) == 4)
  #expect(HitTester.hit(snap, at: SIMD2(10, 25), mask: .tap) == nil)  // в исходной рамке строки 3, но вне её образа
  #expect(HitTester.hit(snap, at: SIMD2(50, 75), mask: .tap) == 5)    // соседняя строка не тронута
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `FrameSnapshot.transforms`, `Op.transform`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/FrameSnapshot.swift`:

В `Op` — поле после `frame` и init:

```swift
    /// Индекс в `transforms` (решение 2 плана 8): преобразование op-пространства, в котором лежит frame; 0 — тождество.
    public var transform: Int32
    public init(kind: OpKind, node: Int32, paint: Int32, opacity: Float, frame: Rect, transform: Int32 = 0) {
      self.kind = kind; self.node = node; self.paint = paint; self.opacity = opacity; self.frame = frame
      self.transform = transform
    }
```

Свойство — после `islands`:

```swift
  /// Преобразования кадра (решение 2 плана 8): op.transform — индекс сюда; 0 — тождество, есть всегда.
  public internal(set) var transforms: ContiguousArray<Affine2D> = [.identity]
```

В `reset()`: `transforms.removeAll(keepingCapacity: true); transforms.append(.identity)`.

Doc `SnapshotBuilder.build` дополнить: «Трансформ ноды (решение 2 плана 8): op'ы ноды и поддерева несут индекс преобразования в `transforms`, frames — в прежних координатах; culling, clip, accessibility и острова — по ограничивающему прямоугольнику образа.» В `build` — вызов `visit(… scroll: -1, xform: 0, access: …)`.

`visit` — параметр `xform: Int32` после `scroll`; начало тела после `let frame = …`:

```swift
    // Трансформ (решение 2 плана 8): op'ы ноды и поддерева — в прежних координатах плюс индекс преобразования;
    // culling, clip, accessibility и острова — по ограничивающему прямоугольнику образа (решение 3).
    var xform = xform
    let tf = tree.transforms[n]
    if !tf.isIdentity {
      let a = out.transforms[Int(xform)].concatenating(tf.affine(in: frame))
      out.transforms.append(a)
      xform = Int32(out.transforms.count - 1)
    }
    let box = xform == 0 ? frame : out.transforms[Int(xform)].bounds(frame)
```

и в остальном теле `visit`:
- hit-op: условие `box.intersects(clip)`, op — `Op(kind: .hit, …, frame: frame, transform: xform)`;
- `accessibility(tree, i, frame: box, clip: clip, …)` (сам `accessibility(…)` не меняется);
- `.text` и `.image`: условие `box.intersects(clip)`, op — с `transform: xform`;
- `.island`: условие `box.intersects(clip)`, `containerOrigin(box, …)`, `size: box.size` в обеих записях;
- rect: после вычисления `bound` (с тенью) — `if xform != 0 { bound = out.transforms[Int(xform)].bounds(bound) }`, op — с `transform: xform`;
- `visitScroll(tree, i, frame: frame, opacity: a, clip: clip, parent: scroll, xform: xform, access: access, muted: muted, into: &out)`;
- `childClip = clip.intersection(box)`;
- рекурсия `visit(tree, c, origin: frame.origin, opacity: a, clip: childClip, scroll: scroll, xform: xform, access: access, muted: muted, into: &out)`.

`visitScroll` — параметр `xform: Int32` после `parent`, рекурсия в детей — с `xform: xform`; в doc — строка «ponytail: скролл внутри трансформа — clip, culling и зеркало UIScrollView по нетрансформированной рамке (решение 3 плана 8); дети рисуются с трансформом.»

`Sources/Blink/Tree/HitTest.swift` — ветку `.hit` заменить на:

```swift
      case .hit:
        let h = s.hits[Int(op.paint)]
        guard !h.mask.isDisjoint(with: mask), clip.contains(p) else { break }
        if op.transform == 0 {
          if f.contains(p) { found = h.id }
        } else if let inv = s.transforms[Int(op.transform)].inverted(), op.frame.contains(inv.apply(p + t)) {
          // Трансформ (решение 5 плана 8): точка экрана плюс сдвиг скроллов — op-пространство, обратное — frame.
          found = h.id
        }
```

и doc `HitTester.hit` дополнить: «Трансформ цели — обратным преобразованием; вырожденная цель не попадается.»

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `SnapshotTransformTests`, прежние `SnapshotTests`, `HitTestTests`, `AccessibilitySnapshotTests`, `IslandTests`, `ReplayTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/Tree/HitTest.swift Tests/BlinkTests/SnapshotTransformTests.swift
git commit -m "feat: трансформы в snapshot'е и hit-test'е — преобразования op-пространства, culling по образу" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 3: Трансформы в рендере — инстансы, DisplayList, шейдеры

**Files:**
- Modify: `Sources/Blink/Render/Instances.swift`, `Sources/Blink/Render/Shaders.metal`, `Sources/Blink/Render/DisplayList.swift`, `Sources/Blink/Tree/DisplayListBuilder.swift`, `Sources/Blink/Render/BatchBuilder.swift`, `Sources/Blink/Render/Renderer.swift`
- Test: `Tests/BlinkTests/InstancesTests.swift`, `Tests/BlinkTests/DisplayListBuilderTests.swift`, `Tests/BlinkTests/BatchBuilderTests.swift`, `Tests/BlinkTests/RendererPixelTests.swift`, `Tests/BlinkTests/QuadPixelTests.swift`

**Interfaces:**
- Consumes: Task 1 — `Affine2D` (`linear`, `apply`, `bounds`), `Transform2D.affine(in:)`; Task 2 — `FrameSnapshot.Transform`, `FrameSnapshot.transforms`, `FrameSnapshot.screenTransforms(deltas:into:shifts:)`, `Op.transform`.
- Produces:
  - `RectInstance.transform: UInt32`, `QuadInstance.transform: UInt32` (init-параметр `transform: UInt32 = 0` последним)
  - `DisplayList.transforms: ContiguousArray<Affine2D>` (`[.identity]` после `reset()`), `DisplayList.addTransform(_ a: Affine2D) -> UInt32` (ручная сборка списка: тесты), `DisplayList.loadTransforms(_ s: FrameSnapshot, deltas:)` (экранные преобразования кадра, решение 4)
  - `FrameBatches.transforms: ContiguousArray<Affine2D>`
  - вершинные шейдеры берут преобразование из vertex buffer 3

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/InstancesTests.swift` — в `instanceLayoutsMatchShaderContract`: `RectInstance` stride `112`; добавить `offset(of: \.transform) == 96` у `RectInstance`; у `QuadInstance` строку про `\._pad == 56` заменить на `offset(of: \.transform) == 56` и `offset(of: \._pad) == 60`; добавить `MemoryLayout<Affine2D>.stride == 24`, `offset(of: \.c1) == 8`, `offset(of: \.t) == 16`.

`Tests/BlinkTests/DisplayListBuilderTests.swift` — новый тест:

```swift
/// Экранные преобразования кадра (решение 4 плана 8): инстанс строки внутри прокрученного скролла под трансформом строки
/// попадает на экран туда же, куда его кладёт hit-test. Скролл 100×100, строки по 50 pt, строка 3 (op 150…200) ×0.5
/// вокруг центра (50, 175); сдвиг скролла 150 → образ на экране 25…75 × 12.5…37.5.
@Test func builderLoadsScreenTransformsWithScrollShift() throws {
  var t = RenderTree()
  let root = t.makeNode(.zstack)
  let s = t.makeScroll(.vertical)
  t.appendChild(s, to: root)
  var rows: [Int32] = []
  for _ in 0..<10 {
    let r = t.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(100, 50), maxSize: SIMD2(100, 50)), paint: PaintProps(fill: .white))
    t.appendChild(r, to: s); rows.append(r)
  }
  t.setTransform(rows[3], Transform2D(scale: SIMD2(0.5, 0.5)))
  t.layout(root: root, constraints: .tight(SIMD2(100, 100)))
  t.setScrollOffset(s, SIMD2(0, 150))
  var snap = FrameSnapshot()
  SnapshotBuilder.build(t, root: root, viewport: SIMD2(100, 100), into: &snap)
  var list = DisplayList()
  DisplayListBuilder.build(snap, into: &list)
  let op = try #require(snap.ops.first { $0.node == rows[3] && $0.kind == .rect })
  let inst = try #require(list.rects.first { $0.transform != 0 })
  #expect(inst.transform == UInt32(op.transform) && list.transforms.count == snap.transforms.count)
  let g = list.transforms[Int(inst.transform)]
  #expect(g.bounds(Rect(origin: inst.origin, size: inst.size)) == Rect(x: 25, y: 12.5, width: 50, height: 25))
  var manual = DisplayList()
  #expect(manual.addTransform(g) == 1 && manual.transforms == [.identity, g])
}
```

`Tests/BlinkTests/BatchBuilderTests.swift` — новый тест:

```swift
/// Непрозрачный проход рисует без AA: повёрнутый rect там дал бы рваные края (решение 4 плана 8).
@Test func transformedRectSkipsTheOpaquePass() {
  var l = DisplayList()
  let k = l.addTransform(Transform2D(rotation: 0.3).affine(in: Rect(x: 0, y: 0, width: 10, height: 10)))
  l.addRect(RectInstance(origin: .zero, size: SIMD2(10, 10), color0: SIMD4(1, 0, 0, 1), transform: k))
  l.addRect(RectInstance(origin: SIMD2(20, 0), size: SIMD2(10, 10), color0: SIMD4(1, 0, 0, 1)))
  var f = FrameBatches()
  BatchBuilder.build(l, into: &f)
  #expect(f.opaque.count == 1 && f.transparent.count == 1 && f.transforms.count == 2)
  #expect(f.rects[Int(f.transparent[0].start)].transform == 1)
}
```

`Tests/BlinkTests/RendererPixelTests.swift` — два теста:

```swift
/// Квадрат 20×20 с центром (32, 32), повёрнутый на 45°: ромб с полудиагональю 14.1.
@Test func rotatedRectIsADiamond() throws {
  let px = try PixelHarness.render(size: (64, 64)) { l in
    let k = l.addTransform(Transform2D(rotation: .pi / 4).affine(in: Rect(x: 22, y: 22, width: 20, height: 20)))
    l.addRect(RectInstance(origin: SIMD2(22, 22), size: SIMD2(20, 20), color0: red, transform: k))
  }
  #expect(near(px[32, 32], 255, 0, 0))
  #expect(near(px[32, 19], 255, 0, 0))                                    // у верхней вершины: |dx| + |dy| = 13 < 14.1
  #expect(near(px[23, 23], 0, 0, 0))                                      // угол исходного квадрата — вне ромба
}

/// Квадрат 10×10 с центром (32, 32), ×2: образ 22…42, края — AA в локальных точках (не шире пикселя экрана).
@Test func scaledRectGrowsAroundItsAnchor() throws {
  let px = try PixelHarness.render(size: (64, 64)) { l in
    let k = l.addTransform(Transform2D(scale: SIMD2(2, 2)).affine(in: Rect(x: 27, y: 27, width: 10, height: 10)))
    l.addRect(RectInstance(origin: SIMD2(27, 27), size: SIMD2(10, 10), color0: red, transform: k))
  }
  #expect(near(px[22, 32], 255, 0, 0) && near(px[41, 32], 255, 0, 0))
  #expect(near(px[21, 32], 0, 0, 0) && near(px[42, 32], 0, 0, 0))
}
```

`Tests/BlinkTests/QuadPixelTests.swift` — тест:

```swift
/// Квад 8×8 с центром (8, 8), ×2: шахматка растягивается на весь таргет 16×16.
@Test(.disabled(if: onSimulator, "simulator Metal has no Metal 3 bindless argument buffers"))
func scaledQuadCoversItsImage() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let slot = renderer.textures.register(PixelHarness.makeTexture(ctx.device, width: 2, height: 2, bgra: checker))
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    let k = l.addTransform(Transform2D(scale: SIMD2(2, 2)).affine(in: Rect(x: 4, y: 4, width: 8, height: 8)))
    l.addQuad(QuadInstance(origin: SIMD2(4, 4), size: SIMD2(8, 8), slot: slot, transform: k))
  }
  #expect(near(px[1, 1], 255, 0, 0))
  #expect(near(px[14, 1], 0, 255, 0))
  #expect(near(px[14, 14], 255, 255, 255))
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `transform` у инстансов, `DisplayList.addTransform(_:)`, `FrameBatches.transforms`.

- [ ] **Step 3: Implement**

`Sources/Blink/Render/Instances.swift`:
- `RectInstance`: doc «112 байт»; после `depth`:

```swift
  public var transform: UInt32         // 96  индекс в FrameBatches.transforms (решение 4 плана 8), 0 — тождество
  public var _pad0: Float = 0          // 100 до stride 112: выравнивание float4 в MSL
  public var _pad1: Float = 0          // 104
  public var _pad2: Float = 0          // 108
```

  init — последний параметр `transform: UInt32 = 0`, `self.transform = transform`.
- `QuadInstance`: вместо `_pad: SIMD2<Float> = .zero // 56`:

```swift
  public var transform: UInt32      // 56  индекс в FrameBatches.transforms (решение 4 плана 8), 0 — тождество
  public var _pad: Float = 0        // 60
```

  init — последний параметр `transform: UInt32 = 0`.

`Sources/Blink/Render/Shaders.metal`:

```metal
struct RectInstance {
  float2 origin; float2 size;
  float4 radii;          // tl, tr, br, bl
  float4 color0; float4 color1; float4 borderColor;
  float borderWidth; float blur; float gradientAxis; float depth;
  uint transform; float pad0; float pad1; float pad2;
};

struct QuadInstance {
  float2 origin; float2 size; float2 uv0; float2 uv1;
  float4 tint; uint slot; float depth; uint transform; float pad;
};

// Преобразование инстанса (решение 4 плана 8): p ↦ c0·p.x + c1·p.y + t. Зеркало Swift Affine2D, 24 байта.
struct Affine { float2 c0; float2 c1; float2 t; };

static inline float2 apply(constant Affine& a, float2 p) { return a.c0 * p.x + a.c1 * p.y + a.t; }
```

`RectVarying` — `struct RectVarying { float4 position [[position]]; float2 local; float px [[flat]]; uint iid [[flat]]; };`.

`rect_vertex`:

```metal
vertex RectVarying rect_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant RectInstance* rects [[buffer(0)]],
                               constant Uniforms& u [[buffer(1)]],
                               constant Affine* transforms [[buffer(3)]]) {
  RectInstance r = rects[iid];
  constant Affine& a = transforms[r.transform];
  // Пиксель экрана в точках rect'а: масштаб преобразования — корень из |det|. AA и запас вершин — в этих точках.
  float px = 1.0 / (u.scale * max(sqrt(abs(a.c0.x * a.c1.y - a.c1.x * a.c0.y)), 1e-4));
  float pad = kOpaque ? 0.0 : max(r.blur * 3.0, px); // тень выходит за bounds; AA-ramp нужен запас в 1px
  float2 local = unit_corner(vid) * (r.size + 2.0 * pad) - pad;
  RectVarying o;
  o.position = to_clip(apply(a, r.origin + local), u, r.depth);
  o.local = local;
  o.px = px;
  o.iid = iid;
  return o;
}
```

`rect_fragment` — параметр `constant Uniforms& u [[buffer(1)]]` убрать, `float px = 1.0 / u.scale;` → `float px = in.px;`.

`quad_vertex` — параметр `constant Affine* transforms [[buffer(3)]]`, позиция `to_clip(apply(transforms[q.transform], q.origin + c * q.size), u, q.depth)`.

`Sources/Blink/Render/DisplayList.swift` — хранимые свойства после `translations`:

```swift
  /// Экранные преобразования инстансов кадра (решение 4 плана 8): индекс — тот же, что у op'а в snapshot'е; 0 — тождество.
  public private(set) var transforms: ContiguousArray<Affine2D> = [.identity]
  /// Скретч суммарных сдвигов скроллов для loadTransforms.
  private var shifts: ContiguousArray<SIMD2<Float>> = []
```

в `reset()`: `transforms.removeAll(keepingCapacity: true); transforms.append(.identity)`; методы:

```swift
  /// Экранные преобразования кадра из snapshot'а под сдвиги скроллов (решение 4 плана 8): см. FrameSnapshot.screenTransforms.
  public mutating func loadTransforms(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>>) {
    s.screenTransforms(deltas: deltas, into: &transforms, shifts: &shifts)
  }

  /// Преобразование для ручной сборки списка (тесты): индекс для `RectInstance/QuadInstance.transform`.
  public mutating func addTransform(_ a: Affine2D) -> UInt32 {
    transforms.append(a)
    return UInt32(transforms.count - 1)
  }
```

`Sources/Blink/Tree/DisplayListBuilder.swift` — doc `build` дополнить: «Преобразования (решение 4 плана 8): в начале кадра `list.transforms` — экранные преобразования snapshot'а под сдвиги скроллов, индекс у инстанса — индекс op'а; текст и картинки культятся по образу.» После `list.reset()` — `list.loadTransforms(s, deltas: scrollDeltas)`. В ветках:
- `.pushClip`: `list.pushClip(op.transform == 0 ? frame : list.transforms[Int(op.transform)].bounds(frame))` — clip-op несёт внешнюю часть цепочки (решение 3), scissor — экранный прямоугольник её образа;
- `.rect`: первой строкой `let xf = UInt32(op.transform)`, оба `RectInstance(…)` — с `transform: xf`;
- `.text`: после `if t.placedEpoch != …` — `let xf = UInt32(op.transform)`, culling — `guard (xf == 0 ? frame : list.transforms[Int(xf)].bounds(frame)).intersects(list.currentClip) else { break }`, квады глифов — с `transform: xf`;
- `.image`: после `guard let img …` — тот же `xf` и такой же culling, квад — с `transform: xf`.

`Sources/Blink/Render/BatchBuilder.swift`:
- `FrameBatches`: `public internal(set) var transforms: ContiguousArray<Affine2D> = []`, в `reset()` — `transforms.removeAll(keepingCapacity: true)`;
- `isOpaque`: добавить `&& r.transform == 0` и doc «трансформированный rect — в прозрачный проход: в непрозрачном нет AA (решение 4 плана 8)»;
- в `build` после `out.clips.append(contentsOf: list.clips)` — `out.transforms.append(contentsOf: list.transforms)`.

`Sources/Blink/Render/Renderer.swift`:
- свойство `private let affines: RingBuffer`, в init — `affines = RingBuffer(device: d, label: "transforms", initialLength: 256 * MemoryLayout<Affine2D>.stride)`;
- в `encode` после `let uniBuf = …`: `let xfBuf = affines.write(frame.transforms)` и `enc.setVertexBuffer(xfBuf, offset: 0, index: 3)` (рядом с биндингом uniforms; один раз на кадр — оба пайплайна читают индекс 3).

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая новые пиксельные (на Mac), прежние `RendererPixelTests`, `QuadPixelTests`, `TextPixelTests`, `TreePixelTests`, `ScrollRenderTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Render/Instances.swift Sources/Blink/Render/Shaders.metal Sources/Blink/Render/DisplayList.swift Sources/Blink/Tree/DisplayListBuilder.swift Sources/Blink/Render/BatchBuilder.swift Sources/Blink/Render/Renderer.swift Tests/BlinkTests/InstancesTests.swift Tests/BlinkTests/DisplayListBuilderTests.swift Tests/BlinkTests/BatchBuilderTests.swift Tests/BlinkTests/RendererPixelTests.swift Tests/BlinkTests/QuadPixelTests.swift
git commit -m "feat: трансформы в рендере — индекс преобразования у инстансов, сдвиг скролла, AA в локальных точках" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 4: `.scaleEffect` и `.rotationEffect`

**Files:**
- Create: `Sources/Blink/View/TransformModifiers.swift`
- Test: `Tests/BlinkTests/TransformViewTests.swift`

**Interfaces:**
- Consumes: Task 1 — `Transform2D`, `RenderTree.setTransform(_:_:animation:time:)`; Task 2 — `FrameSnapshot.transforms`, `Op.transform`, `HitTester`; `Reconciler.match/place/children/finish`, `r.animation`, `r.time`; `withAnimation`.
- Produces: `struct Angle` (`radians`, `.radians(_:)`, `.degrees(_:)`, `.zero`), `struct UnitPoint` (`x`, `y`, `.center`, `.topLeading`, `.top`, `.topTrailing`, `.leading`, `.trailing`, `.bottomLeading`, `.bottom`, `.bottomTrailing`), `View.scaleEffect(_:anchor:)`, `View.scaleEffect(x:y:anchor:)`, `View.rotationEffect(_:anchor:)` → `_TransformModifier<Self>`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/TransformViewTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Clock {
  var now = 0.0
  nonisolated init() {}
}

/// Цель жеста внутри масштаба: хит следует за образом. Корень — zstack в левом верхнем углу, плитка 20×20 в (0, 0),
/// масштаб от левого верхнего угла.
private struct Tile: View {
  var big: Bool
  var body: some View {
    Rectangle(fill: .white).frame(width: 20, height: 20)
      .onTapGesture {}
      .scaleEffect(big ? 2 : 1, anchor: .topLeading)
  }
}

@Test @UIActor func scaleEffectAnimatesAndHitTestFollowsTheImage() {
  let clock = Clock()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.clock = { clock.now }
  scene.setContent(Tile(big: false)); scene.commit()
  #expect(scene.source.snapshot.transforms == [.identity])             // тождество — преобразований нет
  #expect(scene.source.hitTest(SIMD2(25, 25), mask: .tap) == nil)
  withAnimation(.linear(duration: 1)) { scene.setContent(Tile(big: true)) }
  scene.commit()
  clock.now += 0.5; scene.commit()                                     // ×1.5: образ 0…30
  #expect(scene.source.hitTest(SIMD2(25, 25), mask: .tap) != nil)
  #expect(scene.source.hitTest(SIMD2(35, 35), mask: .tap) == nil)
  clock.now += 0.6; scene.commit()                                     // ×2: образ 0…40
  #expect(scene.source.hitTest(SIMD2(35, 35), mask: .tap) != nil)
  #expect(!scene.tree.isAnimating)
}

/// Внешний модификатор применяется последним: поворот ∘ масштаб. Квадрат 20×20 в (0, 0), ×2 вокруг центра (10, 10) —
/// 40×40; поворот на 45° вокруг того же центра — ограничивающий прямоугольник 40·√2 ≈ 56.6 по каждой оси.
@Test @UIActor func chainedTransformModifiersCompose() throws {
  let scene = Scene(viewport: SIMD2(200, 200))
  scene.setContent(Rectangle(fill: .white).frame(width: 20, height: 20).scaleEffect(2).rotationEffect(.degrees(45)))
  scene.commit()
  let s = scene.source.snapshot
  let rect = try #require(s.ops.first { $0.kind == .rect })
  #expect(s.transforms.count == 3 && rect.transform == 2)
  let b = s.transforms[2].bounds(rect.frame)
  #expect(abs(b.width - 56.57) < 0.01 && abs(b.height - 56.57) < 0.01)
  #expect(abs(b.x + b.width / 2 - 10) < 1e-3 && abs(b.y + b.height / 2 - 10) < 1e-3)   // центр на месте
  #expect(abs(Angle.degrees(180).radians - .pi) < 1e-6 && UnitPoint.bottomTrailing == UnitPoint(x: 1, y: 1))
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `TEST`
Expected: FAIL — не компилируется: нет `scaleEffect`, `rotationEffect`, `Angle`, `UnitPoint`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/TransformModifiers.swift`:

```swift
/// Угол поворота (решение 7 плана 8). Положительный — по часовой.
public struct Angle: Equatable, Sendable {
  public var radians: Float
  public init(radians: Float) { self.radians = radians }
  public static func radians(_ r: Float) -> Angle { Angle(radians: r) }
  public static func degrees(_ d: Float) -> Angle { Angle(radians: d * .pi / 180) }
  public static let zero = Angle(radians: 0)
}

/// Точка в долях frame: (0, 0) — левый верхний угол, (1, 1) — правый нижний (решение 7 плана 8).
public struct UnitPoint: Equatable, Sendable {
  public var x: Float
  public var y: Float
  public init(x: Float, y: Float) { self.x = x; self.y = y }
  public static let center = UnitPoint(x: 0.5, y: 0.5)
  public static let topLeading = UnitPoint(x: 0, y: 0)
  public static let top = UnitPoint(x: 0.5, y: 0)
  public static let topTrailing = UnitPoint(x: 1, y: 0)
  public static let leading = UnitPoint(x: 0, y: 0.5)
  public static let trailing = UnitPoint(x: 1, y: 0.5)
  public static let bottomLeading = UnitPoint(x: 0, y: 1)
  public static let bottom = UnitPoint(x: 0.5, y: 1)
  public static let bottomTrailing = UnitPoint(x: 1, y: 1)
}

/// Трансформ поддерева (решение 7 плана 8): нода .zstack с Transform2D, анимируется. Layout его не видит — соседи не
/// двигаются; рисование, culling и hit-test — видят (цель жеста внутри модификатора следует за образом, снаружи —
/// хит по нетрансформированной рамке). Вложенные модификаторы — вложенные ноды, внешний применяется последним.
/// Обёртка .zstack — как у offset/opacity: tight-constraints родителя ребёнку приходят ослабленными.
public struct _TransformModifier<Content: View>: PrimitiveView {
  let transform: Transform2D
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { nil }
    let n = r.store.elements[Int(e)].node
    r.tree.setTransform(n, view.transform, animation: created ? nil : r.animation, time: r.time)
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  public func scaleEffect(_ s: Float, anchor: UnitPoint = .center) -> _TransformModifier<Self> {
    scaleEffect(x: s, y: s, anchor: anchor)
  }
  public func scaleEffect(x: Float = 1, y: Float = 1, anchor: UnitPoint = .center) -> _TransformModifier<Self> {
    .init(transform: Transform2D(scale: SIMD2(x, y), anchor: SIMD2(anchor.x, anchor.y)), content: self)
  }
  public func rotationEffect(_ angle: Angle, anchor: UnitPoint = .center) -> _TransformModifier<Self> {
    .init(transform: Transform2D(rotation: angle.radians, anchor: SIMD2(anchor.x, anchor.y)), content: self)
  }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `TEST`, затем `TEST-IOS`
Expected: PASS — все тесты, включая `TransformViewTests`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/TransformModifiers.swift Tests/BlinkTests/TransformViewTests.swift
git commit -m "feat: scaleEffect и rotationEffect — трансформ поддерева, анимируемый, с Angle и UnitPoint" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 5: Бенчмарк «2k трансформов»

**Files:**
- Modify: `Tests/BlinkBenchmarks/AnimationBenchmark.swift`

**Interfaces:**
- Consumes: `GridScene`, `BenchClock`, `AnimationBenchmark.spring`, `MallocCounter`; Task 1 — `setTransform(_:_:animation:time:)`; Task 2 — `FrameSnapshot.transforms`; Task 3 — render-сторона; `SnapshotSource.nextFrame`, `FrameContext(targetTime:)`.
- Produces: строка `anim 2k transform: …` в `BENCH`; asserts 0 malloc на UIActor и на render thread (Release).

- [ ] **Step 1: Write the benchmark**

В `AnimationBenchmark` после `testLayoutAnimations200`:

```swift
  /// Подпроект 8: у 2000 ячеек сетки едет трансформ (масштаб и поворот — одна запись на ячейку). Кадр UIActor = tick +
  /// snapshot с 2000 преобразований; кадр render thread = nextFrame (DisplayList + батчи) с ними же. Оба — 0 malloc в Release.
  func testTransformAnimations2k() async {
    let (median, allocs, renderMedian, renderAllocs, entries, transforms) = await Task { @UIActor () -> (Double, Int, Double, Int, Int, Int) in
      let clock = BenchClock()
      let scene = Scene(viewport: Self.viewport, root: .vstack)
      scene.clock = { clock.now }
      let rows = GridScene.build(into: &scene.tree, root: scene.root, rows: 40, cols: 50)
      scene.commit()
      for h in rows {
        for cell in scene.tree.children(of: h) {
          scene.tree.setTransform(cell, Transform2D(scale: SIMD2(0.6, 0.6), rotation: 0.8), animation: Self.spring, time: 0)
        }
      }
      let entries = scene.tree.animations.entries.count
      var frame = FrameBatches()
      let ctx = FrameContext(targetTime: 0)
      for _ in 0..<60 {                                                        // прогрев: ёмкости буферов обеих сторон
        clock.now += 1.0 / 120
        scene.commit()
        _ = scene.source.nextFrame(into: &frame, context: ctx)
      }
      var frames: [Double] = [], renders: [Double] = []
      frames.reserveCapacity(240); renders.reserveCapacity(240)
      for _ in 0..<240 {
        clock.now += 1.0 / 120
        frames.append(ContinuousClock().measure { scene.commit() } / .seconds(1))
        renders.append(ContinuousClock().measure { _ = scene.source.nextFrame(into: &frame, context: ctx) } / .seconds(1))
      }
      clock.now += 1.0 / 120
      let allocs = MallocCounter.mallocs { scene.commit() }
      let renderAllocs = MallocCounter.mallocs { _ = scene.source.nextFrame(into: &frame, context: ctx) }
      frames.sort(); renders.sort()
      return (frames[frames.count / 2], allocs, renders[renders.count / 2], renderAllocs, entries,
              scene.source.snapshot.transforms.count)
    }.value
    print("anim 2k transform: \(entries) animations, \(transforms) transforms, UIActor frame median \(median * 1000) ms, allocs \(allocs); render nextFrame median \(renderMedian * 1000) ms, allocs \(renderAllocs) per frame")
    XCTAssertEqual(entries, 2000)
    XCTAssertEqual(transforms, 2001)
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "кадр анимации трансформов аллоцирует на UIActor")
    XCTAssertEqual(renderAllocs, 0, "кадр с 2000 преобразований аллоцирует на render thread")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.004, "anim 2k transform: UIActor > 4 ms")
    XCTAssertLessThan(renderMedian, 0.003, "anim 2k transform: render > 3 ms")
    #endif
  }
```

- [ ] **Step 2: Run the benchmarks**

Run: `BENCH`
Expected: все бенчмарки проходят; есть строка `anim 2k transform: 2000 animations, 2001 transforms, …, allocs 0; … allocs 0 per frame`; прежние строки не хуже прошлой приёмки (`anim 2k paint … allocs 0 per frame`, `quiet commit allocs 0`, `allocs 0 per offset-only frame`, `text 2k … allocs 0 per warm frame`, `list 100k a11y … quiet commit allocs 0`, `snapshot 2k` и `display list + batches 2k` того же порядка).

- [ ] **Step 3: Commit**

```bash
git add Tests/BlinkBenchmarks/AnimationBenchmark.swift
git commit -m "test: бенчмарк anim 2k transform — кадры UIActor и render thread без аллокаций" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

### Task 6: Демо — поворот плиток и наклон карточки

**Files:**
- Modify: `Demo/Sources/AnimDemo.swift`

**Interfaces:**
- Consumes: Task 4 — `.rotationEffect(_:anchor:)`, `.scaleEffect(_:anchor:)`, `Angle`; `withAnimation`, `.onDrag`.
- Produces: сцена `anim` — плитки поворачиваются на 45° с фазой и тапом, карточка наклоняется за пальцем и увеличивается, пока её тянут.

- [ ] **Step 1: Update the demo**

`AnimTile.body`:

```swift
    Rectangle(fill: on ? RGBA(r: 0.95, g: 0.45, b: 0.3) : RGBA(r: 0.25, g: 0.5, b: 0.9), radius: on ? 14 : 3)
      .frame(width: on ? 28 : 18, height: on ? 28 : 18)
      .rotationEffect(.degrees(on ? 45 : 0))
      .offset(y: on ? -4 : 0)
```

`AnimScreen`: состояние `@State private var dragging = false`; карточка:

```swift
      Rectangle(fill: .white, radius: 16)
        .frame(width: 160, height: 90)
        .onDrag(changed: { value in
                  if !dragging { withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { dragging = true } }
                  drag = value.translation
                },
                ended: { _ in
                  withAnimation(.spring(response: 0.45, dampingFraction: 0.5)) { drag = .zero; dragging = false }
                })
        .rotationEffect(.degrees(drag.x / 12))
        .scaleEffect(dragging ? 1.06 : 1)
        .offset(x: drag.x, y: drag.y)
```

Doc `AnimTile`: «…цвет, радиус, размер, поворот и подъём зависят от on…»; doc `AnimScreen`: «…карточку тянут пальцем — она наклоняется за ним и чуть увеличивается, отпущенная возвращается пружиной. Цель жеста внутри трансформов: хит следует за наклоном.»

- [ ] **Step 2: Build and look at it**

Run: `DEMO`; установить на симулятор и снять сцену посреди смены фазы:
`SIM=3F6FAC20-AB7F-4176-9E6A-711D6A01F826; xcrun simctl boot $SIM 2>/dev/null; xcrun simctl install $SIM Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app && xcrun simctl launch --terminate-running-process $SIM dev.blink.BlinkDemo -BlinkScene anim && sleep 2 && xcrun simctl io $SIM screenshot <scratch>/anim-a.png && sleep 0.5 && xcrun simctl io $SIM screenshot <scratch>/anim-b.png` (scratch — каталог вне репозитория).
Expected: BUILD SUCCEEDED; на скриншотах плитки повёрнуты (ромбы у «on»), края ровные (AA), на одном из снимков — промежуточный угол. Приложить пути в отчёт.

- [ ] **Step 3: Commit**

```bash
git add Demo/Sources/AnimDemo.swift
git commit -m "feat: демо anim — плитки поворачиваются с фазой, карточка наклоняется за пальцем" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

## Приёмка

1. `TEST`, `TEST-IOS`, `BENCH` зелёные; в `BENCH` — `anim 2k transform: 2000 animations, 2001 transforms, … allocs 0; … allocs 0 per frame`; прежние бенчмарки не хуже прошлой приёмки.
2. `DEMO` собирается; на симуляторе плитки сцены `anim` поворачиваются с фазой, края ровные.
3. На устройстве (шаг пользователя): iPhone 16 Pro, Release, сцена `anim` — 120 fps при смене фазы (192 плитки поворачиваются), UIActor ≤ 4 мс, render ≤ 3 мс; тап по плитке — пружина с поворотом; карточка наклоняется за пальцем, хватается там, где нарисована, и возвращается пружиной.
