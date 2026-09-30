# Лента Stratoapp на Blink: что воспроизводится, что нет

Дата: 2026-09-29, Blink main `405b86e` (подпроекты 1–20). Эталон — инвентарь ленты
`docs/superpowers/analysis/2026-09-29-stratoapp-feed-inventory.md` (72 возможности; сама лента — SwiftUI `ScrollView` + `LazyVStack`, не Texture).
Прошлый разбор чата: `docs/superpowers/analysis/2026-09-27-chat-readiness-final.md`.

Пути в доказательствах — от `Sources/Blink/`, если не сказано иначе. Тесты — `Tests/BlinkTests/…`.

Оценки:
- ✅ — есть во фреймворке;
- 🟡 — делается обходом или частично;
- ❌ — нет во фреймворке;
- «приложение» — не задача фреймворка.

## 0. Коротко

> Обновление 2026-09-30: подпроект 21 закрыл §3 п. 1–8, 10–12, 14–20 и часть 22; отложены п. 6б, 9, 13, 21, 22
> (кроме `.overlay`). Итог по пунктам — §4.

Ленту на Blink собрать можно. Работают:
- виртуализированный `List` со строками разной высоты;
- геометрия и фазы скролла;
- самодельный pull-to-refresh по резинке;
- горизонтальные скроллы внутри строк: сторис и пейджинговая карусель;
- pull-to-create-story по резинке горизонтального скролла;
- видео в Metal с поворотом дорожки;
- pinch, двойной тап, keyframes, стекло, переходы;
- rich text со ссылками;
- accessibility.

Настоящий блокер один: нет своих шрифтов. Вся типографика Stratoapp — Manrope (`ThemeKit/Fonts.swift`,
`Typography.korpu`), а `Font` Blink умеет только системный SF.

Важные пробелы — то, что лента делает на каждом экране:
- картинки не умеют aspect-fill, `.aspectRatio` нет;
- иконок из asset catalog и SF Symbols нет, шаблонного тона тоже;
- у картинки нет сигнала «готова», поэтому нет кроссфейда 0.2 с;
- передача видео между двумя `VideoLayer` показывает пустые кадры;
- внутренний горизонтальный скролл не отдаёт жест объемлющему `.onDrag` у края (интерактивный dismiss, шторка со
  списком);
- смена числа строк текста под анимацией не двигает строки `List` плавно.

Полный ранжированный список — §3.

## 1. Все 72 строки инвентаря

| № | Возможность | Как на Blink (API) | Оценка | Доказательство |
|---|---|---|---|---|
| 1 | Лента `ScrollView`+`LazyVStack` | `List(items, id:) { row }` — окно строк + prefetch, кэш высот; строки разных видов — `switch` в `@ViewBuilder` | ✅ | `View/List.swift:1-5,19-30` |
| 2 | Верхний/нижний инсет | строки-спейсеры `Rectangle(fill: .clear).frame(height:)` или `.safeAreaInset(edge:)`; отступы видны в `ScrollGeometry.contentInsets` | ✅ | `View/SafeAreaModifiers.swift:58`, `Tree/Scroll.swift:146-147` |
| 3 | Сентинел пагинации | `.onAppear` строки-сентинела; срабатывает за 0.5–1.5 экрана до видимости — для пагинации это даже плюс | ✅ | `View/Lifecycle.swift:79-83`, `Tree/Scroll.swift:123-128` |
| 4 | Единый трекер геометрии | `.onScrollGeometryChange(for:of:action:)` на `List`: offset, contentSize, containerSize, contentInsets, visibleRows, phase | ✅ | `View/List.swift:49-56`, `Tree/Scroll.swift:138-161` |
| 5 | Фазы скролла | `.onScrollPhaseChange { old, new in }` | ✅ | `View/List.swift:65-69`, `Render/HostView.swift:595-665` |
| 6 | Collapse таббара | логика на геометрии (п. 4) | ✅ приложение | как п. 4 |
| 7 | Скрытие nav-бара | `.offset(y:)`/`.opacity` под `withAnimation`; `\.accessibilityReduceMotion` | ✅ | `View/Modifiers.swift:212,306`, `View/Environment.swift:25` |
| 8 | Свой pull-to-refresh | отрицательный `contentOffset.y` в резинке не зажимается: `pull = -(offset.y + contentInsets.x)`; коммит — `.onScrollPhaseChange` interacting→иное. Системный `.refreshable` — это `UIRefreshControl`, он тут не нужен | ✅ | `Render/ScrollOffsets.swift:25-33`, `Render/HostView.swift:601-609`, `Tree/Scroll.swift:157-158` |
| 9 | Gooey-метаболы лоадера | бусины `Circle` + `.blur(radius:)` + `.layerEffect(LayerEffect(function: "alpha_threshold"…))` — пороговый шейдер пишет приложение (§2.5); `Canvas` нет | 🟡 | `View/Effects.swift:1-26,66`, `View/Modifiers.swift:238`, `Render/DisplayList.swift:192-244` |
| 10 | Свечение бренд-пилюли | `.background(c, cornerRadius:)` + `.shadow` (тень по радиусам обёртки — капсула) + `.scaleEffect`; тень по альфе содержимого — нет | ✅ | `View/Modifiers.swift:275-285`, `View/TransformModifiers.swift:47` |
| 11 | `.scrollEdgeEffectHidden` (iOS 26) | у Blink нет системного edge-эффекта — прятать нечего | ✅ н/п | `Render/HostView.swift:988-1021` |
| 12 | Скролл к посту без анимации | `ScrollController.scrollTo(id:anchor: .center, animated: false)`; `withAnimation(nil)` вместо `disablesAnimations` | ✅ | `View/ScrollController.swift:26-49`, `View/Transaction.swift:5-15` |
| 13 | Префетч постеров (10) | сеть — приложение; декод Blink сам заранее: картинки в overscan 2 экрана «готовятся» | ✅ приложение | `Tree/DisplayListBuilder.swift:4-7`, `Tree/Scroll.swift:129-132` |
| 14 | «Тёмный» таббар под видео | `.onGeometryChange` рамки медиа в координатах сцены против полосы таббара | ✅ | `View/Geometry.swift:72-78`, `Tree/FrameSnapshot.swift:411-421` |
| 15 | `FeedContentReveal` | `.opacity` строки-якоря и ленты | ✅ | `View/Modifiers.swift:212` |
| 16 | Hero-переход в PostViewer | рамка строки — `.onGeometryChange` (§2.7), оверлей-`Image` в корневом `ZStack`, анимация `.frame`/`.offset`; completion у анимации нет — продолжение по `Task.sleep(duration)` | 🟡 | `View/Transaction.swift:10-15`, `View/Geometry.swift:72-78` |
| 17 | Интерактивный dismiss-pan | `.onDrag(axis: .horizontal)` + offset/scale; в `DragValue` нет скорости — 800 pt/s считать самому по времени событий; над каруселью жест не доходит (п. 18) | 🟡 | `View/Gestures.swift:53-68,147-157` |
| 18 | Арбитраж dismiss vs карусель/скролл | внутренний скролл всегда первый, отдачи у края нет (§2.2) | ❌ | `Render/HostView.swift:939-948,1030-1034`, `View/Gestures.swift:150-152` |
| 19 | Подавление interactive pop при mediaIndex>0 | навигация — UIKit приложения: `interactivePopGestureRecognizer.isEnabled` по индексу страницы из п. 21 | 🟡 приложение | — (навигации в Blink нет) |
| 20 | Горизонтальная пейджинговая карусель | `ScrollView(.horizontal) { HStack(spacing: 0) { страницы.frame(width: W) } }.scrollTargetBehavior(.paging).frame(height: H)`; высота — явно; `bounces = false` нет — пружинит всегда | ✅ (🟡 bounce) | `View/ScrollView.swift:49-58`, `Render/HostView.swift:489-503`, `Demo/Sources/ChatDemo.swift:805-812` |
| 21 | Индекс страницы | `.onScrollGeometryChange(for: Int.self) { Int(($0.contentOffset.x / $0.containerSize.x).rounded()) }` или на переходе фазы в `.idle`; «телепорт» — `ScrollController.scrollTo(x:animated: false)` | ✅ | `View/ScrollView.swift:29-34`, `View/ScrollController.swift:77-87` |
| 22 | Edge-aware блокировка свайпа карусели | — | ❌ | `Render/HostView.swift:1030-1034` |
| 23 | Page dots окном | `Circle` + scale/offset под анимацией | ✅ приложение | `View/TransformModifiers.swift:47-53` |
| 24 | Фото-счётчик «N / M» | `Text` + `.glassEffect(.regular, in: .capsule)` (или `Material`) | ✅ | `View/Effects.swift:137` |
| 25 | Pinch-to-zoom | `.onPinch(changed:ended:)` + `.onDrag` той же цели (одновременно); скроллы уступают двум пальцам на цели pinch; клампинг [1,4] — приложение | ✅ | `View/Gestures.swift:158-165`, `Render/HostView.swift:950-954,1030-1034` |
| 26 | Zoom-оверлей глобальным слоем | оверлей в корневом `ZStack` по `sourceFrame` из `.onGeometryChange` + затемнение; своих `EnvironmentKey` нет — объект оверлея передаётся явно | ✅ (🟡 эргономика) | `View/Environment.swift:17-33` |
| 27 | Video handoff строка → оверлей | второй `VideoLayer` того же плеера — вторая запись реестра и второй output; первые кадры пустые, на паузе — пусто до play/seek (§2.3) | 🟡/❌ | `Render/VideoStore.swift:66-76,104-136`, `View/Primitives.swift:297-304` |
| 28 | Двойной тап = лайк + burst | `.onTapGesture(count: 2)` + `.keyframeAnimator(trigger:)` (scale/opacity); тень сердца — прямоугольник обёртки, а не по альфе | ✅ (🟡 тень) | `View/Gestures.swift:130-136`, `View/Keyframes.swift:145` |
| 29 | Mute по кнопке и по громкости | кнопка — ✅; громкость (KVO `outputVolume`) — приложение | ✅ приложение | — |
| 30 | Metal-видео (не `AVPlayerLayer`) | `VideoLayer(player:gravity:)` — ровно эта схема: `AVPlayerItemVideoOutput` → `CVMetalTextureCache` на render thread | ✅ | `View/Primitives.swift:286-310`, `Render/VideoStore.swift:180-197` |
| 31 | Поворот видео по `preferredTransform` | автоматически, четверти оборота; у HLS дорожек нет — 0° | ✅ | `Render/VideoStore.swift:138-145` |
| 32 | Локальный кэш видео | — | ✅ приложение | — |
| 33 | Пауза в фоне | плеером управляет приложение | ✅ приложение | `View/Primitives.swift:286-289` |
| 34 | Автоплей по видимости | `.onAppear` строки List срабатывает за 1.5 экрана (окно + prefetch) — для автоплея и impression не годится; видимость — `ScrollGeometry.visibleRows` или рамка из `.onGeometryChange` | 🟡 | `View/Lifecycle.swift:79-81`, `Tree/Scroll.swift:143-145` |
| 35 | GIF → петля-видео | `VideoLayer` + `AVPlayerLooper` (или `AnimatedImage` для малых: все кадры в одном атласе); кроссфейд со статики — сигнала первого кадра нет | 🟡 | `View/Primitives.swift:272-284`, `Render/VideoStore.swift:99-103` |
| 36 | Async-картинка + фазы | байты/файл — приложение, `Image(url:)`; декод Blink молчит — ни `loaded`, ни `failed` приложению не видны | 🟡 | `Render/ImageStore.swift:98-120` |
| 37 | Responsive-варианты по ширине | URL выбирает приложение; Blink даунсемплит декод под рамку | ✅ | `Text/Images.swift:84-88`, `Tree/DisplayListBuilder.swift:164-168` |
| 38 | Кроссфейд 0.2 с при появлении/подмене | нет сигнала готовности, квад появляется скачком (§2.4) | ❌ | `Tree/DisplayListBuilder.swift:170`, `Render/ImageStore.swift:5-6` |
| 39 | Blurhash/thumbhash | нет и в оригинале | ✅ н/п | — |
| 40 | Слот медиа по соотношению + clamp | высота = ширина/ratio вручную (ширина List — `.onGeometryChange`); `.aspectRatio` нет; у `Image` нет aspect-fill (без `scaledToFit` растягивает) — рамка больше слота + `.clipped()` по размеру картинки из метаданных | 🟡 | `View/Primitives.swift:249-270`, `Tree/DisplayListBuilder.swift:172-182` |
| 41 | Скелетон/шиммер | `LinearGradient(stops:axis: .horizontal)` + `.offset` c `.repeatForever(autoreverses: false)` + `.clipped()`; `.scrollDisabled(true)` у скелетона ленты | ✅ | `View/Shapes.swift:206-217`, `Tree/Animation.swift:59-60`, `View/List.swift:92-96` |
| 42 | Кольца сторис по сегментам | `Circle().trim(from:to:).stroke(…, style: StrokeStyle(lineWidth:, lineCap:))`, `AngularGradient` с любым числом стопов. Stratoapp обводит сегменты **диагональным** `LinearGradient(startPoint:endPoint:)` — ни обводки линейным градиентом, ни произвольного направления нет | 🟡 | `View/Shapes.swift:46-71,114,194-217` |
| 43 | Кольцо аплоада | `trim` + `.rotationEffect` + `.repeatForever`; круглые концы | ✅ | `View/Shapes.swift:114`, `View/TransformModifiers.swift:53` |
| 44 | Reveal «аплоад → сегменты» | `withAnimation(.easeOut)` + шаги машины состояний по `Task.sleep` | ✅ приложение | `View/Transaction.swift:10-15` |
| 45 | Pull-to-create-story | горизонтальный `ScrollView` отдаёт отрицательный `contentOffset.x` в резинке и фазу (§2.1) | ✅ | `Render/HostView.swift:491,601-609`, `Render/ScrollOffsets.swift:25-33` |
| 46 | Gooey-капля при pull-to-create | как п. 9 | 🟡 | как п. 9 |
| 47 | `-PERF_B`: Lazy vs eager rail | ленивого горизонтального списка нет: `ScrollView(.horizontal){HStack{ForEach}}` строит всё, рисует видимое (culling). Десяткам сторис хватает | ✅ | `View/List.swift:1`, `Tree/FrameSnapshot.swift:895-898` |
| 48 | Publish-status строка | превью `Image` 44×44 + `.clipShape`; `ProgressView` — полоса или `trim`; SF Symbols (`photo`, `checkmark.circle.fill`, `xmark`) нет — обход растеризацией (см. §3, пробел 5) | 🟡 | `Text/Images.swift:9-12` |
| 49 | Haptics успеха/ошибки | UIKit | ✅ приложение | — |
| 50 | Rich text описания | `Text(AttributedString)`/`Text + Text`, спаны weight/italic/size/underline/strike/цвет. Шрифт — только системный: Manrope нет, синтетического курсива (shear 0.2126) нет | ❌ шрифт / ✅ спаны | `Text/Shaper.swift:43-53`, `Text/FontTable.swift:8-33,92-114` |
| 51 | Хэштеги цветом | regex приложения → спан `foregroundColor` | ✅ | `View/Primitives.swift:219-239` |
| 52 | Упоминания-ссылки | `.link(url)` на диапазоне + `.onLinkTap { url in }`; прочий тап — предку | ✅ | `View/Primitives.swift:190`, `View/Environment.swift:121` |
| 53 | Усечение + «ещё»/«свернуть» | `lineLimit(2)` / `lineLimit(0)`. Нужна ли кнопка — приложение меряет само (как оригинал через `UILabel`) или скрытой копией + `.onGeometryChange`. Разворот пружиной — смена числа строк не анимируется и соседей не везёт (§2.8) | 🟡 | `View/Primitives.swift:101-102`, `View/Reconciler.swift:110-124` |
| 54 | Счётчики K/M + бегущие цифры | формат — приложение; `.contentTransition(.numericText)` нет — переходы на разрядах (`.move`+`.opacity` по id разряда) | 🟡 | `View/Transition.swift:38-57` |
| 55 | Относительная дата | Foundation | ✅ приложение | — |
| 56 | Контекстное меню ⋯ (frost glass, якорь по кнопке) | рамка кнопки — `.onGeometryChange`, попап в корневом `ZStack`, `Material`/`.glassEffect`, подложка `.contentShape()` | ✅ | `View/HitTesting.swift:24-31`, `View/Modifiers.swift:247` |
| 57 | Bottom sheet с детентами (комментарии) | оверлей + `.onDrag(axis: .vertical)` + пружина. Внутри — `List` комментариев: у его верха палец тянет резинку списка, а не шторку (та же отдача у края, §2.2) | 🟡 | `View/Gestures.swift:150-152` |
| 58 | Шит со стеком экранов | `.transition(.asymmetric(insertion: .move(edge:), removal: …))` по глубине | ✅ | `View/Transition.swift:45-57,124` |
| 59 | Toast + автоскрытие 3 с | `.transition(.move(edge: .bottom).combined(with: .opacity))` + `Task.sleep` | ✅ | `View/Transition.swift:124` |
| 60 | Full-screen cover с прозрачным фоном | оверлей в сцене + `.accessibilityAddTraits(.isModal)`; модал UIKit со своим host — приложение | ✅ / 🟡 приложение | `View/AccessibilityModifiers.swift:40-48` |
| 61 | Crossfade loading/empty/content | `.transition(.opacity)` под `withAnimation` | ✅ | `View/Transition.swift:39` |
| 62 | Нижний fade, 3 стопа | `LinearGradient(stops:, axis: .vertical)` | ✅ | `View/Shapes.swift:217` |
| 63 | Стеклянные кнопки nav-бара, скрытие | свой бар в `.safeAreaInset(edge: .top)` + `.glassEffect` + offset/opacity; `NavigationStack`/toolbar нет; иконки — пробел 5 | 🟡 | `View/SafeAreaModifiers.swift:58`, `View/Effects.swift:137` |
| 64 | Навигация по scope | UIKit-навигация приложения, host на экран | 🟡 приложение | — |
| 65 | `accessibilityIdentifier` | `.accessibilityIdentifier("feed.…")` (Maestro `id`) | ✅ | `View/AccessibilityModifiers.swift:50-58` |
| 66 | VoiceOver-действия «Обновить» / «Новая история» | `.accessibilityAction(named:)` — на элементе ✅. На всей ленте делает её одним элементом: «Обновить» вешать на элемент (пилюлю бренда) | 🟡 | `View/AccessibilityModifiers.swift:59-64` |
| 67 | Кольцо → `ProgressView` для VoiceOver | `.accessibilityLabel` + `.accessibilityValue("45 %")`; `accessibilityRepresentation` нет | 🟡 | `View/AccessibilityModifiers.swift:33-39` |
| 68 | Differentiate Without Color + штрих | нет ни настройки в окружении, ни `dash` у `StrokeStyle` | ❌ | `View/Environment.swift:17-33`, `View/Shapes.swift:194-200` |
| 69 | Reduce Motion везде | `\.accessibilityReduceMotion`; FLIP под ним и так выключен | ✅ | `View/Environment.swift:25`, `View/Reconciler.swift:116` |
| 70 | Хит-зона 44 pt без роста | `.padding(10).onTapGesture{}.padding(Insets(all: -10))` (§2.6) | ✅ | `Tree/Layout.swift:127-142` |
| 71 | Polling новых постов | — | ✅ приложение | — |
| 72 | `MediaLoading` | — | ✅ приложение | — |

Итог по 72 строкам:
- ✅ — 48, из них 13 — «✅ приложение» или «✅ н/п»; строки 20, 26 и 28 здесь, хотя у них есть оговорки;
- 🟡 — 19, включая п. 27 (записан как 🟡/❌);
- ❌ — 5: п. 18, 22, 38, 68 и шрифт в п. 50 (записан как «❌ шрифт / ✅ спаны»: спаны есть, а шрифта нет —
  пробел 1 в §3).

**Вне 72 строк, но видно по коду ленты:**
- **Шрифт Manrope.** Вся `Typography.korpu` — `KorpuFont.manrope(…)` (`Stratoapp/Modules/ThemeKit/Sources/Theme.swift:1045-1048`). Blink строит
  только системный SF (`Text/FontTable.swift:92-114`). ❌, пробел 1.
- **Иконки действий.** Это `Image(assetName, bundle: .module).renderingMode(.template).foregroundStyle(tint)` из
  asset catalog (`Stratoapp/…/FeedPostRows.swift:184-188`) и `Image(systemName: "ellipsis")` (`:40`). `Image(named:)`
  Blink ищет файл в бандле (`View/Primitives.swift:258-265`) — `Assets.car` ему недоступен. ❌, пробел 5.
- **Имя автора с бейджем.** Имя сжимается с «…», бейдж стоит сразу за ним. В стеке Blink (модель Flutter) не-flex
  ребёнок меряется без предела по главной оси (`Tree/Layout.swift:238-251`):
  - длинное имя вылезает за строку;
  - `flexGrow` отдаёт имени всё свободное место, и бейдж уезжает к краю.

  Обход — `.frame(maxWidth: доступно − бейдж)`: конечный max обнимает ребёнка (`View/Modifiers.swift:190-195`).
  🟡, пробел 17.
- **Горизонтальный `ScrollView` в строке `List`.** Без `.frame(height:)` получает высоту 0: `c.biggest` берёт
  min неограниченной оси (`Tree/Layout.swift:297-307`, `Tree/Props.swift:25`). Документировано; у сторис и карусели
  высота всё равно известна.
- **Одна картинка в двух размерах.** Аватар 34 pt и та же картинка 72 pt в сторис: разрешение декода фиксирует первый
  запрос (`Render/ImageStore.swift:12-13`), и крупная копия мылится. Обход — разные URL, например фрагмент `#72`.
  Пробел 18.

## 2. Разбор вопросов 1–8

### 2.1 Горизонтальный `ScrollView` внутри строки вертикального `List`

**Вердикт: ✅ работает, с тремя оговорками.**

- **Зеркала вложены.** `ScrollInfo.parent` — индекс объемлющего скролла, `origin` — в координатах его контента
  (`Tree/FrameSnapshot.swift:43-48,813-816,877-886`).
  - main вставляет `BlinkScrollView` внутреннего подвидом `UIScrollView` внешнего (`Render/HostView.swift:471-476`).
  - Внешняя прокрутка двигает внутреннее зеркало средствами UIKit.
  - Пересборка окна List (сдвиг `base`) переставляет его `frame` на каждом sync (`:479-480`).
  - Проверено тестами `HostScrollTests.swift:43-53` и `SnapshotScrollTests.swift:51-70`. Оба — внутри вертикального
    `ScrollView`; для `List` путь тот же (`anchor = base − lead`, `FrameSnapshot.swift:851-858`), но теста именно с
    `List` нет.
- **Кому достаётся pan.** Это решает UIKit: у внутреннего `alwaysBounceHorizontal = true`,
  `alwaysBounceVertical = false` (`HostView.swift:489-491`, тест `HostScrollTests.swift:51`). Вертикальный сдвиг он не
  берёт, и палец достаётся ленте — стандартная пара перпендикулярных `UIScrollView`.
- **Тапы, двойные тапы, long press внутри карусели** идут host'у: его распознаватели берут касания с любых
  `BlinkScrollView` (`HostView.swift:912-930`). Цели ищутся по snapshot'у со сдвигами обоих скроллов
  (`Tree/HitTest.swift:47-51`).
- **Pinch на странице.** Оба `BlinkScrollView` уступают двум пальцам на цели pinch (`HostView.swift:1030-1034`).
- **Пейджинг.** `.scrollTargetBehavior(.paging)` = `isPagingEnabled`, страница — ширина самого скролла
  (`View/ScrollView.swift:49-58`, `HostView.swift:499`). Страницы карусели шириной с неё — ровно этот случай. Образец —
  просмотр фото чата (`Demo/Sources/ChatDemo.swift:805-812`).
- **Наблюдатели на внутреннем.**
  - `ScrollView` регистрирует свой `ScrollBox` в `hooks.watchers` независимо от вложенности
    (`View/ScrollObservers.swift:88-140`).
  - Фазу ставит тот же делегат host'а для любого `BlinkScrollView` (`HostView.swift:595-665`).
  - Текущая страница — выжимка `round(offset.x / containerSize.x)`; программно — `ScrollController.scrollTo(x:)`
    (`View/ScrollController.swift:77-87`).
- **Резинка (для pull-to-create-story).**
  - `scrollViewDidScroll` пишет `contentOffset` UIKit как есть (`HostView.swift:601-609`), `ScrollOffsets.set` не
    зажимает (`Render/ScrollOffsets.swift:25-33`).
  - `scrollGeometry` у `ScrollView` отдаёт `sp.offset` без изменений (`Tree/Scroll.swift:618`).
  - Отрицательный `x` при оттяжке за начало виден в `.onScrollGeometryChange`. Отпускание — переход фазы из
    `.interacting` (`HostView.swift:640-655`).
  - Порог 72 pt и коммит «создать историю» — логика приложения.

**Оговорки:**
1. **Смещение не переживает окно `List`.** Строка, ушедшая из окна (0.5 экрана позади, 1.5 впереди,
   `Tree/Scroll.swift:123-128`), удаляется с `@State` (`View/List.swift:1-4`).
   - Её `ScrollView` освобождает id скролла (`Tree/RenderTree.swift:606`), `ScrollOffsets.remove`
     (`Tree/Scene.swift:350-356`).
   - Вернувшись, карусель открывается на странице 0, а лента сторис — у начала.
   - В пределах окна (culling без удаления) смещение сохраняется: тест
     `vanishedScrollIsRemovedAndReattachRestoresOffset`.
   - Обход: страница хранится в модели — так и делает `FeedVisibleMediaTracker` оригинала.
     `ScrollController` хранится в модели по посту, в `.onAppear` строки — `scrollTo(x:)`. `onAppear` идёт после
     commit'а с раскладкой (`View/Lifecycle.swift:1-3,79-81`), зажим верный (`Tree/Scroll.swift:632-646`), строка
     ещё в prefetch — прыжка не видно. Пробел 9.
2. **Заслон над внутренним скроллом.** Касание на hit-testable элементе, нарисованном поверх карусели в той же
   строке (кнопка mute 32 pt, кнопка отмеченных, шапка reels), уходит host'у целиком: не едут ни карусель, ни лента.
   Это ponytail `HostView.swift:800-814`: `isCovered` → `self`. Вертикальный свайп, начатый на такой кнопке,
   ленту не прокрутит. Пробел 8.
3. **Высота и bounce.** Высота — только явная (§1). `bounces = false` оригинала не выразить: резинка всегда
   (`HostView.swift:490-491`).

### 2.2 Отдача жеста у края: карусель → `.onDrag(axis: .horizontal)` предка

**Вердикт: ❌. Внутренний скролл всегда выигрывает, у края тоже.**

- Прокрутка ждёт провала pan'а host'а, только если drag-цель лежит **внутри** этого скролла
  (`HostView.swift:939-948`, `SnapshotSource.dragTarget(_:inside:)` — `Render/SnapshotSource.swift:155-165`).
- Объемлющая цель — dismiss-pan всей ленты или шторка — зависимости не создаёт. Так задумано:
  «цель, внутри которой скролл, оставляет первенство скроллу» (`View/Gestures.swift:150-152`, тест
  `HostViewTests.swift:193-218`).
- Оба pan'а — host'а и `UIScrollView` — видят касание. UIKit раздаёт его сперва распознавателям hit-test view,
  поэтому горизонтальный pan карусели признаётся первым и гасит pan host'а.
- `BlinkScrollView.gestureRecognizerShouldBegin` уступает только двум пальцам на цели pinch
  (`HostView.swift:1030-1034`). Про край и направление он не знает, аналога `EdgeAwareScrollView` нет.
- На первой странице палец вправо тянет резинку карусели (`alwaysBounceHorizontal`), dismiss не начинается.
  `.scrollDisabled` выключит и листание вперёд.
- Вне карусели (шапка, действия) dismiss работает. Вертикальный `List` горизонтальный pan не берёт, `onDrag` с осью
  x получает его (`HostView.swift:881-908`).
- Та же беда у шторки комментариев (#57): у верха `List` палец тянет резинку списка, а не шторку.
- Обход, грубый. Вести dismiss по резинке самой карусели: отрицательный `contentOffset.x` на странице 0 во время
  `.interacting` → offset/scale экрана, коммит по фазе. Карусель при этом сама отъезжает, а встречный `.offset`
  содержимого отстаёт на commit. Пробел 2.

### 2.3 Один `AVPlayer` в двух `VideoLayer`

**Вердикт: 🟡/❌. Это не handoff: у второго слоя свой output, первые кадры пустые.**

- Запись реестра заводит каждый **элемент** `VideoLayer`, а не плеер: `box.id = VideoRegistry.shared.add(view.player)`
  при создании (`View/Primitives.swift:297-304`).
- `add` выдаёт новый id и новый `VideoLink` (`Render/VideoStore.swift:66-76`). `sync` вешает на тот же
  `currentItem` **второй** `AVPlayerItemVideoOutput` (`:104-118`), и поворот дорожки грузит заново асинхронно.
- `known` живёт в `VideoLink` одной записи, `last = nil` при публикации (`:122-136`). Пока поворот не загружен,
  `source(id)` пуст (`:51-53`), кадров нет.
- Кадра нет — квад не рисуется, под видео видно то, что под ним: `guard let img = resolved` (`Tree/DisplayListBuilder.swift:158-170`).
  - Если плеер играет: пусто 1–3 кадра — асинхронный поворот плюс ближайший новый кадр декодера.
  - Если плеер на паузе: пусто, пока не будет play или seek. Код сам фиксирует, что свежий output на паузе
    кадр не выдаёт, «иначе остался бы без кадра до play/seek» (`VideoStore.swift:21-23`). Последний кадр
    (`last`, F4) хранится **на запись**, чужой записи он не достаётся (`:56-61`).
- Убрать первый слой безопасно: `remove(id₁)` → `detach` снимает с item'а только output₁ (`:80-84,169-177`),
  второй слой продолжает. Призрак первого на переходе уже без видео (ponytail `Primitives.swift:291`).
- Цена: два output'а на одном item — два набора буферов (≈41 МБ на 1080p-видео каждый, `VideoStore.swift:195-197`).
- Обход: не прятать исходную строку, пока оверлей не покажет кадр. Сигнала первого кадра нет, поэтому держать
  ~100 мс. На паузе — `player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)` сразу
  после появления оверлея. Пробел 3.

### 2.4 Задержка декода картинки

**Вердикт: ❌ сигнала и кроссфейда нет; плейсхолдер — только «под картинкой».**

- `Image(url:)`/`Image(data:)` — только источник и `fit` (`View/Primitives.swift:251-270`). Декод запрашивает render
  thread при первом `resolve` (`Render/ImageStore.swift:102-120`), `.loading` → nil. Пока не готово, «квад не
  рисуется» (`ImageStore.swift:5-6`, `DisplayListBuilder.swift:170`) — видно то, что под картинкой.
- Готовность (`.ready`) и провал (`.failed`) живут только на render thread. Ни `UIActor`, ни приложению не сообщаются:
  колбэка, фазы, флага в окружении нет.
- Смягчает prefetch: картинки в overscan 2 экрана запрашиваются до видимости
  (`DisplayListBuilder.swift:4-7`, `Tree/Scroll.swift:129-132`). При обычной прокрутке строка обычно приезжает
  готовой. Скачок виден на холодном открытии, на быстром fling и после вытеснения LRU — повторный декод
  (`ImageStore.swift:7-9`).
- **Плейсхолдер.** Скелетон или цвет — нижним слоем `ZStack`, картинка ляжет поверх скачком.
- **Кроссфейд 0.2 с как у `RemoteImageView`** — невозможен. Приложение не знает, когда пошёл первый кадр. Можно
  декодировать самому (ImageIO) и после этого вставлять `Image` с `.transition(.opacity)`. Но Blink декодирует
  ещё раз на своём потоке, и первые 1–3 кадра перехода пусты. Пробел 6.

### 2.5 `.blur` внутри `.layerEffect` (gooey: blur → alpha threshold)

**Вердикт: ✅ по конструкции (тестом не покрыто).**

- Слои `DisplayList` — стек с родителем:
  - `pushEffect` кладёт слой эффекта в `layerStack` (`Render/DisplayList.swift:227-244`);
  - `pushGroup` размытия внутри — дочерний слой (`:196-215`, `Layer(parent: currentLayer)`).
- Renderer рисует слой размытия, прогоняет шаг `.blur` и композитит результат в родителя — слой эффекта
  (`Render/Renderer.swift:225-248,265-300,339-380`; шаг `.blur` ставится после проходов своего слоя —
  `Render/BatchBuilder.swift:221-226`). Функция эффекта получает уже размытое поддерево.
- Порядок модификаторов: `content.blur(radius: σ).layerEffect(e)` — эффект снаружи.
- Теста «blur внутри layerEffect» нет: в `LayerEffectTests.swift` только dissolve и invert. Нужен пиксельный тест.
- **Условия:**
  - слой эффекта — рамка ноды, раздутая на `maxSampleOffset`, всё за ней обрезается (`View/Effects.swift:18-22`),
    поэтому `maxSampleOffset ≥ 3σ`;
  - pipeline собирается синхронно на render thread при первом кадре с эффектом — рывок первого кадра
    (`Renderer.swift:182-183`).
- **Библиотека шейдера.** Функция ищется в библиотеке Blink, затем в `device.makeDefaultLibrary()` — это
  `default.metallib` **главного** бандла (`Renderer.swift:184-191`). У модульного Stratoapp (SPM,
  `bundle: .module`) `.metal` в модуле Feed/DesignSystem не найдётся: шейдер кладётся в target приложения
  (пробел 16).

Функция, которую пишет приложение, — сигнатура из doc-комментария `LayerEffect` (`View/Effects.swift:5-15`):

```metal
#include <metal_stdlib>
using namespace metal;

struct BlinkLayerVarying { float4 position [[position]]; float2 uv; uint iid [[flat]]; };  // как QuadVarying Blink
struct BlinkLayerEffect { float4 parameters; float2 size; float2 inset; float time; };

// parameters.x — порог альфы (0.5), parameters.y — полуширина сглаживания (0.04).
fragment float4 feed_alpha_threshold(BlinkLayerVarying in [[stage_in]],
                                     texture2d<float> layer [[texture(0)]],
                                     constant BlinkLayerEffect& e [[buffer(6)]]) {
  constexpr sampler s(filter::linear, address::clamp_to_zero);
  float4 c = layer.sample(s, in.uv);                       // premultiplied
  float a = smoothstep(e.parameters.x - e.parameters.y, e.parameters.x + e.parameters.y, c.a);
  float3 rgb = c.a > 1e-4 ? c.rgb / c.a : float3(0);       // цвет без альфы
  return float4(rgb * a, a);                               // результат — premultiplied
}
```

```swift
ZStack { ForEach(beads) { Circle().fill(tint).frame(width: 28, height: 28).offset(x: $0.x, y: $0.y) } }
  .blur(radius: 8)
  .layerEffect(LayerEffect(function: "feed_alpha_threshold", parameters: SIMD4(0.5, 0.04, 0, 0),
                           maxSampleOffset: SIMD2(24, 24)))       // ≥ 3σ
```

### 2.6 Хит-зона больше визуала (44 pt вокруг иконки 24 pt)

**Вердикт: ✅.**

- Hit-область Blink — всегда рамка ноды жеста (`View/HitTesting.swift:24-28`). Hit-op несёт `frame` ноды
  (`Tree/FrameSnapshot.swift:423-428`).
- Отрицательный отступ работает: `layoutPadding` ставит ребёнка в `(leading, top)` < 0 и возвращает `cs + inset`
  (`Tree/Layout.swift:127-142`).
- `icon.frame(width: 24, height: 24).padding(10).onTapGesture { … }.padding(Insets(all: -10))` — раскладка 24×24,
  тап ловится в 44×44. Это ровно `.padding(.vertical, -expansionHitSlop)` оригинала. Проще, но с ростом раскладки —
  `.frame(width: 44, height: 44)`.
- `.contentShape()` в Blink — это заслон (`.occluder`) без формы (`View/HitTesting.swift:29-31`): для расширения
  зоны он не нужен. Вариантов формы (`Circle`, `Rectangle`) нет, сузить зону до круга нельзя — `clipShape`
  hit-test не режет (`View/Modifiers.swift:216-219`).
- **Оговорки:**
  - раздутая зона режется clip'ами предков: `.clipped()` и видимая часть скролла (`Tree/HitTest.swift:58-63`);
  - она заходит на соседа: побеждает позже нарисованная **цель**; заливки без жестов не заслоняют
    (`Tree/HitTest.swift:5-6`);
  - рамка VoiceOver — тоже 44 pt, это хорошо.

### 2.7 Рамка строки List в координатах сцены для hero; скрытие источника

**Вердикт: ✅.**

- `.onGeometryChange(for:of:action:)` — рамка «в координатах сцены с учётом прокрутки» (`View/Geometry.swift:72-78`).
  Snapshot вычитает из рамки сдвиги всех объемлющих скроллов под offset UIActor и учитывает сдвиг липкого
  (`Tree/FrameSnapshot.swift:411-421`).
- Наблюдатели считаются после каждого publish (`Tree/Scene.swift:586-597`). Каждая смена смещения скролла — commit,
  так что рамка идёт за прокруткой. При fling она отстаёт от экрана на commit; при тапе в покое совпадает.
- **Обратный полёт в ленту.** `scrollTo(id:anchor:, animated: false)`, затем рамка приходит после commit'а. Пока
  досчитываются высоты вокруг, она может уточняться 1–3 прохода (`ListRowAnimationTests.swift:55`). Ждать
  устоявшейся — как у оригинала: 8 попыток по 16 мс.
- **Оговорки:**
  - рамки нет, пока строка вне snapshot'а (culling), и нет вне окна List;
  - под `scaleEffect` предка из **другого** скролла это ограничивающий прямоугольник в своём скролле, а не экранная
    рамка (ponytail `FrameSnapshot.swift:412-414`) — у `profilePosts` при `heroChrome`-масштабе во время dismiss;
  - писать рамку на каждом кадре в `@State` дорого: держать в классе (`Geometry.swift:73-74`).
- **Скрытие источника** `.opacity(0)` — обычная paint-opacity (`View/Modifiers.swift:212`). Hit-цели и узлы живы,
  pinch/drag, начатые на источнике, продолжают приходить его обработчикам. Видео под нулевой opacity продолжает
  тянуть кадры: это «видимость» по clip'у (`DisplayListBuilder.swift:155-162`).

### 2.8 Строки `List` разной высоты, анимированная высота одной строки

**Вердикт: 🟡.** Структурное изменение и анимированная рамка — ✅; смена числа строк текста — ❌.

- **Разные высоты** — норма: высоты мерятся и кэшируются, непостроенные — по `estimatedRowHeight`
  (`View/List.swift:1-4`). При пятнадцати постах по 5 строк с разбросом 1…600 pt индикатор и `scrollTo` к далёкой
  строке уточняются по мере замеров (доводка).
- **Строка выросла от вставки ребёнка под анимацией.** `place` пишет FLIP, подъём доходит до `.list` и пишет строки
  окна (`View/Reconciler.swift:110-124`, `Tree/RenderTree.swift:449-495`). Строки ниже съезжают плавно, тест
  `ListRowAnimationTests.swift:262-274`.
- **Анимированный `.frame(height:)` в строке.** `minSize`/`maxSize` — анимируемые layout-свойства
  (`Tree/Animation.swift:332-351`), каждый кадр `markNeedsLayout` (`Tree/AnimationTable.swift:130-142`). List
  перемеряет строку, и следующие идут за ней кадр в кадр. Годится для слота медиа и раскрытия по заданной высоте.
- **Смена `lineLimit(2)` → `lineLimit(0)` под `withAnimation`** — так раскрывает описание оригинал. Это смена props
  одного текстового листа, список детей тот же: FLIP не пишется. FLIP пишется только в `place` и `freeNodes`
  (`Reconciler.swift:110-124,164-171`). Текст вырастает сразу, строки ниже прыгают.
- Обход: высота текста — анимируемая рамка.
  1. Замерить обе высоты — две скрытые копии и `.onGeometryChange`, или замер приложения.
  2. Показать `Text(…).lineLimit(0).frame(height: expanded ? full : two, alignment: .top).clipped()` и менять
     `expanded` под пружиной.

  Пробел 7.

## 3. Пробелы фреймворка, по тому, насколько мешают этой ленте

### Блокер

**1. Свои шрифты (Manrope).**
- **Проблема.** `Font` — размер, вес, стиль, курсив, дизайн `default/monospaced`, без имени (`Text/FontTable.swift:8-33`).
  `makeCTFont` берёт только системный UI-шрифт (`:92-114`). Без этого вся типографика ленты — не та, и обхода нет.
- **API**, как у SwiftUI:
  ```swift
  static func custom(_ name: String, size: Float, relativeTo: Font.TextStyle? = nil) -> Font
  ```
  Вес спанов (`fontWeight`/`bold`) сохраняется.
- **Встраивание.**
  - В `Font` добавляется `family: String?`; он уже `Hashable` — ключ `byDesc`.
  - `makeCTFont` при `family` строит дескриптор `[kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute:
    [kCTFontWeightTrait: w]]` → `CTFontCreateWithFontDescriptor`. CoreText сам берёт ближайшее начертание
    (Manrope-Regular…ExtraBold).
  - Курсив у семейства без курсива — синтетический: матрица `c = 0.2126` в `CTFontCreateWithFontDescriptor(desc,
    size, &m)`, как `FeedPostRows.swift:404-425`.
  - Регистрация файлов шрифта — приложение: `CTFontManagerRegisterFontsForURL`.
  - Атлас глифов ключуется слотом шрифта — менять ничего не нужно.
- **Размер:** ~60–80 строк + тест (ширина строки ≠ SF, курсив наклонён).

### Важно

**2. Отдача жеста у края вложенного скролла + `bounces`.** Строки #17, #18, #22, #57.
- **API.**
  - Как у SwiftUI: `.scrollBounceBehavior(_ behavior: ScrollBounceBehavior, axes: Axis.Set = [.vertical])` —
    `.basedOnSize` и `.always`.
  - Blink: `.scrollEdgeHandoff(_ edges: Edge.Set = .all)` на `ScrollView`/`List`. У этих краёв палец, тянущий
    наружу, достаётся объемлющей drag-цели с той же осью, а не резинке.
- **Встраивание.**
  - Флаги — в `ScrollPayload` → `ScrollInfo`, как `paging`/`disabled` (`Tree/Scroll.swift:686-706`,
    `Tree/FrameSnapshot.swift:877-886`) → свойства `BlinkScrollView` (`Render/HostView.swift:489-503`).
  - Решение — в `BlinkScrollView.gestureRecognizerShouldBegin` (`HostView.swift:1030-1034`).
  - Условия отказа:
    - знак `panGestureRecognizer.translation(in:)` по оси — наружу;
    - `contentOffset` у края (допуск 0.5 pt, как у `FeedDismissPanArbitration`);
    - `hitTarget(start, mask: .drag)` с той же осью и `!dragTarget(start, inside: id)`.

    При всех трёх — `false`, и pan host'а (`onDrag`) берёт жест.
  - Шторка с `List` комментариев получает то же даром.
- **Размер:** ~50 строк + 3 host-теста.

**3. Handoff видео по плееру.**
- **Проблема.** Второй `VideoLayer` того же `AVPlayer` пуст до кадра декодера, а на паузе — до seek (§2.3).
- **API** не меняется: два `VideoLayer(player: p)` — один источник кадров.
- **Встраивание.**
  - `VideoRegistry.add` (`Render/VideoStore.swift:66-76`) ищет запись по `ObjectIdentifier(player)` со счётчиком
    ссылок.
  - `remove` (`:80-84`) снимает output на нуле.
  - `VideoStore.resolve` уже годится для двух квадов одного id за кадр: второй вызов берёт `frames[id]`.
  - Второй слой сразу рисует `last` той же записи, повторного output'а и повторной загрузки поворота нет.
  - Попутно: держать ссылку призраку удаляемого слоя (ponytail `View/Primitives.swift:291`).
- **Размер:** ~30–40 строк + тест «второй слой того же плеера сразу с кадром; удаление первого output не снимает».

**4. Соотношение сторон: aspect-fill картинки и `.aspectRatio`.** Строка #40; также каждый аватар с неквадратного
фото.
- **API**, как у SwiftUI: `Image.scaledToFill()` и `.aspectRatio(_ ratio: Float? = nil, contentMode: ContentMode =
  .fit)`.
- **Встраивание.**
  - Fill: ветка `DisplayListBuilder.swift:177-182`, uv-обрезка по центру, как у видео `.fill`, — для обычных картинок.
  - Режим — второй бит в `ImagePayload`: потолок id 2^29 → 2^28 (`Text/Images.swift:46-61`). Или поле `PaintProps`.
  - `.aspectRatio` — флаг рамки в `layoutFrame` (`Tree/Layout.swift:144+`). По ограниченной оси — предложение, по
    неограниченной (строка `List`) — из ratio. `.fit`/`.fill` — вписать или покрыть предложение.
- **Размер:** ~15 + ~50 строк + тесты раскладки и uv.

**5. Иконки: SF Symbols, asset catalog, шаблонный тон.** Строки #48, #63 и все кнопки ленты.
- **API**, как у SwiftUI: `Image(systemName:)`, `Image(_ name: String, bundle: Bundle)` из `Assets.car`,
  `.renderingMode(.template)` + `.foregroundColor(_:)`.
- **Встраивание.**
  - `ImageSource.symbol(name, pointSize, weight)` / `.asset(name, bundleID)` (`Text/Images.swift:9-12`).
  - Декодер в фоне растеризует `UIImage(systemName:withConfiguration:)`/`UIImage(named:in:with:)` через
    `UIGraphicsImageRenderer` под `maxPixel`.
  - Template: растеризовать белым и ставить в `tint` квада цвет окружения. `quad_fragment` уже умножает rgb на `tint`
    (`Render/Shaders.metal:231-240`), сейчас картинке ставится `tint` 1 (`DisplayListBuilder.swift:192`). Шейдер не
    меняется.
- **Обход сейчас:** приложение само растеризует `UIImage` → `pngData()` → `Image(data:)`, по картинке на цвет. Байты
  `.data` живут до конца процесса (`Text/Images.swift:6-8`) — для иконок терпимо.
- **Размер:** ~100 строк.

**6. Готовность картинки: fade и фаза.** Строки #36, #38, #35.
- **API.**
  - (а) `Image(…).fadeIn(duration: 0.2)` — только render thread.
  - (б) SwiftUI-подобный `AsyncImage(_ source: ImageSource, animation: Animation? = nil) { phase in … }` с
    `AsyncImagePhase { empty, success(Image), failure }`.
- **Встраивание.**
  - (а) Состояние `.ready` в `ImageStore` (`:15-19`) запоминает время показа первого кадра. `DisplayListBuilder`
    умножает opacity квада на `min(1, (time − ready) / d)` и ставит `list.nextImageFrame` до конца затухания — как у
    анимированных (`:171`). Без UIActor и перестроек.
  - (б) Render thread кладёт готовые и проваленные id в `Mutex<Set>`, Scene при следующем commit раздаёт их
    боксам `AsyncImage` → `@State phase` под `animation`.
- **Размер:** (а) ~30 строк; (б) ~100 строк. Начать с (а).

**7. FLIP строк `List` при смене размера листа под анимацией.** Строка #53: раскрытие описания пружиной.
- **Проблема.** Смена текста или картинки под `withAnimation` FLIP не пишет (§2.8).
- **Встраивание.**
  - В `Reconciler.text` (и путь картинки при смене размера) под `animation` и без Reduce Motion — вызвать
    `tree.recordLayoutAnimation(parentNode, …)` до смены props. Это тот же подъём до `.list`
    (`Tree/RenderTree.swift:457-495`).
  - Строки ниже съедут от старых мест. У строк Stratoapp непрозрачный фон (`surfaceSecondary`), так что новые
    строки текста проявятся из-под них, как раскрытие.
  - Число строк самого текста меняется скачком, как у SwiftUI без `.clipped()`.
- **Размер:** ~10 строк + тест по образцу `rowGrowingUnderAnimationSlidesRowsBelow`.

### Мелкое

**8. Касание на заслоне над вложенным скроллом → внешнему.** Ponytail `Render/HostView.swift:800-814`.
- Если внутренний `BlinkScrollView` покрыт, подняться к следующему `BlinkScrollView`-предку и проверить
  `isCovered` для него. Если не покрыт — вернуть его: распознаватели host'а — предки, касание получат так же.
- Вертикальный свайп с кнопки mute поверх карусели прокрутит ленту.
- ~10 строк + тест.

**9. Позиция вложенного скролла переживает окно `List`.**
- **API**, как у SwiftUI iOS 18: `.scrollPosition(_ position: Binding<ScrollPosition>)` на `ScrollView`.
- Начальное смещение ставится поправкой при создании скролла до первого зеркала, как `scrollTo` без анимации
  (`View/ScrollController.swift:144-161`). Обратно — из `ScrollOffsets` при commit.
- ~60 строк. Обход — §2.1, оговорка 1.

**10. Видимость для автоплея и impression.**
- **API**, как у SwiftUI iOS 18: `.onScrollVisibilityChange(threshold: Double = 0.5) { visible in }`.
- Scene после publish сравнивает рамку ноды с видимой частью её скролла — тот же проход, что geometry watchers
  (`Tree/Scene.swift:586-597`, `Tree/FrameSnapshot.swift:411-421`).
- ~50 строк. Обход — `ScrollGeometry.visibleRows`.

**11. Скорость жеста.**
- **API**, как у SwiftUI: `DragValue.velocity` и `DragValue.predictedEndTranslation`.
- `handlePan` берёт `pan.velocity(in:)` (`Render/HostView.swift:957-971`) → `GestureEvent` → `DragValue`.
- ~20 строк. Нужно для броска dismiss (800 pt/s).

**12. Completion анимации.** Установлено ранее.
- **API**, как у SwiftUI: `withAnimation(_:completionCriteria:_:completion:)`.
- Счётчик живых анимаций транзакции в `AnimationTable` (`Tree/AnimationTable.swift:130`) → действие в
  `SceneHooks` при нуле.
- ~60 строк. Hero (#16) сейчас — на `Task.sleep`.

**13. `.contentTransition(.numericText(value:))`.** Установлено ранее.
- Текстовая нода с флагом: при смене строки старый `ShapedText` становится призраком, изменённые глифы едут по y
  с opacity.
- ~150 строк. Обход — разряды отдельными `Text` с переходом по id.

**14. Штрих и Differentiate Without Color.** Строка #68; установлено ранее.
- `StrokeStyle(lineWidth:lineCap:dash:)`: штрих по длине дуги в SDF обводки, у trim-дуги угол уже считается
  (`View/Shapes.swift:194-200`).
- `EnvironmentValues.accessibilityDifferentiateWithoutColor` из `UIAccessibility.shouldDifferentiateWithoutColor` в
  host, как Reduce Transparency.
- ~40 + ~15 строк.

**15. Линейный градиент произвольного направления и обводка им.** Строка #42.
- **API:** `LinearGradient(colors:|stops:, startPoint: UnitPoint, endPoint: UnitPoint)` и
  `.stroke(_ gradient: LinearGradient, style:)`.
- Сейчас ось — два бита horizontal/vertical (`View/Shapes.swift:206-217`). Нужен вектор в paint и проекция в шейдере;
  обводка — по образцу `AngularGradient` (`:61-71`).
- ~50 строк.

**16. Шейдер эффекта из бандла модуля.**
- **API:** `LayerEffect(function:bundle:)`, как `ShaderLibrary.bundle(.module)` у SwiftUI.
- `effectPipeline` ищет в `device.makeDefaultLibrary(bundle:)` (`Render/Renderer.swift:184-207`).
- Опционально — встроенный `.alphaThreshold(_:)` рядом с `blink_dissolve`.
- ~15 + ~20 строк.

**17. Сжимаемые дети стека.**
- **API**, как у SwiftUI: `.layoutPriority(_:)`.
- При переполнении ограниченного стека (`Tree/Layout.swift:232-277`) детей с низшим приоритетом перемеряют с
  меньшим max по главной оси: `Text` усекается, а не вылезает.
- ~40 строк. Обход — `.frame(maxWidth:)` с посчитанной шириной.

**18. Разрешение декода фиксировано первым запросом** (`Render/ImageStore.swift:12-13`).
- При запросе крупнее 1.5× декодированного — передекод; старая текстура держится до готовности новой.
- ~30 строк. Обход — разные URL на разные размеры.

**19. Сигнал усечения текста.** Установлено ранее.
- Шейпер знает, упёрся ли текст в `maxLines`. Флаг в раскладке и наблюдатель по ноде, как geometry watchers:
  `Text.onTruncationChange { truncated in }` — своё имя, у SwiftUI аналога нет.
- ~40 строк. Обход — замер приложением (оригинал делает так же, через `UILabel`).

**20. Тень по альфе содержимого.** Сердце like-burst, иконки.
- Группа → размытие альфы → смещённый тонированный композит под содержимым.
- ~60 строк. Обход — PNG с тенью.

**21. Мелочи доступности.**
- `.accessibilityElement(children: .contain)`;
- `accessibilityRepresentation`;
- именованное действие на контейнере без слияния в один элемент (`View/AccessibilityModifiers.swift:59-64`).

Каждое — десятки строк.

**22. Эргономика.**
- `.overlay(alignment:content:)` с размером по базе: `ZStack` берёт объединение детей (`View/Primitives.swift:60`).
- Свои `EnvironmentKey`: `EnvironmentValues` закрыт, `View/Environment.swift:17-33`.
- Наблюдение `@Observable`.

Лента обходится `ZStack`, параметрами init и `@State`.

## 4. Обновление 2026-09-30: закрыто подпроектом 21

План `docs/superpowers/plans/2026-09-29-feed-parity.md`, ветка `feat/feed-parity` (от `405b86e`). Устройство новых API —
в спеке `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` (§3, §5.1, §6.3, §7.3, §8.1, §9.3, §10.1,
§10.2, §11.2). Живая проверка — демо-сцена `feed` (`Demo/Sources/FeedDemo.swift`, `FeedRows.swift`, `FeedOverlays.swift`),
Maestro `feed.yaml`, `feed-a11y.yaml`, бенчмарк `FeedBenchmark`.

| § 3 | Пункт | Итог | API, коммит |
|---|---|---|---|
| 1 | Свои шрифты | ✅ закрыто | `Font.custom(_:size:weight:relativeTo:italic:)`, синтетический курсив `c = 0.2126`; `ff7ff8b` |
| 2 | Отдача у края, резинка | ✅ закрыто (`.never` — отложено) | `.scrollBounceBehavior(.always/.basedOnSize)`, `.scrollEdgeHandoff(_:)`; `58b10f6`. Настоящий порядок жестов UIKit проверен Maestro: карусель просмотра и список шторки |
| 3 | Видео по плееру | ✅ закрыто | одна запись `VideoRegistry` на `AVPlayer` со счётчиком слоёв; `3f9102f`. Только между одновременно живущими слоями |
| 4 | aspect-fill, `.aspectRatio` | ✅ закрыто | `.scaledToFill()`, `.aspectRatio(_:contentMode:)`, покрывающий декод; `9ed90e9`, `2a00112` |
| 5 | Иконки | ✅ закрыто | `Image(systemName:)`, `Image(_:bundle:)`, `.renderingMode(_:)`; `ba957a3`. Тёмные варианты каталога — светлые |
| 6 | Готовность картинки | 🟡 (а) закрыто, (б) отложено | (а) `.fadeIn(duration:)`; `44195b6`, `2a00112`. (б) фаза `AsyncImage` — отложена |
| 7 | FLIP листа | ✅ закрыто | смена текста/размера символа под анимацией пишет FLIP; `e2f9434` |
| 8 | Касание на заслоне | ✅ закрыто | `hitTest` поднимается к незакрытому скроллу-предку; `58b10f6` |
| 9 | `.scrollPosition` | ⏸ отложено | обход — страница в модели и `scrollTo(x:)` в `.onAppear` (демо; шаг Maestro «страница карусели после окна List») |
| 10 | Видимость для автоплея | ✅ закрыто | `.onScrollVisibilityChange(threshold:)`; `6aedf30` |
| 11 | Скорость жеста | ✅ закрыто | `DragValue.velocity`, `predictedEndTranslation`; `58b10f6` |
| 12 | Completion анимации | ✅ закрыто | `withAnimation(_:completionCriteria:_:completion:)`; `e2f9434`. Hero и зум демо — без `Task.sleep` |
| 13 | `.contentTransition(.numericText)` | ⏸ отложено | обход — разряды отдельными `Text` с переходами |
| 14 | Штрих, Differentiate Without Color | ✅ закрыто (штрих — только `Circle`) | `StrokeStyle(dash:dashPhase:)`, `accessibilityDifferentiateWithoutColor`; `b2604dc`, `45f2c8b` |
| 15 | Градиент любого направления, обводка им | ✅ закрыто | `LinearGradient(startPoint:endPoint:)`, `.stroke(LinearGradient)`; `b2604dc`. `strokeBorder(LinearGradient)` нет |
| 16 | Шейдер из бандла, порог альфы | ✅ закрыто | `LayerEffect(function:bundle:)`, `.alphaThreshold(_:smoothing:margin:)`; `b803576` |
| 17 | Сжимаемые дети стека | ✅ закрыто | `.layoutPriority(_:)`; `9ed90e9` |
| 18 | Передекод | ✅ закрыто | запрос ≥ 1.5× — новый декод, старая текстура до готовности; `44195b6` |
| 19 | Сигнал усечения | ✅ закрыто | `Text.onTruncationChange`; `6aedf30` |
| 20 | Тень по альфе | ✅ закрыто | `.contentShadow(color:radius:x:y:)`; `b803576` |
| 21 | Мелочи доступности | ⏸ отложено | `.accessibilityElement(children: .contain)`, `accessibilityRepresentation`, действие на контейнере без слияния. Демо: значение «N %» вместо представления кольца |
| 22 | Эргономика | 🟡 `.overlay(alignment:)` закрыт, остальное отложено | `.overlay/.background(alignment:content:)`; `9ed90e9`. Свои `EnvironmentKey`, `@Observable` — отложены |

Найдено и закрыто по ходу (не было в §3):
- **Переполнение стека UIActor** после минут прокрутки: замыкание за `Mutex` обрастало thunk'ами на каждом чтении
  `withLock { $0 }` (`Scene.mirrorObserver`, `SnapshotSource.frameHook`); `060082f`, правило — спек §3.
- **Горизонтальный `ScrollView` в строке `List` — высота 0**: по неограниченной поперечной оси скролл теперь меряется
  по содержимому; `3f8ad82`, спек §5.1.

Отложено (решение «Отложено» плана и то, что осталось по ходу):
- `.scrollPosition` (п. 9), `.contentTransition(.numericText)` (п. 13), мелочи доступности (п. 21), свои
  `EnvironmentKey` и `@Observable` (п. 22), фаза загрузки `AsyncImage` (п. 6б);
- `dash` у фигур кроме `Circle`, `strokeBorder(LinearGradient)`, `.scrollBounceBehavior(.never)`, ленивый
  горизонтальный список;
- мелкие остатки задач, заметные пользователю:
  - отдача края вложенного скролла не учитывает гейт доминирующей оси pan'а host'а: диагональ наружу с перевесом
    поперечной оси не делает ничего;
  - «объемлющей» считается любая цель перетаскивания не внутри скролла — и соседняя под ним;
  - замена слоя видео в одном commit'е (старый снят, новый заведён) опустошает слой плеера на паузе — держать оба
    живыми до конца commit'а;
  - видимость (`onScrollVisibilityChange` и др.) не пересчитывается у view под opacity 0 или пустым clip'ом за
    overscan'ом;
  - штрих `Circle`: шов на 3 часах, когда длина окружности не кратна dash + gap; `dash: [0, x]` с `butt` рисует
    бледные полоски;
  - completion: сцена, ушедшая с незакрытой транзакцией, его теряет; вложенные транзакции друг друга не ждут;
    `withAnimation(nil) {} completion:` теряет группу у переопределений `.animation(_:value:)`;
  - тёмные и многоцветные символы и картинки каталога рисуются в светлом варианте: у потока декода нет trait
    collection;
  - `.opacity` снаружи `.alphaThreshold`/`.contentShadow` применяется до нелинейного эффекта (обход —
    `.compositingGroup()` между ними); у `Image(systemName:)` нет подписи доступности по умолчанию.

С этим лента Stratoapp собирается на Blink без обходов фреймворка, кроме отложенных пунктов — у каждого есть обход:
страница в модели и `scrollTo(x:)` (п. 9, так же делает оригинал), разряды отдельными `Text` (п. 13), значение
элемента вместо представления (п. 21), параметры init и `@State` вместо `EnvironmentKey`/`@Observable` (п. 22),
`.fadeIn` для кроссфейда вместо фазы (п. 6б).
