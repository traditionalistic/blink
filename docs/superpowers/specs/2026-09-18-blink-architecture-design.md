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

Что отложено во v2: ввод текста, macOS, инкрементальные GPU-буферы, полный
Environment, параллельный layout и shaping. Rounded clip — сделан аналитически
(SDF, план 11), не отложен. Opacity-группы, blur и материал подложки — сделаны
слоями кадра (offscreen-текстуры, план 12).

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
изменились, кадр не рисуется вообще.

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

## 6. Рендер-примитивы и батчинг

Три типа инстансов:

- **Rect**: bounds, 4 радиуса, fill (цвет или линейный градиент), border,
  shadow. Fragment shader считает SDF rounded rect, антиалиасинг без MSAA.
- **Textured quad**: bounds, texture slot, uv, tint. Картинки и глифы. Бит 31 `slot` — `transposeUV` (поворот
  дорожки видео на 90°/270°, план 17), шейдер его маскирует. Payload картинки (`ImagePayload`): бит 31 — fit, 30 —
  анимированная, 29 — видео; `ImageID ≤ 2^29 − 1` (потолок держат `ImageRegistry` и `VideoRegistry`).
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
пропускается. `@State` читает и пишет через handle в текущий store (task-local
контекст на время `body`). Мутация помечает элемент `needsBuild` и планирует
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
