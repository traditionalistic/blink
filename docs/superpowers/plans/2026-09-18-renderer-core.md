# Renderer Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Metal-рендерер Blink: из плоского `DisplayList` (прямоугольники, текстурные quad'ы, clip) за один command buffer нарисовать кадр в `CAMetalLayer` на 120 Hz, с offscreen-тестами по пикселям и бенчмарком на 20k rect.

**Architecture:** Чистые стадии `DisplayList -> BatchBuilder -> FrameBatches` (без Metal, тестируются на Mac), затем `Renderer.encode` (Metal, тестируется offscreen рендером в `MTLTexture` с чтением пикселей). Инстансированные quad'ы: SDF rounded rect и textured quad с таблицей текстур через argument buffer (Metal 3 `MTLResourceID`). Непрозрачные rect рисуются первыми с depth write, прозрачные после в painter's order. Тройная буферизация, `CAMetalDisplayLink` на выделенном треде.

**Tech Stack:** Swift 6.3, SwiftPM, Metal 3, Swift Testing, XCTest (только для `measure`), xcodegen для демо-приложения. Тесты запускаются через `xcodebuild test` (SwiftPM из CLI не компилирует `.metal`, проверено спайком).

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (разделы 1, 2, 3, 6, 12, 13.1)

## Global Constraints

- Платформа продукта: iOS 18+. macOS 15 в `Package.swift` только чтобы гонять тесты на Mac; никакого AppKit-кода.
- Swift 6, strict concurrency (`swiftLanguageMode: .v6`). Metal-объекты живут только на render thread; классы, которые их держат, помечаются `@unchecked Sendable` с комментарием, какой тред владеет.
- Чистота: `DisplayList`, `BatchBuilder`, расчёт depth и scissor это чистые функции над value-типами. Побочные эффекты только в `Renderer`, `FrameLoop`, `HostView`.
- Ноль аллокаций в горячем цикле после прогрева: рабочие массивы `removeAll(keepingCapacity: true)`, `MTLBuffer` растут только при переполнении.
- Никаких `any` на горячем пути. Инстансы это `@frozen` структуры с явным layout, размер проверяется тестом.
- Бюджет: encode ≤ 3 мс на 20k rect (iPhone 15 Pro и новее). На Mac бенч только печатает время.
- Команда тестов: `xcodebuild test -scheme Blink-Package -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`. Далее по тексту: `TEST`.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"`.

## Отложено (не в этом плане)

Инкрементальные GPU-буферы, half-float инстансы, rounded clip через стенсил, opacity-группы, assert «0 malloc за кадр» (появится в подпроекте RenderTree, где есть дерево), scroll offset в render thread (подпроект 5).

## File Structure

```
Package.swift
Sources/Blink/
  Render/
    Instances.swift       GPU-структуры RectInstance, QuadInstance, Uniforms (+ mirror в MSL)
    DisplayList.swift     DisplayList + ClipRect: команды кадра, стек clip'ов (чистый)
    BatchBuilder.swift    DisplayList -> FrameBatches: depth, сортировка, разбиение на батчи (чистый)
    Shaders.metal         rect SDF и textured quad шейдеры, TextureTable
    MetalContext.swift    device, queue, library, pipelines, depth state (создаётся один раз)
    TextureTable.swift    слоты текстур -> буфер MTLResourceID
    RingBuffer.swift      MTLBuffer x3 с ростом при переполнении
    Renderer.swift        encode(FrameBatches) в MTLRenderCommandEncoder; offscreen render в текстуру
    FrameLoop.swift       [iOS] CAMetalDisplayLink на выделенном треде, семафор x3, FrameSource
    HostView.swift        [iOS] UIView с CAMetalLayer
  Diagnostics/
    Signposts.swift       os_signpost интервалы по стадиям
    FrameStats.swift      кольцо таймингов, fps, среднее/p99 (чистый)
Tests/BlinkTests/
  InstancesTests.swift
  DisplayListTests.swift
  BatchBuilderTests.swift
  RendererPixelTests.swift
  FrameStatsTests.swift
Tests/BlinkBenchmarks/
  EncodeBenchmark.swift   XCTest measure: 20k rect encode
Demo/
  project.yml             xcodegen
  Sources/AppDelegate.swift, StressScene.swift
```

---

### Task 1: Package scaffold и загрузка Metal-библиотеки

**Files:**
- Create: `Package.swift`
- Create: `Sources/Blink/Render/Shaders.metal`
- Create: `Sources/Blink/Render/MetalContext.swift`
- Create: `Tests/BlinkTests/MetalContextTests.swift`
- Create: `.gitignore`

**Interfaces:**
- Produces: `MetalContext(device:)` с полями `device: MTLDevice`, `queue: MTLCommandQueue`, `library: MTLLibrary`; `static func make() throws -> MetalContext`; `enum MetalError: Error { case noDevice, noLibrary, noFunction(String) }`. Pipelines добавятся в Task 5.

- [ ] **Step 1: Package.swift, .gitignore, пустой шейдер**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Blink",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "Blink", targets: ["Blink"])],
  targets: [
    .target(name: "Blink", resources: [.process("Render/Shaders.metal")]),
    .testTarget(name: "BlinkTests", dependencies: ["Blink"]),
    .testTarget(name: "BlinkBenchmarks", dependencies: ["Blink"]),
  ],
  swiftLanguageModes: [.v6]
)
```

`.gitignore`:
```
.build/
Demo/BlinkDemo.xcodeproj/
Demo/DerivedData/
*.xcuserstate
```

`Sources/Blink/Render/Shaders.metal` (пока заглушка, тело придёт в Task 5):
```metal
#include <metal_stdlib>
using namespace metal;

vertex float4 blink_probe_vertex(uint vid [[vertex_id]]) { return float4(0, 0, 0, 1); }
```

Создай `Tests/BlinkBenchmarks/Placeholder.swift` с одной строкой `import XCTest`, иначе target пустой и пакет не соберётся. Task 7 заменит файл.

- [ ] **Step 2: Failing test**

`Tests/BlinkTests/MetalContextTests.swift`:
```swift
import Testing
@testable import Blink

@Test func metalContextLoadsShaderLibrary() throws {
  let ctx = try MetalContext.make()
  #expect(ctx.library.functionNames.contains("blink_probe_vertex"))
}
```

- [ ] **Step 3: Run, expect compile failure "cannot find 'MetalContext'"**

Run: `TEST`

- [ ] **Step 4: MetalContext**

`Sources/Blink/Render/MetalContext.swift`:
```swift
import Metal
import Foundation

public enum MetalError: Error, Equatable {
  case noDevice
  case noLibrary
  case noFunction(String)
}

/// Живёт на render thread. Все поля неизменяемы после init, поэтому ссылку можно
/// передавать между тредами; вызывать методы Metal-объектов только с render thread.
public final class MetalContext: @unchecked Sendable {
  public let device: MTLDevice
  public let queue: MTLCommandQueue
  public let library: MTLLibrary

  public init(device: MTLDevice) throws {
    self.device = device
    guard let queue = device.makeCommandQueue() else { throw MetalError.noDevice }
    self.queue = queue
    guard let library = try? device.makeDefaultLibrary(bundle: .module) else { throw MetalError.noLibrary }
    self.library = library
  }

  public static func make() throws -> MetalContext {
    guard let device = MTLCreateSystemDefaultDevice() else { throw MetalError.noDevice }
    return try MetalContext(device: device)
  }
}
```

- [ ] **Step 5: Run, expect PASS**

Run: `TEST`. Если `Bundle.module` не содержит metallib, проверь, что тест запущен через `xcodebuild`, а не `swift test` (см. Global Constraints).

- [ ] **Step 6: Commit**

```bash
git add Package.swift .gitignore Sources Tests
git commit -m "feat: package scaffold, Metal context and shader library loading" -m "Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 2: GPU-структуры инстансов

**Files:**
- Create: `Sources/Blink/Render/Instances.swift`
- Create: `Tests/BlinkTests/InstancesTests.swift`

**Interfaces:**
- Produces: `RectInstance` (96 байт), `QuadInstance` (64 байта), `Uniforms` (16 байт), `RGBA`. Точный layout ниже; Task 5 повторяет его в MSL байт в байт.

- [ ] **Step 1: Failing test на размеры и порядок полей**

```swift
import Testing
@testable import Blink

@Test func instanceLayoutsMatchShaderContract() {
  #expect(MemoryLayout<RectInstance>.stride == 96)
  #expect(MemoryLayout<RectInstance>.alignment == 16)
  #expect(MemoryLayout<QuadInstance>.stride == 64)
  #expect(MemoryLayout<Uniforms>.stride == 16)
  #expect(MemoryLayout<RectInstance>.offset(of: \.color1) == 48)
  #expect(MemoryLayout<RectInstance>.offset(of: \.depth) == 92)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.slot) == 48)
}

@Test func rgbaToSIMDIsStraightAlpha() {
  let c = RGBA(r: 1, g: 0.5, b: 0, a: 0.25)
  #expect(c.simd == SIMD4<Float>(1, 0.5, 0, 0.25))
  #expect(c.isOpaque == false)
  #expect(RGBA.white.isOpaque)
}
```

- [ ] **Step 2: Run, expect compile failure**

- [ ] **Step 3: Instances.swift**

```swift
import simd

@frozen public struct RGBA: Hashable, Sendable {
  public var r: Float, g: Float, b: Float, a: Float
  public init(r: Float, g: Float, b: Float, a: Float = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
  public static let white = RGBA(r: 1, g: 1, b: 1)
  public static let black = RGBA(r: 0, g: 0, b: 0)
  public static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)
  @inlinable public var simd: SIMD4<Float> { SIMD4(r, g, b, a) }
  @inlinable public var isOpaque: Bool { a >= 1 }
}

/// Зеркало `RectInstance` в Shaders.metal. Straight alpha, премультипликация в шейдере.
/// 96 байт. Меняешь поле здесь, меняй в MSL и в InstancesTests.
@frozen public struct RectInstance: Sendable {
  public var origin: SIMD2<Float>      // 0   points
  public var size: SIMD2<Float>        // 8
  public var radii: SIMD4<Float>       // 16  tl, tr, br, bl
  public var color0: SIMD4<Float>      // 32  fill / gradient start
  public var color1: SIMD4<Float>      // 48  gradient end (== color0 если axis == 0)
  public var borderColor: SIMD4<Float> // 64
  public var borderWidth: Float        // 80
  public var blur: Float               // 84  > 0: это тень, ширина размытия
  public var gradientAxis: Float       // 88  0 none, 1 горизонтально, 2 вертикально
  public var depth: Float              // 92  0 = ближе к зрителю, 1 = дальше
  public init(origin: SIMD2<Float>, size: SIMD2<Float>, radii: SIMD4<Float> = .zero,
              color0: SIMD4<Float>, color1: SIMD4<Float>? = nil, borderColor: SIMD4<Float> = .zero,
              borderWidth: Float = 0, blur: Float = 0, gradientAxis: Float = 0, depth: Float = 0) {
    self.origin = origin; self.size = size; self.radii = radii
    self.color0 = color0; self.color1 = color1 ?? color0; self.borderColor = borderColor
    self.borderWidth = borderWidth; self.blur = blur; self.gradientAxis = gradientAxis; self.depth = depth
  }
}

/// 64 байта. uv в [0,1] по текстуре слота `slot` из TextureTable.
@frozen public struct QuadInstance: Sendable {
  public var origin: SIMD2<Float>   // 0
  public var size: SIMD2<Float>     // 8
  public var uv0: SIMD2<Float>      // 16
  public var uv1: SIMD2<Float>      // 24
  public var tint: SIMD4<Float>     // 32
  public var slot: UInt32           // 48
  public var depth: Float           // 52
  public var _pad: SIMD2<Float> = .zero // 56
  public init(origin: SIMD2<Float>, size: SIMD2<Float>, uv0: SIMD2<Float> = .zero, uv1: SIMD2<Float> = SIMD2(1, 1),
              tint: SIMD4<Float> = SIMD4(1, 1, 1, 1), slot: UInt32, depth: Float = 0) {
    self.origin = origin; self.size = size; self.uv0 = uv0; self.uv1 = uv1
    self.tint = tint; self.slot = slot; self.depth = depth
  }
}

/// 16 байт. viewport в points, scale = pixels per point.
@frozen public struct Uniforms: Sendable {
  public var viewport: SIMD2<Float>
  public var scale: Float
  public var _pad: Float = 0
  public init(viewport: SIMD2<Float>, scale: Float) { self.viewport = viewport; self.scale = scale }
}
```

- [ ] **Step 4: Run, expect PASS**

- [ ] **Step 5: Commit** `feat: GPU instance structs with layout contract test`

---

### Task 3: DisplayList и ClipRect (чистые)

**Files:**
- Create: `Sources/Blink/Render/DisplayList.swift`
- Create: `Tests/BlinkTests/DisplayListTests.swift`

**Interfaces:**
- Consumes: `RectInstance`, `QuadInstance` из Task 2.
- Produces: `ClipRect` (`.infinite`, `intersection(_:)`, `isEmpty`), `DisplayList` с `rects`, `quads`, `clips`, `items`, `addRect`, `addQuad`, `pushClip`, `popClip`, `reset()`, `DisplayList.Kind` (`.rect`, `.quad`), `DisplayList.Item { kind, index, clip }`. `clips[0]` всегда `.infinite`. Depth в инстансах игнорируется, его назначит BatchBuilder.

- [ ] **Step 1: Failing tests**

```swift
import Testing
@testable import Blink

@Test func clipIntersectionAndEmpty() {
  let a = ClipRect(x: 0, y: 0, width: 10, height: 10)
  let b = ClipRect(x: 5, y: 5, width: 10, height: 10)
  #expect(a.intersection(b) == ClipRect(x: 5, y: 5, width: 5, height: 5))
  #expect(a.intersection(ClipRect(x: 20, y: 20, width: 1, height: 1)).isEmpty)
  #expect(a.intersection(.infinite) == a)
}

@Test func displayListRecordsItemsInPainterOrderWithClipIndex() {
  var list = DisplayList()
  list.addRect(RectInstance(origin: .zero, size: SIMD2(1, 1), color0: SIMD4(1, 0, 0, 1)))
  list.pushClip(ClipRect(x: 0, y: 0, width: 10, height: 10))
  list.pushClip(ClipRect(x: 5, y: 5, width: 10, height: 10))
  list.addQuad(QuadInstance(origin: .zero, size: SIMD2(1, 1), slot: 3))
  list.popClip()
  list.addRect(RectInstance(origin: .zero, size: SIMD2(2, 2), color0: SIMD4(0, 1, 0, 1)))
  list.popClip()

  #expect(list.items.map(\.kind) == [.rect, .quad, .rect])
  #expect(list.items.map(\.index) == [0, 0, 1])
  #expect(list.items.map(\.clip) == [0, 2, 1])
  #expect(list.clips[0] == .infinite)
  #expect(list.clips[2] == ClipRect(x: 5, y: 5, width: 5, height: 5))
  #expect(list.currentClip == .infinite)
}

@Test func displayListResetKeepsCapacity() {
  var list = DisplayList()
  for _ in 0..<100 { list.addRect(RectInstance(origin: .zero, size: .zero, color0: .zero)) }
  let cap = list.rects.capacity
  list.reset()
  #expect(list.rects.isEmpty && list.items.isEmpty && list.clips.count == 1)
  #expect(list.rects.capacity == cap)
}
```

- [ ] **Step 2: Run, expect compile failure**

- [ ] **Step 3: DisplayList.swift**

```swift
import simd

@frozen public struct ClipRect: Hashable, Sendable {
  public var x: Float, y: Float, width: Float, height: Float
  public init(x: Float, y: Float, width: Float, height: Float) {
    self.x = x; self.y = y; self.width = width; self.height = height
  }
  public static let infinite = ClipRect(x: -1e9, y: -1e9, width: 2e9, height: 2e9)
  @inlinable public var isEmpty: Bool { width <= 0 || height <= 0 }
  @inlinable public var maxX: Float { x + width }
  @inlinable public var maxY: Float { y + height }
  @inlinable public func intersection(_ o: ClipRect) -> ClipRect {
    let nx = max(x, o.x), ny = max(y, o.y)
    return ClipRect(x: nx, y: ny, width: max(0, min(maxX, o.maxX) - nx), height: max(0, min(maxY, o.maxY) - ny))
  }
}

/// Плоский список команд одного кадра в painter's order. Value-тип, чистые мутации.
public struct DisplayList: Sendable {
  @frozen public enum Kind: UInt8, Sendable { case rect, quad }
  @frozen public struct Item: Equatable, Sendable {
    public var kind: Kind
    public var index: Int32   // в rects или quads
    public var clip: Int32    // в clips
  }

  public private(set) var rects: ContiguousArray<RectInstance> = []
  public private(set) var quads: ContiguousArray<QuadInstance> = []
  public private(set) var clips: ContiguousArray<ClipRect> = [.infinite]
  public private(set) var items: ContiguousArray<Item> = []
  private var clipStack: ContiguousArray<Int32> = [0]

  public init() {}

  public var currentClip: ClipRect { clips[Int(clipStack[clipStack.count - 1])] }

  public mutating func reset() {
    rects.removeAll(keepingCapacity: true)
    quads.removeAll(keepingCapacity: true)
    items.removeAll(keepingCapacity: true)
    clips.removeAll(keepingCapacity: true); clips.append(.infinite)
    clipStack.removeAll(keepingCapacity: true); clipStack.append(0)
  }

  public mutating func addRect(_ r: RectInstance) {
    items.append(Item(kind: .rect, index: Int32(rects.count), clip: clipStack[clipStack.count - 1]))
    rects.append(r)
  }

  public mutating func addQuad(_ q: QuadInstance) {
    items.append(Item(kind: .quad, index: Int32(quads.count), clip: clipStack[clipStack.count - 1]))
    quads.append(q)
  }

  public mutating func pushClip(_ c: ClipRect) {
    clips.append(currentClip.intersection(c))
    clipStack.append(Int32(clips.count - 1))
  }

  public mutating func popClip() {
    precondition(clipStack.count > 1, "popClip without pushClip")
    clipStack.removeLast()
  }
}
```

Без `@inlinable` на `addRect`/`addQuad`: вернуть, когда бенч Task 8 покажет, что вызов через модульную границу заметен.

- [ ] **Step 4: Run, expect PASS**

- [ ] **Step 5: Commit** `feat: DisplayList with clip stack`

---

### Task 4: BatchBuilder (чистый)

**Files:**
- Create: `Sources/Blink/Render/BatchBuilder.swift`
- Create: `Tests/BlinkTests/BatchBuilderTests.swift`

**Interfaces:**
- Consumes: `DisplayList`, `ClipRect`, инстансы.
- Produces: `Batch { kind, start, count, clip }`, `FrameBatches { rects, quads, clips, opaque, transparent, reset() }`, `BatchBuilder.build(_ list: DisplayList, into out: inout FrameBatches)`. Renderer (Task 6) рисует `opaque` батчи первыми с depth write, затем `transparent`. Depth: `Float(n - k) / Float(n + 1)` для k-го item из n, то есть нарисованное позже ближе.

- [ ] **Step 1: Failing tests**

```swift
import Testing
@testable import Blink

private func rect(_ a: Float = 1, radius: Float = 0) -> RectInstance {
  RectInstance(origin: .zero, size: SIMD2(10, 10), radii: SIMD4(repeating: radius), color0: SIMD4(1, 0, 0, a))
}

@Test func opaqueRectsSortedFrontToBackTransparentKeepPainterOrder() {
  var list = DisplayList()
  list.addRect(rect())              // k0 opaque, задний
  list.addRect(rect(0.5))           // k1 transparent
  list.addRect(rect())              // k2 opaque, передний
  list.addRect(rect(1, radius: 4))  // k3 transparent (скругление требует AA)
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)

  #expect(out.opaque.count == 1)
  #expect(out.opaque[0] == Batch(kind: .rect, start: 0, count: 2, clip: 0))
  #expect(out.rects[0].depth < out.rects[1].depth)          // k2 раньше k0
  #expect(out.rects[0].depth == Float(4 - 2) / 5)
  #expect(out.transparent.count == 1)
  #expect(out.transparent[0] == Batch(kind: .rect, start: 2, count: 2, clip: 0))
  #expect(out.rects[2].depth == Float(4 - 1) / 5 && out.rects[3].depth == Float(4 - 3) / 5)
}

@Test func transparentBatchesBreakOnKindAndClip() {
  var list = DisplayList()
  list.addRect(rect(0.5))
  list.addQuad(QuadInstance(origin: .zero, size: SIMD2(1, 1), slot: 0))
  list.addQuad(QuadInstance(origin: .zero, size: SIMD2(1, 1), slot: 7))
  list.pushClip(ClipRect(x: 0, y: 0, width: 5, height: 5))
  list.addQuad(QuadInstance(origin: .zero, size: SIMD2(1, 1), slot: 0))
  list.popClip()
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)
  #expect(out.transparent.map(\.kind) == [.rect, .quad, .quad])
  #expect(out.transparent.map(\.count) == [1, 2, 1])
  #expect(out.transparent.map(\.clip) == [0, 0, 1])
}

@Test func itemsUnderEmptyClipAreCulled() {
  var list = DisplayList()
  list.pushClip(ClipRect(x: 0, y: 0, width: 0, height: 10))
  list.addRect(rect())
  list.popClip()
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)
  #expect(out.rects.isEmpty && out.opaque.isEmpty && out.transparent.isEmpty)
}

@Test func buildReusesCapacity() {
  var list = DisplayList()
  for _ in 0..<1000 { list.addRect(rect()) }
  var out = FrameBatches()
  BatchBuilder.build(list, into: &out)
  let cap = out.rects.capacity
  BatchBuilder.build(list, into: &out)
  #expect(out.rects.capacity == cap && out.rects.count == 1000)
}
```

- [ ] **Step 2: Run, expect compile failure**

- [ ] **Step 3: BatchBuilder.swift**

```swift
import simd

@frozen public struct Batch: Equatable, Sendable {
  public var kind: DisplayList.Kind
  public var start: Int32
  public var count: Int32
  public var clip: Int32
  public init(kind: DisplayList.Kind, start: Int32, count: Int32, clip: Int32) {
    self.kind = kind; self.start = start; self.count = count; self.clip = clip
  }
}

/// Результат BatchBuilder. Владелец переиспользует один экземпляр между кадрами.
public struct FrameBatches: Sendable {
  public internal(set) var rects: ContiguousArray<RectInstance> = []
  public internal(set) var quads: ContiguousArray<QuadInstance> = []
  public internal(set) var clips: ContiguousArray<ClipRect> = [.infinite]
  public internal(set) var opaque: ContiguousArray<Batch> = []
  public internal(set) var transparent: ContiguousArray<Batch> = []
  var opaqueKeys: ContiguousArray<OpaqueKey> = []   // scratch

  struct OpaqueKey { var clip: Int32; var depth: Float; var index: Int32 }

  public init() {}

  public mutating func reset() {
    rects.removeAll(keepingCapacity: true); quads.removeAll(keepingCapacity: true)
    clips.removeAll(keepingCapacity: true)
    opaque.removeAll(keepingCapacity: true); transparent.removeAll(keepingCapacity: true)
    opaqueKeys.removeAll(keepingCapacity: true)
  }
}

public enum BatchBuilder {
  static func isOpaque(_ r: RectInstance) -> Bool {
    r.color0.w >= 1 && (r.gradientAxis == 0 || r.color1.w >= 1)
      && r.borderWidth == 0 && r.blur == 0 && r.radii == .zero
  }

  /// Чистая функция: `out` полностью определяется `list`.
  public static func build(_ list: DisplayList, into out: inout FrameBatches) {
    out.reset()
    out.clips.append(contentsOf: list.clips)
    let n = list.items.count
    let scale = 1 / Float(n + 1)

    // Проход 1: непрозрачные rect в ключи, прозрачное оставляем на проход 2.
    for k in 0..<n {
      let item = list.items[k]
      if item.kind == .rect, isOpaque(list.rects[Int(item.index)]), !list.clips[Int(item.clip)].isEmpty {
        out.opaqueKeys.append(.init(clip: item.clip, depth: Float(n - k) * scale, index: item.index))
      }
    }
    out.opaqueKeys.sort { $0.clip != $1.clip ? $0.clip < $1.clip : $0.depth < $1.depth }
    for key in out.opaqueKeys {
      var r = list.rects[Int(key.index)]
      r.depth = key.depth
      appendBatch(&out.opaque, kind: .rect, clip: key.clip, at: Int32(out.rects.count))
      out.rects.append(r)
    }

    // Проход 2: прозрачное в painter's order.
    for k in 0..<n {
      let item = list.items[k]
      if list.clips[Int(item.clip)].isEmpty { continue }
      let depth = Float(n - k) * scale
      switch item.kind {
      case .rect:
        var r = list.rects[Int(item.index)]
        if isOpaque(r) { continue }
        r.depth = depth
        appendBatch(&out.transparent, kind: .rect, clip: item.clip, at: Int32(out.rects.count))
        out.rects.append(r)
      case .quad:
        var q = list.quads[Int(item.index)]
        q.depth = depth
        appendBatch(&out.transparent, kind: .quad, clip: item.clip, at: Int32(out.quads.count))
        out.quads.append(q)
      }
    }
  }

  static func appendBatch(_ batches: inout ContiguousArray<Batch>, kind: DisplayList.Kind, clip: Int32, at start: Int32) {
    if let last = batches.last, last.kind == kind, last.clip == clip, last.start + last.count == start {
      batches[batches.count - 1].count += 1
    } else {
      batches.append(Batch(kind: kind, start: start, count: 1, clip: clip))
    }
  }
}
```

- [ ] **Step 4: Run, expect PASS**

- [ ] **Step 5: Commit** `feat: BatchBuilder with opaque-first ordering and clip batches`

---

### Task 5: RingBuffer (тройная буферизация MTLBuffer)

**Files:**
- Create: `Sources/Blink/Render/RingBuffer.swift`
- Create: `Tests/BlinkTests/RingBufferTests.swift`

**Interfaces:**
- Consumes: `MetalContext`.
- Produces: `RingBuffer(device:label:initialLength:slots:)`, `func next(minimumLength: Int) -> MTLBuffer`, `func write<T>(_ items: ContiguousArray<T>) -> MTLBuffer`, `func write<T>(_ value: T) -> MTLBuffer`. Renderer в Task 6 вызывает `write` один раз на буфер на кадр; `FrameLoop` гарантирует не больше `slots` кадров в полёте.

- [ ] **Step 1: Failing tests**

```swift
import Testing
import Metal
@testable import Blink

@Test func ringBufferCyclesThroughSlotsAndGrows() throws {
  let ctx = try MetalContext.make()
  let ring = RingBuffer(device: ctx.device, label: "test", initialLength: 64, slots: 3)
  let a = ring.next(minimumLength: 16)
  let b = ring.next(minimumLength: 16)
  let c = ring.next(minimumLength: 16)
  let d = ring.next(minimumLength: 16)
  #expect(a !== b && b !== c && a !== c)
  #expect(a === d)
  let big = ring.next(minimumLength: 1000)
  #expect(big.length >= 1000)
  #expect(big.length >= 2 * 64)   // рост удвоением, не впритык
}

@Test func ringBufferWritesArrayBytes() throws {
  let ctx = try MetalContext.make()
  let ring = RingBuffer(device: ctx.device, label: "test", initialLength: 16, slots: 3)
  let items: ContiguousArray<Float> = [1, 2, 3, 4, 5]
  let buf = ring.write(items)
  let back = UnsafeBufferPointer(start: buf.contents().assumingMemoryBound(to: Float.self), count: 5)
  #expect(Array(back) == [1, 2, 3, 4, 5])
}
```

- [ ] **Step 2: Run, expect compile failure**

- [ ] **Step 3: RingBuffer.swift**

```swift
import Metal

/// Кольцо из `slots` буферов shared storage. Только render thread.
final class RingBuffer {
  private var buffers: [MTLBuffer]
  private var index = -1
  private let device: MTLDevice
  private let label: String

  init(device: MTLDevice, label: String, initialLength: Int, slots: Int = 3) {
    self.device = device
    self.label = label
    buffers = (0..<slots).map { i in
      let b = device.makeBuffer(length: max(initialLength, 16), options: .storageModeShared)!
      b.label = "\(label)#\(i)"
      return b
    }
  }

  func next(minimumLength: Int) -> MTLBuffer {
    index = (index + 1) % buffers.count
    if buffers[index].length < minimumLength {
      var len = buffers[index].length
      while len < minimumLength { len *= 2 }
      let b = device.makeBuffer(length: len, options: .storageModeShared)!
      b.label = "\(label)#\(index)"
      buffers[index] = b
    }
    return buffers[index]
  }

  func write<T>(_ items: ContiguousArray<T>) -> MTLBuffer {
    let bytes = items.count * MemoryLayout<T>.stride
    let buf = next(minimumLength: bytes)
    items.withUnsafeBytes { src in
      if let base = src.baseAddress { buf.contents().copyMemory(from: base, byteCount: bytes) }
    }
    return buf
  }

  func write<T>(_ value: T) -> MTLBuffer {
    let buf = next(minimumLength: MemoryLayout<T>.stride)
    withUnsafeBytes(of: value) { buf.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return buf
  }
}
```

- [ ] **Step 4: Run, expect PASS**

- [ ] **Step 5: Commit** `feat: RingBuffer for triple-buffered MTLBuffers`

---

### Task 6: Шейдеры, Renderer и offscreen пиксельные тесты (rect)

**Files:**
- Modify: `Sources/Blink/Render/Shaders.metal` (заменить заглушку целиком)
- Create: `Sources/Blink/Render/Renderer.swift`
- Create: `Tests/BlinkTests/PixelHarness.swift`
- Create: `Tests/BlinkTests/RendererPixelTests.swift`
- Modify: `Tests/BlinkTests/MetalContextTests.swift` (имя функции `blink_probe_vertex` → `rect_vertex`)

**Interfaces:**
- Consumes: `MetalContext`, `RingBuffer`, `FrameBatches`, `Uniforms`.
- Produces: `Renderer(context:)`, `func encode(_ frame: FrameBatches, uniforms: Uniforms, into commandBuffer: MTLCommandBuffer, target: MTLTexture, clear: RGBA)`. Quad-батчи в этой задаче пропускаются (`continue`), Task 7 включит их. `Renderer.colorFormat == .bgra8Unorm`, `CAMetalLayer` в Task 9 использует тот же формат.
- Тестовый helper `PixelHarness.render(size:scale:clear:_ build: (inout DisplayList) -> Void) -> Pixels`, `Pixels.subscript(x, y) -> (r, g, b, a)` в UInt8.

- [ ] **Step 1: Shaders.metal**

Layout структур байт в байт повторяет `Instances.swift`.

```metal
#include <metal_stdlib>
using namespace metal;

struct Uniforms { float2 viewport; float scale; float pad; };

struct RectInstance {
  float2 origin; float2 size;
  float4 radii;          // tl, tr, br, bl
  float4 color0; float4 color1; float4 borderColor;
  float borderWidth; float blur; float gradientAxis; float depth;
};

struct QuadInstance {
  float2 origin; float2 size; float2 uv0; float2 uv1;
  float4 tint; uint slot; float depth; float2 pad;
};

struct TextureTable { array<texture2d<float>, 64> tex; };

constant bool kOpaque [[function_constant(0)]];

// Triangle strip: 0:(0,0) 1:(1,0) 2:(0,1) 3:(1,1)
static inline float2 unit_corner(uint vid) { return float2(vid & 1u, vid >> 1u); }

static inline float4 to_clip(float2 p, constant Uniforms& u, float depth) {
  float2 ndc = p / u.viewport * 2.0 - 1.0;
  return float4(ndc.x, -ndc.y, depth, 1.0);
}

struct RectVarying { float4 position [[position]]; float2 local; uint iid [[flat]]; };

vertex RectVarying rect_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant RectInstance* rects [[buffer(0)]],
                               constant Uniforms& u [[buffer(1)]]) {
  RectInstance r = rects[iid];
  float pad = r.blur * 3.0;                       // тень выходит за bounds
  float2 local = unit_corner(vid) * (r.size + 2.0 * pad) - pad;
  RectVarying o;
  o.position = to_clip(r.origin + local, u, r.depth);
  o.local = local;
  o.iid = iid;
  return o;
}

// p относительно центра, half = size/2. Возвращает расстояние в points, < 0 внутри.
static inline float sd_rounded_box(float2 p, float2 half, float4 radii) {
  float rad = (p.y < 0.0) ? ((p.x < 0.0) ? radii.x : radii.y)
                          : ((p.x < 0.0) ? radii.w : radii.z);
  float2 q = abs(p) - half + rad;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - rad;
}

fragment float4 rect_fragment(RectVarying in [[stage_in]],
                              constant RectInstance* rects [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]]) {
  RectInstance r = rects[in.iid];
  float2 half = r.size * 0.5;
  float d = sd_rounded_box(in.local - half, half, r.radii);
  float px = 1.0 / u.scale;

  float4 fill = r.color0;
  if (r.gradientAxis > 0.5) {
    float t = r.gradientAxis < 1.5 ? in.local.x / r.size.x : in.local.y / r.size.y;
    fill = mix(r.color0, r.color1, saturate(t));
  }
  if (kOpaque) {
    return float4(fill.rgb, 1.0);                 // без AA и без blending, см. ponytail в Renderer
  }

  float alpha;
  if (r.blur > 0.0) {
    alpha = 1.0 - smoothstep(-r.blur, r.blur, d);
  } else {
    alpha = saturate(0.5 - d / px);               // 1px AA
    if (r.borderWidth > 0.0) {
      float inner = saturate(0.5 - (d + r.borderWidth) / px);
      fill = mix(r.borderColor, fill, inner);
    }
  }
  float a = fill.a * alpha;
  return float4(fill.rgb * a, a);                 // premultiplied
}

struct QuadVarying { float4 position [[position]]; float2 uv; uint iid [[flat]]; };

vertex QuadVarying quad_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant QuadInstance* quads [[buffer(0)]],
                               constant Uniforms& u [[buffer(1)]]) {
  QuadInstance q = quads[iid];
  float2 c = unit_corner(vid);
  QuadVarying o;
  o.position = to_clip(q.origin + c * q.size, u, q.depth);
  o.uv = mix(q.uv0, q.uv1, c);
  o.iid = iid;
  return o;
}

constexpr sampler quad_sampler(filter::linear, address::clamp_to_edge);

fragment float4 quad_fragment(QuadVarying in [[stage_in]],
                              constant QuadInstance* quads [[buffer(0)]],
                              constant TextureTable& table [[buffer(2)]]) {
  QuadInstance q = quads[in.iid];
  float4 t = table.tex[q.slot].sample(quad_sampler, in.uv);   // premultiplied
  return float4(t.rgb * q.tint.rgb * q.tint.a, t.a * q.tint.a);
}
```

Обнови `MetalContextTests`: `#expect(ctx.library.functionNames.contains("rect_vertex"))`.

- [ ] **Step 2: PixelHarness**

```swift
import Metal
@testable import Blink

struct Pixels {
  let width: Int, height: Int, bytes: [UInt8]   // BGRA
  subscript(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    let i = (y * width + x) * 4
    return (bytes[i + 2], bytes[i + 1], bytes[i], bytes[i + 3])
  }
}

enum PixelHarness {
  static func render(size: (Int, Int), scale: Float = 1, clear: RGBA = .black,
                     renderer: Renderer? = nil,
                     _ build: (inout DisplayList) -> Void) throws -> Pixels {
    let ctx = try renderer?.context ?? MetalContext.make()
    let renderer = try renderer ?? Renderer(context: ctx)
    var list = DisplayList()
    build(&list)
    var frame = FrameBatches()
    BatchBuilder.build(list, into: &frame)

    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: size.0, height: size.1, mipmapped: false)
    desc.usage = [.renderTarget, .shaderRead]
    desc.storageMode = .shared
    let target = ctx.device.makeTexture(descriptor: desc)!
    let cb = ctx.queue.makeCommandBuffer()!
    renderer.encode(frame, uniforms: Uniforms(viewport: SIMD2(Float(size.0) / scale, Float(size.1) / scale), scale: scale),
                    into: cb, target: target, clear: clear)
    cb.commit()
    cb.waitUntilCompleted()

    var bytes = [UInt8](repeating: 0, count: size.0 * size.1 * 4)
    bytes.withUnsafeMutableBytes {
      target.getBytes($0.baseAddress!, bytesPerRow: size.0 * 4, from: MTLRegionMake2D(0, 0, size.0, size.1), mipmapLevel: 0)
    }
    return Pixels(width: size.0, height: size.1, bytes: bytes)
  }
}

func near(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8), _ r: Int, _ g: Int, _ b: Int, tol: Int = 2) -> Bool {
  abs(Int(p.r) - r) <= tol && abs(Int(p.g) - g) <= tol && abs(Int(p.b) - b) <= tol
}
```

- [ ] **Step 3: Failing pixel tests**

```swift
import Testing
@testable import Blink

private let red = SIMD4<Float>(1, 0, 0, 1)
private let blue = SIMD4<Float>(0, 0, 1, 1)

@Test func opaqueRectCoversExactPixels() throws {
  let px = try PixelHarness.render(size: (64, 64)) { l in
    l.addRect(RectInstance(origin: SIMD2(10, 10), size: SIMD2(20, 20), color0: red))
  }
  #expect(near(px[15, 15], 255, 0, 0))
  #expect(near(px[29, 29], 255, 0, 0))
  #expect(near(px[30, 15], 0, 0, 0))
  #expect(near(px[5, 5], 0, 0, 0))
}

@Test func roundedCornerIsCutAndEdgeMidpointIsFilled() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), radii: SIMD4(repeating: 8), color0: red))
  }
  #expect(near(px[0, 0], 0, 0, 0))
  #expect(near(px[16, 16], 255, 0, 0))
  #expect(near(px[16, 0], 255, 0, 0))
  #expect(near(px[31, 31], 0, 0, 0))
}

@Test func laterOpaqueRectWinsOverEarlierDespiteSorting() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), color0: red))
    l.addRect(RectInstance(origin: SIMD2(8, 8), size: SIMD2(16, 16), color0: blue))
  }
  #expect(near(px[16, 16], 0, 0, 255))
  #expect(near(px[2, 2], 255, 0, 0))
}

@Test func transparentBlendsOverOpaqueUnderneath() throws {
  let px = try PixelHarness.render(size: (16, 16)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: red))
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: SIMD4(1, 1, 1, 0.5)))
  }
  #expect(near(px[8, 8], 255, 128, 128, tol: 3))
}

@Test func transparentDrawnBeforeOpaqueIsHidden() throws {
  let px = try PixelHarness.render(size: (16, 16)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: SIMD4(1, 1, 1, 0.5)))
    l.addRect(RectInstance(origin: .zero, size: SIMD2(16, 16), color0: red))
  }
  #expect(near(px[8, 8], 255, 0, 0))
}

@Test func scissorClipsRect() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.pushClip(ClipRect(x: 0, y: 0, width: 16, height: 16))
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), color0: red))
    l.popClip()
  }
  #expect(near(px[8, 8], 255, 0, 0))
  #expect(near(px[20, 20], 0, 0, 0))
}

@Test func scaleMapsPointsToPixels() throws {
  let px = try PixelHarness.render(size: (64, 64), scale: 2) { l in
    l.addRect(RectInstance(origin: SIMD2(10, 10), size: SIMD2(10, 10), color0: red))
  }
  #expect(near(px[21, 21], 255, 0, 0))
  #expect(near(px[39, 39], 255, 0, 0))
  #expect(near(px[19, 19], 0, 0, 0))
  #expect(near(px[40, 40], 0, 0, 0))
}

@Test func borderAndGradientRender() throws {
  let px = try PixelHarness.render(size: (32, 32)) { l in
    l.addRect(RectInstance(origin: .zero, size: SIMD2(32, 32), color0: red, color1: blue,
                           borderColor: SIMD4(0, 1, 0, 1), borderWidth: 4, gradientAxis: 1))
  }
  #expect(near(px[1, 16], 0, 255, 0))          // border
  #expect(near(px[6, 16], 255, 0, 0, tol: 60)) // left: near red
  #expect(near(px[25, 16], 0, 0, 255, tol: 60))// right: near blue
}
```

- [ ] **Step 4: Run, expect compile failure "cannot find 'Renderer'"**

- [ ] **Step 5: Renderer.swift**

```swift
import Metal
import simd

/// Только render thread. Держит pipelines, depth state, ring-буферы.
public final class Renderer: @unchecked Sendable {
  public static let colorFormat: MTLPixelFormat = .bgra8Unorm
  static let depthFormat: MTLPixelFormat = .depth32Float

  public let context: MetalContext
  private let rectOpaque: MTLRenderPipelineState
  private let rectBlend: MTLRenderPipelineState
  private let quadBlend: MTLRenderPipelineState
  private let depthWrite: MTLDepthStencilState
  private let depthTestOnly: MTLDepthStencilState
  private let rects: RingBuffer
  private let quads: RingBuffer
  private let uniforms: RingBuffer
  private var depthTexture: MTLTexture?

  public init(context: MetalContext) throws {
    self.context = context
    let d = context.device, lib = context.library

    func pipeline(_ label: String, vertex: String, fragment: String, opaque: Bool) throws -> MTLRenderPipelineState {
      let consts = MTLFunctionConstantValues()
      var flag = opaque
      consts.setConstantValue(&flag, type: .bool, index: 0)
      guard let v = lib.makeFunction(name: vertex) else { throw MetalError.noFunction(vertex) }
      let f = try lib.makeFunction(name: fragment, constantValues: consts)
      let desc = MTLRenderPipelineDescriptor()
      desc.label = label
      desc.vertexFunction = v
      desc.fragmentFunction = f
      desc.depthAttachmentPixelFormat = Renderer.depthFormat
      let ca = desc.colorAttachments[0]!
      ca.pixelFormat = Renderer.colorFormat
      ca.isBlendingEnabled = !opaque
      ca.sourceRGBBlendFactor = .one            // premultiplied
      ca.sourceAlphaBlendFactor = .one
      ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
      ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      return try d.makeRenderPipelineState(descriptor: desc)
    }
    // ponytail: opaque pass без AA и blending, чтобы TBDR отбрасывал скрытые фрагменты.
    // Края непиксельных rect жёсткие. AA для opaque вернём, если это станет заметно.
    rectOpaque = try pipeline("rect.opaque", vertex: "rect_vertex", fragment: "rect_fragment", opaque: true)
    rectBlend = try pipeline("rect.blend", vertex: "rect_vertex", fragment: "rect_fragment", opaque: false)
    quadBlend = try pipeline("quad.blend", vertex: "quad_vertex", fragment: "quad_fragment", opaque: false)

    let dw = MTLDepthStencilDescriptor()
    dw.depthCompareFunction = .less; dw.isDepthWriteEnabled = true
    depthWrite = d.makeDepthStencilState(descriptor: dw)!
    let dt = MTLDepthStencilDescriptor()
    dt.depthCompareFunction = .less; dt.isDepthWriteEnabled = false
    depthTestOnly = d.makeDepthStencilState(descriptor: dt)!

    rects = RingBuffer(device: d, label: "rects", initialLength: 4096 * MemoryLayout<RectInstance>.stride)
    quads = RingBuffer(device: d, label: "quads", initialLength: 4096 * MemoryLayout<QuadInstance>.stride)
    uniforms = RingBuffer(device: d, label: "uniforms", initialLength: 256)
  }

  private func depthTexture(for target: MTLTexture) -> MTLTexture {
    if let t = depthTexture, t.width == target.width, t.height == target.height { return t }
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.depthFormat, width: target.width, height: target.height, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = context.device.supportsFamily(.apple1) ? .memoryless : .private
    let t = context.device.makeTexture(descriptor: desc)!
    depthTexture = t
    return t
  }

  public func encode(_ frame: FrameBatches, uniforms u: Uniforms, into commandBuffer: MTLCommandBuffer,
                     target: MTLTexture, clear: RGBA) {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(clear.r), green: Double(clear.g), blue: Double(clear.b), alpha: Double(clear.a))
    pass.depthAttachment.texture = depthTexture(for: target)
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1

    guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
    enc.label = "blink.frame"
    let rectBuf = rects.write(frame.rects)
    let quadBuf = quads.write(frame.quads)
    let uniBuf = uniforms.write(u)
    enc.setVertexBuffer(uniBuf, offset: 0, index: 1)
    enc.setFragmentBuffer(uniBuf, offset: 0, index: 1)
    bindTextures(enc)

    let scale = u.scale
    var lastClip: Int32 = -1
    func setClip(_ clip: Int32) {
      if clip == lastClip { return }
      lastClip = clip
      let c = frame.clips[Int(clip)]
      let x = max(0, Int(c.x * scale)), y = max(0, Int(c.y * scale))
      let w = min(target.width - x, Int((c.maxX * scale).rounded(.up)) - x)
      let h = min(target.height - y, Int((c.maxY * scale).rounded(.up)) - y)
      enc.setScissorRect(MTLScissorRect(x: x, y: y, width: max(0, w), height: max(0, h)))
    }

    enc.setDepthStencilState(depthWrite)
    enc.setRenderPipelineState(rectOpaque)
    enc.setVertexBuffer(rectBuf, offset: 0, index: 0)
    enc.setFragmentBuffer(rectBuf, offset: 0, index: 0)
    for b in frame.opaque {
      setClip(b.clip)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(b.count), baseInstance: Int(b.start))
    }

    enc.setDepthStencilState(depthTestOnly)
    var current: DisplayList.Kind? = nil
    for b in frame.transparent {
      if b.kind != current {
        current = b.kind
        switch b.kind {
        case .rect:
          enc.setRenderPipelineState(rectBlend)
          enc.setVertexBuffer(rectBuf, offset: 0, index: 0); enc.setFragmentBuffer(rectBuf, offset: 0, index: 0)
        case .quad:
          enc.setRenderPipelineState(quadBlend)
          enc.setVertexBuffer(quadBuf, offset: 0, index: 0); enc.setFragmentBuffer(quadBuf, offset: 0, index: 0)
        }
      }
      setClip(b.clip)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(b.count), baseInstance: Int(b.start))
    }
    enc.endEncoding()
  }

  /// Task 7 заменит на TextureTable. Пока quad-батчи рисуются без текстур и тестов на них нет.
  func bindTextures(_ enc: MTLRenderCommandEncoder) {}
}
```

- [ ] **Step 6: Run, expect PASS для всех 8 тестов**

Если `roundedCornerIsCutAndEdgeMidpointIsFilled` падает на `px[16, 0]`: проверь, что `unit_corner` даёт (0,0),(1,0),(0,1),(1,1) и что AA `saturate(0.5 - d/px)` даёт ≥ 0.5 на границе. Если `laterOpaqueRectWinsOverEarlierDespiteSorting` падает: depth у k1 должен быть меньше, чем у k0, и depthCompare `.less`.

- [ ] **Step 7: Commit** `feat: Metal renderer with SDF rect pipeline and offscreen pixel tests`

---

### Task 7: TextureTable и textured quads

**Files:**
- Create: `Sources/Blink/Render/TextureTable.swift`
- Modify: `Sources/Blink/Render/Renderer.swift` (поле `textures`, `bindTextures`)
- Modify: `Tests/BlinkTests/PixelHarness.swift` (helper `makeTexture`)
- Create: `Tests/BlinkTests/QuadPixelTests.swift`

**Interfaces:**
- Consumes: `Renderer`, `QuadInstance`, `quad_fragment` с `TextureTable` на `buffer(2)`.
- Produces: `TextureTable(device:)`, `func register(_ texture: MTLTexture) -> UInt32` (слот 0…63, `fatalError` при переполнении с сообщением о ceiling), `func unregister(_ slot: UInt32)`, `Renderer.textures: TextureTable`. Текстуры должны быть premultiplied BGRA (`.bgra8Unorm`); подпроект «Текст» грузит атлас через этот же `register`.

- [ ] **Step 1: Helper и failing tests**

Добавь в `PixelHarness`:
```swift
  /// bgra: premultiplied, width*height*4 байт.
  static func makeTexture(_ device: MTLDevice, width: Int, height: Int, bgra: [UInt8]) -> MTLTexture {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    desc.usage = .shaderRead
    let t = device.makeTexture(descriptor: desc)!
    bgra.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
    return t
  }
```

`Tests/BlinkTests/QuadPixelTests.swift`:
```swift
import Testing
import Metal
@testable import Blink

// 2x2: TL red, TR green, BL blue, BR white (BGRA premultiplied)
private let checker: [UInt8] = [0, 0, 255, 255,  0, 255, 0, 255,
                                255, 0, 0, 255,  255, 255, 255, 255]

@Test func quadSamplesRegisteredTexture() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let tex = PixelHarness.makeTexture(ctx.device, width: 2, height: 2, bgra: checker)
  let slot = renderer.textures.register(tex)
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    l.addQuad(QuadInstance(origin: .zero, size: SIMD2(16, 16), slot: slot))
  }
  #expect(near(px[2, 2], 255, 0, 0))
  #expect(near(px[13, 2], 0, 255, 0))
  #expect(near(px[2, 13], 0, 0, 255))
  #expect(near(px[13, 13], 255, 255, 255))
}

@Test func quadTintAlphaBlendsOverBackground() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  let tex = PixelHarness.makeTexture(ctx.device, width: 2, height: 2, bgra: checker)
  let slot = renderer.textures.register(tex)
  let px = try PixelHarness.render(size: (16, 16), renderer: renderer) { l in
    l.addQuad(QuadInstance(origin: .zero, size: SIMD2(16, 16), tint: SIMD4(1, 1, 1, 0.5), slot: slot))
  }
  #expect(near(px[2, 2], 128, 0, 0, tol: 3))
}

@Test func textureTableReusesFreedSlots() throws {
  let ctx = try MetalContext.make()
  let table = TextureTable(device: ctx.device)
  let t = PixelHarness.makeTexture(ctx.device, width: 1, height: 1, bgra: [0, 0, 0, 255])
  let a = table.register(t), b = table.register(t)
  #expect(a == 0 && b == 1)
  table.unregister(a)
  #expect(table.register(t) == 0)
}
```

- [ ] **Step 2: Run, expect compile failure**

- [ ] **Step 3: TextureTable.swift**

```swift
import Metal

/// Argument buffer с массивом текстур (Metal 3, `MTLResourceID`). Только render thread.
public final class TextureTable: @unchecked Sendable {
  public static let capacity = 64   // ponytail: 64 слота; поднять или сделать страницы, когда упрёмся
  private var textures: [MTLTexture?] = Array(repeating: nil, count: TextureTable.capacity)
  private var free: [UInt32] = (0..<UInt32(TextureTable.capacity)).reversed()
  let buffer: MTLBuffer

  init(device: MTLDevice) {
    buffer = device.makeBuffer(length: TextureTable.capacity * MemoryLayout<MTLResourceID>.stride, options: .storageModeShared)!
    buffer.label = "textureTable"
  }

  public func register(_ texture: MTLTexture) -> UInt32 {
    guard let slot = free.popLast() else { fatalError("TextureTable: превышен лимит \(TextureTable.capacity) текстур") }
    textures[Int(slot)] = texture
    buffer.contents().assumingMemoryBound(to: MTLResourceID.self)[Int(slot)] = texture.gpuResourceID
    return slot
  }

  public func unregister(_ slot: UInt32) {
    textures[Int(slot)] = nil
    free.append(slot)
  }

  func bind(_ enc: MTLRenderCommandEncoder) {
    enc.setFragmentBuffer(buffer, offset: 0, index: 2)
    for case let t? in textures { enc.useResource(t, usage: .read, stages: .fragment) }
  }
}
```

В `Renderer`: добавь `public let textures: TextureTable`, в `init` после буферов `textures = TextureTable(device: d)`, замени тело `bindTextures` на `textures.bind(enc)`.

- [ ] **Step 4: Run, expect PASS (все тесты, включая Task 6)**

Если `quadSamplesRegisteredTexture` даёт чёрное: проверь, что `useResource` вызван до draw и что `gpuResourceID` записан в тот же слот, который передаётся в `QuadInstance.slot`.

- [ ] **Step 5: Commit** `feat: TextureTable argument buffer and textured quads`

---

### Task 8: FrameStats, signposts и бенчмарк 20k rect

**Files:**
- Create: `Sources/Blink/Diagnostics/FrameStats.swift`
- Create: `Sources/Blink/Diagnostics/Signposts.swift`
- Create: `Tests/BlinkTests/FrameStatsTests.swift`
- Create: `Tests/BlinkBenchmarks/EncodeBenchmark.swift` (заменяет `Placeholder.swift`)

**Interfaces:**
- Produces: `FrameStats` (value-тип): `enum Stage: Int, CaseIterable { case build, layout, snapshot, encode, present }`, `mutating func record(_ stage: Stage, seconds: Double)`, `mutating func frameCompleted(at time: Double)`, `func average(_ stage: Stage) -> Double`, `func p99(_ stage: Stage) -> Double`, `var fps: Double`. `Signposts.interval(_ stage: FrameStats.Stage, _ body: () -> T) -> T`. FrameLoop (Task 9) пишет `.encode` и вызывает `frameCompleted`; подпроекты 2 и 3 добавят остальные стадии.

- [ ] **Step 1: Failing tests**

```swift
import Testing
@testable import Blink

@Test func frameStatsAverageP99AndFps() {
  var s = FrameStats()
  for i in 0..<100 { s.record(.encode, seconds: Double(i + 1) / 1000) }   // 1…100 ms
  #expect(abs(s.average(.encode) - 0.0505) < 1e-9)
  #expect(s.p99(.encode) == 0.099)   // nearest-rank: ceil(100 * 0.99) = 99-й элемент
  for i in 0..<10 { s.frameCompleted(at: Double(i) / 120) }
  #expect(abs(s.fps - 120) < 0.01)
}

@Test func frameStatsRingDropsOldSamples() {
  var s = FrameStats()
  for _ in 0..<FrameStats.window { s.record(.build, seconds: 1) }
  s.record(.build, seconds: 0)
  #expect(s.average(.build) < 1)
  #expect(s.p99(.build) == 1)
}
```

- [ ] **Step 2: Run, expect compile failure**

- [ ] **Step 3: FrameStats.swift и Signposts.swift**

```swift
/// Кольцо последних `window` замеров на стадию. Чистый value-тип.
public struct FrameStats: Sendable {
  public static let window = 120
  public enum Stage: Int, CaseIterable, Sendable { case build, layout, snapshot, encode, present }

  private var samples: [[Double]] = Array(repeating: Array(repeating: 0, count: FrameStats.window), count: Stage.allCases.count)
  private var counts: [Int] = Array(repeating: 0, count: Stage.allCases.count)
  private var frameTimes: [Double] = Array(repeating: 0, count: FrameStats.window)
  private var frameCount = 0

  public init() {}

  public mutating func record(_ stage: Stage, seconds: Double) {
    let s = stage.rawValue
    samples[s][counts[s] % FrameStats.window] = seconds
    counts[s] += 1
  }

  public mutating func frameCompleted(at time: Double) {
    frameTimes[frameCount % FrameStats.window] = time
    frameCount += 1
  }

  public func average(_ stage: Stage) -> Double {
    let n = min(counts[stage.rawValue], FrameStats.window)
    guard n > 0 else { return 0 }
    return samples[stage.rawValue][0..<n].reduce(0, +) / Double(n)
  }

  public func p99(_ stage: Stage) -> Double {
    let n = min(counts[stage.rawValue], FrameStats.window)
    guard n > 0 else { return 0 }
    let sorted = samples[stage.rawValue][0..<n].sorted()   // 120 элементов, не горячий путь: вызывается для оверлея 4 раза в секунду
    return sorted[min(n - 1, Int((Double(n) * 0.99).rounded(.up)) - 1)]
  }

  public var fps: Double {
    let n = min(frameCount, FrameStats.window)
    guard n >= 2 else { return 0 }
    let newest = frameTimes[(frameCount - 1) % FrameStats.window]
    let oldest = frameTimes[(frameCount - n) % FrameStats.window]
    return Double(n - 1) / (newest - oldest)
  }
}
```

```swift
import os

public enum Signposts {
  public static let log = OSLog(subsystem: "dev.blink", category: .pointsOfInterest)

  @inline(__always)
  public static func interval<T>(_ stage: FrameStats.Stage, _ body: () -> T) -> T {
    let id = OSSignpostID(log: log)
    os_signpost(.begin, log: log, name: "stage", signpostID: id, "%d", stage.rawValue)
    defer { os_signpost(.end, log: log, name: "stage", signpostID: id) }
    return body()
  }
}
```

- [ ] **Step 4: Run, expect PASS**

- [ ] **Step 5: Бенчмарк**

`Tests/BlinkBenchmarks/EncodeBenchmark.swift` (удали `Placeholder.swift`):
```swift
import XCTest
import Metal
@testable import Blink

final class EncodeBenchmark: XCTestCase {
  static func stressList(count: Int) -> DisplayList {
    var list = DisplayList()
    var rng = SystemRandomNumberGenerator()
    for i in 0..<count {
      let x = Float.random(in: 0..<1000, using: &rng), y = Float.random(in: 0..<2000, using: &rng)
      let rounded = i % 4 == 0
      list.addRect(RectInstance(origin: SIMD2(x, y), size: SIMD2(40, 40),
                                radii: rounded ? SIMD4(repeating: 6) : .zero,
                                color0: SIMD4(Float(i % 7) / 7, 0.5, 0.2, rounded ? 0.8 : 1)))
    }
    return list
  }

  func testBatchBuild20k() {
    let list = Self.stressList(count: 20_000)
    var out = FrameBatches()
    BatchBuilder.build(list, into: &out)   // прогрев, выделяет capacity
    measure { BatchBuilder.build(list, into: &out) }
  }

  func testEncode20k() throws {
    let ctx = try MetalContext.make()
    let renderer = try Renderer(context: ctx)
    let list = Self.stressList(count: 20_000)
    var frame = FrameBatches()
    BatchBuilder.build(list, into: &frame)
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.colorFormat, width: 1179, height: 2556, mipmapped: false)
    desc.usage = .renderTarget; desc.storageMode = .private
    let target = ctx.device.makeTexture(descriptor: desc)!
    let uniforms = Uniforms(viewport: SIMD2(393, 852), scale: 3)

    var cpu: [Double] = [], gpu: [Double] = []
    for _ in 0..<30 {
      let cb = ctx.queue.makeCommandBuffer()!
      let t0 = ContinuousClock.now
      renderer.encode(frame, uniforms: uniforms, into: cb, target: target, clear: .black)
      cb.commit()
      let d = (ContinuousClock.now - t0).components
      cpu.append(Double(d.seconds) + Double(d.attoseconds) / 1e18)
      cb.waitUntilCompleted()
      gpu.append(cb.gpuEndTime - cb.gpuStartTime)
    }
    let cpuMed = cpu.sorted()[15], gpuMed = gpu.sorted()[15]
    print("encode 20k: cpu \(cpuMed * 1000) ms, gpu \(gpuMed * 1000) ms")
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(cpuMed, 0.003, "encode CPU > 3 ms")
    XCTAssertLessThan(gpuMed, 0.006, "GPU > 6 ms")
    #endif
  }
}
```

- [ ] **Step 6: Run бенчмарк на Mac и запиши числа в коммит-сообщение**

Run: `xcodebuild test -scheme Blink-Package -destination 'platform=macOS' -derivedDataPath .build/dd -only-testing:BlinkBenchmarks 2>&1 | grep -E "encode 20k|measured|passed|failed"`

- [ ] **Step 7: Commit** `feat: FrameStats, signposts and 20k rect encode benchmark`

---

### Task 9: FrameLoop (CAMetalDisplayLink) и HostView [iOS]

**Files:**
- Create: `Sources/Blink/Render/FrameLoop.swift`
- Create: `Sources/Blink/Render/HostView.swift`
- Create: `Tests/BlinkTests/HostViewTests.swift`

**Interfaces:**
- Consumes: `Renderer`, `FrameBatches`, `Uniforms`, `FrameStats`, `Signposts`.
- Produces:
  ```swift
  public protocol FrameSource: AnyObject, Sendable {
    /// Render thread. Заполнить `frame` и вернуть true, либо вернуть false, чтобы пропустить кадр (на экране остаётся предыдущий).
    func nextFrame(into frame: inout FrameBatches, targetTime: Double) -> Bool
    var clearColor: RGBA { get }
  }
  public final class FrameLoop { init(layer: CAMetalLayer, renderer: Renderer, source: FrameSource); func start(); func stop(); var stats: FrameStats /* snapshot под Mutex */ }
  open class BlinkHostView: UIView { var metalLayer: CAMetalLayer; func attach(_ source: FrameSource) throws -> FrameLoop }
  ```
  Подпроект 3 реализует `FrameSource` поверх UIActor-снапшота; подпроект 5 добавит чтение scroll offset внутри `nextFrame`.

- [ ] **Step 1: Failing test (компилируется только под iOS)**

```swift
#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@MainActor
@Test func hostViewConfiguresMetalLayer() throws {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
  #expect(view.metalLayer.pixelFormat == Renderer.colorFormat)
  #expect(view.metalLayer.maximumDrawableCount == 3)
  #expect(view.metalLayer.presentsWithTransaction == false)
  view.metalLayer.contentsScale = 3
  view.layoutSubviews()
  #expect(view.metalLayer.drawableSize == CGSize(width: 300, height: 150))
}

final class StaticSource: FrameSource {
  var clearColor: RGBA { .black }
  func nextFrame(into frame: inout FrameBatches, targetTime: Double) -> Bool {
    var list = DisplayList()
    list.addRect(RectInstance(origin: .zero, size: SIMD2(10, 10), color0: SIMD4(1, 0, 0, 1)))
    BatchBuilder.build(list, into: &frame)
    return true
  }
}

@MainActor
@Test func frameLoopStartsAndStops() throws {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
  let loop = try view.attach(StaticSource())
  loop.stop()
  #expect(loop.stats.fps >= 0)
}
#endif
```

- [ ] **Step 2: Run на симуляторе, expect compile failure**

Run: `xcodebuild test -scheme Blink-Package -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath .build/dd-ios -quiet`. Далее: `TEST-IOS`.

- [ ] **Step 3: FrameLoop.swift**

```swift
#if canImport(UIKit)
import QuartzCore
import Metal
import Synchronization

public protocol FrameSource: AnyObject, Sendable {
  func nextFrame(into frame: inout FrameBatches, targetTime: Double) -> Bool
  var clearColor: RGBA { get }
}

/// Владеет render thread. Delegate CAMetalDisplayLink вызывается на этом треде.
public final class FrameLoop: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
  private let layer: CAMetalLayer
  private let renderer: Renderer
  private let source: FrameSource
  private let inflight = DispatchSemaphore(value: 3)
  private var frame = FrameBatches()                  // только render thread
  private let statsLock = Mutex(FrameStats())
  private var link: CAMetalDisplayLink?
  private let thread: RenderThread

  public var stats: FrameStats { statsLock.withLock { $0 } }

  public init(layer: CAMetalLayer, renderer: Renderer, source: FrameSource) {
    self.layer = layer; self.renderer = renderer; self.source = source
    thread = RenderThread()
    super.init()
  }

  public func start() {
    thread.start()
    let runLoop = thread.waitForRunLoop()
    let link = CAMetalDisplayLink(metalLayer: layer)
    link.delegate = self
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    link.add(to: runLoop, forMode: .default)
    self.link = link
  }

  public func stop() {
    link?.remove(from: thread.waitForRunLoop(), forMode: .default)
    link = nil
    thread.cancelAndStop()
  }

  public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    guard source.nextFrame(into: &frame, targetTime: update.targetTimestamp) else { return }
    inflight.wait()
    let t0 = CACurrentMediaTime()
    guard let cb = renderer.context.queue.makeCommandBuffer() else { inflight.signal(); return }
    cb.addCompletedHandler { [inflight] _ in inflight.signal() }
    let scale = Float(layer.contentsScale)
    let size = layer.drawableSize
    let uniforms = Uniforms(viewport: SIMD2(Float(size.width) / scale, Float(size.height) / scale), scale: scale)
    Signposts.interval(.encode) {
      renderer.encode(frame, uniforms: uniforms, into: cb, target: update.drawable.texture, clear: source.clearColor)
    }
    cb.present(update.drawable)
    cb.commit()
    let t1 = CACurrentMediaTime()
    statsLock.withLock { $0.record(.encode, seconds: t1 - t0); $0.frameCompleted(at: t1) }
  }
}

/// Тред с runloop для CAMetalDisplayLink. ponytail: без THREAD_TIME_CONSTRAINT_POLICY,
/// добавить через thread_policy_set, если QoS userInteractive окажется недостаточно.
final class RenderThread: Thread, @unchecked Sendable {
  private var runLoop: RunLoop?
  private let ready = DispatchSemaphore(value: 0)
  private var cfLoop: CFRunLoop?

  override init() {
    super.init()
    name = "blink.render"
    qualityOfService = .userInteractive
  }

  override func main() {
    runLoop = RunLoop.current
    cfLoop = CFRunLoopGetCurrent()
    runLoop!.add(NSMachPort(), forMode: .default)   // иначе CFRunLoopRun сразу выходит
    ready.signal()
    CFRunLoopRun()
  }

  func waitForRunLoop() -> RunLoop {
    if let runLoop { return runLoop }
    ready.wait(); ready.signal()
    return runLoop!
  }

  func cancelAndStop() {
    cancel()
    if let cfLoop { CFRunLoopStop(cfLoop) }
  }
}
#endif
```

- [ ] **Step 4: HostView.swift**

```swift
#if canImport(UIKit)
import UIKit
import QuartzCore

open class BlinkHostView: UIView {
  open override class var layerClass: AnyClass { CAMetalLayer.self }
  public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

  public override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = true
    metalLayer.device = MTLCreateSystemDefaultDevice()
    metalLayer.pixelFormat = Renderer.colorFormat
    metalLayer.framebufferOnly = true
    metalLayer.maximumDrawableCount = 3
    metalLayer.presentsWithTransaction = false
  }

  public required init?(coder: NSCoder) { fatalError("BlinkHostView: только программно") }

  open override func didMoveToWindow() {
    super.didMoveToWindow()
    if let scale = window?.screen.nativeScale { metalLayer.contentsScale = scale }
    setNeedsLayout()
  }

  open override func layoutSubviews() {
    super.layoutSubviews()
    let s = metalLayer.contentsScale
    metalLayer.drawableSize = CGSize(width: bounds.width * s, height: bounds.height * s)
  }

  /// Создаёт Renderer и FrameLoop, запускает цикл. Вызывающий держит FrameLoop.
  public func attach(_ source: FrameSource) throws -> FrameLoop {
    guard let device = metalLayer.device else { throw MetalError.noDevice }
    let renderer = try Renderer(context: MetalContext(device: device))
    let loop = FrameLoop(layer: metalLayer, renderer: renderer, source: source)
    loop.start()
    return loop
  }
}
#endif
```

- [ ] **Step 5: Run на симуляторе и на Mac, expect PASS (все тесты)**

Run: `TEST-IOS`, затем `TEST`.

- [ ] **Step 6: Commit** `feat: CAMetalDisplayLink frame loop on dedicated thread and BlinkHostView`

---

### Task 10: Демо-приложение со стресс-сценой (xcodegen)

**Files:**
- Create: `Demo/project.yml`
- Create: `Demo/Sources/AppDelegate.swift`
- Create: `Demo/Sources/StressScene.swift`

**Interfaces:**
- Consumes: `BlinkHostView`, `FrameSource`, `FrameLoop.stats`, `DisplayList`, `BatchBuilder`.

- [ ] **Step 1: Установить xcodegen**

Run: `brew install xcodegen`

- [ ] **Step 2: project.yml**

```yaml
name: BlinkDemo
options:
  bundleIdPrefix: dev.blink
  deploymentTarget:
    iOS: "18.0"
packages:
  Blink:
    path: ..
targets:
  BlinkDemo:
    type: application
    platform: iOS
    sources: [Sources]
    dependencies:
      - package: Blink
    settings:
      base:
        SWIFT_VERSION: "6.0"
        GENERATE_INFOPLIST_FILE: true
        INFOPLIST_KEY_UILaunchScreen_Generation: true
        INFOPLIST_KEY_CADisableMinimumFrameDurationOnPhone: true
        INFOPLIST_KEY_UIApplicationSceneManifest_Generation: true
```

Если `INFOPLIST_KEY_CADisableMinimumFrameDurationOnPhone` не попадает в Info.plist (проверь `plutil -p` собранного `Info.plist`), добавь в target `info: { path: Info.plist, properties: { CADisableMinimumFrameDurationOnPhone: true, UILaunchScreen: {} } }` и убери `GENERATE_INFOPLIST_FILE`. Без этого ключа iPhone ограничивает приложение 60 Hz.

- [ ] **Step 3: AppDelegate.swift**

```swift
import UIKit
import Blink

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  var window: UIWindow?
  func application(_ app: UIApplication, didFinishLaunchingWithOptions opts: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    let w = UIWindow(frame: UIScreen.main.bounds)
    w.rootViewController = DemoViewController()
    w.makeKeyAndVisible()
    window = w
    return true
  }
}

final class DemoViewController: UIViewController {
  private var loop: FrameLoop?
  private let scene = StressScene(count: 20_000)
  private let label = UILabel()

  override func loadView() { view = BlinkHostView(frame: .zero) }

  override func viewDidLoad() {
    super.viewDidLoad()
    label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    label.textColor = .white; label.numberOfLines = 0
    label.backgroundColor = UIColor.black.withAlphaComponent(0.6)
    view.addSubview(label)
    Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.refreshOverlay() }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if loop == nil { loop = try! (view as! BlinkHostView).attach(scene) }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    label.frame = CGRect(x: 8, y: view.safeAreaInsets.top + 8, width: 220, height: 60)
    scene.viewport = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
  }

  private func refreshOverlay() {
    guard let s = loop?.stats else { return }
    label.text = String(format: " fps %.0f\n encode avg %.2f ms  p99 %.2f ms", s.fps, s.average(.encode) * 1000, s.p99(.encode) * 1000)
  }
}
```

- [ ] **Step 4: StressScene.swift**

```swift
import Blink
import Synchronization

/// 20k прямоугольников, каждый кадр смещаются по синусу. Собирается на render thread.
final class StressScene: FrameSource {
  private let count: Int
  private let viewportLock = Mutex(SIMD2<Float>(393, 852))
  private var list = DisplayList()   // только render thread
  var clearColor: RGBA { RGBA(r: 0.08, g: 0.08, b: 0.1) }

  var viewport: SIMD2<Float> {
    get { viewportLock.withLock { $0 } }
    set { viewportLock.withLock { $0 = newValue } }
  }

  init(count: Int) { self.count = count }

  func nextFrame(into frame: inout FrameBatches, targetTime: Double) -> Bool {
    let vp = viewport
    let t = Float(targetTime)
    list.reset()
    let cols = 100
    for i in 0..<count {
      let col = Float(i % cols), row = Float(i / cols)
      let x = col * (vp.x / Float(cols)) + sin(t * 2 + row * 0.1) * 6
      let y = row * 5 + cos(t * 1.5 + col * 0.1) * 6 - 100
      let rounded = i % 4 == 0
      list.addRect(RectInstance(origin: SIMD2(x, y), size: SIMD2(6, 4),
                                radii: rounded ? SIMD4(repeating: 2) : .zero,
                                color0: SIMD4(0.3 + col / 200, 0.5, 0.2 + row / 400, rounded ? 0.7 : 1)))
    }
    BatchBuilder.build(list, into: &frame)
    return true
  }
}
```

- [ ] **Step 5: Сгенерировать, собрать, запустить на симуляторе**

```bash
cd Demo && xcodegen generate && cd ..
xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath Demo/DerivedData build -quiet
xcrun simctl boot "iPhone 17 Pro" 2>/dev/null; xcrun simctl install booted Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app
xcrun simctl launch booted dev.blink.BlinkDemo
sleep 3; xcrun simctl io booted screenshot /tmp/blink-demo.png
```
Открой скриншот (Read) и проверь: поле цветных прямоугольников и оверлей с fps. На симуляторе fps показывает 60 и encode заметно медленнее, это ожидаемо.

- [ ] **Step 6: Запуск на устройстве (делает пользователь)**

Открыть `Demo/BlinkDemo.xcodeproj` в Xcode, выбрать iPhone, Release-конфигурация, запустить. Ожидание: оверлей показывает fps 120 и encode avg ≤ 3 мс. Записать числа в PR/коммит.

- [ ] **Step 7: Commit** `feat: BlinkDemo stress scene app via xcodegen`

---

## Проверка плана по спеку

- Раздел 3 (потоки, тройная буферизация, `CAMetalDisplayLink`, пропуск кадра без изменений): Task 9 (`inflight`, `preferredFrameRateRange`, `nextFrame -> false`).
- Раздел 6 (три типа инстансов, SDF rect, opaque-first с depth, батчи по clip, argument buffer с текстурами, ring из 3 буферов, 1…5 draw call'ов): Tasks 2, 4, 6, 7, 5.
- Раздел 2 (чистота): `DisplayList`, `BatchBuilder`, `FrameStats` без побочных эффектов; Metal только в `Renderer`, `FrameLoop`, `HostView`.
- Раздел 12 (signposts, оверлей, бенч 20k rect): Tasks 8, 10.
- Не покрыто в этом плане и намеренно: assert «0 malloc за кадр» и scroll offset на render thread (см. «Отложено»).
