# Input Polish Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 10 — полировка ввода и системных настроек: окружение корня из UIKit, RTL (зеркальная раскладка и текст справа), Dynamic Type (текстовые стили по HIG), Reduce Motion (переходы растворяются, соседи не съезжают), клавиатура (корень поднимается над ней, поле в скролле выезжает из-под неё), predictedTouches для перетаскивания. Демо: форма с полем внизу, Maestro-флоу клавиатуры, RTL и крупного текста. Проверки VoiceOver — в самом конце всей реализации, не здесь.

**Architecture:** Host пишет в окружение корня сцены (слот 0 `ElementStore.environments`) направление раскладки, размер Dynamic Type и Reduce Motion; смена окружения корня пересобирает всё дерево без Equatable-пропусков. RTL — флаг ноды из окружения: layout ставит детей слева направо, как раньше, и отражает их по ширине ноды; текст получает базовое направление абзаца RTL и прижимается вправо. Dynamic Type — стиль у `Font`, размер разрешается при реконсиляции `Text` по таблице HIG. Reduce Motion меняет разрешение переходов (только opacity) и гасит FLIP. Клавиатура — нижняя вставка сцены: корень раскладывается в viewport без неё, вставка едет за длительность клавиатуры. predictedTouches — подкласс pan-распознавателя, прогноз уходит в `DragValue`.

**Tech Stack:** Swift 6 (strict concurrency), SIMD, CoreText, UIKit (traits, клавиатурные уведомления, `UIGestureRecognizerSubclass`), Swift Testing, XCTest-бенчмарки с `MallocCounter`, xcodegen, Maestro 2.6 (симулятор).

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (§7: «Touch sampling … плюс `predictedTouches` для latency»; §8: «Environment v1: font, foreground color, layout direction»; §11, §12). Подпроекты 1–9 в `main` (fee4b97): `EnvironmentValues`/`_EnvironmentModifier`/`@Environment` (layoutDirection только переносится), `Reconciler` (`match`, `place`, `freeNodes`, `envChanged`), `Layout`, `SnapshotBuilder` (`ScrollInfo`), `TextShaper`, `Font`/`FontTable`, `AnyTransition`/`_TransitionModifier`, FLIP (`recordLayoutAnimation`), `BlinkHostView` (зеркало скроллов, острова, жесты), `Scene.commit`, демо с восемью сценами, Maestro-флоу `form-a11y.yaml`.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency; новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `HitTester.hit`, layout, `tickAnimations`, `TextShaper.shape` остаются функциями входа.
- Аллокации: прежние asserts не меняются (тихий commit 0 malloc, `anim 2k paint`/`anim 2k transform`/`transitions 200` 0 allocs на кадр, кадр render-стороны «только offset» 0 malloc, `text 2k` warm 0, `list 100k a11y` тихий commit 0).
- Скорость: `declarative 2k` build (setContent) на Mac Release не хуже 0.12 мс (на main 0.094), `text 2k` build не хуже 0.09 мс (на main 0.069) — флаг направления в `match` и разрешение шрифта в `Text` не должны их заметно сдвинуть. Проверять перемером `BENCH` контроллером, не только «green».
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс; asserts времени — только `#if os(iOS) && !targetEnvironment(simulator)`.
- Размеры: `Node` остаётся 28 байт (`NodeFlags.rightToLeft` = бит 32 того же `UInt8`), `MemoryLayout<PaintProps>.stride` остаётся 112.
- Числа: `DynamicTypeSize` — 12 значений `xSmall … accessibility5` (rawValue 0…11, `.large` = 3); таблица размеров стилей — HIG iOS (решение 4); отступ поля над клавиатурой `revealMargin` = 16 pt; кривая вставки клавиатуры — Безье (0.38, 0.7, 0.125, 1) на длительности из уведомления.
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`; `MAESTRO <scene> <flow> [args…]` = `SIM=3F6FAC20-AB7F-4176-9E6A-711D6A01F826; xcrun simctl boot $SIM 2>/dev/null; xcrun simctl install $SIM Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app && xcrun simctl launch --terminate-running-process $SIM dev.blink.BlinkDemo -BlinkScene <scene> [args…] && maestro --device $SIM test Demo/Maestro/<flow>` (из scratch-каталога вне репозитория — скриншоты не коммитить). `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. `-quiet` прячет сводку: счёт тестов — из последнего `.xcresult` (`xcrun xcresulttool get test-results summary --path <.build/dd*/Logs/Test/…xcresult>`). `Host*Tests` идут только в `TEST-IOS`. `MallocCounter` — только из XCTest и никогда внутри autoclosure `XCTAssert…`.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях; из `Reconciler` не звать не-mutating методы `tree` на горячем пути (вызов `tree.live` отсюда утроил build — план 9); SourceKit-диагностика устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Окружение корня.** `EnvironmentValues` получает `dynamicTypeSize: DynamicTypeSize = .large` и `accessibilityReduceMotion = false` (`layoutDirection` уже есть). `Scene.environment` читает слот 0, `Scene.updateEnvironment { … }` меняет его: изменилось — корень реконсилируется заново последним значением `setContent` с `envChanged` (Equatable-пропуск запрещён во всём дереве: `@Environment` перепривязываются, листья переставляются), и планируется commit; не изменилось — ничего. Host: `syncEnvironment()` на `attach(scene:)`, на смену traits (`registerForTraitChanges` — `UITraitLayoutDirection`, `UITraitPreferredContentSizeCategory`) и на `UIAccessibility.reduceMotionStatusDidChangeNotification` — прыжком на UIActor.
2. **RTL-раскладка.** `NodeFlags.rightToLeft` ставит `Reconciler.match` каждой ноде из направления её окружения (корню — `updateEnvironment`). Layout расставляет детей как в LTR и, если флаг есть, отражает их по ширине ноды: `x' = w − x − width` (у скролла `w` — ширина контента, если он шире). Так зеркалятся порядок стека, выравнивания, leading/trailing отступов и верхний левый угол обёрток. `ScrollInfo.rightToLeft`: свежий горизонтальный UIScrollView зеркала в RTL встаёт в конец контента (первый ребёнок — у правого края). Переходы: края `.move(edge:)`/`.slide` смысловые — сдвиг в долях frame по x зеркалится; `.offset(x:)`, трансформы, якоря `UnitPoint`, координаты жестов остаются экранными (ponytail).
3. **RTL-текст.** `TextProps.rightToLeft`: строки прижаты к правому краю текста (сдвиг на `ширина текста − видимая ширина строки`: видимая часть строки у CoreText — [0, w]), а узел текста шире своих строк (flexGrow, `.frame`) рисует их у своего правого края (SnapshotBuilder). Направление абзаца — из самого текста, как natural у UIKit (финальное ревью: принудительное RTL превращало «Hello!» в «!Hello»). `Text` берёт флаг из окружения.
4. **Dynamic Type.** `Font.TextStyle` (largeTitle, title, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2) и таблица размеров HIG iOS по 12 значениям `DynamicTypeSize`. `Font.system(_ style:weight:)` и пресеты `.body`, `.headline` … масштабируются; `Font.system(size:)`/`Font(size:weight:)` — фиксированные (как у SwiftUI); `Font(size:weight:relativeTo:)` — свой размер, масштабируемый как стиль (`size × стиль(d) / стиль(.large)`). Шрифт окружения по умолчанию — `.body`. `Text` разрешает шрифт при реконсиляции (`resolved(for:)`) — в `TextProps` и кэши уходит фиксированный.
5. **Reduce Motion.** Переходы под `accessibilityReduceMotion` растворяются: состояние перехода оставляет только opacity, а переход без неё становится `.opacity` (HIG: движение → растворение). FLIP выключен (`place`/`freeNodes` не записывают родителей) — соседи встают на места сразу. Явные анимации свойств (`withAnimation`) не трогаются — как у SwiftUI; код приложения читает `@Environment(\.accessibilityReduceMotion)`.
6. **Клавиатура.** `Scene.setKeyboardInset(_:duration:)`: корень раскладывается в `viewport − (0, inset)` — прижатые к низу view поднимаются, ScrollView укорачиваются (как safe area клавиатуры у SwiftUI); вставка едет к новому значению за `duration` кривой клавиатуры (Безье (0.38, 0.7, 0.125, 1), ponytail), пока едет — сцена просит кадры. Host слушает `keyboardWillChangeFrame`/`keyboardWillHide`, считает перекрытие своих bounds и открывает поле: остров с фокусом ввода внутри UIScrollView зеркала выезжает `setContentOffset(animated:)` так, чтобы его низ с отступом 16 pt оказался над клавиатурой (и при смене поля, пока клавиатура открыта, — `textDidBeginEditing`).
7. **predictedTouches.** Pan host'а — `BlinkPanGestureRecognizer`: в `touchesMoved` берёт `event.predictedTouches(for:)?.last` — прогноз точки пальца к показу кадра. `GestureEvent.predicted` (без прогноза — location), `DragValue.predictedLocation`/`predictedTranslation`: перетаскиваемое, нарисованное по прогнозу, не отстаёт на кадр. «Touch sampling в последний момент» уже выполнено: `dispatch` коалесцирует `dragChanged` одной цели, до UIActor доходит последняя точка.
8. **Демо**: форма — заголовок стилем `.title` (растёт с Dynamic Type), поле «Комментарий» в самом низу (клавиатура его не закрывает); карточка сцены `anim` тянется по `predictedTranslation`. Maestro: `form-keyboard.yaml`, `form-rtl.yaml` (запуск с `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES`: переключатели слева от подписей), `form-dynamic-type.yaml` (перед запуском `simctl ui … content_size`).

## Отложено (не в этом плане)

VoiceOver-проверки (в самом конце всей реализации); высоты строк List, измеренные до смены Dynamic Type, остаются старыми до пересборки строки; UIKit-вьюхи островов не получают направление Blink (`semanticContentAttribute`); safe area (вырез, home indicator — корень занимает весь экран); RTL для `.offset`, `rotationEffect`/`scaleEffect` и якорей `UnitPoint`, координат жестов, `flipsForRightToLeftLayoutDirection`; горизонтальный скролл в RTL держит смещение от левого края, когда контент растёт; `.multilineTextAlignment` (center/trailing); `.dynamicTypeSize(...)`-ограничения и `@ScaledMetric`; Bold Text, Increase Contrast, Reduce Transparency; клавиатура: интерактивное закрытие не ведёт вставку за пальцем (вставка уезжает, когда клавиатура закрылась), `.ignoresSafeArea(.keyboard)`, плавающая/разделённая клавиатура iPad и сцена не на весь экран (перекрытие — в координатах окна), открытие поля — только для островов внутри скролла зеркала; predictedTouches — только у pan (прогноз первого касания, не центроида).

## File Structure

```
Sources/Blink/
  View/Environment.swift           (modify) DynamicTypeSize, EnvironmentValues.dynamicTypeSize/accessibilityReduceMotion
  Tree/Scene.swift                 (modify) environment, updateEnvironment, reroot; флаг корня; клавиатурная вставка
  View/Reconciler.swift            (modify) setRoot(environmentChanged:); match ставит направление; Reduce Motion гасит FLIP
  Render/HostView.swift            (modify) syncEnvironment, traits, Reduce Motion; RTL-старт скролла; клавиатура и
                                            открытие поля; BlinkPanGestureRecognizer
  Render/SnapshotSource.swift      (modify) isAnimating (для тестов)
  Tree/RenderTree.swift            (modify) NodeFlags.rightToLeft, setRightToLeft
  Tree/Layout.swift                (modify) mirrorChildren
  Tree/FrameSnapshot.swift         (modify) ScrollInfo.rightToLeft
  View/Transition.swift            (modify) AnyTransition.resolved(in:)
  Text/Shaper.swift                (modify) TextProps.rightToLeft, абзац RTL, строки вправо
  Text/FontTable.swift             (modify) Font.TextStyle, таблица HIG, resolved(for:), пресеты
  View/Primitives.swift            (modify) Text: направление и разрешённый шрифт
  View/Gestures.swift              (modify) GestureEvent.predicted, DragValue.predictedLocation/predictedTranslation
Tests/BlinkTests/
  RootEnvironmentTests.swift, RightToLeftTests.swift, DynamicTypeTests.swift, ReduceMotionTests.swift,
  KeyboardInsetTests.swift, HostEnvironmentTests.swift, HostKeyboardTests.swift;
  ShaperTests.swift, EnvironmentTests.swift, GestureTests.swift (modify)
Demo/Sources/
  FormDemo.swift, AnimDemo.swift   (modify)
Demo/Maestro/
  form-keyboard.yaml, form-rtl.yaml, form-dynamic-type.yaml
```

---

### Task 1: Окружение корня от host'а

**Files:**
- Modify: `Sources/Blink/View/Environment.swift`, `Sources/Blink/Tree/Scene.swift`, `Sources/Blink/View/Reconciler.swift` (`setRoot`), `Sources/Blink/Render/HostView.swift`
- Test: `Tests/BlinkTests/RootEnvironmentTests.swift`, `Tests/BlinkTests/HostEnvironmentTests.swift`

**Interfaces:**
- Consumes: `ElementStore.environments` (слот 0 — корень), `Reconciler.envChanged`, `Scene.withReconciler`, `Scene.measure`, `BlinkHostView.attach(scene:)`.
- Produces: `public enum DynamicTypeSize: UInt8 { xSmall … accessibility5 }` (`Comparable`, `isAccessibilitySize`); `EnvironmentValues.dynamicTypeSize`, `.accessibilityReduceMotion`; `Scene.environment: EnvironmentValues` (get), `Scene.updateEnvironment(_ body: (inout EnvironmentValues) -> Void)`; `Reconciler.setRoot(_:under:environmentChanged: Bool = false)`; `BlinkHostView.syncEnvironment()` (internal); `DynamicTypeSize.init(_ c: UIContentSizeCategory)` (iOS).

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/RootEnvironmentTests.swift`:

```swift
import Testing
@testable import Blink

/// Лист, чьи цвет и размер — из окружения корня. Equatable без входов: без смены окружения его body не зовётся.
private struct Swatch: View, Equatable {
  @Environment(\.layoutDirection) private var direction
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View {
    Rectangle(fill: direction == .rightToLeft ? .white : .black)
      .frame(width: Float(size.rawValue) + 1, height: reduceMotion ? 20 : 10)
  }
}

/// root → VStack → frame → rect.
@UIActor private func swatchRect(_ s: Scene) -> Int { Int(s.tree.children(of: s.tree.children(of: s.tree.children(of: s.root)[0])[0])[0]) }

@Test @UIActor func rootEnvironmentChangeRebuildsEquatableSubtree() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { Swatch() })
  s.commit()
  #expect(s.tree.paint[swatchRect(s)].fill == .black && s.tree.frames[swatchRect(s)].size == SIMD2(4, 10))
  s.updateEnvironment { e in
    e.layoutDirection = .rightToLeft; e.dynamicTypeSize = .accessibility5; e.accessibilityReduceMotion = true
  }
  s.commit()
  #expect(s.environment.layoutDirection == .rightToLeft && s.environment.dynamicTypeSize == .accessibility5)
  #expect(s.tree.paint[swatchRect(s)].fill == .white && s.tree.frames[swatchRect(s)].size == SIMD2(12, 20))
}

@UIActor private final class BodyLog { var calls = 0 }

/// Equatable-лист, считающий вызовы body (явный return — без result builder'а).
private struct Counted: View, Equatable {
  let log: BodyLog
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View { log.calls += 1; return Rectangle(fill: .white) }
}

@Test @UIActor func unchangedEnvironmentIsQuiet() {
  let log = BodyLog()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { Counted(log: log) })
  s.commit()
  s.updateEnvironment { $0.layoutDirection = .leftToRight }            // то же значение — ничего
  #expect(log.calls == 1 && s.commit() == false)
  s.updateEnvironment { $0.dynamicTypeSize = .xLarge }                 // другое — пересборка без Equatable-пропуска
  #expect(log.calls == 2)
}

@Test @UIActor func environmentBeforeContentAppliesToFirstBuild() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(VStack { Swatch() })
  s.commit()
  #expect(s.tree.paint[swatchRect(s)].fill == .white)
}

@Test @UIActor func modifierSlotsFollowRootChange() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { Swatch() }.environment(\.foregroundColor, .white))    // слот модификатора — копия корня
  s.commit()
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.commit()
  #expect(s.tree.paint[swatchRect(s)].fill == .white)
}
```

`Tests/BlinkTests/HostEnvironmentTests.swift`:

```swift
#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@Test func contentSizeCategoriesMapToDynamicTypeSizes() {
  #expect(DynamicTypeSize(.extraSmall) == .xSmall && DynamicTypeSize(.large) == .large && DynamicTypeSize(.unspecified) == .large)
  #expect(DynamicTypeSize(.extraExtraExtraLarge) == .xxxLarge && DynamicTypeSize(.accessibilityMedium) == .accessibility1)
  #expect(DynamicTypeSize(.accessibilityExtraExtraExtraLarge) == .accessibility5)
}

@MainActor
@Test func hostPushesTraitsIntoSceneEnvironment() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Rectangle(fill: .white)) }
  defer { loop.stop() }
  let reduce = UIAccessibility.isReduceMotionEnabled
  #expect(await eventually { scene.environment.accessibilityReduceMotion == reduce })
  view.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
  view.traitOverrides.layoutDirection = .rightToLeft
  view.updateTraitsIfNeeded()
  #expect(await eventually { scene.environment.dynamicTypeSize == .accessibility5 && scene.environment.layoutDirection == .rightToLeft })
}
#endif
```

Если регистрация traits у view без окна не срабатывает на `updateTraitsIfNeeded()`, положить view в окно в самом тесте (`let w = UIWindow(frame: view.frame); w.addSubview(view)`) — не звать `syncEnvironment()` вручную: тест проверяет именно регистрацию.

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `DynamicTypeSize`, `Scene.environment`, `updateEnvironment`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/Environment.swift` — заменить начало файла до `EnvironmentBox`:

```swift
public enum LayoutDirection: UInt8, Sendable { case leftToRight, rightToLeft }

/// Размер текста по настройке системы (Dynamic Type, решение 4 плана 10) — шкала UIContentSizeCategory.
public enum DynamicTypeSize: UInt8, CaseIterable, Comparable, Sendable {
  case xSmall, small, medium, large, xLarge, xxLarge, xxxLarge
  case accessibility1, accessibility2, accessibility3, accessibility4, accessibility5
  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
  public var isAccessibilitySize: Bool { self >= .accessibility1 }
}

/// Окружение (спек §8). Слот 0 в ElementStore.environments — окружение корня: значения по умолчанию, поверх которых
/// host пишет направление, Dynamic Type и Reduce Motion (Scene.updateEnvironment, решение 1 плана 10).
public struct EnvironmentValues: Equatable, Sendable {
  public var font = Font()
  public var foregroundColor = RGBA.white
  /// Направление раскладки (решение 2 плана 10): в .rightToLeft стеки, выравнивания и отступы зеркальны, текст — справа.
  public var layoutDirection = LayoutDirection.leftToRight
  /// Dynamic Type (решение 4 плана 10): шрифты с текстовым стилем масштабируются по нему.
  public var dynamicTypeSize = DynamicTypeSize.large
  /// Reduce Motion (решение 5 плана 10): переходы растворяются вместо движения, соседи не съезжают (FLIP выключен).
  public var accessibilityReduceMotion = false
  public nonisolated init() {}
}
```

`Sources/Blink/View/Reconciler.swift` — `setRoot`:

```swift
  /// Ставит/обновляет корневую view под render-нодой node. Тот же тип → обновление значения; другой → замена.
  /// environmentChanged — окружение корня сменилось (Scene.updateEnvironment): Equatable-пропуск запрещён во всём дереве.
  public mutating func setRoot<V: View>(_ v: V, under node: Int32, environmentChanged: Bool = false) {
    rootNode = node
    parentElement = ElementStore.none; prevElement = ElementStore.none; cursor = rootElement
    parentNode = node; prevNode = RenderTree.none; env = 0
    envChanged = environmentChanged ? 1 : 0
    child(v)
    envChanged = 0
    rootElement = prevElement
    removeLeftovers()
  }
```

`Sources/Blink/Tree/Scene.swift` — поле рядом с `pendingStreak`:

```swift
  /// Корневая реконсиляция последним значением setContent со сменившимся окружением (решение 1 плана 10).
  private var reroot: ((inout Reconciler) -> Void)?
```

`setContent` — запомнить перезапуск (первой строкой тела после `pendingStreak = 0`):

```swift
    let root = root
    reroot = { $0.setRoot(v, under: root, environmentChanged: true) }
```

и после `setContent` добавить:

```swift
  /// Окружение корня (решение 1 плана 10): значения по умолчанию для всего дерева.
  public var environment: EnvironmentValues {
    precondition(!committing, "окружение читают во время реконсиляции: store выменян в Reconciler")
    return elements.environments[0]
  }

  /// Меняет окружение корня (host: направление, Dynamic Type, Reduce Motion). Изменилось — дерево пересобирается целиком
  /// без Equatable-пропусков (@Environment перепривязываются, листья переставляются с новыми props) и планируется commit;
  /// не изменилось — ничего. До setContent — просто запоминается: первая сборка возьмёт его.
  public func updateEnvironment(_ body: (inout EnvironmentValues) -> Void) {
    precondition(!committing, "окружение меняют во время реконсиляции: store выменян в Reconciler")
    var e = elements.environments[0]
    body(&e)
    guard e != elements.environments[0] else { return }
    elements.environments[0] = e
    pendingStreak = 0
    if let reroot { measure(.build) { withReconciler(time: animationStartTime(), animation: nil, reroot) } }
    schedule()
  }
```

`Sources/Blink/Render/HostView.swift` — в `init(frame:)` после настройки `metalLayer`:

```swift
    // Окружение корня (решение 1 плана 10): направление и Dynamic Type — traits, Reduce Motion — уведомление.
    _ = registerForTraitChanges([UITraitLayoutDirection.self, UITraitPreferredContentSizeCategory.self],
                                action: #selector(environmentChanged))
    NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged),
                                           name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
```

в `attach(scene:)` после `syncMirror()`:

```swift
    syncEnvironment()
```

новый раздел после «Зеркало»:

```swift
  // MARK: - Окружение (решение 1 плана 10)

  @objc private func environmentChanged() { syncEnvironment() }

  /// Main: направление, Dynamic Type и Reduce Motion из UIKit → окружение корня сцены (прыжком на UIActor; не
  /// изменилось — сцена ничего не делает). internal: тесты зовут напрямую.
  func syncEnvironment() {
    guard let scene else { return }
    let direction: LayoutDirection = traitCollection.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    let size = DynamicTypeSize(traitCollection.preferredContentSizeCategory)
    let reduceMotion = UIAccessibility.isReduceMotionEnabled
    Task { @UIActor in
      scene.updateEnvironment { e in
        e.layoutDirection = direction
        e.dynamicTypeSize = size
        e.accessibilityReduceMotion = reduceMotion
      }
    }
  }
```

в конец файла (внутри `#if canImport(UIKit)`, перед `MirrorFlag`):

```swift
extension DynamicTypeSize {
  /// Настройка UIKit → шкала Blink; .unspecified (view без окна) — .large, как у системы по умолчанию.
  init(_ c: UIContentSizeCategory) {
    switch c {
    case .extraSmall: self = .xSmall
    case .small: self = .small
    case .medium: self = .medium
    case .extraLarge: self = .xLarge
    case .extraExtraLarge: self = .xxLarge
    case .extraExtraExtraLarge: self = .xxxLarge
    case .accessibilityMedium: self = .accessibility1
    case .accessibilityLarge: self = .accessibility2
    case .accessibilityExtraLarge: self = .accessibility3
    case .accessibilityExtraExtraLarge: self = .accessibility4
    case .accessibilityExtraExtraExtraLarge: self = .accessibility5
    default: self = .large
    }
  }
}
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`. Expected: PASS (счёт — из xcresult).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Environment.swift Sources/Blink/Tree/Scene.swift Sources/Blink/View/Reconciler.swift Sources/Blink/Render/HostView.swift Tests/BlinkTests/RootEnvironmentTests.swift Tests/BlinkTests/HostEnvironmentTests.swift
git commit -m "feat: окружение корня от host'а — направление, Dynamic Type, Reduce Motion; смена пересобирает дерево" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 2: RTL-раскладка

**Files:**
- Modify: `Sources/Blink/Tree/RenderTree.swift` (`NodeFlags`, `setRightToLeft`), `Sources/Blink/Tree/Layout.swift`, `Sources/Blink/View/Reconciler.swift` (`match`), `Sources/Blink/Tree/Scene.swift` (`updateEnvironment`), `Sources/Blink/Tree/FrameSnapshot.swift` (`ScrollInfo`), `Sources/Blink/Render/HostView.swift` (`syncScrollViews`), `Sources/Blink/View/Transition.swift`
- Test: `Tests/BlinkTests/RightToLeftTests.swift`, `Tests/BlinkTests/HostEnvironmentTests.swift`

**Interfaces:**
- Consumes: Task 1 — `EnvironmentValues.layoutDirection` в слоте 0, `Scene.updateEnvironment`.
- Produces: `NodeFlags.rightToLeft` (32); `RenderTree.setRightToLeft(_ i: Int32, _ on: Bool)`; `FrameSnapshot.ScrollInfo.rightToLeft: Bool` (по умолчанию false); `AnyTransition.resolved(in env: EnvironmentValues) -> AnyTransition` (internal; Task 5 дописывает Reduce Motion в её тело).

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/RightToLeftTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Clock { var now = 0.0 }

/// Три полосы 10, 20, 30 подряд в строке шириной 100.
private struct Row: View {
  var body: some View {
    HStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 10)
      Rectangle(fill: .white).frame(width: 20)
      Rectangle(fill: .white).frame(width: 30)
    }
    .frame(width: 100, height: 10)
  }
}

/// Столбец 100 × 20 с выравниванием leading: полоса 30 и такая же с отступом leading 12.
private struct Column: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Rectangle(fill: .white).frame(width: 30, height: 10)
      Rectangle(fill: .white).frame(width: 30, height: 10).padding(Insets(leading: 12))
    }
    .frame(width: 100, height: 20)
  }
}

/// Горизонтальный скролл 100 × 40 с контентом 300.
private struct Strip: View {
  var body: some View {
    ScrollView(.horizontal) {
      Rectangle(fill: .white).frame(width: 150)
      Rectangle(fill: .white).frame(width: 150)
    }
    .frame(width: 100, height: 40)
  }
}

private struct Mover: View {
  var shown: Bool
  var body: some View {
    ZStack { if shown { Rectangle(fill: .white).frame(width: 20, height: 20).transition(.move(edge: .leading)) } }
      .frame(width: 100, height: 100)
  }
}

@UIActor private func xs(_ s: Scene, _ n: Int32) -> [Float] { s.tree.children(of: n).map { s.tree.frames[Int($0)].origin.x } }

@Test @UIActor func hstackMirrorsInRightToLeft() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Row())
  s.commit()
  let stack = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  #expect(xs(s, stack) == [90, 70, 40])
  s.updateEnvironment { $0.layoutDirection = .leftToRight }
  s.commit()
  #expect(xs(s, stack) == [0, 10, 30])
}

@Test @UIActor func alignmentAndPaddingMirror() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Column())
  s.commit()
  let stack = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  #expect(xs(s, stack) == [70, 58])                         // leading — справа; padding 42 шириной
  #expect(xs(s, s.tree.children(of: stack)[1]) == [0])      // отступ leading 12 — справа от полосы
}

@Test @UIActor func directionIsScopedByEnvironmentModifier() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack(spacing: 0) { Row(); Row().environment(\.layoutDirection, .rightToLeft) })
  s.commit()
  let rows = s.tree.children(of: s.tree.children(of: s.root)[0])
  #expect(xs(s, s.tree.children(of: rows[0])[0]) == [0, 10, 30])
  #expect(xs(s, s.tree.children(of: rows[1])[0]) == [90, 70, 40])
}

@Test @UIActor func horizontalScrollContentStartsAtTheRightInRightToLeft() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Strip())
  s.commit()
  let scroll = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  #expect(xs(s, scroll) == [150, 0])                        // отражено по ширине контента 300
  #expect(s.source.snapshot.scrolls.first?.rightToLeft == true)
}

@Test @UIActor func moveEdgeLeadingComesFromTheRightInRightToLeft() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Mover(shown: false)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Mover(shown: true)) }
  s.commit()
  let zstack = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  #expect(s.tree.transforms[Int(s.tree.children(of: zstack)[0])].translation == SIMD2(1, 0))
}
```

`Tests/BlinkTests/HostEnvironmentTests.swift` — добавить перед `#endif`:

```swift
private struct RightToLeftStrip: View {
  var body: some View {
    ScrollView(.horizontal) { Rectangle(fill: .white).frame(width: 300) }
      .environment(\.layoutDirection, .rightToLeft)
  }
}

@MainActor
@Test func freshRightToLeftHorizontalScrollStartsAtItsEnd() async throws {
  let (view, _, loop) = try await host { $0.setContent(RightToLeftStrip()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(sv.contentSize.width == 300 && sv.contentOffset.x == 200)
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL — нет `ScrollInfo.rightToLeft`; после заглушки — позиции LTR.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/RenderTree.swift` — в `NodeFlags` после `ghost`:

```swift
  /// Зеркальная раскладка детей (решение 2 плана 10): layout ставит их слева направо и отражает по ширине ноды.
  public static let rightToLeft        = NodeFlags(rawValue: 32)
```

после `setIsland`:

```swift
  /// Направление раскладки детей ноды (решение 2 плана 10). Сменилось — перераскладка.
  public mutating func setRightToLeft(_ i: Int32, _ on: Bool) {
    guard nodes[Int(i)].flags.contains(.rightToLeft) != on else { return }
    if on { nodes[Int(i)].flags.insert(.rightToLeft) } else { nodes[Int(i)].flags.remove(.rightToLeft) }
    markNeedsLayout(i)
  }
```

`Sources/Blink/Tree/Layout.swift` — в `layoutNode` после `frames[n].size = size`:

```swift
    if nodes[n].flags.contains(.rightToLeft) { mirrorChildren(n, size) }
```

и после `live(_:)`:

```swift
  /// RTL (решение 2 плана 10): дети уже расставлены слева направо — отразить их по ширине ноды (у скролла — по ширине
  /// контента, если он шире: первый ребёнок горизонтального — у правого края контента). Порядок стека, выравнивания,
  /// leading/trailing отступов и верхний левый угол обёрток зеркалятся этим одним шагом.
  private mutating func mirrorChildren(_ n: Int, _ size: SIMD2<Float>) {
    var w = size.x
    if nodes[n].kind == .scroll { w = max(w, scrolls[Int(nodes[n].payload)].contentSize.x) }
    var c = live(nodes[n].firstChild)
    while c != RenderTree.none {
      let k = Int(c)
      frames[k].origin.x = w - frames[k].origin.x - frames[k].size.x
      c = live(nodes[k].nextSibling)
    }
  }
```

`Sources/Blink/View/Reconciler.swift` — в `match` у переиспользованного элемента после `store.elements[Int(e)].env = env`:

```swift
        syncDirection(store.elements[Int(e)].node)
```

у нового — после `let n = kind.map { tree.makeNode($0) } ?? RenderTree.none`:

```swift
    syncDirection(n)
```

и метод после `match`:

```swift
  /// Направление окружения → флаг ноды (решение 2 плана 10); совпадает — ноду не трогаем. Флаг есть у всех нод, и у
  /// обёрток: их верхний левый угол в RTL — верхний правый.
  @inline(__always) mutating func syncDirection(_ n: Int32) {
    guard n != RenderTree.none else { return }
    let rtl = store.environments[Int(env)].layoutDirection == .rightToLeft
    if tree.nodes[Int(n)].flags.contains(.rightToLeft) != rtl { tree.setRightToLeft(n, rtl) }
  }
```

`Sources/Blink/Tree/Scene.swift` — в `updateEnvironment` после `elements.environments[0] = e`:

```swift
    tree.setRightToLeft(root, e.layoutDirection == .rightToLeft)   // корень создан не match'ем
```

`Sources/Blink/Tree/FrameSnapshot.swift` — в `ScrollInfo` после `offset`:

```swift
    /// Скролл в RTL (решение 2 плана 10): свежий горизонтальный UIScrollView встаёт в конец контента.
    public var rightToLeft = false
```

в `sameGeometry(_ o:)` дописать `&& rightToLeft == o.rightToLeft`; в `SnapshotBuilder` при добавлении скролла передать последним аргументом `rightToLeft: tree.nodes[Int(i)].flags.contains(.rightToLeft)`.

`Sources/Blink/Render/HostView.swift` — в `syncScrollViews` заменить строку `if fresh, let o = …` на:

```swift
      if fresh {
        if let o = scene.scrollOffsets.offset(info.id) {
          v.contentOffset = CGPoint(x: o.x, y: o.y)
        } else if info.rightToLeft && info.axis == .horizontal {
          // RTL (решение 2 плана 10): контент отражён — начало у правого края, туда и встаёт свежий скролл.
          v.contentOffset = CGPoint(x: max(0, cs.width - f.width), y: 0)
        }
      }
```

`Sources/Blink/View/Transition.swift` — после `AnyTransition`:

```swift
extension AnyTransition {
  /// Переход под окружение элемента (решения 2, 5 плана 10). RTL: края leading/trailing смысловые — сдвиг в долях
  /// frame по x зеркалится (`.move(edge:)`, `.slide`); смещение в точках (`.offset`) остаётся экранным, как `.offset`
  /// у view.
  func resolved(in env: EnvironmentValues) -> AnyTransition {
    guard env.layoutDirection == .rightToLeft else { return self }
    var t = self
    t.insertion.shift.x = -t.insertion.shift.x
    t.removal.shift.x = -t.removal.shift.x
    return t
  }
}
```

в `_TransitionModifier._reconcile`:

```swift
    box.transition = view.transition.resolved(in: r.store.environments[Int(r.env)])
    let n = r.store.elements[Int(e)].node
    let insertion = box.transition.insertion
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`, `BENCH` (`declarative 2k` build — в пределах Global Constraints). Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/RenderTree.swift Sources/Blink/Tree/Layout.swift Sources/Blink/View/Reconciler.swift Sources/Blink/Tree/Scene.swift Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/Render/HostView.swift Sources/Blink/View/Transition.swift Tests/BlinkTests/RightToLeftTests.swift Tests/BlinkTests/HostEnvironmentTests.swift
git commit -m "feat: RTL-раскладка — дети отражаются по ширине ноды, горизонтальный скролл с правого края, края переходов" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 3: RTL-текст

**Files:**
- Modify: `Sources/Blink/Text/Shaper.swift`, `Sources/Blink/View/Primitives.swift` (`Text`)
- Test: `Tests/BlinkTests/ShaperTests.swift`, `Tests/BlinkTests/RightToLeftTests.swift`

**Interfaces:**
- Consumes: Task 1 — `EnvironmentValues.layoutDirection`.
- Produces: `TextProps.rightToLeft: Bool` (init-параметр `rightToLeft: Bool = false` последним).

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ShaperTests.swift` — добавить:

```swift
@Test func rightToLeftParagraphAlignsLinesRight() {
  let text = "one two three four five six"
  let free = TextShaper.shape(TextProps(text, font: Font(size: 17)), maxWidth: .infinity)
  let rtl = TextShaper.shape(TextProps(text, font: Font(size: 17), rightToLeft: true), maxWidth: free.size.x / 2)
  let ltr = TextShaper.shape(TextProps(text, font: Font(size: 17)), maxWidth: free.size.x / 2)
  #expect(rtl.lineCount >= 2 && rtl.glyphs.count == ltr.glyphs.count)
  // Правый край каждой строки — у правого края текста: самый правый глиф строки начинается в пределах em от края.
  for b in Set(rtl.glyphs.map(\.position.y)) {
    let right = rtl.glyphs.filter { $0.position.y == b }.map(\.position.x).max()!
    #expect(right > rtl.size.x - 17 && right <= rtl.size.x)
  }
  // В LTR у короткой последней строки запас справа есть — тест различает направления.
  let lastLTR = ltr.glyphs.filter { $0.position.y == ltr.glyphs.last!.position.y }.map(\.position.x).max()!
  #expect(lastLTR < ltr.size.x - 17)
}

@Test func hebrewShapesInsideItsBox() {
  let s = TextShaper.shape(TextProps("שלום עולם", font: Font(size: 17), rightToLeft: true), maxWidth: .infinity)
  #expect(s.glyphs.count > 5 && s.size.x > 30)
  #expect(s.glyphs.allSatisfy { $0.position.x >= -0.5 && $0.position.x <= s.size.x })
}
```

Проверить исходные данные теста: если при `free.size.x / 2` последняя LTR-строка случайно окажется почти полной и `lastLTR < ltr.size.x − 17` не выполнится, заменить текст на `"one two three four five six seven"` — не ослаблять проверку.

`Tests/BlinkTests/RightToLeftTests.swift` — добавить:

```swift
@Test @UIActor func textTakesDirectionFromEnvironment() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(VStack { Text("a"); Text("שלום").environment(\.layoutDirection, .rightToLeft) }, under: root)
  let texts = r.tree.children(of: r.tree.children(of: root)[0])
  #expect(!r.tree.texts[Int(r.tree.nodes[Int(texts[0])].payload)].props.rightToLeft)
  #expect(r.tree.texts[Int(r.tree.nodes[Int(texts[1])].payload)].props.rightToLeft)
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `rightToLeft` у `TextProps`.

- [ ] **Step 3: Implement**

`Sources/Blink/Text/Shaper.swift` — `TextProps`:

```swift
/// Текст ноды: строка, шрифт, лимит строк (0 — без лимита), направление абзаца. Цвет — paint.fill ноды (решение 6).
public struct TextProps: Hashable, Sendable {
  public var string: String
  public var font: Font
  public var maxLines: Int32
  /// Абзац справа налево (решение 3 плана 10): базовое направление RTL, строки прижаты к правому краю текста.
  public var rightToLeft: Bool
  public init(_ string: String, font: Font = Font(), maxLines: Int32 = 0, rightToLeft: Bool = false) {
    self.string = string; self.font = font; self.maxLines = maxLines; self.rightToLeft = rightToLeft
  }
}
```

в `shape`: строку «Выравнивание только leading (отложено).» doc-комментария заменить на «RTL (решение 3 плана 10): базовое направление абзаца RTL, строки прижаты вправо; center/trailing — отложено.»; начало тела:

```swift
    let font = FontTable.shared.ctFont(for: p.font)
    var attrs: [NSAttributedString.Key: Any] = [kCTFontAttributeName as NSAttributedString.Key: font]
    if p.rightToLeft { attrs[kCTParagraphStyleAttributeName as NSAttributedString.Key] = rightToLeftParagraph() }
```

перед `repeat`:

```swift
    var lines: [(glyph: Int, width: Float)] = []   // RTL: первый глиф строки и её ширина с пробелами конца
```

в цикле строку ширины заменить на:

```swift
      let w = CTLineGetTypographicBounds(line, &asc, &desc, &lead) - CTLineGetTrailingWhitespaceWidth(line)
      y += Float(asc)
      if p.rightToLeft { lines.append((glyphs.count, Float(w))) }
```

(прежние `let w = …` и `y += Float(asc)` удаляются; переменная счётчика строк `lines: Int32` переименовывается в `lineCount` во всём `shape`), и конец:

```swift
    let size = SIMD2(width.rounded(.up), y.rounded(.up))
    if p.rightToLeft { alignRight(&glyphs, lines: lines, width: size.x) }
    return ShapedText(size: size, wrapWidth: maxWidth, lineCount: lineCount, glyphs: glyphs)
  }

  /// RTL (решение 3 плана 10): строка сдвигается так, чтобы правый край её видимой части встал на правый край текста.
  /// Видимая часть строки у CoreText — [0, w]; пробелы конца строки в RTL-абзаце — левее нуля (у них нет чернил).
  private static func alignRight(_ glyphs: inout ContiguousArray<Glyph>, lines: [(glyph: Int, width: Float)], width: Float) {
    var k = 0
    while k < lines.count {
      let end = k + 1 < lines.count ? lines[k + 1].glyph : glyphs.count
      let dx = width - lines[k].width
      var i = lines[k].glyph
      while i < end { glyphs[i].position.x += dx; i += 1 }
      k += 1
    }
  }

  /// Абзац с базовым направлением справа налево. Создаётся на каждый шейпинг RTL-текста: это промах кэша, редкий путь,
  /// а статический CTParagraphStyle не Sendable.
  private static func rightToLeftParagraph() -> CTParagraphStyle {
    var dir = CTWritingDirection.rightToLeft
    return withUnsafeBytes(of: &dir) { raw in
      var setting = CTParagraphStyleSetting(spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size,
                                            value: raw.baseAddress!)
      return CTParagraphStyleCreate(&setting, 1)
    }
  }
```

`Sources/Blink/View/Primitives.swift` — `Text._reconcile`:

```swift
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let env = r.store.environments[Int(r.env)]
    r.text(Self.self, TextProps(view.string, font: env.font, maxLines: view.maxLines,
                                rightToLeft: env.layoutDirection == .rightToLeft), color: env.foregroundColor)
  }
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`, `BENCH` (`text 2k` — в пределах Global Constraints). Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Text/Shaper.swift Sources/Blink/View/Primitives.swift Tests/BlinkTests/ShaperTests.swift Tests/BlinkTests/RightToLeftTests.swift
git commit -m "feat: RTL-текст — абзац справа налево, строки прижаты вправо" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 4: Dynamic Type

**Files:**
- Modify: `Sources/Blink/Text/FontTable.swift` (`Font`), `Sources/Blink/View/Environment.swift` (шрифт по умолчанию), `Sources/Blink/View/Primitives.swift` (`Text`)
- Test: `Tests/BlinkTests/DynamicTypeTests.swift`, `Tests/BlinkTests/EnvironmentTests.swift`

**Interfaces:**
- Consumes: Task 1 — `DynamicTypeSize`, `EnvironmentValues.dynamicTypeSize`, `Scene.updateEnvironment`; Task 3 — `Text._reconcile` с `rightToLeft`.
- Produces: `Font.TextStyle`; `Font.textStyle: TextStyle?`; `Font(size:weight:relativeTo:)`; `Font.system(_ style:weight:)`; пресеты `.largeTitle … .caption2`; `Font.resolved(for: DynamicTypeSize) -> Font`; `EnvironmentValues.font` по умолчанию `.body`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/DynamicTypeTests.swift`:

```swift
import Testing
@testable import Blink

@Test func textStylesScaleWithDynamicType() {
  #expect(Font.body.resolved(for: .large) == Font(size: 17, weight: 400))
  #expect(Font.body.resolved(for: .accessibility5).size == 53 && Font.body.resolved(for: .xSmall).size == 14)
  #expect(Font.headline.weight == 600 && Font.headline.resolved(for: .xxxLarge) == Font(size: 23, weight: 600))
  #expect(Font.caption2.resolved(for: .accessibility5).size == 40 && Font.largeTitle.resolved(for: .large).size == 34)
}

@Test func fixedSizeIgnoresDynamicTypeAndCustomScalesLikeItsStyle() {
  #expect(Font(size: 20).resolved(for: .accessibility5) == Font(size: 20))
  #expect(Font.system(size: 20).textStyle == nil)
  #expect(Font(size: 34, weight: 700, relativeTo: .body).resolved(for: .accessibility5) == Font(size: 106, weight: 700))
}

@Test @UIActor func textReshapesWhenDynamicTypeChanges() {
  let s = Scene(viewport: SIMD2(400, 400))
  s.setContent(VStack { Text("Blink") })
  s.commit()
  let text = { s.tree.children(of: s.tree.children(of: s.root)[0])[0] }
  let before = s.tree.frames[Int(text())].size
  s.updateEnvironment { $0.dynamicTypeSize = .accessibility5 }
  s.commit()
  let after = s.tree.frames[Int(text())].size
  #expect(after.x > before.x * 2.5 && after.y > before.y * 2.5)                  // 53 / 17 ≈ 3.1
  s.setContent(VStack { Text("Blink").font(.system(size: 17)) })
  s.commit()
  #expect(s.tree.frames[Int(text())].size == before)                             // фиксированный не растёт
}
```

`Tests/BlinkTests/EnvironmentTests.swift` — `defaultsAreSane`:

```swift
@Test @UIActor func defaultsAreSane() {
  let e = EnvironmentValues()
  #expect(e.font == .body && e.font.textStyle == .body && e.font.size == 17 && e.foregroundColor == .white)
  #expect(e.layoutDirection == .leftToRight && e.dynamicTypeSize == .large && !e.accessibilityReduceMotion)
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `resolved(for:)`, `textStyle`, пресетов.

- [ ] **Step 3: Implement**

`Sources/Blink/Text/FontTable.swift` — `Font`:

```swift
/// Шрифт v1: размер и вес 100…900 (как CSS). Hashable — ключ кэшей шейпинга и FontTable. textStyle ≠ nil — размер
/// следует Dynamic Type (решение 4 плана 10): `size` — при `.large`, настоящий даёт `resolved(for:)`; в TextProps и
/// FontTable идут только разрешённые (textStyle nil).
public struct Font: Hashable, Sendable {
  /// Текстовые стили iOS (HIG Typography).
  public enum TextStyle: UInt8, CaseIterable, Sendable {
    case largeTitle, title, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2
  }
  public var size: Float
  public var weight: Float
  public var textStyle: TextStyle?
  /// Фиксированный размер (как `.system(size:)` у SwiftUI) или, с relativeTo, свой размер, масштабируемый как стиль.
  public init(size: Float = 17, weight: Float = 400, relativeTo style: TextStyle? = nil) {
    self.size = size; self.weight = weight; self.textStyle = style
  }
  public static func system(size: Float, weight: Float = 400) -> Font { Font(size: size, weight: weight) }
  /// Системный шрифт стиля: размер стиля при `.large`, вес стиля (headline — 600) или свой; масштабируется Dynamic Type.
  public static func system(_ style: TextStyle, weight: Float? = nil) -> Font {
    Font(size: sizes[Int(style.rawValue) * 12 + Int(DynamicTypeSize.large.rawValue)],
         weight: weight ?? (style == .headline ? 600 : 400), relativeTo: style)
  }
  public static let largeTitle = system(.largeTitle)
  public static let title = system(.title)
  public static let title2 = system(.title2)
  public static let title3 = system(.title3)
  public static let headline = system(.headline)
  public static let body = system(.body)
  public static let callout = system(.callout)
  public static let subheadline = system(.subheadline)
  public static let footnote = system(.footnote)
  public static let caption = system(.caption)
  public static let caption2 = system(.caption2)

  /// Шрифт под настройку размера: стиль масштабирует size отношением «размер стиля при d / при .large» (body при
  /// .accessibility5 — 53 / 17); без стиля — как есть. Результат фиксированный (textStyle nil).
  public func resolved(for d: DynamicTypeSize) -> Font {
    guard let style = textStyle else { return self }
    let row = Int(style.rawValue) * 12
    return Font(size: size * Font.sizes[row + Int(d.rawValue)] / Font.sizes[row + Int(DynamicTypeSize.large.rawValue)],
                weight: weight)
  }

  /// Размеры стилей (HIG, iOS): по 12 на стиль в порядке TextStyle, внутри — xSmall … accessibility5.
  static let sizes: [Float] = [
    31, 32, 33, 34, 36, 38, 40, 44, 48, 52, 56, 60,   // largeTitle
    25, 26, 27, 28, 30, 32, 34, 38, 43, 48, 53, 58,   // title
    19, 20, 21, 22, 24, 26, 28, 34, 39, 44, 50, 56,   // title2
    17, 18, 19, 20, 22, 24, 26, 31, 37, 43, 49, 55,   // title3
    14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53,   // headline
    14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53,   // body
    13, 14, 15, 16, 18, 20, 22, 26, 32, 38, 44, 51,   // callout
    12, 13, 14, 15, 17, 19, 21, 25, 30, 36, 42, 49,   // subheadline
    12, 12, 12, 13, 15, 17, 19, 23, 27, 33, 38, 44,   // footnote
    11, 11, 11, 12, 14, 16, 18, 22, 26, 32, 37, 43,   // caption
    11, 11, 11, 11, 13, 15, 17, 20, 24, 29, 34, 40,   // caption2
  ]
}
```

`Sources/Blink/View/Environment.swift` — `public var font = Font.body`.

`Sources/Blink/View/Primitives.swift` — в `Text._reconcile` шрифт: `font: env.font.resolved(for: env.dynamicTypeSize)`; doc `Text`: «Шрифт (разрешённый по Dynamic Type) и цвет — из окружения …».

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`, `BENCH` (`text 2k` build — в пределах Global Constraints). Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Text/FontTable.swift Sources/Blink/View/Environment.swift Sources/Blink/View/Primitives.swift Tests/BlinkTests/DynamicTypeTests.swift Tests/BlinkTests/EnvironmentTests.swift
git commit -m "feat: Dynamic Type — текстовые стили HIG, шрифт окружения .body, Text разрешает размер по настройке" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 5: Reduce Motion

**Files:**
- Modify: `Sources/Blink/View/Transition.swift` (`resolved(in:)`), `Sources/Blink/View/Reconciler.swift` (`place`, `freeNodes`)
- Test: `Tests/BlinkTests/ReduceMotionTests.swift`

**Interfaces:**
- Consumes: Task 1 — `EnvironmentValues.accessibilityReduceMotion`; Task 2 — `AnyTransition.resolved(in:)`.
- Produces: поведение (решение 5); API не меняется.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ReduceMotionTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Clock { var now = 0.0 }

/// Карточки 20 × 20 столбцом; приходят и уходят с края и масштабом.
private struct Cards: View {
  var ids: [Int]
  var body: some View {
    VStack(spacing: 0) {
      ForEach(ids, id: \.self) { _ in
        Rectangle(fill: .white).frame(width: 20, height: 20).transition(.move(edge: .leading).combined(with: .scale))
      }
    }
    .frame(width: 100, height: 100)
  }
}

@UIActor private func stack(_ s: Scene) -> Int32 { s.tree.children(of: s.tree.children(of: s.root)[0])[0] }

@UIActor private func scene(reduceMotion: Bool, _ clock: Clock) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.updateEnvironment { $0.accessibilityReduceMotion = reduceMotion }
  return s
}

@Test @UIActor func reduceMotionTurnsMovementIntoDissolve() {
  let clock = Clock()
  let s = scene(reduceMotion: true, clock)
  s.setContent(Cards(ids: [0])); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Cards(ids: [0, 1])) }
  s.commit()
  let inserted = Int(s.tree.children(of: stack(s))[1])
  #expect(s.tree.paint[inserted].opacity == 0)                                    // движение стало растворением
  #expect(s.tree.transforms[inserted].translation == .zero && s.tree.transforms[inserted].scale == SIMD2(1, 1))
  clock.now = 0.5; s.commit()
  #expect(abs(s.tree.paint[inserted].opacity - 0.5) < 1e-4)
}

@Test @UIActor func reduceMotionSkipsLayoutAnimation() {
  for reduce in [false, true] {
    let clock = Clock()
    let s = scene(reduceMotion: reduce, clock)
    s.setContent(Cards(ids: [0, 1, 2])); s.commit()
    withAnimation(.linear(duration: 1)) { s.setContent(Cards(ids: [1, 2])) }   // первая уходит
    s.commit()
    let kids = s.tree.children(of: stack(s))                                     // [1, 2, призрак 0]: ForEach ставит живых до удаления
    #expect(s.tree.nodes[Int(kids[2])].flags.contains(.ghost) && s.tree.frames[Int(kids[0])].origin.y == 0)
    // Без Reduce Motion вторая едет со старого места (FLIP), с ним — стоит на новом сразу.
    #expect(s.tree.offsets[Int(kids[0])] == (reduce ? .zero : SIMD2(0, 20)))
    clock.now = 0.5; s.commit()
    let scale = s.tree.transforms[Int(kids[2])].scale                          // уход стартует от тождества
    #expect(reduce ? scale == SIMD2(1, 1) : scale.x < 1)                       // под Reduce Motion призрак только гаснет
  }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL — под Reduce Motion есть сдвиг, масштаб и FLIP-смещение.

- [ ] **Step 3: Implement**

`Sources/Blink/View/Transition.swift` — тело `resolved(in:)`:

```swift
  /// Переход под окружение элемента (решения 2, 5 плана 10). RTL: края leading/trailing смысловые — сдвиг в долях
  /// frame по x зеркалится (`.move(edge:)`, `.slide`); смещение в точках (`.offset`) остаётся экранным, как `.offset`
  /// у view. Reduce Motion: движение заменяется растворением — остаётся только opacity, а переход без неё — `.opacity`.
  func resolved(in env: EnvironmentValues) -> AnyTransition {
    if env.accessibilityReduceMotion {
      return AnyTransition(insertion: AnyTransition.dissolve(insertion), removal: AnyTransition.dissolve(removal))
    }
    guard env.layoutDirection == .rightToLeft else { return self }
    var t = self
    t.insertion.shift.x = -t.insertion.shift.x
    t.removal.shift.x = -t.removal.shift.x
    return t
  }

  /// Reduce Motion: из состояния остаётся opacity; тождество остаётся тождеством.
  private static func dissolve(_ s: TransitionState) -> TransitionState {
    s.isIdentity ? s : TransitionState(opacity: s.opacity < 1 ? s.opacity : 0)
  }
```

`Sources/Blink/View/Reconciler.swift` — в `place`:

```swift
    if expected != n {
      // решение 5 плана 9; Reduce Motion (решение 5 плана 10) — соседи встают на места сразу
      if let animation, !store.environments[Int(env)].accessibilityReduceMotion {
        tree.recordLayoutAnimation(parentNode, animation: animation, time: time)
      }
```

в `freeNodes`:

```swift
      if let animation, tree.nodes[Int(n)].parent != RenderTree.none,
         !store.environments[Int(store.elements[Int(e)].env)].accessibilityReduceMotion {
        tree.recordLayoutAnimation(tree.nodes[Int(n)].parent, animation: animation, time: time)   // соседи съедут (FLIP)
      }
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`, `BENCH` (`transitions 200` — 0 allocs). Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Transition.swift Sources/Blink/View/Reconciler.swift Tests/BlinkTests/ReduceMotionTests.swift
git commit -m "feat: Reduce Motion — переходы растворяются, соседи не съезжают" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 6: Клавиатура

**Files:**
- Modify: `Sources/Blink/Tree/Scene.swift`, `Sources/Blink/Render/SnapshotSource.swift`, `Sources/Blink/Render/HostView.swift`
- Test: `Tests/BlinkTests/KeyboardInsetTests.swift`, `Tests/BlinkTests/HostKeyboardTests.swift`

**Interfaces:**
- Consumes: `Scene.commit` (tick → build/layout loop), `Scene.animationStartTime()`, `Animation.bezier`, `BlinkHostView.islandViews`, `BlinkScrollView`.
- Produces: `Scene.setKeyboardInset(_ inset: Float, duration: Double)`, `Scene.keyboardInset: Float` (get); `SnapshotSource.isAnimating: Bool` (internal); `BlinkHostView.keyboardOverlap: CGFloat` (internal get), `static func overlap(ofKeyboard:in:) -> CGFloat`, `static func revealDelta(fieldMaxY:visibleBottom:) -> CGFloat`, `static let revealMargin: CGFloat = 16`, `revealFirstResponder()`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/KeyboardInsetTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Clock { var now = 0.0 }

/// Полоса 40, прижатая к низу пробелом: едет вверх вместе с клавиатурой.
private struct Pinned: View {
  var body: some View {
    VStack(spacing: 0) {
      Spacer()
      Rectangle(fill: .white).frame(height: 40)
    }
  }
}

@Test @UIActor func keyboardInsetShrinksRootAndAnimates() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 400))
  s.clock = { clock.now }
  s.setContent(Pinned()); s.commit()
  let bar = { Int(s.tree.children(of: s.tree.children(of: s.root)[0])[1]) }
  #expect(s.tree.frames[bar()].origin.y == 360)
  s.setKeyboardInset(300, duration: 0.25)
  s.commit()                                                           // t = 0: ещё внизу, но кадры уже просит
  #expect(s.tree.frames[bar()].origin.y == 360 && s.source.isAnimating)
  clock.now = 0.125; s.commit()
  let mid = s.tree.frames[bar()].origin.y
  #expect(mid < 360 && mid > 60)
  clock.now = 0.3; s.commit()
  #expect(s.tree.frames[bar()].origin.y == 60 && s.keyboardInset == 300 && !s.source.isAnimating)
  #expect(s.commit() == false)                                         // осела — тихо
  s.setKeyboardInset(0, duration: 0)
  s.commit()
  #expect(s.tree.frames[bar()].origin.y == 360 && s.keyboardInset == 0)
}
```

`Tests/BlinkTests/HostKeyboardTests.swift`:

```swift
#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@Test func keyboardOverlapAndRevealArithmetic() {
  let b = CGRect(x: 0, y: 0, width: 390, height: 844)
  #expect(BlinkHostView.overlap(ofKeyboard: CGRect(x: 0, y: 508, width: 390, height: 336), in: b) == 336)
  #expect(BlinkHostView.overlap(ofKeyboard: CGRect(x: 0, y: 844, width: 390, height: 336), in: b) == 0)   // спрятана
  #expect(BlinkHostView.revealDelta(fieldMaxY: 600, visibleBottom: 508) == 108)                      // 600 + 16 − 508
  #expect(BlinkHostView.revealDelta(fieldMaxY: 400, visibleBottom: 508) == 0)
}

/// Высота 844 — больше, чем у host'ов других тестов (≤ 400): уведомление, дошедшее до них, их не задевает.
@MainActor
@Test func keyboardNotificationsDriveSceneInset() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Rectangle(fill: .white)) }
  defer { loop.stop() }
  NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
    UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 508, width: 390, height: 336)),
    UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
  ])
  #expect(view.keyboardOverlap == 336)
  #expect(await eventually { scene.keyboardInset == 336 })
  NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: [
    UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
  ])
  #expect(view.keyboardOverlap == 0)
  #expect(await eventually { scene.keyboardInset == 0 })
}
#endif
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `setKeyboardInset`, `isAnimating`.

- [ ] **Step 3: Implement**

`Sources/Blink/Render/SnapshotSource.swift` — после `setAnimating`:

```swift
  /// Просит ли сцена кадры (тесты).
  var isAnimating: Bool { animating.load(ordering: .relaxed) }
```

`Sources/Blink/Tree/Scene.swift` — поля после `lastTick`:

```swift
  /// Клавиатура (решение 6 плана 10): откуда и куда едет нижняя вставка, когда начала и за сколько.
  private var keyboard = (from: Float(0), to: Float(0), start: 0.0, duration: 0.0)
  /// Нижняя вставка, в которую корень не заходит (клавиатура), — значение на время последнего commit'а.
  public private(set) var keyboardInset: Float = 0
```

методы после `animationStartTime()`:

```swift
  /// Host (main → UIActor): клавиатура закрывает снизу inset точек. Корень раскладывается в viewport без них — прижатые
  /// к низу view поднимаются над клавиатурой, ScrollView укорачиваются (как safe area клавиатуры у SwiftUI).
  /// duration > 0 — вставка едет за это время кривой клавиатуры, 0 — сразу.
  public func setKeyboardInset(_ inset: Float, duration: Double) {
    let inset = max(0, inset)
    guard inset != keyboard.to else { return }
    keyboard = (keyboardInset, inset, animationStartTime(), duration)
    schedule()
  }

  /// Вставка на время t. ponytail: кривая клавиатуры UIKit (curve 7) приближена Безье (0.38, 0.7, 0.125, 1) на
  /// длительности из уведомления; разойдётся с клавиатурой на устройстве — подобрать точки.
  private func keyboardValue(at t: Double) -> Float {
    let k = keyboard
    let x = k.duration > 0 ? (t - k.start) / k.duration : 1
    if x >= 1 { return k.to }
    return k.from + (k.to - k.from) * Float(Animation.bezier(0.38, 0.7, 0.125, 1, at: max(0, x)))
  }
```

в `commit()`: `defer { source.setAnimating(tree.isAnimating || keyboardInset != keyboard.to) }`; после строки с `tickAnimations`:

```swift
    // Клавиатура (решение 6 плана 10): вставка на время кадра; сдвинулась — корень перераскладывается.
    if keyboardInset != keyboard.to {
      let v = keyboardValue(at: now)
      if v != keyboardInset { keyboardInset = v; tree.markNeedsLayout(root) }
    }
```

и layout корня: `tree.layout(root: root, constraints: .tight(SIMD2(viewport.x, max(0, viewport.y - keyboardInset))))`.

`Sources/Blink/Render/HostView.swift` — поле после `accessibilityDeferred`:

```swift
  /// Сколько точек снизу закрывает клавиатура (решение 6 плана 10); 0 — закрыта.
  private(set) var keyboardOverlap: CGFloat = 0
```

в `init(frame:)` после регистрации окружения:

```swift
    // Клавиатура (решение 6 плана 10): вставка сцены и открытие поля; селекторные наблюдатели снимаются сами.
    let nc = NotificationCenter.default
    nc.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    nc.addObserver(self, selector: #selector(keyboardWillChange(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
    nc.addObserver(self, selector: #selector(editingDidBegin), name: UITextField.textDidBeginEditingNotification, object: nil)
    nc.addObserver(self, selector: #selector(editingDidBegin), name: UITextView.textDidBeginEditingNotification, object: nil)
```

раздел после «Окружение»:

```swift
  // MARK: - Клавиатура (решение 6 плана 10)

  /// Отступ низа поля над клавиатурой.
  static let revealMargin: CGFloat = 16

  /// Перекрытие bounds клавиатурой (end — в координатах host'а): низ bounds минус её верх; не пересекает — 0.
  static func overlap(ofKeyboard end: CGRect, in bounds: CGRect) -> CGFloat {
    end.intersects(bounds) ? max(0, bounds.maxY - end.minY) : 0
  }

  /// На сколько прокрутить вниз, чтобы низ поля с отступом оказался над visibleBottom; уже над ним — 0.
  static func revealDelta(fieldMaxY: CGFloat, visibleBottom: CGFloat) -> CGFloat {
    max(0, fieldMaxY + revealMargin - visibleBottom)
  }

  /// ponytail: кадр клавиатуры — в координатах экрана, переводим как из окна (host во весь экран); iPad со сценой не на
  /// весь экран и плавающая клавиатура — отложено.
  @objc private func keyboardWillChange(_ n: Notification) {
    guard let scene else { return }
    let info = n.userInfo ?? [:]
    let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
    if n.name == UIResponder.keyboardWillHideNotification {
      keyboardOverlap = 0
    } else if let end = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
      keyboardOverlap = BlinkHostView.overlap(ofKeyboard: convert(end, from: nil), in: bounds)
    }
    let inset = Float(keyboardOverlap)
    Task { @UIActor in scene.setKeyboardInset(inset, duration: duration) }
    revealFirstResponder()
  }

  /// Фокус перешёл в другое поле, пока клавиатура открыта.
  @objc private func editingDidBegin() { revealFirstResponder() }

  /// Остров с фокусом ввода внутри UIScrollView зеркала не остаётся под клавиатурой: скролл едет так, чтобы низ поля с
  /// отступом revealMargin оказался над ней (и над низом самого скролла). Корень в это время ещё укорачивается — цель
  /// может быть дальше нынешнего предела смещения, UIScrollView программное смещение не зажимает. internal: тесты.
  func revealFirstResponder() {
    guard keyboardOverlap > 0, let (field, sv) = focusedIslandInScroll() else { return }
    let r = field.convert(field.bounds, to: self)
    let bottom = min(bounds.height - keyboardOverlap, sv.convert(sv.bounds, to: self).maxY)
    let dy = BlinkHostView.revealDelta(fieldMaxY: r.maxY, visibleBottom: bottom)
    guard dy > 0 else { return }
    sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: sv.contentOffset.y + dy), animated: true)
  }

  /// Остров, в котором первый ответчик (сам view или потомок), и ближайший UIScrollView зеркала над ним.
  private func focusedIslandInScroll() -> (UIView, BlinkScrollView)? {
    for (_, slot) in islandViews where slot.view.containsFirstResponder {
      var s = slot.view.superview
      while let v = s, v !== self {
        if let sv = v as? BlinkScrollView { return (slot.view, sv) }
        s = v.superview
      }
    }
    return nil
  }
```

в конец файла (внутри `#if canImport(UIKit)`):

```swift
private extension UIView {
  var containsFirstResponder: Bool { isFirstResponder || subviews.contains { $0.containsFirstResponder } }
}
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`, `BENCH`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Scene.swift Sources/Blink/Render/SnapshotSource.swift Sources/Blink/Render/HostView.swift Tests/BlinkTests/KeyboardInsetTests.swift Tests/BlinkTests/HostKeyboardTests.swift
git commit -m "feat: клавиатура — корень поднимается над ней, поле в скролле выезжает из-под неё" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 7: predictedTouches

**Files:**
- Modify: `Sources/Blink/View/Gestures.swift`, `Sources/Blink/Render/HostView.swift`
- Test: `Tests/BlinkTests/GestureTests.swift`

**Interfaces:**
- Consumes: `Scene.dispatch`/`handle`, `GestureBox.handle`, `BlinkHostView.handlePan`.
- Produces: `GestureEvent.predicted: SIMD2<Float>` (init-параметр `predicted: SIMD2<Float>? = nil` последним; nil → location); `DragValue.predictedLocation`, `DragValue.predictedTranslation` (get), `DragValue.init(location:translation:predictedLocation: SIMD2<Float>? = nil)`; `BlinkPanGestureRecognizer` (internal).

- [ ] **Step 1: Write the failing test**

`Tests/BlinkTests/GestureTests.swift` — добавить после `dragEventsCarryTranslation`:

```swift
@Test @UIActor func dragCarriesPredictedTouch() {
  let log = DragLog()
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Draggable(log: log))
  scene.commit()
  let id = scene.source.hitTest(SIMD2(5, 5), mask: .drag)!
  scene.handle(GestureEvent(kind: .dragChanged, target: id, location: SIMD2(15, 5), translation: SIMD2(10, 0),
                            predicted: SIMD2(19, 6)))
  #expect(log.changed.first?.predictedLocation == SIMD2(19, 6) && log.changed.first?.predictedTranslation == SIMD2(14, 1))
  #expect(GestureEvent(kind: .tap, target: 1, location: SIMD2(3, 4)).predicted == SIMD2(3, 4))   // без прогноза — точка
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `TEST`. Expected: FAIL to compile — нет `predicted`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/Gestures.swift` — `GestureEvent`:

```swift
  public var translation: SIMD2<Float>     // drag: от начала жеста; иначе 0
  /// drag: прогноз точки пальца к показу кадра (predictedTouches, решение 7 плана 10); без прогноза — location.
  public var predicted: SIMD2<Float>
  public init(kind: Kind, target: UInt32, location: SIMD2<Float>, translation: SIMD2<Float> = .zero,
              predicted: SIMD2<Float>? = nil) {
    self.kind = kind; self.target = target; self.location = location; self.translation = translation
    self.predicted = predicted ?? location
  }
```

`DragValue`:

```swift
/// Значение перетаскивания для onDrag: точка пальца (координаты сцены), сдвиг от начала жеста и прогноз точки к показу
/// кадра (predictedTouches, решение 7 плана 10) — перетаскиваемое, нарисованное по прогнозу, не отстаёт на кадр.
public struct DragValue: Equatable, Sendable {
  public var location: SIMD2<Float>
  public var translation: SIMD2<Float>
  /// Без прогноза (конец жеста, UIKit не дал) — location.
  public var predictedLocation: SIMD2<Float>
  public var predictedTranslation: SIMD2<Float> { translation + predictedLocation - location }
  public init(location: SIMD2<Float>, translation: SIMD2<Float>, predictedLocation: SIMD2<Float>? = nil) {
    self.location = location; self.translation = translation; self.predictedLocation = predictedLocation ?? location
  }
}
```

`GestureBox.handle`: `let v = DragValue(location: e.location, translation: e.translation, predictedLocation: e.predicted)`.

`Sources/Blink/Render/HostView.swift` — второй строкой файла после `import UIKit`: `import UIKit.UIGestureRecognizerSubclass`; `pan`:

```swift
  private lazy var pan: BlinkPanGestureRecognizer = {
    let p = BlinkPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    p.delegate = self
    return p
  }()
```

в `handlePan` отправка события:

```swift
    let p = g.location(in: self), t = g.translation(in: self)
    let q = kind == .dragChanged ? (pan.predicted ?? p) : p
    scene.dispatch(GestureEvent(kind: kind, target: dragTarget, location: SIMD2(Float(p.x), Float(p.y)),
                                translation: SIMD2(Float(t.x), Float(t.y)), predicted: SIMD2(Float(q.x), Float(q.y))))
```

после `BlinkScrollView`:

```swift
/// Pan host'а с прогнозом касания (спек §7, решение 7 плана 10): UIKit досчитывает, где палец будет к показу кадра, —
/// drag рисуется там, а не на кадр позади. ponytail: прогноз первого касания, не центроида многопальцевого pan.
final class BlinkPanGestureRecognizer: UIPanGestureRecognizer {
  /// Последний прогноз в координатах view; nil — прогноза нет (начало жеста, UIKit не дал).
  private(set) var predicted: CGPoint?

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    predicted = nil
    super.touchesBegan(touches, with: event)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    predicted = touches.first.flatMap { event.predictedTouches(for: $0)?.last?.location(in: view) }
    super.touchesMoved(touches, with: event)
  }
}
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`. Expected: PASS (`DragCoalescingTests` — без изменений: последнее событие со своим прогнозом заменяет предыдущее).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Gestures.swift Sources/Blink/Render/HostView.swift Tests/BlinkTests/GestureTests.swift
git commit -m "feat: predictedTouches — прогноз пальца к показу кадра в DragValue" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 8: Демо и Maestro

**Files:**
- Modify: `Demo/Sources/FormDemo.swift`, `Demo/Sources/AnimDemo.swift`
- Create: `Demo/Maestro/form-keyboard.yaml`, `Demo/Maestro/form-rtl.yaml`, `Demo/Maestro/form-dynamic-type.yaml`

**Interfaces:**
- Consumes: Tasks 1–7 — окружение от host'а, RTL, `Font.system(_:weight:)`, клавиатура, `DragValue.predictedTranslation`.
- Produces: сцена `form` с полем «Комментарий» (`comment-field`) внизу и заголовком стилем `.title`; карточка `anim` по прогнозу; три Maestro-флоу.

- [ ] **Step 1: Demo**

`Demo/Sources/FormDemo.swift` — в `FormScreen` состояние `@State private var comment = ""`; заголовок:

```swift
          Text("Настройки").font(.system(.title, weight: 700)).accessibilityAddTraits(.header)
```

после `Text("Включено: \(enabled.count)")`:

```swift
          // Поле в самом низу формы (решение 6 плана 10): клавиатура его не закрывает — скролл выезжает, корень укорачивается.
          TextFieldIsland(text: comment, placeholder: "Комментарий", id: "comment-field") { comment = $0 }.frame(height: 44)
```

doc `FormScreen` — дописать: «…, счётчик включённых и поле «Комментарий» внизу (клавиатура). Заголовок — стиль .title: растёт с Dynamic Type; в RTL переключатели слева.»

`Demo/Sources/AnimDemo.swift` — в `onDrag(changed:)` карточки: `drag = value.predictedTranslation`; doc `AnimScreen`: «… карточку тянут пальцем по прогнозу касания (predictedTouches) — она не отстаёт на кадр, наклоняется за ним …».

- [ ] **Step 2: Maestro flows**

`Demo/Maestro/form-keyboard.yaml`:

```yaml
# Сцена form (подпроект 10, решение 6): поле «Комментарий» в самом низу формы — после фокуса оно над клавиатурой.
# Запуск: MAESTRO form form-keyboard.yaml. Нужна программная клавиатура симулятора: если подключена аппаратная
# (I/O → Keyboard → Connect Hardware Keyboard), клавиатура не выезжает и проверять нечего.
# assertVisible не доказывает, что поле не закрыто (элемент под клавиатурой тоже «visible») — смотреть скриншот.
appId: dev.blink.BlinkDemo
---
- extendedWaitUntil:
    visible: "Настройки"
    timeout: 10000
- scrollUntilVisible:
    element:
      id: "comment-field"
- tapOn:
    id: "comment-field"
- inputText: "Проверка"
- assertVisible:
    id: "comment-field"
- takeScreenshot: form-keyboard
```

`Demo/Maestro/form-rtl.yaml`:

```yaml
# Сцена form в RTL (подпроект 10, решение 2): переключатель строки — слева от подписи.
# Запуск: MAESTRO form form-rtl.yaml -AppleTextDirection YES -NSForceRightToLeftWritingDirection YES
appId: dev.blink.BlinkDemo
---
- extendedWaitUntil:
    visible: "Настройки"
    timeout: 10000
- assertVisible:
    id: "switch-0"
    leftOf:
      text: "Уведомления"
- takeScreenshot: form-rtl
```

`Demo/Maestro/form-dynamic-type.yaml`:

```yaml
# Сцена form с крупным текстом (подпроект 10, решение 4). До запуска: xcrun simctl ui $SIM content_size
# accessibility-extra-extra-large; после — xcrun simctl ui $SIM content_size large (иначе размер остаётся у симулятора
# для остальных флоу и тестов). Запуск: MAESTRO form form-dynamic-type.yaml
appId: dev.blink.BlinkDemo
---
- extendedWaitUntil:
    visible: "Настройки"
    timeout: 10000
- assertVisible: "Уведомления"
- takeScreenshot: form-dynamic-type
```

- [ ] **Step 3: Build and run**

Run: `DEMO`; затем по очереди `MAESTRO form form-keyboard.yaml`, `MAESTRO form form-rtl.yaml -AppleTextDirection YES -NSForceRightToLeftWritingDirection YES`, `xcrun simctl ui $SIM content_size accessibility-extra-extra-large` → `MAESTRO form form-dynamic-type.yaml` → `xcrun simctl ui $SIM content_size large`; прежние `MAESTRO form form-a11y.yaml`, `MAESTRO list list-a11y.yaml`, `MAESTRO transitions transitions.yaml` — тоже зелёные.
Expected: BUILD SUCCEEDED; все флоу зелёные. Скриншоты прочитать и описать в отчёте: `form-keyboard` — поле с текстом «Проверка» над клавиатурой; `form-rtl` — подписи справа, переключатели слева; `form-dynamic-type` — заголовок и подписи заметно крупнее, строки с переключателями не налезают друг на друга. На симуляторе текст Blink не рисуется (нет bindless) — подписи не видны, Maestro находит их через accessibility; крупность текста видна по высоте строк и заголовка на скриншоте, если нет — по frame элементов (`maestro hierarchy`).

- [ ] **Step 4: Commit**

```bash
git add Demo/Sources/FormDemo.swift Demo/Sources/AnimDemo.swift Demo/Maestro/form-keyboard.yaml Demo/Maestro/form-rtl.yaml Demo/Maestro/form-dynamic-type.yaml
git commit -m "feat: демо — поле внизу формы над клавиатурой, заголовок стилем .title, drag по прогнозу; Maestro: клавиатура, RTL, крупный текст" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

## Приёмка

1. `TEST`, `TEST-IOS`, `BENCH` зелёные; прежние бенчмарки не хуже прошлой приёмки (`declarative 2k` build ≤ 0.12 мс, `text 2k` build ≤ 0.09 мс на Mac Release — перемер контроллером).
2. `DEMO` собирается; Maestro-флоу `form-keyboard`, `form-rtl`, `form-dynamic-type` и прежние зелёные; скриншоты подтверждают поведение.
3. На устройстве (шаг пользователя): iPhone 16 Pro, Release.
   - `form`: тап в «Комментарий» — клавиатура выезжает, форма укорачивается вместе с ней, поле над клавиатурой.
   - Настройки → Универсальный доступ → Дисплей и размер текста → Увеличенный текст: текст формы растёт на лету.
   - Уменьшение движения: в сцене `transitions` карточки проявляются и гаснут без сдвига, соседи встают сразу.
   - RTL: запуск с `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES` — форма зеркальна.
   - `anim`: карточка идёт за пальцем без отставания.
   - 120 fps.
