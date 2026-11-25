import Testing
import Foundation
@testable import Blink

@UIActor private final class Log { var opened: [String] = []; var held = 0; var tapped = 0 }

@UIActor private func fire(_ s: Scene, _ kind: GestureEvent.Kind, at p: SIMD2<Float>) {
  if let id = s.source.hitTest(p, mask: kind.mask) { s.handle(GestureEvent(kind: kind, target: id, location: p)) }
}
@UIActor private func hits(_ s: Scene) -> [FrameSnapshot.Op] { s.source.snapshot.ops.filter { $0.kind == .hit } }
private func mid(_ r: Rect) -> SIMD2<Float> { r.origin + r.size / 2 }

@Test @UIActor func openURLReportsHandledDiscardedAndInvalidSystemRedirects() throws {
  let destination = try #require(URL(string: "https://example.com/"))
  let relative = try #require(URL(string: "relative"))
  var results: [Bool] = []
  let handled = OpenURLAction { url in url == destination ? .handled : .discarded }
  handled(destination) { results.append($0) }
  handled(relative) { results.append($0) }
  OpenURLAction { _ in .systemAction(relative) }(destination) { results.append($0) }
  OpenURLAction()(relative) { results.append($0) }
  #expect(results == [true, false, false, false])
}

@Test @UIActor func aTypedRouteCanOverrideAnOuterRawTextLinkHandler() throws {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack {
    Text("Typed").link("https://example.com/")
      .environment(\.openURL, OpenURLAction { url in
        log.opened.append(url.absoluteString)
        return .handled
      })
  }.onLinkTap { log.opened.append("raw: " + $0) })
  s.commit()
  let hit = try #require(hits(s).first)
  fire(s, .tap, at: mid(hit.frame))
  #expect(log.opened == ["https://example.com/"])
}

@Test @UIActor func tappingALinkOpensItsTargetAndTappingBesideItDoesNot() {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    (Text("см. ") + Text("сайт").link("https://example.com")).onLinkTap { log.opened.append($0) }
    Spacer()
  })
  s.commit()
  let hit = s.source.snapshot.ops.first { $0.kind == .hit }!
  fire(s, .tap, at: hit.frame.origin + hit.frame.size / 2)
  fire(s, .tap, at: SIMD2(2, hit.frame.origin.y + 2))            // «см.» — мимо ссылки
  #expect(log.opened == ["https://example.com"])
}

@Test @UIActor func longPressOnALinkReachesTheBubble() {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    (Text("см. ") + Text("сайт").link("https://example.com")).padding(8).onLongPressGesture { log.held += 1 }
      .onLinkTap { _ in }
    Spacer()
  })
  s.commit()
  #expect(hits(s).count == 2)                                       // пузырь и ссылка
  let link = s.source.snapshot.ops.last { $0.kind == .hit }!
  fire(s, .longPress, at: link.frame.origin + link.frame.size / 2)
  #expect(log.held == 1)
}

@Test @UIActor func changingTheLinksReregistersAndRemovingFreesThem() {
  struct V: View {
    let on: Bool
    var body: some View { (on ? Text("x").link("a") + Text("y").link("b") : Text("xy")).onLinkTap { _ in } }
  }
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(V(on: true)); s.commit()
  #expect(s.elements.gestures.count == 2 && hits(s).count == 2)
  s.setContent(V(on: false)); s.commit()
  #expect(s.elements.gestures.isEmpty && !s.source.snapshot.ops.contains { $0.kind == .hit })
}

/// Порядок id ссылок — порядок первого появления, одинаковые цели — одна (как `ShapedText.linkTargets`): тап по
/// каждому куску открывает свою цель.
@Test @UIActor func repeatedTargetsShareOneIdAndEachPieceOpensItsOwnTarget() {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    (Text("x").link("a") + Text(" ") + Text("y").link("b") + Text(" ") + Text("z").link("a")).onLinkTap { log.opened.append($0) }
    Spacer()
  })
  s.commit()
  let hits = hits(s)
  #expect(s.elements.gestures.count == 2 && hits.count == 3)
  for h in hits.sorted(by: { $0.frame.origin.x < $1.frame.origin.x }) { fire(s, .tap, at: mid(h.frame)) }
  #expect(log.opened == ["a", "b", "a"])
}

/// Hit-op ссылки — по рамке глифов после сдвига выравнивания (решение 3 плана 15), а не по рамке ноды.
@Test @UIActor func linkHitFollowsTheAlignmentShift() throws {
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    Text("сайт").link("a").frame(width: 300).multilineTextAlignment(.center).onLinkTap { _ in }
    Spacer()
  })
  s.commit()
  let snap = s.source.snapshot
  let text = try #require(snap.ops.first { $0.kind == .text }), hit = try #require(snap.ops.first { $0.kind == .hit })
  let rect = try #require(snap.texts[Int(text.paint)].shaped.links.first).rect
  #expect(text.frame.origin.x > 100)                           // рамка глифов сдвинута к центру 300-точечной рамки
  #expect(hit.frame == Rect(origin: text.frame.origin + rect.origin, size: rect.size))
}

/// RTL: блок глифов прижат вправо в широкой рамке; hit-op — там же, тап мимо (слева) ничего не открывает.
@Test @UIActor func linkHitFollowsTheRightToLeftShift() throws {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    HStack(spacing: 0) { Text("сайт").link("a").flexGrow(1) }.onLinkTap { log.opened.append($0) }   // текст шире глифов
    Spacer()
  }.environment(\.layoutDirection, .rightToLeft))
  s.commit()
  let snap = s.source.snapshot
  let text = try #require(snap.ops.first { $0.kind == .text }), hit = try #require(hits(s).first)
  let rect = try #require(snap.texts[Int(text.paint)].shaped.links.first).rect
  #expect(text.frame.origin.x > 200)
  #expect(hit.frame == Rect(origin: text.frame.origin + rect.origin, size: rect.size))
  fire(s, .tap, at: mid(hit.frame))
  fire(s, .tap, at: SIMD2(5, mid(hit.frame).y))
  #expect(log.opened == ["a"])
}

/// Новый обработчик `.onLinkTap` при пересборке родителя доходит до ссылки, но окружение не меняется (id — из бокса
/// модификатора): поддерево не пересобирается целиком.
@Test @UIActor func onLinkTapKeepsItsIdAcrossRebuildsAndCallsTheLatestHandler() {
  let log = Log()
  struct V: View {
    let tag: String; let log: Log
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Text("сайт").link("u").onLinkTap { [log, tag] in log.opened.append(tag + $0) }
        Spacer()
      }
    }
  }
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(V(tag: "1", log: log)); s.commit()
  let env = s.elements.environments
  s.setContent(V(tag: "2", log: log)); s.commit()
  #expect(s.elements.environments == env)
  let hit = s.source.snapshot.ops.first { $0.kind == .hit }!
  fire(s, .tap, at: hit.frame.origin + hit.frame.size / 2)
  #expect(log.opened == ["2u"])
}

/// Без `.onLinkTap` ссылка для касаний — обычный текст: hit-op'ов ссылок нет, тап по ней (и активация VoiceOver —
/// тап в центре пузыря, который попал на ссылку) достаётся пузырю.
@Test @UIActor func withoutAHandlerTheBubbleGetsTheTapOnTheLink() throws {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    Text("https://example.com").link("https://example.com").padding(8).onTapGesture { log.tapped += 1 }
    Spacer()
  })
  s.commit()
  let snap = s.source.snapshot
  #expect(hits(s).count == 1)                                       // только пузырь
  let text = try #require(snap.ops.first { $0.kind == .text })
  let rect = try #require(snap.texts[Int(text.paint)].shaped.links.first).rect
  fire(s, .tap, at: text.frame.origin + mid(rect))                  // по ссылке
  fire(s, .tap, at: mid(hits(s)[0].frame))                          // как accessibilityActivate
  #expect(log.tapped == 2)
}

/// Обработчик пропал и вернулся над тем же элементом текста: ids ссылок снимаются с дерева и публикуются снова, цели
/// (в боксе) — те же.
@Test @UIActor func linkIdsFollowTheHandlerOnTheSameText() throws {
  struct V: View {
    @Environment(\.textLinkRoute) private var route
    let off: Bool
    var body: some View { Text("сайт").link("u").environment(\.textLinkRoute, off ? LinkTapRoute() : route) }
  }
  let log = Log()
  func content(off: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) { V(off: off); Spacer() }.onLinkTap { log.opened.append($0) }
  }
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(content(off: false)); s.commit()
  let ids = Set(s.elements.gestures.keys)
  #expect(ids.count == 1 && hits(s).count == 1)
  s.setContent(content(off: true)); s.commit()
  #expect(hits(s).isEmpty && Set(s.elements.gestures.keys) == ids)
  s.setContent(content(off: false)); s.commit()
  #expect(Set(s.elements.gestures.keys) == ids)
  fire(s, .tap, at: mid(try #require(hits(s).first).frame))
  #expect(log.opened == ["u"])
}

/// Ближайший `.onLinkTap` побеждает; текст вне внутреннего — к внешнему.
@Test @UIActor func theNearestHandlerWins() {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    Text("aaaa").link("x").onLinkTap { log.opened.append("inner:" + $0) }
    Text("bbbb").link("y")
    Spacer()
  }.onLinkTap { log.opened.append("outer:" + $0) })
  s.commit()
  let hs = hits(s)
  #expect(hs.count == 2)
  for h in hs { fire(s, .tap, at: mid(h.frame)) }
  #expect(log.opened == ["inner:x", "outer:y"])
}

/// `.allowsHitTesting(false)` снимает и ссылки: тап уходит цели снаружи.
@Test @UIActor func allowsHitTestingFalseRemovesTheLinks() {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    Text("сайт").link("a").allowsHitTesting(false).onTapGesture { log.tapped += 1 }.onLinkTap { log.opened.append($0) }
    Spacer()
  })
  s.commit()
  let all = hits(s)
  #expect(all.count == 1)                                            // только onTapGesture
  fire(s, .tap, at: mid(all[0].frame))
  #expect(log.tapped == 1 && log.opened.isEmpty)
}

/// Ссылка в прокрученном ScrollView: hit-op в op-пространстве скролла, тап по экранной точке открывает ссылку, по
/// прежней — нет.
@Test @UIActor func aLinkInsideAScrolledScrollViewIsTappedWhereItIsOnScreen() throws {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(ScrollView {
    Rectangle(fill: .white).frame(height: 200)
    (Text("см. ") + Text("сайт").link("u")).onLinkTap { log.opened.append($0) }
    Rectangle(fill: .white).frame(height: 500)
  })
  s.commit()
  let h = try #require(hits(s).first)
  let id = try #require(s.tree.scrolls.first { $0.node != RenderTree.none }).id
  s.scrollOffsets.set(id, SIMD2(0, 180)); s.commit()
  fire(s, .tap, at: SIMD2(mid(h.frame).x, mid(h.frame).y - 180))
  fire(s, .tap, at: mid(h.frame))                                    // старое место — теперь прямоугольник
  #expect(log.opened == ["u"])
}

/// Одинаковое содержимое — те же ids и без публикации; смена цели той же длины — те же ids; вкл/выкл 50 раз — реестр
/// не течёт.
@Test @UIActor func linkIdsAreStableAndTogglingDoesNotLeakTargets() {
  struct V: View {
    let on: Bool; let t: String
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        on ? Text("x").link(t) + Text(" ") + Text("y").link("b") : Text("x y")
        Spacer()
      }.onLinkTap { _ in }
    }
  }
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(V(on: true, t: "a")); s.commit()
  let ids = Set(s.elements.gestures.keys)
  let generation = s.tree.paintGeneration
  s.setContent(V(on: true, t: "a")); s.commit()
  #expect(Set(s.elements.gestures.keys) == ids && s.tree.paintGeneration == generation)
  s.setContent(V(on: true, t: "c")); s.commit()
  #expect(Set(s.elements.gestures.keys) == ids)
  s.setContent(V(on: false, t: "c")); s.commit()
  #expect(s.elements.gestures.isEmpty && hits(s).isEmpty)
  for _ in 0..<50 {
    s.setContent(V(on: true, t: "a")); s.commit()
    s.setContent(V(on: false, t: "a")); s.commit()
  }
  #expect(s.elements.gestures.isEmpty)
  s.setContent(V(on: true, t: "a")); s.commit()
  #expect(s.elements.gestures.count == 2 && hits(s).count == 2)
}

/// Прозрачный цвет окружения не прячет спаны со своим цветом (M1 ревью Task 4): op текста есть, цвет run'а —
/// прозрачный (глифы индекса 0 не видны); без видимых цветов вовсе — op'а нет.
@Test @UIActor func clearEnvironmentColorKeepsSpansWithTheirOwnColor() throws {
  let red = RGBA(r: 1, g: 0, b: 0, a: 1)
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    VStack { Text("не ") + Text("видно").foregroundColor(red) }.foregroundColor(.clear)    // окружение, не спан
    Spacer()
  })
  s.commit()
  let snap = s.source.snapshot
  let text = try #require(snap.ops.first { $0.kind == .text })
  #expect(snap.texts[Int(text.paint)].color == .clear && snap.texts[Int(text.paint)].shaped.colors.contains(red))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    VStack { Text("нет") + Text(" и тут").foregroundColor(.clear) }.foregroundColor(.clear)
    Spacer()
  })
  s.commit()
  #expect(!s.source.snapshot.ops.contains { $0.kind == .text })
}

@Test func highlightSetsTheBackgroundOfTheWholeTextAndKeepsTheInnerOne() {
  let yellow = RGBA(r: 1, g: 1, b: 0, a: 1), red = RGBA(r: 1, g: 0, b: 0, a: 1)
  let t = (Text("a") + Text("b").highlight(red)).highlight(yellow)
  #expect(t.spans.count == 2)
  #expect(t.spans[0].range == 0..<1 && t.spans[0].attributes.background == yellow)
  #expect(t.spans[1].range == 1..<2 && t.spans[1].attributes.background == red)
}

@Test func linkSetsTheTargetOfTheWholeTextAndKeepsTheInnerOne() {
  let t = (Text("a") + Text("b").link("inner")).link("outer")
  #expect(t.spans.count == 2)
  #expect(t.spans[0].range == 0..<1 && t.spans[0].attributes.link == "outer")
  #expect(t.spans[1].range == 1..<2 && t.spans[1].attributes.link == "inner")
}

/// Run'ы без атрибутов (обычный текст между разметкой) спанов не дают.
@Test func attributedStringSkipsRunsWithDefaultAttributes() {
  #expect(Text(AttributedString("просто")).spans.isEmpty)
  let t = Text(markdown: "a **b** c")
  #expect(t.spans.count == 1 && t.spans[0].range == 2..<3)
}
