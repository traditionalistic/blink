# Паритет Blink со SwiftUI и UIKit — чего не хватает

Дата: 2026-09-30, `main` 8d6ebae (подпроекты 1–21). Метод: публичный API `Sources/Blink` сверен со списками
SwiftUI (iOS 17–26) и платформенных возможностей UIKit, каждое «нет» — grep по `Sources/Blink` (выборочно
перепроверено: `onChange`, `task`, `TextField`, `GeometryReader`, `Observable`, `sheet`, `contextMenu`, `LazyVStack`,
`Color`, `foregroundStyle`, `simultaneousGesture`, `matchedGeometryEffect`, `fixedSize`, `zIndex`, `Path`, `mask`,
`position`, `ProgressView`, `Toggle`, `NavigationStack`, `Section`, пауза display link — 0 совпадений). Полные таблицы
по категориям с file:line — приложения A (SwiftUI) и B (UIKit).

## Обновление 2026-10-01

Таблицы ниже сохраняют исходный снимок `8d6ebae`; пометка missing в них не является доказательством отсутствия
в текущем коде. К `8e01953` реализованы подпроекты 22–24: `TimelineView(.animation)`, сон/пробуждение и метрики
кадров/ресурсов, Observation, Binding/Bindable, пользовательские ключи и объекты окружения, onChange и task.
Текущий статус, измеренная цена и ограничения потока данных — в [итоге плана 24](../plans/2026-09-30-data-flow.md#итог-исполнения).
Продолжение всего goal и следующие проверки — в [плане паритета и производительности](../plans/2026-10-01-parity-performance.md).
Следующий функциональный этап исходного порядка — готовый ввод текста; нативные поля пока реализованы только
в Demo. Полная повторная сверка остальных строк ещё не проведена.

## Обновление 2026-11-25

Подпроект 25 добавил нативные `TextField`, `SecureField`, `TextEditor`, `@FocusState`, `onSubmit`, однодиапазонный
`TextSelection`, наследуемые UIKit traits и авторост с `.lineLimit`. `FormDemo` и `ChatDemo` используют API библиотеки.
Пределы этого паритета и проверка актуального композера Stratoapp приведены в [плане 25](../plans/2026-10-01-text-input.md).

Подпроект 26 добавил `.contextMenu` на UIKit, `.sensoryFeedback` и копирование сообщения целиком или по диапазону
из системного окна чтения. В исходных таблицах ниже это закрывает часть строк контекстных меню, выделения и хаптики.
Остаются выделение непосредственно в отрисованном `Text`, общий `Menu`, общий API клавиатурных сокращений,
rich text в полях и нативный интерфейс macOS. Даты в разговоре Stratoapp покрывает существующий Blink List с
липкими строками. Для списка разговоров Stratoapp по-прежнему нужен переиспользуемый API свайпов.
[Сверка и приёмка подпроекта 26](../plans/2026-10-01-parity-performance.md#системные-взаимодействия-подпроект-26).

### Повторная сверка после подпроекта 26

Срез Blink `ed76ce5`, Stratoapp `ca6b28093`. Для Stratoapp проверен коммит `HEAD` в модулях чата, ленты,
просмотра постов и историй. Номера групп относятся к исходной таблице ниже. Матрица описывает код и публичные
контракты. Поведение на устройствах проверяется отдельно.

| Группа | Что уже покрывает Blink | Подтверждённый пробел и сценарий Stratoapp |
|---|---|---|
| 4. Навигация и презентации | `BlinkHostView` можно встроить в UIKit. `HostContextMenu` открывает системный лист выделения. Профиль, фото и комментарии в Demo открываются собственными оверлеями. | У Blink нет публичного стека маршрутов, `sheet`, полноэкранной презентации, диалогов и моста для произвольного UIKit-контроллера. `ChatContainerView` привязывает `NavigationStack` к маршрутам, открывает birthday picker с детентами и полноэкранные браузер и shared content. `FeedContainerView` полноэкранно открывает просмотр поста. |
| 5. Системные взаимодействия | Нативное меню сообщения, копирование, окно выделения и хаптика. Липкие строки покрывают даты. Горизонтальный drag покрывает жест ответа. | Нужны общие действия строки списка разговоров. `ChatListSwipeActionsController` раскрывает кнопки закрепления, переноса в запросы и удаления. Это отдельное поведение с конкуренцией за горизонтальный жест. |
| 6. Цвет | `RGBA`, наследуемый foreground, `colorScheme` из UIKit, палитры Demo, светлые и тёмные материалы, градиенты и template SF Symbols. | Семантический и asset-цвет, разрешаемый по окружению, общий `ShapeStyle` и tint для контролов. В Stratoapp тема задаёт accent для `ChatConversationSearchBar`, а просмотровщик применяет tint и к системным элементам. Поддержка широкой гаммы относится к группе 13. |
| 7. Жесты | Тап, двойной тап, long press, drag по оси, long press → drag, pinch и частные правила совместимости с UIScrollView. Свайп ответа в Demo работает. | Публичная композиция и приоритет жестов, состояние на время жеста, поворот и точка обычного тапа. Редактор фото `ChatPhotoEditorCanvas` совмещает magnify, rotate и drag. Это конкретный сценарий сложнее свайпа ответа. |
| 8. Layout | Стеки, padding, ограниченная и гибкая рамки, включая `maxWidth: .infinity`, safe area, трансформы и наблюдение геометрии. | `onGeometryChange` сообщает результат измерения. `GeometryReader` участвует в построении контента по доступной области. `ChatMediaViewer` и `ChatPhotoEditorCanvas` используют эту область в компоновке. Общие `Layout`, `ViewThatFits`, `fixedSize`, alignment guides, `position` и `zIndex` отсутствуют. |
| 9. Анимации | Пружины, транзакции и completion, переходы, FLIP для перестановок, keyframes и `TimelineView(.animation)`. | Синхронизация геометрии двух представлений по namespace, числовые переходы, пользовательский `Animatable`, фазовые и периодические расписания. `ChatConversationInputPanel` применяет matched geometry при записи, `ChatUnreadBadge` анимирует изменение счётчика. |
| 10. Скролл и контейнеры | Виртуализированный вертикальный `List`, скролл к его строке по ID, прокрутка к краям и смещениям, липкие даты, пейджинг и наблюдение прокрутки. | Общая привязка позиции к ID и виртуализация горизонтальных рядов и сеток. В `ChatMediaViewer` используется `LazyHStack` с `ScrollPosition`, в `PostViewerView` позиция синхронизируется с текущим постом в обе стороны, в `ChatAttachSheet` есть сетка. `ScrollController.scrollTo(id:)` адресует строки `List`. У обычного `ScrollView` доступны смещения и края. |
| 11. Фигуры и композиция | Встроенные SDF-фигуры, trim круга, градиенты, скруглённый clip, слои Metal, тени, blur и стекло. | Произвольные `Path` и маски, общий Canvas, режимы смешивания и цветовые фильтры. `ChatPhotoEditState+Shape` строит пути редактора, `ChatConversationChromeViews` использует градиентную маску UIKit. |
| 12. Контролы | Нативные текстовые поля, построенные вручную кнопки и индикаторы Demo, `UIViewRepresentable` для системных контролов. | Публичные `Button`, `ProgressView`, `Toggle`/slider с состоянием и семантикой, составные label/group и системный share. `ChatConversationInputPanel` и `FeedPublishTasksRow` показывают прогресс. `ChatDetailsQRSheet` использует `ShareLink`, просмотр медиа — `UIActivityViewController`. |
| 13. Медиа и дисплей | Локальные и asset-изображения, GIF, видео из `AVPlayer` в текстуру, управление видимостью в Demo и ограничение резидентных текстур. | Нет публичных фаз удалённой загрузки, явного тракта Display P3 и системной интеграции PiP/AirPlay/Now Playing. Для текущего переноса подтверждена необходимость удалённой загрузки и lifecycle медиа: `ChatMediaViewer` разрешает локальные и сетевые URL и управляет `AVPlayerLayer`, а видеокружок имеет плавающий player внутри приложения. Системный PiP — отдельная возможность Apple. |
| 14. Доступность | Accessibility-дерево UIKit, Dynamic Type, modal scope, labels, custom actions, reduce motion, reduce transparency и differentiate without color. | Альтернативные команды Voice Control, регулируемые действия, Smart Invert, Bold Text, Increase Contrast и роторы требуют API или платформенных проверок. В Stratoapp регулируемые действия есть на crop/adjustment и в `PostViewerClipProgressDriver`. |
| 15. iPad и клавиатура | Safe area, отслеживание экранной и плавающей клавиатуры через `UIKeyboardLayoutGuide`, раскрытие активного поля, UIKit traits для ввода и пауза рендера в фоне. | Нет общих app shortcuts, pointer/hover, size classes и публичного `scenePhase`. Проверка аппаратной клавиатуры, изменения размера окна и iPad-презентаций остаётся в ручной матрице. В `ChatMediaViewer` зависимость от размера окна видна в `containerRelativeFrame`. Документация UIKit отдельно определяет якорь iPad для share. |

Сверку можно повторить по следующим файлам Blink. [Хост UIKit](../../../Sources/Blink/Render/HostView.swift),
[геометрия](../../../Sources/Blink/View/Geometry.swift), [скролл](../../../Sources/Blink/View/ScrollController.swift),
[контролы и медиа](../../../Sources/Blink/View/Primitives.swift), [жесты](../../../Sources/Blink/View/Gestures.swift),
[презентация выделения](../../../Sources/Blink/Render/HostContextMenu.swift).

Контракты Apple проверены через Sosumi.

- `NavigationStack` синхронизирует маршруты с push/pop. `sheet` управляется binding, UIKit даёт детенты, а системный share на iPad требует popover с якорем. [NavigationStack](https://sosumi.ai/documentation/swiftui/navigationstack), [sheet](<https://sosumi.ai/documentation/swiftui/view/sheet(ispresented:ondismiss:content:)>), [UISheetPresentationController](https://sosumi.ai/documentation/uikit/uisheetpresentationcontroller), [UIActivityViewController](https://sosumi.ai/documentation/uikit/uiactivityviewcontroller)
- `swipeActions` относится к строке списка, а `simultaneousGesture` определяет совместную обработку жестов. [swipeActions](<https://sosumi.ai/documentation/swiftui/view/swipeactions(edge:allowsfullswipe:content:)>), [simultaneousGesture](<https://sosumi.ai/documentation/swiftui/view/simultaneousgesture(_:including:)>)
- `GeometryReader` строит контент от собственного размера, `ViewThatFits` выбирает первую помещающуюся ветку, `ScrollPosition` связывает позицию, а lazy grid создаёт элементы по мере необходимости. [GeometryReader](https://sosumi.ai/documentation/swiftui/geometryreader), [ViewThatFits](https://sosumi.ai/documentation/swiftui/viewthatfits), [ScrollPosition](<https://sosumi.ai/documentation/swiftui/view/scrollposition(_:anchor:)>), [LazyVGrid](https://sosumi.ai/documentation/swiftui/lazyvgrid)
- Matched geometry связывает представления по ID и namespace, а Canvas поддерживает непосредственное рисование. [matchedGeometryEffect](<https://sosumi.ai/documentation/swiftui/view/matchedgeometryeffect(id:in:properties:anchor:issource:)>), [Canvas](https://sosumi.ai/documentation/swiftui/canvas)
- `Color` разрешается в контексте, цветовое пространство слоя задаётся отдельно, а PiP обслуживает контроллер AVKit. [Color](https://sosumi.ai/documentation/swiftui/color), [CAMetalLayer.colorspace](https://sosumi.ai/documentation/quartzcore/cametallayer/colorspace), [AVPictureInPictureController](https://sosumi.ai/documentation/avkit/avpictureinpicturecontroller)
- Альтернативные команды, изменяемые значения и аппаратные клавиши имеют отдельные контракты. [Accessibility input labels](<https://sosumi.ai/documentation/swiftui/view/accessibilityinputlabels(_:)>), [Accessibility adjustable action](<https://sosumi.ai/documentation/swiftui/view/accessibilityadjustableaction(_:)>), [UIKeyCommand](https://sosumi.ai/documentation/uikit/uikeycommand)

Для переноса чата первый сквозной сценарий — список разговоров → переписка → детали → назад, затем лист вложений
или системный share с возвратом в ту же переписку. Эти переходы используют один маршрут и проверяют восстановление
состояния композера и списка. Следующий независимый сценарий — свайпы в списке разговоров. Для ленты основной пробел
после презентаций — пейджинг с двусторонним ID в просмотровщике постов и медиа. Переходы записи, редактор фото,
расширенная доступность и цвет дисплея имеют собственные сценарии проверки.

### Реализованный маршрут чата

Стек маршрутов, хост экранов и лист с детентами теперь доступны через системные UIKit-контроллеры Blink.
Сценарий списка разговоров, переписки и профиля проверяет Back, интерактивный возврат и сохранение черновика.
Лист позволяет отправить встроенное фото или импортировать его через PHPicker. Чат и лента открывают системный share.
Строки виртуализированного Blink List поддерживают закрепление, перенос в запросы и подтверждение удаления.
Модификатор `swipeActions` связывает открытую строку со стабильным ID и предоставляет те же команды
через меню действий VoiceOver. Навигация, переключатель папок и подтверждение удаления используют UIKit.
Открыты декларативный API презентаций и перенос других экранов Stratoapp.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#навигация-чата-и-лист-вложений).

### Реализованный просмотр ленты

`PagedScrollView` привязывает текущую страницу к ID. Горизонтальный вариант покрывает медиа чата и ленты.
Вертикальный использует виртуализированный List и покрывает переход между постами, сохранение страницы
карусели и возврат к текущему посту в ленту. Общая привязка позиции для произвольных размеров элементов,
горизонтальная виртуализация и сетки остаются открытыми.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#вертикальный-просмотр-постов).

### Реализованные контролы

Публичные `Button`, `Label`, `.disabled` и `ProgressView` используются в демо чата и ленты. Индикатор
покрывает числовой и неопределённый прогресс. В форме работают `Toggle` и `Slider`. Регулируемые команды
VoiceOver доступны у ползунка и счётчика карусели. Хост передаёт UIKit size classes в окружение. Picker,
единый API стилей остаются открытыми.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#общие-контролы-чата-и-ленты).

### Жизненный цикл окна

`@Environment(\.scenePhase)` сообщает, когда окно активно, неактивно или находится в фоне. UIKit-хост следует
своей `UIWindowScene`. Переход в фон приостанавливает рендер этого окна. У собственного хоста есть возможность
передать фазу через `Scene.updateEnvironment`.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#жизненный-цикл-окна).

### Клавиатурные команды

`.keyboardShortcut` привязывает аппаратное сочетание к кнопке или действию представления. `BlinkScreenController`
регистрирует команды в UIKit. Доступность команды следует состоянию контрола и активного окна. События отдельных
клавиш и hover остаются открытыми.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#клавиатурные-команды).

### Открытие ссылок

`Link` и `@Environment(\.openURL)` используют общий маршрут с обработкой, отказом, системным открытием
и перенаправлением. Для встроенных ссылок `Text` маршрут задаётся явно. `.onLinkTap` по-прежнему передаёт
строки, включая внутренние адреса чата и ленты.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#открытие-ссылок).

### Реализованная загрузка изображений

`AsyncImage` покрывает фазы HTTP(S) и локальных изображений в чате и ленте. Файл удерживается полученным
`Image`. Display P3, системный PiP и маршрутизация видео остаются отдельными задачами.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#загрузка-удалённых-изображений).

### Расширенные жесты

`.onSpatialTapGesture` отдаёт координату тапа, `.onRotation` — угол и центр. Поворот поддерживает
одновременную обработку с drag и pinch в UIKit. Общий API приоритетов и композиции жестов остаётся открытым.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#поворот-в-композиции-жестов).

### Кадрирование фото и подключение SDK

`PhotoCrop` и `PhotoCropCanvas` покрывают геометрию кадра, pan, pinch, поворот и экспорт. `BlinkPickedPhoto`
импортирует данные изображения и владеет временным файлом. Demo использует эти API для сквозного сценария
системной фототеки, редактора и просмотра фотографии. У редактора Stratoapp также есть фильтры, рисование,
слои и работа с альбомами. Подключение публичного API по версии проверено в отдельном SwiftPM-проекте.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#кадрирование-фото-и-подключение-sdk).

### Адаптивные цвета

`Color` хранит варианты sRGB для светлой и тёмной темы и повышенной контрастности. Приложение может
использовать системные роли, цвета из assets или свою палитру. `.foregroundStyle(Color)` учитывает окружение потомка,
`.background(Color)` поддерживает рамку и правила safe area, а `.tint(Color)` наследуют Blink Toggle,
Slider и ProgressView. Демо формы проверяет смену темы с сохранением состояния контрола.
`ShapeStyle` разрешает пользовательскую краску по окружению для заливки, фона и поддерживаемых обводок.
`BlinkHostView` обновляет `colorSchemeContrast` при смене настройки UIKit. Открыты tint системных островов,
градиентный foreground и Display P3.
[Реализация и приёмка](../plans/2026-10-01-parity-performance.md#адаптивные-цвета).

## Общая картина

Blink — SDK для декларативного UI и Metal-рендеринга. Чат и лента служат сквозными сценариями для проверки API.
Есть `Text` (rich, Markdown, ссылки), `Image`
(символы, шаблон, fade), `AnimatedImage`, `VideoLayer`, фигуры `Rectangle`/`Circle`/`Capsule`/`RoundedRectangle`,
стеки, `Spacer`, `ScrollView`, `List` (окно, якорь снизу, липкие заголовки, анимация строк), `ForEach`, острова
UIKit; анимации (пружины, 30 кривых, keyframes, переходы, FLIP, completion), жесты (тап, двойной, long-press, drag,
pinch, пейджинг), эффекты (blur, материалы, стекло, `layerEffect`), доступность VoiceOver, safe area, клавиатура,
Dynamic Type, RTL.

`BlinkHostView` рисует сцены в `CAMetalLayer`. На iOS доступны UIKit-хостинг, навигация и системные презентации.
Изменения `@State` и читаемых `@Observable` моделей обновляют зависимые представления.

## Что закрыл подпроект 22

- `TimelineView(.animation)` — пересборка поддерева на каждом кадре дисплея (120/60 Гц по устройству), контекст со
  временем показа кадра. Кольцо видеокружка переходит на него (причина дёрганья — опрос 10 Гц в демо, не частота кадров).
- Замер каденса: `timeline cadence <n> Hz` против `UIScreen.maximumFramesPerSecond` и эталонного `CADisplayLink`.
  На симуляторе `CAMetalDisplayLink` сам даёт ~48 колбэков/с против 60 у `CADisplayLink`, а Blink строит кадр на
  каждом (хоп на UIActor 16–26 мкс, commit 21–26 мкс); число на iPhone — долг до подключения устройства.

## Пробелы по влиянию на чат и ленту

| # | Пробел | Почему важно | Размер |
|---|---|---|---|
| 1 | **Поток данных:** `@Observable` (трекинг чтений в body), `.onChange(of:)`, `.task`/`.task(id:)` с отменой, свои `EnvironmentKey`/`@Entry`, `Binding(get:set:)`/`.constant` | Модель приложения (сообщения, лента, сессия) не пересобирает view; SwiftUI-код с view-моделями не переносится | L |
| 2 | **Кадры и энергия:** пауза display link в покое и в фоне (сейчас будит render thread 120 раз/с всегда), `minimum` 60 вместо 80, счётчик пропущенных кадров (`addPresentedHandler`), проверка ключа `CADisableMinimumFrameDurationOnPhone` с логом | Батарея и нагрев; регресс 120 → 60 Гц сейчас невидим; без ключа приложение молча получит 60 | S |
| 3 | **Ввод текста как примитив:** `TextField`/`TextEditor` поверх скрытого `UITextView` (IME, автозамена, диктовка — от UIKit), `@FocusState`, `onSubmit`, `keyboardType`, авторост | Композер — главный экран чата; сейчас каждый делает остров сам | M–L |
| 4 | **Навигация и презентации:** `NavigationStack` (push/pop, свайп назад), `sheet` с детентами, `alert`/`confirmationDialog`, `dismiss`, показ UIKit-контроллеров (share, picker) | Приложение больше одного экрана; сейчас экраны — оверлеи вручную | L |
| 5 | **Системные взаимодействия:** `contextMenu` (`UIContextMenuInteraction` с превью), выделение и копирование текста, хаптика (`sensoryFeedback`), `swipeActions`/`onDelete` и `Section` в `List` | Действия над сообщением, копирование, группировка по дате; без них не «нативно» | M |
| 6 | **Цвет:** тип `Color`, `ShapeStyle`, `.foregroundStyle`/`.tint`, семантические и asset-цвета | Сейчас `RGBA` везде, тёмная тема — ручная подмена | M |
| 7 | **Композиция жестов:** `simultaneousGesture`/`highPriorityGesture`, `@GestureState`, точка тапа (`SpatialTapGesture`), `RotateGesture`, `minimumDistance` | Свайп-ответ параллельно со скроллом, лайк в точке тапа | M |
| 8 | **Раскладка:** `GeometryReader`, `fixedSize`, `zIndex`, `.position`, `alignmentGuide`, `ViewThatFits`, протокол `Layout`, `frame(maxWidth: .infinity)` по SwiftUI | Перенос вёрстки со SwiftUI без переделки | M–L |
| 9 | **Анимации:** `matchedGeometryEffect`/`@Namespace`, `.contentTransition(.numericText)`, `phaseAnimator`, пресеты `.bouncy`/`.snappy`/`.smooth`, `Animatable` для своих типов, `TimelineView(.periodic/.everyMinute)` | Hero, счётчики лайков, реакции, «5 мин назад» | M |
| 10 | **Скролл и контейнеры:** `.scrollPosition(id:)`, `ScrollViewReader`, `LazyVStack`/`LazyHStack`/`LazyVGrid`, горизонтальный `List` | Сохранение позиции, карусели, сетки медиа | M |
| 11 | **Фигуры и композиция:** `Path`/протокол `Shape`/`Canvas`, произвольный `clipShape`/`mask`, `blendMode`, цветовые фильтры | Пузырьки с хвостом, волна голосового, маски историй | L |
| 12 | **Контролы:** `Group`, `Divider`, `Label`, `ProgressView`, `Toggle`/`Slider`/`Picker` без островов, `Link`/`ShareLink` | Экраны настроек и загрузки | M |
| 13 | **Медиа и цвет дисплея:** Display P3 (сейчас только sRGB `bgra8Unorm`), реакция на memory warning, PiP/AirPlay/Now Playing (видео — текстура), `AsyncImage` с фазами | Фото с iPhone тусклее, OOM-риск ленты, звук и fullscreen видео | M–L |
| 14 | **Доступность сверх VoiceOver:** Voice Control (`accessibilityUserInputLabels`), adjustable, Smart Invert для медиа, Bold Text, Increase Contrast, роторы | Voice Control и Smart Invert заметно ломают ленту | M |
| 15 | **iPad и клавиатура:** `keyCommands` (Enter — отправить, Esc), hover/pointer, size classes, `scenePhase` | iPad-чат без Enter ощущается сломанным | M |

Ниже приоритетом: несколько окон и внешние дисплеи, state restoration, drag and drop, focus engine и Full Keyboard
Access, `@AppStorage`/`@SceneStorage`, `PreferenceKey`, `TabView`, `searchable`, `Grid`, `redacted`, локализация и
plural, WebKit/MapKit-обёртки.

## Предлагаемый порядок подпроектов

1. **23 — кадры и энергия** (п. 2): метрики CPU/памяти/GPU в оверлее демо, счётчики пропущенных кадров, хоп на
   UIActor без аллокации, сон display link'а в покое и в фоне; дёшево и закрывает вопрос «выдаём ли 120».
2. **24 — поток данных** (п. 1): даёт больше всего для переноса SwiftUI-кода, от него зависят 3, 4, 7.
3. **25 — ввод текста** (п. 3) и **26 — системные взаимодействия** (п. 5): композер и действия над сообщением.
4. Дальше — цвет (6), жесты (7), навигация (4), раскладка (8), анимации (9) — по мере нужды приложений.

---

# Приложение A. SwiftUI — таблицы по категориям


Дата аудита: 2026-09-30, ветка main (8d6ebae). Метод: публичный API `Sources/Blink/View/` и `Sources/Blink/Tree/` сверен со списком SwiftUI; для каждого имени сделан grep по `Sources/` (в таблицах «нет: grep X» = 0 совпадений в `Sources/Blink`). Кода не менялось, сборка и тесты не запускались.

Общая картина. Blink сегодня — это движок ленты/чата, а не общий SwiftUI: публичная поверхность ~30 файлов, ~4.5k строк в `View/`. Из view-типов есть только `Text`, `Image`, `AnimatedImage`, `VideoLayer`, `Rectangle`, `Circle`, `Capsule`, `RoundedRectangle`, `VStack/HStack/ZStack`, `Spacer`, `ScrollView`, `List`, `ForEach`, `EmptyView`, остров `UIViewRepresentable`. Нет `Color` (цвет — `RGBA`), нет `Group`, `Divider`, навигации, презентаций, элементов управления, `Path`/`Shape`-протокола.

Ключевые архитектурные ограничения, из-за которых многое «нельзя просто добавить»:
- Ввод текста и системные контролы — только через острова UIKit (`UIViewRepresentable`, `Sources/Blink/View/UIViewRepresentable.swift:11`), это осознанно (спек §1, «ввод текста — остров»; пример `Demo/Sources/FormDemo.swift:34-36`).
- Единственный источник инвалидации — `@State` (`State.swift:59`). Ни `@Observable`, ни `ObservableObject`, ни `EnvironmentObject` (grep Observation/ObservableObject: 0). Модель приложения нужно вручную пробрасывать в `@State`/`setContent`.
- Публичный тип цвета — `RGBA`; модификаторы принимают `RGBA`, а не `ShapeStyle`/`Color`. `.foregroundColor(RGBA)` есть (`Modifiers.swift:346`), `.foregroundStyle`, `.tint`, `.fill(Color)` — нет.
- Раскладка Flutter-стиля (constraints), а не SwiftUI-предложения: `.frame(maxWidth: .infinity)` ведёт себя иначе (deferred, план 14).

---

## 1. Views / контейнеры

| SwiftUI API | Статус | Доказательство | Заметка |
|---|---|---|---|
| Text | partial | `Primitives.swift:85` | Есть `+` (:109), `lineLimit(Int)` (:102), bold/italic/monospaced/underline/strikethrough/highlight/link (:165-190), `init(AttributedString)` (:219), `init(markdown:)` (~:243). Нет: `Text(Date/format)`, `Text(verbatim:)`/LocalizedStringKey (grep LocalizedStringKey: 0), `Text(Image)` интерполяции, `.truncationMode`, `.minimumScaleFactor`, `.kerning/.tracking`, `.textCase`, `.textSelection`, `.allowsTightening` |
| Image | partial | `Primitives.swift:256` | url/data/systemName/asset/named, `scaledToFit/Fill`, `renderingMode`, `fadeIn`. Нет: `.resizable()` (fit/fill заменяют), `Image(uiImage:)`, `.interpolation`, `symbolRenderingMode`, `.symbolVariant`, `Image(decorative:)`; `AsyncImage` — нет (deferred п. 6б плана 21) |
| AnimatedImage (GIF/APNG) | have (расширение) | `Primitives.swift:320` | В SwiftUI нет — свой |
| VideoPlayer | partial | `VideoLayer` `Primitives.swift:346` | Слой в Metal без контролов; нет звука, PiP, AirPlay (deferred план 17) |
| Shape family | partial | Circle `Shapes.swift:134`, Capsule :147, RoundedRectangle :154, Rectangle `Primitives.swift:25` | Нет: `Ellipse`, `UnevenRoundedRectangle`, протокола `Shape`, `Path`, `ContainerRelativeShape`, `Shape.path(in:)`. `.trim` (:141), `.stroke/.strokeBorder` с `StrokeStyle` (:231), dash только у `Circle` |
| Gradients | partial | Linear `Shapes.swift:255`, Radial :302, Angular :291 | Нет `MeshGradient`, `EllipticalGradient`, `ShapeStyle`-обобщения |
| Color | missing | нет: grep `struct Color` (есть `RGBA`) | Нет `Color.primary/secondary`, семантических цветов, asset-цветов, `.opacity()` на цвете, `Color(uiColor:)` |
| VStack/HStack/ZStack | partial | `Primitives.swift:35/48/61` | Есть `alignment`, `spacing`. Нет: `alignmentGuide`/custom alignment, `firstTextBaseline`/`lastTextBaseline`, `.zIndex` |
| LazyVStack/LazyHStack | partial | `List` (`List.swift:5`) — виртуализация есть, но как List | grep LazyVStack/LazyHStack: 0. `ScrollView { VStack }` не ленив; ленивый горизонтальный список отложен (план 21) |
| Grid / GridRow / LazyVGrid / LazyHGrid | missing | нет: grep `Grid` | Сетки — вручную из HStack |
| List | partial | `List.swift:5` | Есть: data/id/`estimatedRowHeight`, окно с переиспользованием, row FLIP/ghosts, `defaultScrollAnchor` (:38), `stickyHeaders(where:)` (:122), refreshable (:61), scroll observers, `scrollTargetBehavior` (:78). Нет: `Section`, footer, swipe actions, edit mode, `onMove/onDelete/onInsert`, selection, `listStyle`, `listRowSeparator/Insets/Background`, `EditButton`, горизонтальный List, вложенный `OutlineGroup` |
| ScrollView | partial | `ScrollView.swift:7` | Оси, `scrollController` (Blink-специфичный, аналог ScrollViewReader), `scrollTargetBehavior` paging/viewAligned (`Scroll.swift:14,74`), `scrollIndicators` (:64), `scrollDisabled` (:72), `scrollBounceBehavior` (:80), `refreshable` (:40), `onScrollGeometryChange` (:32), `onScrollPhaseChange` (:48), `onScrollVisibilityChange` (`Geometry.swift:103`). Нет: `scrollPosition(id:)` (deferred п. 9 плана 21), `scrollTargetLayout`, `scrollClipDisabled`, `scrollContentBackground`, `scrollDismissesKeyboard`, `contentMargins` (частично через `safeAreaInset`), `defaultScrollAnchor` на ScrollView |
| ScrollViewReader / scrollTo | partial | `ScrollController.swift:4`, `scrollTo(id:anchor:animated:)` :32 | Императивный `ScrollController`, а не `ScrollViewReader { proxy in }` |
| ForEach | partial | `ForEach.swift:2` | `id:`/Identifiable есть. Нет: `ForEach(Range)` без id, `ForEach(_, id:, content)` с индексом-binding, `onMove/onDelete`, вложенность с секциями (deferred план 3) |
| Group / Section / Form | missing | нет: grep `Group`, `Section`, `Form` | `Group` нужен для условных/составных наборов и передачи модификаторов детям; `TupleView` — только внутренний |
| ViewThatFits | missing | нет: grep ViewThatFits | |
| Layout protocol (custom) | missing | нет: grep `protocol Layout` | Нет `AnyLayout`, `ZStack` alternates, `LayoutValueKey` |
| GeometryReader | partial | `GeometryProxy` `Geometry.swift:2`; `.onGeometryChange` :87/:91 | Нет самого `GeometryReader { proxy in }` (deferred план 3, вместо него — наблюдатель); нет `safeAreaInsets` в proxy и именованных пространств (deferred план 14) |
| Spacer | have | `Primitives.swift:73` | без `minLength`? (init смотреть отдельно) |
| Divider | missing | нет: grep Divider | делается `Rectangle` |
| TabView (в т.ч. page style) | missing | нет: grep TabView | Страничность — `ScrollView` + `.paging` (`Scroll.swift:14`), таб-бара нет |
| NavigationStack / SplitView / navigationDestination / NavigationLink | missing | нет: grep Navigation | Навигация целиком на стороне приложения (UIKit-контроллеры/демо-стейт) |
| sheet / fullScreenCover / popover | missing | нет: grep sheet/fullScreenCover/popover | Демо делает оверлеи вручную (`FeedOverlays.swift`) |
| alert / confirmationDialog | missing | нет: grep alert/confirmationDialog | |
| contextMenu / Menu | missing | нет: grep contextMenu, `struct Menu` | Deferred (план 16: «меню делает приложение») |
| toolbar / navigationTitle / ToolbarItem | missing | нет: grep toolbar | Только `safeAreaInset` (`SafeAreaModifiers.swift:58`) для баров |
| searchable | missing | нет: grep searchable | |
| refreshable | have | `ScrollView.swift:40`, `List.swift:61` | Только на ScrollView/List, не универсальный модификатор |
| Picker / Toggle / Slider / Stepper / DatePicker / ColorPicker | missing | нет: grep каждого | Только острова UIKit (`FormDemo.swift`, `UISwitch`) |
| ProgressView / Gauge | missing | нет: grep ProgressView/Gauge | |
| Link / ShareLink | missing | нет: grep `struct Link`, ShareLink | Ссылки в тексте: `Text.link` (`Primitives.swift:190`) + `.onLinkTap` (`Environment.swift:124`) |
| TextField / SecureField / TextEditor | missing (остров) | нет: grep TextField; остров-пример `Demo/Sources/FormDemo.swift:36` | Ввод осознанно отложен (спек §1). Для чата это критично |
| Canvas | missing | нет: grep Canvas | Нет и `Path`; произвольного рисования нет |
| TimelineView | missing | нет: grep TimelineView | Покадровые обновления: `metalDisplayLink`/`FrameLoop` внутри, наружу не выведено; есть `keyframeAnimator` |
| Charts | missing | нет | вне планов |
| MapKit | missing | нет | только через остров |
| UIViewRepresentable | have | `UIViewRepresentable.swift:11` | Нет `Coordinator`, `UIViewControllerRepresentable` (deferred план 7); SwiftUI-контент внутри UIKit (обратный хостинг) есть как `BlinkHostView` |
| Label / LabeledContent / DisclosureGroup / ControlGroup | missing | нет: grep Label | |
| @main App / WindowGroup / Scene | missing | нет: grep `protocol App`, WindowGroup | Вход — `Scene.setContent(...)` + `BlinkHostView` (демо `AppDelegate.swift`) |

## 2. State и data flow

| SwiftUI API | Статус | Доказательство | Заметка |
|---|---|---|---|
| @State | have | `State.swift:59` | Значение в боксе `Any` |
| @Binding / $state | partial | `Binding` `State.swift:88` | Есть как тип, без `@Binding`-обёртки как свойства, без `Binding.constant` (deferred), без `Binding(get:set:)` для проектных путей `$model.field` |
| @Observable / Observation | missing | нет: grep Observation/withObservationTracking (deferred п. 22 плана 21) | Самый крупный пробел для переноса SwiftUI-кода |
| ObservableObject / @StateObject / @ObservedObject | missing | нет: grep ObservableObject | deferred (план 3) |
| @Environment | partial | `Environment.swift:130` | Только ключи `EnvironmentValues` (фиксированный набор). Свои `EnvironmentKey`/`@Entry` отсутствуют (deferred п. 22) |
| @EnvironmentObject / .environment(object) | missing | нет: grep EnvironmentObject | |
| .environment(\.key, value) | have | `Environment.swift:118` | |
| @FocusState / .focused | missing | нет: grep FocusState/focused | Фокус — внутри острова UIKit |
| @AppStorage / @SceneStorage | missing | нет | |
| @GestureState | missing | нет: grep GestureState | Состояние жеста ведёт приложение через `onDrag(changed:ended:)` |
| @Namespace | missing | нет: grep Namespace | связано с `matchedGeometryEffect` |
| @ScaledMetric | missing | нет: grep ScaledMetric (deferred план 10) | |
| PreferenceKey / .preference / onPreferenceChange | missing | нет: grep PreferenceKey (deferred план 3) | Есть `onGeometryChange` как частичная замена |
| .onChange(of:) | missing | нет: grep onChange | Пробел частый в реальном коде; есть `animation(value:)` (`ImplicitAnimation.swift:34`) |
| .task / .task(id:) | missing | нет: grep `.task` | Есть `onAppear` + свой `Task`, отмены нет |
| .onAppear / .onDisappear | have | `Lifecycle.swift:83/88` | |
| .onReceive / .onSubmit / .onOpenURL | missing | нет | |
| @Bindable | missing | нет | зависит от @Observable |

## 3. Модификаторы

| SwiftUI API | Статус | Доказательство | Заметка |
|---|---|---|---|
| .frame(width:height:) / min-max | partial | `Modifiers.swift:210/218` | `maxWidth: .infinity` — Flutter-семантика, не растягивает как SwiftUI (deferred план 14); выступ рамки центрируется (план 16) |
| .padding | partial | `Modifiers.swift:205-206` | Только `padding(Insets)` и `padding(Float)`; нет `.padding(.horizontal, 8)`/`Edge.Set` варианта |
| .offset | have | `Modifiers.swift:356` | нет `offset(CGSize)` |
| .position | missing | нет: grep `func position` | |
| .alignmentGuide | missing | нет | |
| .fixedSize | missing | нет: grep fixedSize | |
| .layoutPriority | have | `Modifiers.swift:247` | |
| .aspectRatio | have | `Modifiers.swift:238` | принимает только `Float`-ratio |
| .containerRelativeFrame | missing | нет | |
| .safeAreaInset | partial | `SafeAreaModifiers.swift:58` | Только top/bottom; нет `safeAreaPadding` |
| .ignoresSafeArea | have | `SafeAreaModifiers.swift:30` | + `.keyboard` регион (`SafeArea.swift:25`) |
| .clipShape / .clipped / .cornerRadius | have | `Modifiers.swift:269/263/274` | `ClipShape` — ограниченный enum (capsule/roundedRect/circle), не произвольный `Shape` |
| .mask | missing | нет: grep `func mask` | |
| .blendMode | missing | нет | |
| .colorMultiply/.hueRotation/.saturation/.brightness/.contrast/.grayscale | missing | нет | Есть частный `LayerEffect` со своим шейдером (`Effects.swift:29,92`) — обходной путь |
| .opacity | have | `Modifiers.swift:262` | честные группы (`compositingGroup` `:283`) |
| .shadow | have | `Modifiers.swift:333` | + `contentShadow` по альфе (`Effects.swift:99`) |
| .blur | have | `Modifiers.swift:288` | |
| .border | have | `Modifiers.swift:341` | принимает `RGBA`; `strokeBorder` у фигур |
| .overlay / .background | partial | `Modifiers.swift:253/258`, material :297, color :305, gradient :312/319 | Только замыкание `content:` и предустановки; нет `.background(alignment:) { }` c ShapeStyle, `.background(in: Shape)`, `.overlay(_ view)` без замыкания |
| Material / .ultraThinMaterial | partial | `Material` `Modifiers.swift:186` | Кастомные пресеты (`.bar`); есть тёмная/светлая тонировка |
| Liquid Glass (.glassEffect) | have | `Effects.swift:179` | нет `GlassEffectContainer`, interactive (deferred план 20) |
| .matchedGeometryEffect | missing | нет (deferred план 9) | Есть FLIP соседей списка и hero через `onGeometryChange` в демо |
| .drawingGroup | missing | нет (deferred план 12) | есть `compositingGroup` |
| .visualEffect | missing | нет | |
| .scrollTransition | missing | нет | есть `onScrollVisibilityChange` |
| .contentTransition (.numericText) | missing | нет (deferred п. 13 плана 21) | |
| .symbolEffect | missing | нет | |
| .sensoryFeedback / haptics | missing | нет: grep sensoryFeedback | вызывать `UIFeedbackGenerator` напрямую из обработчика |
| .focusable / focusEffect / keyboardShortcut / onKeyPress | missing | нет | iPad-клавиатура: только safe-area/keyboard inset (план 20) |
| .onHover / .hoverEffect / pointer | missing | нет | |
| .draggable / .dropDestination | missing | нет (deferred план 16) | |
| .redacted / .privacySensitive / .unredacted | missing | нет | |
| .dynamicTypeSize(...) ограничение | missing | нет: grep dynamicTypeSize( (deferred план 10) | значение `dynamicTypeSize` в окружении есть (`Environment.swift:7`) |
| .disabled / .hidden / .id / .tag / .zIndex / .badge | missing | нет: grep каждого | `.id` для сброса идентичности отсутствует |
| .tint / .foregroundStyle / .fill(ShapeStyle) | missing | нет: `tint` только у Glass | `foregroundColor(RGBA)` `Modifiers.swift:346` |
| .font / .lineSpacing / .multilineTextAlignment | have | `Modifiers.swift:345/352/348` | нет `.kerning`, `.tracking`, `.baselineOffset`, `.lineHeight` |
| .rotationEffect / .scaleEffect | have | `TransformModifiers.swift:47-53` | Нет `rotation3DEffect`, `.transformEffect`, `.projectionEffect` (deferred план 8) |
| .allowsHitTesting / .contentShape | have | `HitTesting.swift:23/29` | |
| .preferredColorScheme | missing | нет | `colorScheme` в окружении host'ом (`Environment.swift:4`) |
| .help / .accessibility* | partial | см. §7 | |

## 4. Анимация и переходы

| SwiftUI API | Статус | Доказательство | Заметка |
|---|---|---|---|
| withAnimation | have | `Transaction.swift:12` | + completion (:33) |
| .animation(_, value:) | have | `ImplicitAnimation.swift:34` | `.animation(_:)` без value нет (deferred план 9) |
| Animation curves (linear/ease*) | have | `Animation.swift:21-34` | + `easing(_:)` 30 кривых easings.net |
| Spring | partial | `Animation.swift:37` (`spring(response:dampingFraction:)`) | Нет `.bouncy/.snappy/.smooth`, `interpolatingSpring`, `spring(duration:bounce:)`, `.speed`, `.repeatForever` есть (:60) |
| Animation.delay / repeatCount / autoreverse | have | `Animation.swift:52-60` | |
| Transaction (модификатор `.transaction`, `disablesAnimations`) | missing | нет: grep `.transaction` (deferred план 9) | `Transaction` — внутренний enum со статикой |
| Custom Animation (CustomAnimation) | missing | нет: grep CustomAnimation (deferred план 6) | |
| Animatable / animatableData / custom shapes | missing | нет: grep Animatable | Список анимируемых свойств фиксирован (`AnimatableProperty`, 21 штука, `Animation.swift:344`) |
| Transition (AnyTransition) | partial | `Transition.swift:31` | opacity/scale/move/offset/asymmetric/combined; нет `protocol Transition` и `.blurReplace`, `.push`, `.slide`, `.identity`, переходов глубже внешнего модификатора |
| matchedGeometryEffect / matchedTransitionSource | missing | нет (deferred план 9) | |
| phaseAnimator | missing | нет: grep phaseAnimator | |
| keyframeAnimator | partial | `Keyframes.swift:148` | Linear/Cubic/Spring/Move; треки только для transform/opacity-свойств (`KeyframeProperty` :4), цвет/layout — deferred |
| TimelineView(.animation) | missing | нет | |
| contentTransition, symbolEffect | missing | см. §3 | |
| List row transitions | have | план 19 | Вставка/удаление строк List: ghosts + FLIP |
| Animation completion | have | `Transaction.swift:33` | вложенные транзакции не ждут друг друга (остатки плана 21) |

## 5. Жесты

| SwiftUI API | Статус | Доказательство | Заметка |
|---|---|---|---|
| TapGesture (`onTapGesture`) | partial | `Gestures.swift:143` | count 1 и 2, иначе `precondition` |
| LongPressGesture | partial | `Gestures.swift:152` | Есть продолжение перетаскиванием; нет `maximumDistance`, `updating` |
| DragGesture | partial | `Gestures.swift:166` (`onDrag`, `DragValue` :57) | `axis`, velocity, predicted. Нет `minimumDistance`, coordinateSpace, `.onChanged/.onEnded` на `Gesture`-значении |
| MagnifyGesture | partial | `onPinch` `Gestures.swift:174` | без `magnification`/`startAnchor` в виде SwiftUI-типа |
| RotateGesture | missing | нет: grep RotateGesture (deferred план 16) | |
| SpatialTapGesture | missing | нет: `onTapGesture` не отдаёт location | Нет точки тапа (нужно для ripple/двойного лайка на месте) |
| `.gesture(_:)` / Gesture protocol / `.simultaneousGesture` / `.highPriorityGesture` | missing | нет: grep simultaneousGesture/highPriorityGesture | Ближайшая цель забирает жест по маске (`Gestures.swift:116`), композиции нет |
| `.sequenced/.simultaneously/.exclusively` | missing | нет: grep sequenced | |
| GestureMask / `including:` | missing (внутренний `GestureMask`) | | |
| `@GestureState`, `updating` | missing | | |
| `.onTapGesture` с location / `coordinateSpace` | missing | | |

## 6. Текст

| SwiftUI API | Статус | Доказательство | Заметка |
|---|---|---|---|
| Attributed text | partial | `Text.init(AttributedString)` `Primitives.swift:219` | Поддержаны: жирный/курсив/моно/зачёркивание/ссылка + `BlinkAttributes` (fg/bg, :202). Нет шрифтов/размеров внутри спана (deferred план 15) |
| Text concatenation | have | `Primitives.swift:109` | O(n²) на n частей |
| Markdown | partial | `Primitives.swift:~243` | Только инлайн; блоки, списки, таблицы, код-блоки — нет |
| Шрифты / Dynamic Type | have | `Font` `FontTable.swift:9`, `DynamicTypeSize` `Environment.swift:7` | Custom-семейства, relativeTo. Нет `@ScaledMetric`, `.dynamicTypeSize(range)`, `Font.width`, `.fontDesign` (кроме monospaced), `.fontWidth`, `.bold()` на View |
| lineLimit / truncation | partial | `Primitives.swift:102`; `onTruncationChange` `Geometry.swift:150` | `lineLimit(Int)` без `ClosedRange`/`reservesSpace`; нет `truncationMode`, `minimumScaleFactor` |
| Выравнивание | have | `Modifiers.swift:348` | leading/center/trailing |
| RTL | have | план 10 | Есть, остатки: `.offset`/rotation в RTL |
| textSelection / копирование | missing | нет: grep textSelection (deferred план 15) | Долгое нажатие для копирования сообщения придётся делать вручную |
| TextField / SecureField / TextEditor | missing (остров) | нет | keyboardType/submitLabel/autocorrection/`onSubmit` — только свойства UITextField острова; многострочный ввод растёт через `BlinkIsland.invalidateSize` (`UIViewRepresentable.swift:34`) |
| Text с форматом (`Text(number, format:)`, `Text(date, style:)`, `Text(timerInterval:)`) | missing | | |
| LocalizedStringKey / String Catalog | missing | нет: grep LocalizedStringKey | Все `Text("...")` — verbatim |
| TextRenderer / Text.Layout | missing | нет (deferred план 15) | |
| Spelling/writing tools/ autocorrect | n/a | | |

## 7. Окружение и система

| SwiftUI API | Статус | Доказательство | Заметка |
|---|---|---|---|
| colorScheme | have | `Environment.swift:4`, значение `EnvironmentValues.colorScheme` | Пишет host |
| Accessibility settings | partial | `Environment.swift:17` (reduceMotion, reduceTransparency, differentiateWithoutColor) | Нет `accessibilityBoldText`, `Increase Contrast`, `accessibilityInvertColors`, `legibilityWeight`, `accessibilityVoiceOverEnabled` |
| VoiceOver: label/value/hint/traits/identifier/hidden/element | partial | `AccessibilityModifiers.swift:33-74` | `accessibilityElement(children:)` нет (только слияние), нет `accessibilityRepresentation`, `accessibilityChildren`, `sortPriority`, `accessibilityCustomContent`, ротор (deferred планы 18/21) |
| Actions/escape/magicTap/announcements | have | `AccessibilityModifiers.swift:61-67, 128` | |
| Locale / layoutDirection | partial | `layoutDirection` `Environment.swift:1` | Нет `locale`, `calendar`, `timeZone` |
| scenePhase | missing | нет: grep scenePhase | Нужно слушать UIKit в приложении |
| openURL | partial | `Environment.swift:40` (internal), `.onLinkTap` :124 | Публичного `@Environment(\.openURL)` нет |
| dismiss / isPresented | missing | нет: grep dismiss | Нет презентаций |
| horizontalSizeClass/verticalSizeClass | missing | нет: grep horizontalSizeClass | iPad/split-адаптивность вручную |
| displayScale, pixelLength | missing | нет | |
| safe area | have | `SafeAreaModifiers.swift:30/58`, `SafeArea.swift:21` | Вложенность safeAreaInset одного края не складывается (deferred план 14) |
| keyboard | partial | `SafeAreaRegions.keyboard` `SafeArea.swift:25`, `Scene.keyboardInset` `Scene.swift:106` | Интерактивное закрытие не ведёт за пальцем, iPad-плавающая клавиатура (deferred планы 10/20); `scrollDismissesKeyboard` нет |
| isEnabled / disabled | missing | нет | |
| Dynamic Type для островов | partial | | |
| Свои EnvironmentKey | missing | нет: grep EnvironmentKey | |

---

## Топ-15 пробелов для чат/фид-приложений (по влиянию)

| # | Пробел | Почему важно | Размер |
|---|---|---|---|
| 1 | `@Observable` / `ObservableObject` / `@Bindable` / `@EnvironmentObject` | Без них модель приложения (сообщения, лента, сессия) не запускает пересборку. Любой SwiftUI-код с view-моделями не портируется | L |
| 2 | Ввод текста как нативный API: `TextField`/`TextEditor` + `@FocusState` + `onSubmit` + keyboardType + `scrollDismissesKeyboard` | Композер чата — главный экран; сейчас только остров UIKit без фокуса, растущее поле через ручной `invalidateSize` | L |
| 3 | `.onChange(of:)` и `.task`/`.task(id:)` (с отменой) | Реакция на смену модели/загрузка данных — базовые примитивы; сейчас только `onAppear` и ручной `Task` | S |
| 4 | Навигация и презентации: `NavigationStack`/`navigationDestination`, `sheet`/`fullScreenCover`/`popover`/`alert`/`confirmationDialog`, `dismiss` | Любое приложение с >1 экраном; сейчас каждый экран — оверлей вручную (`FeedOverlays.swift`) | L |
| 5 | `contextMenu`/`Menu` и `swipeActions`/`onDelete`/edit mode в `List`, `Section` | Действия над сообщением/чатом (ответ, удаление, пересылка), группировка по дате | M |
| 6 | Тип цвета/стиля: `Color`, `ShapeStyle`, `.foregroundStyle`, `.tint`, `.fill(_:)`, семантические цвета и asset-цвета | Сейчас `RGBA` везде; тёмная тема требует ручной подмены; портирование дизайн-системы | M |
| 7 | Жесты: `SpatialTapGesture`/location, `.gesture`/`simultaneousGesture`/`highPriorityGesture`, `GestureState`, `RotateGesture`, `minimumDistance` | Двойной лайк на месте, свайп-ответ, перетаскивание с параллельным скроллом; сейчас одна цель забирает жест | M |
| 8 | `.scrollPosition(id:)`, `scrollTargetLayout`, `ScrollViewReader`, ленивые `LazyVStack/LazyHStack/LazyVGrid`, горизонтальный `List` | Сохранение позиции, карусели, сетки медиа/стикеров; сейчас обходы через модель и `scrollTo(x:)` | M |
| 9 | `GeometryReader`, `alignmentGuide`, `fixedSize`, `.position`, `zIndex`, `ViewThatFits`, `Layout`, корректный `frame(maxWidth: .infinity)` | Разница в раскладке с SwiftUI — самая частая причина переверстки; `maxWidth: .infinity` ведёт себя иначе | M–L |
| 10 | Выделение и копирование текста (`textSelection`), `Text` с форматами/локализацией (`LocalizedStringKey`, `Text(date, style:)`), `truncationMode`, `minimumScaleFactor` | Чат: копирование сообщений, времена, локализация | M |
| 11 | `Group`, `Divider`, `Label`, `ProgressView`, `Toggle`/`Slider`/`Picker` (нативные, не острова), `Link`/`ShareLink` | Базовый словарь экранов настроек и загрузки; сейчас каждый — остров или `Rectangle` | M |
| 12 | `.contentTransition(.numericText)`, `matchedGeometryEffect`/`@Namespace`, `phaseAnimator`, `.bouncy/.snappy/.smooth` пружины | Ожидаемая «SwiftUI-анимация» счётчиков, hero, реакций; сейчас FLIP + обходы | M |
| 13 | `AsyncImage` (фазы загрузки/ошибки) и сетевые картинки | Каждая аватарка/медиа ленты; сейчас `Image(url:)` файл + `fadeIn`, без фаз | M |
| 14 | `scenePhase`, `openURL` (публичный), size classes, `locale`, `.sensoryFeedback`, `.onHover`/keyboardShortcut/`onKeyPress` | Жизненный цикл, ссылки, iPad-адаптивность и хаптика — мелочи, из которых состоит «нативность» | S–M |
| 15 | `Path`/`Shape`-протокол/`Canvas`, произвольные `clipShape`/`mask`, `blendMode` и цветовые фильтры (saturation/brightness/…) | Пузырьки с хвостом, кастомные иконки, волны голосовых, маски историй; сейчас только фиксированные фигуры и `LayerEffect` | L |

Прочее заметное: `PreferenceKey`, `@AppStorage/@SceneStorage`, `Animatable`/`CustomAnimation`, `TabView`, `searchable`, `Grid`, drag&drop, `redacted`/скелетоны, `@main App` — не попали в топ-15, потому что у большинства есть обход в коде приложения или они вне чата/ленты.

---

## Known deferred items (уже известные пробелы, по планам `docs/superpowers/plans/`)

- `2026-09-18-renderer-core.md`: инкрементальные GPU-буферы, half-float инстансы, rounded clip через stencil (потом закрыт аналитическим SDF), opacity-группы (закрыты планом 12).
- `2026-09-18-render-tree-layout.md`: инкрементальный snapshot; compaction free list; relayout boundary; replay-тест по записанным входам.
- `2026-09-19-declarative-layer.md`: `ObservableObject`/`@Observable`, `@Binding` как обёртка, `GeometryReader`, preference keys, `id()`, `Group`, вложенные `ForEach` с секциями, типизированные `StateBox`, `Binding.constant`.
- `2026-09-21-text.md`: смешанные шрифты, выравнивание (позже закрыто), letter-spacing, моноширинные цифры, ввод и выделение текста (v2), LCD-сглаживание, вытеснение и вторая страница атласа глифов, сетевые картинки.
- `2026-09-23-animations.md`: пользовательские `Animatable`-типы, скорость жеста в пружину, анимация размера шрифта (`FontTable`), вытеснение шрифтов, перешейпинг текста каждый кадр при анимированной ширине.
- `2026-09-23-scroll-list-input.md`: горизонтальный List, секции/swipe-actions в List, вытеснение и вторая страница атласа, вытеснение `ImageRegistry`, transforms в hit-test.
- `2026-09-24-accessibility-islands.md`: `Coordinator`, `UIViewControllerRepresentable`, rotor, догрузка окна List по VoiceOver, синхронизация кадра острова с Metal при анимации, отступ под клавиатуру для полей ввода.
- `2026-09-24-transforms.md`: перекос/3D/перспектива, `.transformEffect` с матрицей, поворот/масштаб UIView-островов, растеризация глифов в масштабе трансформа, анимация якоря.
- `2026-09-24-transitions.md`: `matchedGeometryEffect`, переходы содержимого (кроссфейд текста), `.transition` не внешним модификатором, `.animation(_:)` без value, `.transaction`/`disablesAnimations`, переход по умолчанию (opacity), переходы островов, FLIP не знает границ `.animation(value:)`.
- `2026-09-25-input-polish.md`: `.dynamicTypeSize(range)`/`@ScaledMetric`, Bold Text, Increase Contrast, `.ignoresSafeArea(.keyboard)` и плавающая клавиатура iPad, интерактивное закрытие клавиатуры не ведёт вставку, RTL для offset/rotation/UnitPoint.
- `2026-09-25-rounded-clip.md`: произвольные пути в clip, hit-test по форме, острова под формой, цепочка форм глубже 4.
- `2026-09-26-effects.md`: `.drawingGroup()`, `.blurReplace`, blur/подложка для островов, слой > 8192 px.
- `2026-09-26-chat-scroll.md`: List в горизонтальных скроллах, `ScrollViewReader`-стиль, ряд граничных случаев якоря прокрутки.
- `2026-09-26-environment-geometry.md`: `safeAreaInset` по бокам, вложенные бары одного края, именованные системы координат и `GeometryProxy.safeAreaInsets`, `.frame(maxWidth: .infinity)` как в SwiftUI, сквозной `flexGrow`, острова над оверлеем, модальность оверлея для VoiceOver.
- `2026-09-27-input-gestures.md`: rotation-жест, контекстные меню, drag-and-drop, жесты внутри островов, выступ фиксированной рамки по alignment.
- `2026-09-27-media-shapes.md`: тень по альфе (позже `contentShadow`), >2 стопов градиента (позже закрыто планом 19), скругление концов дуги (закрыто), звук/PiP/AirPlay видео, HDR, стриминг GIF, видео в строках List.
- `2026-09-27-rich-text.md`: выделение и копирование, ссылки в VoiceOver, относительный размер шрифта спана, блоки кода с фоном на всю ширину, переносы, `Text.Layout`/TextRenderer, атрибуты в TextField/TextEditor.
- `2026-09-27-accessibility-chat.md`: ротор ссылок и заголовков, adjustable-элементы, `accessibilityCustomContent`, `sortPriority`, Voice Control и Switch Control сверх подписей.
- `2026-09-28-chat-parity.md`: keyframe (позже закрыто планом 20), хук шейдера по текстуре поддерева, iPad-клавиатура (позже), Liquid Glass (позже), `.viewAligned` у List, переходы глубже внешнего модификатора, анимация многоцветных градиентов, липкие горизонтальные заголовки.
- `2026-09-28-chat-extras.md`: `GlassEffectContainer`, interactive-стекло, keyframe-треки для цвета/layout, эффект-переход, точная кривая отстыкованной клавиатуры.
- `2026-09-29-feed-parity.md`: `.scrollPosition`, `.contentTransition(.numericText)`, `.accessibilityElement(children: .contain)`/`accessibilityRepresentation`, свои `EnvironmentKey`, `@Observable`, фаза `AsyncImage`, `dash` у фигур кроме `Circle`, `.scrollBounceBehavior(.never)`, ленивый горизонтальный список.
- Спек `2026-09-18-blink-architecture-design.md` §1: ввод текста, macOS, инкрементальные GPU-буферы (v2).
- Остатки, заметные пользователю (`analysis/2026-09-29-feed-readiness.md` §4): `strokeBorder(LinearGradient)` нет, тёмные/многоцветные символы рисуются светлыми, completion теряется у сцены, ушедшей с незакрытой транзакцией, отдача края вложенного скролла не учитывает гейт оси, видимость не пересчитывается под opacity 0.

Оговорка. Поля «нет: grep X» означают отсутствие слова в `Sources/Blink`; демо (`Demo/Sources`) в поиск по «missing» не входило, кроме FormDemo/FeedOverlays для примеров обходов. Две ячейки помечены как неполностью проверенные: `Spacer(minLength:)` и `Insets`-варианты `padding` по краям (проверено только что публичные перегрузки — `Insets` и `Float`).

---

# Приложение B. UIKit и платформа — таблицы по категориям


Аудит только чтением кода (без сборки и тестов). Пути относительно `/Users/ivan/projects/blink`.
`H` = `Sources/Blink/Render/HostView.swift`. «no match for X» означает, что `grep -rn X Sources Demo/Sources` ничего не нашёл.

Общая картина: Blink это **одна view (`BlinkHostView`) с CAMetalLayer** плюс скрытые зеркала UIKit (UIScrollView, элементы accessibility, острова). Слоя приложения нет: нет контроллеров, навигации, сцен, модальных представлений. Всё это должен делать хост-код приложения вокруг view. Раздел «Ранжирование» ниже оценивает, что из этого библиотека должна закрыть сама.

---

## Ответ на вопрос про 120 Гц

**Вердикт: жёсткого потолка в 60 Гц нет. Тик анимаций идёт на частоте display link, время считается для следующего кадра. Но конвейер имеет запас ровно в один интервал кадра, и при его превышении частота образцов падает тихо, без диагностики.**

Цепочка (все ссылки проверены чтением):

1. `FrameLoop.swift:61-66`: `CAMetalDisplayLink` в runloop выделенного треда `blink.render` (`RenderThread`, QoS userInteractive, строки 118-150). `preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)` (стр. 64). Main thread в цепочке не участвует.
2. `FrameLoop.swift:82-92`: на каждом колбэке берётся `targetPresentationTimestamp`. Период оценивается EMA (`frameInterval`, стр. 84-87, старт 1/120). В контекст кладётся `nextFrameTime = presentation + frameInterval` (стр. 91), то есть время показа **следующего** кадра.
3. `SnapshotSource.swift:118-122` (`nextFrame`): сначала читается `latest` (стр. 119), потом, если `animating`, вызывается `frameHook(nextFrameTime)`. Порядок намеренный, он описан в комментарии на стр. 117-118.
4. `Scene.swift:299-308` (`vsync`): время кладётся в `Atomic` (`vsyncTime`, стр. 300), затем `Task { @UIActor }` (стр. 304). Task коалесцируется флагом `frameCommitPending` (стр. 301). В задаче `frameTime = vsyncTime` и `commit()` (стр. 306-307).
5. `Scene.swift:428-436`, `commit()`: `now = max(frameTime ?? clock(), lastTick)`; `tickAnimations(at: now)` вызывается, только если `now > previous`. Значит, анимация семплируется по времени показа кадра, а не по счётчику вызовов или `CACurrentMediaTime()`. Это правильно.
6. `UIActor.swift:6`: executor это `DispatchSerialQueue` с QoS userInteractive. Тред выделенный, main не задействован. Прыжок render thread в UIActor это один hop через GCD-очередь.
7. `Scene.swift:224-229, 279, 288`: другие commit'ы (`schedule`, `enableAccessibility`, `scrollDidChange`) тоже идут через `Task { @UIActor }`. Они не привязаны к vsync, но идут на ту же очередь и могут занять её перед vsync-commit'ом.

**Что делает кадр N+1 зависимым от commit'а, запущенного в колбэке N.** Хук вызывается в колбэке N, а snapshot для N+1 читается в колбэке N+1. Между ними примерно 8.33 мс, из которых render thread тратит часть на `encode`. Если задача UIActor (Task hop + `animate` + `build` + `layout` + `snapshot`) не успела:

- `SnapshotSource.swift:124` (`guard s.generation != r.last ... else { return false }`) даёт `false`, и `FrameLoop.swift:93` возвращается без `present`. Кадр пропущен: на дисплее остаётся прошлый.
- `vsyncTime` затем перезаписывается более поздним значением, поэтому очередь не растёт. Анимация остаётся плавной по времени, но образцы идут раз в 2 кадра, эффективно ~60 Гц.

План 6 ставит бюджет `UIActor (animate+build+layout+snapshot) ≤ 4 мс, encode ≤ 3 мс` (`docs/superpowers/plans/2026-09-23-animations.md:2134`). Заявлено, что цели достигнуты на iPhone 16 Pro (память проекта). Порядок бюджета сходится с 8.33 мс, но запаса на тяжёлую ленту немного.

**Другие места, которые могут снизить частоту:**

| Место | Что | Оценка |
|---|---|---|
| `Demo/project.yml:16-21` ставит `CADisableMinimumFrameDurationOnPhone: true`. В `Sources/` нет ни ключа, ни проверки, ни документации для интегратора (no match for `CADisableMinimumFrameDurationOnPhone` в `Sources/`) | Без ключа iPhone режет `CADisplayLink`/`CAMetalDisplayLink` до 60 Гц, и приложение молча получит 60 | **Главный риск**: это не в коде библиотеки, а в конфигурации каждого приложения. Стоит проверять при `attach` и логировать |
| `FrameLoop.swift:64`: `minimum: 80` | При нехватке GPU/CPU система не может опустить до ровных 60, кадры будут рваться между 80 и 120, а не уйдут на ровные 60 | Для чата и ленты лучше `minimum: 60` (или 30) и `preferred: 120`. Иначе jank там, где UIKit дал бы ровные 60 |
| Low Power Mode, тепловой режим | Система сама ограничивает до 60. Blink не читает `isLowPowerModeEnabled`/`thermalState` (no match for `lowPowerMode`, `thermalState`) | Интервал EMA сам подстроится (`frameInterval`, стр. 84-87), так что анимации не сломаются. Но своей адаптации (упростить эффекты, blur) нет |
| `Scene.swift:302-303` ponytail | На каждый vsync с анимацией одна аллокация `Task` на render thread | Не потолок. Расход и джиттер, отмечен в коде как апгрейд-путь |
| `Scene.swift:283-285` ponytail | Во время анимации на один vsync могут прийтись два commit'а (скролл + vsync) | Удваивает нагрузку UIActor, ест тот самый запас в один кадр |
| Первый кадр анимации | `animating` выставляется в `defer` конца `commit()` (`Scene.swift:~425`), значит хук впервые сработает на следующем vsync | Один кадр задержки старта, не потолок |
| Скролл | Идёт от UIScrollView на main (`H:614`, `H:611`), смещение читает render thread из `ScrollOffsets` без UIActor (`SnapshotSource.swift:125`) | Скролл не зависит от UIActor, 120 Гц ему нужен только ключ plist выше |

Замеров на 120 Гц в репозитории я не запускал (запрещено). В документах есть заявленные «цели достигнуты» на iPhone 16 Pro, число реальных пропусков кадров нигде не пишется и не собирается (см. раздел 7).

---

## 1. Хостинг и жизненный цикл

| Возможность | Статус | Доказательство | Заметка |
|---|---|---|---|
| Один `BlinkHostView` в любой иерархии | have | `H:12`, `attach(scene:)` `H:186` | Встраивается в любой UIViewController приложения |
| Несколько сцен/окон (UIWindowScene) | missing | no match for `UIWindowScene`, `UISceneDelegate` | Хост-view привязан к своему `window?.screen.nativeScale` (`H:155-160`), но сцен/окон библиотека не знает. `Scene` в Blink это своё дерево, не `UIScene` |
| Несколько хостов на одну Blink-`Scene` | partial | `H:183-185` | Один слот `observeMirror`: второй host перехватывает зеркало у первого |
| UIViewController containment | missing | no match for `UIViewController` в `Sources/` (в Demo только `AppDelegate.swift:21` как обёртка) | Нет `BlinkViewController`, нет `addChild`/`willMove`/`viewWillTransition` |
| Навигация push/pop, интерактивный back swipe | missing | no match for `UINavigationController`, `NavigationStack` | Нет ни API, ни жеста. Оверлеи есть (`Modifiers.swift:251`), стека экранов нет. Экран приложения = одна Blink-`Scene` |
| Модальные представления, sheet + detents | missing | no match for `UISheetPresentationController`, `fullScreenCover` | В `Demo/Sources/FeedOverlays.swift:341-377` шторка сделана вручную через `.onDrag`. UIKit-шторки из Blink открыть нечем: остров лежит поверх Metal, но `present(_:)` из view не предусмотрен |
| State restoration | missing | no match for `UIStateRestoring`, `NSUserActivity` | Смещения скроллов лежат в `ScrollOffsets` и переживают только `detach/attach` (`H:212-214`) |
| Scene phase / фон | **missing** | no match for `scenePhase`, `didEnterBackground`, `willResignActive`, `applicationState` | `FrameLoop.start()` (`FrameLoop.swift:58`) вызывается один раз, `stop()` только при teardown. Пауза display link при уходе в фон делегирована самой системе (CADisplayLink останавливается без окна/в фоне). Явной паузы, `.onChange(of: scenePhase)`-аналога и остановки GPU-работы нет. Риск: команды Metal, отправленные уже после ухода в фон, система отклоняет |
| Memory warning | missing | `ImageStore.swift:81-83`: комментарий «memory warning — когда понадобится»; no match for `didReceiveMemoryWarning`, `UIApplication.didReceiveMemoryWarningNotification` | Есть вытеснение по бюджету (`ImageStore.swift:281` `evict()`), но на системное предупреждение оно не реагирует. Атлас глифов и пул текстур тоже не сбрасываются |
| Смена trait collection | partial | `H:125` `registerForTraitChanges` на layout direction, content size category, user interface style → `syncEnvironment` `H:294-312` | Не покрыты: horizontal/vertical size class, `legibilityWeight`, `accessibilityContrast`, `displayGamut`, `displayScale`, `userInterfaceLevel`, `activeAppearance`, `horizontalSizeClass` (no match) |
| Поворот и size transitions | partial | `H:162-168` `layoutSubviews` обновляет `drawableSize`; `H:323-328` safe area | Растровая часть подстраивается. Анимированного перехода размера (`viewWillTransition(to:with:)` с координатором) нет: содержимое прыгает |
| iPad multitasking / Stage Manager | partial | те же `layoutSubviews`/safe area | Произвольное изменение размера окна проходит как обычный `layoutSubviews`. Отдельной обработки, `UIWindowScene.sizeRestrictions`, size classes в environment нет |
| Внешние дисплеи / AirPlay-зеркало | missing | no match for `UIScreen.didConnect`, `UIScene.ConnectionOptions` | Контент рисуется с `contentsScale` окна хоста (`H:157`), а `screen.nativeScale` читается один раз при `didMoveToWindow`. Смена экрана окна не подхватывается |
| Safe area | have | `H:317-328` (`safeAreaInsetsDidChange` → `syncSafeArea`) | Через `Scene.setSafeArea` |
| Клавиатура: вставка и keyboardLayoutGuide | have | `H:142-150`, `H:353` | Включая плавающую и отстыкованную (`followsUndockedKeyboard`) |

## 2. Рендеринг и дисплей

| Возможность | Статус | Доказательство | Заметка |
|---|---|---|---|
| 120 Гц / ProMotion | have (с оговорками) | `FrameLoop.swift:64`; `Demo/project.yml:21` | См. раздел выше: ключ plist на совести приложения, `minimum: 80` |
| Адаптивная частота под контент (`preferredFrameRateRange` по нагрузке; 120 только во время анимации/скролла) | missing | единственное место `FrameLoop.swift:64`, диапазон фиксирован | UIKit/SwiftUI опускают частоту в покое (экономия батареи). Blink держит link на 80–120 всегда: в покое кадры не строятся (`SnapshotSource.swift:124` возвращает false), но сам link продолжает будить render thread 120 раз в секунду. Нужен `link.isPaused` или ступенчатый `preferredFrameRateRange`, когда `animating == false` и скролла нет |
| Подсказки частоты для отдельных анимаций | missing | no match для `CAFrameRateRange` вне `FrameLoop.swift:64`, `CAAnimation`, `preferredFrameRateRange` | Нельзя пометить анимацию как «30 Гц достаточно» (индикаторы, GIF) |
| Low Power Mode | missing | no match for `isLowPowerModeEnabled` | |
| HDR / EDR | missing | no match for `wantsExtendedDynamicRangeContent`, `extendedSRGB` | `Renderer.swift:54`: формат `.bgra8Unorm`, без EDR и без float-формата |
| Wide color / Display P3 | missing | `Renderer.swift:54` (`bgra8Unorm`); `GlyphAtlas.swift:42` и `Images.swift:263` используют `CGColorSpaceCreateDeviceRGB()`; no match for `displayP3`, `CGColorSpace` на слое | Слой не задаёт `colorspace`, значит по умолчанию sRGB. Фото P3 при декодировании в DeviceRGB теряют насыщенность, `UIColor(displayP3:)` цвета сжимаются |
| Snapshot для app switcher | partial (по умолчанию системой) | `H:121` `framebufferOnly = false` | Это включено ради подложек, и как следствие `UIView.snapshotView(afterScreenUpdates:)` и системный снимок, скорее всего, отработают. Явной проверки нет (no match for `snapshotView`, `drawHierarchy`) |
| Скриншот / запись экрана / `isCaptured` | missing | no match for `isCaptured`, `userDidTakeScreenshotNotification` | Скрыть содержимое при записи (пароли) нельзя |
| `UIView.animate` interop, синхронизация острова с Blink-анимациями | missing | `UIViewRepresentable.swift:13-32`: `updateUIView` вызывается после реконсиляции, но общего таймлайна нет | Остров всегда поверх Metal и двигается через `frame` из snapshot с отставанием (зеркало на main). Размывать/анимировать остров по Blink-кривой, синхронно с Metal-кадром, нельзя |
| CALayer interop (слой острова в Metal-кадре, маски, corner radius) | missing | `Island` лежит над Metal, перекрыть его Blink-элементами нельзя (`UIViewRepresentable.swift:8` «View всегда поверх Metal») | |
| Порядок острова по z | partial | `H:701` `syncIslands`, hit-test под окклюдерами `H:810-830` | Касания учитывают заслон, отрисовка нет |

## 3. Текст и ввод

Спек прямо выносит ввод текста в UIKit-острова (`docs/.../2026-09-18-blink-architecture-design.md:24`, «Системные вещи (ввод текста, видео, web) — UIKit-острова поверх Metal», и строка 28 «Что отложено во v2: ввод текста»). Реальные поля живут в Demo (`Demo/Sources/FormDemo.swift:36` `BlinkTextField: UITextField`, `Demo/Sources/ChatDemo.swift:350` `BlinkTextView: UITextView`), а не в библиотеке. Значит **IME, автозамена, диктовка, Writing Tools, Scribble получаются от настоящего UITextField/UITextView** бесплатно. Отсутствует всё вокруг: у отрисованного текста Blink нет ничего из этого.

| Возможность | Статус | Доказательство | Заметка |
|---|---|---|---|
| Поле ввода как API библиотеки (`TextField`, `TextEditor`) | missing | no match for `TextField` в `Sources/Blink/View/`; только `H:137-138` слушают `UITextField/UITextView.textDidBeginEditing` | Нужен готовый остров-примитив с binding, focus state, отправкой, ростом по строкам |
| Marked text / IME (CJK) | have на острове, missing на отрисованном тексте | остров `UITextView` (`ChatDemo.swift:350`); no match for `markedText`, `UITextInput` в `Sources/` | |
| Автозамена, spell check, text replacement, диктовка, Writing Tools | have на острове | те же `UITextField/UITextView` | Для UIKit-поля работают. Из Blink-дерева ими не управлять (no match for `writingToolsBehavior`, `autocorrectionType`) |
| Scribble / Apple Pencil | have на острове (наверняка), missing для Blink | no match for `UIScribble` | |
| Выбор текста, ручки, меню копирования | **missing** для отрисованного текста | no match for `UIEditMenuInteraction`, `UIPasteboard`, `textSelection`, `selectable` | Сообщения чата и посты ленты копировать нельзя. Есть только ссылки (`View/TextLinks.swift`, `.onLinkTap`). Одно из самых заметных отличий от UILabel/Text |
| Аппаратная клавиатура: `UIKeyCommand`, `.keyboardShortcut`, `onKeyPress` | missing | no match | `H` не override'ит `keyCommands`/`pressesBegan`. Enter для отправки в чате iPad, стрелки, Esc: только внутри острова |
| Secure entry, `textContentType`, autofill, keyboard type, return key, `inputAccessoryView` | have на острове, not exposed | no match for `isSecureTextEntry`, `textContentType`, `keyboardType` в `Sources/` | Настраивается руками в UIKit-подклассе. Инпут-аксессуар над Blink-контентом нужно вести самому |
| Ввод при открытой клавиатуре (reveal, вставка корня) | have | `H:353`, `H:369`, `Scene.setKeyboardInset` (`Scene.swift:~440`) | |
| Live Text / data detectors в отрисованном тексте | missing | no match for `NSDataDetector`, `UIDataDetector`, `ImageAnalysisInteraction` | Телефоны, адреса, даты в сообщениях не подсвечиваются. Ссылки только явные (`.onLinkTap`, Markdown) |
| Bold Text, Dynamic Type до accessibility-размеров | partial | размеры до `accessibility5` есть (`H:1125-1127`); no match for `legibilityWeight`, `isBoldTextEnabled` | Bold Text не влияет на вес шрифта |

## 4. Взаимодействие

| Возможность | Статус | Доказательство | Заметка |
|---|---|---|---|
| Tap / double tap / long press / pan / pinch | have | `H:32-56` (5 распознавателей), обработчики `H:830+` | Собственные распознаватели поверх hit-test по snapshot |
| Системное контекстное меню (`UIContextMenuInteraction`, превью) | **missing** | no match for `UIContextMenu`, `contextMenu`, `UIMenu` | Есть только long press. Нет системного меню с блюром/превью и действиями: ключевая функция чата (реакции, копировать, ответить, переслать) и ленты |
| Drag and drop | missing | no match for `UIDragInteraction`, `UIDropInteraction`, `draggable`, `dropDestination` (`onDrag` в Blink это жест, а не DnD, `View/Gestures.swift:166`) | iPad: перетащить картинку из ленты в другое приложение нельзя |
| Pointer / hover (трекпад, мышь) | missing | no match for `UIPointerInteraction`, `UIHoverGestureRecognizer`, `onHover`, `hoverEffect` | Курсор над кнопками остаётся стрелкой |
| Haptics | missing | no match for `UIFeedbackGenerator`, `UIImpactFeedbackGenerator`, `sensoryFeedback`, `CHHaptic` | Обратная связь на long press/реакцию/pull-to-refresh руками из приложения |
| Прокрутка: пейджинг | have | `H:506`; `Tree/Scroll.swift:38` | |
| Прокрутка: индикаторы | have | `H:508-509` | |
| Прокрутка: keyboardDismissMode | have | `H:501` (`.interactive` для вертикали) | |
| Прокрутка: pull to refresh | have | `H:568-577` (`UIRefreshControl`) | |
| Прокрутка: bounce | have | `H:497-498` | |
| Прокрутка: scroll to top по тапу в статус-бар | partial/unknown | no match for `scrollsToTop` | У зеркальных `UIScrollView` значение по умолчанию `true`, но UIKit срабатывает только когда такой scroll view один на экране; при нескольких зеркалах (лента + карусели) жест отключается целиком. Явного управления нет |
| Прокрутка: zoom (`viewForZooming`, `zoomScale`) | missing | no match for `zoomScale`, `viewForZooming`; pinch-жест есть (`H:52-56`) | Зум фото сделан руками (Demo hero/zoom) |
| Focus engine (tvOS / iPad keyboard focus) | missing | no match for `UIFocus`, `focusable`, `UIFocusGuide` | Полный доступ с клавиатуры (Full Keyboard Access) и навигация по Tab невозможны |
| `UIPress` / game controller | missing | no match for `UIPress`, `GCController` | |
| UIMenu / UIBarButtonItem / toolbar | missing | no match | Панелей нет вовсе, отдельная тема: навигация |
| Share sheet | missing | no match for `UIActivityViewController`, `ShareLink` | Приложение вызывает сам; но из Blink-дерева нет способа взять `UIViewController` для `present` |

## 5. Accessibility за пределами VoiceOver

| Возможность | Статус | Доказательство | Заметка |
|---|---|---|---|
| VoiceOver: элементы, label/value/hint/traits/identifier | have | `Render/HostAccessibility.swift:27-33` | Зеркало элементов с пересборкой не чаще `rebuildInterval` |
| Custom actions, escape, magic tap, activate | have | `HostAccessibility.swift:38-40`, `:69` | |
| Объявления, screen changed, modal | have | `View/AccessibilityModifiers.swift:126-140`; `H:~200-215` | |
| Dynamic Type и accessibility-размеры | have | `H:1110-1130` (`DynamicTypeSize(traitCollection.preferredContentSizeCategory)`), `H:296` | Через trait. Large Content Viewer нет (no match for `UILargeContentViewer`, `showsLargeContentViewer`) |
| Reduce Motion, Reduce Transparency, Differentiate Without Color | have | `H:128-133`, `H:299-302` | |
| Voice Control: `accessibilityUserInputLabels` | missing | no match for `accessibilityUserInputLabels` | Голосовое «нажми Отправить» работает по `label`, альтернативных имён нет |
| Switch Control | partial | элементы отдаются UIKit-у как обычные (`accessibilityElements` `H:~255`) | Явной поддержки нет; `accessibilityActivationPoint`, `accessibilityPath` нет (no match) |
| Full Keyboard Access | missing | no match for `UIFocus`, `keyCommands` | Нет фокус-кольца |
| Bold Text | missing | no match for `isBoldTextEnabled`, `legibilityWeight` | |
| Button Shapes | missing | no match for `buttonShapesEnabled` | |
| Increase Contrast | missing | no match for `darkerSystemColorsEnabled`, `UIAccessibilityContrast` | |
| Smart Invert (`accessibilityIgnoresInvertColors`) | missing | no match | Фото и видео на Metal-слое инвертируются вместе с интерфейсом. Это заметный дефект для медиа-ленты |
| Ротор (custom rotors) | missing | `View/Primitives.swift:188`: комментарий «ротора ссылок нет — апгрейд: `accessibilityCustomRotors`» | |
| Custom content (`AXCustomContent`) | missing | no match for `accessibilityCustomContent` | |
| Adjustable (`increment/decrement`) | missing | `Tree/Accessibility.swift:5-13`: трейтов `adjustable`, `updatesFrequently`, `playsSound`, `startsMediaSession` нет | Слайдер/степпер для VoiceOver невозможны |
| `allowsDirectInteraction` | missing | no match | Рисование, жест с прямым касанием под VoiceOver |
| Speak Screen, Guided Access | partial | нет специального кода | Speak Screen читает дерево accessibility (см. VoiceOver выше), Guided Access не требует кода |

## 6. Медиа и системная интеграция

| Возможность | Статус | Доказательство | Заметка |
|---|---|---|---|
| Форматы картинок (HEIC, JPEG, PNG, WebP…) | have | `Text/Images.swift:145-146` `CGImageSourceCreateWithURL/Data` (ImageIO) | Все форматы системы; уменьшение при декодировании (`thumbnail`) |
| Анимированные картинки (GIF/APNG) | have | `Images.swift:~150-160` (`frames`, атлас-сетка) | Каждый n-й кадр при превышении лимитов |
| SF Symbols, assets, векторные PDF из каталога | have | `Images.swift:228-245` `vector` через `PlatformImage`/`UIImage.draw` | Растеризуется один раз до `maxPixel`. Отдельного векторного пути нет |
| SVG / PDF как вектор | partial | `.file/.data` идёт через `CGImageSource` (SVG/PDF не откроет) | |
| Видео | have | `Render/VideoStore.swift:132` (`AVPlayerItemVideoOutput` → Metal) | Рисуется как текстура |
| PiP, AirPlay, Now Playing, аудио-сессия, `AVPlayerViewController` | missing | no match for `AVPictureInPicture`, `MPNowPlayingInfoCenter`, `AVAudioSession`, `allowsExternalPlayback`, `AVPlayerLayer`, `AVPlayerViewController` | Видео на Metal-текстуре: PiP и AirPlay-видео технически недоступны (нужен `AVPlayerLayer`), а полноэкранный `AVPlayerViewController` только руками через остров |
| PHPicker / камера | missing | no match for `PHPicker`, `UIImagePickerController` | Требует `present`, см. раздел 1 |
| WebKit-остров | missing (но возможен) | no match for `WKWebView` | Как `UIViewRepresentable` (`UIViewRepresentable.swift:13`) делается за минуты. Готового обёртки нет |
| MapKit-остров | missing (возможен) | no match for `MKMapView` | То же |
| Share sheet | missing | см. раздел 4 | |
| Локализация, plural | missing | no match for `LocalizedStringKey`, `String(localized:)`, `Locale` в `Sources/` | `Text(String)` принимает готовую строку. Inflection (`^[...](inflect: true)`), автоподстановка таблицы `Localizable.strings` из `Text("key")` нет. Направление RTL есть (`H:295`) |
| Live Activities / виджеты / Dynamic Island | out of scope | | Пометка |

## 7. Производительность и диагностика

| Возможность | Статус | Доказательство | Заметка |
|---|---|---|---|
| Signposts | have | `Diagnostics/Signposts.swift:24-27` (`os_signpost`, категория pointsOfInterest, стадии build/layout/snapshot/encode/present/animate) | Интервалы есть, но не `OSSignposter`, и нет событий кадра (`frame begin/end`) |
| Статистика кадра, p99 | have | `Diagnostics/FrameStats.swift:26-44`; `FrameLoop.swift:101-102` | Только `encode` записывается в `FrameLoop` (`record(.encode…)`), `fps` считается по времени окончания CPU-кодирования |
| Hitch reporting (пропуск дедлайна показа) | missing | no match for `addPresentedHandler`, `presentedTime`, `hitch`, `MXMetricManager`, `MXAnimationMetric` | Через `MTLDrawable.addPresentedHandler` можно узнать реальные пропуски. Сейчас пропущенный дедлайн и пропущенный (не построенный) кадр (`SnapshotSource.swift:124` `return false`) не различаются. Это ровно та слепая зона, где 120 Гц тихо превращается в 60 |
| MetricKit | missing | no match for `MXMetricManager` | |
| Память | partial | лимиты и вытеснение атласа картинок (`ImageStore.swift:281`), пул текстур | Реакции на системное давление нет |
| Время запуска | partial | `attach` создаёт `Renderer(context: MetalContext…)` синхронно на main (`H:172-180`) | Компиляция шейдеров и PSO при первом `attach`. Прогрева не видно. Замеров запуска нет |

---

## Ранжирование: что важнее всего для реального чата и ленты

Размер: S до 2 дней, M до 2 недель, L больше.

| # | Пункт | Почему | Размер |
|---|---|---|---|
| 1 | **Пауза и энергосбережение display link**: `isPaused`/понижение `preferredFrameRateRange`, когда нет анимаций и скролла; пауза в фоне (scenePhase); `minimum` 30–60 вместо 80 | Сейчас link будит render thread 120 раз в секунду всегда. Батарея и нагрев, плюс опасность GPU-работы в фоне. Дёшево: одна точка (`FrameLoop.swift:64`) | S |
| 2 | **Hitch/пропуски кадров**: `addPresentedHandler`, счётчик пропущенных дедлайнов, лог ключа `CADisableMinimumFrameDurationOnPhone` при старте, экспорт в signposts/MetricKit | Без этого 120 Гц нельзя ни проверить в проде, ни поймать регресс. Сейчас регресс до 60 Гц невидим | S–M |
| 3 | **Системное контекстное меню** (`UIContextMenuInteraction`, превью, действия) | Реакции, копировать, ответить, удалить в чате; меню поста в ленте. Без него приложение выглядит не нативным | M |
| 4 | **Выделение и копирование текста** (`UIEditMenuInteraction`, выделение слов, ручки) + data detectors | Пользователь ждёт скопировать сообщение или тапнуть телефон. Сейчас только ссылки | L |
| 5 | **Готовый `TextField`/`TextEditor` как примитив библиотеки** (binding, фокус, secure, contentType, keyboardType, return key, авторост, accessory) | Сейчас в Demo как подклассы UIKit. Каждое приложение перепишет. IME, автозамену, диктовку даёт сам UITextView | M |
| 6 | **Навигация и модальные представления** (push/pop с интерактивным свайпом назад, sheet с detents, `present` UIKit-контроллеров: share, picker, `AVPlayerViewController`) | Без хостинга через `UIViewController` приложение из нескольких экранов не собрать. В Demo шторка руками. Самый большой пробел по объёму | L |
| 7 | **Реакция на memory warning** (сброс атласа картинок/глифов/пула текстур) | Лента с фото и видео это OOM-риск; вытеснение по бюджету есть, но на давление не реагирует | S |
| 8 | **Accessibility остальное**: `accessibilityUserInputLabels`, adjustable, `accessibilityIgnoresInvertColors` для медиа, Bold Text, Increase Contrast, ротор ссылок | Voice Control и Smart Invert на фото/видео заметно ломают ленту. Трейты дёшевы | M |
| 9 | **Широкий цвет (Display P3)**: `colorspace` слоя, `CGColorSpace.displayP3` при декодировании, опционально EDR | Фото с iPhone в P3 выглядят тусклее, чем в UIImageView | M |
| 10 | **Haptics** (`sensoryFeedback`-аналог: impact/selection/notification) | Чат: отправка, long press, реакция, pull-to-refresh. Мелко, но ощутимо | S |
| 11 | **Аппаратная клавиатура и pointer**: `keyCommands` (Enter, Esc, стрелки), hover/pointer-эффекты | iPad-чат без Enter для отправки ощущается сломанным. Hover нужен для трекпада | M |
| 12 | **Видео: PiP/AirPlay/Now Playing/AVAudioSession** (через `AVPlayerLayer` в острове или обход) | Лента с видео: звук, режим «без звука», fullscreen. Текстурный путь (`VideoStore.swift:132`) не даёт PiP и AirPlay | M–L |

Ниже приоритетом: несколько окон/сцен и внешние дисплеи (M), state restoration (M), drag and drop (M), focus engine и Full Keyboard Access (L), локализация и plural (M), Large Content Viewer (S), WebKit/MapKit-обёртки (S каждая), анимированные переходы при смене размера и `viewWillTransition` (M).

## Оговорки

- Результаты «no match» получены `grep` по `Sources` и `Demo/Sources` на 2026-09-30, состояние main = `8d6ebae`.
- Пункты «have на острове» я не проверял запуском: подтверждено только, что остров с `UITextField`/`UITextView` существует (`Demo/Sources/FormDemo.swift:36`, `ChatDemo.swift:350`). Поведение IME на настоящем устройстве не проверялось.
- Пропущенные кадры при UIActor > 8.33 мс это вывод из чтения кода (`SnapshotSource.swift:124`, `FrameLoop.swift:93`), а не измерение.
