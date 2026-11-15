import Testing
import Synchronization
import Foundation
import AVFoundation
@testable import Blink

private final class Calls: Sendable {
  private let n = Mutex(0)
  func bump() { n.withLock { $0 += 1 } }
  var count: Int { n.withLock { $0 } }
}

private struct Profile: View {
  var name: String
  var body: some View {
    VStack {
      Text("Profile").accessibilityAddTraits(.header)
      HStack { Text(name); Text("online") }.accessibilityElement()
      Text("debug").accessibilityHidden()
      Text("visible").accessibilityHidden(false)
      Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}
        .accessibilityLabel("Close").accessibilityHint("Closes profile")
    }
  }
}

@UIActor private func resolved(_ scene: Scene) -> [AccessibilityProps] {
  FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility).map(\.props)
}

@Test @UIActor func modifiersDescribeElementsOnceAccessibilityIsEnabled() {
  let scene = Scene(viewport: SIMD2(200, 400))
  scene.setContent(Profile(name: "Ann"))
  scene.commit()
  #expect(scene.source.snapshot.accessibility.isEmpty && !scene.isAccessibilityEnabled)
  scene.enableAccessibility()
  #expect(scene.isAccessibilityEnabled)
  #expect(scene.commit())                                    // дерево то же, snapshot пересобран уже с accessibility
  #expect(resolved(scene) == [
    AccessibilityProps(label: "Profile", traits: .header),
    AccessibilityProps(label: "Ann, online"),
    AccessibilityProps(label: "visible", traits: .staticText),
    AccessibilityProps(label: "Close", hint: "Closes profile", traits: .button),
  ])
  #expect(!scene.commit())                                   // включение одноразовое: тихий commit тих
  scene.setContent(Profile(name: "Bob"))
  scene.commit()
  #expect(resolved(scene)[1].label == "Bob, online")
}

@Test @UIActor func enablingAccessibilitySchedulesACommit() async {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Text("Hi"))
  scene.commit()
  scene.enableAccessibility()
  for _ in 0..<200 where scene.source.snapshot.accessibility.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
  #expect(resolved(scene) == [AccessibilityProps(label: "Hi", traits: .staticText)])
}

@Test @UIActor func mirrorObserverFiresOnEveryPublishWhileAccessibilityIsOn() {
  let scene = Scene(viewport: SIMD2(100, 100))
  let calls = Calls()
  scene.observeMirror { calls.bump() }
  scene.setContent(Text("a")); scene.commit()
  #expect(calls.count == 0)                                  // ни скроллов, ни accessibility
  scene.enableAccessibility(); scene.commit()
  #expect(calls.count == 1)
  scene.setContent(Text("b")); scene.commit()
  #expect(calls.count == 2)
  #expect(!scene.commit() && calls.count == 2)               // тихий commit наблюдателя не зовёт
}

/// Явная подпись заменяет подписи всего внутри своей ноды (решение 2 плана 7), а модификаторы подряд — одна нода:
/// порядок в цепочке итога не меняет, текст под подписью не читается ни у элемента, ни у части цели тапа.
@Test @UIActor func explicitLabelReplacesLabelsInsideAndChainedModifiersMerge() {
  func props<V: View>(_ v: V) -> [AccessibilityProps] {
    let scene = Scene(viewport: SIMD2(200, 100))
    scene.enableAccessibility()
    scene.setContent(v)
    scene.commit()
    return resolved(scene)
  }
  let chain = Text("5").accessibilityLabel("Five stars").accessibilityHint("rating")
  #expect(type(of: chain) == _AccessibilityModifier<Text>.self)                // одна нода, не вложенные
  #expect(chain.props == AccessibilityProps(label: "Five stars", hint: "rating"))
  let stars = [AccessibilityProps(label: "Five stars", hint: "rating")]
  #expect(props(Text("5").accessibilityLabel("Five stars").accessibilityHint("rating")) == stars)
  #expect(props(Text("5").accessibilityHint("rating").accessibilityLabel("Five stars")) == stars)
  #expect(props(HStack { Text("Delete") }.accessibilityLabel("Remove").onTapGesture {})
          == [AccessibilityProps(label: "Remove", traits: .button)])
  #expect(props(Text("Title").accessibilityAddTraits(.header).accessibilityAddTraits(.selected))
          == [AccessibilityProps(label: "Title", traits: [.header, .selected])])
  #expect(props(Text("x").accessibilityHidden(false).accessibilityElement())
          == [AccessibilityProps(label: "x")])                    // прозрачная нода стала элементом
  #expect(props(Text("x").accessibilityLabel("y").accessibilityHidden(false).accessibilityHidden()).isEmpty)
}

@UIActor private func items<V: View>(_ v: V) -> [FrameSnapshot.AccessibilityItem] {
  let scene = Scene(viewport: SIMD2(200, 400))
  scene.enableAccessibility()
  scene.setContent(v)
  scene.commit()
  return FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility)
}

/// Идентификатор (решение 1 плана 18): в props элемента; при слиянии — первый непустой: владелец, затем части.
/// Один `.accessibilityIdentifier` (решение C2 ревью задачи 1) элемента не создаёт: id получают элементы поддерева без
/// своего, ближайший побеждает; внутри элемента — владелец, если у него нет. С любым другим модификатором той же ноды
/// нода — элемент с этим id.
@Test @UIActor func identifierReachesTheElementAndMergesFirstNonEmpty() {
  #expect(items(Text("Send").accessibilityIdentifier("send")).map(\.props)
          == [AccessibilityProps(label: "Send", traits: .staticText, identifier: "send")])   // сам текст — элемент
  #expect(items(HStack { Text("a"); Text("b") }.accessibilityIdentifier("row")).map(\.props)
          == [AccessibilityProps(label: "a", traits: .staticText, identifier: "row"),
              AccessibilityProps(label: "b", traits: .staticText, identifier: "row")])
  let send = items(Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}.accessibilityIdentifier("send"))
  #expect(send.map(\.props) == [AccessibilityProps(traits: .button, identifier: "send")] && send[0].target != 0)
  #expect(items(Text("x").accessibilityLabel("y").accessibilityIdentifier("id")).map(\.props)
          == [AccessibilityProps(label: "y", identifier: "id")])                   // цепочка — одна нода, элемент
  #expect(items(Text("x").accessibilityIdentifier("id").accessibilityLabel("y")).map(\.props)
          == [AccessibilityProps(label: "y", identifier: "id")])
  #expect(items(HStack { Text("a"); Text("b") }.accessibilityElement().accessibilityIdentifier("row")).map(\.props)
          == [AccessibilityProps(label: "a, b", identifier: "row")])
  #expect(items(HStack { Text("a").accessibilityIdentifier("inner") }.accessibilityLabel("row")).map(\.props.identifier)
          == ["inner"])
  #expect(items(HStack { Text("a").accessibilityIdentifier("inner"); Text("b") }.accessibilityIdentifier("outer"))
            .map(\.props.identifier) == ["inner", "outer"])
}

private final class DummyView {}
private struct Probe: _Island {
  @MainActor func _makeView() -> AnyObject { DummyView() }
  @MainActor func _updateView(_ view: AnyObject) {}
}

/// id на скролле и острове (F5 финального ревью, как в SwiftUI): записи `.scroll` и `.island` его получают, а
/// наследование на них останавливается — строки скролла outer id не получают; свой id внутри — свой.
@Test @UIActor func identifierStampsScrollsAndIslandsAndStopsThere() {
  let feed = items(VStack {
    ScrollView { Text("a"); Text("b").accessibilityIdentifier("own") }.frame(height: 40)
    Probe().frame(width: 20, height: 20)
    Text("c")
  }.accessibilityIdentifier("feed"))
  #expect(feed.map(\.kind) == [.scroll, .element, .element, .island, .element])
  #expect(feed.map(\.props.identifier) == ["feed", "", "own", "feed", "feed"])
  #expect(items(ScrollView { Text("a") }.frame(height: 40).accessibilityIdentifier("s")).map(\.props.identifier)
          == ["s", ""])
}

/// Подпись поля (план 25): `.accessibilityLabel` над островом, рядом с которым в элементе ничего нет, — подпись самого
/// острова, а не элемент поверх (системный view остаётся единственным элементом поля). С частью рядом (текст без
/// своей подписи у владельца), с целью тапа или с двумя островами — элемент, как раньше.
@Test @UIActor func labelledIslandStaysTheOnlyElement() {
  let field = items(Probe().frame(width: 20, height: 20).accessibilityLabel("Comment").accessibilityIdentifier("c"))
  #expect(field.map(\.kind) == [.island] && field.map(\.props.label) == ["Comment"])
  #expect(field.map(\.props.identifier) == ["c"])
  #expect(items(HStack { Text("a"); Probe().frame(width: 20, height: 20) }.accessibilityElement()).map(\.kind)
          == [.element])
  #expect(items(Probe().frame(width: 20, height: 20).onTapGesture {}.accessibilityLabel("Tap")).map(\.kind)
          == [.element])
  #expect(items(HStack { Probe().frame(width: 20, height: 20); Probe().frame(width: 20, height: 20) }
                  .accessibilityLabel("Two")).map(\.kind) == [.element])
}

/// Адресная активация (решение 2 плана 18): target — hitID цели тапа, сделавшей ноду элементом, или цели-части, если
/// у владельца своей нет; у элемента без цели и у цели под `.allowsHitTesting(false)` — 0.
@Test @UIActor func elementsCarryTheirTapTarget() throws {
  let scene = Scene(viewport: SIMD2(200, 400))
  scene.enableAccessibility()
  scene.setContent(VStack {
    Text("plain")
    Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}
    Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}.accessibilityLabel("Labelled")
    Rectangle(fill: .white).frame(width: 40, height: 40).onTapGesture {}.accessibilityLabel("Off").allowsHitTesting(false)
  })
  scene.commit()
  let hits = scene.source.snapshot.hits.map(\.id)
  try #require(hits.count == 2)                                                    // цель под выключением — без hit-op'а
  let r = FrameSnapshot.AccessibilityItem.resolve(scene.source.snapshot.accessibility)
  #expect(r.map(\.props.label) == ["plain", "", "Labelled", "Off"])
  #expect(r.map(\.target) == [0, hits[0], hits[1], 0])
}

/// Декоративные фигуры и медиа плана 17 (решение 7 плана 18): без подписи и цели записей не дают; с подписью — элемент.
@Test @UIActor func decorativeShapesAndMediaGiveNoElements() {
  let player = AVPlayer()
  let gif = ImageSource.file(URL(fileURLWithPath: "/nonexistent/ring.gif"))
  let ring = Circle().trim(from: 0, to: 0.3).stroke(.white, lineWidth: 3).frame(width: 40, height: 40)
  let scene = Scene(viewport: SIMD2(200, 400))
  scene.enableAccessibility()
  scene.setContent(VStack {
    ring
    AnimatedImage(gif).frame(width: 40, height: 40)
    VideoLayer(player: player).frame(width: 40, height: 40)
  })
  scene.commit()
  #expect(scene.source.snapshot.accessibility.isEmpty)
  scene.setContent(VStack {
    ring.accessibilityLabel("Ring")
    AnimatedImage(gif).frame(width: 40, height: 40).accessibilityLabel("GIF")
    VideoLayer(player: player).frame(width: 40, height: 40).accessibilityLabel("Video")
  })
  scene.commit()
  #expect(resolved(scene) == ["Ring", "GIF", "Video"].map { AccessibilityProps(label: $0) })
}
