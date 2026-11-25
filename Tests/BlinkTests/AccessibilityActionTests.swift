import Testing
import Foundation
@testable import Blink

@UIActor private final class Log {
  var calls: [String] = []
  nonisolated init() {}
}

private typealias Item = FrameSnapshot.AccessibilityItem

@UIActor private func scene<V: View>(_ v: V) -> Scene {
  let s = Scene(viewport: SIMD2(200, 400))
  s.enableAccessibility()
  s.setContent(v)
  s.commit()
  return s
}

@UIActor private func resolved(_ s: Scene) -> [Item] { Item.resolve(s.source.snapshot.accessibility) }

@UIActor private func fire(_ s: Scene, _ ids: [UInt32], kind: GestureEvent.Kind = .accessibilityAction) {
  for id in ids { s.handle(GestureEvent(kind: kind, target: id, location: .zero)) }
}

/// `end` (решения 3, 5 плана 18): индекс записи сразу за поддеревом — у элемента за его частями, у контейнера действий
/// и скролла — за записями внутри, у листа — следующий. Контейнер в ответ `resolve` не попадает.
@Test @UIActor func endCoversTheSubtree() {
  let s = scene(VStack {
    Text("top")
    VStack {
      Rectangle(fill: .white).frame(width: 40, height: 20).onTapGesture {}.accessibilityLabel("close")
      ScrollView { Text("row") }.frame(height: 40)
    }.accessibilityAction(.escape) {}
    HStack { Text("a"); Text("b") }.accessibilityElement()
  })
  let a = s.source.snapshot.accessibility
  #expect(a.map(\.kind) == [.element, .container, .element, .part, .scroll, .element, .element, .part, .part])
  #expect(a.map(\.end) == [1, 6, 4, 4, 6, 6, 9, 8, 9])
  #expect(resolved(s).map(\.kind) == [.element, .element, .scroll, .element, .element])
  // Наследование — по диапазонам записей, сквозь границу скролла (M1 ревью задачи 2): «row» — в контенте скролла.
  #expect(resolved(s).map { $0.props.actions.map(\.kind) } == [[], [.escape], [], [.escape], []])
}

/// Действия (решение 3 плана 18): в записи — в порядке объявления, у цепочки — одна нода; обработчик зовётся событием
/// `.accessibilityAction` по id, тапом по тому же id — нет. Модификатор после действия обработчики не теряет.
@Test @UIActor func actionsKeepDeclarationOrderAndFireByID() {
  let log = Log()
  let s = scene(VStack {
    Text("msg").accessibilityAction(named: "Ответить") { log.calls.append("reply") }
      .accessibilityAction(named: "Меню") { log.calls.append("menu") }
      .accessibilityAction(.magicTap) { log.calls.append("magic") }
    Text("x").accessibilityAction(named: "Удалить") { log.calls.append("delete") }.accessibilityLabel("Черновик")
  })
  let r = resolved(s)
  #expect(r.map(\.props.label) == ["msg", "Черновик"])
  #expect(r[0].props.actions.map(\.kind) == [.named("Ответить"), .named("Меню"), .magicTap])
  #expect(r[1].props.actions.map(\.kind) == [.named("Удалить")])
  let ids = r.flatMap { $0.props.actions.map(\.id) }
  #expect(Set(ids).count == 4 && !ids.contains(0))
  fire(s, ids.reversed())
  #expect(log.calls == ["delete", "magic", "menu", "reply"])
  fire(s, ids, kind: .tap)
  #expect(log.calls.count == 4)
}

/// Escape и magic tap (решение 3 плана 18): модификатор только с ними — не элемент, а контейнер: элементы внутри
/// берут ближайшее от предков, своё побеждает; внутри элемента — владельцу.
@Test @UIActor func escapeAndMagicTapReachElementsBelowAndOwnWins() {
  let log = Log()
  let s = scene(VStack {
    VStack {
      Text("inside")
      Text("own").accessibilityAction(.escape) { log.calls.append("own") }.accessibilityLabel("own")
      HStack { Text("p").accessibilityAction(.escape) { log.calls.append("part") } }.accessibilityLabel("row")
      VStack { Text("deep") }.accessibilityAction(.magicTap) { log.calls.append("magic") }
    }.accessibilityAction(.escape) { log.calls.append("outer") }
    Text("outside")
  })
  let r = resolved(s)
  #expect(r.map(\.props.label) == ["inside", "own", "row", "deep", "outside"])
  #expect(r.map { $0.props.actions.map(\.kind) } == [[.escape], [.escape], [.escape], [.escape, .magicTap], []])
  fire(s, r.flatMap { $0.props.actions.map(\.id) })
  #expect(log.calls == ["outer", "own", "part", "outer", "magic"])
}

/// escape и magic tap цепочкой на одной ноде (M2 ревью задачи 2): нода остаётся контейнером, оба действия — у
/// элементов внутри.
@Test @UIActor func escapeAndMagicTapChainedOnOneNodeStayAContainer() {
  let log = Log()
  let s = scene(VStack { Text("a"); Text("b") }
    .accessibilityAction(.escape) { log.calls.append("escape") }.accessibilityAction(.magicTap) { log.calls.append("magic") })
  #expect(s.source.snapshot.accessibility.map(\.kind) == [.container, .element, .element])
  let r = resolved(s)
  #expect(r.map(\.props.label) == ["a", "b"])
  #expect(r.map { $0.props.actions.map(\.kind) } == [[.escape, .magicTap], [.escape, .magicTap]])
  fire(s, r[1].props.actions.map(\.id))
  #expect(log.calls == ["escape", "magic"])
}

private struct Actions: View {
  /// 0 — без модификатора, 1 — одно действие, 2 — два, 3 — та же нода без действий.
  let mode: Int
  let tag: String
  let log: Log
  var body: some View {
    if mode == 0 {
      Text("x")
    } else {
      mode == 2 ? Text("x").accessibilityAction(named: "a") { log.calls.append("a" + tag) }
                    .accessibilityAction(named: "b") { log.calls.append("b" + tag) }
        : mode == 1 ? Text("x").accessibilityAction(named: "a") { log.calls.append("a" + tag) }
        : Text("x").accessibilityLabel("x")
    }
  }
}

/// Смена и удаление действий (решение 3 плана 18): лишние цели снимаются с реестра, новые обработчики заменяют
/// прежние под тем же id; модификатор без действий и удалённый элемент в реестре ничего не оставляют.
@Test @UIActor func changingOrRemovingActionsUnregistersThem() {
  let log = Log()
  let s = scene(Actions(mode: 2, tag: "1", log: log))
  let two = resolved(s)[0].props.actions.map(\.id)
  #expect(s.elements.gestures.count == 2 && two.count == 2)
  s.setContent(Actions(mode: 1, tag: "2", log: log)); s.commit()
  #expect(s.elements.gestures.count == 1 && resolved(s)[0].props.actions.map(\.id) == [two[0]])
  fire(s, two)
  #expect(log.calls == ["a2"])                                               // b снят, a — новый обработчик
  s.setContent(Actions(mode: 3, tag: "3", log: log)); s.commit()
  #expect(s.elements.gestures.isEmpty && resolved(s)[0].props.actions.isEmpty)
  s.setContent(Actions(mode: 2, tag: "4", log: log)); s.commit()
  #expect(s.elements.gestures.count == 2)
  s.setContent(Actions(mode: 0, tag: "5", log: log)); s.commit()
  #expect(s.elements.gestures.isEmpty)
}

/// Ссылки текста (решение 4 плана 18): при `.onLinkTap` — действия владельца «Ссылка: <видимый текст>» в порядке
/// целей (соседние спаны одной ссылки — одно имя), `.tap` по id ссылки открывает её. Подпись владельца ссылки не
/// гасит; без обработчика и под `.allowsHitTesting(false)` действий нет.
@Test @UIActor func linkedTextGivesLinkActionsWhileItHasAHandler() {
  let log = Log()
  let text = Text("см. ") + (Text("жир").bold() + Text("ный")).link("https://example.com") + Text(" и ")
    + Text("@Иван").link("blink://user/Иван")
  let s = scene(VStack { text.onLinkTap { log.calls.append($0) } })
  var r = resolved(s)
  #expect(r.count == 1 && r[0].links.map(\.kind) == [.named("Ссылка: жирный"), .named("Ссылка: @Иван")])
  fire(s, r[0].links.map(\.id).reversed(), kind: .tap)
  #expect(log.calls == ["blink://user/Иван", "https://example.com"])
  s.setContent(VStack { text.accessibilityLabel("Пузырь").onLinkTap { _ in } }); s.commit()
  r = resolved(s)
  #expect(r.map(\.props.label) == ["Пузырь"] && r[0].links.count == 2)
  s.setContent(VStack { text.onLinkTap { _ in }.allowsHitTesting(false) }); s.commit()
  #expect(resolved(s).map(\.links.count) == [0])
  s.setContent(VStack { text }); s.commit()
  #expect(resolved(s).map(\.links.count) == [0])
}

@Test @UIActor func typedLinkUsesTheEnvironmentRouteAndDisabledLinksStayInactive() throws {
  let destination = try #require(URL(string: "https://example.com/link"))
  let log = Log()
  let s = scene(VStack {
    Link("Open", destination: destination)
    Link(destination: destination) { Text("Disabled") }.disabled(true)
    Text("Inline").link("https://example.com/article")
    Text("Raw").link("member:42").onLinkTap { log.calls.append($0) }
  }.environment(\.openURL, OpenURLAction { url in
    log.calls.append(url.absoluteString)
    return .handled
  }))

  let items = resolved(s)
  let link = try #require(items.first { $0.props.label == "Open" })
  let disabled = try #require(items.first { $0.props.label == "Disabled" })
  let inline = try #require(items.first { $0.props.label == "Inline" }?.links.first)
  let raw = try #require(items.first { $0.props.label == "Raw" }?.links.first)
  #expect(link.props.traits.contains(.link) && !link.props.traits.contains(.button))
  #expect(disabled.props.traits.contains([.link, .notEnabled]))
  fire(s, [link.target, disabled.target, inline.id, raw.id], kind: .tap)
  #expect(log.calls == [destination.absoluteString, "https://example.com/article", "member:42"])
}

/// Ссылка, срезанная усечением по maxLines (I1 ревью задачи 2), — не действие: пальцу её не нажать, hit-op'а у неё
/// нет. Без усечения — обе.
@Test @UIActor func aLinkCutByLineLimitIsNotAnAction() {
  let text = Text("см. ") + Text("первая").link("a") + Text(" и ещё много слов, которые в одну строку не влезут, ")
    + Text("вторая").link("b")
  let s = scene(VStack { text.lineLimit(1).onLinkTap { _ in } })
  #expect(Set(s.source.snapshot.hits.map(\.id)).count == 1)
  #expect(resolved(s).map { $0.links.map(\.kind) } == [[.named("Ссылка: первая")]])
  s.setContent(VStack { text.onLinkTap { _ in } }); s.commit()
  #expect(Set(s.source.snapshot.hits.map(\.id)).count == 2)
  #expect(resolved(s).map { $0.links.map(\.kind) } == [[.named("Ссылка: первая"), .named("Ссылка: вторая")]])
}
