# Blink: архитектура декларативного UI-фреймворка на Metal

Дата: 2026-09-18. Статус: утверждён, ждёт планов по подпроектам.

## 1. Цель и ограничения

Blink — декларативный UI-фреймворк для iOS 18+, который держит 120 fps независимо
от сложности интерфейса и частоты его изменений. Главный принцип, взятый у
AsyncDisplayKit: main thread не считает ничего. В отличие от Texture, Blink не
использует CALayer-дерево, а рисует всю сцену сам через один `CAMetalLayer`.

Бюджет кадра при 120 Hz — 8.33 мс. Целевые бюджеты по потокам (iPhone 15 Pro):

| Поток | Бюджет |
|---|---|
| UIActor (build + layout + snapshot) | ≤ 4 мс |
| Render (encode + present) | ≤ 3 мс |
| Main (input + UIKit) | ≤ 1 мс |

Ограничения:

- Только iOS 18+, Swift 6, strict concurrency. Metal 3, `CAMetalDisplayLink`.
- Публичный API в стиле SwiftUI: `struct View { var body }` + result builders.
- Системные вещи (ввод текста, видео, web) — UIKit-острова поверх Metal.
- Accelerate используется только там, где честно помогает: vImage для
  premultiply, конверсии форматов и ресайза картинок.

Что отложено во v2: интерфейс macOS, инкрементальные GPU-буферы, полный
Environment, параллельный layout и shaping; расписания `TimelineView`, кроме
`.animation` (`.periodic`, `.everyMinute`, `.explicit`), и `context.cadence`; сон цикла при видео на паузе (KVO
`timeControlStatus`) и адаптивная частота display link'а (§3.1).
Rounded clip — сделан аналитически (SDF, план 11), не отложен. Opacity-группы,
blur и материал подложки — сделаны слоями кадра (offscreen-текстуры, план 12).
Нативный ввод iOS реализован библиотечными UIKit-островами по плану 25 (см. §11.3).

## 2. Правило чистоты

Все вычислительные стадии — чистые функции на уровне сигнатуры: тот же вход
даёт тот же выход, без скрытого состояния, без побочных эффектов. Мутация на
месте разрешена через `inout`, потому что снаружи она неотличима от возврата
нового значения, а копий не создаёт. Это «functional core, imperative shell».

Чистые: reconciliation `(ElementStore, View) -> ElementStore`, layout
`(inout RenderTree, BoxConstraints)`, animation tick `(AnimationTable, time)`,
сборка `FrameSnapshot`, батчинг, hit-test.

Побочные эффекты только на краях: Metal encode/present, UIKit, чтение времени,
чтение scroll offset, загрузка текстур.

Где чистоту не берём, потому что она вредит перфу: персистентные структуры
данных вместо `inout` (лишние копии), замыкания и экзистенциалы на горячем пути
(аллокации и косвенные вызовы).

Следствия: детерминированный replay-тест (запись входов, прогон кадров,
сравнение snapshot'ов), параллелизм layout и shaping без блокировок во v2.

## 3. Потоки и pipeline

Три потока, у каждого своё владение данными.

**Main thread.** Только UIKit: host `UIView` с `CAMetalLayer`, скрытые
`UIScrollView` (по одному на scroll-узел), `UIGestureRecognizer`ы, UIKit-острова,
accessibility-зеркало. Пересылает события в UIActor и позиционирует острова.

**UIActor.** Глобальный актор с кастомным executor на одном выделенном треде,
QoS `userInteractive`, дополнительно time-constraint policy. Владеет
`ElementStore`, `RenderTree`, `AnimationTable`, кэшем текста. За кадр:

1. Применить накопленные state-изменения (коалесцированы в одну транзакцию).
2. Rebuild dirty поддеревьев Element tree → патчи в RenderTree.
3. Layout dirty поддеревьев.
4. Tick анимаций (пишет в paint/layout-массивы).
5. Собрать `FrameSnapshot` с viewport culling.

**Render thread.** Тред `CAMetalDisplayLink`. Берёт последний `FrameSnapshot`,
читает актуальные scroll offsets, собирает instance-буферы, кодирует один
command buffer, present. Тройная буферизация через семафор, `maximumDrawableCount
= 3`, `presentsWithTransaction = false`, `preferredFrameRateRange` 80…120.

`FrameSnapshot` — struct с массивами (nodes, frames, transforms, paint,
порядок отрисовки, scroll-узлы). Copy-on-write: передача в render thread это
retain нескольких буферов. Render thread никогда не трогает дерево, UIActor
никогда не трогает Metal.

Если UIActor не успел к кадру, render thread рисует предыдущий snapshot с новым
scroll offset. Пропуск layout не роняет fps скролла. Если snapshot и offsets не
изменились, кадр не рисуется вообще, а после 4 таких колбэков display link засыпает (§3.1).

**Замыкание за `Mutex` (план 21, задача 11a).** `Mutex<Value>.withLock` отдаёт телу `inout Value`, а `Value` —
генерик. Если `Value` — функциональный тип (`(@Sendable () -> Void)?`), чтение `withLock { $0 }` переводит хранимое
замыкание в конкретную абстракцию и обратно и ЗАПИСЫВАЕТ в замок обёрнутым ещё в пару thunk'ов: вызов после n чтений
стоит 2n лишних кадров стека. Наблюдатель зеркала (`Scene.mirrorObserver`) читался на каждом кадре прокрутки ленты — за
2–3 минуты тред UIActor (стек 512 КБ) падал с переполнением. Правило: замыкание за замком — поле структуры
(`struct MirrorObserver { var call }`, `struct FrameHook { var call }` в `SnapshotSource`); запись — `withLock {
$0.call = f }`, чтение — `withLock { $0 }.call` (структура с полем конкретной абстракции проходит `inout` без
перевода; 0 аллокаций на чтение, а `withLock { $0.call }` — thunk на каждое чтение через генерик `Result`). Тесты —
глубина вызова не растёт за 1000 чтений (`frameHookCallDepthDoesNotGrowWithFrames`,
`mirrorObserverCallDepthDoesNotGrowWithPublishes`).

### 3.1. Сон цикла и счётчики кадров (план 23)

**Покой.** Колбэк display link'а пустой, если кадр не строился (`nextFrame` → false), источник в покое
(`FrameSource.isIdle`: у `SnapshotSource` — анимаций нет, в прошлом DisplayList нет видео и тикающих картинок: GIF,
проявление) и декода в полёте нет (`ImageStore.isDecoding`: сначала очередь, потом inbox — воркер кладёт итог в inbox
раньше, чем уходит из очереди). После 4 пустых колбэков подряд render thread ставит `link.isPaused = true`. Чужой
`FrameSource` по умолчанию не в покое (`isIdle` false) — он не спит, как и раньше.

**Будильник.** `FrameLoop.wake()` — с любого потока, после публикации изменения. Будят: `SnapshotSource.publish`,
включение анимаций (`setAnimating` false → true), запись `ScrollOffsets`, поменявшая таблицу (смещение, фаза, удаление —
с main без UIActor), новый scale (`setContentsScale`) и размер drawable (`layoutSubviews`) — сами они кадр не строят,
перерисовку даёт publish commit'а с новым viewport'ом; новый цикл (attach) стартует бодрым, а в фоне — сразу спит. Источник получает будильник в `start()` (`FrameSource.onWake`; слот за `Mutex` — поле структуры, как
хук кадра; `ScrollOffsets` получает тот же). Слот один: новый цикл забирает его у прежнего, остановленный будильники
игнорирует. Декод будильника не ставит: пока он в полёте, цикл не засыпает, а номер кадра, от которого считается
свежесть запроса, растёт только на построенных кадрах.

**Пробуждение не теряется** (`LinkNap`). Будящий: seqCst-инкремент счётчика пробуждений, потом seqCst-чтение `asleep`.
Render thread: счётчик — в начале колбэка, потом состояние (nextFrame, покой); решив спать — `asleep = true` и
перечитывание счётчика (оба seqCst). Пара Деккера: хотя бы одна сторона видит запись другой. Счётчик сдвинулся — паузы
нет; будящий увидел сон — ставит снятие паузы блоком в run loop render thread'а (`CFRunLoopPerformBlock` +
`CFRunLoopWakeUp`), и блок выполнится после текущего колбэка. Инкремент, попавший в чтение в начале колбэка, делает
изменение видимым этому колбэку (release/acquire). Паузу ставит и снимает только render thread. На симуляторе
(60 Гц) измеренная задержка от смены `@State` до отправки кадра на GPU — 13 мс, как у бодрого цикла.
Это не измерение момента появления пикселей на физическом экране.

**Фон.** Host на `didEnterBackground` (и attach, когда приложение уже в фоне) зовёт `suspend()`: колбэк, заставший
флаг, ставит паузу и кадр не строит, будильники не будят. `suspend()` — барьер: кадр уходит на GPU только под замком
`LinkNap.submit`, где флаг перечитывается, и `suspend()` берёт этот замок, так что после возврата ни один кадр на GPU не
уйдёт (кадр, который отдают, дожидается — не дольше его записи). Кадр, собранный, но не отданный из-за барьера, на
возврате показывается заново: `FrameSource.nextFrame`, вернувший false, `frame` не трогает. `willEnterForeground` →
`resume()`: снятие паузы и кадр со всем, что сцена опубликовала за фон. Только для цикла, прицепленного этим host'ом.

**Счётчики `FrameStats`** — монотонные, окно fps их не режет: `callbackCount` (все колбэки, и пустые), `presentedCount`
(отправки после `cb.commit`, не подтверждения показа), `missedCount` (хук кадра заказал commit под время t,
а к следующему колбэку commit под t не отметился — UIActor не успел). `fps` — скользящая частота отправок.
При `FrameLoop.measuresPresentation` в SDK устройства существующий drawable callback считает `displayedCount`
(ненулевые native-подтверждения), `lateCount` (подтверждён позже target больше чем на полпериода) и
`unconfirmedCount` (timestamp равен нулю). `lastDisplayedTime` — максимум подтверждённых timestamps.
Нулевой timestamp не доказывает потерю, опоздание или отсутствие изображения: на iPad с iOS 26.6.1 снимок подтвердил
единственный изменённый кадр, а native-счётчик оставался нулевым и после захвата. Счётчик подтверждений может
быть неполным; общий count/last timestamp не устанавливает идентичность конкретного свежего кадра.

Стадии `.gpu` (время command buffer'а на GPU) и `.hop` (vsync → начало vsync-commit'а на UIActor).
`TimelineCadenceBenchmark` проверяет `idle wakeups` (колбэки за 1 с покоя; симулятор: 61 → 0), submission latency
(смена `@State` → отправка; ≤ 2 периода maximumFramesPerSecond), отправки при scroll/decode/animation/foreground
и непрерывный native-подтверждённый cadence `TimelineView` после сна. Фактическая задержка показа редкого кадра
остаётся отдельной непроверенной аппаратной целью; поздний screenshot её не измеряет. Доказательства и оставшиеся
120 Гц / iPhone-бюджеты — в [текущем плане](../plans/2026-10-01-parity-performance.md).

ponytail: видео в DisplayList держит цикл бодрым и на паузе плеера; активная `TimelineView` с `minimumInterval` — тоже
(колбэки на каждом vsync, UIActor будится по сроку). Отложено: KVO `timeControlStatus` плеера и адаптивная частота
(`preferredFrameRateRange` по сроку следующего кадра).

## 4. RenderTree: модель данных

SoA-массивы структур, никаких классов на ноду:

```swift
struct RenderTree {
  var nodes: ContiguousArray<Node>          // kind, parent, firstChild, nextSibling, flags
  var layout: ContiguousArray<LayoutProps>  // padding, size constraints, flex
  var paint: ContiguousArray<PaintProps>    // fill, corner radii, border, shadow, opacity
  var frames: ContiguousArray<CGRect>       // результат layout
  var transforms: ContiguousArray<simd_float3x3>
  var freeList: ContiguousArray<Int32>
}
```

Индексы `Int32`. Дети — связный список по индексам (`firstChild`/`nextSibling`).
Удаление — пометка во free list, компактификация лениво.

Dirty flags на ноде: `needsBuild`, `needsLayout`, `needsPaint`,
`hasDirtyDescendant`. Пометка распространяется вверх до корня, обход dirty
поддеревьев O(dirty).

Горячие циклы работают через `withUnsafeMutableBufferPointer`: без bounds
check и без проверок уникальности COW. Все рабочие массивы переиспользуются
между кадрами (`removeAll(keepingCapacity:)`). Бенчмарк проверяет «0 malloc
за кадр» на статичной сцене.

## 5. Layout

Модель Flutter: один проход сверху вниз, `layout(constraints) -> size`.
Родитель передаёт `BoxConstraints` (min/max по ширине и высоте), ребёнок
возвращает размер, родитель раскладывает. Двухпроходных решателей нет.

Контейнеры v1: `HStack`, `VStack` (flex: `spacing`, `alignment`, `flexGrow`),
`ZStack`, `Padding`, `Frame` (fixed/min/max), `Spacer`. Leaf-ноды с intrinsic
size: `Text`, `Image`, `Rect`, `Island`.

Кэш: нода хранит последние constraints и результат. Constraints не изменились и
нода не dirty → поддерево пропускается. Скролл и локальные обновления стоят
O(изменённого).

Layout — чистая функция над `RenderTree` без Metal, тестируется unit-тестами.

`.frame` как у SwiftUI (план 16): `LayoutProps.frameFlags` — по одному биту на заданную границу (min/max по каждой
оси). `.frame(width:height:alignment:)` ставит min и max заданной оси; `.frame(minWidth:maxWidth:minHeight:maxHeight:
alignment:)` — только переданные (`nil` — граница не задана, ось ведёт себя по-старому, constraints насквозь).
По оси с флагом: предложение — `c.max`, если конечно, иначе неограничено; ребёнок получает `[0, clamp(предложение,
min, max)]` (SwiftUI предлагает, не навязывает: минимум ребёнка — 0, даже если у рамки задан свой min); размер самой
рамки — `clamp(предложение, minSpecified ? min : ребёнок, maxSpecified ? max : ребёнок)` (при `min > max` побеждает
`min`), затем `c.constrain`; ребёнок внутри рамки — по `alignment` (по умолчанию `.center`, как у SwiftUI).
`maxWidth: .infinity` — вся предложенная ширина; в main-оси стека без собственного `flexGrow` рамка с ней ведёт себя
как flex 1 (делит свободное место, как у SwiftUI), поскольку предложение стека там равно свободному месту. RTL —
`alignment` зеркалится общим `mirrorChildren`, как раньше. На неограниченной оси (main-ось стека в контенте скролла)
рамка, чей заданный `min` шире ответа ребёнка, раскладывает ребёнка ещё раз с предложением своего размера
(`[0, размер рамки]`): жадный ребёнок (прямоугольник, картинка, остров, скролл) занимает `min`, как у SwiftUI, а не 0;
обнимающий остаётся своего размера и встаёт по `alignment`.

Сквозной `flexGrow` (план 16): эффективный flexGrow ребёнка стека `RenderTree.effectiveFlexGrow(_:)` — свой, если
задан, иначе flexGrow единственного живого ребёнка обёртки-модификатора без своего эффекта на flex (`.zstack` с одним
живым ребёнком, `.padding`, `.frame` без флагов границ, а в стеке — и `.frame` с флагами только поперёк его main-оси
без своих границ по ней: `.frame(maxWidth: .infinity).frame(height: 44)` и `.flexGrow(1).frame(height: 44)` в `HStack`
делят место, как у SwiftUI) — рекурсивно вглубь, без аллокаций. Стек читает через него,
а не через `layoutProps.flexGrow` напрямую: `.flexGrow(1).opacity(x)` эквивалентно `.opacity(x).flexGrow(1)`, и для
`Text`, и для острова. `ZStack`-обёртка (`.background`, `.opacity`) сквозь флаговую рамку не смотрит: доля стека
доходит до рамки, но обнимающий flex-`Text` под ней остаётся своей ширины. Внутри неограниченной по главной оси раскладки (контент скролла) flex не действует — ребёнок
меряется по себе, там нечего делить.

Разрыв с SwiftUI (план 16): `.frame` больше предложения родителя зажимается его constraints — выступ центрирует
внутренняя рамка, `alignment` внешней его не ставит.

Safe area сцены (план 14): host отдаёт физические вставки (`Scene.setSafeArea`, как клавиатуру); корень
раскладывается в `viewport − safe area`, низ — `max(safe.bottom, keyboardInset)`, origin корня — `(safe.leading,
safe.top)`. `.ignoresSafeArea(regions:edges:)` — `.padding`-нода с записью в side-массиве; отдельный проход
`settleSafeArea` после layout берёт свежую рамку ноды в сцене и на каждом крае, которого она касается (±0.5 pt),
ставит отрицательный отступ на глубину safe area (гибкое содержимое растёт, фиксированное — снаружи `.frame`).
Расширяется ребёнок: модификаторы после `.ignoresSafeArea()` (жест, `.contentShape()`, `.onGeometryChange`) видят
прежний слот — их ставят внутрь.
`.safeAreaInset(edge:)` — бар (следующий живой сосед) поверх содержимого в `ZStack`: его высота уходит в
`margins` вертикальных скроллов содержимого, касающихся края (без скроллов — отступ обёртке). Отступ сменился —
ещё проход layout в том же commit'е, до 4 проходов (было 3, из-за окон `List`).

### 5.1. Соотношение сторон, приоритет, накладка, поперечная ось скролла (план 21)

- **`.aspectRatio(_ ratio: Float, contentMode: ContentMode = .fit)`** (ratio = ширина / высота) — `.frame`-нода с флагом
  `FrameFlag.aspectFit`/`aspectFill` (16/32) и `LayoutProps.aspectRatio` (stride `LayoutProps` 56 → 64). `layoutAspect`:
  предложение p = `c.max`; обе оси ограничены — наибольший вписанный (`.fit`) или наименьший покрывающий (`.fill`)
  прямоугольник с этим соотношением; одна неограничена (строка `List`) — из ограниченной; обе неограничены или ratio не
  конечное положительное — ребёнок как есть. Ребёнок получает [0, p], нода — его размер, зажатый в c, ребёнок по центру
  (`.fill` выступает поровну, резать — `.clipped()`). Для flex стека рамка соотношения непрозрачна — она меряет себя
  сама.
- **`.layoutPriority(_ p: Double)`** — `.frame`-обёртка без флагов с `LayoutProps.layoutPriority`, flex и приоритет
  смотрят сквозь обёртки с одним ребёнком. Холодный путь `shrinkByPriority` — только если ограниченный стек переполнен
  после первого прохода и кто-то задал приоритет: уровни сверху вниз берут остаток — уровень, который помещается,
  остаётся своего размера; который нет — перемеряется равными долями остатка (неиспользованная доля переходит
  следующему), нижние получают, что осталось (вплоть до 0, `Text` усекается «…»). Стек без приоритетов раскладывается
  как раньше.
- **`.overlay(alignment:content:)` / `.background(alignment:content:)`** — `.zstack` с флагом
  `FrameFlag.overlay`/`background` (64/128), дети `[база, накладки…]` / `[подложки…, база]`. `layoutOverlay`: база — как
  единственный ребёнок `ZStack`, нода — размер базы, зажатый в c; накладки получают [0, размер базы] и выравниваются в
  её рамке. Flex и приоритет доходят до базы сквозь обёртку. Анимированный `setLayout` копирует `aspectRatio` и
  `layoutPriority` сразу (не анимируются).
- **Поперечная ось скролла (задача 11b).** `layoutScroll` меряет контент с `max = c.max` (главная ось — ∞): по
  ограниченной поперечной оси это прежний `c.biggest`, по неограниченной (горизонтальный `ScrollView` в строке
  вертикального `List`) контент получает ∞, а нода — `c.constrain(content)` по этой оси, как у SwiftUI. Раньше там
  было `c.min` — высота 0. `List` в горизонтальном контексте остаётся шириной `c.min.x` (ponytail — тест не пинит).
- **Демо.** Слот медиа поста — `.aspectRatio(1 / hr)` с hr в [1/1.91, 16/9]; имя автора — `.layoutPriority(1)`, бейдж
  усекается первым; счётчик «N / M» и кнопка звука — `.overlay(alignment:)`; лента сторис — горизонтальный `ScrollView`
  в строке `List`, высота — по содержимому.

## 6. Рендер-примитивы и батчинг

Три типа инстансов:

- **Rect**: bounds, 4 радиуса, fill (цвет или линейный градиент), border,
  shadow. Fragment shader считает SDF rounded rect, антиалиасинг без MSAA.
- **Textured quad**: bounds, texture slot, uv, tint. Картинки и глифы. Бит 31 `slot` — `transposeUV` (поворот
  дорожки видео на 90°/270°, план 17), шейдер его маскирует. Payload картинки (`ImagePayload`): бит 31 — fit, 30 —
  анимированная, 29 — видео, 28 — fill, 27 — шаблон, 26 — проявление (план 21, §10.2); `ImageID ≤ 2^26 − 1` (потолок
  держат `ImageRegistry` и `VideoRegistry`).
- **Clip push/pop**: scissor для axis-aligned прямоугольников; скруглённый/повёрнутый clip —
  аналитическая форма (SDF) в инстансе, план 11.

Порядок отрисовки: непрозрачные rect сначала, front-to-back, с depth write
(Apple TBDR отбрасывает скрытые фрагменты до fragment shader). Затем
прозрачное в painter's order. Батч рвётся при смене текстуры или scissor.
Глифы в одном атласе, картинки в argument buffer с массивом текстур, типичный
кадр — 1…5 draw call'ов.

Instance-буфер собирается целиком каждый кадр в ring из 3 `MTLBuffer` (shared
storage). Ceiling: ~50k примитивов на кадр. Инкрементальные обновления по
dirty-диапазонам и half-float instance data — во v2, по замеру.

Opacity — умножение альфы на примитив (как у SwiftUI без `compositingGroup`);
честная — `.compositingGroup()`: поддерево рисуется в свою текстуру (слой
кадра), opacity применяется к композиту. Слои кадра (план 12) — группы
(`compositingGroup`, `blur`) и подложки (материал): текстура на экранную рамку
содержимого по целым пикселям, проходы по сегментам между захватами подложек,
дети раньше родителя; размытие — уменьшение вдвое и раздельный Гаусс.

Фигуры и модификаторы (план 17). `.shadow`/`.border`/`.background(_: LinearGradient)` — те же группы-обёртки
`PaintProps`: `.shadow` сливается в предшествующую заливку/рамку той же ноды (радиусы и hit-test — общие), кроме
группы-исключения (`compositingGroup`/`blur > 0`/материал) — там тень остаётся на своей обёртке снаружи, иначе она
размылась бы или скомпозитилась вместе с содержимым. `Circle`/`Capsule`/`RoundedRectangle` — те же `.rect`-листья, что
`Rectangle`, с модификаторами `.fill`/`.stroke`/`.strokeBorder`: `stroke` — по центру контура, как у SwiftUI (paint-рамка
и радиусы для culling раздуты на `lineWidth/2`, hit-test — по рамке ноды); `strokeBorder` — линия целиком внутри рамки.
`.fill(a).stroke(b)` — заливка под обводкой, один инстанс (как у SwiftUI iOS 17); угловая обводка и линейная заливка
делят `fill2`/`gradientAxis` — побеждает обводка, заливка остаётся первым цветом. `.stroke(b).fill(a)` — заливка
заменяет краску целиком (рамка и `centeredStroke` сбрасываются). `.border` — overlay, как у SwiftUI: snapshot рисует
рамку контейнера отдельным op'ом ПОСЛЕ детей, заливку и тень обёртки — до них; радиусы остаются на обёртке, и `.shadow`
после `.border` сливается в неё. `.shadow` после `.frame`/`.padding` над фигурой или любой обёрткой `_GroupModifier`
уходит внутрь (`_ShapedShadow`) — тень по форме, а не квадрат рамки; ponytail: у обёртки без заливки (например,
`.opacity`) тень ложится по её рамке, а вторая `.shadow` через `.frame` заменяет первую.

Дуга и угловой градиент (план 17). `RectInstance.trimFrom/trimTo` — доли окружности по часовой от 3 часов (+x), как у
SwiftUI; `trimTo − trimFrom < 1` режет ОБВОДКУ клином — SDF в `rect_fragment` полуплоскостями лучей-концов и
биссектрисы дуги (без третьей полуплоскости у узкой дуги/зазора на противоположной стороне остаётся видимый пиксель
— «призрак»). `gradientAxis == 3` — угловой градиент рамки: `borderColor` на 3 часах к `fill2` по часовой, привязан к
форме, а не к `trim` (смещения по `trimFrom` нет). Кольцо от 12 часов, как у SwiftUI, — `.rotationEffect(.degrees(-90))`
поверх формы с дугой/градиентом; оба работают и с `.stroke`, и с `.strokeBorder` — общий центр формы.

### 6.1. Градиенты: стопы, радиальный, пространство сцены, круглые концы дуги (план 19)

- **Стиль инстанса.** `RectInstance.gradientAxis: Float` стал битовым полем `style: UInt32` (offset 88, stride 112
  прежний): биты 0–2 — вид (0 нет, 1 линейный по x, 2 по y, 3 угловой обводки, 4 радиальный), бит 3 — пространство
  сцены, бит 4 — круглые концы дуги, биты 8–31 — индекс заголовка градиента в буфере стопов + 1 (0 — два цвета
  `color0 → color1`, прежний быстрый путь). С таблицей `color1 = (1, 1, 1, opacity)` — множитель стопов. `PaintProps`
  (stride 144 прежний) в хвостовом паддинге несёт `gradient: Int32` (id таблицы, 0 — нет) и `gradientFlags: UInt8`
  (сцена 8, круглые концы 16 — те же биты, что в `style`); `gradientAxis` получил 4 (радиальный).

- **Таблица стопов.** `RenderTree.gradients` — плоский массив `GradientStop { color: SIMD4<Float>, location: Float }`
  (stride 32, зеркало в MSL): на градиент — заголовок (color — центр x/y в долях рамки, начальный и конечный радиусы
  радиального; location — число стопов), за ним стопы, premultiplied. `internGradient(_:) -> Int32` интернирует
  словарём по значению (стопы + параметры радиального; вид не в ключе — он в `style`), id с 1. View несёт
  `_GradientEntry` (публичный лишь потому, что его несут публичные `ShapeView`), Reconciler интернирует во время прохода
  (`withGradient`). ponytail: таблица только растёт — каждый различный градиент живёт, пока живо дерево; новая запись
  копирует таблицу, если её держит snapshot (COW), и даёт новый буфер стопов: не для стопов/радиусов, меняющихся на
  каждом кадре (shimmer, `@State`-доля) — для этого двухцветный градиент (анимируется, в таблицу не идёт); апгрейд —
  счёт ссылок и сжатие. Snapshot отдаёт её ссылкой (COW) с `gradientsVersion` → `DisplayList.gradients` →
  `FrameBatches` → буфер 5 шейдера. `RenderTree.gradientsVersion` — новая на каждую новую запись и уникальна на процесс
  (`Atomic`, как эпохи атласа): та же версия — та же таблица и у разных деревьев. Renderer держит один `MTLBuffer` и
  пересоздаёт его, только если версия кадра сменилась (решение I1 финальной волны; было memcmp — O(таблицы) на кадр).
  Id вне таблицы (императивный `PaintProps.gradient`) `DisplayListBuilder` не пропускает: заголовок и все его стопы
  должны лежать в таблице снимка, иначе — путь двух цветов (решение M2). Композит слоя кладёт свои `Sampling` в тот же
  индекс 5 — `.rect` прозрачного прохода перепривязывает буфер.

- **Шейдер.** `rect_fragment` переводит fill/border в premultiplied до любых смешиваний; вид → доля t: угловой — доля
  оборота от 3 часов, радиальный — `(расстояние от центра − startRadius) / (endRadius − startRadius)`, зажатое в
  [0, 1], линейный — по рамке или по точке фрагмента в сцене (`position / scale + origin`) на размер сцены
  `Uniforms.scene` (бывший `_pad2`, 32 байта прежние). Таблица → `gradient_at(stops, header, t) × color1.a`: до первого
  стопа и после последнего — их цвета, равные доли — жёсткий край; два цвета → `mix` тоже в premultiplied (ponytail
  плана 17 про тёмную середину к прозрачному снят для всех градиентов). `BatchBuilder.isOpaque` — по `style`:
  градиент таблицы непрозрачным не считается.

- **API.** `Gradient { Stop(color:location:) }` (доли в [0, 1] по неубыванию — precondition, не тихая сортировка);
  `LinearGradient(colors:|stops:, axis:, space: .local | .scene)` (≥ 2 цветов, равномерно); `AngularGradient(colors:|
  stops:)` — любое число; `RadialGradient(colors:|stops:, center: = .center, startRadius: = 0, endRadius:)` — `.fill` и
  `.background`. Два цвета ровно на [0, 1] — прежний путь `fill`/`fill2` (анимируется; `space: .scene` — только бит),
  больше цветов, стопы не на концах и любой радиальный — таблица: не анимируются, под анимацией встают сразу. ponytail:
  окно градиента сцены — вся сцена (viewport), не скролл и не safe area; апгрейд — рамка окна в заголовке таблицы.

- **Круглые концы дуги.** `StrokeStyle(lineWidth:, lineCap: .butt | .round)`, `.stroke/.strokeBorder(_:style:)` для
  цвета и `AngularGradient` (прежние `lineWidth:`-перегрузки остались). Концы видны только у дуги (`span < 1`, бит
  концов, `borderWidth > 0`): покрытие — максимум клина и двух дисков радиуса `lineWidth/2` на средней линии кольца
  (внешний радиус − `lineWidth/2`) в концах дуги.

- **Демо.** Исходящие пузыри чата — один `LinearGradient(space: .scene)` на экран (цвет по месту пузыря), кольцо
  сторис — угловой градиент из пяти стопов (первый повторён последним — шов не рвёт цвет), кольцо загрузки и кольцо
  аватара профиля — `lineCap: .round`, аватар и плитки медиа профиля — `RadialGradient`.

### 6.2. Эффект слоя и стекло (план 20)

- **Эффект слоя — API.** `.layerEffect(LayerEffect(function:parameters:maxSampleOffset:))` — как `.layerEffect` у
  SwiftUI: поддерево рисуется в свою текстуру и композитится фрагментной функцией Metal по имени — сначала в библиотеке
  Blink, затем в библиотеке приложения (`makeDefaultLibrary()`). Сигнатура и структуры `BlinkLayerVarying`/
  `BlinkLayerEffect` (`parameters`, `size`, `inset`, `time`) — в doc-комментарии `LayerEffect` дословно; uv [0, 1] — по
  рамке ноды, раздутой на `maxSampleOffset`, результат premultiplied, opacity уже в текстуре. `parameters` анимируются
  (`AnimatableProperty.effect`): `withAnimation(.linear(duration: 0.8)) { progress = 1 }`. Встроенный
  `LayerEffect.dissolve(progress:seed:)` — «Танос» (`blink_dissolve`): ячейки ≈ 2.5 pt со своим порогом улетают до 80 pt
  вверх-вправо и гаснут; 0 — тождество без слоя, 1 — прозрачно.

- **Как работает.** Нода `.effect` (один ребёнок, раскладка `.zstack`), payload — side-массив `RenderTree.effects` (id
  функции в таблице имён `effectFunctions`, параметры, запас). Нода несёт `paint.compositingGroup` — snapshot видит
  эффект на прежней проверке группы (проверка вида на каждой ноде стоила 7 % snapshot). Snapshot — `.pushGroup` с
  `EffectInfo` (функция, параметры, запас), поддерево культится по clip'у, раздутому на запас; `DisplayList.pushEffect`
  — слой на экранную рамку, раздутую на запас, по целым пикселям; Renderer — pipeline на имя функции (кэш), вершинная
  `quad_vertex`. Неизвестная функция — обычный композит и одно предупреждение в лог на имя.

- **Стекло — API.** `.glassEffect(_ glass: Glass = .regular, in shape: ClipShape = .capsule)` — как у SwiftUI iOS 26, но
  своим Metal (работает и на iOS 18, `UIGlassEffect` не используется). `Glass.regular` (σ 3 pt, насыщенность 1.3),
  `.clear` (σ 1, 1.1, кромка и тон легче), `.tint(c)` — тон c со своей альфой поверх тона пресета. Форма режет только
  стекло, содержимое — поверх как есть (как `.background(_: Material)`).

- **Стекло — как работает.** Обёртка `.zstack`, как у материала (план 12): подложка — захват нарисованного раньше под
  рамкой, малое размытие и насыщенность; байт `PaintProps.glass` (яркость кромки, в хвостовом паддинге, stride 144
  прежний) → `EffectInfo.parameters` → `Layer.parameters` → поля `refraction`/`rim` в `Sampling` (64 байта прежние) →
  свой композит `glass_fragment`: по SDF формы выборка сдвинута внутрь вдоль нормали на `band² · min(8 pt, полоса / 2)`
  (линза у края, полоса 12 pt, но не больше половины меньшей стороны; потолок держит глубину выборки монотонной и до
  центра; нормаль — по радиусам не меньше полосы, без шва в углах), светлая кромка 1.5 pt ярче сверху-слева, тон — rect
  ноды поверх. Тёмная тема — свой тон, кромка × 0.6.
  Reduce Transparency — непрозрачный тон, подложки нет.

- **Пределы.** Эффект — только на композите слоя (эффект внутри эффекта — апгрейд вторым проходом); повёрнутая группа —
  по bbox образа; содержимое за раздутой рамкой обрезается, а слой до зажима 8192 px экраном не режется — у ноды выше
  теряется хвост; `.clipShape` предка режет содержимое в текстуре, а не результат — частицы вылетают за скругление;
  материал/стекло внутри идущего эффекта захватывает пустой слой (скачок на старте); pipeline функции собирается
  синхронно в кадре её первого эффекта (рывок до десятков мс); не собрался (сигнатура) — обычный композит и ошибка
  Metal в логе; цели касаний и accessibility — по рамкам нод, у края clip'а — по раздутому.
  Стекло: без `GlassEffectContainer` (слияние соседних) и `interactive`; сила преломления у пресетов одна (1); острова
  под стеклом не преломляются, внутри группы подложка видит только группу; калибровка — на глаз. ponytail (ревью плана
  20): `.clear` под clip'ом у края может повторить строку захвата (запас 3 pt, сдвиг до 6 pt).

- **Демо.** «Удалить» в меню чата — `withAnimation(.linear(duration: 0.8))` растворяет строку (`.layerEffect(.dissolve)`
  на пузыре, прогресс по id — снаружи строки, у `ChatScreen`), затем удаление под анимацией ленты: призрак строки (та же
  нода, прогресс 1) гаснет переходом §9.1, соседи съезжают. «Вниз» и круглые кнопки композера — `.glassEffect()` («↑» —
  с синим тоном, 🎤 при записи — с красным). BENCH: `glass 20` и `dissolve row` (display list + batches).

### 6.3. Фигуры и эффекты: пунктир, направление градиента, DWC, тень по альфе, эффект из бандла, порог альфы (план 21)

- **Где данные.** `PaintProps` (stride 144) и `RectInstance` (112) без места, единственный указатель инстанса —
  индекс таблицы градиентов в `style`. Поэтому новое — в заголовке записи таблицы (§6.1): направление линейного —
  `(x0, y0, x1, y1)` в поле `color` заголовка (там же параметры радиального), пунктир — `dash`, `gap`, `phase` в трёх
  хвостовых float'ах `GradientStop` (stride 32 прежний; у обычных стопов — 0).
- **Пунктир.** `StrokeStyle(lineWidth:lineCap:dash: [Float] = [], dashPhase: Float = 0)`: берутся первые два значения
  (штрих, пробел; одно — пробел той же длины). Только у `Circle` (с `trim` и без) — у остальных фигур обводка сплошная
  (ponytail в doc). Узлу без таблицы пунктир заводит запись: двухцветный градиент становится двумя стопами (те же
  пиксели, но уже не анимируется), без градиента — один прозрачный стоп. Шейдер меряет длину дуги по средней линии
  кольца от `trimFrom` (без trim — от 3 часов) со сдвигом `phase`; маскирует только обводку, круглые концы — на каждом
  штрихе. Бит 5 `style` — обводка по центру (`PaintProps.centeredStroke`): заливка кончается на середине полосы и видна
  в пробелах пунктира.
- **Линейный градиент любого направления.** `LinearGradient(colors:|stops:, startPoint: UnitPoint, endPoint: UnitPoint,
  space:)`, `axis:` — частные случаи. Точно осевой — прежний вид 1/2 (два цвета анимируются), иначе вид 5 (заливка) —
  всегда таблица; `.stroke(_: LinearGradient, lineWidth:|style:)` — вид 6 (линейный градиент рамки, таблица).
  Шейдер: `t = dot(q − a, v) / |v|²` в точках, изолинии перпендикулярны отрезку в точках, как у SwiftUI.
  `PaintProps.gradientIsBorder` (вид 3 или 6) заменил проверки `gradientAxis == 3`. ponytail: доли — от нарисованной
  рамки инстанса (у обводки по центру раздута на w/2), у SwiftUI — от рамки фигуры.
- **Differentiate Without Color.** `EnvironmentValues.accessibilityDifferentiateWithoutColor` — host читает
  `UIAccessibility.shouldDifferentiateWithoutColor` и её уведомление, как Reduce Transparency.
- **Тень по альфе.** `.contentShadow(color:radius:x:y:)` — поддерево в слой эффекта (`pushEffect`, §6.2) на рамку,
  раздутую на `3σ + |x|`, `3σ + |y|`; σ и сдвиг идут `EffectPayload` → `EffectInfo` → `Layer.blur/offset`, на экране
  σ × √|det| и сдвиг линейной частью трансформа. Шаг `.blur` слоя эффекта кладёт размытое в свою текстуру, не заменяя
  слой; композит `blink_content_shadow` — `c + color · a · (1 − c.a)`, сдвиг — в карте выборки. Прежний `.shadow` (по
  радиусам обёртки) не меняется. Правила: `.scaleEffect` — снаружи тени (иначе обрезка за 3σ + |offset|); `.opacity`
  над нелинейным эффектом (тень, порог альфы) применяется к детям ДО эффекта — между ними `.compositingGroup()`.
- **Эффект из бандла.** `LayerEffect(function:bundle:parameters:maxSampleOffset:)`: `EffectFunction { name, bundle }` —
  элемент таблицы функций дерева (одно имя в двух бандлах — два id); pipeline кэшируются по функции, библиотеки — по
  бандлу (`makeDefaultLibrary(bundle:)`). Без бандла — Blink, затем `.main`; с бандлом — только его `default.metallib`
  (SwiftPM-модуль: `.process` ресурсов, `bundle: .module`). Не нашлась — обычный композит и строка лога с путём бандла.
- **Порог альфы.** `LayerEffect.alphaThreshold(_ t: Float = 0.5, smoothing: Float = 0.04, margin: Float)` —
  `blink_alpha_threshold`: альфа `smoothstep(t − w, t + w, a)` (w ≥ 1e-4), цвет из unpremultiplied; `margin` — запас
  выборки, ≥ 3σ размытия внутри. «Липкая» капля — `content.blur(radius:).layerEffect(.alphaThreshold(margin:))`.
- **Демо.** Кольцо сторис — сегменты `Circle().trim` с `.stroke(LinearGradient)` по диагонали, просмотренные под DWC —
  пунктир `[2, 4]`; сердце двойного тапа — `.contentShadow` (масштаб снаружи, прозрачность над `.compositingGroup()`);
  капли pull-to-refresh и оттяжки ленты сторис — `blur` + `alphaThreshold`. BENCH: `effects 2k`, `glass 20`, `dissolve
  row` — 0 аллокаций на кадр.

## 7. Ввод и скролл

Скрытый прозрачный `UIScrollView` поверх Metal-слоя, свой на каждый scroll-узел.
`contentSize` ставится из layout. `contentOffset` читается render thread'ом
атомарно в момент сборки кадра, поэтому скролл обновляется даже когда UIActor
занят. Системная физика, rubber band, индикаторы, scroll-to-top бесплатно.

Жесты: `UITapGestureRecognizer`, `UILongPressGestureRecognizer`,
`UIPanGestureRecognizer` на host view. При срабатывании — hit-test по
последнему snapshot (frames + transforms, обход сверху вниз), обработчик на
UIActor. Конфликты со скроллом решает UIKit. Touch sampling в последний
момент перед сборкой кадра, плюс `predictedTouches` для latency.

Двойной тап, long press → drag, drag с осью, pinch (план 16): второй `UITapGestureRecognizer`
(`numberOfTapsRequired: 2`) и `UIPinchGestureRecognizer` на host view, те же правила hit-test и dispatch. Одиночный
тап у той же точки ждёт провала двойного, только если в точке есть цель `.doubleTap` (`gestureRecognizer(_:
shouldRequireFailureOf:)`); без цели двойного тапа он не задерживается вовсе. `.onLongPressGesture(minimumDuration:
perform:onChanged:onEnded:)` — то же долгое нажатие продолжается перетаскиванием того же касания: `.began` —
hit-test и цель на весь жест, `.changed` — `translation` от точки признания, `.ended`/`.cancelled`/`.failed` — конец.
Отмена системой (`.cancelled`/`.failed`) у long press → drag и у `onDrag` — тот же конец с `DragValue.isCancelled ==
true`: SwiftUI при отмене `onEnded` не зовёт, Blink зовёт с флагом — обработчик снимает состояние, но не делает
«отпустил».
`.onDrag(axis:changed:ended:)` — `axis` (`.horizontal`/`.vertical`/`nil`) хранится в hit-op'е (`HitTarget.axis`, читает
main) и решает, начинается ли жест: `gestureRecognizerShouldBegin` сравнивает сдвиг пальца от точки касания
(`BlinkPanGestureRecognizer.start` из `touchesBegan`; `translation(in:)` в этот момент уже за вычетом порога) по оси
цели с другой компонентой. Скрытый `UIScrollView` ждёт провала pan'а host'а (`gestureRecognizer(_:
shouldBeRequiredToFailBy:)`), только когда в точке касания есть drag-цель ВНУТРИ этого скролла
(`SnapshotSource.dragTarget(_:inside:)`: поддерево цели между его `pushScroll` и `popScroll`), поэтому горизонтальный
свайп строки в вертикальном `List` работает, а вертикальная прокрутка с той же строки — тоже (цель без оси внутри
скролла забирает жест целиком). Drag-цель, объемлющая скролл (шторка или карточка с `ScrollView`), прокрутку не
держит: внутренний скролл первым, как в UIKit/SwiftUI. `.onPinch(changed:ended:)` — цель берётся hit-test'ом в центре
касаний при `.began`; `shouldRecognizeSimultaneouslyWith` пускает pinch и pan host'а вместе, какими бы ни были их цели
(зум с перемещением одной цели — частный случай). Pan скрытого `UIScrollView` (`BlinkScrollView`) уступает двум и
более пальцам на цели pinch — не начинается, а не ждёт провала pinch'а: ожидание заморозило бы прокрутку одним
пальцем, а один палец pinch не проваливает.
Main отвечает на все запросы одного касания (hitTest, `shouldReceive` каждого распознавателя, зависимости,
`shouldBegin`) одной памятью в `SnapshotSource`: верхний hit-op и цели по маскам для ключа (generation snapshot'а,
версия `ScrollOffsets`, точка) — это весь вход чистого `HitTester.target`, так что ответ из памяти равен пересчёту.

`List` виртуализирует: строит элементы только для видимого диапазона плюс
overscan, держит кэш высот. Prefetch по направлению скролла: shaping текста и
декод картинок для элементов за экраном заранее.

Лента чата (план 13): высоты строк List едут за id строк; строка-origin — ноль координат UIScrollView, строки выше
неё — в отступе `contentInset.top`, так что подгрузка сверху не двигает смещение. Видимая часть держится за якорь
(строка под верхом и сдвиг в ней) или за край (`.defaultScrollAnchor(.bottom)` — прижатие к низу); после layout
смещение доводится до якоря накопленной поправкой `shift` в snapshot'е: render thread и UIActor прибавляют к
смещению main'а то, что он ещё не применил, main применяет разницу. Программная прокрутка — `ScrollController`;
наблюдение — `.onScrollGeometryChange`; `.onAppear/.onDisappear`, `.refreshable`.

Hit-test (план 14): заслоны и цели — hit-op'ы в painter's order. Верхний hit-op под точкой решает, если его маска
подходит; иначе — ближайший объемлющий hit-op-предок с подходящей маской; иначе — никто (цели ниже заслонены).
Ссылки текста (план 15, §10): hit-op на кусок ссылки с `end` = свой индекс + 1 (поддерева нет); у самой ноды текста
своего hit-op'а нет.
`.contentShape()` — заслон без жестов (своя маска, `hitID = .occluder`). `.allowsHitTesting(false)` — поддерево
без hit-op'ов и без касаний у его островов и зеркал `UIScrollView`. `BlinkHostView.hitTest(_:with:)`: под точкой
найдено зеркало скролла или остров, а hit-op над ними в том же месте — касание достаётся host'у (оверлей блокирует
прокрутку и поля под собой); зеркала, которого в последнем snapshot'е уже нет, — тоже host'у. Заливки и материалы без
жестов не заслоняют: бары над лентой (`.safeAreaInset`) и панели поверх скролла — с `.contentShape()`. Зеркала
`UIScrollView` у одного родителя — в порядке отрисовки (поздний сосед выше в UIKit), под островами. `ScrollPayload.margins` (верх, низ) от `.safeAreaInset`/`.ignoresSafeArea` — в
`contentInset` (`UIScrollView`) и в математику якоря/края `List`, видимой части `ScrollGeometry.contentInsets`.

Опции прокрутки (план 16): `.scrollTargetBehavior(.paging)`, `.scrollIndicators(.automatic|.visible|.hidden)`,
`.scrollDisabled(_:)` на `ScrollView`/`List` — флаги в `ScrollPayload`/`FrameSnapshot.ScrollInfo` (участвуют в
`sameGeometry`, иначе смена одного флага без другого движения геометрии не долетела бы до зеркала), зеркало ставит
`isPagingEnabled`, `showsVertical/HorizontalScrollIndicator`, `isScrollEnabled` в уже существующем заглушённом блоке
геометрии `syncScrollViews`. `.scrollDisabled(true)` гасит только жест пальца — `isUserInteractionEnabled`
(`.allowsHitTesting`) и программная прокрутка (`ScrollController`) от него не зависят. Пейджинг — по размеру самого
`UIScrollView` (`isPagingEnabled`), не по элементу: `List` не заводит `scrollTargetLayout`/якорь на строку, поэтому
страница — высота/ширина всего видимого окна, а не одна строка.

### 7.1. Фаза, прокрутка к смещению, доводка, липкие заголовки (план 19)

- **Фаза.** `ScrollPhase { idle, interacting, decelerating, animating }` (`isScrolling` — не idle), как у SwiftUI. Пишет
  main из делегата `UIScrollView`: `willBeginDragging` → interacting; `didEndDragging(willDecelerate:)` →
  decelerating или idle; `didEndDecelerating` → idle, только из decelerating (поздний конец не перебивает палец и
  анимацию); наша анимированная прокрутка (`animateRequest`, если она правда поехала) → animating,
  `didEndScrollingAnimation` → idle; прыжок (`jump`) без пальца → idle — UIKit гасит инерцию и анимацию без конечного
  колбэка. `ScrollOffsets.setPhase(id, _:)` — рядом со смещением, version растёт, commit планируется. `Scene.syncScrolls`
  переносит фазу в `ScrollPayload.phase` до проверки смещения (фаза меняется и без движения); сеттер поднимает
  `paintGeneration`, commit публикует, наблюдатели видят `ScrollGeometry.phase`. `.onScrollPhaseChange(old, new)` у
  `List`/`ScrollView` — это `onScrollGeometryChange(for: ScrollPhase.self, of: \.phase)`.

- **Прокрутка к смещению.** `ScrollController.scrollTo(y:animated:)`/`scrollTo(x:animated:)` — в координатах
  `ScrollGeometry.contentOffset` (у List — от верха строки 0, у ScrollView — как у UIScrollView); чужая ось — ничего.
  `Scene.scrollOffset` сперва зовёт `syncScrolls`, зажимает цель `RenderTree.scrollLimits` (List — тот же диапазон, что
  у settle и края; ScrollView — диапазон UIScrollView с отступами), вычитает `lead` (→ координаты UIScrollView) и
  снимает строку List «в ожидании». Без анимации — `shiftScroll` и прыжок (инерция стоп), у List ещё
  `updateListAnchor`; с анимацией — `requestScroll`, якорь после — по смещению, как после пальца. ponytail: зажим — по
  layout до commit'а (дописка и `scrollTo` в одном обработчике зажмутся по старому контенту).

- **Доводка.** `ScrollTargetBehavior` — протокол, как у SwiftUI: `updateTarget(_: inout ScrollTarget, context:)`; цель и
  контекст (`originalTarget`, `velocity` в pt/с, `contentSize`, `containerSize`, `contentInsets`, `axis`) — в координатах
  `ScrollGeometry`. Main зовёт его синхронно в `scrollViewWillEndDragging` — это чистая функция цели и контекста, без
  состояния и без UIActor.
  - Реестр `Scene.scrollTargets: Mutex<[UInt32: ScrollTargetEntry]>` (поведение и точки `.viewAligned`):
    `ScrollBox.configure` пишет только смену (Equatable — по значению; не-Equatable — на каждом configure, ponytail),
    запись снимается вместе с поведением и в `willFree`. Список без поведения или с `.paging` замка не трогает.
  - `ScrollTargetResolver.resolve(entry, info, proposed:, velocity:)` — чистая функция в координатах UIScrollView:
    перевод через `ScrollInfo.lead` (List — `lead`, ScrollView — 0), поведение, обратный перевод, зажим по диапазону
    из `ScrollInfo`.
  - Нулевая скорость по оси и сменившаяся цель (≥ 0.5 pt): на смену `targetContentOffset` без скорости UIKit прыгает,
    поэтому `targetContentOffset` получает текущее смещение, цель уходит в `BlinkScrollView.snapTarget`, а
    `didEndDragging(willDecelerate: false)` едет к ней `setContentOffset(animated: true)` — фаза animating, конец —
    `didEndScrollingAnimation`.
  - `.paging` — прежний `isPagingEnabled`, `updateTarget` пуст. `.viewAligned` — только ScrollView: к верху видимой
    части под верхним отступом встаёт начало ребёнка контента — по скорости следующее в её сторону, без скорости
    ближайшее; в сторону скорости начал нет — цель UIKit; начало дальше длины видимой части от цели UIKit не берётся
    (высокая карточка не отбрасывает к своему началу). Точки — начала детей первой ноды с ≥ 2 живыми детьми вниз от
    скролла сквозь обёртки с одним живым ребёнком (padding, frame, стеки; их origin'ы складываются): `ScrollView {
    VStack { ForEach … }.padding() }` встаёт по карточкам без `scrollTargetLayout`. UIActor пересчитывает точки после
    layout — только у `.viewAligned` и только при смене. ponytail: у List `.viewAligned` ничего не делает — строк за
    окном UIActor не знает.

- **Липкие заголовки.** `NodeFlags` стал `UInt16` (Node stride 28 прежний), флаг `.sticky`. `.stickyHeader()` — обёртка
  `.zstack` с флагом; она должна быть последним модификатором липкой view (модификаторы после неё остаются на обычном
  месте). `List.stickyHeaders(where:)` ставит флаг на ноду `_ListRow` строк-заголовков. Липкий — живой, не призрак,
  его ближайший скролл вертикальный и он не внутри другого липкого; иначе — обычная обёртка.
  - Отложенная отрисовка. `visit` кладёт аргументы липкого поддерева в скретч `pendingStickies`, а `visitScroll` после
    детей скролла (ещё внутри `pushScroll…popScroll`) обходит отложенные в порядке документа: липкий рисуется поверх
    строк, его ops обёрнуты `.pushSticky(paint: k)` … `.popSticky`. `StickyInfo { scroll, top, viewportTop, limit }`
    (`FrameSnapshot.stickies`) — в op-пространстве скролла при смещении UIActor: `viewportTop` — рамка скролла +
    `margins.x`, `limit` — верх следующего липкого того же скролла минус своя высота минус `top` (у последнего — ∞).
    Culling — по секции `[top, верх следующего)`, а не по своей рамке; поддерево — с клипом, сдвинутым на сдвиг при
    смещении UIActor.
  - Сдвиг на render thread. `FrameSnapshot.stickyShift = clamp(viewportTop − top + (delta_scroll − delta_UIActor).y, 0,
    limit)` — по свежему смещению скролла: `DisplayListBuilder` (`.pushSticky` — перенос), `HitTester` и
    `screenTransforms` (трансформ внутри прилипшего вращается вокруг прилипшего места, `Transform.sticky`) считают его
    сами, поэтому заголовок не дрожит между commit'ами. Рамки `onGeometryChange` внутри липкого сдвигаются на сдвиг при
    смещении UIActor.
  - List строит текущий заголовок всегда: это последняя строка-заголовок не ниже строки у верха видимой части (поиск
    назад; ponytail — O(секции) на смену окна). Вне окна он — отдельный первый ребёнок `.list` (`ListPayload.stickyRow`;
    данные ForEach — `ListWindow`, т. е. `[data[r]] + data[lo..<hi]`: та же ForEach-идентичность, вернувшись в окно,
    строка не дублируется); `layoutList` меряет её и ставит на её место `prefix(r) − base`. `ListPayload.stickyRows` —
    диапазон строк у верха, для которых выбор верен: `Scene.markListsNeedingRows` пересобирает окно и при выходе из
    него (иначе прокрутка через заголовок без смены окна его потеряла бы). ponytail: `ListWindow` — только у List с
    липкими (у всех — +158 malloc на кадр `list 100k`: ForEach в методе обобщённого класса перебирает данные
    неспециализированно).
  - ponytail: заголовок уходит из-под `.clipped()`/`.compositingGroup()` предков внутри скролла; зеркало
    `UIScrollView` и острова внутри липкого стоят на обычном месте (липкие вкладки — `HStack`, не горизонтальный
    `ScrollView`); VoiceOver читает липкий после строк своего скролла, рамка элемента — обычное место (прилипший, чьё
    место выше экрана, Maestro не видит — демо проверяет его касанием в точку прилипания).

- **Демо.** Лента чата — строки-даты в данных и `stickyHeaders(where:)` (дата прилипает под шапкой); «Вниз» прячется,
  пока лента в фазе interacting. Профиль по тапу на заголовок шапки (`Demo/Sources/ChatProfile.swift`) — `ScrollView`
  с шапкой-героем, которую своя `HeroSnap` доводит к «развёрнута»/«свёрнута», если цель UIKit между ними, и с липкими
  вкладками (`HStack(…).background(…).stickyHeader()`); оверлей — `.isModal` + escape, как меню (§11.1).

### 7.2. Клавиатура iPad: отстыкованная, плавающая, сцена не во весь экран (план 20)

- **API нет** — вставка сцены (`Scene.keyboardInset`, решение 6 плана 10) считается host'ом сама.

- **Кадр уведомления.** `keyboardWillChangeFrame` отдаёт рамку в координатах экрана: host переводит её из
  `window.screen.coordinateSpace` — Slide Over, Split View и Stage Manager получают верное перекрытие (ponytail плана 10
  снят). Пристыкованная клавиатура — по уведомлению, с его длительностью.

- **Отстыкованная.** Невидимый `keyboardTracker` прибит к `keyboardLayoutGuide` (`followsUndockedKeyboard = true`,
  `usesBottomSafeArea = false`); `layoutSubviews` отдаёт его рамку в `keyboardGuideDidChange`. Перекрытие — чистая
  `BlinkHostView.keyboardInset(guide:bounds:)`: `min(высота, max(0, bounds.maxY − guide.minY))`; рамка уже 90 % ширины
  host'а — плавающая клавиатура, 0. Смена от guide на полточки и больше уходит сцене с
  `UIView.inheritedAnimationDuration`: внутри блока анимации клавиатуры — её длительность (в каком порядке ни пришли бы
  раскладка и уведомление), вне его (отстыкованную тащат, плавающая, интерактивное закрытие) — 0: идёт за пальцем,
  отложенное открытие поля снимается.

- **Пределы.** ponytail: «плавающая» — эвристика ширины (флага у UIKit нет): плавающая над host'ом уже неё самой (Slide
  Over ≈ 320 pt) сочтётся отстыкованной; апгрейд — мерить от ширины экрана. Кривая отстыкованной — не своя (длительность
  0 вне блока UIKit). Проверки на устройстве (iPad): отстыковка сохраняет вставку, поле под уже отстыкованной
  открывается, интерактивное закрытие идёт за пальцем.

- **Демо.** Композер чата идёт за отстыкованной клавиатурой, плавающая его не поднимает — проверка на устройстве.

### 7.3. Вложенный скролл и drag: резинка, отдача края, заслон, скорость (план 21)

- **Резинка.** `.scrollBounceBehavior(_:)` на `ScrollView`/`List` — `.automatic`/`.always` (прежнее:
  `alwaysBounce…` по оси скролла), `.basedOnSize` (резинка, только если контент больше контейнера). `.never` отложен.
- **Отдача у края.** `.scrollEdgeHandoff(_ edges: Edge.Set = .all)`: флаги `bounce`/`handoff` — тем же путём, что
  `paging`/`disabled` (`ScrollPayload` → `ScrollInfo`, в `sameGeometry`) → `BlinkScrollView.handoff`. Решение — чистая
  `Edge.Set.handsOff(axis:rightToLeft:offset:lower:upper:pull:target:)` (Mac-тесты): есть объемлющая drag-цель с осью
  скролла или без оси; палец тянет наружу; смещение у этого края (допуск 0.5 pt); край в наборе (горизонтальный — по
  логическому leading/trailing, в RTL leading — у `upper`). Хост: касание — `pan.start` (translation к этому моменту
  уже за вычетом порога), цель — `hitTarget(start, .drag)`, объемлющая — `!dragTarget(start, inside: sv.id)`; зовёт
  `BlinkScrollView.gestureRecognizerShouldBegin` одним пальцем (двумя — прежняя уступка pinch). false — pan скролла
  проваливается, признаётся pan host'а, его получает `.onDrag`. Учитывается только самая внутренняя drag-цель под
  пальцем: у строк списка в шторке своего `.onDrag` быть не должно.
- **Заслон над вложенным скроллом.** `hitTest` host'а: первый скролл/остров на пути вверх от найденного UIKit view
  покрыт — подъём по `BlinkScrollView`-предкам до первого незакрытого (прежде касание уходило host'у целиком):
  вертикальный свайп с кнопки звука над каруселью листает ленту.
- **Скорость.** `DragValue.velocity` (pt/с, `pan.velocity(in:)`; у long press → drag — 0) и
  `predictedEndTranslation = translation + velocity · 0.998 / (1 − 0.998) / 1000` (проекция
  `UIScrollView.decelerationRate.normal`; коэффициент — в Double: во Float `1 − 0.998` теряет точность).
- **Настоящий порядок жестов UIKit** проверен Maestro (`Demo/Maestro/feed.yaml`, синтезированные касания симулятора,
  тот же путь распознавателей): свайп влево с последней страницы карусели просмотра — её резинка, просмотр открыт (край
  не в `.scrollEdgeHandoff`); свайп вправо со второй страницы листает её (pan UIScrollView начался), тот же свайп с
  первой — закрывает просмотр (pan карусели у края не начался, pan host'а отдал касание
  `.onDrag`); прокрученный вниз список шторки свайп вниз листает сам — даже докрутив до верха и дальше в резинку, шторка
  стоит (решение — в момент начала pan'а); тот же свайп у верха списка тянет шторку.
- **Демо.** Лента сторис — `.always` (оттяжка за начало — «новая история»), карусель — `.basedOnSize`; просмотр поста —
  `.onDrag(axis: .horizontal)` закрытия только вправо, как у Stratoapp (сдвиг `max(0, x) · 0.55`, коммит — 28 % ширины
  при прогнозе броска правее нуля или скорость вправо 800 pt/с) над каруселью с `.scrollEdgeHandoff(.leading)` (с
  последней страницы влево — резинка карусели, не закрытие); шторка комментариев — `.onDrag(axis: .vertical)` над `List`
  с `.scrollEdgeHandoff(.top)`, детенты 0.5 и 5/6 — ближайший к `predictedEndTranslation`.

## 8. Декларативный слой

```swift
protocol View {
  associatedtype Body: View
  @ViewBuilder var body: Body { get }
}
```

Leaf-примитивы и контейнеры реализуют internal `PrimitiveView` и создают
render-ноды напрямую. Никаких `any View` на горячем пути: только generic и
специализация. Whole-module optimization, cross-module optimization,
`@inlinable`/`@frozen` на публичных структурах.

Reconciliation по модели Element, но `ElementStore` — value-тип на массивах,
а не классы. Каждый элемент хранит тип view, `@State`-значения и индекс своей
render-ноды. При rebuild новый `body` сравнивается со старым по типу и позиции;
для `ForEach` — по id. `View: Equatable` и равен старому → поддерево
пропускается. `@State` читает и пишет через Ref, привязанный к StateBox элемента перед `body`. Мутация помечает элемент `needsBuild` и планирует
кадр; несколько мутаций за кадр коалесцируются.

Environment v1: font, foreground color, layout direction, дополнено (планы 10, 14) Dynamic Type, Reduce Motion,
Reduce Transparency, `colorScheme` (`.light`/`.dark`, из `traitCollection.userInterfaceStyle`; материалы
(`.bar`, `.regular`, …) берут тонировку по нему, `Material.darkTint`).

`.onGeometryChange(for:of:action:)` (план 14): нода `.zstack` с флагом `watchesGeometry`; `SnapshotBuilder` пишет
рамку помеченной ноды в координатах сцены (с учётом прокрутки) в `FrameSnapshot.geometry`. После publish Scene
зовёт action(old, new) наблюдателя — на первом значении (old == new) и на каждой смене; частые значения (кадр
прокрутки) держать вне `@State` (класс в `@State`), иначе пересборка на каждый кадр. `.background(_:cornerRadius:
ignoresSafeAreaEdges:)` (цвет и материал): на краях, где рамка касается края safe area (±0.5 pt), заливка/подложка
тянется до края экрана; со скруглением (cornerRadius > 0) фон не растягивается — как `.background(_:in:)` у SwiftUI.

### Поток данных (план 24)

`Binding` хранит get/set на UIActor; `$state.field` меняет поле через родительский Binding, `.constant` игнорирует
записи. `@Bindable` даёт такие же Binding на свойства `@Observable`-модели и не создаёт собственной подписки.
Свои ключи — `EnvironmentKey` с `Sendable`-значением, чтение — `@Environment(\.key)`, запись — `.environment(\.key, value)`.
Объекты `Observable & Sendable` кладутся `.environment(model)` и читаются `@Environment(Model.self)`; optional-чтение
возвращает nil, обязательное без объекта выдаёт диагностику с типом. Ближайший объект того же типа перекрывает внешний;
смена объекта или ключа пересобирает всю область окружения, включая Equatable-потомков.

`withObservationTracking` охватывает только вычисление composite `body` или content `TimelineView`. Содержимое строк
`ForEach`/`List` и чтения поиска sticky-заголовков отслеживаются отдельно, по id: Observation объединяет вложенные
области, поэтому реконсиляция детей не входит в область родительского body. Запись в прочитанное свойство снимает
подписку и через токен (`StateBox` без значения) помечает владельца на пересборку. После неё подписка взводится снова;
повтор окна List/кадра TimelineView без новых входов сохраняет ещё взведённые токены. Пока область не читала Observable,
трекинг не создаёт токенов и не аллоцирует. Удаление элемента/строки метит токен мёртвым: поздний callback не трогает переиспользованный
слот. У primitive-root ForEach, без composite/List/Timeline-владельца, входы хранит собственный бокс: content
наблюдается и пересобирается так же. id ForEach/List должны быть уникальны.

При новых входах прежнюю заменяемую подписку снимает запись во внутреннюю наблюдаемую зависимость токена;
затем read set собирается заново, включая замену экземпляра модели и ветки по входам. Первая подписка создаётся
до самого ленивого токена, поэтому живёт до записи одной из её моделей: потолок — **две живые подписки на область**
(первая плюс текущая), а не по подписке на каждый кадр/пересборку. Первая может дать одну лишнюю инвалидацию от
прежней модели. Потолок относится к жизни одного токена; удалённые токены гасят callbacks, но регистрации на моделях
могут доживать до их записи — churn строк не имеет общего потолка по числу таких инертных регистраций. Счётчик installs
считает все установки, включая замены, и не равен числу живых подписок.
Quiet-повторы окна List/кадра Timeline сохраняют ещё взведённую подписку: read set, изменившийся только от времени
или прокрутки, обновится после срабатывания прежней подписки либо новых входов родителя. Токены поиска заголовков
хранят все когда-либо просмотренные/просканированные id до удаления List, включая далёкие и удалённые: O(N) при
фиксированных данных, рост при churn id. Сами модели этим кэшем не удерживаются.

Рекомендуемый путь — `@UIActor @Observable final class`: чтения и записи модели идут на UIActor. Callback Observation
вызывается синхронно в willSet: на UIActor токен инвалидирует сразу, сохраняя `withAnimation`/completion. С другого потока
переход на UIActor склеивается по токену; после ближайшего commit'а сцена просит повторную пересборку. Это защита по
возможности: запись ещё не сохранена в willSet, и если она опоздала также к повторной проверке, новое значение станет
видно лишь после следующей инвалидации. Модель для чужих потоков сама обеспечивает синхронизацию своих данных.
Запись во время body меняет значение сразу, но откладывает инвалидацию на следующий commit; мёртвые боксы пропускаются,
бесконечные body-записи диагностируются прежним пределом 64 последовательных commit'ов.

`.onChange(of:initial:_:)` хранит старое Equatable-значение в элементе без render-ноды; initial при появлении передаёт
одинаковые old/new. Действия идут после build внутри commit'а, до layout/publish. Записанное действием состояние вызывает
ещё проход и попадает в одну публикацию SnapshotSource. Цепочки изменений, окна List и safe area делят предел четырёх
проходов, затем продолжение планируется следующим commit'ом. Инвалидации из body применяются после этого цикла;
`onAppear`/`onDisappear` и геометрические наблюдатели по-прежнему вызываются после публикации.

`.task(priority:_:)` запускает async action на UIActor после commit'а появления; `.task(id:priority:_:)` при смене
Equatable-id сразу отменяет прежний хэндл и откладывает новый запуск до конца commit'а. Ревизия и живая слабая ссылка
пропускают устаревшие отложенные запуски. Удаление элемента, уход строки List из построенного окна (видимая часть плюс
prefetch) и освобождение Scene отменяют задачу. Отмена кооперативна: action проверяет `Task.isCancelled` или ждёт
отменяемую операцию; действие, игнорирующее отмену, может продолжиться после старта нового. `ChatScreen` получает
`ChatModel` через окружение, история наблюдается через Observation; кольцо `PhotoThumb` использует `.task`.

Отложено: `@Entry`, совместимость с Combine (`ObservableObject`/`@Published`/`@StateObject`/`@EnvironmentObject`),
пер-ключевой трекинг окружения (сейчас смена окружения пересобирает всё поддерево).

### 8.1. Наблюдатели: видимость в скролле, усечение текста (план 21)

- **`.onScrollVisibilityChange(threshold: Double = 0.5) { visible in }`**, как у SwiftUI iOS 18, — на механизме
  `.onGeometryChange`: значение `visibleFraction >= threshold` (при threshold ≤ 0 — `> 0`); первый вызов — только когда
  видна, дальше — на смене; удаление ноды вызова не даёт (`willFree`, призраки не `live`). `FrameSnapshot.GeometryItem
  .visible` — видимая часть ближайшего скролла в координатах сцены: `SnapshotBuilder` в проходе по цепочке скроллов
  сдвигает её в пространство родителя и пересекает с его рамкой, затем с экраном — карусель в строке за экраном
  невидима; вне скроллов видимая часть — экран. ponytail: view, не дошедшая до snapshot (поддерево с opacity 0 или под
  пустым clip'ом дальше overscan), не пересчитывается и держит прежнее значение.
- **`Text(…).onTruncationChange { truncated in }`** (своё имя, у SwiftUI аналога нет): `ShapedText.truncated` —
  ветка `maxLines` действительно спрятала текст (после конца абзаца есть текст или перенос последней строки — по
  ширине; спрятанные пустые хвостовые строки не считаются). Модификатор без ноды, `TruncationBox` регистрирует
  `SceneHooks.truncation[textNode]`; `Scene.evaluateTruncationWatchers` после publish (только когда был layout) ставит
  наблюдателей со сменой в очередь, действие — после commit'а. Первый вызов — только true.
- **Демо.** Видео поста играет, пока видно больше половины (у страницы карусели ближайший скролл — карусель: играет
  только текущая страница); «ещё» у описания — по `onTruncationChange` при `lineLimit(2)`. BENCH `feed observers`: тихий
  commit и кадр прокрутки — 0 аллокаций.

## 9. Анимации

`AnimationTable`: property path в `PaintProps`/`LayoutProps`, from, to, кривая
или spring (закрытая формула damped spring), startTime. Tick перед сборкой
snapshot — чистая функция `(table, time) -> values`, пишет в массивы дерева.
Paint-свойства не вызывают layout. `withAnimation {}` захватывает diff
animatable-свойств при reconciliation и заводит записи в таблицу.

`.delay(_:)`, `.repeatCount(_:autoreverses:)`, `.repeatForever(autoreverses:)` (план 14; повтор — только у кривых,
у пружины он не определён; `.delay` — у любой анимации, и у пружины): `value`/`velocity`/`isSettled` считают
локальное время цикла — минус задержка, по модулю длительности прохода, чётные проходы зеркальны при `autoreverses`. Конечный повтор оседает на цели, как
обычная запись; вечный (`repeats == .max`) не оседает никогда — его снимает смена значения или уход ноды:
`beginRemoval` снимает вечные записи призрака первым делом (presentation → цель), иначе он не осел бы вовсе.

### 9.1. Анимация вставки и удаления строк List (план 19)

- **Где работает.** Только в анимированной транзакции (`withAnimation`, `.animation(_:value:)`) и только у разложенного
  `List`; без анимации — прежние короткие пути, без записей и множеств (аллокации прокрутки `list 100k` и тихого
  commit'а прежние). Reduce Motion — FLIP нет, переход — растворение, как у остальных контейнеров.

- **Вставка и удаление.** `syncRows` под анимацией сравнивает id целиком (без короткого пути «то же число и края»), до
  смены высот и origin зовёт `recordLayoutAnimation(list)` и отдаёт множества `(inserted, removed)`: дописка — новый
  хвост, подгрузка — новая голова, прочее — по словарям.

- **Переход строки** — `TransitionBox` первого элемента с нодой вниз от `_ListRow` по первым детям
  (`Reconciler.rowTransition`), т. е. самого внешнего модификатора содержимого строки; `.transition` глубже не в счёт
  (правило внешнего модификатора плана 9). Вставка: `_ListRow(content:, inserted:)` — id ∈ inserted и элемент создан
  под анимацией → insertion на ноду `_ListRow` сразу, затем к тождеству. Удаление: до ForEach `reconcileList` собирает
  элементы `_ListRow` строк окна с id ∈ removed в `Reconciler.listGhosts` (стеком: вложенный List не снимает чужие),
  `freeNodes` берёт у них removal из `rowTransition` → `applyTransition` + `beginRemoval` — нода строки остаётся
  призраком в `.list`; без перехода строка уходит сразу. Строки, ушедшие из окна или пришедшие в него прокруткой, —
  без переходов.

- **Призраки строк.** Layout `.list` их пропускает, frames — от base окна. `ListPayload.ghostAnchor` — `base − lead`
  прошлого layout: сменился — frames призраков сдвигаются на разницу, и призрак стоит на месте в координатах
  UIScrollView, пока окно доводится.

- **FLIP окна.** `recordLayoutAnimation`, дойдя до `.list`, записывает `LayoutFlip` каждого разложенного ребёнка
  (живого и призрака) с origin.y в координатах UIScrollView (`base − lead + frame.y`) и `ListFlip { list, shift,
  animation, time }`; подъём кончается на `.list`. `applyLayoutAnimations`:
  - `L = Δ ScrollPayload.shift.y` — доводки UIActor за commit (якорь, край, мгновенные прокрутки), а не Δ смещения:
    сдвиг пальца, пришедший между записью (`setContent`) и commit'ом (`syncScrolls`), — не доводка, и сообщение во время
    флинга не отбрасывает строки назад;
  - живой ребёнок с записью едет с `(usOld − usNew) + L`;
  - призрак не едет: его frame сдвигается на `L` (смещение сдвинулось на `L`) — гаснет на месте экрана и у
    прижатого к низу у низа, строки выше съезжают под него;
  - без записи (новые строки, пришедшие в окно) — со сдвигом ближайшего записанного живого соседа (предыдущего, иначе
    следующего), нет такого — 0: `L` бывает и прыжком (данные заменены у прокрученного списка), новая строка летела бы
    через экран;
  - ненулевой сдвиг — анимация смещения ноды `_ListRow` к модели, как у обычного FLIP.

- **Что выходит.** Прижатый к низу у низа, дописка — все строки окна, включая новую, едут вверх на её высоту (новая
  въезжает снизу); удаление в середине — строки ниже съезжают, призрак гаснет на месте; удаление выше якоря — строки
  выше едут вниз, ниже на экране стоят; вставка в начало у верха — прежние едут вниз; строка выросла — строки ниже
  едут.

- **ponytail.** `L` едет смещением каждой строки окна (десятки анимаций на вставку; апгрейд — анимируемый сдвиг
  anchor'а скролла в snapshot'е); `applyListFlip` — O(окно × записи); origin.y — Float (у 100k строк сдвиг может
  начаться с ошибкой до полпункта). `list insert animated` (BENCH: List 1k у низа, дописка под анимацией) — build +
  layout + snapshot 0.04 ms и 101 malloc на вставку (Mac, Release).

- **Демо.** Пузырь ленты чата — `.transition(.opacity)` внешним модификатором строки; отправка, голосовое и входящее —
  под `withAnimation(.spring(response: 0.35, dampingFraction: 0.85))`: новое сообщение проявляется и въезжает снизу
  вместе с лентой. «Удалить» в меню — строка растворяется призраком, соседи съезжают.

### 9.2. Keyframe-анимации (план 20)

- **API.** `.keyframeAnimator(trigger: some Equatable, repeating: Bool = false) { KeyframeTrack(.offsetY) { … } … }` —
  как у SwiftUI, но дорожка ведёт не значение по key path, а свойство обёртки: `KeyframeProperty` — `opacity`,
  `offsetX`, `offsetY`, `scale`, `scaleX`, `scaleY` (вокруг центра), `rotation` (градусы по часовой, как
  `rotationEffect(.degrees)`). Ключи: `LinearKeyframe(v, duration:)`, `CubicKeyframe(v, duration:)` (Эрмит с
  касательными Катмулла — Рома по времени: скорость на стыках непрерывна, в конце дорожки — 0), `SpringKeyframe(v,
  duration:, spring: .spring(…))` (пружина от значения и скорости начала отрезка, обрезанная по duration),
  `MoveKeyframe(v)` (скачок). Первый отрезок — с текущего presentation; начать с другого места — `MoveKeyframe` первым.

- **Как работает.** `_KeyframeModifier` — обёртка `.zstack` (как у `.offset`): без анимации тождество. Смена trigger (у
  `repeating` — и появление, и смена дорожек) → `RenderTree.startKeyframes` на `opacity` (paint), `.offset` (компоненты
  0/1) и `.transform` (0/1/2) обёртки: дорожки одного свойства — одна запись `AnimationTable` вида
  `.keyframes(duration:)` (наибольшая из дорожек), `KeyframeTimeline` (ключи всех дорожек одним массивом и `ends` по
  компонентам) — в `Entry.timeline`, не в `Animation`: массив внутри делал `Animation?` нетривиальной (build
  `declarative 2k` +70 %). Модель обёртки — конечные значения дорожек (компоненты без дорожки — прежняя модель): по
  концу обёртка остаётся в них; запись ставится и при конце, равном модели (0 → 100 → 0). Кадры идут tick'ом без
  пересборки view; таймлайн аллоцируется на старте, тик — 0 malloc (`keyframes 100 nodes`). `repeating` —
  `repeatForever(autoreverses: false)` по длительности таймлайна; снятый повтор ставит обёртку в конец. Reduce Motion —
  смещение и трансформ сразу в конец, opacity играет.

- **Пределы.** Только opacity, смещение и трансформ (цвет и layout-свойства — нет). Обёртка с идущими дорожками смещения
  FLIP'ом (§9.1, решение 5 плана 9) не едет: при перестановке соседей встаёт на новое место сразу, дорожки идут дальше.
  ponytail: Reduce Motion, включённый посреди повтора, его не останавливает; перезапуск повтора посреди круга (смена
  дорожек) стартует с presentation — каждый следующий круг прыгает к началу; последний `SpringKeyframe`, обрезанный до
  осадки, в конце встаёт в цель скачком — берите `duration` не короче осадки пружины; `sample` — O(ключей) на кадр,
  пружины пересчитываются.

- **Демо.** Двойной тап по пузырю чата: ❤️ летит по параболе к углу пузыря — `offsetX` linear, `offsetY` cubic вверх и
  вниз, `scale` пружинный пульс, — затем стоит в углу. Обёртка живёт всегда (пустая без лайка), триггер — счётчик лайков
  строки: снятие ❤️ не летит.

### 9.3. Completion и FLIP листа (план 21)

- **API.** `withAnimation(_:completionCriteria:_:completion:)`, `AnimationCompletionCriteria { logicallyComplete,
  removed }` — как у SwiftUI. completion — на UIActor, когда все записи `AnimationTable` этой транзакции (свойства,
  переходы и призраки, FLIP, keyframes по trigger) логически прошли (`.logicallyComplete`: кривые — задержка + повторы ×
  длительность, пружина — response, вечный повтор — ∞) или сняты (`.removed`: осели, перебиты, ушли с нодой). Нечего
  анимировать — на следующем commit'е тронутой сцены; ни одна сцена не тронута — ближайшим ходом UIActor.
- **Как работает.** У `Animation` внутренний `group: UInt32` (0 — без completion; stride записи прежний, 72): его
  получают все записи транзакции без отдельной проводки, `.animation(_:value:)` внутри — тоже (группа внешней, как у
  SwiftUI). Повторяющиеся keyframes — группа 0: спиннер, вставленный транзакцией, не держит её completion вечно.
  `AnimationCompletion` (группа, критерий, действие, счёт сцен) берёт сцена, получившая изменение в транзакции;
  `commit()` после tick/rebuild/layout/FLIP зовёт `settleCompletions` (и на тихом commit'е) — нет незаконченных записей
  группы: сцена отпускает, последняя ставит действие в `hooks.enqueue` — оно идёт в `drain()` после publish, не посреди
  реконсиляции. `isPending(group:removed:at:)` — индексный `while`, без аллокаций.
- **FLIP листа.** Смена props текста или собственного размера картинки (символ) у существующей ноды под анимацией (не
  Reduce Motion) зовёт `recordLayoutAnimation(parentNode)` до смены — тот же подъём до `.list`, что у `place`: строки
  `List` ниже съезжают плавно, сам лист меняется скачком.
- **Пределы.** Двойной completion, если body синхронно зовёт `scene.commit()` и ничего не анимирует; сцена, ушедшая с
  незакрытым completion, его теряет; `withAnimation(nil) {} completion:` теряет группу у `.animation(value:)` внутри.
- **Демо.** Чат: «Удалить» удаляет строку в completion растворения (без `Task.sleep`). Лента: сердце двойного тапа
  уходит из дерева в completion своих keyframes; «ещё» — смена `lineLimit` под пружиной, посты ниже едут FLIP'ом; зум и
  hero подменяют оверлей обратно на страницу строки и открывают просмотр в completion `.removed` (пружина осела — стык
  без скачка).

### 9.4. TimelineView (план 22)

- **API.** `TimelineView(.animation) { context in … }`, `.animation(minimumInterval: Double? = nil, paused: Bool =
  false)` — как у SwiftUI, только расписание `.animation` (`AnimationTimelineSchedule`). `TimelineViewDefaultContext`:
  `time` — host time кадра (база `CACurrentMediaTime()` и `CMClockGetHostTimeClock()`: прогресс по часам видео считается
  напрямую), `date` — он же настенными часами. `cadence` нет.
- **Семантика.** Пока `TimelineView` в дереве и не `paused`: на каждом commit'е, где время кадра сдвинулось вперёд
  (`now > previous` в `Scene.commit`), содержимое пересобирается с `context.time == now` — временем показа кадра,
  который этот commit собирает (у vsync-commit'а — `nextFrameTime` render thread'а). Пока есть хоть одна активная,
  сцена просит кадры (`setAnimating` получает `|| реестр не пуст`): частота — частота display link (120 Гц на ProMotion
  с ключом plist, 60 — на 60 Гц экране, ниже — под Low Power Mode). `minimumInterval` — кадр пропускается, пока с прошлой
  сборки прошло меньше `minimumInterval − 1 мс`. `paused` — кадры не просит, собирается только с родителем (со временем
  его commit'а); смена `paused` действует со следующего commit'а. Пересобирается только элемент `TimelineView` — body
  предков не зовётся, Equatable-дети внутри содержимого пропускаются по `_isEqual`. Кадровая пересборка — без транзакции,
  `.animation(_:value:)` внутри работает как обычно. Headless-сцена кадров не получает: пересборка — на commit'ах с новым
  временем, которые заводит тест.
- **Как работает.** `TimelineView` — примитив без ноды с боксом (`TimelineBox`: последнее значение view, время прошлой
  сборки, `minimumInterval`). Активная — в реестре `SceneHooks.timelines` по индексу элемента (слот не переезжает до
  `free`, `willFree` снимает запись); родитель пишет и снимает запись (`paused`) в `_reconcile`. `Scene.commit` после
  tick'а анимаций и до цикла build → layout метит активные `elements.markNeedsBuild` напрямую (`invalidate` во время
  прохода отложил бы пометку в pending); `rebuildDirty` доходит до них по `hasDirtyChild`, бокс пересобирает содержимое
  по сохранённому значению с курсорами прохода, как `ViewBox.rebuild`. Сцена без `TimelineView` платит две проверки
  пустоты реестра: в теле `commit` и в `defer` с `setAnimating`.
- **Стоимость.** Пересборка поддерева на каждом кадре: держите содержимое маленьким (кольцо, счётчик), неизменное —
  Equatable-view или вне `TimelineView`. Как только от времени меняется paint содержимого, каждый кадр, как у любой
  анимации, заново строит и snapshot на UIActor, и display list на render thread. `minimumInterval` сокращает
  пересборки, но не кадры: пока `TimelineView` активна, сцена просит каждый vsync, и commit'ы между пересборками
  тихие; кадры по сроку следующей сборки — план 23 (vsync-hop сообщает срок). `timeline frame` (BENCH: List из 60 строк
  текста + кольцо `Circle().trim`) — commit кадра (пометка + build + layout + snapshot) 0.003–0.004 ms (headless-сцена
  на Mac, Release), 0 malloc: оболочка `Reconciler` под swap — `ElementStore(shell:)` без таблицы окружений.
  Хостированный симулятор (Release, настоящий `BlinkHostView`): hop на UIActor 16–26 µs в среднем, commit 21–26 µs. На
  устройстве к кадру — `Task` vsync-commit'а (ponytail в `Scene.vsync`).

## 10. Текст

Shaping на UIActor через CoreText: `CTTypesetter` для переносов, `CTLine` для
строк. Кэш измерений по ключу (hash attributed string, max width). Глифы
растеризуются `CTFontDrawGlyphs` в `CGBitmapContext` и кладутся в
skyline-атлас: alpha для обычных, RGBA-регион для цветных эмодзи. Ключ (font,
glyph, scale, subpixel offset с шагом 1/3 px). Атлас грузится в текстуру
инкрементально по dirty-регионам. Accelerate: vImage для premultiply и
конверсии.

Картинки декодируются в фоне через ImageIO downsampling в целевой размер,
vImage для premultiply.

Атрибутированный текст (план 15): спаны — диапазоны UTF-16 с атрибутами
(начертание, курсив, моноширинный, цвет, фон-подсветка, подчёркивание,
зачёркивание, ссылка), непересекающиеся и по возрастанию. Шейпинг заводит
свой `CTFont` на спан (замена веса/курсива/дизайна/размера у шрифта текста) и
пишет цвет глифа индексом в палитру уникальных цветов текста: 0 — цвет
текста (paint.fill ноды, анимируемый: базовый цвет `Text.foregroundColor`,
без него — окружения), k ≥ 1 — свой цвет спана. Оформление
(фон, подчёркивание, зачёркивание) — не часть глифов, а прямоугольники в
координатах текста; рисуются вместе с текстом в одном op'е — фоны до глифов,
линии после. Выравнивание строк (leading/center/trailing, в RTL края
меняются местами) и межстрочный интервал — из окружения
(`.multilineTextAlignment`/`.lineSpacing`); хвост последней строки (время в
пузыре чата) — `trailingReserve(width:height:relativeTo:)`: влезает на последнюю
строку — блок шире на резерв, не влезает — под резерв шейпер добавляет строку.
Резерв должен следовать шрифту хвоста: он задан при `.large`, а `relativeTo:`
(стиль шрифта времени) масштабирует его по Dynamic Type тем же отношением, что
`Font(size:relativeTo:)`. Текст с прозрачным цветом окружения, но с видимыми
цветными спанами рисуется; эмодзи в нём видны и вне спанов (принятое
отклонение: цветные глифы тинтуются только альфой). `lineLimit` усекает
последнюю строку на конце её абзаца: дальше есть текст — «…».

Ссылки — цели жестов, а не единый hit-op текста: у каждого куска ссылки
(строка могла разбить её переносом) — свой hit-op по рамке глифов, id — из
`ElementStore`. Тап зовёт обработчик ближайшего `.onLinkTap(perform:)` над
текстом; без него ссылка для касаний — обычный текст, и её hit-op'ы в дерево
не публикуются вовсе (тап уходит предку по правилу hit-теста §7). Долгое
нажатие по ссылке — туда же, предку: у ссылки как таковой обработчика долгого
нажатия нет. Отличие от SwiftUI: там `.onOpenURL` — обработчик ССЫЛОК,
ОТКРЫТЫХ В ПРИЛОЖЕНИЕ (deep link), а перехват тапа по ссылке в тексте —
отдельный механизм, `.environment(\.openURL, OpenURLAction { … })` с `URL`.
Blink покрывает только вторую роль: `.onLinkTap` получает строку цели ссылки
на тап внутри текста; входящие deep link'и — не его (их принимает приложение
средствами UIKit).

View-слой: `Text + Text` склеивает строки и сдвигает спаны второго слагаемого
на длину первого; модификаторы (`.bold()`, `.italic()`, `.monospaced()`,
`.foregroundColor(_:)` на `Text`, `.underline(_:color:)`,
`.strikethrough(_:color:)`, `.highlight(_:)`, `.link(_:)`) ставят атрибут на
весь текст, доливая только незаданные поля — внутренний (более узкий) спан
побеждает. `.foregroundColor(_:)` на `Text` — не спан, а базовый цвет (индекс
0): смена анимируется и не шейпит заново; `+` с разными базовыми цветами
переводит цвет каждой части в спан на неё, у склейки базового цвета нет. `Text(AttributedString)` переводит `inlinePresentationIntent` и
`link` (плюс свой `BlinkAttributes` для цвета/фона), `Text(markdown:)` —
только инлайновая разметка (`**bold**`, `*italic*`, `` `code` ``,
`[текст](url)`).

Анимированные картинки (план 17). `AnimatedImage` — лист `.image` с битом анимации в payload (бит 30). `ImageStore`
декодирует все кадры и задержки показа (GIF/APNG/WebP, `ImageIO`: `kCGImagePropertyGIFDictionary`/`APNG`/`WebP`,
`DelayTime`) в свой атлас-грид — одна текстура в одном слоте `TextureTable` на картинку (≤ 120 кадров, вся сетка с
пустыми ячейками ≤ 16 МБ, сторона ≤ 8192 — дальше каждый n-й кадр, ponytail). Один оставшийся кадр или многокадровый
файл без словаря GIF/APNG/WebP (ICO/TIFF/HEIF) — статичная картинка. `resolve(id, time:)` отдаёт ячейку кадра (uv) по
`time mod` суммарной длительности цикла. `SnapshotSource.nextFrame` хранит ближайшее время смены кадра среди
анимированных картинок прошлого DisplayList (min по видимым) и перестраивает кадр, когда время показа строящегося кадра
(`context.presentationTime`) доходит до этой границы, — чисто на render thread, без обращения к UIActor; картинка вне
экрана (culling) не тикает. Внутри группы-слоя — так же: слой перерисовывается с каждым построенным кадром.

Видео (план 17). `VideoLayer(player: AVPlayer, gravity:)` — лист `.image` с битом видео (бит 29) и id в
`VideoRegistry` (процесс-глобальный реестр, как `ImageRegistry`, держит `AVPlayerItemVideoOutput` на `player.currentItem`);
плеером (play/pause, звук, AirPlay, PiP) управляет приложение. Render thread на кадр с видео в кадре: `output.itemTime(forHostTime:)`
на время показа → `hasNewPixelBuffer` → `copyPixelBuffer` → `CVMetalTextureCacheCreateTextureFromImage` (BGRA) в
свежий слот на каждый новый кадр; прежний отставляется на `TextureTable.reuseDelay` построенных кадров вместе с pixel
buffer'ом (argument buffer без версий: перезапись слота подменила бы текстуру кадрам в полёте) — у играющего видео
≤ reuseDelay + 1 слотов. Поворот дорожки (`preferredTransform`, кратный 90°) — транспонирование uv (бит 31 `slot`) и
размера кадра квада, тоже на render thread. `SnapshotSource.nextFrame` перестраивает кадр, когда у видео прошлого
DisplayList есть новый pixel buffer к времени показа (`hasNewPixelBuffer`; вытянутый кадр ждёт сборки — один опрос на
видео за кадр), `player.rate` не читается: играет — по частоте видео, на паузе — нет. Последний выданный кадр хранится
в записи реестра: новый store (re-attach сцены — новый Renderer) и видео, вернувшееся на экран, показывают его и на
паузе. Видео, не резолвившееся 120 построенных кадров (смонтировано, но вне экрана), отпускает слот и буферы. Смена
item'а (`AVPlayerLooper` — на каждом цикле) переносит output; поворот уже известного asset'а публикуется сразу, без
загрузки. Удаление ноды (и уход сцены) снимает output с item'а и запись реестра.

### 10.1. Свои шрифты (план 21)

- **API.** `Font.custom(_ family: String, size: Float, weight: Float = 400, relativeTo: TextStyle? = nil, italic: Bool =
  false)`; `Font.family: String?` входит в `Hashable` — ключ `FontTable.byDesc` и хэш `TextProps`. `resolved(for:)`
  меняет только размер и стиль (семейство, вес, курсив сохраняются) — Dynamic Type как у системного.
- **`makeCTFont`.** С семейством — дескриптор `kCTFontFamilyNameAttribute` +
  `kCTFontTraitsAttribute[kCTFontWeightTrait]` (та же шкала веса) → `CTFontCreateWithFontDescriptor`. CoreText вернул другое семейство (сравнение без регистра) —
  системный шрифт и одна строка лога на семейство (`FontTable.State.missingFamilies`). Курсив: есть начертание
  (`CTFontCreateCopyWithSymbolicTraits(.italic)`) — оно, нет — синтетический наклон матрицей `c = 0.2126` (tan 12°);
  тот же путь и у системного без курсива. Семейство + `.monospaced` (спан кода) — системный моноширинный, как у SwiftUI.
  Вес и курсив спанов работают без правок шейпера; атлас глифов ключуется слотом шрифта, матрица учтена в
  `CTFontGetBoundingRectsForGlyphs` — наклонённый глиф не обрезается.
- **Регистрация файлов шрифта** — приложение (`CTFontManagerRegisterFontsForURL`).
- **Демо.** Лента — «Avenir Next» на корне (`.font(FeedFont.body)`), подписи, вордмарк, бейджи; символы берут из
  окружения только размер и вес.

### 10.2. Картинки: иконки, fill, проявление, передекод; видео по плееру (план 21)

- **Payload.** К битам §6 (31 fit, 30 анимированная, 29 видео) добавлены 28 — fill, 27 — шаблон, 26 — проявление;
  потолок `ImagePayload.maxID` — 2^26 − 1 (оба реестра берут его символом).
- **Fill.** `Image.scaledToFill()`/`AnimatedImage.scaledToFill()` (последний вызов fit/fill побеждает): покрыть рамку,
  лишнее срезать по центру через uv внутри своих uv (у анимированной — внутри ячейки атласа), как `VideoLayer` с
  `.fill`, без `.clipped()`. Запрос декода покрывающий: первый — декодер считает по размеру исходника, дальше
  `max(maxPixel, px.y · w/h, px.x · h/w)` по готовой текстуре.
- **Иконки.** `Image(systemName:)` (по умолчанию вписан и шаблон; размер и вес — шрифта окружения при реконсиляции,
  Dynamic Type), `Image(_ name:, bundle:)` из asset catalog (оригинал; прежний `Image(named:)` — файл бандла),
  `.renderingMode(.template|.original)`. `ImageSource.symbol(name:pointSize:weight:)`/`.asset(name:bundlePath:)` —
  через тот же `ImageRegistry`, очередь декода, состояния и LRU; растр — `UIImage` в BGRA-контекст декодера
  (`UIGraphicsPushContext`), размер — пиксели рамки; на macOS — AppKit (тесты). Свой размер символа —
  `LayoutProps.maxSize` (`c.constrain(own)`), кэш по (имя, размер, вес); неизвестное имя — нулевой размер и одна строка
  лога. Шаблон: декодер белит растр (B = G = R = A), ключ записи — с битом шаблона, цвет — `paint.fill` ноды из
  `foregroundColor` окружения (анимируется) → `FrameSnapshot.imageTints` (по записи на шаблонный op) → `tint` квада;
  шейдер прежний. Поток: создание `UIImage` (`UIImage(systemName:)`, `UIImage(named:in:with:)`) и
  `UIGraphicsPushContext` + `draw` потокобезопасны по SDK (`UIImage` — `NS_SWIFT_SENDABLE`, не UI-актор) и документации
  Apple — их зовут воркеры декода; объекты семейства `UIView` по-прежнему только на main (§3). Следствие для вида: у
  воркера нет trait collection — берутся светлые варианты. Пределы: тёмные варианты каталога и динамические
  многоцветные символы — светлые (трейты потока декода); у `Image(systemName:)` нет подписи по умолчанию (у SwiftUI —
  из символа) — кнопкам нужна своя.
- **Проявление.** `.fadeIn(duration: Double = 0.2)`: картинка, не готовая к первому показу своего квада, после декода
  проявляется за `duration`; готовая заранее (prefetch строк) — сразу. Только render thread: длительность — в боковой
  таблице дерева `RenderTree.imageFades` → `FrameSnapshot.imageFades` (по записи на op с битом); `ImageStore` помнит
  `missed` (квад был виден без картинки) и время первого показа `shown`; `DisplayListBuilder` умножает альфу квада на
  `min(1, (time − shown) / duration)` и держит `nextImageFrame` до конца — UIActor о готовности не узнаёт. BENCH `media
  20 fade` — 0 аллокаций на кадр.
- **Передекод.** Запрос не меньше 1.5× запрошенного прежде (`2·want ≥ 3·asked`) — новый декод под тем же ключом (биты
  шаблона и анимации сохраняются); старая текстура рисуется до готовности новой, подмена сохраняет `shown` (второго
  проявления нет). Неудача (нет слота, текстуры) — остаётся старая, запрос считается исполненным (без декода на каждом
  кадре).
- **Видео по плееру.** `VideoRegistry` — одна запись на `AVPlayer` (`ObjectIdentifier`) со счётчиком слоёв: второй
  `VideoLayer` того же плеера получает тот же id — тот же output, последний кадр (`last`, и на паузе) и поворот; снятие
  последнего слоя снимает output. `VideoBox` отпускает ссылку ровно раз (`willFree`, затем `deinit` — no-op). Output
  отдаёт новый буфер одному читателю: store, у которого буфер забрал другой (вторая сцена того же плеера), берёт `last`
  на своём опросе. `DisplayList.videos` — без повторов: опрос раз на плеер. Передача работает только между
  одновременно живущими слоями: оверлей показывает плеер, пока слой строки в дереве (скрыт `.opacity(0)`), а не
  заменён плашкой в том же commit'е.
- **Демо.** Фото и аватары — `scaledToFill().fadeIn()`, GIF — `AnimatedImage` (под Reduce Motion — первый кадр), кнопки
  — SF Symbols-шаблоны с подписями; зум, hero и просмотр показывают видео тем же плеером, что строка (`FeedPlayers`).

## 11. Accessibility и острова

Host view отдаёт `accessibilityElements`: `UIAccessibilityElement` на ноду с
label/traits, frame из snapshot. Пересобирается на main после
layout-изменений с throttle.

Острова — аналог `UIViewRepresentable`: реальные `UIView`, host позиционирует
их на main по frames из snapshot. Всегда поверх Metal — известное ограничение.

Самоизмеряемые острова (план 16): `UIViewRepresentable.sizeThatFits(_ proposal: SIMD2<Float>, uiView:) ->
SIMD2<Float>?` — по умолчанию `nil` (остров заполняет constraints, как раньше). `proposal` — (предложенная листу
острова ширина из layout, `∞`); без границы по ширине — ширина host'а (не рамка острова: рамка в первом ответе не
должна запирать его по ширине текста). Host зовёт его на main после `updateUIView`, при смене предложенной ширины и по
`BlinkIsland.invalidateSize(_ view: UIView)` (статический вызов, который поднимается по `superview` до host'а) —
последнее нужно, когда содержимое острова меняется изнутри UIKit (набор текста в `UITextView`) без нового значения
`View`, и ждать круга через UIActor и обратно означало бы кадр задержки на каждый символ. Результат уходит
`Scene.setIslandSize(id, size)` (UIActor, id — острова, не нода: слоты нод переиспользуются). Лист `.island` с
известным размером раскладывается по нему (`c.constrain(size)`), без размера — заполняет (`c.biggest`). Смена
размера — relayout следующего commit'а (кадр задержки, ponytail); удаление острова снимает запись размера.

### 11.1. VoiceOver: идентификаторы, действия, ссылки, модальность (план 18)

- **Идентификатор.** `.accessibilityIdentifier(_:)` пишет `AccessibilityProps.identifier` →
  `UIAccessibilityElement.accessibilityIdentifier` (VoiceOver его не читает — только Maestro и XCUITest, как `id`).
  Один такой модификатор без других `.accessibility*` в цепочке не создаёт элемент: это нода-контейнер
  (`AccessibilityProps.container`), и id получают элементы её поддерева без своего (ближайший вложенный
  идентификатор-контейнер побеждает). Скролл и остров, как в SwiftUI, получают id сами, и на них наследование
  останавливается: строки скролла и UIKit-поддерево острова внешний id не получают. Host ставит его
  `BlinkScrollView` всегда, а view острова — только пока её собственный `accessibilityIdentifier` nil (id из
  UIKit-кода острова побеждает). При слиянии частей во владельца identifier, value и hint — первое непустое:
  сперва владелец, затем части в порядке обхода.

- **Адресная активация.** `AccessibilityItem.target: UInt32` — hitID цели тапа, которая сделала ноду элементом (или
  частью, слившейся во владельца по тому же правилу «первое непустое»); 0 — цели нет. `accessibilityActivate`
  проверяет цель в последнем snapshot'е (`SnapshotSource.hasTapTarget`) и, если она жива, шлёт ей `.tap` через
  `scene.dispatch` с точкой в центре элемента — не тап в центре элемента через hit-test, который достался бы цели,
  случайно оказавшейся поверх (перекрытие). Цели нет или она пропала за throttle (≤ 0.1 с) — старый путь: тап в
  центре через hit-test сцены, как палец; успех — только если там что-то нашлось.

- **Пользовательские действия, escape, magic tap.** `.accessibilityAction(named:_:)` делает ноду элементом, как
  `.accessibilityLabel`, и добавляет `UIAccessibilityCustomAction` в ротор «Действия» (порядок — порядок объявления).
  `.accessibilityAction(.escape, _:)` и `.accessibilityAction(.magicTap, _:)`, взятые одни (без имени, подписи или
  другого трейта в цепочке), ноду элементом не делают — она контейнер: `FrameSnapshot.AccessibilityItem.Kind
  .container`, записи `[k, k.end)` — его поддерево. У элемента внутри контейнера без своего escape/magic tap их берёт
  ближайший контейнер, у которого они есть (свой — первым в списке, `accessibilityPerformEscape`/
  `accessibilityPerformMagicTap` берут первый подходящий); нет ни у элемента, ни у контейнеров выше — false, UIKit
  спрашивает контейнеры дальше по цепочке `accessibilityContainer`. Обработчики живут в реестре жестов
  (`AccessibilityActionBox` в `ElementStore`, как боксы жестов), в `AccessibilityProps.actions` — только id, вид и имя
  (props остаются `Equatable, Sendable`). Событие — `GestureEvent(kind: .accessibilityAction, target: id)`; маска
  действия пустая, поэтому обычный тап по точке никогда не попадает в цель действия.

- **Ссылки текста как действия.** Текст со ссылками, у которого есть `.onLinkTap`, даёт элементу-владельцу действия
  «Ссылка: <видимый текст ссылки>» — по одному на ссылку, после пользовательских действий. Активация действия шлёт
  `.tap` цели ссылки (как палец), с той же проверкой живости цели в snapshot'е, что у targeted-активации. Ссылка,
  срезанная усечением (`.lineLimit`), не становится действием: список ссылок в snapshot'е — только те, у которых в
  `ShapedText` осталась хотя бы одна отрисованная часть.

- **Модальность.** `.accessibilityAddTraits(.isModal)` — новый трейт (не отображается в `AccessibilityTraits.uiKit`:
  на iOS это не трейт элемента, а поведение host'а). Один, без других трейтов/подписи в цепочке — нода-контейнер, как
  одинокий `.accessibilityIdentifier`; в паре с `.escape` — тоже контейнер (оба флага независимы). `AccessibilityItem
  .modalRange` берёт диапазон последней в pre-order верхнеуровневой (`owner == -1`) записи с этим трейтом — «топовый
  оверлей выигрывает» для вложенных/составленных модалок без явного стека. Пока модалка открыта, host отдаёт VoiceOver
  только её диапазон (`resolve(_:in:)`): скроллы и острова внутри — как обычно, снаружи не попадают в ответ вовсе и
  потому не получают записей в зеркале (`UIScrollView.accessibilityElements` пуст, острова нет среди элементов host'а)
  — отдельного прохода скрытия нет. Модалка внутри `ScrollView` не теряет достижимость: `resolve` предваряет диапазон
  записями `.scroll` всех объемлющих скроллов (от внешнего к внутреннему) — иначе дверь к содержимому (сам
  `UIScrollView`-миррор) выпала бы из `hostElements`, хотя фильтр самого диапазона верен. Элементы, выпавшие из
  зеркала (под модальным, снятые, ушедшие за экран), host разоружает: VoiceOver может ещё держать объект, но активация
  и действия вернут false. Escape и magic tap через границу модального не наследуются: элемент оверлея без своих не
  получает их от контейнеров снаружи — внешнее «назад» не должно срабатывать из меню, magic tap режется вместе с ним
  ради простоты правила (нужен внутри — оверлей ставит свой). Смена модальности (появление, уход или смена оверлея) →
  `.screenChanged` с первым элементом поддерева (запись-элемент, не скролл и не остров; элементов нет — `nil`); на
  закрытии — `nil` (не «то, что было в фокусе раньше»: host его не отслеживает).

- **Объявления.** `AccessibilityNotification.Announcement(_ text:).post()`, как в SwiftUI: nonisolated, прыгает на
  main и там — `UIAccessibility.post(notification: .announcement, argument:)`, только если `UIAccessibility
  .isVoiceOverRunning`; на macOS — no-op. Объявление глобально (UIKit не привязывает его к окну) — ни сцены, ни
  `@Environment` не нужно, в отличие от `openURL`-подобного паттерна (в Blink такого паттерна нет — YAGNI).

- **Разрывы с SwiftUI.** Вида `.default` у действия нет: активация — собственная цель тапа элемента (адресная
  активация, решение 2), и привычный `.accessibilityAction { … }` без вида в Blink не компилируется — это намеренно,
  а не молчаливое переопределение. `AccessibilityActionKind` — enum (`named(String)`, `escape`, `magicTap`), а не
  struct, как в SwiftUI: добавление вида позже сломает исчерпывающие `switch` клиента. `.isModal` назван по SwiftUI,
  остальные трейты Blink — по UIKit (`button`, `header`, `staticText`).

- **Демо (`Demo/Sources/ChatDemo.swift`).** Пузырь сообщения — один VoiceOver-элемент с действиями «Ответить»,
  «Нравится»/«Убрать реакцию», «Меню» (те же обработчики, что у свайпа/двойного тапа/долгого нажатия) и ссылками как
  действиями (через `.onLinkTap` на всём экране чата). Действия — на тесной внутренней `ZStack` пузыря, а не на
  внешнем `HStack` со `Spacer` вокруг него: иначе рамка слитого элемента растянулась бы на всю строку List, и
  адресная активация/фоллбэк-тап в центре целили бы не в пузырь. Меню долгого нажатия и просмотр фото — `.isModal` +
  `.accessibilityAction(.escape)`, закрывающий их тем же способом, что и тап по затемнению/фото. Входящее сообщение
  публикует `AccessibilityNotification.Announcement("Новое сообщение: <текст>")` (API сама проверяет VoiceOver).
  GIF-сообщение — `.accessibilityLabel("GIF")` и трейт `.image`; кружок-видео — `.accessibilityLabel("Видеосообщение")`
  и `.accessibilityValue("Воспроизводится"/"Пауза")`, активация — его собственный tap-target (play/pause) через
  адресную активацию. Кольца сторис и загрузки — декоративные фигуры без подписи и без цели тапа: элементов не
  создают. `accessibilityIdentifier` — на поле ввода (`chat-field`: остров, id ставит его UIKit-код в
  `updateUIView`; `.accessibilityIdentifier` на острове дал бы тот же результат), кнопках отправки (`chat-send`) и
  записи голосового (`chat-record`), «Вниз» (`chat-down`) и фото (`chat-photo`, общий у всех миниатюр).

### 11.2. Демо-лента: оверлеи и доступность (план 21)

- **Сцена `feed`** (`Demo/Sources/FeedDemo.swift` — модель, экран и состояние; `FeedRows.swift` — строки;
  `FeedOverlays.swift` — оверлеи): лента по инвентарю Stratoapp на API плана 21. Оверлеи — в корневом `ZStack` экрана,
  в его координатах: рамки строк (`.onGeometryChange` медиа и ⋯, координаты сцены) минус начало корня.
- **Зум щипком.** Первый `pinchChanged` поднимает страницу в оверлей по рамке медиа; тем же commit'ом она прозрачна в
  строке (`.opacity(0)`, в дереве — слой видео жив). Масштаб [1, 4] вокруг точки начала щипка, сдвиг — за центром
  касаний, затемнение до 0.8 (полное к ×2). Отпустил — пружиной назад, оверлей снимается в completion `.removed`.
- **Hero и просмотр.** Тап по странице: копия разложена по рамке медиа просмотра и публикуется в позе источника,
  `.onAppear` запускает полёт (анимации нужна нода, нарисованная в старой позе); completion открывает просмотр, а
  просмотр, встав на страницу (`scrollTo(x:)` в `.onAppear`), снимает копию тем же commit'ом. Закрытие (жест, кнопка,
  escape) листает строку на страницу просмотра и отправляет копию из позы отпускания в рамку строки. Место медиа в
  просмотре — раскладкой (отступом), не `.offset`: зеркало `UIScrollView` карусели стоит там же.
- **Шторка комментариев** — детенты 0.5 и 5/6 (сдвиг `offset`, высота — 5/6); нижняя вставка списка — скрытая под
  экраном часть, последние комментарии доезжают до края. **Меню ⋯** — стеклянная карточка 220 pt у кнопки (под ней,
  если помещается), переход — масштаб от угла у кнопки.
- **Доступность.** Все оверлеи, кроме зума и копии hero (`accessibilityHidden`), — `.isModal` + escape; подложки —
  `accessibilityHidden`. Пилюля-вордмарк — действие «Обновить» (к началу и обновление, объявление «Лента обновлена»);
  своя сторис — значение «N %» кольца загрузки и действие «Новая история»; шапка шторки — значение
  «наполовину»/«развёрнута» и действия «Развернуть»/«Свернуть»/«Закрыть»; «ещё» — касание 44 pt при прежнем месте
  (рамка 44 и отрицательный отступ). Maestro `feed.yaml` (взаимодействия, отдача края, страница карусели после окна
  List) и `feed-a11y.yaml` (идентификаторы, подписи и значения, меняющиеся с состоянием); пользовательские действия
  Maestro не вызывает — их видно в `axe describe-ui` (`custom_actions`).
- **BENCH** `feed 60 posts` (Mac, Release): build + commit 0.59 мс, кадр прокрутки — медиана 0.007 мс, 0 аллокаций;
  тихий commit — 0; display list кадра только смещения — 0 аллокаций, 194 квада.

### 11.3. Нативный ввод текста (план 25)

`TextField`, `SecureField` и `TextEditor` монтируют `UITextField` или `UITextView`. UIKit владеет документом во время
редактирования, IME, выделением и нативным accessibility-элементом. `TextFieldBox` на UIActor владеет актуальным
binding, действиями и поколением модели. Правки текста и выделения, фокус, submit и жесты проходят через одну FIFO
сцены. Подтверждение содержит сессию, эпоху и номер правки. Программная замена создаёт новое поколение, а во время
marked text применяется после завершения композиции.

`@FocusState` хранит Bool или optional identity на UIActor. Native view получает токен и версию запроса. Запрос
ожидает установки в окно и появления поля, снятие запроса отменяет ожидающий фокус. Teardown снимает фокус перед
инвалидацией сессии. Вертикальный `TextField` растёт до `.lineLimit`, затем прокручивается внутри. У `TextEditor`
размер задаёт layout. Подтверждение без смены документа и настройки не запускает повторное измерение.

Для композера `onTapGesture(submitting:clearingText:perform:)` синхронно снимает документ и освобождает поле для
следующего черновика на main. UIActor принимает старые правки, затем подтверждает сброс binding и передаёт
отправленную строку текущему обработчику. Касание и accessibility-активация проходят через одну функцию host.
Клавиша Return отправляет однострочное поле. В вертикальном поле и `TextEditor` она вставляет перенос.

Документация и матрица проверок в [плане нативного ввода](../plans/2026-10-01-text-input.md).

## 12. Диагностика и тесты

- `os_signpost` на каждой стадии: build, layout, snapshot, encode, present.
- Отладочный оверлей с мс по стадиям и fps.
- XCTest performance-тесты на трёх фиксированных сценах: 20k статичных rect;
  2k text-лейблов с re-layout каждый кадр; список 100k элементов при скролле.
  Пороги из таблицы в разделе 1.
- Unit-тесты на layout и reconciliation (чистые функции, без Metal).
- Replay-тест: записанные входы → прогон кадров → сравнение snapshot'ов.
- Assert «0 аллокаций за кадр» на статичной сцене.

## 13. Подпроекты и порядок

Каждый получает свой спек и план.

1. **Renderer core**: host view, `CAMetalDisplayLink`, instance-буферы, rect
   SDF shader, textured quad, scissor, opaque-first, бенчмарк-стенд.
2. **RenderTree + layout**: SoA-дерево, flex layout, dirty tracking, кэш
   constraints, сборка snapshot с culling.
3. **Декларативный слой**: `View`, result builder, `ElementStore`,
   reconciliation, `@State`, `ForEach`, коалесцирование.
4. **Текст**: shaping, глиф-атлас, кэш измерений, эмодзи, декод картинок.
5. **Скролл, List, input**: скрытые `UIScrollView`, виртуализация, prefetch,
   жесты, hit-test.
6. **Анимации**: `AnimationTable`, spring, `withAnimation`.
7. **Accessibility + острова**.

После 1–3 фреймворк уже пригоден для интерфейсов из прямоугольников и
картинок.
