# Rounded Clip Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 11 — первый пункт v2 спека: скруглённый clip (`.clipShape(.roundedRect(cornerRadius:))`, `.cornerRadius(_:)`, `.clipShape(.capsule)`) со сглаженным краем, в том числе под поворотом (закрывает ponytail плана 8 «clip под поворотом — scissor по ограничивающему прямоугольнику»). Бенчмарк «clip 2k», демо: круглые аватары в `list`, карточка `anim` с обрезанной полосой.

**Architecture:** Аналитический clip вместо стенсила. Форма clip'а — скруглённый прямоугольник с обратным экранным преобразованием (`ShapeClip`, буфер форм кадра); инстанс rect/quad несёт индекс формы (поле на месте прежнего padding'а — размеры инстансов не меняются); фрагментный шейдер умножает покрытие на AA-покрытие SDF формы и её предков. Scissor по ограничивающему прямоугольнику остаётся — он режет лишние фрагменты. Инстанс, целиком лежащий в «кресте» формы (вдали от углов), формы не получает и остаётся непрозрачным.

**Tech Stack:** Swift 6 (strict concurrency), Metal (MSL), SIMD, Swift Testing + пиксельные тесты (`PixelHarness`), XCTest-бенчмарки с `MallocCounter`, xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (§1 «Что отложено во v2: rounded clip (стенсил)…», §6 рендер-примитивы, §2 чистота). Подпроекты 1–10 в `main` (4ac977c): `DisplayList` (clip stack, transforms), `BatchBuilder` (opaque/transparent), `Renderer.encode`, `Shaders.metal` (`sd_rounded_box`, `Affine`), `SnapshotBuilder` (`clipsChildren` → pushClip/popClip, `transforms`), `DisplayListBuilder`, `PixelHarness`, `_GroupModifier` (`.clipped()`), демо `list` (аватары `Image(url:)`) и `anim` (карточка с drag).

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency; новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `DisplayListBuilder.build`, `BatchBuilder.build`, `HitTester.hit` — функции входа.
- Размеры: `RectInstance` 112 байт, `QuadInstance` 64 (новое поле `shape: UInt32` — на месте `_pad0` / `_pad`); `ShapeClip` 64 байта, выравнивание 16; `Node` 28, `PaintProps` 112.
- Аллокации: прежние asserts не меняются (тихий commit 0 malloc, `anim 2k *`/`transitions 200` 0 на кадр, кадр render-стороны «только offset» 0, `text 2k` warm 0, `list 100k a11y` тихий commit 0); новый `clip 2k` — 0 malloc на кадр display list + batches (Release).
- Числа: цепочка форм в шейдере — до 4 (глубже внешние не применяются; финальная волна: осевые формы без своего scissor'а — поддерево 5+ вложенных может выйти за внешнюю, ponytail); полоса безопасности «креста» — радиус формы плюс 1 pt; `.capsule` — радиус 1e5 (SDF зажимает до половины меньшей стороны).
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс; asserts времени — только `#if os(iOS) && !targetEnvironment(simulator)`.
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`; `MAESTRO <scene> <flow> [args…]` = `SIM=3F6FAC20-AB7F-4176-9E6A-711D6A01F826; xcrun simctl boot $SIM 2>/dev/null; xcrun simctl install $SIM Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app && xcrun simctl launch --terminate-running-process $SIM dev.blink.BlinkDemo -BlinkScene <scene> [args…] && maestro --device $SIM test Demo/Maestro/<flow>` (из scratch-каталога вне репозитория; при перегрузке машины — `MAESTRO_DRIVER_STARTUP_TIMEOUT=240000`). `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. Счёт тестов — из последнего `.xcresult` (`xcrun xcresulttool get test-results summary --path <.build/dd*/Logs/Test/…xcresult>`), дословно. `MallocCounter` — только из XCTest и никогда внутри autoclosure `XCTAssert…`. Шелл: `rm` интерактивный — `/bin/rm`.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с падающим тестом не коммитить.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях; из `Reconciler` не звать не-mutating методы `tree`; SourceKit-диагностика устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Аналитический clip вместо стенсила.** Спек называет стенсил, но стенсил режет без сглаживания (или требует MSAA), а скруглённый край аватара и карточки у SwiftUI гладкий. Форма — SDF скруглённого прямоугольника (`sd_rounded_box`, как у rect'а) в локальных точках формы: `ShapeClip { inverse: Affine2D (экран → локальные точки), size, radii, parent }`, буфер форм кадра (индекс 0 — «нет формы»). Покрытие фрагмента — произведение `saturate(0.5 − d/px)` по цепочке форм (до 4). Scissor по ограничивающему прямоугольнику остаётся. ponytail: формы — только скруглённые прямоугольники (пути, Circle вне квадрата — стенсил или маска, v2+).
2. **Инстанс несёт форму.** `RectInstance.shape`, `QuadInstance.shape` — на месте padding'а (размеры не меняются). `DisplayList` ведёт стек форм рядом со стеком clip'ов и ставит текущую форму инстансу при `addRect`/`addQuad`. Rect с формой — в прозрачном проходе (нужен blending для AA); `BatchBuilder.isOpaque` требует `shape == 0`.
3. **«Крест» формы.** Инстанс без преобразования и тени, целиком внутри горизонтальной или вертикальной полосы формы без угловых областей (рамка, сжатая на радиус + 1 pt по одной оси), формы не получает — остаётся непрозрачным и без SDF. Считается только для формы без поворота (экранное преобразование — тождество) и без предков-форм.
4. **Snapshot.** Нода с `clipsChildren`, у которой скругление или трансформ, пишет `FrameSnapshot.ClipShapeInfo { frame, radii, transform }` (рамка ноды в op-пространстве её скролла, полный индекс преобразования), `pushClip.paint` — индекс туда (−1 — формы нет). Render thread (`DisplayListBuilder`) строит `ShapeClip` под сдвиги скроллов: форма нужна, если радиусы ненулевые или экранное преобразование не осевое; иначе хватает scissor'а.
5. **API.** `ClipShape { .rect, .roundedRect(radii:), .capsule }`, `.roundedRect(cornerRadius:)`; `View.clipShape(_:)`, `View.cornerRadius(_:)` — `_GroupModifier` с `PaintProps(radii:, clipsChildren: true)`: радиусы анимируются как paint. ponytail: hit-test режет по рамке, а не по форме (как `contentShape` не задан); острова (UIView) формой не режутся.
6. **Бенчмарк и демо.** `clip 2k`: 200 карточек со скруглением, по 10 rect'ов внутри — display list + batches, 0 malloc на кадр, сколько rect'ов осталось непрозрачными. Демо: аватары `list` — `.clipShape(.capsule)`; карточка `anim` — белая с наклонной цветной полосой, `.cornerRadius(16)`: полоса режется скруглением и под наклоном карточки.

## Отложено (не в этом плане)

Честные opacity-группы и blur — подпроект 12 (общий рендер в текстуру); стенсил/маска для произвольных путей и `Circle` в неквадратной рамке; hit-test по форме; острова под формой; цепочка форм глубже 4; анимация радиуса между `.capsule` и конечным радиусом (1e5 → r — рывок).

## File Structure

```
Sources/Blink/Render/Instances.swift     (modify) RectInstance.shape, QuadInstance.shape, ShapeClip
Sources/Blink/Render/Shaders.metal       (modify) ClipShape, clip_coverage, rect/quad fragment
Sources/Blink/Render/DisplayList.swift   (modify) shapes, стек форм, pushClip(_:shape:bands:), «крест»
Sources/Blink/Render/BatchBuilder.swift  (modify) FrameBatches.shapes, isOpaque: shape == 0
Sources/Blink/Render/Renderer.swift      (modify) буфер форм, uniforms во фрагмент
Sources/Blink/Tree/FrameSnapshot.swift   (modify) ClipShapeInfo, clipShapes, pushClip.paint
Sources/Blink/Tree/DisplayListBuilder.swift (modify) ShapeClip под сдвиги скроллов
Sources/Blink/View/Modifiers.swift       (modify) ClipShape, clipShape, cornerRadius
Tests/BlinkTests/  InstancesTests.swift (modify), ClipShapePixelTests.swift, ClipShapeTests.swift
Tests/BlinkBenchmarks/ClipBenchmark.swift
Demo/Sources/ListDemo.swift, AnimDemo.swift (modify); Demo/Maestro/anim-clip.yaml
```

---

### Task 1: Форма clip'а на GPU

**Files:**
- Modify: `Sources/Blink/Render/Instances.swift`, `Sources/Blink/Render/Shaders.metal`, `Sources/Blink/Render/DisplayList.swift`, `Sources/Blink/Render/BatchBuilder.swift`, `Sources/Blink/Render/Renderer.swift`
- Test: `Tests/BlinkTests/InstancesTests.swift`, `Tests/BlinkTests/ClipShapePixelTests.swift`

**Interfaces:**
- Consumes: `DisplayList.pushClip`/`popClip`/`addRect`/`addQuad`, `BatchBuilder.isOpaque`, `Renderer.encode`, `RingBuffer.write`, `sd_rounded_box`/`apply` в MSL, `PixelHarness.render`.
- Produces: `ShapeClip` (`init?(frame:radii:screen:)`, `.none`, поля `inverse`, `size`, `radii`, `parent`); `RectInstance.shape`, `QuadInstance.shape` (init-параметр `shape: UInt32 = 0` последним); `DisplayList.shapes`, `DisplayList.currentShape`, `DisplayList.pushClip(_ c: Rect, shape: ShapeClip? = nil)`; `FrameBatches.shapes`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/InstancesTests.swift` — в `instanceLayoutsMatchShaderContract` заменить проверку `\._pad` квада на `\.shape` и добавить:

```swift
  #expect(MemoryLayout<RectInstance>.offset(of: \.shape) == 100)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.shape) == 60)
  #expect(MemoryLayout<ShapeClip>.stride == 64 && MemoryLayout<ShapeClip>.alignment == 16)
  #expect(MemoryLayout<ShapeClip>.offset(of: \.inverse) == 0)
  #expect(MemoryLayout<ShapeClip>.offset(of: \.size) == 24)
  #expect(MemoryLayout<ShapeClip>.offset(of: \.radii) == 32)
  #expect(MemoryLayout<ShapeClip>.offset(of: \.parent) == 48)
```

`Tests/BlinkTests/ClipShapePixelTests.swift`:

```swift
import Testing
import Metal
@testable import Blink

/// Белый квадрат 40×40 под формой рамки 40×40 со скруглением r (экран — тождество).
private func clippedSquare(radius r: Float, screen: Affine2D = .identity, shapeFrame: Rect = Rect(x: 0, y: 0, width: 40, height: 40))
  throws -> Pixels {
  try PixelHarness.render(size: (40, 40)) { list in
    list.pushClip(Rect(x: 0, y: 0, width: 40, height: 40),
                  shape: ShapeClip(frame: shapeFrame, radii: SIMD4(repeating: r), screen: screen))
    list.addRect(RectInstance(origin: .zero, size: SIMD2(40, 40), color0: SIMD4(1, 1, 1, 1)))
    list.popClip()
  }
}

@Test func roundedShapeCutsCornersWithAntialiasing() throws {
  let p = try clippedSquare(radius: 20)                            // круг радиуса 20
  #expect(p[1, 1].r < 10 && p[38, 38].r < 10)                      // углы вне круга — фон
  #expect(p[20, 20].r > 245 && p[20, 1].r > 200 && p[1, 20].r > 200)   // центр и середины сторон — внутри
  #expect(p[5, 6].r > 20 && p[5, 6].r < 235)                       // край круга проходит через пиксель — полутон
}

@Test func squareShapeLeavesRectUntouchedAndRectWithoutShapeIsOpaque() throws {
  let p = try clippedSquare(radius: 0)
  #expect(p[0, 0].r > 245 && p[39, 39].r > 245)
  var list = DisplayList()
  list.addRect(RectInstance(origin: .zero, size: SIMD2(40, 40), color0: SIMD4(1, 1, 1, 1)))
  list.pushClip(Rect(x: 0, y: 0, width: 40, height: 40),
                shape: ShapeClip(frame: Rect(x: 0, y: 0, width: 40, height: 40), radii: SIMD4(repeating: 8), screen: .identity))
  list.addRect(RectInstance(origin: .zero, size: SIMD2(40, 40), color0: SIMD4(1, 1, 1, 1)))
  list.popClip()
  #expect(list.rects[0].shape == 0 && list.rects[1].shape == 1 && list.shapes.count == 2)
  var frame = FrameBatches()
  BatchBuilder.build(list, into: &frame)
  #expect(frame.opaque.count == 1 && frame.transparent.count == 1 && frame.shapes.count == 2)   // с формой — прозрачный
}

@Test func rotatedShapeFollowsItsTransform() throws {
  // Квадрат-форма 20×20 с центром в (20, 20), повёрнутая на 45°: ромб. Углы холста — фон, центр — белый,
  // точки на осях ромба внутри, а бывшие углы квадрата (±10, ±10 от центра) — снаружи.
  let c = Float(0.70710677)
  let rot = Affine2D(c0: SIMD2(c, c), c1: SIMD2(-c, c), t: .zero)
  // экран = T(20,20)·R(45°)·T(−10,−10): локальная точка (10,10) — центр формы — уходит в (20,20).
  let toCenter = Affine2D(c0: SIMD2(1, 0), c1: SIMD2(0, 1), t: SIMD2(20, 20))
  let fromCenter = Affine2D(c0: SIMD2(1, 0), c1: SIMD2(0, 1), t: SIMD2(-10, -10))
  let p = try clippedSquare(radius: 0, screen: toCenter.concatenating(rot).concatenating(fromCenter),
                            shapeFrame: Rect(x: 0, y: 0, width: 20, height: 20))
  #expect(p[20, 20].r > 245 && p[20, 8].r > 245 && p[8, 20].r > 245)   // по осям ромба (≈14 от центра) — внутри
  #expect(p[11, 11].r < 10 && p[29, 29].r < 10 && p[1, 1].r < 10)      // бывшие углы квадрата — снаружи
}

@Test func nestedShapesMultiply() throws {
  let p = try PixelHarness.render(size: (40, 40)) { list in
    let full = Rect(x: 0, y: 0, width: 40, height: 40)
    list.pushClip(full, shape: ShapeClip(frame: full, radii: SIMD4(repeating: 20), screen: .identity))
    list.pushClip(full, shape: ShapeClip(frame: Rect(x: 20, y: 0, width: 20, height: 40), radii: .zero, screen: .identity))
    list.addRect(RectInstance(origin: .zero, size: SIMD2(40, 40), color0: SIMD4(1, 1, 1, 1)))
    list.popClip(); list.popClip()
  }
  #expect(p[10, 20].r < 10)                        // левая половина — вне внутренней формы
  #expect(p[30, 20].r > 245 && p[38, 38].r < 10)   // правая половина внутри круга; угол — вне внешней формы
}

@Test func quadIsClippedToo() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let tex = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [255, 255, 255, 255])
  let slot = renderer.textures.add(tex)
  let p = try PixelHarness.render(size: (40, 40), renderer: renderer) { list in
    let full = Rect(x: 0, y: 0, width: 40, height: 40)
    list.pushClip(full, shape: ShapeClip(frame: full, radii: SIMD4(repeating: 20), screen: .identity))
    list.addQuad(QuadInstance(origin: .zero, size: SIMD2(40, 40), slot: slot))
    list.popClip()
  }
  #expect(p[1, 1].r < 10 && p[20, 20].r > 245)
}
```

(Если у `TextureTable` другое имя добавления текстуры, взять его из `Tests/BlinkTests/QuadPixelTests.swift` — там квад с текстурой уже рисуется.)

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `ShapeClip`, `shape`, `pushClip(_:shape:)`.

- [ ] **Step 3: Implement**

`Sources/Blink/Render/Instances.swift` — в `RectInstance` заменить `_pad0`:

```swift
  /// Индекс формы clip'а в FrameBatches.shapes (решение 2 плана 11); 0 — формы нет. Ставит DisplayList.
  public var shape: UInt32 = 0         // 100
```

(init: параметр `shape: UInt32 = 0` последним, `self.shape = shape`); в `QuadInstance` заменить `_pad` на `public var shape: UInt32 = 0        // 60` с тем же init-параметром. После `QuadInstance`:

```swift
/// Форма clip'а (решение 1 плана 11): скруглённый прямоугольник size с радиусами radii в своих локальных точках
/// (origin — (0, 0)) и обратное экранное преобразование — экран (points) → локальные точки. parent — объемлющая форма
/// (0 — нет). Зеркало `ClipShape` в Shaders.metal, 64 байта. Индекс 0 буфера форм — `.none`, «формы нет».
@frozen public struct ShapeClip: Sendable {
  public var inverse: Affine2D          // 0
  public var size: SIMD2<Float>         // 24
  public var radii: SIMD4<Float>        // 32  tl, tr, br, bl
  public var parent: UInt32             // 48
  public var _pad0: UInt32 = 0          // 52
  public var _pad1: UInt32 = 0          // 56
  public var _pad2: UInt32 = 0          // 60
  public init(inverse: Affine2D, size: SIMD2<Float>, radii: SIMD4<Float>, parent: UInt32) {
    self.inverse = inverse; self.size = size; self.radii = radii; self.parent = parent
  }
  /// Форма рамки frame (точки op-пространства после сдвигов скроллов) под экранным преобразованием screen.
  /// nil — преобразование вырожденное: обращать нечего (и поддерево под ним невидимо).
  public init?(frame: Rect, radii: SIMD4<Float>, screen: Affine2D) {
    guard let inv = screen.inverted() else { return nil }
    self.init(inverse: Affine2D(c0: inv.c0, c1: inv.c1, t: inv.t - frame.origin), size: frame.size, radii: radii, parent: 0)
  }
  public static let none = ShapeClip(inverse: .identity, size: .zero, radii: .zero, parent: 0)
}
```

`Sources/Blink/Render/Shaders.metal` — в `RectInstance` заменить `float pad0` на `uint shape`, в `QuadInstance` `float pad` на `uint shape`; после `struct Affine` и `apply`:

```metal
// Форма clip'а (решение 1 плана 11): зеркало Swift ShapeClip, 64 байта.
struct ClipShape { Affine inv; float2 size; float4 radii; uint parent; uint pad0; uint pad1; uint pad2; };
```

после `sd_rounded_box`:

```metal
// Покрытие точки экрана p (points) формами clip'а (решение 1 плана 11): произведение AA-покрытий цепочки, 1 — формы нет.
// Пиксель — в локальных точках формы: sqrt|det inv| / scale. ponytail: цепочка — до 4 форм; глубже внешние режет
// только scissor по их рамке. Апгрейд-путь — счётчик глубины в DisplayList и склейка форм, если упрёмся.
static inline float clip_coverage(constant ClipShape* shapes, uint s, float2 p, float scale) {
  float cov = 1.0;
  for (uint k = 0; k < 4u && s != 0u; ++k) {
    constant ClipShape& c = shapes[s];
    float2 q = apply(c.inv, p);
    float2 half = c.size * 0.5;
    float d = sd_rounded_box(q - half, half, c.radii);
    float px = sqrt(abs(c.inv.c0.x * c.inv.c1.y - c.inv.c1.x * c.inv.c0.y)) / scale;
    cov *= saturate(0.5 - d / max(px, 1e-4));
    s = c.parent;
  }
  return cov;
}
```

`rect_fragment` — параметры и конец:

```metal
fragment float4 rect_fragment(RectVarying in [[stage_in]],
                              constant RectInstance* rects [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]],
                              constant ClipShape* shapes [[buffer(4)]]) {
  …
  float a = fill.a * alpha;
  if (r.shape != 0u) a *= clip_coverage(shapes, r.shape, in.position.xy / u.scale, u.scale);
  return float4(fill.rgb * a, a);                 // premultiplied
}
```

`quad_fragment`:

```metal
fragment float4 quad_fragment(QuadVarying in [[stage_in]],
                              constant QuadInstance* quads [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]],
                              constant TextureTable& table [[buffer(2)]],
                              constant ClipShape* shapes [[buffer(4)]]) {
  QuadInstance q = quads[in.iid];
  float4 t = table.tex[min(q.slot, kTextureSlots - 1u)].sample(quad_sampler, in.uv);   // premultiplied
  float cov = q.shape != 0u ? clip_coverage(shapes, q.shape, in.position.xy / u.scale, u.scale) : 1.0;
  return float4(t.rgb * q.tint.rgb * q.tint.a, t.a * q.tint.a) * cov;
}
```

`Sources/Blink/Render/DisplayList.swift` — поля после `clipStack`:

```swift
  /// Формы clip'ов кадра (решение 1 плана 11): индекс 0 — `.none`; у инстанса — индекс сюда (ставит addRect/addQuad).
  public private(set) var shapes: ContiguousArray<ShapeClip> = [.none]
  /// Текущая форма на каждом уровне стека clip'ов: clip без формы наследует форму родителя.
  private var shapeStack: ContiguousArray<UInt32> = [0]
  public var currentShape: UInt32 { shapeStack[shapeStack.count - 1] }
```

`reset()`: `shapes.removeAll(keepingCapacity: true); shapes.append(.none); shapeStack.removeAll(keepingCapacity: true); shapeStack.append(0)`. `addRect`/`addQuad` — ставят форму:

```swift
  public mutating func addRect(_ r: RectInstance) {
    var r = r
    r.shape = currentShape
    items.append(Item(kind: .rect, index: Int32(rects.count), clip: clipStack[clipStack.count - 1]))
    rects.append(r)
  }
```

(`addQuad` — так же). `pushClip`/`popClip`:

```swift
  /// clip c (scissor) и, если есть, форма (решение 1 плана 11): её родитель — текущая форма.
  public mutating func pushClip(_ c: Rect, shape: ShapeClip? = nil) {
    clips.append(currentClip.intersection(c))
    clipStack.append(Int32(clips.count - 1))
    if var s = shape {
      s.parent = currentShape
      shapes.append(s)
      shapeStack.append(UInt32(shapes.count - 1))
    } else {
      shapeStack.append(currentShape)
    }
  }

  public mutating func popClip() {
    precondition(clipStack.count > 1, "popClip without pushClip")
    clipStack.removeLast()
    shapeStack.removeLast()
  }
```

`Sources/Blink/Render/BatchBuilder.swift` — `FrameBatches`: поле `public internal(set) var shapes: ContiguousArray<ShapeClip> = []`, в `reset` — `shapes.removeAll(keepingCapacity: true)`; в `build` после `transforms`: `out.shapes.append(contentsOf: list.shapes)`; `isOpaque` — первая строка guard'а дополняется `&& r.shape == 0` и doc: «С формой clip'а — в прозрачный проход: край формы сглажен blending'ом (решение 2 плана 11)».

`Sources/Blink/Render/Renderer.swift` — поле `private let shapes: RingBuffer`, в init `shapes = RingBuffer(device: d, label: "shapes", initialLength: 64 * MemoryLayout<ShapeClip>.stride)`; в `encode` после `xfBuf`:

```swift
    let shapeBuf = shapes.write(frame.shapes)
    enc.setFragmentBuffer(uniBuf, offset: 0, index: 1)       // пиксель в точках для формы clip'а (решение 1 плана 11)
    enc.setFragmentBuffer(shapeBuf, offset: 0, index: 4)
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`. Expected: PASS (пиксельные тесты идут на Mac; на симуляторе — как прежние пиксельные).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Render/Instances.swift Sources/Blink/Render/Shaders.metal Sources/Blink/Render/DisplayList.swift Sources/Blink/Render/BatchBuilder.swift Sources/Blink/Render/Renderer.swift Tests/BlinkTests/InstancesTests.swift Tests/BlinkTests/ClipShapePixelTests.swift
git commit -m "feat: форма clip'а на GPU — SDF скруглённого прямоугольника со сглаживанием, цепочка форм" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 2: clipShape от View до кадра

**Files:**
- Modify: `Sources/Blink/Tree/FrameSnapshot.swift`, `Sources/Blink/Tree/DisplayListBuilder.swift`, `Sources/Blink/View/Modifiers.swift`
- Test: `Tests/BlinkTests/ClipShapeTests.swift`

**Interfaces:**
- Consumes: Task 1 — `ShapeClip(frame:radii:screen:)`, `DisplayList.pushClip(_:shape:)`, `DisplayList.shapes`, `RectInstance.shape`; `_GroupModifier`, `PaintProps(radii:clipsChildren:)`, `list.transforms` (экранные преобразования кадра).
- Produces: `FrameSnapshot.ClipShapeInfo { frame, radii, transform }`, `FrameSnapshot.clipShapes`; `pushClip.paint` — индекс формы или −1; `ClipShape { .rect, .roundedRect(radii:), .capsule }`, `ClipShape.roundedRect(cornerRadius:)`; `View.clipShape(_:)`, `View.cornerRadius(_:)`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ClipShapeTests.swift`:

```swift
import Testing
@testable import Blink

private struct Card: View {
  var shape: ClipShape
  var angle: Float = 0
  var body: some View {
    ZStack(alignment: .topLeading) {
      Rectangle(fill: .white).frame(width: 40, height: 40)
    }
    .frame(width: 40, height: 40)
    .clipShape(shape)
    .rotationEffect(.degrees(angle))
    .offset(x: 10, y: 10)
  }
}

@UIActor private func snapshot(_ v: some View) -> FrameSnapshot {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

@Test @UIActor func roundedClipCarriesItsShapeIntoTheSnapshot() {
  let snap = snapshot(Card(shape: .roundedRect(cornerRadius: 8)))
  let push = snap.ops.first { $0.kind == .pushClip }!
  #expect(push.paint == 0 && snap.clipShapes.count == 1)
  #expect(snap.clipShapes[0].radii == SIMD4(repeating: 8) && snap.clipShapes[0].frame == Rect(x: 10, y: 10, width: 40, height: 40))
}

@Test @UIActor func plainClipHasNoShapeButARotatedOneDoes() {
  #expect(snapshot(Card(shape: .rect)).ops.first { $0.kind == .pushClip }!.paint == -1)
  let rotated = snapshot(Card(shape: .rect, angle: 30))
  let push = rotated.ops.first { $0.kind == .pushClip }!
  #expect(push.paint == 0 && rotated.clipShapes[0].radii == .zero && rotated.clipShapes[0].transform != 0)
}

@Test @UIActor func displayListStampsTheShapeAndInvertsTheScreenTransform() {
  var list = DisplayList()
  DisplayListBuilder.build(snapshot(Card(shape: .roundedRect(cornerRadius: 8))), into: &list)
  #expect(list.shapes.count == 2 && list.rects.allSatisfy { $0.shape == 1 })   // белый квадрат касается углов формы
  #expect(list.shapes[1].inverse.apply(SIMD2(11, 11)) == SIMD2(1, 1) && list.shapes[1].size == SIMD2(40, 40))
  var plain = DisplayList()
  DisplayListBuilder.build(snapshot(Card(shape: .rect)), into: &plain)
  #expect(plain.shapes.count == 1 && plain.rects.allSatisfy { $0.shape == 0 })
}

@Test @UIActor func capsuleAndCornerRadiusMapToRadii() {
  #expect(ClipShape.capsule.radii == SIMD4(repeating: 1e5) && ClipShape.rect.radii == .zero)
  let snap = snapshot(Rectangle(fill: .white).frame(width: 20, height: 20).cornerRadius(6))
  #expect(snap.clipShapes.first?.radii == SIMD4(repeating: 6))
}

@Test @UIActor func roundedClipRendersRoundCorners() throws {
  let snap = snapshot(Card(shape: .roundedRect(cornerRadius: 20)))
  let p = try PixelHarness.render(size: (100, 100)) { DisplayListBuilder.build(snap, into: &$0) }
  #expect(p[11, 11].r < 10 && p[30, 30].r > 245 && p[30, 11].r > 200)   // угол срезан, центр и середина стороны — белые
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `ClipShape`, `clipShapes`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/FrameSnapshot.swift` — после `IslandItem`:

```swift
  /// Форма clip'а кадра (решение 4 плана 11): рамка ноды в op-пространстве её скролла, радиусы и ПОЛНЫЙ индекс её
  /// преобразования (у op'а clip'а — только внешняя часть цепочки). Render thread строит по ней ShapeClip под сдвиги
  /// скроллов. `pushClip.paint` — индекс сюда; −1 — формы нет (хватает scissor'а).
  public struct ClipShapeInfo: Equatable, Sendable {
    public var frame: Rect
    public var radii: SIMD4<Float>
    public var transform: Int32
  }
```

поле `public internal(set) var clipShapes: ContiguousArray<ClipShapeInfo> = []` (рядом с `islands`), в `reset` — `clipShapes.removeAll(keepingCapacity: true)`; в `visit` ветка `if p.clipsChildren` (с ponytail про поворот — заменить текст на «clip под поворотом и со скруглением режет форма (решение 4 плана 11); scissor — по ограничивающему прямоугольнику образа; hit-test — по нему же (ponytail решения 5)»):

```swift
    if p.clipsChildren {
      childClip = clip.intersection(box)
      if childClip.isEmpty { return }
      var shape: Int32 = -1
      if p.radii != .zero || xform != 0 {
        shape = Int32(out.clipShapes.count)
        out.clipShapes.append(FrameSnapshot.ClipShapeInfo(frame: frame, radii: p.radii, transform: xform))
      }
      out.ops.append(Op(kind: .pushClip, node: i, paint: shape, opacity: a, frame: childClip, transform: clipXform))
    }
```

doc у `Op.paint`: дописать «.pushClip — индекс в clipShapes или −1 (решение 4 плана 11)».

`Sources/Blink/Tree/DisplayListBuilder.swift` — ветка `.pushClip`:

```swift
      case .pushClip:
        let scissor = op.transform == 0 ? frame : list.transforms[Int(op.transform)].bounds(frame)
        // Форма (решение 4 плана 11): скругление или неосевое экранное преобразование — край режет SDF, scissor — по
        // ограничивающему прямоугольнику; осевой прямоугольник режет scissor сам.
        var shape: ShapeClip? = nil
        if op.paint >= 0 {
          let info = s.clipShapes[Int(op.paint)]
          let screen = list.transforms[Int(info.transform)]
          if info.radii != .zero || screen.c0.y != 0 || screen.c1.x != 0 {
            shape = ShapeClip(frame: info.frame.offset(by: -list.translation), radii: info.radii, screen: screen)
          }
        }
        list.pushClip(scissor, shape: shape)
```

(прежний ponytail «clip под поворотом — scissor…» удалить).

`Sources/Blink/View/Modifiers.swift` — перед `extension View`:

```swift
/// Форма clip'а (решение 5 плана 11): край режется со сглаживанием, в том числе под поворотом.
public enum ClipShape: Equatable, Sendable {
  case rect
  /// Радиусы углов: tl, tr, br, bl.
  case roundedRect(radii: SIMD4<Float>)
  /// Радиус — половина меньшей стороны: пилюля; в квадратной рамке — круг. ponytail: радиус 1e5 (SDF зажимает) —
  /// анимация к конечному радиусу идёт с рывком; апгрейд — флаг «половина стороны» в форме.
  case capsule
  public static func roundedRect(cornerRadius r: Float) -> ClipShape { .roundedRect(radii: SIMD4(repeating: r)) }
  var radii: SIMD4<Float> {
    switch self {
    case .rect: .zero
    case .roundedRect(let r): r
    case .capsule: SIMD4(repeating: 1e5)
    }
  }
}
```

в `extension View` после `clipped()`:

```swift
  /// Обрезать поддерево по форме (как `.clipShape` у SwiftUI); радиусы анимируются. ponytail: hit-test режет по рамке,
  /// а не по форме; острова (UIView) формой не режутся.
  public func clipShape(_ s: ClipShape) -> _GroupModifier<Self> {
    .init(paint: PaintProps(radii: s.radii, clipsChildren: true), content: self)
  }
  /// Скруглить углы поддерева: `.clipShape(.roundedRect(cornerRadius: r))`.
  public func cornerRadius(_ r: Float) -> _GroupModifier<Self> { clipShape(.roundedRect(cornerRadius: r)) }
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/Tree/DisplayListBuilder.swift Sources/Blink/View/Modifiers.swift Tests/BlinkTests/ClipShapeTests.swift
git commit -m "feat: clipShape и cornerRadius — форма clip'а от View до кадра, повёрнутый clip режется точно" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 3: «Крест» формы и бенчмарк clip 2k

**Files:**
- Modify: `Sources/Blink/Render/DisplayList.swift`, `Sources/Blink/Tree/DisplayListBuilder.swift`
- Create: `Tests/BlinkBenchmarks/ClipBenchmark.swift`
- Test: `Tests/BlinkTests/ClipShapeTests.swift`

**Interfaces:**
- Consumes: Task 1–2 — `DisplayList.pushClip(_:shape:)`, `addRect`/`addQuad`, `ClipShapeInfo`, `cornerRadius`.
- Produces: `DisplayList.pushClip(_ c: Rect, shape: ShapeClip?, bands: (h: Rect, v: Rect)? = nil)`; rect/quad без преобразования и тени внутри полосы формы без предков-форм получает `shape = 0`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ClipShapeTests.swift` — добавить:

```swift
/// Карточка 100×60 со скруглением 12 и отступом 16 внутри: полоса 68×28 вдали от углов, полоса во всю ширину — в углах.
private struct Padded: View {
  var body: some View {
    VStack(spacing: 0) {
      Rectangle(fill: .white).frame(height: 30)                  // касается верхних углов
      Rectangle(fill: RGBA(r: 0, g: 0, b: 1)).frame(height: 30).padding(Insets(leading: 16, trailing: 16))   // вдали от углов
    }
    .frame(width: 100, height: 60)
    .cornerRadius(12)
  }
}

@Test @UIActor func rectsAwayFromTheCornersKeepNoShapeAndStayOpaque() {
  var list = DisplayList()
  DisplayListBuilder.build(snapshot(Padded()), into: &list)
  let white = list.rects.first { $0.color0 == SIMD4(1, 1, 1, 1) }!, blue = list.rects.first { $0.color0 == SIMD4(0, 0, 1, 1) }!
  #expect(white.shape == 1 && blue.shape == 0)
  var frame = FrameBatches()
  BatchBuilder.build(list, into: &frame)
  #expect(frame.opaque.reduce(0) { $0 + Int($1.count) } == 1)   // синий — в непрозрачном проходе, белый — в прозрачном
}
```

`Tests/BlinkBenchmarks/ClipBenchmark.swift`:

```swift
import XCTest
@testable import Blink

/// 200 карточек 90×60 со скруглением 12: заголовок во всю ширину (касается углов) и 9 строк с отступом 14 (внутри
/// вертикальной полосы «креста» 13…77 — вдали от углов).
private struct ClipGrid: View {
  var body: some View {
    VStack(spacing: 4) {
      ForEach(0..<50) { r in
        HStack(spacing: 4) {
          ForEach(0..<4) { c in
            VStack(spacing: 0) {
              Rectangle(fill: RGBA(r: 0.3, g: 0.4, b: Float(c) / 4)).frame(height: 15)
              ForEach(0..<9) { _ in
                Rectangle(fill: RGBA(r: Float(r % 2), g: 0.8, b: 0.5)).frame(height: 5).padding(Insets(leading: 14, trailing: 14))
              }
            }
            .frame(width: 90, height: 60)
            .cornerRadius(12)
          }
        }
      }
    }
  }
}

final class ClipBenchmark: XCTestCase {
  /// Подпроект 11: display list + batches кадра со 200 формами clip'а — 0 malloc; «крест» держит строки непрозрачными.
  func testClip2k() async {
    let (median, allocs, shapes, opaque, total) = await Task { @UIActor () -> (Double, Int, Int, Int, Int) in
      let scene = Scene(viewport: SIMD2(393, 3200))
      scene.setContent(ClipGrid())
      scene.commit()
      let snap = scene.source.snapshot
      var list = DisplayList(), frame = FrameBatches()
      DisplayListBuilder.build(snap, into: &list); BatchBuilder.build(list, into: &frame)   // прогрев capacity
      var xs: [Double] = []
      xs.reserveCapacity(31)
      var k = 0
      while k < 31 {
        let t0 = ContinuousClock.now
        DisplayListBuilder.build(snap, into: &list); BatchBuilder.build(list, into: &frame)
        let d = (ContinuousClock.now - t0).components
        xs.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
        k += 1
      }
      let allocs = MallocCounter.mallocs { DisplayListBuilder.build(snap, into: &list); BatchBuilder.build(list, into: &frame) }
      xs.sort()
      return (xs[15], allocs, list.shapes.count - 1, frame.opaque.reduce(0) { $0 + Int($1.count) }, list.rects.count)
    }.value
    print("clip 2k: \(shapes) shapes, \(opaque) of \(total) rects opaque, display list + batches median \(median * 1000) ms, allocs \(allocs) per frame")
    XCTAssertEqual(shapes, 200)
    XCTAssertEqual(total, 2000)
    XCTAssertEqual(opaque, 1800)                // 9 строк карточки вдали от углов
    #if !DEBUG
    XCTAssertEqual(allocs, 0, "display list кадра с формами аллоцирует")
    #endif
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(median, 0.001, "clip 2k: display list + batches > 1 ms")
    #endif
  }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL — синий rect получает форму (`blue.shape == 1`).

- [ ] **Step 3: Implement**

`Sources/Blink/Render/DisplayList.swift` — параллельный формам массив полос и проверка:

```swift
  /// «Крест» формы (решение 3 плана 11): горизонтальная и вертикальная полосы рамки формы без угловых областей, на
  /// экране; параллельно `shapes`. Пустые — форма под поворотом или вложенная: не проверять.
  private var bands: ContiguousArray<(h: Rect, v: Rect)> = [(.zero, .zero)]
```

(`reset`: `bands.removeAll(keepingCapacity: true); bands.append((.zero, .zero))`). `pushClip`:

```swift
  public mutating func pushClip(_ c: Rect, shape: ShapeClip? = nil, bands b: (h: Rect, v: Rect)? = nil) {
    clips.append(currentClip.intersection(c))
    clipStack.append(Int32(clips.count - 1))
    if var s = shape {
      s.parent = currentShape
      bands.append(s.parent == 0 ? (b ?? (.zero, .zero)) : (.zero, .zero))   // у вложенной формы «креста» нет
      shapes.append(s)
      shapeStack.append(UInt32(shapes.count - 1))
    } else {
      shapeStack.append(currentShape)
    }
  }

  /// Форма для инстанса с экранным прямоугольником r (без преобразования и тени): внутри «креста» — 0.
  @inline(__always) private func shape(for r: Rect) -> UInt32 {
    let s = currentShape
    guard s != 0 else { return 0 }
    let b = bands[Int(s)]
    return b.h.contains(r) || b.v.contains(r) ? 0 : s
  }
```

`addRect`: `r.shape = r.transform == 0 && r.blur == 0 ? shape(for: Rect(origin: r.origin, size: r.size)) : currentShape`; `addQuad`: `q.shape = q.transform == 0 ? shape(for: Rect(origin: q.origin, size: q.size)) : currentShape`. Если у `Rect` нет `contains(_ r: Rect)`, добавить в `Sources/Blink/Core/Rect.swift`: `public func contains(_ r: Rect) -> Bool { r.x >= x && r.y >= y && r.maxX <= maxX && r.maxY <= maxY }` (пустая полоса ничего не содержит — ширина/высота 0 при непустом r; проверить на `Rect.zero`).

`Sources/Blink/Tree/DisplayListBuilder.swift` — в ветке `.pushClip` полосы для формы без преобразования:

```swift
        var bands: (h: Rect, v: Rect)? = nil
        if shape != nil, info.transform == 0 {
          let f = info.frame.offset(by: -list.translation)
          let r = min(info.radii.max(), min(f.size.x, f.size.y) / 2) + 1   // + 1 pt: AA-ramp инстанса не заходит в угол
          bands = (Rect(x: f.x, y: f.y + r, width: f.size.x, height: max(0, f.size.y - 2 * r)),
                   Rect(x: f.x + r, y: f.y, width: max(0, f.size.x - 2 * r), height: f.size.y))
        }
        list.pushClip(scissor, shape: shape, bands: bands)
```

(переменные `info`/`shape` — поднять из `if op.paint >= 0` так, чтобы `bands` их видел; `info.transform == 0` — экран формы тождественен с точностью до сдвига скролла, уже вычтенного из рамки).

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`, `BENCH` (строка `clip 2k: 200 shapes, 1800 of 2000 rects opaque, …, allocs 0 per frame`; прежние бенчмарки — не хуже).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Render/DisplayList.swift Sources/Blink/Tree/DisplayListBuilder.swift Sources/Blink/Core/Rect.swift Tests/BlinkTests/ClipShapeTests.swift Tests/BlinkBenchmarks/ClipBenchmark.swift
git commit -m "perf: «крест» формы clip'а — инстансы вдали от углов без SDF и в непрозрачном проходе; бенчмарк clip 2k" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 4: Демо — круглые аватары и обрезанная карточка

**Files:**
- Modify: `Demo/Sources/ListDemo.swift`, `Demo/Sources/AnimDemo.swift`
- Create: `Demo/Maestro/anim-clip.yaml`

**Interfaces:**
- Consumes: Task 2 — `.clipShape(.capsule)`, `.cornerRadius(_:)`.
- Produces: аватары `list` — круги; карточка `anim` — белая с наклонной полосой, скруглённая.

- [ ] **Step 1: Demo**

`Demo/Sources/ListDemo.swift` — у аватара: `Image(url: avatar).frame(width: 40, height: 40).clipShape(.capsule)`; doc строки — дописать «аватар — круг (clipShape, решение 5 плана 11)».

`Demo/Sources/AnimDemo.swift` — карточка: заменить `Rectangle(fill: .white, radius: 16).frame(width: 160, height: 90)` на

```swift
      ZStack {
        Rectangle(fill: .white)
        Rectangle(fill: RGBA(r: 0.95, g: 0.45, b: 0.3)).frame(width: 40, height: 200).rotationEffect(.degrees(30))
      }
      .frame(width: 160, height: 90)
      .cornerRadius(16)
```

(модификаторы `.onDrag`, `.rotationEffect`, `.scaleEffect`, `.offset` остаются как были); doc `AnimScreen` — дописать «карточка — белая с наклонной полосой, обрезана скруглением 16: полоса режется краем и под наклоном карточки (форма clip'а, план 11)».

- [ ] **Step 2: Maestro flow**

`Demo/Maestro/anim-clip.yaml`:

```yaml
# Сцена anim (подпроект 11): карточка с полосой, обрезанной скруглением; кадр — для глаза (полоса не выходит за углы).
# Запуск: MAESTRO anim anim-clip.yaml
appId: dev.blink.BlinkDemo
---
- waitForAnimationToEnd:
    timeout: 3000
- takeScreenshot: anim-clip
```

- [ ] **Step 3: Build and run**

Run: `DEMO`; `MAESTRO anim anim-clip.yaml`; `MAESTRO list list-a11y.yaml`. Expected: BUILD SUCCEEDED; флоу зелёные; на скриншоте `anim-clip` полоса карточки не выходит за её скруглённые углы (прочитать PNG и описать; на симуляторе rect'ы рисуются, текст и картинки — нет).

- [ ] **Step 4: Commit**

```bash
git add Demo/Sources/ListDemo.swift Demo/Sources/AnimDemo.swift Demo/Maestro/anim-clip.yaml
git commit -m "feat: демо — круглые аватары list, карточка anim с полосой под скруглением" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

## Приёмка

1. `TEST`, `TEST-IOS`, `BENCH` зелёные; `clip 2k: 200 shapes, 1800 of 2000 rects opaque, …, allocs 0 per frame`; прежние бенчмарки не хуже прошлой приёмки.
2. `DEMO` собирается; Maestro `anim-clip`, `list-a11y` зелёные; скриншот `anim-clip` — полоса внутри скруглённых углов.
3. На устройстве (шаг пользователя): `list` — круглые аватары с гладким краем, 120 fps при прокрутке; `anim` — полоса карточки режется скруглением и под наклоном при перетаскивании, край гладкий.
