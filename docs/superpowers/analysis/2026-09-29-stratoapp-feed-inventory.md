# Инвентаризация UI ленты (лента/Feed) — Stratoapp iOS

Источник: `/Users/ivan/projects/Stratoapp/Modules/Feed` (41 файл, ~8.7k строк) +
минимально необходимое из `Modules/DesignSystem`, `Modules/PostViewer/Interface`,
`Modules/PostboxCore`, куда лента напрямую делегирует рендер. Только чтение, ничего
не менялось.

## 0. Главная находка: экран НЕ на Texture

Задание описывает ленту как построенную на Texture (AsyncDisplayKit/ADK) + UIKit/SwiftUI.
Проверено явно:

```
grep -rl "ASDisplayNode|ASTableNode|ASCollectionNode|ASNetworkImageNode|ASVideoNode|ASTextNode|AsyncDisplayKit" Modules/Feed Modules/PostViewer Modules/Stories
```

Совпадений нет нигде в `Modules/Feed`, `Modules/PostViewer`, `Modules/Stories`. Файл
называется `FeedTextureTimelineView.swift` (`Feature/Sources/UI/FeedTextureTimelineView.swift`),
но его тело — чистый SwiftUI `ScrollView` + `LazyVStack` (см. §3). Имя — вероятно,
наследие более старой ADK-реализации, которая была полностью заменена на SwiftUI;
никакого `ASTableNode`/`ASCollectionNode` под этим именем не осталось.

Отдельно существует модуль `Modules/NetzachTexture` (`TextureSyntheticBenchmark.swift`,
`TextureRenderHarness.swift`, `TextureMountedBenchmark.swift`, `TextureNodeFactory.swift`,
`TextureBatchUpdatePlan.swift`, `TextureInPlaceUpdate.swift`, `TextureAnimationHooks.swift`,
`TextureRenderDataSource.swift`, `TextureNodeLifecycleMetrics.swift`,
`TextureMountedBenchmarkGate.swift`) плюс вендоренный `Vendor/Texture` и `Tools/texture`
— это синтетический бенчмарк-харнесс (судя по именам файлов, для сравнения
Texture/SwiftUI/Blink производительности), **не используется живым экраном ленты**.
Ни один файл из `Modules/Feed/**` его не импортирует.

Вывод для репродукции в Blink: ориентироваться нужно на семантику SwiftUI
(`ScrollView`/`LazyVStack`, `.onScrollGeometryChange`, `.onScrollPhaseChange`,
`UIViewRepresentable`/`UIGestureRecognizerRepresentable` для нескольких мест), а не на
модель ASRangeController/preload-range Texture — эквивалентов «preload/display range»
в духе ADK в самой ленте нет (см. §7).

---

## 1. Дерево экрана

```
FeedScreen (public SwiftUI View, Feature/Sources/UI/FeedScreen.swift)
├── environment: animatedImageTranscoder, mediaLoader, dismiss, theme, reduceMotion
├── heroChrome(...) — только для scope .profilePosts (масштаб/сдвиг/opacity при
│   интерактивном dismiss-pan'е, см. §3) — оборачивает containerView
└── containerView → FeedContainerView (Feature/Sources/UI/FeedContainerView.swift)
    ├── navigationLayer
    │   ├── NavigationStack (только если hostsOwnNavigationStack: scope .main или
    │   │   .profilePosts) либо просто контент без своего стека
    │   └── navigationContent = ZStack
    │       ├── theme.colors.surfaceSecondary (фон, ignoresSafeArea)
    │       ├── GeometryReader → content(geometry) со stateCrossfade(contentPhase)
    │       │   ├── contentPhase == .loadingCold → FeedLoadingView (скелетон)
    │       │   ├── contentPhase == .empty → FeedEmptyView
    │       │   └── contentPhase == .content → FeedTextureTimelineView (сама лента)
    │       └── bottomFade — LinearGradient затухание внизу экрана к tab bar
    │       + .toolbar { toolbarContent } — верхний бар (см. ниже)
    │       + .navigationDestination(...) × 3 — notifications / composer / singlePost
    ├── .publicationActionMenu(...) — контекстное меню поста (см. §Row: header/actions)
    ├── .overlay(bottom) { toastOverlay } — FeedToastView, авто-скрытие через 3с
    ├── .fullScreenCover(item: story) → storyViewer(...), .presentationBackground(.clear)
    ├── .bottomSheet(item: comments, sizing: .detents(.comments)) → commentsViewer(...)
    ├── .bottomSheet(item: actionsSheet, sizing: .adaptive, pushEdge: ...) → share /
    │   deleteConfirm / blockConfirm / complaint / complaintDetails / complaintResult /
    │   likedUsers / taggedUsers
    ├── .fullScreenCover(isPresented: profile) → profileViewer(...)
    └── .fullScreenCover(item: postViewer) → postViewer(...), .presentationBackground(.clear)

Верхний бар (toolbar, только scope == .main):
  topBarLeading: NavGlassButton (профиль, "feed_profile")
  principal:     NavGlassTitlePill (бренд-вордмарк) + FeedPullGlow (свечение при pull-to-refresh)
  topBarTrailing: NavGlassButton (уведомления, бейдж) + NavGlassButton (создать пост)
  все три — headerChrome(hidden: isHeaderHidden, ...) — скрываются при скролле вниз (см. §3)
Верхний бар (не .main, напр. userPosts/profilePosts):
  topBarLeading: NavGlassButton.back
  principal: NavGlassTitlePill(userPostsTitle)

FeedTextureTimelineView (Feature/Sources/UI/FeedTextureTimelineView.swift) — сама лента
├── ScrollViewReader → ZStack(top)
│   └── ScrollView { LazyVStack(spacing:0) {
│         Color.clear.frame(height: topContentInset).id("feed.top")
│         ForEach(snapshot.items) { row(for: item) }         ← строки, см. §2
│         if pagination.nextCursor != nil { sentinel .onAppear → .nextPageThresholdReached }
│         Color.clear.frame(height: bottomContentInset)       ← 80pt под tab bar
│       } }
│   ├── .overlay(top) { refreshLoader }  — GooeyPillLoader (см. §3)
└── nav-bar back-accessibility action "Обновить" (VoiceOver pull-to-refresh)

Нижний tab bar — не рисуется самой лентой; лента лишь сообщает состояние через
environment `tabBarScrollChrome` (collapse) и `rootBottomContentDark` (тёмный/светлый
контент таббара поверх видео) — сам таббар в AppCore/RootScreen (вне области).

Оверлеи поверх ленты, управляемые FeedScreen:
├── heroOverlay — «летящее» превью поста при заходе в PostViewer / возврате из него
│   (GeometryReader + позиционированный Image, следует за heroFrame)
└── MediaZoomOverlay (через environment \.mediaZoomOverlay, DesignSystem) — глобальный
    слой для pinch-to-zoom (см. §4)
```

---

## 2. Виды строк (`FeedRenderItem`, `Domain/Sources/Render/FeedRenderItem.swift:5-40`)

Плоский список элементов ленты собирается `FeedRenderSnapshotBuilder.build(from:)`
(`Domain/Sources/Render/FeedRenderSnapshotBuilder.swift:23-128`) из `FeedState.posts` +
сторис + промо + publish-задачи. На каждый пост (если не reels) генерируется
**до 5 отдельных строк**: header → media → actions → description(опц.) → metadata.
Reels-пост генерирует только `media` (с `overlayHeader` внутри той же строки).

| Строка | View | Layout / размеры |
|---|---|---|
| `.storiesRail` | `FeedStoryRailRow` | горизонтальный `ScrollView`, аватарки 72×72, ячейка 88pt шириной, spacing 8, leading inset 8, trailing 12 |
| `.rafflePromo` | `FeedRafflePromoRow` | баннер розыгрыша на всю ширину контейнера (`displayWidth`), таймер/место/иконки |
| `.publishStatus` | `FeedPublishStatusRow` | строка высотой `minimumTouchTarget + 2*spacing.sm`, превью 44×44 (`minimumTouchTarget`), радиус `theme.radii.md` |
| `.postHeader` | `FeedPostHeaderRow` | высота 56pt, аватар 34×34 circle, имя+тег, адрес, ellipsis-меню 24×24 |
| `.media` | `FeedPostMediaRow` | `aspectRatio(1/displayHeightRatio, .fit)` на всю ширину; для reels принудительно 16:9, иначе clamp `[1/1.91, 16/9]` по максимальному соотношению среди `media` |
| `.actions` | `FeedPostActionsRow` | иконки 24×24, spacing 12, подпись «нравится N» ниже |
| `.description` | `FeedPostDescriptionRow` | 2 строки по умолчанию + кнопка "ещё"/"свернуть" |
| `.metadata` | `FeedPostMetadataRow` | "Посмотреть комментарии" + относительная дата |
| `.paginationFooter` | `FeedPaginationFooterRow` | `ProgressView` (loading) / кнопка "Повторить" (failed) / пусто (idle/exhausted) |

id каждой модели — детерминированная строка вида `feed.post.<id>.header`,
`feed.post.<id>.media.primary`, … (`FeedRenderSnapshotBuilder.swift:52-116`), поэтому
SwiftUI `ForEach`/diffing не пересоздаёт непострадавшие строки при точечном апдейте поста.

---

## 3. Скролл-поведение

Все реализовано через нативные SwiftUI scroll-модификаторы поверх одного
`ScrollView`+`LazyVStack` (не через `UIScrollViewDelegate` напрямую, кроме карусели
медиа — см. §4), `FeedTextureTimelineView.swift:60-157`:

- **Верхний якорь/inset.** `topContentInset = safeAreaInsets.top + 44 (navBarHeight) +
  18 (navBarSpacing)`; нижний — `bottomContentInset = 80` (`Metrics`, строки 342-347).
- **Пагинация.** Сентинел `Color.clear.frame(height:1).id("feed.nextPageThreshold")` с
  `.onAppear { send(.nextPageThresholdReached) }`, показывается только пока
  `pagination.nextCursor != nil` (строки 70-75). `FeedPaginationState`
  (`Domain/Sources/State/FeedState.swift:14-20`) = `idle(next:)/loading(next:)/exhausted/
  failed(next:,FeedError)`.
- **Отслеживание положения скролла.** Единый `.onScrollGeometryChange(for:
  FeedScrollGeometrySample.self, of: FeedScrollGeometrySample.init)` (строки 88-101,
  `FeedScrollGeometrySample` = `typealias` на `TabBarScrollGeometry`,
  `DesignSystem/Components+TabBarScrollCollapse.swift:3-33`) с четырьмя независимыми
  трекерами, каждый апдейт кадра:
  1. **Collapse таббара** — `FeedTabBarCollapseTracker`/`TabBarScrollCollapseModel`
     (`Components+TabBarScrollCollapse.swift:35-98`): копит `accumulatedDelta`,
     порог разворота направления **10pt**, сбрасывается при развороте знака или у
     верхнего/нижнего края (`scrollableSlack = 1`). Результат идёт в
     `environment(\.tabBarScrollChrome).setCollapsed(_:)`.
  2. **Скрытие nav-бара** — `FeedHeaderHideTracker`/`FeedHeaderHideModel`
     (`FeedTabBarCollapse.swift:9-124`): `progress` 0…1, `transitionDistance = 72pt`,
     rate-limited переход (`minTransitionDuration = 0.2s`, `maxFrameDelta = 1/30s`),
     `snapThreshold = 0.5`. При `instant` (Reduce Motion) прыгает мгновенно. Наружу —
     `applyHeaderHidden` → `withAnimation(theme.motion.easeInOut(duration.standard))`
     меняющий `isHeaderHidden`, который толкает `.headerChrome(hidden:)`
     (`FeedContainerView.swift:592-602`): `.offset(y: -maxY)` (уезжает вверх за экран)
     + `opacity 0` под Reduce Motion вместо сдвига.
  3. **Pull-to-refresh** — `updateRefreshState` (строки 195-204): `pullDistance =
     max(0, -(offsetY+topInset))`, `triggerDistance = minimumTouchTarget +
     spacing.md`; состояния `idle→pulling→armed→refreshing`
     (`FeedRefreshInteraction`, строки 402-432); коммит — на конце
     `.onScrollPhaseChange` при переходе `interacting → не interacting`, если armed
     (строки 206-212), либо через VoiceOver-action «Обновить» (строки 140-142,
     214-217).
  4. **"Наверху ли лента"** — порог `topVisibilityThreshold = 1pt` (строка 165),
     шлёт `.timelineTopVisibilityChanged(_:)`.
- **Refresh-индикатор** — не системный `UIRefreshControl`/`.refreshable`, а кастомный
  `GooeyPillLoader` (см. §Разное ниже), заанкоренный либо на прямоугольник вордмарк-пилюли
  в nav-баре (`refreshAnchor`), либо как отдельный кружок (`FeedRefreshLoader`, строки
  350-364).
- **`onRefresh`** — `async` замыкание из `FeedScreen.refresh()` (строки 201-207):
  посылает `.refreshRequested` и поллит `state.refreshRequestGeneration` каждые 80ms,
  пока не станет `nil`.
- **Программный скролл к посту** — `scrollTarget: Binding<PostID?>`, реализован через
  `ScrollViewReader.scrollTo(target, anchor: .center)` внутри
  `withTransaction(\.disablesAnimations, true)` (строки 132-139) — т.е. **без анимации**.
  Используется при открытии анкора (deep-link на конкретный пост) и при
  синхронизации hero-transition.
- **`FeedVisibleMediaTracker`** (`FeedContainerView.swift`/объявлен в
  `FeedTextureTimelineView.swift:523-535`) — держит текущий индекс медиа-карусели на
  пост, плюс `register(_:onRequest:)`/`request(_:index:)` — позволяет снаружи
  «телепортировать» карусель на нужную страницу (используется при синхронизации с
  PostViewer).
- **"Активный"/воспроизводимый пост.** Нет глобального centralized-visibility-трекера
  уровня списка (как «наиболее видимая ячейка» у Texture/UITableView): вместо этого
  каждая `FeedPostMediaRow` сама слушает `.onAppear/.onDisappear` → `isVisible`
  (`FeedPostMediaRow.swift:99-100`), и видео/анимированная картинка воспроизводится
  только при `isVisible && index == clampedCurrentIndex` (autoplay-условие). Impression
  ("пост стал видимым") идёт через `.onAppear` на **actions**-строке →
  `.postBecameVisible(model.postID)` (`FeedTextureTimelineView.swift:321`, обработка —
  reducer, app-логика).
- **Затемнение/подсветка таббара под видео** — `FeedBottomToneTracker`
  (`FeedTextureTimelineView.swift:537-560`): считает тёмным таббар, если видео/reels-медиа
  пересекает нижнюю "полосу" таббара (`stripMinY = timelineFrame.maxY -
  rootTabBarVisualHeight`), прокидывается через `.rootBottomContentDark(_:)`.
- **Скрытие ленты при hero-анимации** — `FeedContentReveal` (`FeedContainerView.swift:10-19`,
  `.hidden/.anchor(postID)/.full`) — управляет `opacity` конкретной строки-якоря на время
  полёта hero-изображения (см. §Hero ниже), плюс полностью прячет всю ленту (`opacity(0)`)
  пока `.hidden`.
- **Contentless-заглушки.** `FeedLoadingView` — скелетон-версия ScrollView'а
  (`scrollDisabled(true)`, `FeedContainerView.swift:434-518`), с горизонтальным
  скелетоном сторис (5 кружков) + 3 скелетона поста.
- **Обновление живых постов через polling (не scroll, но питает prepend/insert).**
  `FeedPollingPolicy` (`Domain/Sources/Models/FeedPollingPolicy.swift`): interval **10s**,
  `windowBucketSize = 20`, `windowLimit = 30` — app-логика (пропущено подробное чтение
  reducer/effects по заданию), но именно она стоит за insert/merge новых постов сверху
  ленты, которые видны как growth/reflow LazyVStack.
</br>

**Инсеты/вставка/удаление анимации.** Явного кастомного insert/delete/move animation
(`withAnimation` на списке) для строк постов не найдено, кроме:
- `.animation(theme.motion.easeInOut(duration.fast), value: hasRafflePromo)` на весь
  `LazyVStack` (строки 78-81) — только на факт присутствия promo-баннера;
- SwiftUI `ForEach` использует стабильные `Identifiable.id`, так что вставка/удаление
  элементов анимируется дефолтным SwiftUI list-diffing (без явного `.transition`),
  если её оборачивают в `withAnimation` на уровне reducer/actions (не в этой части
  кода).

---

## 4. Медиа

### Изображения — `RemoteImageView` (`DesignSystem/Sources/Components+RemoteImage.swift:17-286`)
- Источник: одиночный `URL`+`maxPixelSize` **или** массив `MediaImageVariant`
  (responsive-варианты) + `displayWidth` — выбор ближайшего по ширине варианта делает
  `mediaLoader.image(for:displayWidth:)` (протокол `MediaLoading`,
  `PostboxCore/Sources/MediaLoading.swift:14-26`: `image(for:maxPixelSize:)`,
  `image(for:fillingPixelSize:)`, `image(for:variants:displayWidth:)`,
  `prefetch(urls:maxPixelSize:)`, `cachedImage(for:...)`, `cachedFileURL(for:)`).
- Фазы: `idle/loading/loaded/failed` (`RemoteImagePhase`); плейсхолдер — функция,
  переданная вызывающим кодом (в ленте — либо `EmptyView`, либо скелетон/цвет/иконка).
  **Blurhash/thumbhash не используется** (явно проверено grep — совпадений нет);
  прогрессивная загрузка — только "покажи закэшированный самый маленький вариант, пока
  грузится нужный" (`revealsProgressively`, строки 136-147).
- Рендер по умолчанию — `RemoteImageSurface` (`UIViewRepresentable` над `UIImageView`
  внутри `RemoteImageContainer`), не чистый SwiftUI `Image` — кросс-фейд через
  `UIView.transition(..., duration: 0.2, options: .transitionCrossDissolve)`
  (строки 275-285); есть альтернативный чистый-SwiftUI путь `rendering: .swiftUI`
  (`RemoteImageSwiftUIContent`, строки 181-207) с тем же 0.2s crossfade через
  `.animation`+`.transition(.opacity)`.
- `fills: Bool` переключает `contentMode` между `.scaleAspectFill`/`.scaleAspectFit`.

### Аватары — `StoryRingAvatar` при наличии сторис/загрузки, либо простой `Circle().fill`+инициалы.

### GIF/анимированные изображения — `AnimatedRemoteImageView`
(`DesignSystem/Sources/Components+AnimatedRemoteImage.swift:13-236`)
- Стратегия: статичный кадр сразу через `RemoteImageView`, а «анимированность»
  подгружается асинхронно и превращается в **бесшумный зацикленный видеофайл**, который
  проигрывается через `AVPlayerLayer` (`AnimatedImageLoopPlayerView`, строки 181-236) и
  кроссфейдится поверх статики (`.transition(.opacity)`, `theme.motion.easeInOut`).
  Конвертация — `AnimatedImageVideoTranscoder.videoURL(cacheIdentifier:sourceFileURL:
  maxPixelSize:)` (`AnimatedImageVideoTranscoder.swift`, интерфейс на строках 9-11,
  логика конвертации не читалась целиком — не в узком скоупе экрана).
- Включается только если `isPlaying && isOnScreen && !reduceMotion && transcoder != nil`
  (строка 102) — то есть отключается под Reduce Motion.
- `videoMaxPixelSize` по умолчанию 720 (в отличие от статики — 1080).

### Видео — Metal-рендер, НЕ `AVPlayerLayer`
(`DesignSystem/Sources/Components+MetalVideo.swift`, `MetalVideoPlayback.swift`,
`MetalVideoRenderSurface.swift`)
- `MetalVideoView` — `UIView` с `layerClass = CAMetalLayer`; рендер через
  `MetalVideoRenderer`, который тянет кадры из `AVPlayerItemVideoOutput` — в
  комментарии к коду прямо сказано: **«заменяет `AVPlayerLayer`, чтобы скролл ленты не
  конкурировал с player layer в главном CA commit»** (`Components+MetalVideo.swift:10-12`).
- `MetalVideoPlayerView` (SwiftUI) → `MetalVideoSurface` (`UIViewRepresentable`) →
  `MetalVideoView`; `isMuted`/`autoplay`/`suspendsRendering`/`loops`/`compositing`
  (`.opaque`/`.blackKey`) как параметры (строки 174-224).
- Требование по URL: **AVPlayer не должен стримить прогрессивные remote-URL напрямую** —
  `FeedPostMediaRow.resolveLocalVideoURLs()` (строки 377-397) заранее резолвит и
  кэширует файл через `mediaLoader.fileURL(for:)`/`cachedFileURL(for:)`; HLS `.m3u8`
  — исключение, играется как есть.
- Автоопределение поворота видео из `preferredTransform` трека, snap к ближайшим 90°;
  для `.m3u8` принудительно 0° (`MetalVideoView.resolveRotation`/`rotationDegrees`,
  строки 144-167).
- Пауза при уходе приложения в фон / возврате (`willResignActiveNotification`/
  `didBecomeActiveNotification`, `MetalVideoPlayback.swift:39-56`), периодический
  прогресс-коллбэк раз в 0.25s (строки 57-65).
- **Video handoff.** `VideoTransitionHandoff` (`DesignSystem/Sources/
  VideoTransitionHandoff.swift:3-45`) — реестр `key → MetalVideoPlayback`, позволяющий
  **тому же самому** `AVPlayer`/плейбеку "переехать" из строки ленты в pinch-zoom-оверлей
  (см. ниже) без пересоздания плеера и без рестарта звука/позиции
  (`FeedPostMediaRow.borrowZoomPlayback`, строки 206-219).
- Автоплей условие: `isVisible && index == clampedCurrentIndex && !isMediaSuspended`, где
  `isMediaSuspended` учитывает `mediaSuspension` (сторонний environment-флаг),
  `isPaneActive`, активный/идущий звонок (`callActivity`) (строки 289-294, 320-331).
- Звук по умолчанию выключен (`isSoundMuted = true` на весь экран, единая переменная на
  таймлайн, `FeedTextureTimelineView.swift:50`); физическая кнопка увеличения громкости
  снимает mute (`.onSystemVolumeIncrease`, строки 94-98); кнопка mute/unmute в углу
  медиа (32×32, иконка 18×18, стекло, строки 424-437).

### Карусель — `MediaCarouselView` (`Feature/Sources/UI/MediaCarouselView.swift`)
- **Не** SwiftUI `TabView`: `UIViewRepresentable` над кастомным `EdgeAwareScrollView`
  (`UIScrollView` подкласс) с `isPagingEnabled = true`, `bounces = false`; контент —
  `UIHostingController` с `HStack(spacing:0)` из N страниц, ширина
  `= frameWidth × pageCount` (строки 4-68).
- Индекс страницы читается по завершении инерции/анимации
  (`scrollViewDidEndDecelerating`/`scrollViewDidEndScrollingAnimation`, округление
  `contentOffset.x / width`, строки 79-95).
- `EdgeAwareScrollView.gestureRecognizerShouldBegin` (строки 98-112) — при свайпе не
  начинает распознавание своего `panGestureRecognizer`, если направление скорее
  вертикальное, либо если уже на первой/последней странице и палец тянет "наружу" —
  это явно освобождает жест для внешнего dismiss-pan/interactive-pop.
- Программная синхронизация индекса — прямой `setContentOffset(animated:false)` в
  `updateUIView` (без анимации, чтобы не гоняться с собственным drag) при `abs(delta) >
  0.5` и только если не идёт drag/decelerate (строки 48-56).
- Page dots — `PageDotsIndicator` (см. ниже), «фото-счётчик» `N / M` показывается **только**
  если все элементы карусели — изображения (`showsPhotoCounter`,
  `FeedPostMediaRow.swift:458-460`).

### Pinch-to-zoom
- `FeedPinchZoomRecognizer` — `UIPinchGestureRecognizer` через
  `UIGestureRecognizerRepresentable` (`Feature/Sources/UI/FeedPinchZoomRecognizer.swift`),
  масштаб клампится в `[1, 4]` (`FeedPostMediaRow.Metrics.minZoom/maxZoom`).
- При начале жеста контент «поднимается» в глобальный оверлей `MediaZoomOverlay`
  (`DesignSystem/Sources/Components+MediaZoomOverlay.swift:4-121`, `@Observable`
  класс) — не просто `.scaleEffect` на месте: исходная строка прячется
  (`isZoomSourceHidden`) и в оверлей передаётся `AnyView` с тем же изображением/видео
  (переиспользуя `MetalVideoPlayback` через handoff, см. выше), плюс `sourceFrame`+
  `anchor: UnitPoint` для позиционирования и затемняющий фон (`dimProgress`, макс.
  opacity 0.8) — своего рода ручной shared-element zoom, не системный
  `UIScrollView` zoom.
- Финал — `zoomOverlay.end(...)` с анимацией возврата (`spring(duration.standard)` или
  `easeInOut(duration.short)` под Reduce Motion) + commit-haptic
  (`FeedPostMediaRow.swift:127-234`).

### Дабл-тап лайк
- Двойной тап на медиа (`.onTapGesture(count: 2)`) → если пост ещё не лайкнут — плюс
  один "burst" (`LikeBurstOverlay`, `DesignSystem/Sources/Components+LikeBurst.swift:4-78`):
  `phaseAnimator` по фазам `idle→pop→linger→fade` (масштаб 0.6→1→1→0.85, opacity 0→1→1→0),
  тень `radius 12`, отключается под Reduce Motion, лёгкий `.commitLight` haptic.

### Скелетоны/шиммер
- `SkeletonView`/`SkeletonCircle`/`SkeletonLine` (`DesignSystem/Sources/
  Components+Shimmer.swift:6-98`): движущийся 3-стопный градиент (`clear→highlight→clear`),
  ширина полосы 70% контейнера, `duration = theme.motion.duration.shimmer`,
  `.repeatForever(autoreverses:false)`, выключается под Reduce Motion (просто не
  анимирует). Отдельный, более общий `waveShimmer`
  (`WaveShimmerModifier`, строки 139-256) диагональным свипом — в самой ленте не
  использован напрямую, общая инфраструктура DesignSystem.

---

## 5. Текст

- Шрифты — через `theme.typography.*` (design tokens; конкретные `UIFont`/размеры не
  зашиты в файлах ленты, кроме описания поста, см. ниже) — заголовок/тело/капшены и
  т.д. заданы темой, не хардкодом в Feed-файлах.
- **Богатый текст описания поста** — не `AttributedString`-литералами, а руками собран
  `FeedPostAttributedTextBuilder.make(...)` (`Feature/Sources/UI/
  FeedPostRows.swift:319-429`) в `NSAttributedString`:
  - имя автора жирным (`KorpuFont.uiFont(16, .semibold, relativeTo: .body)`) + текст
    поста обычным (`KorpuFont.uiFont(16, .regular, relativeTo: .body)`);
  - произвольные диапазоны (`FeedPostTextAttribute`, `Domain/Sources/Models/
    FeedModels.swift:18-42`) с `fontSize`, `isBold/isItalic/isUnderlined/
    isStrikethrough`; курсив при отсутствии italic-варианта шрифта синтезируется через
    аффинный сдвиг `shear = 0.212556…` (`FeedPostRows.swift:404-425`);
  - хэштеги — regex `#[a-zA-Z0-9_]+` (строка 322), красятся в `accentPrimary`;
  - упоминания (`@ник`) — своя схема линков `stratoapp-feed-mention://open?nickname=`
    (`Domain/Sources/Models/FeedPostMention.swift:4-46`), regex
    `(?<![\p{L}\p{N}_.@/])@[\p{L}\p{N}_](?:[\p{L}\p{N}_.]*[\p{L}\p{N}_])?`; тап
    перехватывается через `.environment(\.openURL, OpenURLAction { ... })`
    (`FeedPostRows.swift:258-262`), не системный переход.
- **Текст поста может прийти как JSON** ("attributedText" с полями `plainText`/
  `attributes`) — `FeedPostTextContent(rawText:)` парсит вручную через
  `JSONSerialization`, с валидацией диапазонов от выхода за границы UTF-16
  (`FeedModels.swift:62-163`) — app-уровень (формат данных), но напрямую определяет,
  что видит текстовый рендерер.
- **Усечение + "ещё"/"свернуть".** `FeedPostDescriptionRow`
  (`Feature/Sources/UI/FeedPostRows.swift:225-317`): `lineLimit(isExpanded ? nil : 2)`;
  нужна ли кнопка вообще — определяется **не** через `Text` truncation API, а через
  оффскрин `UILabel.sizeThatFits` (полная высота с `numberOfLines=0` против высоты с
  `numberOfLines=2`, строки 301-311) — если высоты отличаются, кнопка показывается.
  Разворот анимируется `theme.motion.spring(duration.standard)`, кроме Reduce Motion
  (мгновенно). Хит-зона кнопки — `minimumTouchTarget` через компенсирующий
  `.padding(.vertical, -expansionHitSlop)` (строки 246-282).
- **Счётчики (лайки/комменты/шеры).** Кастомное форматирование "1.2K"/"3.4M"
  (`FeedPostActionsRow.formatCount`, строки 207-212) + `.numericTicker(currentValue:)`
  (`DesignSystem/Sources/Components+NumericTicker.swift:12-28`) — обёртка над нативным
  `.contentTransition(.numericText(value:))` с опциональным success-haptic'ом при росте.
- **Дата.** `createdAt.formatted(.relative(presentation: .named))` (метаданные,
  `FeedPostRows.swift:448`) — системный relative formatter, не своя логика "N минут назад".
- **Имя автора + служебный тег.** `FeedAuthorNameLabel` — имя (`lineLimit(1)`,
  `layoutPriority(1)`) + опциональный `ProfileTagNameBadge` (бейдж статуса профиля).

---

## 6. Accessibility

- Пронизывающие `accessibilityIdentifier` почти на каждом элементе управления/строке —
  устойчивый префикс `feed.*`/`feed.post.<id>.*` (десятки уникальных id: `feed.timeline`,
  `feed.refresh.indicator`, `feed.likeButton`, `feed.commentsButton`, `feed.shareButton`,
  `feed.post.<id>.header/media/actions/description/metadata/carousel/mute/taggedUsers/
  likedUsers`, `feed.story.<id>`, `feed.story.mine.button`, `feed.story.create`,
  `feed.story.create.pan`, `feed.publishStatus.*`, `feed.menu.*` через `identifierPrefix`
  и т.д.).
- `accessibilityLabel`/`accessibilityValue` на интерактивных элементах: лайк/комменты/
  шер-кнопки, mute-кнопка, кнопка тегнутых пользователей, кнопки профиля/уведомлений/
  создания поста, фото-счётчик (`"N / M"` через `String(format: L(...))`,
  `FeedPostMediaRow.swift:476-482`), собственная сторис-ячейка (`accessibilityValue`
  показывает процент аплоада, `FeedStoryRailRow.swift:204-220`).
- **VoiceOver custom actions:**
  - на всей ленте — `"Обновить"` (`.accessibilityAction(named:)` эквивалент
    pull-to-refresh, `FeedTextureTimelineView.swift:140-142`);
  - на собственной сторис-ячейке — `"Новая история"` при аплоаде
    (`FeedStoryRailRow.swift:107-110`).
- Группировка — `.accessibilityElement(children: .contain)` на строках-контейнерах
  (header/actions/media/меню и т.д.), т.е. VoiceOver обходит их как логический узел, а
  не плоский список подэлементов.
- `.accessibilityHidden(true)` на декоративных слоях: gooey-блоб пул-ту-рефреша, page
  dots (`PageDotsIndicator`, decorative — реальная информация о странице дублируется
  фото-счётчиком с `accessibilityLabel`), иконки, градиенты, лайк-burst,
  media-zoom-оверлей.
- **`StoryRingAvatar`** во время аплоада подменяет представление для VoiceOver на
  `ProgressView(value:)` целиком (`StoryRingAccessibilityModifier`,
  `DesignSystem/Sources/Components+StoryRingAvatar.swift:736-768`) — так VO озвучивает
  прогресс-бар, а не декоративное кольцо.
- **Differentiate Without Color.** Просмотренные сегменты кольца сторис дополнительно
  получают штрихованный `dash`-паттерн (`[ringWidth, ringWidth*2]`), когда включена
  системная настройка (`Components+StoryRingAvatar.swift:594-628, 677-682`) — не
  полагается только на цвет.
- **Reduce Motion** учитывается почти в каждом анимированном месте ленты: pull-to-refresh
  (статичный вариант лоадера, `GooeyPillStaticLoader`), кольца сторис (мгновенные
  переходы вместо reveal-анимации), скрытие nav-бара (fade вместо offset), like-burst
  (не показывается вообще), zoom/hero-переходы (короче/без spring), автоплей GIF
  (отключается), shimmer (не анимируется).
- Кнопка "ещё" в описании поста получает увеличенную хит-зону до `minimumTouchTarget`
  без визуального увеличения (компенсирующий отрицательный padding,
  `FeedPostRows.swift:275-281`) — минимальный размер тач-таргета выдержан явно везде,
  где кнопка визуально меньше 44pt (mute/tagged/cancel/retry/dismiss и т.д. — через
  `theme.layoutMetrics.minimumTouchTarget`).
- Полей вроде `accessibilityRotor`, `accessibilityScrollAction`, явного
  `accessibilityCustomContent` в файлах ленты не найдено — не входит в набор
  используемых возможностей.

---

## 7. Замечания к «Texture-специфике» (preload/display range, async decode, node reuse)

Поскольку в области ленты Texture отсутствует (см. §0), пункты про
ASRangeController/preload-и-display-range/node-recycling **неприменимы буквально**.
Ближайшие функциональные аналоги, которые реально есть и на которые стоит смотреть при
портировании в Blink:

- **"Preload" следующей страницы** — не диапазон ячеек, а один точечный триггер:
  1pt-высоты `Color.clear` в конце списка с `.onAppear` (`FeedTextureTimelineView.swift:
  70-75`). Никакого настраиваемого "leading/trailing screens" параметра нет.
- **Prefetch картинок** — точечный, не по видимому диапазону: при смене
  `snapshot.generation` (т.е. на каждое обновление снапшота) префетчатся постер-URL
  первых **10** медиа-постов (`.suffix(10)`!) через
  `mediaLoader.prefetch(urls:maxPixelSize: 1080)` (`FeedTextureTimelineView.swift:
  122-131`) — не «следующие N экранов», а фиксированное окно по количеству элементов
  снапшота.
- **Async decode** — обеспечивается не рендерером ленты, а самим `MediaLoading`
  (`await mediaLoader.image(for:...)`), вызванным из `.task(id: source)` в
  `RemoteImageView` (§4) — т.е. декодирование асинхронно на уровне отдельного View, не
  батчами уровня списка.
- **"Переиспользование ячеек"** — SwiftUI `LazyVStack` не даёт классического
  cell-reuse ASDisplayNode; вместо этого используется `.id(model.postID)` на строке
  media (`FeedTextureTimelineView.swift:312`) и стабильные `id` у всех render-моделей
  (§2) для identity-based diffing — конкретные политики маунта/анмаунта вне ленты,
  управляются самим SwiftUI.
- Никакого явного управления приоритетом рендера/decode (аналог `ASInterfaceState`,
  `recursivelyEnsureDisplaySynchronously`, `neverShowPlaceholders`) в коде ленты нет.

---

## 8. Сводная таблица возможностей

Легенда «уровень»: **framework** — рендер/layout/scroll/gesture/animation/text/media/
accessibility (то, что нужно воспроизвести в Blink); **app** — данные/сеть/кэш-политика/
аналитика (упоминается для контекста, не для копирования 1:1).

| # | Возможность | Где (file:line) | Как (API) | Числа | Уровень |
|---|---|---|---|---|---|
| 1 | Лента = `ScrollView`+`LazyVStack`, НЕ Texture | `FeedTextureTimelineView.swift:60-77` | SwiftUI `ScrollView`, `LazyVStack(spacing:0)` | spacing 0 | framework |
| 2 | Верхний/нижний контент-инсет | `FeedTextureTimelineView.swift:236-242,342-347` | `Color.clear.frame(height:)` спейсеры | top = safeArea.top+44+18; bottom = 80 | framework |
| 3 | Порог пагинации (load next page) | `FeedTextureTimelineView.swift:70-75` | 1pt sentinel `.onAppear` | высота 1pt | framework/app-триггер |
| 4 | Единый геометрия-трекер скролла | `FeedTextureTimelineView.swift:88-101` | `.onScrollGeometryChange(for:of:)` | — | framework |
| 5 | Фазы скролла (drag/idle) | `FeedTextureTimelineView.swift:102-106` | `.onScrollPhaseChange` | — | framework |
| 6 | Collapse таббара по скроллу | `DesignSystem/Components+TabBarScrollCollapse.swift:35-98` | накопление delta + гистерезис | порог разворота 10pt, slack 1pt | framework |
| 7 | Скрытие nav-бара при скролле вниз | `FeedTabBarCollapse.swift:9-124`, `FeedContainerView.swift:592-602` | rate-limited progress-модель + `.offset`/`.opacity` | distance 72pt, minDur 0.2s, snap 0.5 | framework |
| 8 | Кастомный pull-to-refresh (без `UIRefreshControl`) | `FeedTextureTimelineView.swift:195-234,350-432` | Canvas-based `GooeyPillLoader` | triggerDistance = minTouch+spacing.md; overpull max 1.35x | framework |
| 9 | Gooey-метабол анимация лоадера | `DesignSystem/Components+GooeyPillLoader.swift:141-343` | `Canvas` + `.addFilter(.alphaThreshold)`+`.blur` (metaball) | beadRadius 14, dropDistance 34, detachGap 18, 32-step quantization | framework |
| 10 | Свечение бренд-пилюли при pull | `FeedContainerView.swift:584-590`, `GooeyPillLoader.swift:381-412` | `.shadow`+`.scaleEffect` модификатор | glowOpacity 0.385, glowRadius 13.2 | framework |
| 11 | Скрытие таббар edge-эффекта (iOS 26) | `FeedTextureTimelineView.swift:562-571` | `.scrollEdgeEffectHidden(_:for:.top)` (`#available(iOS 26)`) | — | framework |
| 12 | Программный scroll-to-post без анимации | `FeedTextureTimelineView.swift:132-139` | `ScrollViewReader.scrollTo`+`withTransaction(disablesAnimations:true)` | anchor `.center` | framework |
| 13 | Prefetch постеров (окно из 10) | `FeedTextureTimelineView.swift:122-131` | `mediaLoader.prefetch(urls:maxPixelSize:)` | 10 постов, 1080px | app (media-инфра) |
| 14 | «Тёмный» таббар под видео | `FeedTextureTimelineView.swift:537-560` | пересечение frame медиа с нижней полосой | — | framework |
| 15 | Раздельная видимость всей ленты (`FeedContentReveal`) | `FeedContainerView.swift:10-19` | `opacity` по условию `.hidden/.anchor/.full` | — | framework |
| 16 | Hero shared-element переход в PostViewer | `FeedScreen.swift:247-450`, `PostViewer/Interface/.../PostViewerTransitionContext.swift:27-68` | ручное отслеживание `CGRect` (`onGeometryChange`) + `withAnimation`+completion-continuation оверлея-Image | попыток анкор-скролла 8×16ms, timeout 8s | framework |
| 17 | Интерактивный dismiss-pan (profilePosts hero) | `FeedDismissPanGesture.swift:4-95` | `UIGestureRecognizerRepresentable` над `UIPanGestureRecognizer` | resistance 0.55, commit 28% ширины/800pt/s, scale до 0.9 за 420pt | framework |
| 18 | Арбитраж dismiss-pan vs карусель/скролл | `FeedDismissPanArbitration.swift:1-36` | `UIGestureRecognizerDelegate` (`shouldBegin`,`shouldRequireFailureOf`) | tolerance первой страницы 0.5pt | framework |
| 19 | Подавление interactive-pop при листании карусели | `FeedPostMediaRow.swift:277-279`, `FeedDismissPanArbitration.swift:16-18` | `.suspendsInteractivePopGesture(_:)` | активно при mediaIndex>0 | framework |
| 20 | Горизонтальная пагинируемая карусель медиа | `MediaCarouselView.swift:4-68` | `UIViewRepresentable`→`UIScrollView(pagingEnabled)`+`UIHostingController` | contentWidth = frame×count | framework |
| 21 | Индекс страницы карусели по инерции | `MediaCarouselView.swift:79-95` | `scrollViewDidEndDecelerating/…Animation` | round(offset/width) | framework |
| 22 | Edge-aware блокировка свайпа карусели | `MediaCarouselView.swift:98-112` | `UIGestureRecognizerDelegate.gestureRecognizerShouldBegin` | — | framework |
| 23 | Page dots с окном (windowed dots) | `DesignSystem/Components+PageDotsIndicator.swift:4-95` | `PageDotsWindow` расчёт scale/offset | maxVisibleDots 5, peekScale 0.5, dot 8pt (в Feed) | framework |
| 24 | Фото-счётчик «N / M» (только фото) | `FeedPostMediaRow.swift:458-483` | `Text`+`.frostGlass(Capsule)` | высота 32, паддинг 12/12 | framework |
| 25 | Pinch-to-zoom медиа (фото/видео) | `FeedPostMediaRow.swift:127-234`, `FeedPinchZoomRecognizer.swift:4-47` | `UIGestureRecognizerRepresentable`(pinch) + `MediaZoomOverlay` (`@Observable`) | zoom clamp [1,4] | framework |
| 26 | Zoom-оверлей — глобальный слой, а не локальный scaleEffect | `DesignSystem/Components+MediaZoomOverlay.swift:4-121` | `EnvironmentValues.mediaZoomOverlay`, ручное позиционирование по `sourceFrame`+`anchor` | maxDimOpacity 0.8 | framework |
| 27 | Video handoff между строкой ленты и zoom-оверлеем | `DesignSystem/VideoTransitionHandoff.swift:3-45`, `FeedPostMediaRow.swift:206-219` | реестр `key→MetalVideoPlayback`, "заимствование" плейбека | — | framework |
| 28 | Двойной тап = лайк + heart burst | `FeedPostMediaRow.swift:120-125`, `DesignSystem/Components+LikeBurst.swift:4-78` | `.onTapGesture(count:2)` + `phaseAnimator` | 4 фазы, scale 0.6→1→1→0.85 | framework |
| 29 | Mute/unmute по кнопке и по громкости устройства | `FeedPostMediaRow.swift:94-98,424-437` | `.onSystemVolumeIncrease`, tap toggle | кнопка 32×32 | framework |
| 30 | Metal-рендер видео (не `AVPlayerLayer`) | `DesignSystem/Components+MetalVideo.swift:10-169` | `CAMetalLayer`+`AVPlayerItemVideoOutput` через `MetalVideoRenderer` | — | framework |
| 31 | Автоопределение поворота видео | `Components+MetalVideo.swift:144-167` | `preferredTransform`→snap к 90° | m3u8 форс 0° | framework |
| 32 | Локальное кэширование видео перед проигрыванием | `FeedPostMediaRow.swift:371-401` | `mediaLoader.fileURL(for:)`/`cachedFileURL(for:)` | m3u8 исключение | app (media policy) |
| 33 | Пауза видео при уходе приложения в фон | `MetalVideoPlayback.swift:39-56` | `UIApplication.willResignActive/didBecomeActive` | — | framework |
| 34 | Автоплей видео/GIF по видимости+активной странице | `FeedPostMediaRow.swift:99-101,269,320-331` | `isVisible && index==currentIndex && !suspended` | — | framework |
| 35 | GIF → локальный looping-видео | `DesignSystem/Components+AnimatedRemoteImage.swift:13-236` | `AVPlayerLayer`+транскод в файл | still→video кроссфейд short-duration | framework |
| 36 | Async image loading + фазы | `DesignSystem/Components+RemoteImage.swift:17-286` | `.task(id:)`+`MediaLoading` протокол | maxPixelSize default 1080 | framework |
| 37 | Responsive image variants по ширине | `Components+RemoteImage.swift:47-62,131-157` | `MediaImageVariant` массив + `displayWidth` | — | framework |
| 38 | Кроссфейд картинки при подмене | `Components+RemoteImage.swift:275-285` | `UIView.transition(.transitionCrossDissolve)` | 0.2s | framework |
| 39 | Blurhash/thumbhash плейсхолдер | — (проверено, отсутствует) | — | — | (нет) |
| 40 | Aspect-ratio слота медиа + clamp | `FeedPostMediaRow.swift:88-90`, `FeedModels.swift:281-285`, `FeedRenderItem.swift:176-185` | `.aspectRatio(1/ratio, .fit)` | clamp [1/1.91, 16/9]; reels фикс 16:9 | framework |
| 41 | Skeleton/shimmer заглушки при холодной загрузке | `FeedContainerView.swift:434-518`, `DesignSystem/Components+Shimmer.swift:6-98` | движущийся 3-стопный градиент | duration=motion.shimmer; media block 264pt | framework |
| 42 | Story rail с градиентными кольцами и "просмотрено" | `FeedStoryRailRow.swift:11-260`, `DesignSystem/Components+StoryRingAvatar.swift:294-734` | `Circle().trim`/`AngularGradient`/`LinearGradient` по сегментам | storySize 72, ring width из темы | framework |
| 43 | Кольцо аплоада сторис (indeterminate/determinate) | `Components+StoryRingAvatar.swift:444-477,49-103` | `.trim(from:to:)`+rotation, либо непрерывный spin | — | framework |
| 44 | Переход "аплоад завершён → сегменты" (reveal) | `Components+StoryRingAvatar.swift:105-227,388-408` | явная state machine + `withAnimation(.easeOut(...))` | — | framework |
| 45 | Pull-to-create-story (свайп мимо своей сторис) | `FeedStoryRailRow.swift:57-93,235-358` | `.onScrollGeometryChange`+`.onScrollPhaseChange` на гориз. `ScrollView` | triggerDistance = storySize(72pt) | framework |
| 46 | Gooey-blob при pull-to-create-story | `FeedStoryRailRow.swift:361-396` | `Canvas`+`alphaThreshold`+`blur` (metaball, как у refresh) | — | framework |
| 47 | Perf-флаг `-PERF_B`: Lazy vs eager story rail | `FeedStoryRailRow.swift:22-46` | `LazyHStack` vs `HStack` по process arg | — | framework (эксперимент) |
| 48 | Publish-status строка (аплоад поста/сторис) | `FeedPublishTasksRow.swift:1-192` | `ProgressView`/symbol-replace transition | превью 44×44, радиус `radii.md` | framework |
| 49 | Success/failure haptics публикации | `FeedPublishTasksRow.swift:48-57` | `.hapticFeedback(.success/.failure, trigger:)` | — | framework |
| 50 | Rich-text описания (bold/italic/underline/strike, диапазоны) | `FeedPostRows.swift:319-429` | ручная сборка `NSAttributedString` | синтетический курсив shear 0.2126 | framework |
| 51 | Хэштеги подсветкой | `FeedPostRows.swift:320-326,386-392` | `NSRegularExpression` `#[a-zA-Z0-9_]+` | — | framework |
| 52 | Упоминания как кликабельные ссылки | `FeedPostMention.swift:4-46`, `FeedPostRows.swift:258-262,393-400` | своя URL-схема + `.environment(\.openURL)` | regex `@[\p{L}\p{N}_]...` | framework |
| 53 | Усечение описания + "ещё"/"свернуть" | `FeedPostRows.swift:225-317` | `lineLimit`+ оффскрин `UILabel.sizeThatFits` для решения "нужна ли кнопка" | collapsed = 2 строки | framework |
| 54 | Счётчики с "K"/"M" + rolling-digit | `FeedPostRows.swift:207-212`, `DesignSystem/Components+NumericTicker.swift:12-28` | `.contentTransition(.numericText(value:))` | 1000→"1.2K", 1_000_000→"1.2M" | framework |
| 55 | Относительная дата поста | `FeedPostRows.swift:448` | `Date.formatted(.relative(presentation:.named))` | — | framework |
| 56 | Контекстное меню поста (⋯) — кастомное frost-glass, не `UIMenu` | `FeedPostMenu.swift:1-20`, `DesignSystem/Components+PublicationActionMenu.swift:5-186` | anchored popup по `GeometryReader`-frame кнопки | width 220pt | framework |
| 57 | Bottom sheet с detents (комментарии) | `FeedContainerView.swift:71-80`, `DesignSystem/Components+BottomSheet.swift:203-226` | кастомный `.bottomSheet(sizing:.detents(...))` (не системный `.sheet(detents:)`) | collapsed 0.5, expanded 5/6 экрана | framework |
| 58 | Bottom sheet со стеком экранов (share/delete/report/...) | `FeedContainerView.swift:81-89,506-517` | `.bottomSheet(sizing:.adaptive, pushEdge:)` | push направление по "глубине" (0/1/2) | framework |
| 59 | Toast (уведомление снизу), авто-hide | `FeedActionSheets.swift:311-341`, `FeedContainerView.swift:63,120-130` | `.transition(.move+.opacity)`+`.task{ sleep 3s }` | 3s | framework |
| 60 | Full-screen cover для сторис/профиля/поствьювера, прозрачный фон | `FeedContainerView.swift:65-100` | `.fullScreenCover`+`.presentationBackground(.clear)` | — | framework |
| 61 | State crossfade между loading/empty/content | `FeedContainerView.swift:150-158,535-550` | `.stateCrossfade(contentPhase)` (DesignSystem модификатор) | — | framework |
| 62 | Bottom fade-градиент над таббаром | `FeedContainerView.swift:294-308` | `LinearGradient` 3 стопа | height 60pt | framework |
| 63 | Nav-бар «стеклянные» кнопки, скрываемые при скролле | `FeedContainerView.swift:185-282,592-602` | `NavGlassButton`/`NavGlassTitlePill`+`.headerChrome` | иконки 20pt | framework |
| 64 | Раздельная навигация по scope (main/profilePosts/userPosts/myPosts/singlePost) | `FeedContainerView.swift:132-183`, `FeedModels.swift:454-480` | своя `NavigationStack`-обёртка условно | — | app/framework-гибрид |
| 65 | Единый список accessibility-идентификаторов | по всей ленте | `.accessibilityIdentifier("feed....")` | десятки id | accessibility |
| 66 | VoiceOver custom actions (Обновить / Новая история) | `FeedTextureTimelineView.swift:140-142`, `FeedStoryRailRow.swift:107-110` | `.accessibilityAction(named:)` | — | accessibility |
| 67 | Кольцо сторис → ProgressView для VoiceOver при аплоаде | `Components+StoryRingAvatar.swift:736-768` | `.accessibilityRepresentation` | — | accessibility |
| 68 | Differentiate Without Color на кольцах сторис | `Components+StoryRingAvatar.swift:594-628,677-682` | dash `StrokeStyle` при `accessibilityDifferentiateWithoutColor` | dash `[width, 2×width]` | accessibility |
| 69 | Reduce Motion почти везде (список см. §6) | множество файлов | `@Environment(\.accessibilityReduceMotion)` ветвления | — | accessibility |
| 70 | Компенсация хит-зоны под 44pt без визуального роста | `FeedPostRows.swift:246-281` и др. | отрицательный padding / `.frame(minWidth/minHeight:)` | 44pt (`minimumTouchTarget`) | accessibility |
| 71 | Polling новых постов (не scroll-perf, но питает merge/prepend) | `FeedPollingPolicy.swift:3-7` | таймер-интервал, оконная политика | interval 10s, bucket 20, limit 30 | app |
| 72 | Prefetch-протокол медиа (`MediaLoading`) | `PostboxCore/Sources/MediaLoading.swift:14-26` | `async` протокол с кэш+prefetch методами | — | app (инфраструктура) |

---

## 9. Проверено-и-отсутствует (явно, не по умолчанию)

- `ASDisplayNode`/`ASTableNode`/`ASCollectionNode`/`ASNetworkImageNode`/`ASVideoNode`/
  `ASTextNode`/`AsyncDisplayKit` — нет нигде в `Modules/Feed`, `Modules/PostViewer`,
  `Modules/Stories` (grep, §0).
- Blurhash/Thumbhash — нет (grep по `Modules/Feed`+ключевым DesignSystem-файлам медиа).
- Явный ASRangeController-подобный preload/display-range конфиг — нет (см. §7).
- Системный `.refreshable`/`UIRefreshControl` — нет, заменён на кастомный
  `GooeyPillLoader` (§3, §8 п.8-10).
- Системный `.sheet(...)`/`UIContextMenuInteraction` для контекстного меню поста — нет,
  заменены на кастомные `.bottomSheet`/`.publicationActionMenu` (§8 п.56-58).
