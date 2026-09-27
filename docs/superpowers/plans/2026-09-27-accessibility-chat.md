# Accessibility for Chat (VoiceOver Pass) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Подпроект 18 — проход VoiceOver, отложенный планами 7, 14, 15 и 16 «до конца всего». Чат на Blink должен
полноценно управляться VoiceOver, а UI-тесты — находить элементы:
- `accessibilityIdentifier`;
- адресная активация: двойной тап VoiceOver активирует цель самого элемента, а не то, что лежит в его центре;
- пользовательские действия (ответить, реакция, меню) и escape (жест «Z» двумя пальцами закрывает оверлей);
- ссылки текста как действия;
- модальность оверлея: под меню VoiceOver не видит ленту;
- объявления (входящее сообщение).

**Architecture:**
- **Snapshot.** Запись `FrameSnapshot.AccessibilityItem` получает:
  - `identifier`;
  - список действий (имя + id цели в реестре жестов `ElementStore`);
  - id цели активации (hitID tap-цели, которая сделала ноду элементом);
  - ссылки текста (имя + id ссылки из плана 15);
  - `end` — индекс записи сразу за поддеревом, как `HitTarget.end`.
- **Host.** Строит `UIAccessibilityCustomAction`, а активацию и действия шлёт `GestureEvent`'ом цели по id. Если в кадре есть модальная запись, host открывает VoiceOver только её поддерево `[modal, modal.end)`.
- **Escape.** Действие контейнера: ищется ближайший предок с `.escape`. Host реализует `accessibilityPerformEscape` на элементах.
- **Объявления.** `AccessibilityNotification.Announcement(text).post()`, как в SwiftUI → main → `UIAccessibility.post(.announcement)`.

**Tech Stack:** Swift 6 (strict concurrency), UIKit Accessibility (`UIAccessibilityElement`, `UIAccessibilityCustomAction`, `accessibilityPerformEscape`, `accessibilityViewIsModal`-семантика фильтром), Swift Testing, Maestro 2.6 (a11y-селекторы).

**Spec:** `docs/superpowers/specs/2026-09-18-blink-architecture-design.md` — §11: accessibility-зеркало, острова; §7: цели жестов, hit-test. Подпроекты 1–17 в `main`:
- `AccessibilityProps`, `AccessibilityItem` (`kind`, `owner`, `resolve`);
- `SnapshotBuilder.accessibility()`, `BlinkAccessibilityElement`, `rebuildAccessibility`;
- `_AccessibilityModifier` и перегрузки `.accessibility*`;
- `GestureBox`/`ElementStore.register`, `GestureEvent`, `Scene.handle/dispatch`;
- `TextLinksBox` и `TextPayload.linkIDs` (план 15);
- правило hit-test'а плана 14.

## Global Constraints

- Платформа продукта: iOS 18+; macOS 15 в `Package.swift` только для тестов на Mac.
- Swift 6, strict concurrency; новых `nonisolated(unsafe)` и `@unchecked Sendable` нет.
- Чистота (спек §2): `SnapshotBuilder.build`, `AccessibilityItem.resolve` — функции входа.
- Аллокации: прежние asserts не меняются. Accessibility выключена — ни записей, ни работы (как сейчас). `list 100k a11y` тихий commit — 0.
- `AccessibilityProps` остаётся `Equatable, Sendable`: обработчики живут в реестре `ElementStore`, в props — только id и строки.
- Команды `TEST`, `TEST-IOS`, `DEMO`, `MAESTRO` — как в плане 14 (`docs/superpowers/plans/2026-09-26-environment-geometry.md`). `BENCH` — с `-enableCodeCoverage NO`: `xcodebuild test -scheme Blink -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES -enableCodeCoverage NO -derivedDataPath .build/dd-rel -only-testing:BlinkBenchmarks 2>&1 | grep -E " ms|allocs|quads|layers|passed|failed|error"`.
- Коммиты: `git commit -m "<type>: <what>" -m "Co-Authored-By: <модель исполнителя> <noreply@anthropic.com>"`; с падающим тестом не коммитить.
- Стиль: doc-комментарии по-русски; осознанные потолки — `ponytail:` с апгрейд-путём; индексные `while`-циклы на горячих путях; `@State` в тестах — `private`; `rm`/`cp` — `/bin/rm`, `/bin/cp`; SourceKit устаревает — верить `xcodebuild`.

## Решения по спеку (зафиксировано до исполнения)

1. **Идентификатор.**
   - `.accessibilityIdentifier(_ id: String)` → `AccessibilityProps.identifier` → `UIAccessibilityElement.accessibilityIdentifier`.
   - При слиянии частей берётся первый непустой: владелец, затем части.
2. **Адресная активация.**
   - `AccessibilityItem.target: UInt32` — hitID цели тапа, если элементом ноду сделала tap-цель (в том числе цель, слившая части), иначе 0.
   - `accessibilityActivate` шлёт `.tap` этой цели через `scene.dispatch` с точкой в центре элемента.
   - При 0 — прежний тап в центре через hit-test.
   - Цель под `.allowsHitTesting(false)` не пишется (как в плане 14).
3. **Пользовательские действия и escape.**
   - `.accessibilityAction(named name: String, _ handler: @UIActor () -> Void)` — по вызову на действие.
   - `.accessibilityAction(.escape, _ handler:)` и `.accessibilityAction(.magicTap, _:)` — `AccessibilityActionKind { named(String), escape, magicTap }`.
   - Обработчики — в `AccessibilityActionBox` (`ElementBox`) с id из `ElementStore.register`, как у жестов. Id, имя и вид лежат в `AccessibilityProps.actions: [AccessibilityActionRef]`.
   - Host строит:
     - `UIAccessibilityCustomAction(name:) { dispatch }` для `named`;
     - `accessibilityPerformEscape` / `accessibilityPerformMagicTap` на элементе. Если у элемента нет своего escape — ближайший предок с escape (по `owner`/диапазонам `end`). Если нет и у предков — false.
   - Событие — `GestureEvent(kind: .accessibilityAction, target: id)`.
4. **Ссылки текста** (план 15). Текст со ссылками, у которого есть `.onLinkTap`, даёт элементу-владельцу действия «Ссылка: <цель>» по одному на ссылку. Имя — строка ссылки, у `blink://user/…` — упоминание. Действие шлёт `.tap` id ссылки. Ротор ссылок — ponytail.
5. **Модальность.**
   - `.accessibilityAddTraits(.isModal)` (новый трейт) на ноде-оверлее.
   - `AccessibilityItem.end` — индекс записи сразу за поддеревом, выставляется в `SnapshotBuilder` (вводится в Task 2: им же ищется escape у предка).
   - Если в кадре есть модальные записи, host отдаёт VoiceOver только поддерево последней: записи `[m, m.end)`, скроллы и острова внутри.
   - Смена модальности → `.screenChanged`, фокус на первый элемент модального поддерева.
6. **Объявления.**
   - Как в SwiftUI: `AccessibilityNotification.Announcement(_ text: String).post()` — nonisolated, с прыжком на main, где зовётся `UIAccessibility.post(notification: .announcement, argument: text)`.
   - Только когда VoiceOver включён; на macOS — no-op.
   - Объявление глобально: UIKit не привязывает его к окну, поэтому ни сцены, ни окружения не нужно.
   - Решение контроллера перед исполнением: в черновике были `Scene.announce` и `@Environment(\.announce)` «по образцу openURL», но публичного `openURL` в Blink нет — YAGNI.
7. **Демо.**
   - Пузырь: действия «Ответить», «Нравится»/«Убрать реакцию», «Меню»; ссылки как действия.
   - Меню-оверлей: `.isModal` и escape — закрыть.
   - Просмотр фото: `.isModal` и escape.
   - Входящее сообщение — объявление «Новое сообщение: <текст>», если VoiceOver включён.
   - `accessibilityIdentifier` на поле, кнопках отправки и записи, «Вниз», фото.
   - Медиа плана 17:
     - GIF-сообщение — `.accessibilityLabel("GIF")` и трейт `.image`;
     - кружок-видео — подпись «Видеосообщение», value «Воспроизводится»/«Пауза»; активация — его tap-цель (play/pause) по адресной активации;
     - кольца сторис и загрузки — декоративные фигуры: элементов не дают (фигура без подписи и без цели не пишется — проверить тестом в Task 1).
   - Maestro-флоу `chat-a11y.yaml`: по идентификаторам. Maestro видит `accessibilityIdentifier` как `id`.

## Отложено (не в этом плане)

- Ротор ссылок и заголовков.
- Adjustable-элементы (слайдеры).
- Озвучивание прогресса записи голоса.
- `accessibilityCustomContent`.
- Порядок чтения по `sortPriority`.
- Голосовое управление (Voice Control) сверх подписей.
- Switch Control сверх действий.

## File Structure

```
Sources/Blink/Tree/Accessibility.swift        (modify) identifier, actions, isModal, target, end, links, resolve
Sources/Blink/Tree/FrameSnapshot.swift        (modify) accessibility(): target, end, ссылки, действия
Sources/Blink/View/AccessibilityModifiers.swift (modify) accessibilityIdentifier, accessibilityAction, isModal
Sources/Blink/View/AccessibilityActions.swift (create) AccessibilityActionBox, AccessibilityActionKind, AccessibilityActionRef
Sources/Blink/View/ElementStore.swift         (modify) реестр действий (или общий с жестами)
Sources/Blink/View/Gestures.swift             (modify) GestureEvent.Kind.accessibilityAction
Sources/Blink/View/AccessibilityNotification.swift (create) AccessibilityNotification.Announcement
Sources/Blink/Tree/Scene.swift                (modify) dispatch действий
Sources/Blink/Render/HostAccessibility.swift  (modify) identifier, customActions, escape/magicTap, адресная активация, модальный фильтр
Tests/BlinkTests/ AccessibilityActionTests, AccessibilityModalTests (create); HostAccessibilityTests (modify)
Demo/Sources/ChatDemo.swift (modify); Demo/Maestro/chat-a11y.yaml (create)
docs/superpowers/specs/2026-09-18-blink-architecture-design.md (modify) §11
```

---

### Task 1: Идентификатор, адресная активация, объявления

- **Interfaces:**
  - `AccessibilityProps.identifier: String`;
  - `View.accessibilityIdentifier(_:)`;
  - `AccessibilityItem.target: UInt32`;
  - `BlinkAccessibilityElement.accessibilityActivate` по target;
  - `AccessibilityNotification.Announcement(_:).post()`.
- **Tests:**
  - macOS: запись несёт identifier;
  - `target` у tap-цели равен её hitID;
  - у элемента без цели `target` 0;
  - под `allowsHitTesting(false)` — 0.
  - macOS: `Circle().trim(…).stroke(…)`, `AnimatedImage`, `VideoLayer` без подписи и цели записей не дают; с `.accessibilityLabel` — элемент.
  - iOS: `accessibilityIdentifier` у элемента host'а.
  - iOS: активация элемента, чья цель перекрыта сверху другой целью (сценарий из ревью плана 14: двойной тап по пузырю, центр которого на чужой цели), зовёт свою цель.
  - iOS: `Announcement.post()` постит объявление — наблюдателем `UIAccessibility.announcementDidFinishNotification` это не проверить в тесте, поэтому проверить вызов через тестовый хук (решение исполнителя).
- **Commit:** `feat: accessibilityIdentifier, адресная активация VoiceOver, объявления`.

### Task 2: Пользовательские действия, escape, magic tap, ссылки

- **Interfaces:**
  - `AccessibilityActionKind`, `AccessibilityActionRef`, `View.accessibilityAction(named:_:)`, `View.accessibilityAction(_ kind:_:)`;
  - `GestureEvent.Kind.accessibilityAction`;
  - `AccessibilityItem.end` — индекс записи сразу за поддеревом: нужен поиску escape у предка здесь и модальному фильтру в Task 3 (перенесён из Task 3 решением контроллера перед исполнением);
  - действия ссылок у владельца текста.
- **Tests:**
  - macOS: `end` покрывает поддерево (точные значения);
  - macOS: запись несёт действия в порядке объявления; обработчик зовётся событием по id;
  - macOS: смена или удаление снимает регистрацию, без утечки в реестре;
  - macOS: текст со ссылками и `.onLinkTap` даёт действия «Ссылка: …»;
  - iOS: `accessibilityCustomActions` у элемента — имена, вызов действия доходит до обработчика;
  - iOS: `accessibilityPerformEscape` у элемента внутри оверлея с `.escape` зовёт его; вне — false.
- **Commit:** `feat: пользовательские действия accessibility, escape и magic tap, ссылки текста как действия`.

### Task 3: Модальность

- **Interfaces:** `AccessibilityTraits.isModal`, модальный фильтр host'а; потребляет `AccessibilityItem.end` из Task 2.
- **Tests:**
  - iOS: с модальным оверлеем `hostElements` и `accessibilityElements` скроллов содержат только поддерево модального, лента под ним недоступна;
  - iOS: снятие модальности возвращает всё;
  - iOS: смена постит `.screenChanged`.
- **Commit:** `feat: модальные оверлеи для VoiceOver`.

### Task 4: Демо, Maestro, спек

- **Демо** — по решению 7.
- **Maestro** `chat-a11y.yaml` — по `id`:
  - поле: ввод, отправка;
  - «Вниз»;
  - открытие и закрытие фото.

  Прогнать вместе с `chat`, `list-a11y` и `form-a11y`.
- **Спек §11:** идентификаторы, действия, escape, ссылки, модальность, объявления, адресная активация.
- **Commit:** `feat: демо-чат для VoiceOver — действия пузырей, модальное меню и просмотр, объявления, идентификаторы; спек §11`.
