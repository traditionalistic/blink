# Chat Scroll Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 13 — первый блокер чатов из `docs/superpowers/analysis/2026-09-26-chat-readiness.md`: лента, прижатая к низу, которая не прыгает при подгрузке старых сообщений сверху и при замерах высот; программная прокрутка к сообщению и к краю; наблюдение за позицией скролла; onAppear/onDisappear; pull-to-refresh. Демо-сцена `chat`, бенчмарк `chat 1k`.

**Architecture:** Высоты строк List едут за id строк (подгрузка сверху — k оценок в начало). У List есть строка-origin: её верх — ноль координат UIScrollView; строки выше origin лежат в отступе `contentInset.top` (`leading`), так что вставки и замеры выше origin не двигают смещение. Видимая часть держится за якорь — строку под верхом экрана и сдвиг внутри неё — или за край (низ у прижатой к низу, верх у остальных); после каждого layout смещение доводится до якоря. Доводка — не запись в UIScrollView «когда-нибудь», а накопленная поправка `shift` в snapshot'е: render thread и UIActor прибавляют к смещению с main поправку, которую main ещё не применил, а main применяет её разницей к `contentOffset`, — три треда видят одно и то же без гонки кадра. Анимированная прокрутка — запрос main'у с номером; по окончании — доводка без анимации. onAppear/onDisappear, наблюдатели геометрии и refresh — через очередь сцены, которую commit разбирает последним шагом.

**Tech Stack:** Swift 6 (strict concurrency), UIKit (UIScrollView, UIRefreshControl), Swift Testing, XCTest-бенчмарки, xcodegen, Maestro 2.6.

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (§3 потоки: смещение — правда main, UIActor и render thread читают ScrollOffsets; §7 ввод и скролл: скрытый UIScrollView, List с кэшем высот и окном; §2 чистота). Подпроекты 1–12 в `main` (0564333): `RowHeights`, `ListPayload`/`ScrollPayload`, `RenderTree.listRange`, `layoutList`, `SnapshotBuilder.visitScroll`, `ScrollOffsets`, `Scene.commit/syncScrolls/markListsNeedingRows`, `BlinkHostView.syncScrollViews/scrollViewDidScroll`, `List`/`ListBox`/`reconcileList`, `ScrollView`, `ElementBox.willFree`, `_EnvironmentModifier` (элемент без ноды), `TextFieldIsland` (демо `form`), `.background(Material)`.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency; новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `DisplayListBuilder.build`, `BatchBuilder.build`, `HitTester.hit` — функции входа.
- Смещения: правда о смещении — UIScrollView на main (спек §3); UIActor и render thread прибавляют к нему только не применённую main'ом накопленную поправку `shift` (решение 3). Абсолютные координаты контента — только Double.
- Аллокации: прежние asserts не меняются (тихий commit 0 malloc, `list 100k a11y` тихий commit 0, `anim 2k *`/`transitions 200` 0 на кадр, `text 2k` warm 0, `clip 2k` 0, `effects 2k` 0). syncScrolls, settle, оценка наблюдателей — без аллокаций, пока наблюдателей нет; перестройка id строк — только при смене данных.
- Числа: у края — 1 pt (`isAtBottom`, прижатие к низу); поправка меньше 0.01 pt не применяется; оценка по умолчанию 44.
- Бюджет на устройстве (спек §1): UIActor ≤ 4 мс, render ≤ 3 мс; asserts времени — только `#if os(iOS) && !targetEnvironment(simulator)`.
- Команды: `TEST` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -derivedDataPath .build/dd -quiet`; `TEST-IOS` = `xcodebuild test -scheme Blink -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath .build/dd-ios -quiet`; `BENCH` = `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|passed|failed|error"`; `DEMO` = `(cd Demo && xcodegen generate) && xcodebuild -project Demo/BlinkDemo.xcodeproj -scheme BlinkDemo -destination 'platform=iOS Simulator,id=3F6FAC20-AB7F-4176-9E6A-711D6A01F826' -derivedDataPath Demo/DerivedData build -quiet`; `MAESTRO <scene> <flow> [args…]` = `SIM=3F6FAC20-AB7F-4176-9E6A-711D6A01F826; xcrun simctl boot $SIM 2>/dev/null; xcrun simctl install $SIM Demo/DerivedData/Build/Products/Debug-iphonesimulator/BlinkDemo.app && xcrun simctl launch --terminate-running-process $SIM dev.blink.BlinkDemo -BlinkScene <scene> [args…] && maestro --device $SIM test Demo/Maestro/<flow>` (из scratch-каталога вне репозитория; при перегрузке машины — `MAESTRO_DRIVER_STARTUP_TIMEOUT=240000`; Maestro и `TEST-IOS` одновременно не гонять). `-only-testing:` не матчит top-level Swift Testing функции — гонять полный `TEST`. Счёт тестов — из последнего `.xcresult` (`xcrun xcresulttool get test-results summary --path <.build/dd*/Logs/Test/…xcresult>`), дословно. `MallocCounter` — только из XCTest и никогда внутри autoclosure `XCTAssert…`. Шелл: `rm` интерактивный — `/bin/rm`.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с падающим тестом не коммитить.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях; из `Reconciler` не звать не-mutating методы `tree`; SourceKit-диагностика устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **onAppear/onDisappear и очередь сцены.** `_AppearModifier` — элемент без ноды (как `_EnvironmentModifier`): создан — onAppear в очередь `SceneHooks`, удалён (`AppearBox.willFree`) — onDisappear в очередь. `Scene.commit` разбирает очередь последним шагом (defer): действия пишут @State вне реконсиляции и планируют следующий commit. У строки List — вход в построенное окно (видимое плюс prefetch), не в видимую часть.
2. **Высоты за id и строка-origin.** `ListBox.ids` — id всех строк прошлой реконсиляции. Те же число, первый и последний id — данные прежние (ponytail: перестановка внутри не замечается). Подгрузка сверху (прежние — хвост новых): k оценок в начало, origin и якорь — на k вниз. Дописка снизу: оценки в хвост. Прочее: перестановка высот по словарю id, индексы (origin, якорь) — за своей строкой (удалена — ближайшая следующая). `ListPayload.origin` — строка, чей верх — ноль координат UIScrollView; `lead = prefix(origin)` — отступ над ним (`contentInset.top`); контент UIScrollView — `total − lead`; `ScrollInfo.anchor = base − lead`; окно List — от `offset + lead`. Вставки и замеры выше origin меняют только отступ.
3. **Якорь, край, поправка.** `ListPayload`: `anchorRow`/`anchorDelta` — строка под верхом видимой части и сдвиг в ней (координаты от строки 0), `edge` — прижатие (+1 низ, −1 верх, 0 — якорь), `bottomAnchored` (`.defaultScrollAnchor(.bottom)`). Смещение с main (пользователь) → якорь и край пересчитываются. После каждого layout `settleList`: у края — к краю, иначе строка якоря — туда же; разница — в смещение и в `ScrollPayload.shift` (накопленная поправка). `ScrollInfo.shift` в snapshot'е; `ScrollOffsets` хранит к смещению main'а поправку, которую тот уже применил; эффективное смещение = `main + (shift snapshot'а или дерева − shift записи)` — для render thread, hit-test'а и UIActor. Main применяет разницу поправок к `contentOffset`. Прижатая к низу с контентом меньше экрана — контент внизу: отступ `leading = lead + max(0, экран − total)`, смещение отрицательное.
4. **Программная прокрутка.** `ScrollController` (объект в @State, `.scrollController(_:)` у List/ScrollView): `scrollTo(id:anchor:animated:)` (List), `scrollTo(edge:animated:)`. Контроллер хранит id скролла (не ноду — слоты переиспользуются) и поиск строки по id. Без анимации у List — якорь на строку (доводка settle'ом, строка держится, пока досчитываются высоты), у ScrollView — поправка `shift`. С анимацией — `ScrollPayload.request/target` → main `setContentOffset(animated:)`; конец анимации (только нашей, не клавиатурной; перетаскивание отменяет) → доводка без анимации к строке по новым замерам.
5. **Наблюдение и refresh.** `ScrollGeometry` (смещение от строки 0, размер контента, контейнера, видимые строки List, `distanceToBottom`, `isAtTop/isAtBottom`). `.onScrollGeometryChange(for:of:action:)` у List/ScrollView — наблюдатель в боксе скролла (`ScrollBox`), реестр в `SceneHooks`; после publish наблюдатели считают значение, изменилось — действие в очередь (первое значение — точка отсчёта, как у SwiftUI). `.refreshable { await … }` — `UIRefreshControl` на UIScrollView зеркала; действие — на UIActor, по концу `refreshEpoch` растёт, main снимает спиннер.
6. **API и демо.** Модификаторы скролла — методы самих `List`/`ScrollView` (не обёртки): `defaultScrollAnchor`, `scrollController`, `onScrollGeometryChange`, `refreshable` — зовутся прямо на List/ScrollView. `.background(_ color:cornerRadius:)` — заливка по рамке содержимого (пузырь по тексту). Демо `chat`: лента на ~60 сообщений, прижата к низу, подгрузка по 40 сверху по onAppear первой строки, композер (остров поля + «Отправить») с материалом, входящие каждые 4 с, кнопка «↓», когда не у низа. Бенчмарк `chat 1k`: commit дописки одного и подгрузки 40.

## Отложено (не в этом плане)

Ленты в горизонтальных скроллах (List только вертикальный); перенос origin на строку при прыжке (замеры между origin и видимым доводятся поправкой — на один кадр при перетаскивании возможен сдвиг на разницу); поправка посреди нашей анимированной прокрутки поглощается (решение I1 финальной волны: видимое на время быстрой прокрутки может сдвинуться на замеры по дороге; цель перезапрашивается, только когда по замерам ушла дальше четверти экрана; конец доводит к строке точно); анимации вставки строк List (переходы строк окна); `ScrollViewReader`-стиль; sticky-заголовки; пейджинг.

## File Structure

```
Sources/Blink/View/Lifecycle.swift           (create) SceneHooks, _AppearModifier, AppearBox, onAppear/onDisappear
Sources/Blink/View/Reconciler.swift          (modify) hooks
Sources/Blink/Tree/Scene.swift               (modify) hooks, drain, syncScrolls, settleLists, watchers, refresh, setNeedsCommit
Sources/Blink/Tree/Scroll.swift              (modify) RowHeights ops, ListPayload/ScrollPayload поля, якорь/settle/цели, ScrollGeometry
Sources/Blink/Tree/Layout.swift              (modify) layoutList: total − lead
Sources/Blink/Tree/FrameSnapshot.swift       (modify) ScrollInfo: leading, shift, request/target, refreshable/refreshEpoch
Sources/Blink/Render/ScrollOffsets.swift     (modify) записи со shift, offset(_:shift:), deltas
Sources/Blink/Render/HostView.swift          (modify) inset, shift, запросы, конец анимации, refresh control
Sources/Blink/View/List.swift                (modify) ids/syncRows, defaultScrollAnchor, scrollController, наблюдатели, refresh
Sources/Blink/View/ScrollView.swift          (modify) scrollController, наблюдатели, refresh, ScrollViewBox
Sources/Blink/View/ScrollController.swift    (create) ScrollController; Scene-расширение прокрутки
Sources/Blink/View/ScrollObservers.swift     (create) ScrollBox, ScrollWatcher, AnyScrollObserver, _ScrollWatch
Sources/Blink/View/Modifiers.swift           (modify) background(_ color:cornerRadius:)
Tests/BlinkTests/ LifecycleTests, ListIdentityTests, ListAnchorTests, ScrollControllerTests, ScrollGeometryTests (create);
                   HostScrollTests (modify)
Tests/BlinkBenchmarks/ChatBenchmark.swift    (create)
Demo/Sources/ChatDemo.swift (create), AppDelegate.swift (modify); Demo/Maestro/chat.yaml (create)
docs/superpowers/specs/2026-09-18-blink-architecture-design.md (modify) §7
```

---

### Task 1: onAppear/onDisappear и очередь сцены

**Files:**
- Create: `Sources/Blink/View/Lifecycle.swift`
- Modify: `Sources/Blink/View/Reconciler.swift`, `Sources/Blink/Tree/Scene.swift`
- Test: `Tests/BlinkTests/LifecycleTests.swift`

**Interfaces:**
- Consumes: `Reconciler.match(_:node:box:)`, `children(of:_:)`, `finish(_:)`, `ElementBox.willFree()`, `Scene.withReconciler`, `Scene.commit`.
- Produces: `SceneHooks` (`enqueue(_:)`, `drain()`, `isEmpty`), `Reconciler.hooks: SceneHooks?`, `Scene.hooks`, `View.onAppear(perform:)`, `View.onDisappear(perform:)`, `_AppearModifier`, `AppearBox`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/LifecycleTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Log { var events: [String] = [] }

private struct Probe: View {
  let name: String
  let log: Log
  var body: some View {
    Rectangle(fill: .white).frame(height: 10)
      .onAppear { log.events.append("+\(name)") }
      .onDisappear { log.events.append("-\(name)") }
  }
}

private struct Toggle: View {
  var show: Bool
  let log: Log
  var body: some View { VStack { if show { Probe(name: "x", log: log) } } }
}

private struct Rows: View {
  let log: Log
  var body: some View {
    List(0..<1000, estimatedRowHeight: 20) { i in
      Rectangle(fill: .white).frame(height: 20)
        .onAppear { log.events.append("+\(i)") }
        .onDisappear { log.events.append("-\(i)") }
    }
  }
}

private struct Loader: View {
  @State var loaded = false
  var body: some View {
    Rectangle(fill: loaded ? .white : .black).frame(width: 10, height: 10).onAppear { loaded = true }
  }
}

@Test @UIActor func appearRunsAfterTheCommitThatInsertedTheView() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Probe(name: "a", log: log))
  #expect(log.events.isEmpty)                      // реконсиляция прошла, commit'а ещё не было
  s.commit()
  #expect(log.events == ["+a"])
  s.commit()
  #expect(log.events == ["+a"])
}

@Test @UIActor func disappearRunsWhenTheViewLeavesTheTree() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Toggle(show: true, log: log)); s.commit()
  s.setContent(Toggle(show: false, log: log)); s.commit()
  #expect(log.events == ["+x", "-x"])
  s.setContent(Toggle(show: true, log: log)); s.commit()
  #expect(log.events == ["+x", "-x", "+x"])
}

@Test @UIActor func listRowsAppearAndDisappearWithTheBuiltWindow() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Rows(log: log)); s.commit()
  #expect(log.events == (0..<11).map { "+\($0)" })            // окно в покое — экран и экран снизу
  log.events.removeAll()
  let scroll = s.tree.children(of: s.root)[0]
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 10_000)); s.commit()
  #expect(log.events.contains("-0") && log.events.contains("+500"))
}

@Test @UIActor func stateWrittenInOnAppearRebuildsOnTheNextCommit() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Loader()); s.commit()
  #expect(s.commitTask != nil)                                // onAppear записал @State — commit запланирован
  s.commit()
  let snap = s.source.snapshot
  #expect(snap.paint[Int(snap.ops.first { $0.kind == .rect }!.paint)].fill == .white)
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `onAppear`.

- [ ] **Step 3: Implement**

`Sources/Blink/View/Lifecycle.swift`:

```swift
/// Отложенные действия сцены (решение 1 плана 13): onAppear/onDisappear и действия наблюдателей скролла зовутся не
/// посреди реконсиляции (дерево выменяно в Reconciler, запись @State оттуда ушла бы в pending), а в конце commit'а —
/// Scene.commit разбирает очередь последним шагом. Только UIActor.
@UIActor final class SceneHooks {
  private var queue: [@UIActor () -> Void] = []

  /// nonisolated: Scene заводит очередь в своём nonisolated init.
  nonisolated init() {}

  func enqueue(_ f: @escaping @UIActor () -> Void) { queue.append(f) }

  var isEmpty: Bool { queue.isEmpty }

  /// Выполнить накопленное по порядку. Действие, пишущее @State, планирует следующий commit обычным путём.
  func drain() {
    guard !queue.isEmpty else { return }
    let q = queue
    queue.removeAll(keepingCapacity: true)
    var i = 0
    while i < q.count { q[i](); i += 1 }
  }
}

/// Жизненный цикл (решение 1 плана 13): элемент без ноды вокруг content. onAppear — после commit'а, в котором элемент
/// создан (view впервые в дереве; строка List — вошла в построенное окно: видимое плюс prefetch), onDisappear — после
/// commit'а, в котором элемент удалён.
public struct _AppearModifier<Content: View>: PrimitiveView {
  let appear: (@UIActor () -> Void)?
  let disappear: (@UIActor () -> Void)?
  let content: Content

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { AppearBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: AppearBox.self)
    box.disappear = view.disappear
    if created {
      box.hooks = r.hooks
      if let a = view.appear { r.hooks?.enqueue(a) }
    }
    r.children(of: e) { $0.child(view.content) }
    r.finish(e)
  }
}

/// Бокс жизненного цикла: onDisappear текущего значения view и очередь сцены.
final class AppearBox: ElementBox {
  var disappear: (@UIActor () -> Void)?
  weak var hooks: SceneHooks?
  override func willFree() { if let d = disappear { hooks?.enqueue(d) } }
}

extension View {
  /// Как `.onAppear` у SwiftUI: после commit'а, в котором view появилась в дереве. У строки List — когда строка вошла в
  /// построенное окно (видимая часть плюс prefetch в 0.5–1.5 экрана), а не в видимую часть.
  public func onAppear(perform action: @escaping @UIActor () -> Void) -> _AppearModifier<Self> {
    .init(appear: action, disappear: nil, content: self)
  }

  /// Как `.onDisappear` у SwiftUI: после commit'а, в котором view ушла из дерева (строка List — из построенного окна).
  public func onDisappear(perform action: @escaping @UIActor () -> Void) -> _AppearModifier<Self> {
    .init(appear: nil, disappear: action, content: self)
  }
}
```

`Sources/Blink/View/Reconciler.swift` — после `var islands: IslandRegistry?`:

```swift
  /// Очередь отложенных действий сцены (решение 1 плана 13). nil — реконсиляция без Scene: onAppear не зовутся.
  var hooks: SceneHooks?
```

`Sources/Blink/Tree/Scene.swift`:
- поле после `islands`:

```swift
  /// Отложенные действия (onAppear/onDisappear, действия наблюдателей скролла) и реестры наблюдателей и refresh
  /// (решения 1, 5 плана 13): commit разбирает очередь последним шагом.
  let hooks = SceneHooks()
```

- в `withReconciler` после `r.islands = islands`: `r.hooks = hooks`;
- в начале `commit()` после строки с `defer { source.setAnimating(…) }`:

```swift
    defer { hooks.drain() }   // решение 1 плана 13: действия — после commit'а, вне реконсиляции
```

- doc `commit()` дописать: «Последним шагом — отложенные действия сцены (onAppear/onDisappear, наблюдатели скролла).»

- [ ] **Step 4: Run tests**

Run: `TEST`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Lifecycle.swift Sources/Blink/View/Reconciler.swift Sources/Blink/Tree/Scene.swift Tests/BlinkTests/LifecycleTests.swift
git commit -m "feat: onAppear/onDisappear — очередь отложенных действий сцены" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 2: Высоты строк за id и строка-origin

**Files:**
- Modify: `Sources/Blink/Tree/Scroll.swift`, `Sources/Blink/Tree/Layout.swift`, `Sources/Blink/Tree/FrameSnapshot.swift`, `Sources/Blink/View/List.swift`
- Test: `Tests/BlinkTests/ListIdentityTests.swift`

**Interfaces:**
- Consumes: `RowHeights`, `ListPayload`, `RenderTree.setListCount/listRange`, `layoutList`, `visitScroll`, `ListBox`, `reconcileList`.
- Produces: `RowHeights.insertFront(_:)`, `RowHeights.replace(_:)`; `ListPayload.origin`, `ListPayload.lead`; `RenderTree.setListRows(_:heights:remap:)`, `RenderTree.insertListRowsFront(_:count:)`; `FrameSnapshot.ScrollInfo.leading`; `ListBox.ids`; `Reconciler.syncRows(_:)`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ListIdentityTests.swift`:

```swift
import Testing
@testable import Blink

/// Строка с высотой по чётности id: 30 у чётных, 10 у нечётных.
private struct Msg: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 10) }
}

private struct Chat: View {
  var ids: [Int]
  var body: some View { List(ids, id: \.self, estimatedRowHeight: 20) { Msg(id: $0) } }
}

@UIActor private func nodes(_ s: Scene) -> (scroll: Int32, list: Int32) {
  let scroll = s.tree.children(of: s.root)[0]
  return (scroll, s.tree.children(of: scroll)[0])
}

@Test @UIActor func prependingRowsPutsThemAboveTheOriginWithTheirOwnHeights() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(100..<110))); s.commit()
  let (scroll, list) = nodes(s)
  let measured = Array(s.tree.list(list).heights.heights)       // все 10 строк в окне и замерены
  s.setContent(Chat(ids: Array(90..<110))); s.commit()
  let l = s.tree.list(list)
  #expect(l.origin == 10 && l.heights.count == 20)
  #expect(Array(l.heights.heights[10..<20]) == measured)        // замеры ехали за своими id
  #expect(l.lead > 0 && s.tree.scroll(scroll).contentSize.y == Float(l.heights.total - l.lead))
  #expect(s.source.snapshot.scrolls[0].leading == l.lead)
}

@Test @UIActor func appendingRowsKeepsTheOrigin() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<10))); s.commit()
  s.setContent(Chat(ids: Array(0..<15))); s.commit()
  let l = s.tree.list(nodes(s).list)
  #expect(l.origin == 0 && l.lead == 0 && l.heights.count == 15)
}

@Test @UIActor func removingARowAboveTheWindowRemapsCachedHeightsById() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<200))); s.commit()                 // первые строки замерены: 30, 10, 30, 10…
  let (scroll, list) = nodes(s)
  s.scrollOffsets.set(s.tree.scroll(scroll).id, SIMD2(0, 3000)); s.commit()   // окно далеко внизу
  var ids = Array(0..<200)
  ids.remove(at: 1)
  s.setContent(Chat(ids: ids)); s.commit()
  let h = s.tree.list(list).heights
  #expect(h.count == 199 && h.heights[0] == 30 && h.heights[1] == 30 && h.heights[2] == 10)
}

@Test func rowHeightsInsertFrontAndReplaceKeepPrefixSums() {
  var h = RowHeights(count: 3, estimate: 10)
  h.set(0, 5); h.set(1, 7); h.set(2, 9)
  h.insertFront(2)
  #expect(Array(h.heights) == [10, 10, 5, 7, 9] && h.prefix(3) == 25 && h.total == 41)
  h.replace([1, 2, 3])
  #expect(h.count == 3 && h.total == 6 && h.index(at: 1.5) == 1)
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `origin`, `lead`, `leading`, `insertFront`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Scroll.swift`:
- в `ListPayload` после `base`:

```swift
  /// Строка, чей верх — ноль координат UIScrollView (решение 2 плана 13): строки выше лежат в отступе над контентом
  /// (lead, contentInset.top), и вставки и замеры выше неё не двигают смещение.
  public internal(set) var origin: Int32 = 0
  /// Высота строк над origin — отступ над нулём координат UIScrollView.
  public var lead: Double { heights.prefix(Int(origin)) }
```

- в `RowHeights`: цикл построения дерева из `resize` вынести в `private mutating func rebuild()` (`resize` обрезает/дописывает `heights` и зовёт `rebuild()`), и добавить:

```swift
  /// k новых строк с оценкой в начало (подгрузка сверху, решение 2 плана 13): прежние строки сдвигаются на k вместе со
  /// своими высотами. O(n).
  public mutating func insertFront(_ k: Int) {
    guard k > 0 else { return }
    heights.insert(contentsOf: repeatElement(estimate, count: k), at: 0)
    rebuild()
  }

  /// Высоты целиком (перестановка по id, решение 2 плана 13). O(n).
  public mutating func replace(_ h: ContiguousArray<Float>) {
    heights = h
    rebuild()
  }
```

- `setListCount`: после `lists[p].heights.resize(count)` — `lists[p].origin = min(lists[p].origin, Int32(count))`;
- после `setListWindow`:

```swift
  /// Строки List по id (решение 2 плана 13): высоты целиком (строки, что были, — со своими замерами; новые — с оценкой);
  /// индексы строк (origin) — через remap: старая строка → её новое место. Смещение скролла не меняется.
  public mutating func setListRows(_ i: Int32, heights h: ContiguousArray<Float>, remap: (Int32) -> Int32) {
    let p = Int(nodes[Int(i)].payload)
    lists[p].heights.replace(h)
    lists[p].origin = remap(lists[p].origin)
    markNeedsLayout(i)
  }

  /// k строк сверху (подгрузка старых, решение 2 плана 13): оценки в начало, origin — на k вниз, за своей строкой.
  public mutating func insertListRowsFront(_ i: Int32, count k: Int) {
    let p = Int(nodes[Int(i)].payload)
    lists[p].heights.insertFront(k)
    lists[p].origin += Int32(k)
    markNeedsLayout(i)
  }
```

- `listRange`: `let o = sp.offset.y` → `let o = sp.offset.y + l.lead` (content-y от верха строки 0; doc — «смещение скролла — от origin, окно — от строки 0»).

`Sources/Blink/Tree/Layout.swift` `layoutList`: `return c.constrain(SIMD2(w, Float(lists[p].heights.total)))` → `return c.constrain(SIMD2(w, Float(lists[p].heights.total - lists[p].lead)))`; doc: «Размер ноды — (ширина, сумма высот строк от origin вниз): строки выше origin — отступ над контентом (решение 2 плана 13).»

`Sources/Blink/Tree/FrameSnapshot.swift`:
- в `ScrollInfo` после `rightToLeft`:

```swift
    /// Отступ над нулём координат UIScrollView (решение 2 плана 13): у List — высота строк над origin (contentInset.top).
    public var leading: Double = 0
```

  и в `sameGeometry` добавить `&& leading == o.leading`;
- `visitScroll`: вместо `if list != RenderTree.none { anchor[m] = tree.lists[…].base }`:

```swift
    var leading = 0.0
    if list != RenderTree.none {
      let l = tree.lists[Int(tree.nodes[Int(list)].payload)]
      let lead = l.lead
      anchor[m] = l.base - lead                                   // координаты UIScrollView: ноль — верх origin
      leading = lead
    }
```

  и в `ScrollInfo(…)` живого скролла дописать `, leading: leading` после `rightToLeft:`.

`Sources/Blink/View/List.swift`:
- `ListBox`: поле `/// id всех строк на прошлой реконсиляции (решение 2 плана 13); пусто до первой.` `var ids: ContiguousArray<ID> = []`;
- в `reconcileList` строку `tree.setListCount(box.list, v.data.count)` заменить на `syncRows(box)`;
- в `extension Reconciler`:

```swift
  /// Высоты строк за их id (решение 2 плана 13). Те же число, первый и последний id — данные прежние (ponytail:
  /// перестановка внутри при тех же краях и числе не замечается — высоты остаются по местам; апгрейд — версия данных от
  /// вызывающего). Иначе: подгрузка сверху (прежние данные — хвост новых) — k оценок в начало, origin — вниз на k;
  /// дописка снизу (прежние — голова новых) — оценки в хвост; прочее — высоты по словарю id, origin — за своей строкой
  /// (удалена — ближайшая следующая уцелевшая).
  mutating func syncRows<D: RandomAccessCollection, ID: Hashable, C: View>(_ box: ListBox<D, ID, C>) {
    let data = box.view.data, key = box.view.id
    let n = data.count, old = box.ids, m = old.count
    if m == n {
      if n == 0 { return }
      if data[data.startIndex][keyPath: key] == old[0],
         data[data.index(data.startIndex, offsetBy: n - 1)][keyPath: key] == old[n - 1] { return }
    }
    var ids = ContiguousArray<ID>()
    ids.reserveCapacity(n)
    for d in data { ids.append(d[keyPath: key]) }
    box.ids = ids
    if m == 0 { tree.setListCount(box.list, n); return }                       // первая сборка
    if n > m, ids[n - m] == old[0], ids[n - 1] == old[m - 1] {                // подгрузка сверху
      tree.insertListRowsFront(box.list, count: n - m); return
    }
    if n > m, ids[0] == old[0], ids[m - 1] == old[m - 1] {                    // дописка снизу
      tree.setListCount(box.list, n); return
    }
    var oldIndex = [ID: Int](minimumCapacity: m), newIndex = [ID: Int](minimumCapacity: n)
    var j = 0
    while j < m { oldIndex[old[j]] = j; j += 1 }
    j = 0
    while j < n { newIndex[ids[j]] = j; j += 1 }
    let prev = tree.list(box.list).heights
    var h = ContiguousArray<Float>(repeating: prev.estimate, count: n)
    j = 0
    while j < n {
      if let k = oldIndex[ids[j]] { h[j] = prev.heights[k] }
      j += 1
    }
    tree.setListRows(box.list, heights: h) { row in
      var k = Int(row)
      while k < m {
        if let to = newIndex[old[k]] { return Int32(to) }
        k += 1
      }
      return Int32(n)
    }
  }
```

- [ ] **Step 4: Run tests**

Run: `TEST`. Expected: PASS, включая прежние `ListTests`/`SnapshotScrollTests`/`ScrollTreeTests` (без вставок сверху origin 0, lead 0 — как было).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Scroll.swift Sources/Blink/Tree/Layout.swift Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/View/List.swift Tests/BlinkTests/ListIdentityTests.swift
git commit -m "feat: высоты строк List за id, строка-origin — подгрузка сверху не двигает смещение" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 3: Якорь видимой части, прижатие к низу, поправка `shift`

**Files:**
- Modify: `Sources/Blink/Tree/Scroll.swift`, `Sources/Blink/Tree/FrameSnapshot.swift`, `Sources/Blink/Render/ScrollOffsets.swift`, `Sources/Blink/Tree/Scene.swift`, `Sources/Blink/View/List.swift`
- Test: `Tests/BlinkTests/ListAnchorTests.swift`

**Interfaces:**
- Consumes: Task 2 — `ListPayload.origin/lead`, `setListRows`, `insertListRowsFront`, `ScrollInfo.leading`; `Scene.syncScrolls`, commit-цикл build → layout → `markListsNeedingRows`.
- Produces: `ScrollPayload.shift`; `ListPayload.anchorRow/anchorDelta/edge/bottomAnchored`; `RenderTree.updateListAnchor(_:)`, `settleList(_:) -> Bool`, `setListAnchoring(_:bottom:fresh:)`; `FrameSnapshot.ScrollInfo.shift`; `ScrollOffsets.set(_:_:shift:)`, `ScrollOffsets.offset(_:shift:)`; `List.defaultScrollAnchor(_:)`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ListAnchorTests.swift`:

```swift
import Testing
@testable import Blink

/// Высота по чётности id: 30/10, оценка 25 — замеры расходятся с оценкой.
private struct Msg: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 10) }
}

private struct Chat: View {
  var ids: [Int]
  var bottom = true
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 25) { Msg(id: $0) }.defaultScrollAnchor(bottom ? .bottom : .top)
  }
}

@UIActor private func nodes(_ s: Scene) -> (scroll: Int32, list: Int32) {
  let scroll = s.tree.children(of: s.root)[0]
  return (scroll, s.tree.children(of: scroll)[0])
}

/// Несколько commit'ов: окно и поправки сходятся за 1–3 прохода на commit.
@UIActor private func settle(_ s: Scene) { for _ in 0..<6 { s.commit() } }

/// Пользователь прокрутил скролл до y (координаты UIScrollView): main, догнавший все поправки.
@UIActor private func userScroll(_ s: Scene, to y: Double) {
  let sp = s.tree.scroll(nodes(s).scroll)
  s.scrollOffsets.set(sp.id, SIMD2(0, y), shift: sp.shift)
  settle(s)
}

@UIActor private func bottomGap(_ s: Scene) -> Double {
  let (scroll, list) = nodes(s)
  let l = s.tree.list(list)
  return l.heights.total - (s.tree.scroll(scroll).offset.y + l.lead + 100)
}

@Test @UIActor func bottomAnchoredListOpensAtTheBottom() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let l = s.tree.list(nodes(s).list)
  #expect(l.edge == 1 && abs(bottomGap(s)) < 0.01)                 // низ контента — у низа экрана
  #expect(Int(l.first + l.built) == 100)                            // построен хвост
  #expect(s.source.snapshot.scrolls[0].shift.y == s.tree.scroll(nodes(s).scroll).shift.y)
}

@Test @UIActor func appendingWhilePinnedStaysAtTheBottom() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  s.setContent(Chat(ids: Array(0..<103))); settle(s)
  #expect(s.tree.list(nodes(s).list).edge == 1 && abs(bottomGap(s)) < 0.01)
}

@Test @UIActor func appendingWhileScrolledUpKeepsTheVisibleRows() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: s.tree.scroll(scroll).offset.y - 400)
  let before = s.tree.scroll(scroll).offset.y
  #expect(s.tree.list(list).edge == 0)
  s.setContent(Chat(ids: Array(0..<103))); settle(s)
  #expect(abs(s.tree.scroll(scroll).offset.y - before) < 0.01 && s.tree.list(list).edge == 0)
}

@Test @UIActor func prependingKeepsTheVisibleRowsAndGrowsTheInset() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<100))); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: s.tree.scroll(scroll).offset.y - 400)
  let before = s.tree.scroll(scroll).offset.y, lead = s.tree.list(list).lead
  s.setContent(Chat(ids: Array(-40..<100))); settle(s)
  #expect(abs(s.tree.scroll(scroll).offset.y - before) < 0.01)     // смещение UIScrollView то же
  #expect(s.tree.list(list).lead >= lead + 40 * 10)                 // 40 строк ушли в отступ над origin
}

@Test @UIActor func measuringRowsAboveTheAnchorKeepsItsRowInPlace() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<400), bottom: false)); settle(s)
  let (scroll, list) = nodes(s)
  userScroll(s, to: 5000)                                           // прыжок: строки между верхом и окном не замерены
  let l = s.tree.list(list), sp = s.tree.scroll(scroll)
  #expect(l.anchorUnit == 0 && abs(l.heights.prefix(Int(l.anchorRow)) + l.anchorDelta - (sp.offset.y + l.lead)) < 0.01)
  #expect(sp.shift.y != 0)                                          // замеры над якорем довели смещение
  #expect(s.source.snapshot.scrolls[0].shift == sp.shift)
}

@Test @UIActor func shortBottomAnchoredContentSitsAtTheBottom() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: [0, 1])); settle(s)                       // 30 + 10 = 40 < 100
  let (scroll, _) = nodes(s)
  #expect(s.tree.scroll(scroll).offset.y == -60)                    // контент прижат к низу экрана
  #expect(s.source.snapshot.scrolls[0].leading == 60)               // отступ даёт UIScrollView туда доехать
}

@Test func deltasAddCorrectionsMainHasNotAppliedYet() {
  let o = ScrollOffsets()
  o.set(7, SIMD2(0, 100))
  var info = FrameSnapshot.ScrollInfo(id: 7, axis: .vertical, parent: -1, frame: .zero, origin: .zero,
                                      contentSize: .zero, anchor: .zero, offset: .zero)
  info.shift = SIMD2(0, 30)
  var out = ContiguousArray<SIMD2<Float>>()
  _ = o.deltas(for: [info], into: &out)
  #expect(out[0].y == 130)                                          // main ещё не применил +30
  o.set(7, SIMD2(0, 130), shift: SIMD2(0, 30))                      // применил
  _ = o.deltas(for: [info], into: &out)
  #expect(out[0].y == 130)
  info.shift = .zero                                                // старый snapshot, main уже впереди
  _ = o.deltas(for: [info], into: &out)
  #expect(out[0].y == 100)
  #expect(o.offset(7, shift: SIMD2(0, 50)) == SIMD2(0, 150) && o.offset(7) == SIMD2(0, 130))
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `defaultScrollAnchor`, `edge`, `shift`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Scroll.swift`:
- `ScrollPayload` после `direction`:

```swift
  /// Накопленная поправка смещения от UIActor (решение 3 плана 13): доводки к якорю List и мгновенные прокрутки. Main
  /// применяет её разницей к contentOffset; пока не применил — render thread и UIActor прибавляют недостающее.
  public internal(set) var shift: SIMD2<Double> = .zero
```

- `ListPayload` после `origin`:

```swift
  /// Якорь видимой части (решение 3 плана 13): строка под верхом видимой части и сдвиг в ней (координаты от строки 0).
  public internal(set) var anchorRow: Int32 = 0
  public internal(set) var anchorDelta: Double = 0
  /// Доля экрана, где стоит та же доля строки якоря (решение 4 плана 13): 0 — верх строки у верха видимой части
  /// (якорь пользователя), 1 — низ строки у низа, 0.5 — середина у середины. Замеры строки якоря её не сдвигают.
  public internal(set) var anchorUnit: Float = 0
  /// Прижатие: +1 — к низу, −1 — к верху, 0 — держится за якорь.
  public internal(set) var edge: Int8 = 0
  /// `.defaultScrollAnchor(.bottom)`: открывается внизу, у низа остаётся у низа.
  public internal(set) var bottomAnchored = false
```

- `setListCount`: после `origin = min(…)` — `lists[p].anchorRow = min(lists[p].anchorRow, Int32(count))`;
- `setListRows`: после `origin = remap(…)` — `lists[p].anchorRow = remap(lists[p].anchorRow)`;
- `insertListRowsFront`: после `origin += …` — `lists[p].anchorRow += Int32(k)`;
- после `insertListRowsFront`:

```swift
  /// Прижатие к низу (решение 3 плана 13). fresh — List только что создан: открывается у своего края.
  public mutating func setListAnchoring(_ i: Int32, bottom: Bool, fresh: Bool) {
    let p = Int(nodes[Int(i)].payload)
    if lists[p].bottomAnchored != bottom { lists[p].bottomAnchored = bottom; markNeedsLayout(i) }
    if fresh { lists[p].edge = bottom ? 1 : -1 }
  }

  /// Якорь по нынешнему смещению (решение 3 плана 13): пользователь сдвинул скролл. У края (низ — у прижатой к низу,
  /// верх — у остальных) — край, иначе строка под верхом видимой части и сдвиг в ней.
  public mutating func updateListAnchor(_ i: Int32) {
    let p = Int(nodes[Int(i)].payload)
    let l = lists[p]
    let s = nodes[Int(i)].parent
    let extent = Double(frames[Int(s)].size.y)
    let y = scrolls[Int(nodes[Int(s)].payload)].offset.y + l.lead
    if l.bottomAnchored && y + extent >= l.heights.total - 1 { lists[p].edge = 1 }
    else if !l.bottomAnchored && y <= 0.5 { lists[p].edge = -1 }
    else { lists[p].edge = 0 }
    let row = l.heights.index(at: y)
    lists[p].anchorRow = Int32(row)
    lists[p].anchorUnit = 0
    lists[p].anchorDelta = y - l.heights.prefix(row)
  }

  /// Довести смещение до якоря после layout (решение 3 плана 13): у края — к краю, иначе строка якоря — туда же, где
  /// была. Разница — в смещение скролла и в его поправку `shift`. Прижатая к низу с контентом меньше экрана стоит внизу
  /// (смещение отрицательное, отступ снапшот даёт). true — сдвинул.
  public mutating func settleList(_ i: Int32) -> Bool {
    let p = Int(nodes[Int(i)].payload)
    let l = lists[p]
    let s = nodes[Int(i)].parent
    let sp = Int(nodes[Int(s)].payload)
    let extent = Double(frames[Int(s)].size.y)
    let total = l.heights.total
    let lo = l.bottomAnchored ? min(0, total - extent) : 0, hi = max(lo, total - extent)
    let want: Double
    switch l.edge {
    case 1: want = hi
    case -1: want = lo
    default:
      let row = min(Int(l.anchorRow), l.heights.count)
      let h = row < l.heights.count ? Double(l.heights.heights[row]) : 0
      want = min(max(l.heights.prefix(row) + (h - extent) * Double(l.anchorUnit) + l.anchorDelta, lo), hi)
    }
    let d = want - (scrolls[sp].offset.y + l.lead)
    guard abs(d) >= 0.01 else { return false }
    scrolls[sp].offset.y += d
    scrolls[sp].shift.y += d
    paintGeneration &+= 1
    return true
  }
```

`Sources/Blink/Tree/FrameSnapshot.swift`:
- `ScrollInfo` после `leading`:

```swift
    /// Накопленная поправка смещения (решение 3 плана 13): ScrollOffsets прибавляет к смещению main'а то, что main ещё
    /// не применил; main применяет разницу к contentOffset.
    public var shift: SIMD2<Double> = .zero
```

  `sameGeometry` — `&& shift == o.shift`;
- `visitScroll`: в блоке List — `leading = lead + (l.bottomAnchored ? max(0, Double(frame.size[m]) - l.heights.total) : 0)` (отступ под коротким прижатым к низу контентом); в `ScrollInfo(…)` — `, shift: sp.shift` после `leading:`.

`Sources/Blink/Render/ScrollOffsets.swift` — целиком:

```swift
import Synchronization

/// Смещения скроллов (решение 2). Правда — UIScrollView на main, он пишет сюда на каждом сдвиге; render thread читает
/// в начале кадра, UIActor — в начале commit. Ключ — ScrollPayload.id. `version` растёт на каждой записи, меняющей
/// таблицу: по ней render thread перерисовывает кадр без нового snapshot'а (спек §3: скролл не ждёт UIActor).
/// К смещению main пишет поправку UIActor, которую уже применил (решение 3 плана 13); эффективное смещение под
/// snapshot или дерево с поправкой `shift` — смещение main'а плюс ещё не применённое `shift − запись.shift`.
public final class ScrollOffsets: Sendable {
  private struct Entry: Equatable {
    var offset: SIMD2<Double>
    var shift: SIMD2<Double>
  }
  private struct State {
    var byID: [UInt32: Entry] = [:]
    var version: UInt64 = 0
  }
  private let state = Mutex(State())

  public init() {}

  /// Main: смещение UIScrollView и накопленная поправка, которую он уже применил.
  public func set(_ id: UInt32, _ o: SIMD2<Double>, shift: SIMD2<Double> = .zero) {
    state.withLock { s in
      let e = Entry(offset: o, shift: shift)
      guard s.byID[id] != e else { return }
      s.byID[id] = e
      s.version &+= 1
    }
  }

  /// Скролл удалён из дерева (Scene по RenderTree.freedScrollIDs).
  public func remove(_ id: UInt32) {
    state.withLock { s in
      if s.byID.removeValue(forKey: id) != nil { s.version &+= 1 }
    }
  }

  public var version: UInt64 { state.withLock { $0.version } }

  /// Смещение main'а как есть.
  public func offset(_ id: UInt32) -> SIMD2<Double>? { state.withLock { $0.byID[id]?.offset } }

  /// Смещение под поправку `shift` (дерево UIActor'а, snapshot): плюс то, чего main ещё не применил.
  public func offset(_ id: UInt32, shift: SIMD2<Double>) -> SIMD2<Double>? {
    state.withLock { s in s.byID[id].map { $0.offset + (shift - $0.shift) } }
  }

  /// Сдвиг op-пространства (эффективное смещение − anchor) на каждый скролл snapshot'а, под одним замком. Скролла нет в
  /// таблице (main ещё не завёл UIScrollView) — смещение, под которое делал culling UIActor. Без аллокаций, если у
  /// `out` хватает capacity. Возвращает версию, с которой прочитано.
  public func deltas(for scrolls: ContiguousArray<FrameSnapshot.ScrollInfo>, into out: inout ContiguousArray<SIMD2<Float>>) -> UInt64 {
    state.withLock { s in
      out.removeAll(keepingCapacity: true)
      var i = 0
      while i < scrolls.count {
        let info = scrolls[i]
        let o = s.byID[info.id].map { $0.offset + (info.shift - $0.shift) } ?? info.offset
        out.append(info.delta(o))
        i += 1
      }
      return s.version
    }
  }
}
```

`Sources/Blink/Tree/Scene.swift`:
- `syncScrolls` — тело цикла:

```swift
      let s = tree.scrolls[i]
      i += 1
      guard s.node != RenderTree.none, let o = scrollOffsets.offset(s.id, shift: s.shift), o != s.offset else { continue }
      tree.setScrollOffset(s.node, o)
      // Пользователь сдвинул скролл — якорь List считается заново от нового смещения (решение 3 плана 13).
      let c = tree.nodes[Int(s.node)].firstChild
      if c != RenderTree.none, tree.nodes[Int(c)].kind == .list { tree.updateListAnchor(c) }
```

  (doc: «ScrollOffsets → payload'ы дерева … с поправками, которых main ещё не применил; сдвиг пользователя пересчитывает якорь List»);
- в цикле `commit()` после блока layout (перед `pass += 1`): `settleLists()` (doc-комментарий на строке: «якорь List после layout (решение 3 плана 13): доводка меняет окно — пройдёт в следующем проходе»);
- после `markListsNeedingRows`:

```swift
  /// После layout (решение 3 плана 13): каждая List — к своему якорю или краю. Без аллокаций.
  private func settleLists() {
    var i = 0
    while i < tree.lists.count {
      let l = tree.lists[i]
      i += 1
      guard l.node != RenderTree.none, tree.nodes[Int(l.node)].parent != RenderTree.none else { continue }
      _ = tree.settleList(l.node)
    }
  }
```

`Sources/Blink/View/List.swift`:
- в `List` поле `var bottomAnchored = false` и метод:

```swift
  /// Как `.defaultScrollAnchor(.bottom)` у SwiftUI (решение 3 плана 13): список открывается внизу и остаётся прижатым к
  /// низу, пока пользователь у низа, — новые строки снизу сразу видны, клавиатура и растущий композер не закрывают
  /// последнюю; короткий контент — у низа экрана. Не у низа — видимые строки стоят на месте при любых вставках и
  /// замерах. Прочие значения — верх (как по умолчанию). Звать прямо на List.
  public func defaultScrollAnchor(_ anchor: UnitPoint) -> List {
    var l = self
    l.bottomAnchored = anchor.y >= 1
    return l
  }
```

- `reconcileList`: блок создания `.list`-ноды —

```swift
    var fresh = false
    if box.list == RenderTree.none {
      box.list = tree.makeList(count: 0, estimate: v.estimatedRowHeight)
      tree.appendChild(box.list, to: scroll)
      fresh = true
    }
    tree.setListAnchoring(box.list, bottom: v.bottomAnchored, fresh: fresh)
    syncRows(box)
```

  (строк при создании 0: их даёт `syncRows` первой сборки — `setListCount`).

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`. Expected: PASS, включая прежние `ListTests`, `ScrollReplayTests`, `HostScrollTests` (без вставок и прыжков поправок нет).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Tree/Scroll.swift Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/Render/ScrollOffsets.swift Sources/Blink/Tree/Scene.swift Sources/Blink/View/List.swift Tests/BlinkTests/ListAnchorTests.swift
git commit -m "feat: якорь видимой части List, прижатие к низу, поправка shift в snapshot'е" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 4: Зеркало UIScrollView и программная прокрутка

**Files:**
- Modify: `Sources/Blink/Render/HostView.swift`, `Sources/Blink/Tree/Scroll.swift`, `Sources/Blink/Tree/FrameSnapshot.swift`, `Sources/Blink/Tree/Scene.swift`, `Sources/Blink/View/List.swift`, `Sources/Blink/View/ScrollView.swift`
- Create: `Sources/Blink/View/ScrollController.swift`
- Test: `Tests/BlinkTests/ScrollControllerTests.swift`, `Tests/BlinkTests/HostScrollTests.swift`

**Interfaces:**
- Consumes: Task 2–3 — `leading`, `shift`, `setListAnchor`-подобная логика якоря (`anchorRow/anchorDelta/edge`), `ScrollOffsets.set(_:_:shift:)`/`offset(_:shift:)`; `BlinkScrollView`, `syncScrollViews`, `scrollViewDidScroll`.
- Produces: `ScrollPayload.request/target`; `ListPayload.pendingRow/pendingAnchor` (якорь с долей — `anchorUnit` из Task 3); `RenderTree.listTarget(_:row:anchorY:)`, `setListAnchor(_:row:anchorY:)`, `setListPending(_:row:anchorY:)`, `requestScroll(_:to:)`, `shiftScroll(_:to:)`, `scrollNode(id:)`; `ScrollInfo.request/target`; `ScrollController` (`scrollTo(id:anchor:animated:)`, `scrollTo(edge:animated:)`); `List.scrollController(_:)`, `ScrollView.scrollController(_:)`; `Scene.setNeedsCommit()`, `Scene.scrollAnimationEnded(_:)`, `Scene.finishScrollAnimation(_:)`; `BlinkScrollView.appliedShift/request/requestAnimating`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ScrollControllerTests.swift`:

```swift
import Testing
@testable import Blink

private struct Msg: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 10) }
}

private struct Chat: View {
  let ids: [Int]
  let c: ScrollController
  var body: some View { List(ids, id: \.self, estimatedRowHeight: 25) { Msg(id: $0) }.scrollController(c) }
}

private struct Page: View {
  let c: ScrollController
  var body: some View { ScrollView { ForEach(0..<40) { _ in Rectangle(fill: .white).frame(height: 50) } }.scrollController(c) }
}

@UIActor private func nodes(_ s: Scene) -> (scroll: Int32, list: Int32) {
  let scroll = s.tree.children(of: s.root)[0]
  return (scroll, s.tree.children(of: scroll)[0])
}

@UIActor private func settle(_ s: Scene) { for _ in 0..<6 { s.commit() } }

@Test @UIActor func scrollToIdWithoutAnimationPutsTheRowAtTheTopAndKeepsIt() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  c.scrollTo(id: 300, animated: false); settle(s)
  let (scroll, list) = nodes(s)
  let l = s.tree.list(list), sp = s.tree.scroll(scroll)
  #expect(abs(l.heights.prefix(300) - (sp.offset.y + l.lead)) < 0.01)   // верх строки 300 — у верха экрана
  #expect(Int(l.first) <= 300 && Int(l.first + l.built) > 300)           // строка построена и замерена
  #expect(s.source.snapshot.scrolls[0].shift == sp.shift && sp.shift.y > 0)
}

@Test @UIActor func scrollToBottomEdgeOnATopAnchoredList() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<200), c: c)); settle(s)
  c.scrollTo(edge: .bottom, animated: false); settle(s)
  let (scroll, list) = nodes(s)
  let l = s.tree.list(list)
  #expect(abs(l.heights.total - (s.tree.scroll(scroll).offset.y + l.lead + 100)) < 0.01)
}

@Test @UIActor func animatedScrollPublishesARequestAndFinishesWithoutAnimation() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<500), c: c)); settle(s)
  let (scroll, list) = nodes(s)
  c.scrollTo(id: 300, anchor: .center, animated: true); s.commit()
  let info = s.source.snapshot.scrolls[0]
  #expect(info.request == 1)
  #expect(info.target.y == s.tree.listTarget(list, row: 300, anchorY: 0.5) - s.tree.list(list).lead)
  s.scrollOffsets.set(info.id, info.target, shift: info.shift); settle(s)   // main «доехал» по оценкам высот
  s.finishScrollAnimation(info.id); settle(s)                               // доводка по замерам
  let l = s.tree.list(list)
  let middle = l.heights.prefix(300) + Double(l.heights.heights[300]) / 2
  #expect(abs(middle - (s.tree.scroll(scroll).offset.y + l.lead + 50)) < 0.01)
  #expect(l.pendingRow == -1)
}

@Test @UIActor func scrollViewScrollsToItsEdgesThroughTheShift() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Page(c: c)); settle(s)
  c.scrollTo(edge: .bottom, animated: false); settle(s)
  let scroll = s.tree.children(of: s.root)[0]
  #expect(s.tree.scroll(scroll).offset.y == 1900 && s.source.snapshot.scrolls[0].shift.y == 1900)
  c.scrollTo(edge: .top, animated: true); s.commit()
  #expect(s.source.snapshot.scrolls[0].request == 1 && s.source.snapshot.scrolls[0].target.y == 0)
}

@Test @UIActor func controllerOfARemovedListDoesNothing() {
  let c = ScrollController()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Chat(ids: Array(0..<50), c: c)); settle(s)
  s.setContent(Rectangle(fill: .white)); settle(s)
  c.scrollTo(id: 10, animated: false)                                   // скролла больше нет — без падения
  c.scrollTo(edge: .bottom, animated: true)
  settle(s)
}
```

`Tests/BlinkTests/HostScrollTests.swift` — в конец (перед `#endif`):

```swift
private struct Anchored: View {
  var ids: [Int]
  var body: some View {
    List(ids, id: \.self, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.defaultScrollAnchor(.bottom)
  }
}

@MainActor
@Test func mirrorOpensAnchoredListAtTheBottomAndKeepsItOnPrepend() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Anchored(ids: Array(0..<100))) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(await eventuallyOnMain { sv.contentOffset.y == 1900 })             // 100 × 20 − 100: открыт внизу
  await Task { @UIActor in scene.setContent(Anchored(ids: Array(-50..<100))) }.value
  #expect(await eventuallyOnMain { sv.contentInset.top == 1000 })            // 50 строк — в отступ над origin
  #expect(sv.contentOffset.y == 1900)                                        // видимое не сдвинулось
}

@MainActor
@Test func mirrorAppliesCorrectionsAndAnimatedRequests() async throws {
  let c = ScrollController()
  let (view, scene, loop) = try await host { $0.setContent(Page2(c: c)) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  await Task { @UIActor in c.scrollTo(edge: .bottom, animated: false) }.value
  #expect(await eventuallyOnMain { sv.contentOffset.y == 2900 && sv.appliedShift.y == 2900 })
  #expect(await eventually { scene.tree.scroll(scene.tree.children(of: scene.root)[0]).offset.y == 2900 })
  await Task { @UIActor in c.scrollTo(edge: .top, animated: true) }.value
  #expect(await eventuallyOnMain { sv.request == 1 })
}

private struct Page2: View {
  let c: ScrollController
  var body: some View { ScrollView { ForEach(0..<60) { _ in Rectangle(fill: .white).frame(height: 50) } }.scrollController(c) }
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `ScrollController`, `listTarget`, `request`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Scroll.swift`:
- `ScrollPayload` после `shift`:

```swift
  /// Анимированная прокрутка (решение 4 плана 13): номер запроса и цель в координатах UIScrollView; main едет к цели,
  /// когда номер сменился.
  public internal(set) var request: UInt32 = 0
  public internal(set) var target: SIMD2<Double> = .zero
```

- `ListPayload` после `bottomAnchored`:

```swift
  /// Строка, к которой едет анимированная прокрутка (решение 4 плана 13): по окончании — доводка к ней по замерам. −1 — нет.
  public internal(set) var pendingRow: Int32 = -1
  public internal(set) var pendingAnchor: Float = 0
```

- `setListRows`: после ремапа якоря — `if lists[p].pendingRow >= 0 { lists[p].pendingRow = remap(lists[p].pendingRow) }`; `insertListRowsFront`: `if lists[p].pendingRow >= 0 { lists[p].pendingRow += Int32(k) }`;
- после `settleList`:

```swift
  /// y верха видимой части (координаты от строки 0), при котором строка row стоит в доле anchorY экрана (0 — верх строки у
  /// верха, 1 — низ строки у низа, 0.5 — посередине), зажатый в допустимое (решение 4 плана 13).
  public func listTarget(_ i: Int32, row: Int, anchorY: Float) -> Double {
    let l = lists[Int(nodes[Int(i)].payload)]
    let extent = Double(frames[Int(nodes[Int(i)].parent)].size.y)
    let total = l.heights.total
    let y = l.heights.prefix(row) - (extent - Double(l.heights.heights[row])) * Double(anchorY)
    let lo = l.bottomAnchored ? min(0, total - extent) : 0
    return min(max(y, lo), max(lo, total - extent))
  }

  /// Якорь на строку (решение 4 плана 13): доля anchorY строки — в той же доле экрана (при любых замерах этой строки и
  /// строк выше); цель у края — край. Смещение доведёт settleList.
  public mutating func setListAnchor(_ i: Int32, row: Int, anchorY: Float) {
    let p = Int(nodes[Int(i)].payload)
    let l = lists[p]
    let extent = Double(frames[Int(nodes[Int(i)].parent)].size.y)
    let total = l.heights.total
    let lo = l.bottomAnchored ? min(0, total - extent) : 0, hi = max(lo, total - extent)
    let y = listTarget(i, row: row, anchorY: anchorY)
    lists[p].anchorRow = Int32(row)
    lists[p].anchorUnit = anchorY
    lists[p].anchorFree = false                                   // программный якорь: цель зажата в допустимое
    if l.bottomAnchored && y >= hi - 1 { lists[p].edge = 1; lists[p].anchorDelta = y - hi }
    else if !l.bottomAnchored && y <= lo + 0.5 { lists[p].edge = -1; lists[p].anchorDelta = y - lo }
    else { lists[p].edge = 0; lists[p].anchorDelta = 0 }
  }

  public mutating func setListPending(_ i: Int32, row: Int32, anchorY: Float) {
    let p = Int(nodes[Int(i)].payload)
    lists[p].pendingRow = row
    lists[p].pendingAnchor = anchorY
  }

  /// Анимированная прокрутка к target (координаты UIScrollView, решение 4 плана 13): новый номер запроса.
  public mutating func requestScroll(_ s: Int32, to target: SIMD2<Double>) {
    let p = Int(nodes[Int(s)].payload)
    scrolls[p].request &+= 1
    scrolls[p].target = target
    paintGeneration &+= 1
  }

  /// Мгновенная прокрутка к target через поправку (решение 4 плана 13): смещение и shift — на разницу.
  public mutating func shiftScroll(_ s: Int32, to target: SIMD2<Double>) {
    let p = Int(nodes[Int(s)].payload)
    let d = target - scrolls[p].offset
    guard d != .zero else { return }
    scrolls[p].offset = target
    scrolls[p].shift += d
    paintGeneration &+= 1
  }

  /// Scroll-нода по id payload'а (id не переиспользуются); nil — скролла нет.
  public func scrollNode(id: UInt32) -> Int32? {
    var i = 0
    while i < scrolls.count {
      if scrolls[i].node != RenderTree.none, scrolls[i].id == id { return scrolls[i].node }
      i += 1
    }
    return nil
  }
```

`Sources/Blink/Tree/FrameSnapshot.swift`: `ScrollInfo` после `shift` — `public var request: UInt32 = 0` и `public var target: SIMD2<Double> = .zero` (doc: «анимированная прокрутка: номер и цель в координатах UIScrollView (решение 4 плана 13)»); `sameGeometry` — `&& request == o.request`; `visitScroll` — `, request: sp.request, target: sp.target` в `ScrollInfo(…)`.

`Sources/Blink/Tree/Scene.swift`: рядом с `schedule()` —

```swift
  /// Запланировать commit (прокрутка контроллером, конец refresh — решения 4, 5 плана 13).
  func setNeedsCommit() { schedule() }
```

`Sources/Blink/View/ScrollController.swift`:

```swift
/// Программная прокрутка (решение 4 плана 13) — как ScrollViewReader/ScrollPosition у SwiftUI, но объектом: держать в
/// @State, отдать List/ScrollView через `.scrollController(_:)`, звать из обработчиков. Помнит id скролла (не ноду:
/// слоты нод переиспользуются) — скролла больше нет, вызовы ничего не делают.
@UIActor public final class ScrollController {
  private weak var scene: Scene?
  private var scrollID: UInt32 = 0
  private var row: ((AnyHashable) -> Int?)?

  public nonisolated init() {}

  func bind(scene: Scene?, scrollID: UInt32, row: ((AnyHashable) -> Int?)?) {
    self.scene = scene
    self.scrollID = scrollID
    self.row = row
  }

  /// Прокрутить List к строке с id. anchor — где встанет строка: .top — верх строки у верха, .bottom — низ у низа,
  /// .center — посередине. Без анимации строка встаёт сразу и держится, пока досчитываются высоты вокруг; с анимацией —
  /// UIScrollView едет к ней, по окончании — доводка по замерам. У ScrollView (строк нет) — ничего.
  public func scrollTo<ID: Hashable>(id: ID, anchor: UnitPoint = .top, animated: Bool = true) {
    guard let scene, let s = scene.tree.scrollNode(id: scrollID) else { return }
    let c = scene.tree.nodes[Int(s)].firstChild
    guard c != RenderTree.none, scene.tree.nodes[Int(c)].kind == .list, let r = row?(AnyHashable(id)) else { return }
    scene.scrollList(c, toRow: r, anchorY: anchor.y, animated: animated)
  }

  /// К краю: .top/.bottom — вертикальный скролл, .leading/.trailing — горизонтальный ScrollView.
  public func scrollTo(edge: Edge, animated: Bool = true) {
    guard let scene, let s = scene.tree.scrollNode(id: scrollID) else { return }
    scene.scrollEdge(s, edge, animated: animated)
  }
}

extension Scene {
  /// Прокрутка List к строке (решение 4 плана 13): без анимации — якорь на строку (доводка settleList'ом ближайшего
  /// commit'а и удержание, пока досчитываются высоты); с анимацией — запрос main'у и строка «в ожидании» до конца.
  func scrollList(_ list: Int32, toRow row: Int, anchorY: Float, animated: Bool) {
    guard row >= 0, row < tree.list(list).heights.count else { return }
    if animated {
      let s = tree.nodes[Int(list)].parent
      let y = tree.listTarget(list, row: row, anchorY: anchorY)
      tree.requestScroll(s, to: SIMD2(tree.scroll(s).offset.x, y - tree.list(list).lead))
      tree.setListPending(list, row: Int32(row), anchorY: anchorY)
    } else {
      tree.setListAnchor(list, row: row, anchorY: anchorY)
    }
    setNeedsCommit()
  }

  /// К краю скролла s: у List — первая/последняя строка; у ScrollView — начало/конец контента.
  func scrollEdge(_ s: Int32, _ edge: Edge, animated: Bool) {
    let c = tree.nodes[Int(s)].firstChild
    if c != RenderTree.none, tree.nodes[Int(c)].kind == .list {
      let n = tree.list(c).heights.count
      guard n > 0 else { return }
      switch edge {
      case .bottom, .trailing: scrollList(c, toRow: n - 1, anchorY: 1, animated: animated)
      case .top, .leading: scrollList(c, toRow: 0, anchorY: 0, animated: animated)
      }
      return
    }
    let sp = tree.scroll(s)
    let size = tree.frames[Int(s)].size
    var t = sp.offset
    switch edge {
    case .top: t.y = 0
    case .bottom: t.y = max(0, Double(sp.contentSize.y - size.y))
    case .leading: t.x = 0
    case .trailing: t.x = max(0, Double(sp.contentSize.x - size.x))
    }
    if animated { tree.requestScroll(s, to: t) } else { tree.shiftScroll(s, to: t) }
    setNeedsCommit()
  }

  /// Main: анимированная прокрутка по запросу кончилась (решение 4 плана 13).
  public nonisolated func scrollAnimationEnded(_ id: UInt32) {
    Task { @UIActor [self] in finishScrollAnimation(id) }
  }

  /// Доводка без анимации к строке, к которой ехали: высоты по дороге могли уточниться.
  func finishScrollAnimation(_ id: UInt32) {
    guard let s = tree.scrollNode(id: id) else { return }
    let c = tree.nodes[Int(s)].firstChild
    guard c != RenderTree.none, tree.nodes[Int(c)].kind == .list else { return }
    let l = tree.list(c)
    guard l.pendingRow >= 0, Int(l.pendingRow) < l.heights.count else { return }
    tree.setListAnchor(c, row: Int(l.pendingRow), anchorY: l.pendingAnchor)
    tree.setListPending(c, row: -1, anchorY: 0)
    setNeedsCommit()
  }
}
```

`Sources/Blink/View/List.swift`: поле `var controller: ScrollController? = nil`; метод

```swift
  /// Программная прокрутка этого списка (решение 4 плана 13). Звать прямо на List.
  public func scrollController(_ c: ScrollController) -> List {
    var l = self
    l.controller = c
    return l
  }
```

  и в `reconcileList` после `syncRows(box)`:

```swift
    if let c = v.controller {
      c.bind(scene: owner as? Scene, scrollID: tree.scroll(scroll).id) { [weak box] id in
        guard let box, let id = id.base as? ID else { return nil }
        return box.ids.firstIndex(of: id)
      }
    }
```

`Sources/Blink/View/ScrollView.swift`: поле `var controller: ScrollController? = nil`, метод `scrollController(_:)` (как у List, возвращает `ScrollView`), в `_reconcile` после `r.place(n)`: `view.controller?.bind(scene: r.owner as? Scene, scrollID: r.tree.scroll(n).id, row: nil)`.

`Sources/Blink/Render/HostView.swift`:
- `BlinkScrollView` поля:

```swift
  /// Накопленная поправка UIActor, уже применённая к contentOffset (решение 3 плана 13).
  var appliedShift = SIMD2<Double>.zero
  /// Номер последнего исполненного запроса анимированной прокрутки и флаг «едем по нему» (решение 4 плана 13):
  /// конец чужой анимации (раскрытие поля над клавиатурой) доводку не запускает, перетаскивание её отменяет.
  var request: UInt32 = 0
  var requestAnimating = false
```

- `syncScrollViews`: после записи `contentSize`:

```swift
      // Отступ над нулём координат (решение 2 плана 13): строки List над origin и место под коротким контентом.
      let inset = UIEdgeInsets(top: CGFloat(info.leading), left: 0, bottom: 0, right: 0)
      if v.contentInset != inset { v.contentInset = inset }
```

  блок `if fresh { … } else if info.rightToLeft != v.rightToLeft … { … }` заменить на:

```swift
      if fresh {
        v.appliedShift = info.shift
        v.request = info.request
        if let o = scene.scrollOffsets.offset(info.id, shift: info.shift) {
          v.contentOffset = CGPoint(x: o.x, y: o.y)
        } else if info.rightToLeft && info.axis == .horizontal {
          // RTL (решение 2 плана 10): контент отражён — начало у правого края, туда и встаёт свежий скролл.
          v.contentOffset = CGPoint(x: max(0, cs.width - f.width), y: 0)
        } else if info.offset != .zero {
          // Смещение, под которое UIActor собрал кадр: прижатая к низу List открывается внизу (решение 3 плана 13).
          v.contentOffset = CGPoint(x: info.offset.x, y: info.offset.y)
        }
      } else {
        if info.rightToLeft != v.rightToLeft && info.axis == .horizontal {
          // (прежний комментарий про смену направления живого скролла — без изменений)
          v.contentOffset.x = max(0, cs.width - f.width - v.contentOffset.x)
        }
        // Поправка UIActor (решение 3 плана 13): разница накопленных поправок — в contentOffset. appliedShift — первым:
        // scrollViewDidScroll внутри записи contentOffset отдаёт его вместе со смещением.
        let d = info.shift - v.appliedShift
        if d != .zero {
          v.appliedShift = info.shift
          v.contentOffset = CGPoint(x: v.contentOffset.x + CGFloat(d.x), y: v.contentOffset.y + CGFloat(d.y))
        }
      }
      // Анимированная прокрутка (решение 4 плана 13): новый запрос — едем к цели.
      if info.request != v.request {
        v.request = info.request
        v.requestAnimating = true
        v.setContentOffset(CGPoint(x: info.target.x, y: info.target.y), animated: true)
      }
```

- `scrollViewDidScroll`: `scene.scrollOffsets.set(v.id, SIMD2(…), shift: v.appliedShift)`;
- после `scrollViewDidScroll`:

```swift
  public func scrollViewWillBeginDragging(_ v: UIScrollView) {
    (v as? BlinkScrollView)?.requestAnimating = false   // палец перехватил прокрутку — доводки не будет
  }

  public func scrollViewDidEndScrollingAnimation(_ v: UIScrollView) {
    guard let v = v as? BlinkScrollView, v.requestAnimating, let scene else { return }
    v.requestAnimating = false
    scene.scrollAnimationEnded(v.id)
  }
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`. Expected: PASS (включая прежние `HostScrollTests`: свежий скролл с сохранённым смещением восстанавливается).

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/Render/HostView.swift Sources/Blink/Tree/Scroll.swift Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/Tree/Scene.swift Sources/Blink/View/List.swift Sources/Blink/View/ScrollView.swift Sources/Blink/View/ScrollController.swift Tests/BlinkTests/ScrollControllerTests.swift Tests/BlinkTests/HostScrollTests.swift
git commit -m "feat: ScrollController — прокрутка к строке и краю; зеркало применяет отступ, поправки и запросы" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 5: Наблюдение за скроллом и pull-to-refresh

**Files:**
- Create: `Sources/Blink/View/ScrollObservers.swift`
- Modify: `Sources/Blink/Tree/Scroll.swift`, `Sources/Blink/Tree/FrameSnapshot.swift`, `Sources/Blink/Tree/Scene.swift`, `Sources/Blink/View/Lifecycle.swift`, `Sources/Blink/View/List.swift`, `Sources/Blink/View/ScrollView.swift`, `Sources/Blink/Render/HostView.swift`
- Test: `Tests/BlinkTests/ScrollGeometryTests.swift`, `Tests/BlinkTests/HostScrollTests.swift`

**Interfaces:**
- Consumes: Task 1 — `SceneHooks`, `Reconciler.hooks`, отложенные действия; Task 2–4 — List/ScrollView, `ListBox`, `leading`, `shift`, `BlinkScrollView`.
- Produces: `ScrollGeometry`; `RenderTree.scrollGeometry(_:)`, `setScrollRefreshable(_:_:)`, `bumpRefreshEpoch(scrollID:)`; `ScrollPayload.refreshable/refreshEpoch`; `ScrollInfo.refreshable/refreshEpoch`; `SceneHooks.watchers/refreshers`; `ScrollWatcher`, `ScrollBox`, `AnyScrollObserver`, `ScrollObserver<T>`, `_ScrollWatch`; `List/ScrollView.onScrollGeometryChange(for:of:action:)`, `.refreshable(action:)`; `Scene.beginRefresh(_:)`, `Scene.startRefresh(_:)`.

- [ ] **Step 1: Write the failing tests**

`Tests/BlinkTests/ScrollGeometryTests.swift`:

```swift
import Testing
@testable import Blink

@UIActor private final class Log {
  var flips: [String] = []
  var geometry: ScrollGeometry?
  var refreshes = 0
}

private struct Watched: View {
  let log: Log
  var body: some View {
    List(0..<50, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }
      .onScrollGeometryChange(for: Bool.self, of: { $0.isAtBottom }) { old, new in log.flips.append("\(old)→\(new)") }
      .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, g in log.geometry = g }
  }
}

private struct Pull: View {
  let log: Log
  var body: some View {
    List(0..<10, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.refreshable { log.refreshes += 1 }
  }
}

@UIActor private func scrollID(_ s: Scene) -> UInt32 { s.tree.scroll(s.tree.children(of: s.root)[0]).id }

@Test @UIActor func geometryObserverFiresOnlyWhenItsValueChanges() {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Watched(log: log)); s.commit()
  #expect(log.flips.isEmpty)                                 // первое значение — точка отсчёта
  s.scrollOffsets.set(scrollID(s), SIMD2(0, 900)); s.commit()   // 50 × 20 − 100: низ
  #expect(log.flips == ["false→true"])
  s.scrollOffsets.set(scrollID(s), SIMD2(0, 890)); s.commit()
  #expect(log.flips == ["false→true", "true→false"])
  s.scrollOffsets.set(scrollID(s), SIMD2(0, 880)); s.commit()
  #expect(log.flips.count == 2)                              // всё ещё не у низа — без события
}

@Test @UIActor func geometryReportsOffsetContentAndVisibleRows() throws {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Watched(log: log)); s.commit()
  s.scrollOffsets.set(scrollID(s), SIMD2(0, 30)); s.commit()
  let g = try #require(log.geometry)
  #expect(g.contentOffset.y == 30 && g.contentSize.y == 1000 && g.containerSize == SIMD2(100, 100))
  #expect(g.visibleRows == 1..<7 && g.distanceToBottom == 870 && !g.isAtTop && !g.isAtBottom)
}

@Test @UIActor func shortBottomAnchoredListIsBothAtTopAndAtBottom() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(List(0..<3, estimatedRowHeight: 20) { _ in Rectangle(fill: .white).frame(height: 20) }.defaultScrollAnchor(.bottom))
  for _ in 0..<4 { s.commit() }
  let g = s.tree.scrollGeometry(s.tree.children(of: s.root)[0])
  #expect(g.contentOffset.y == -40 && g.visibleRows == 0..<3 && g.isAtTop && g.isAtBottom)
}

@Test @UIActor func refreshRunsTheActionAndBumpsTheEpoch() async {
  let log = Log()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Pull(log: log)); s.commit()
  let info = s.source.snapshot.scrolls[0]
  #expect(info.refreshable && info.refreshEpoch == 0)
  await s.startRefresh(info.id)?.value
  s.commit()
  #expect(log.refreshes == 1 && s.source.snapshot.scrolls[0].refreshEpoch == 1)
}
```

`Tests/BlinkTests/HostScrollTests.swift` — в конец (перед `#endif`):

```swift
private struct Pullable: View {
  var body: some View {
    ScrollView { ForEach(0..<20) { _ in Rectangle(fill: .white).frame(height: 50) } }.refreshable {}
  }
}

@MainActor
@Test func refreshableScrollGetsARefreshControl() async throws {
  let (view, _, loop) = try await host { $0.setContent(Pullable()) }
  defer { loop.stop() }
  let sv = try #require(view.scrollViews.values.first)
  #expect(sv.refreshControl != nil)
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `TEST`. Expected: FAIL to compile — нет `ScrollGeometry`, `onScrollGeometryChange`, `refreshable`.

- [ ] **Step 3: Implement**

`Sources/Blink/Tree/Scroll.swift`:
- в начало файла после `ScrollTuning`:

```swift
/// Геометрия скролла для наблюдателей (решение 5 плана 13). У List координаты — от верха строки 0 (с учётом строк над
/// origin; у короткого прижатого к низу контента смещение отрицательное); у ScrollView — как у UIScrollView.
public struct ScrollGeometry: Equatable, Sendable {
  /// Верхний левый угол видимой части в координатах контента.
  public var contentOffset: SIMD2<Double>
  public var contentSize: SIMD2<Double>
  public var containerSize: SIMD2<Double>
  /// List — строки, пересекающие видимую часть; ScrollView — пусто.
  public var visibleRows: Range<Int>
  public init(contentOffset: SIMD2<Double>, contentSize: SIMD2<Double>, containerSize: SIMD2<Double>, visibleRows: Range<Int>) {
    self.contentOffset = contentOffset; self.contentSize = contentSize; self.containerSize = containerSize
    self.visibleRows = visibleRows
  }
  /// Сколько контента ниже видимой части (вертикально).
  public var distanceToBottom: Double { contentSize.y - containerSize.y - contentOffset.y }
  public var isAtTop: Bool { contentOffset.y <= 1 }
  public var isAtBottom: Bool { distanceToBottom <= 1 }
}
```

- `ScrollPayload` после `target`:

```swift
  /// Pull-to-refresh (решение 5 плана 13): есть ли действие и сколько раз оно закончилось (main снимает спиннер).
  public internal(set) var refreshable = false
  public internal(set) var refreshEpoch: UInt32 = 0
```

- в extension `RenderTree`:

```swift
  /// Геометрия скролла s (решение 5 плана 13).
  public func scrollGeometry(_ s: Int32) -> ScrollGeometry {
    let sp = scroll(s)
    let size = frames[Int(s)].size
    let container = SIMD2(Double(size.x), Double(size.y))
    let c = nodes[Int(s)].firstChild
    if c != RenderTree.none, nodes[Int(c)].kind == .list {
      let l = list(c)
      let y = sp.offset.y + l.lead
      var rows = 0..<0
      if l.heights.count > 0 {
        rows = l.heights.index(at: max(0, y))..<(l.heights.index(at: max(0, y + container.y - 0.001)) + 1)
      }
      return ScrollGeometry(contentOffset: SIMD2(sp.offset.x, y), contentSize: SIMD2(container.x, l.heights.total),
                            containerSize: container, visibleRows: rows)
    }
    return ScrollGeometry(contentOffset: sp.offset, contentSize: SIMD2(Double(sp.contentSize.x), Double(sp.contentSize.y)),
                          containerSize: container, visibleRows: 0..<0)
  }

  public mutating func setScrollRefreshable(_ s: Int32, _ on: Bool) {
    let p = Int(nodes[Int(s)].payload)
    guard scrolls[p].refreshable != on else { return }
    scrolls[p].refreshable = on
    paintGeneration &+= 1
  }

  /// Refresh скролла с id кончился (решение 5 плана 13).
  public mutating func bumpRefreshEpoch(scrollID id: UInt32) {
    guard let s = scrollNode(id: id) else { return }
    let p = Int(nodes[Int(s)].payload)
    scrolls[p].refreshEpoch &+= 1
    paintGeneration &+= 1
  }
```

`Sources/Blink/Tree/FrameSnapshot.swift`: `ScrollInfo` после `target` — `public var refreshable = false`, `public var refreshEpoch: UInt32 = 0` (doc: «pull-to-refresh (решение 5 плана 13)»); `sameGeometry` — `&& refreshable == o.refreshable && refreshEpoch == o.refreshEpoch`; `visitScroll` — `, refreshable: sp.refreshable, refreshEpoch: sp.refreshEpoch`.

`Sources/Blink/View/Lifecycle.swift` — в `SceneHooks`:

```swift
  /// Наблюдатели геометрии скроллов по боксу-владельцу (решение 5 плана 13).
  var watchers: [ObjectIdentifier: ScrollWatcher] = [:]
  /// Действия pull-to-refresh по id скролла.
  var refreshers: [UInt32: @UIActor () async -> Void] = [:]
```

`Sources/Blink/View/ScrollObservers.swift`:

```swift
/// Наблюдатель геометрии одного скролла (решение 5 плана 13): Scene после publish даёт ему геометрию его скролла.
@UIActor protocol ScrollWatcher: AnyObject {
  var watchedScroll: Int32 { get }
  func evaluate(_ g: ScrollGeometry, into hooks: SceneHooks)
}

/// Наблюдатель со стёртым типом значения.
@UIActor class AnyScrollObserver {
  /// Действие на смену значения; nil — не сменилось (или это первое значение — точка отсчёта).
  func evaluate(_ g: ScrollGeometry) -> (@UIActor () -> Void)? { nil }
}

/// `.onScrollGeometryChange` (решение 5 плана 13): of — выжимка из геометрии, action(old, new) — на её смену.
@UIActor final class ScrollObserver<T: Equatable>: AnyScrollObserver {
  var of: @UIActor (ScrollGeometry) -> T
  var action: @UIActor (T, T) -> Void
  var last: T?
  init(of: @escaping @UIActor (ScrollGeometry) -> T, action: @escaping @UIActor (T, T) -> Void) {
    self.of = of; self.action = action
  }
  override func evaluate(_ g: ScrollGeometry) -> (@UIActor () -> Void)? {
    let v = of(g)
    defer { last = v }
    guard let old = last, old != v else { return nil }
    let a = action
    return { a(old, v) }
  }
}

/// Наблюдатель в значении List/ScrollView: создаёт бокс или обновляет замыкания существующего (прошлое значение
/// переживает пересборку).
public struct _ScrollWatch {
  let update: @UIActor (AnyScrollObserver?) -> AnyScrollObserver
}

/// Бокс элемента скролла (List, ScrollView; решение 5 плана 13): наблюдатели геометрии и действие pull-to-refresh,
/// регистрация в SceneHooks; отписывается при удалении элемента.
@UIActor class ScrollBox: ElementBox, ScrollWatcher {
  var scroll: Int32 = RenderTree.none
  var observers: ContiguousArray<AnyScrollObserver> = []
  var refreshID: UInt32 = 0
  weak var hooks: SceneHooks?

  var watchedScroll: Int32 { scroll }

  func evaluate(_ g: ScrollGeometry, into hooks: SceneHooks) {
    var i = 0
    while i < observers.count {
      if let a = observers[i].evaluate(g) { hooks.enqueue(a) }
      i += 1
    }
  }

  /// Настройки скролла s из значения view: наблюдатели по позиции, refresh — в реестр по id скролла, флаг — в payload.
  func configure(_ r: inout Reconciler, scroll s: Int32, watches: [_ScrollWatch], refresh: (@UIActor () async -> Void)?) {
    scroll = s
    hooks = r.hooks
    if !watches.isEmpty || !observers.isEmpty {
      var next = ContiguousArray<AnyScrollObserver>()
      var k = 0
      while k < watches.count {
        next.append(watches[k].update(k < observers.count ? observers[k] : nil))
        k += 1
      }
      observers = next
      r.hooks?.watchers[ObjectIdentifier(self)] = observers.isEmpty ? nil : self
    }
    let id = r.tree.scroll(s).id
    if let refresh {
      r.hooks?.refreshers[id] = refresh
      refreshID = id
    } else if refreshID != 0 {
      r.hooks?.refreshers[refreshID] = nil
      refreshID = 0
    }
    r.tree.setScrollRefreshable(s, refresh != nil)
  }

  override func willFree() {
    hooks?.watchers[ObjectIdentifier(self)] = nil
    if refreshID != 0 { hooks?.refreshers[refreshID] = nil }
  }
}

/// Бокс ScrollView.
final class ScrollViewBox: ScrollBox {}

extension _ScrollWatch {
  static func make<T: Equatable>(_ of: @escaping @UIActor (ScrollGeometry) -> T,
                                 _ action: @escaping @UIActor (T, T) -> Void) -> _ScrollWatch {
    _ScrollWatch { old in
      if let o = old as? ScrollObserver<T> { o.of = of; o.action = action; return o }
      return ScrollObserver(of: of, action: action)
    }
  }
}
```

`Sources/Blink/View/List.swift`:
- `ListBox` наследует `ScrollBox` вместо `ElementBox`;
- поля `List`: `var watches: [_ScrollWatch] = []`, `var refresh: (@UIActor () async -> Void)? = nil`; методы:

```swift
  /// Как `.onScrollGeometryChange(for:of:action:)` у SwiftUI (решение 5 плана 13): of — выжимка из геометрии скролла,
  /// action(old, new) — после commit'а, в котором она сменилась (первое значение — точка отсчёта). Звать прямо на List.
  public func onScrollGeometryChange<T: Equatable>(for _: T.Type, of: @escaping @UIActor (ScrollGeometry) -> T,
                                                   action: @escaping @UIActor (T, T) -> Void) -> List {
    var l = self
    l.watches.append(.make(of, action))
    return l
  }

  /// Pull-to-refresh (как `.refreshable` у SwiftUI, решение 5 плана 13): спиннер UIRefreshControl, пока идёт action.
  public func refreshable(action: @escaping @UIActor () async -> Void) -> List {
    var l = self
    l.refresh = action
    return l
  }
```

- в `reconcileList` после блока `if let c = v.controller { … }`: `box.configure(&self, scroll: scroll, watches: v.watches, refresh: v.refresh)`.

`Sources/Blink/View/ScrollView.swift`: поля `watches`, `refresh` и те же два метода (возвращают `ScrollView`); `_reconcile`: `r.match(Self.self, node: .scroll) { ScrollViewBox() }`, бокс — `unsafeDowncast(r.store.boxes[Int(e)]!, to: ScrollViewBox.self)`, после `r.place(n)` и привязки контроллера — `box.configure(&r, scroll: n, watches: view.watches, refresh: view.refresh)`.

`Sources/Blink/Tree/Scene.swift`:
- в `commit()` после `notifyMirror(published: true)`: `evaluateScrollWatchers()`;
- методы:

```swift
  /// После publish (решение 5 плана 13): наблюдатели считают значения по геометрии своих скроллов; сменилось — действие
  /// в очередь (её разбирает конец commit'а). Без наблюдателей — ничего.
  private func evaluateScrollWatchers() {
    guard !hooks.watchers.isEmpty else { return }
    for w in hooks.watchers.values { w.evaluate(tree.scrollGeometry(w.watchedScroll), into: hooks) }
  }

  /// Main (UIRefreshControl, решение 5 плана 13): пользователь потянул скролл с id.
  public nonisolated func beginRefresh(_ id: UInt32) { Task { @UIActor [self] in _ = startRefresh(id) } }

  /// Действие refresh скролла; по его концу эпоха refresh растёт — host снимает спиннер. nil — действия нет.
  @discardableResult func startRefresh(_ id: UInt32) -> Task<Void, Never>? {
    guard let action = hooks.refreshers[id] else { return nil }
    return Task { @UIActor [self] in
      await action()
      tree.bumpRefreshEpoch(scrollID: id)
      schedule()
    }
  }
```

`Sources/Blink/Render/HostView.swift`:
- `BlinkScrollView`: `var refreshEpoch: UInt32 = 0`;
- `syncScrollViews` в ветке `fresh` — `v.refreshEpoch = info.refreshEpoch`; после блока запроса:

```swift
      // Pull-to-refresh (решение 5 плана 13): спиннер UIKit на UIScrollView зеркала; конец действия — эпоха выросла.
      if info.refreshable, v.refreshControl == nil {
        let rc = UIRefreshControl()
        rc.addTarget(self, action: #selector(refreshTriggered(_:)), for: .valueChanged)
        v.refreshControl = rc
      } else if !info.refreshable, v.refreshControl != nil {
        v.refreshControl = nil
      }
      if info.refreshEpoch != v.refreshEpoch {
        v.refreshEpoch = info.refreshEpoch
        v.refreshControl?.endRefreshing()
      }
```

- метод:

```swift
  @objc private func refreshTriggered(_ rc: UIRefreshControl) {
    guard let v = rc.superview as? BlinkScrollView, let scene else { return }
    scene.beginRefresh(v.id)
  }
```

- [ ] **Step 4: Run tests**

Run: `TEST`, `TEST-IOS`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/ScrollObservers.swift Sources/Blink/View/Lifecycle.swift Sources/Blink/Tree/Scroll.swift Sources/Blink/Tree/FrameSnapshot.swift Sources/Blink/Tree/Scene.swift Sources/Blink/View/List.swift Sources/Blink/View/ScrollView.swift Sources/Blink/Render/HostView.swift Tests/BlinkTests/ScrollGeometryTests.swift Tests/BlinkTests/HostScrollTests.swift
git commit -m "feat: onScrollGeometryChange и pull-to-refresh у List/ScrollView" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

---

### Task 6: Демо-чат, бенчмарк, спек

**Files:**
- Modify: `Sources/Blink/View/Modifiers.swift`, `Demo/Sources/AppDelegate.swift`, `docs/superpowers/specs/2026-09-18-blink-architecture-design.md`
- Create: `Demo/Sources/ChatDemo.swift`, `Demo/Maestro/chat.yaml`, `Tests/BlinkBenchmarks/ChatBenchmark.swift`
- Test: `Tests/BlinkTests/EffectsTests.swift` (модификатор фона)

**Interfaces:**
- Consumes: Task 1–5 — `onAppear`, `defaultScrollAnchor`, `scrollController`, `onScrollGeometryChange`, `ScrollController.scrollTo(edge:)`; `TextFieldIsland`-подход демо `form`; `.background(Material)`.
- Produces: `View.background(_ color: RGBA, cornerRadius:)`; сцена `chat` (`-BlinkScene chat`); бенчмарк `chat 1k`.

- [ ] **Step 1: Background colour modifier (TDD)**

`Tests/BlinkTests/EffectsTests.swift` — добавить:

```swift
@Test @UIActor func colorBackgroundHugsItsContent() {
  let snap = snapshot(Rectangle(fill: .clear).frame(width: 60, height: 30).background(.white, cornerRadius: 8))
  #expect(snap.ops.map(\.kind) == [.rect] && snap.ops[0].frame.size == SIMD2(60, 30))
  #expect(snap.paint[Int(snap.ops[0].paint)].fill == .white && snap.paint[Int(snap.ops[0].paint)].radii == SIMD4(repeating: 8))
}
```

Run: `TEST` — FAIL (нет `background(_:cornerRadius:)` с RGBA). `Sources/Blink/View/Modifiers.swift` — в `extension View` рядом с материалом:

```swift
  /// Заливка под содержимым по его рамке (как `.background(color, in: RoundedRectangle(cornerRadius:))` у SwiftUI):
  /// пузырь по тексту, плашка по кнопке. Решение 6 плана 13.
  public func background(_ color: RGBA, cornerRadius: Float = 0) -> _GroupModifier<Self> {
    .init(paint: PaintProps(fill: color, radii: SIMD4(repeating: cornerRadius)), content: self)
  }
```

Run: `TEST` — PASS.

- [ ] **Step 2: Benchmark**

`Tests/BlinkBenchmarks/ChatBenchmark.swift`:

```swift
import XCTest
@testable import Blink

private struct Line: View, Equatable {
  let id: Int
  var body: some View { Rectangle(fill: .white).frame(height: id % 2 == 0 ? 30 : 50) }
}

private struct Chat: View {
  var ids: [Int]
  var body: some View { List(ids, id: \.self, estimatedRowHeight: 40) { Line(id: $0) }.defaultScrollAnchor(.bottom) }
}

final class ChatBenchmark: XCTestCase {
  /// Подпроект 13: лента на 1000+ сообщений, прижатая к низу — commit дописки одного и подгрузки 40 сверху.
  func testChatAppendAndPrepend() async {
    let (append, prepend) = await Task { @UIActor () -> (Double, Double) in
      func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
      let s = Scene(viewport: SIMD2(393, 852))
      var ids = Array(0..<1000)
      s.setContent(Chat(ids: ids))
      for _ in 0..<6 { s.commit() }
      var a: [Double] = [], p: [Double] = []
      var next = 1000, first = 0
      for _ in 0..<21 {
        ids.append(next); next += 1
        let t0 = ContinuousClock.now
        s.setContent(Chat(ids: ids)); s.commit()
        a.append(seconds(ContinuousClock.now - t0))
        first -= 40
        ids.insert(contentsOf: first..<first + 40, at: 0)
        let t1 = ContinuousClock.now
        s.setContent(Chat(ids: ids)); s.commit()
        p.append(seconds(ContinuousClock.now - t1))
      }
      return (a.sorted()[10], p.sorted()[10])
    }.value
    print("chat 1k: append commit median \(append * 1000) ms, prepend 40 median \(prepend * 1000) ms")
    #if os(iOS) && !targetEnvironment(simulator)
    XCTAssertLessThan(append, 0.004, "chat 1k: append commit > 4 ms")
    XCTAssertLessThan(prepend, 0.004, "chat 1k: prepend commit > 4 ms")
    #endif
  }
}
```

Run: `BENCH`. Expected: `chat 1k: append commit median … ms, prepend 40 median … ms` напечатан; прежние бенчмарки зелёные и их allocs-строки — 0, как были.

- [ ] **Step 3: Demo scene `chat`**

`Demo/Sources/ChatDemo.swift`:

```swift
import UIKit
import Blink

struct ChatMessage: Identifiable, Equatable, Sendable {
  let id: Int
  let text: String
  let outgoing: Bool
}

/// Пузырь по тексту: исходящие справа синие, входящие слева серые, ширина — до 280.
struct Bubble: View, Equatable {
  let message: ChatMessage
  var body: some View {
    HStack(spacing: 0) {
      if message.outgoing { Spacer() }
      Text(message.text)
        .padding(Insets(top: 8, leading: 12, bottom: 8, trailing: 12))
        .background(message.outgoing ? RGBA(r: 0.23, g: 0.48, b: 0.96) : RGBA(r: 0.22, g: 0.22, b: 0.26), cornerRadius: 18)
        .frame(maxWidth: 280)
      if !message.outgoing { Spacer() }
    }
    .padding(Insets(top: 3, leading: 10, bottom: 3, trailing: 10))
  }
}

/// Поле композера: как TextFieldIsland демо `form`, но пустое значение (после отправки) стирает и набираемый текст.
struct ChatFieldIsland: UIViewRepresentable {
  let text: String
  let onChange: @UIActor (String) -> Void

  @MainActor func makeUIView() -> BlinkTextField {
    let f = BlinkTextField()
    f.borderStyle = .roundedRect
    f.autocorrectionType = .no
    f.addAction(UIAction { [weak f] _ in
      guard let f, let change = f.onChange else { return }
      let t = f.text ?? ""
      Task { @UIActor in change(t) }
    }, for: .editingChanged)
    return f
  }

  @MainActor func updateUIView(_ f: BlinkTextField) {
    f.onChange = onChange
    f.placeholder = "Сообщение"
    f.accessibilityIdentifier = "chat-field"
    if f.text != text, !f.isFirstResponder || text.isEmpty { f.text = text }
  }
}

/// Лента чата (план 13): прижата к низу; первая строка появилась — подгрузка 40 старых сверху (видимое не прыгает);
/// входящие каждые 4 с (у низа — видны сразу, выше — лента стоит); «↓» — когда не у низа; композер с материалом.
struct ChatScreen: View {
  @State private var messages = ChatScreen.history(from: 1000, count: 60)
  @State private var oldest = 1000
  @State private var loading = false
  @State private var draft = ""
  @State private var atBottom = true
  @State private var scroller = ScrollController()
  @State private var next = 100_000
  @State private var feeding = false

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      VStack(spacing: 0) {
        Rectangle(fill: RGBA(r: 0.12, g: 0.12, b: 0.16)).frame(height: 150)   // под оверлеем
        List(messages, estimatedRowHeight: 44) { m in
          Bubble(message: m).onAppear { if m.id == oldest { loadOlder() } }
        }
        .defaultScrollAnchor(.bottom)
        .scrollController(scroller)
        .onScrollGeometryChange(for: Bool.self, of: { $0.distanceToBottom < 40 }) { _, v in atBottom = v }
        composer
      }
      if !atBottom {
        ZStack { Text("↓").font(Font(size: 20, weight: 700)) }
          .frame(width: 44, height: 44)
          .background(RGBA(r: 0.3, g: 0.3, b: 0.35), cornerRadius: 22)
          .onTapGesture { scroller.scrollTo(edge: .bottom) }
          .padding(Insets(bottom: 100, trailing: 16))
      }
    }
    .foregroundColor(RGBA(r: 0.95, g: 0.95, b: 0.97))
    .onAppear { startFeed() }
  }

  private var composer: some View {
    HStack(spacing: 10) {
      ChatFieldIsland(text: draft) { draft = $0 }.frame(height: 36).flexGrow(1)
      ZStack { Text("↑").font(Font(size: 18, weight: 700)) }
        .frame(width: 36, height: 36)
        .background(RGBA(r: 0.23, g: 0.48, b: 0.96), cornerRadius: 18)
        .onTapGesture { send() }
        .accessibilityLabel("Отправить")
    }
    .padding(Insets(top: 10, leading: 12, bottom: 34, trailing: 12))
    .background(Material(radius: 20, tint: RGBA(r: 0.1, g: 0.1, b: 0.12, a: 0.6)))
  }

  private func send() {
    let t = draft.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { return }
    messages.append(ChatMessage(id: next, text: t, outgoing: true))
    next += 1
    draft = ""
    scroller.scrollTo(edge: .bottom, animated: false)   // сразу к низу и прижатие: новое сообщение встанет внизу
  }

  private func loadOlder() {
    guard !loading, oldest > 0 else { return }
    loading = true
    Task { @UIActor in
      try? await Task.sleep(for: .milliseconds(300))
      let count = min(40, oldest)
      messages.insert(contentsOf: ChatScreen.history(from: oldest - count, count: count), at: 0)
      oldest -= count
      loading = false
    }
  }

  private func startFeed() {
    guard !feeding else { return }
    feeding = true
    Task { @UIActor in
      while true {
        try? await Task.sleep(for: .seconds(4))
        messages.append(ChatMessage(id: next, text: ChatScreen.text(next), outgoing: false))
        next += 1
      }
    }
  }

  nonisolated static func history(from start: Int, count: Int) -> [ChatMessage] {
    (start..<start + count).map { ChatMessage(id: $0, text: text($0), outgoing: $0 % 3 == 0) }
  }

  nonisolated static func text(_ i: Int) -> String {
    let phrases = ["Привет!", "Как дела?", "Смотри, что нашёл: длинное сообщение, чтобы строка переносилась и высота пузыря расходилась с оценкой",
                   "Ок", "Давай вечером созвонимся, обсудим план на выходные и список покупок", "👍"]
    return "\(phrases[i % phrases.count]) · \(i)"
  }
}

/// Сцена статична: commit'ы — от ввода, прокрутки, подгрузки и входящих.
@UIActor final class ChatDemo {
  nonisolated let scene: Scene
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  func start() {
    guard !started else { return }
    started = true
    scene.setContent(ChatScreen())
  }

  func stop() {}
}
```

`Demo/Sources/AppDelegate.swift` — сцена `chat` по образцу `effects`/`transitions` (Mode — `case … effects, chat, stress`; экземпляр `ChatDemo(viewport: SIMD2(393, 852))`; везде, где перечислены сцены: остановка, синхронизация viewport'а, `attachScene` (start и `attach(scene:)`), `refreshOverlay` (подпись `chat`), doc-комментарий `attachScene` — список сцен с вводом).

`Demo/Maestro/chat.yaml`:

```yaml
# Сцена chat (подпроект 13): отправка, прокрутка вверх (подгрузка старых без прыжка), «↓» к низу.
# Запуск: MAESTRO chat chat.yaml
appId: dev.blink.BlinkDemo
---
- extendedWaitUntil:
    visible: "Отправить"
    timeout: 10000
- takeScreenshot: chat-initial
- tapOn:
    id: "chat-field"
- inputText: "Привет из Maestro"
- tapOn: "Отправить"
- assertVisible: "Привет из Maestro"
- takeScreenshot: chat-sent
- swipe:
    start: 50%, 35%
    end: 50%, 80%
- swipe:
    start: 50%, 35%
    end: 50%, 80%
- extendedWaitUntil:
    visible: "↓"
    timeout: 5000
- takeScreenshot: chat-scrolled
- tapOn: "↓"
- extendedWaitUntil:
    visible: "Привет из Maestro"
    timeout: 5000
- takeScreenshot: chat-bottom
```

Run: `DEMO`; `MAESTRO chat chat.yaml`; `MAESTRO list list-a11y.yaml`. Expected: BUILD SUCCEEDED; флоу зелёные. Прочитать PNG и описать (на симуляторе текст и картинки не рисуются — нет bindless; видны пузыри-плашки, композер, «↓»).

- [ ] **Step 4: Spec**

`docs/superpowers/specs/2026-09-18-blink-architecture-design.md` §7 — после абзаца про `List` дописать: «Лента чата (план 13): высоты строк List едут за id строк; строка-origin — ноль координат UIScrollView, строки выше неё — в отступе `contentInset.top`, так что подгрузка сверху не двигает смещение. Видимая часть держится за якорь (строка под верхом и сдвиг в ней) или за край (`.defaultScrollAnchor(.bottom)` — прижатие к низу); после layout смещение доводится до якоря накопленной поправкой `shift` в snapshot'е: render thread и UIActor прибавляют к смещению main'а то, что он ещё не применил, main применяет разницу. Программная прокрутка — `ScrollController`; наблюдение — `.onScrollGeometryChange`; `.onAppear/.onDisappear`, `.refreshable`.»

- [ ] **Step 5: Commit**

```bash
git add Sources/Blink/View/Modifiers.swift Tests/BlinkTests/EffectsTests.swift Tests/BlinkBenchmarks/ChatBenchmark.swift Demo/Sources/ChatDemo.swift Demo/Sources/AppDelegate.swift Demo/Maestro/chat.yaml docs/superpowers/specs/2026-09-18-blink-architecture-design.md
git commit -m "feat: демо-чат (лента прижата к низу, подгрузка, «↓»), бенчмарк chat 1k, фон цветом, спек §7" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"
```

## Приёмка

1. `TEST`, `TEST-IOS`, `BENCH` зелёные; `chat 1k: append … prepend 40 …` напечатан; прежние бенчмарки и их нулевые allocs — как были.
2. `DEMO` собирается; Maestro `chat`, `list-a11y` зелёные; скриншоты описаны.
3. На устройстве (шаг пользователя, в конце): `chat` — открывается внизу; прокрутка вверх подгружает старые без прыжка; входящие у низа видны сразу, выше — лента стоит; «↓» возвращает к низу; отправка — сообщение внизу; клавиатура поднимает композер, последнее сообщение видно; 120 fps.
