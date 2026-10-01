# Подпроект 25: нативный ввод текста

Дата: 2026-10-01. Продолжение [общего goal](2026-10-01-parity-performance.md).
Спек: `../specs/2026-09-18-blink-architecture-design.md`, §§1, 3, 8, 11.
Прежнее откладывание ввода во v2 заменено запросом пользователя на паритет SwiftUI и готовность чата Stratoapp.
Этот подпроект не закрывает остальные группы паритета.

## Результат

Публичные `TextField`, `SecureField`, `TextEditor`, `@FocusState`, submit и однодиапазонный `TextSelection`.
Системные UITextField/UITextView отвечают за IME, диктовку, undo, выделение и каретку; Blink — за binding,
идентичность, layout и события. Demo form/chat переходят на библиотечные поля.
Вертикальный TextField растёт в `.lineLimit(1...N)`, затем прокручивает текст внутри.
В Stratoapp требуется 1...13; Demo сохраняет 1...5.

## Global Constraints

- iOS 18+, Swift 6 strict concurrency. Main — UIKit/input; binding, действия приложения и Blink layout — UIActor.
- Никаких новых `nonisolated(unsafe)`, `@unchecked Sendable`, зависимостей, скрытого редактора или второй Metal-каретки.
- Переиспользовать IslandRegistry/UIViewRepresentable, Scene FIFO, DynamicRef/StateBox, EnvironmentExtras,
  Font.resolved/FontTable и BlinkIsland.invalidateSize. Без отдельного универсального coordinator/event framework.
- Без input-полей в горячих Element/RenderTree/FrameSnapshot/EnvironmentValues; без таймера, обхода полей на кадре,
  фоновых задач или новых аллокаций у сцены без ввода. Холодное состояние создаётся только для реальных контролов.
- Не ослаблять allocation asserts или временные пороги. Измерять цену FIFO и контролов, не объявлять её нулевой по коду.
- Замыкание под Mutex хранить в структуре: вынести структуру из withLock, затем вызвать её поле, не возвращать
  голое замыкание через generic withLock. Не звать UIKit, binding, пользовательские callback или планировать Task под замком.
- Один source/build-implementer одновременно. Главный пользовательский симулятор
  `3F6FAC20-AB7F-4176-9E6A-711D6A01F826` и занятый Stratoapp симулятор
  `874F2CF2-9EC5-44D8-8C8F-EE4216736E93` не трогать. Для Blink создан отдельный
  `5DB32B51-B210-4584-AC4E-D639BA8D0E7F` (Blink Codex Native Input, iPhone 17 Pro, iOS 26.5).
  Stratoapp и `.serena/` только читать/сохранять.
- Применять Axiom UIKit/concurrency/performance и test-audit по месту. Одна основная проверка на независимый контракт,
  без экспортов/флагов только для тестов и без дублирования существующих host fixtures.

## Контракты и принятые решения

### Публичная поверхность

```swift
@State private var draft = ""
@FocusState private var composing: Bool

TextField("Message", text: $draft, axis: .vertical)
  .lineLimit(1...13)
  .font(.body)
  .focused($composing)
  .textInputAutocapitalization(.sentences)
  .autocorrectionDisabled(false)
  .accessibilityIdentifier("chat-field")

@FocusState private var field: Field?
TextField("Name", text: $name)
  .textContentType(.name)
  .submitLabel(.next)
  .focused($field, equals: .name)
  .onSubmit { field = .comment }
SecureField("Password", text: $password).textContentType(.password)
TextEditor(text: $comment).frame(minHeight: 100)
```

String-title и `prompt: Text?` для полей, `TextEditor(text:)`; простой текст prompt, без отдельного rich-label renderer.
UIKit-типы конфигурации условны на UIKit, как существующий UIViewRepresentable. SecureField однострочный.
TextEditor занимает предложенный viewport и прокручивается, не измеряет весь документ после каждого символа.

FocusState — Bool или optional Hashable identity, отдельный projected Binding. Не требовать Sendable от identity:
значение остаётся на UIActor, на main передаётся стабильный токен. DynamicRef — первое stored property wrapper'а.
Поддержать несколько focus associations одного поля; одинаковые значения у разных кандидатов — первый кандидат
и debug diagnostic. Программные false/nil снимают фокус, нативный фокус обновляет состояние.

`.keyboardType`, `.textContentType`, `.textInputAutocapitalization`, `.autocorrectionDisabled`, `.submitLabel`
наследуются через холодное окружение. Девять SubmitLabel; нативные defaults. `.onSubmit` цепляется по иерархии
в порядке SwiftUI, `.submitScope` ограничивает её. Вид клавиши search сам по себе не означает search-trigger.
`.lineLimit(Int?)` и `.lineLimit(ClosedRange<Int>)` работают после других View-модификаторов, сохраняя Text.lineLimit.
Некорректные границы нормализовать: min ≥1, max ≥min; исключить traps при преобразованиях.

Передавать текущие resolved font/Dynamic Type/custom family, foreground, alignment/layout direction,
accessibility label/identifier. Системный UIView остаётся единственным accessibility-элементом редактора.

`TextSelection` включает insertion point и один Range<String.Index>; selection-binding initializers для
TextField/TextEditor. Индексы связаны с конкретным String: отправлять text+selection одной ревизии, конвертировать
в валидные UTF-16 offsets, отклонять устаревший/невалидный диапазон. Не разрезать emoji/surrogate/composed characters.
macOS multi-selection и rich-text editing вне этого подпроекта.

### Владение, порядок и управляемое значение

Стабильный внутренний владелец поля поверх существующего IslandBox. Reconcile обновляет текущие binding/actions,
стиль и конфигурацию; makeUIView не замораживает callbacks. Native-сессия имеет свою generation, независимую от
переиспользуемого element index; логический owner и Scene не удерживаются ею в цикле.

Native text/focus/submit и жесты используют один Scene FIFO и один drain Task на burst. Main снимает String,
composition/selection и последовательность до enqueue; UIKit-объекты не пересекают акторы. UIActor обрабатывает
без suspension. Не коалесцировать через tap/submit/focus/detach и не забирать будущие edits по старому маркеру.

После каждого edit вызвать текущий setter и прочитать getter: rejecting/normalizing/constant Binding допустимы.
Подтверждение приходит даже без invalidation. Patch несёт session, model generation и точную edit-границу:
старый patch, включая пустую строку, не перезаписывает более новый нативный ввод. Равный String не присваивать
обратно UITextInput и не трогать selection.

Настоящее программное изменение, замеченное UIActor, — авторитетная замена, включая пустую строку во время фокуса.
Это отличается от подтверждения edit. Устаревшее native-событие не может отменить замену; при гонке документ UIKit
и модель должны сойтись к ней. Произвольный Binding не позволяет заметить присваивание прежнего значения или
восстановить реальное время независимых фоновых записей — таких гарантий нет.

Во время marked text не устанавливать text/attributedText/selectedTextRange ради echo. Genuine replacement или
normalization отложить до завершения composition и применить последний один раз. Отслеживать также unmark,
selection/editing-end: завершение может не изменить String. Без pending replacement сохраняется результат UIKit.
Не подменять inputDelegate. При реальной замене сохранить/ограничить допустимую нативную selection.

### Быстрый Send и следующий черновик

Обычный непрозрачный tap, который позже пишет `draft = ""`, не может гарантировать разделение следующего черновика:
main успевает получить `hello -> tap -> hellox`, не зная намерения clear. FIFO не отличает новый `x` от правки
старого документа. Не вводить эвристику вычитания префикса, CRDT, блокировку main или выключение клавиатуры.

Добавить узкую явную операцию поверх FocusState association и существующей активации:

```swift
SendGlyph().onTapGesture(submitting: $composing, clearingText: true) { sentText in
  send(sentText) // UIActor; аргумент — отправленный документ, draft уже относится к следующему
}
// Для optional identity: submitting: $field, equals: .message, clearingText: true.
```

Это добавочный API Blink, не выдавать его за SwiftUI. Target — стабильная association, даже если поле сейчас
не first responder; неоднозначная/удалённая/отсутствующая цель не очищает чужое поле. Минимальный Sendable descriptor
живёт только у opted-in activation, без горячего per-node поля или бесконечного реестра.
Одна main activation-функция покрывает tap и accessibility activation, а также существующий keyboard route если есть.
Binding и callback приложения на main не исполняются.

Main синхронно валидирует живую цель, для явного Send завершает marked text через UIKit, снимает документ,
enqueue submit/reset barrier A→B, очищает native document, переводит selection в empty, сохраняет first responder
и native epoch B. Следующий edit уже вводится в видимую пустую строку. Native epoch не отменяет события A,
стоящие перед barrier: UIActor сначала обрабатывает их, затем capture/readback submitted text, clear/readback binding,
переходит в B и вызывает текущий handler. Более поздний B edit переживает delayed empty acknowledgement.
Несколько быстрых Send проходят A→B→C без ожидания callback на main.

Операция означает безусловное локальное очищение и требует binding, принимающего reset. Rejecting setter должен
дать диагностируемое authoritative восстановление, не ложное обещание lossless reset. Условная сетевая/произвольная
валидация остаётся в приложении; никаких auto-rollback. Callback использует аргумент и повторно не очищает draft.
Удалённый логический action/control не получает старый callback. Последующая явная внешняя замена имеет обычный приоритет.

### Focus, teardown и измерение

Focus request хранится до window attachment/visibility и повторяется по attachment/update, без polling.
Учитывать результат becomeFirstResponder; отмена снимает pending. Поздний didEnd(A) не очищает уже focused(B).
Скрытый при culling island сохраняется; не фокусировать offscreen поле и не добавлять scroll-to-focus.

Добавить в существующий мост static `_dismantleView` / default no-op `dismantleUIView`. IslandSlot хранит metatype
создателя; Host вызывает teardown перед remove и detach, но не culling. Teardown инвалидирует native-сессию,
снимает callbacks/delegates и фокус; принятые до detach события живого логического owner сохраняют FIFO-порядок.
Reattach получает новую native session. Logical deletion и deinit Scene запрещают старые callbacks и переиспользование слота.

Вертикальная высота — нативное измерение UITextView/TextKit2, реальные insets/line fragment/trailing newline,
границы min/max lines и внутренний scroll после cap. Ширина — предложенная, не предыдущая. Shrink выключает scroll;
дробные пиксели не вызывают колебаний. Переиспользовать invalidateSize; unchanged height не инвалидирует Scene.

Return/newline — отдельная проверка на эквивалентном SwiftUI экране перед Task 3: vertical TextField с/без onSubmit,
submitLabel, software Return и по возможности hardware Return/Shift-Return. Зафиксировать OS и способ ввода.
Не выдавать direct delegate call за нажатие клавиши. Single-line submits once; TextEditor — multiline document.
Paste newline и подтверждение IME не должны случайно отправлять сообщение.

## Task 1: Однострочный TextField, порядок и жизненный цикл

- [ ] Ввести минимальный публичный horizontal TextField и его native UITextField через существующий island.
- [ ] Реализовать стабильный owner, binding refresh/readback, session/model/edit protocol, Scene FIFO и dismantle.
  Внутреннее ядро проверяется на macOS; нативный consumer уже используется реальным TextField, не только тестами.
- [ ] Основной table-driven тест событий: delayed old/empty echoes, rejection/normalization, external clear/nonempty
  replacement до/после queued edit, порядок edit→обычный tap. Сильные гарантии reset-barrier принадлежат Task 3.
- [ ] Одна lifecycle-проверка: logical death, old session, detach/reattach, retained old native view. Расширить
  существующие island host tests для exact-once dismantle/culling; не копировать fixtures.
- [ ] Swift 6 build, покрывающие Mac/iOS тесты; новые Mac owner/FIFO-проверки также в Release с CMO.
  Проверить отсутствие owner-cycle и unsafe additions.

## Task 2: Multiline, secure, traits и форма

- [ ] Добавить vertical TextField, SecureField, TextEditor, prompt, inherited traits/style/accessibility и lineLimit.
  Использовать TextKit2 без обращения к legacy layoutManager.
- [ ] Основные host-проверки: focused replacement и selection, marked text→echo→pending replacement→unmark;
  sizing 1→N→cap→shrink, новая ширина и Dynamic Type. Secure/trait/callback refresh — в общем setup.
- [ ] Мигрировать FormDemo с двух текстовых островов, оставить SwitchIsland. Проверить modifier order и публичные IDs.
- [ ] Выполнить покрывающие тесты и Demo build; ни пересоздания native view на обычном rebuild, ни полного
  измерения документа TextEditor на каждом edit, ни Blink layout на main.

## Task 3: Focus, selection, submit и нативный reset-barrier

- [ ] Реализовать FocusState Bool/optional, handoff/pending/cancellation, несколько associations и диагностику неоднозначности.
- [ ] Выполнить SwiftUI Return comparison, затем реализовать onSubmit/submitScope/submitLabel и selection binding.
- [ ] Добавить явную activation с capture/clear и общей touch/accessibility доставкой из контракта выше.
- [ ] Основные host-проверки: focus A→B + stale didEnd; attachment/cancel/remove; latest text и refreshed submit handler;
  selection вместе с text, emoji/invalid ranges. Один client example покрывает modifier composition.
- [ ] Barrier regression: задержать UIActor drain, на main ввести hello→Send→проверить empty+focus→x→Send→y;
  после drain callbacks [hello,x], model/native y. Delayed A/B empty patches не стирают y. Проверить фактический
  accessibility route, explicit Send с marked text и отсутствие submit при candidate confirmation.
- [ ] Покрывающие тесты; отсутствие focus theft/loops, stale wrong-owner callback и дублированной отправки.

## Task 4: Chat, производительность и приёмка

- [ ] Мигрировать ChatDemo на vertical TextField 1...5 и явный Send/reset; send принимает submitted String,
  не читает/повторно очищает новый draft. Удалить старые BlinkTextView/ChatTextView и оставшиеся text island helpers.
  Сохранить palette, IDs, recording removal/restore, keyboard avoidance, overlays и отдельный Send.
- [ ] Дополнить существующую форму компактной демонстрацией secure/editor/focus; показать API 1...13 без нового app shell.
- [ ] Полные Mac/iOS suites, Demo build, существующие Maestro form/chat; добавить только недостающий Send→next draft
  end-to-end шаг. Детерминированная гонка уже принадлежит host-тесту Task 3, Maestro не доказывает её таймингом.
- [ ] На той же машине/конфигурации последовательно сравнить с принятым baseline: no-input allocation assertions
  неизменны; declarative/text/list/chat/gesture throughput без устойчивой регрессии median >3% в пяти paired runs.
  При шуме исследовать причину, не повышать порог и не повторять до желаемого числа.
- [ ] Idle input не создаёт ongoing tasks/commits; burst — один FIFO drain; equal height не заказывает layout.
  Профиль 1...13 composer: typing/paste/cap-scroll вместе с чатом, отдельно native edit/measurement main и Blink frame.
- [ ] Физические 60/120 Гц и device budgets проверять на доступных собственных устройствах; отсутствующий ProMotion
  не заменять simulator FPS. Финальная матрица указывает device/OS/result, либо pending.
- [ ] Обновить spec, parity audit и сравнение с актуальным Stratoapp. Итог не заявляет весь SwiftUI готовым.

Ручная приёмка: Pinyin/Japanese/Korean IME, autocorrect, dictation, emoji/RTL selection, long paste/undo,
secure autofill, external replacement при composition, Return/Shift-Return, accessibility Dynamic Type,
VoiceOver editing (последним по желанию пользователя), iPad floating/undocked/hardware keyboard,
focused hide/remove/reattach. setMarkedText в тесте не доказывает настоящий IME/диктовку.

## Источники контрактов

Stratoapp aed2327a1: `Modules/DesignSystem/Sources/Components+ChatInput.swift`,
`Modules/Chat/Feature/Sources/UI/ChatInputProxies.swift`, `ChatConversationInputPanel.swift`.
Business draft-history/reducer/outbox не переносятся в библиотеку.
[Apple TextField](https://developer.apple.com/documentation/swiftui/textfield),
[FocusState](https://developer.apple.com/documentation/swiftui/focusstate),
[onSubmit](https://developer.apple.com/documentation/swiftui/view/onsubmit(of:_:)),
[TextSelection](https://developer.apple.com/documentation/swiftui/textselection),
[UITextInput](https://developer.apple.com/documentation/uikit/uitextinput).
API проверены планировщиком также по локальным SwiftUI.swiftinterface/UIKit headers iOS26.5;
реализация ограничена доступностью iOS18+.
