#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@UIActor private final class TapLog {
  var count = 0
  nonisolated init() {}
}

private struct Panel: View {
  let taps: TapLog
  var body: some View {
    VStack {
      Text("Title").accessibilityAddTraits(.header)
      Rectangle(fill: .white).frame(width: 60, height: 30).onTapGesture { taps.count += 1 }.accessibilityLabel("Go")
        .accessibilityIdentifier("go")
      ScrollView { ForEach(0..<30) { i in Text("row \(i)").frame(height: 20) } }.frame(height: 40)
    }
  }
}

@MainActor
@Test func hostExposesSceneElementsAfterTheFirstQuery() async throws {
  let taps = TapLog()
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Panel(taps: taps)) }
  defer { loop.stop() }
  #expect(view.accessibilityElements?.isEmpty == true)                  // первый запрос включает сборку…
  #expect(scene.isAccessibilityEnabled)
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 3 })   // …и после commit'а элементы есть
  let els = view.accessibilityElements ?? []
  let title = try #require(els[0] as? UIAccessibilityElement)
  #expect(title.accessibilityLabel == "Title" && title.accessibilityTraits == .header)
  let go = try #require(els[1] as? UIAccessibilityElement)
  #expect(go.accessibilityLabel == "Go" && go.accessibilityTraits == .button)
  #expect(go.accessibilityIdentifier == "go")
  #expect(go.accessibilityFrameInContainerSpace.size == CGSize(width: 60, height: 30))
  let sv = try #require(els[2] as? BlinkScrollView)
  let rows = sv.accessibilityElements ?? []
  #expect(rows.count >= 2 && (rows[0] as? UIAccessibilityElement)?.accessibilityLabel == "row 0")
  let second = try #require((rows[1] as? UIAccessibilityElement)?.accessibilityFrameInContainerSpace)
  #expect(second.minY >= 20 && second.minY < 40)                       // координаты контента скролла
  #expect(go.accessibilityActivate())                                  // двойной тап VoiceOver — тап сцены
  #expect(await eventually { taps.count == 1 })
}

@MainActor
@Test func elementObjectsSurviveRebuilds() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Text("One")) }
  defer { loop.stop() }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { (view.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "One" })
  let first = view.accessibilityElements?.first as AnyObject?
  await Task { @UIActor in scene.setContent(Text("Two")) }.value
  #expect(await eventuallyOnMain { (view.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "Two" })
  #expect(view.accessibilityElements?.first as AnyObject? === first)   // тот же объект: фокус VoiceOver не прыгает
}

@MainActor
@Test func adjustableControlDispatchesUIKitIncrementAndDecrement() async throws {
  let changes = TapLog()
  let (view, scene, loop) = try await host {
    $0.setContent(Text("Page")
      .accessibilityValue("2 of 4")
      .accessibilityAdjustableAction { changes.count += $0 == .increment ? 1 : -1 })
  }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  _ = view.accessibilityElements
  try #require(await eventuallyOnMain { (view.accessibilityElements?.first as? UIAccessibilityElement) != nil })
  let element = try #require(view.accessibilityElements?.first as? UIAccessibilityElement)
  #expect(element.accessibilityTraits.contains(.adjustable))
  #expect(element.accessibilityValue == "2 of 4")

  element.accessibilityIncrement()
  #expect(await eventually { changes.count == 1 })
  element.accessibilityDecrement()
  #expect(await eventually { changes.count == 0 })
}

/// Пузырь, центр которого закрыт чужой целью (сценарий ревью плана 14): тап в центре ушёл бы верхней цели.
private struct Covered: View {
  let bubble: TapLog
  let cover: TapLog
  var body: some View {
    ZStack {
      Rectangle(fill: .white).frame(width: 80, height: 40).onTapGesture { bubble.count += 1 }.accessibilityLabel("Bubble")
      Rectangle(fill: .black).frame(width: 20, height: 20).onTapGesture { cover.count += 1 }.accessibilityLabel("Link")
    }
  }
}

/// Адресная активация (решение 2 плана 18): двойной тап VoiceOver по элементу зовёт его цель, а не верхнюю в центре.
@MainActor
@Test func activationCallsTheElementsOwnTargetUnderACover() async throws {
  let bubble = TapLog(), cover = TapLog()
  let (view, scene, loop) = try await host(size: SIMD2(100, 100)) { $0.setContent(Covered(bubble: bubble, cover: cover)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }                 // host держит сцену weak
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 2 })
  let els = try #require(view.accessibilityElements as? [UIAccessibilityElement])
  #expect(els.map(\.accessibilityLabel) == ["Bubble", "Link"])
  #expect(els[0].accessibilityActivate())
  #expect(await eventually { bubble.count == 1 })
  #expect(els[1].accessibilityActivate())
  #expect(await eventually { cover.count == 1 && bubble.count == 1 })
}

/// Цель элемента исчезла после пересборки зеркала (I1 ревью задачи 1): активация не сообщает успех по устаревшей цели —
/// сверяется с последним snapshot'ом и уходит в тап по центру, где цели нет.
@MainActor
@Test func activationOfAVanishedTargetReportsFailure() async throws {
  let taps = TapLog()
  let (view, scene, loop) = try await host(size: SIMD2(100, 100)) {
    $0.setContent(Rectangle(fill: .white).frame(width: 60, height: 30).onTapGesture { taps.count += 1 }
      .accessibilityLabel("Go"))
  }
  defer { loop.stop() }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 1 })
  let go = try #require(view.accessibilityElements?.first as? UIAccessibilityElement)
  await Task { @UIActor in scene.setContent(Rectangle(fill: .white).frame(width: 60, height: 30)) }.value
  #expect(await eventuallyOnMain { scene.source.snapshot.hits.isEmpty })
  #expect(!go.accessibilityActivate())
  try await Task.sleep(for: .milliseconds(50))
  #expect(await Task { @UIActor in taps.count }.value == 0)
}

@UIActor private final class Calls {
  var log: [String] = []
  nonisolated init() {}
}

/// Пузырь: своё действие и ссылка текста под `.onLinkTap` (решения 3, 4 плана 18).
private struct Bubble: View {
  let calls: Calls
  var body: some View {
    (Text("привет ") + Text("сайт").link("https://example.com")).onLinkTap { calls.log.append($0) }
      .accessibilityAction(named: "Ответить") { calls.log.append("reply") }
  }
}

/// Пользовательские действия (решения 3, 4 плана 18): имена — в порядке объявления, затем ссылки; вызов доходит до
/// обработчика на UIActor.
@MainActor
@Test func customActionsReachTheirHandlers() async throws {
  let calls = Calls()
  let (view, scene, loop) = try await host(size: SIMD2(200, 100)) { $0.setContent(Bubble(calls: calls)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 1 })
  let bubble = try #require(view.accessibilityElements?.first as? UIAccessibilityElement)
  let actions = try #require(bubble.accessibilityCustomActions)
  #expect(actions.map(\.name) == ["Ответить", "Ссылка: сайт"])
  #expect(actions[0].actionHandler?(actions[0]) == true)
  #expect(await eventually { calls.log == ["reply"] })
  #expect(actions[1].actionHandler?(actions[1]) == true)
  #expect(await eventually { calls.log == ["reply", "https://example.com"] })
}

/// Меню-оверлей с `.escape` и magic tap у корня (решение 3 плана 18): escape элемента внутри оверлея зовёт его, снаружи
/// — false; magic tap — у всех.
private struct Overlay: View {
  let calls: Calls
  var body: some View {
    VStack {
      Text("Лента")
      VStack {
        Text("Меню")
        Rectangle(fill: .white).frame(width: 60, height: 30).onTapGesture {}.accessibilityLabel("Закрыть")
      }.accessibilityAction(.escape) { calls.log.append("escape") }
    }.accessibilityAction(.magicTap) { calls.log.append("magic") }
  }
}

@MainActor
@Test func escapeReachesTheNearestOverlayAndMagicTapTheRoot() async throws {
  let calls = Calls()
  let (view, scene, loop) = try await host(size: SIMD2(200, 200)) { $0.setContent(Overlay(calls: calls)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 3 })
  let els = try #require(view.accessibilityElements as? [UIAccessibilityElement])
  #expect(els.map(\.accessibilityLabel) == ["Лента", "Меню", "Закрыть"])
  #expect(!els[0].accessibilityPerformEscape())
  #expect(els[1].accessibilityPerformEscape() && els[2].accessibilityPerformEscape())
  #expect(await eventually { calls.log == ["escape", "escape"] })
  #expect(els[0].accessibilityPerformMagicTap())
  #expect(await eventually { calls.log == ["escape", "escape", "magic"] })
}

@MainActor private final class Spoken {
  var texts: [String] = []
}

/// `AccessibilityNotification.willPost` — `@MainActor static var`, общий на весь процесс (I1 ревью задачи 3, тот же
/// класс гонки, что был у `willPostScreenChanged` до его переноса на host). Тесты Swift Testing по умолчанию идут
/// параллельно, и второй тест на тот же хук (план 18 добавляет объявление входящих сообщений в задаче 4) подслушал
/// бы посты этого. У объявления нет host'а — свободная функция, — так что инстанс-хук сюда не переносится; вместо
/// этого сам сьют идёт по очереди (`.serialized`, как `HostKeyboardTests`/`VideoTests`) и служит общим домом для
/// будущих тестов на `willPost`, чтобы они серилизовались друг с другом, а не гонялись с этим вслепую.
@Suite(.serialized) @MainActor struct AnnouncementTests {
  @Test func announcementHopsToMain() async {
    let spoken = Spoken()
    AccessibilityNotification.willPost = { spoken.texts.append($0) }
    defer { AccessibilityNotification.willPost = nil }
    await Task.detached { AccessibilityNotification.Announcement("Новое сообщение: hi").post() }.value
    #expect(await eventuallyOnMain { spoken.texts == ["Новое сообщение: hi"] })
  }
}

/// Меню-оверлей модальное (решение 5 плана 18): лента и её скролл под ним не видны VoiceOver; снятие модальности
/// возвращает всё.
private struct ModalDemo: View {
  var showModal: Bool
  var body: some View {
    ZStack {
      VStack {
        Text("Лента")
        ScrollView { ForEach(0..<5) { i in Text("row \(i)") } }.frame(height: 40)
      }
      if showModal {
        VStack {
          Text("Меню")
          Rectangle(fill: .white).frame(width: 60, height: 30).onTapGesture {}.accessibilityLabel("Закрыть")
        }.accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal)
      }
    }
  }
}

/// Дольше, чем `eventuallyOnMain` (до ~3 с): у снятия модального оверлея — призрак уходящего поддерева и throttle
/// пересборки (0.1 с) вместе иногда съедают больше 1 с под нагрузкой прогона всех тестов.
@MainActor private func patiently(_ cond: () -> Bool) async -> Bool {
  for _ in 0..<3 { if await eventuallyOnMain(cond) { return true } }
  return false
}

@MainActor
@Test func modalOverlayExposesOnlyItsSubtree() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(200, 200)) { $0.setContent(ModalDemo(showModal: false)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 2 })         // Лента, ScrollView
  let sv = try #require(view.accessibilityElements?.last as? BlinkScrollView)
  #expect(!(sv.accessibilityElements ?? []).isEmpty)
  await Task { @UIActor in scene.setContent(ModalDemo(showModal: true)) }.value
  #expect(await eventuallyOnMain {
    (view.accessibilityElements as? [UIAccessibilityElement])?.map(\.accessibilityLabel) == ["Меню", "Закрыть"]
  })
  #expect((sv.accessibilityElements ?? []).isEmpty)                                 // лента под оверлеем недоступна
  await Task { @UIActor in scene.setContent(ModalDemo(showModal: false)) }.value
  #expect(await patiently {                                                         // снятие модальности возвращает всё
    (view.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "Лента"
  })
  #expect(!(sv.accessibilityElements ?? []).isEmpty)
}

/// Смена модальности постит `.screenChanged` (решение 5 плана 18): аргумент — первый элемент оверлея; снятие — nil.
/// Хук — на конкретном host'е (не static): Swift Testing гоняет тесты параллельно.
@MainActor
@Test func modalChangePostsScreenChanged() async throws {
  var seen: [AnyObject?] = []
  let (view, scene, loop) = try await host(size: SIMD2(200, 200)) { $0.setContent(ModalDemo(showModal: false)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  view.willPostScreenChanged = { seen.append($0) }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 2 })
  #expect(seen.isEmpty)                                                             // без модальности — не постим
  await Task { @UIActor in scene.setContent(ModalDemo(showModal: true)) }.value
  #expect(await eventuallyOnMain { seen.count == 1 })
  #expect((seen[0] as? UIAccessibilityElement)?.accessibilityLabel == "Меню")
  await Task { @UIActor in scene.setContent(ModalDemo(showModal: false)) }.value
  #expect(await patiently { seen.count == 2 })
  #expect(seen.count == 2 && seen[1] == nil)
}

/// Модальный в контенте скролла (C1 ревью задачи 3): без цепочки предков (`resolve(_:in:)`) сам скролл выпал бы из
/// `hostElements`, и VoiceOver не дошёл бы до правильно отфильтрованного содержимого внутри него.
private struct ScrollModalDemo: View {
  var showModal: Bool
  var body: some View {
    ScrollView {
      VStack {
        Text("row")
        if showModal {
          VStack { Text("Меню") }.accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal)
        }
      }
    }
  }
}

@MainActor
@Test func modalInsideAScrollIsReachableThroughItsScrollMirror() async throws {
  var seen: [AnyObject?] = []
  let (view, scene, loop) = try await host(size: SIMD2(200, 200)) { $0.setContent(ScrollModalDemo(showModal: false)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  view.willPostScreenChanged = { seen.append($0) }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 1 })
  let sv = try #require(view.accessibilityElements?.first as? BlinkScrollView)
  #expect((sv.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel == "row")
  await Task { @UIActor in scene.setContent(ScrollModalDemo(showModal: true)) }.value
  #expect(await eventuallyOnMain {
    (view.accessibilityElements?.first as? BlinkScrollView) === sv &&              // тот же скролл — путь вниз жив
    (sv.accessibilityElements as? [UIAccessibilityElement])?.map(\.accessibilityLabel) == ["Меню"]   // "row" — снаружи диапазона
  })
  #expect(view.accessibilityElements?.count == 1)
  // F3 финального ревью: фокус — на первый элемент модального, не на скролл-предок из цепочки.
  #expect(seen.count == 1 && (seen.first as? UIAccessibilityElement)?.accessibilityLabel == "Меню")
}

/// Модальный, первый ребёнок которого — скролл (F3 финального ревью, как пейджер просмотра фото): `.screenChanged`
/// ведёт на первый элемент поддерева — внутри скролла, — а не на сам `UIScrollView`.
private struct ModalScrollFirstDemo: View {
  var showModal: Bool
  var body: some View {
    ZStack {
      Text("Лента")
      if showModal {
        VStack {
          ScrollView { Text("стр 1") }.frame(height: 40)
          Text("Закрыть")
        }.accessibilityAddTraits(.isModal)
      }
    }
  }
}

@MainActor
@Test func modalWhoseFirstChildIsAScrollFocusesItsFirstElement() async throws {
  var seen: [AnyObject?] = []
  let (view, scene, loop) = try await host(size: SIMD2(200, 200)) { $0.setContent(ModalScrollFirstDemo(showModal: false)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  view.willPostScreenChanged = { seen.append($0) }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 1 })
  await Task { @UIActor in scene.setContent(ModalScrollFirstDemo(showModal: true)) }.value
  #expect(await eventuallyOnMain { seen.count == 1 })
  #expect((seen.first as? UIAccessibilityElement)?.accessibilityLabel == "стр 1")
}

/// Фото под меню (F2 финального ревью): цель тапа жива, но накрыта модальным.
private struct CoveredByModalDemo: View {
  var showModal: Bool
  let taps: TapLog
  let calls: Calls
  var body: some View {
    ZStack {
      Rectangle(fill: .white).frame(width: 60, height: 30).onTapGesture { taps.count += 1 }.accessibilityLabel("Фото")
        .accessibilityAction(named: "Нравится") { calls.log.append("like") }
      if showModal { VStack { Text("Меню") }.accessibilityAddTraits(.isModal) }
    }
  }
}

/// Элемент, выпавший из зеркала (F2 финального ревью: под модальным, как и снятый или ушедший за экран), разоружён:
/// VoiceOver ещё держит объект, но ни активация, ни действия не доходят до накрытой цели.
@MainActor
@Test func elementDroppedUnderAModalIsDisarmed() async throws {
  let taps = TapLog(), calls = Calls()
  let (view, scene, loop) = try await host(size: SIMD2(200, 200)) {
    $0.setContent(CoveredByModalDemo(showModal: false, taps: taps, calls: calls))
  }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 1 })
  let photo = try #require(view.accessibilityElements?.first as? UIAccessibilityElement)
  let like = try #require(photo.accessibilityCustomActions?.first)
  await Task { @UIActor in scene.setContent(CoveredByModalDemo(showModal: true, taps: taps, calls: calls)) }.value
  #expect(await eventuallyOnMain {
    (view.accessibilityElements as? [UIAccessibilityElement])?.map(\.accessibilityLabel) == ["Меню"]
  })
  #expect(!photo.accessibilityActivate())
  #expect(like.actionHandler?(like) == false)
  try await Task.sleep(for: .milliseconds(50))
  #expect(await Task { @UIActor in taps.count == 0 && calls.log.isEmpty }.value)
}

/// Остров-заглушка на реальном UIView (M1 ревью задачи 3): чтобы проверить, что host убирает его из зеркала, а не
/// только из вычислений `resolve` (то уже покрыто `modalRangeHidesIslandsAndScrollsOutsideIt` на чистом уровне).
private struct DemoIsland: _Island {
  @MainActor func _makeView() -> AnyObject { UIView() }
  @MainActor func _updateView(_ view: AnyObject) {}
}

private struct ModalWithIslandDemo: View {
  var showModal: Bool
  var body: some View {
    ZStack {
      VStack {
        Text("Лента")
        DemoIsland().frame(width: 20, height: 20)
      }
      if showModal {
        VStack { Text("Меню") }.accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal)
      }
    }
  }
}

/// Остров вне модального скрыт от VoiceOver, пока оверлей открыт, и возвращается тем же объектом после снятия (M1
/// ревью задачи 3) — тот же диапазонный механизм, что у скролла в `modalOverlayExposesOnlyItsSubtree`.
@MainActor
@Test func modalOverlayHidesIslandsOutsideItAndRestoresThem() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(200, 200)) { $0.setContent(ModalWithIslandDemo(showModal: false)) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 2 })        // Лента, остров
  let island = try #require(view.islandViews.values.first?.view)
  await Task { @UIActor in scene.setContent(ModalWithIslandDemo(showModal: true)) }.value
  #expect(await eventuallyOnMain {
    (view.accessibilityElements as? [UIAccessibilityElement])?.map(\.accessibilityLabel) == ["Меню"]
  })
  #expect(!(view.accessibilityElements ?? []).contains { ($0 as AnyObject) === island })   // остров скрыт
  await Task { @UIActor in scene.setContent(ModalWithIslandDemo(showModal: false)) }.value
  #expect(await patiently { (view.accessibilityElements ?? []).contains { ($0 as AnyObject) === island } })
  #expect(view.accessibilityElements?.count == 2)
}

/// Остров, чей UIKit-код сам ставит id (как `chat-field` в `updateUIView`).
private struct UIKitIDIsland: _Island {
  @MainActor func _makeView() -> AnyObject { UIView() }
  @MainActor func _updateView(_ view: AnyObject) { (view as? UIView)?.accessibilityIdentifier = "uikit" }
}

private struct IdentifiedContainers: View {
  var body: some View {
    VStack {
      ScrollView { Text("row") }.frame(height: 40).accessibilityIdentifier("feed")
      DemoIsland().frame(width: 20, height: 20).accessibilityIdentifier("plain")
      UIKitIDIsland().frame(width: 20, height: 20).accessibilityIdentifier("blink")
    }
  }
}

/// `.accessibilityIdentifier` на скролле и острове (F5 финального ревью): id — у `BlinkScrollView` и view острова, не
/// у строк; id, поставленный UIKit-кодом острова, побеждает.
@MainActor
@Test func identifierReachesScrollViewsAndIslandViews() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(200, 200)) { $0.setContent(IdentifiedContainers()) }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.count == 3 })
  let els = view.accessibilityElements ?? []
  let sv = try #require(els[0] as? BlinkScrollView)
  #expect(sv.accessibilityIdentifier == "feed")
  #expect((sv.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityIdentifier == nil)
  #expect((els[1] as? UIView)?.accessibilityIdentifier == "plain")
  #expect((els[2] as? UIView)?.accessibilityIdentifier == "uikit")
}
#endif
