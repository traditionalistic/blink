import Testing
import Foundation
@testable import Blink

@UIActor private final class Log { var opened: [String] = []; var held = 0 }

@UIActor private func fire(_ s: Scene, _ kind: GestureEvent.Kind, at p: SIMD2<Float>) {
  if let id = s.source.hitTest(p, mask: kind.mask) { s.handle(GestureEvent(kind: kind, target: id, location: p)) }
}

@Test @UIActor func tappingALinkOpensItsTargetAndTappingBesideItDoesNot() {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    (Text("см. ") + Text("сайт").link("https://example.com")).onOpenURL { log.opened.append($0) }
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
    Spacer()
  })
  s.commit()
  let link = s.source.snapshot.ops.last { $0.kind == .hit }!
  fire(s, .longPress, at: link.frame.origin + link.frame.size / 2)
  #expect(log.held == 1)
}

@Test @UIActor func changingTheLinksReregistersAndRemovingFreesThem() {
  struct V: View { let on: Bool; var body: some View { on ? Text("x").link("a") + Text("y").link("b") : Text("xy") } }
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(V(on: true)); s.commit()
  #expect(s.elements.gestures.count == 2)
  s.setContent(V(on: false)); s.commit()
  #expect(s.elements.gestures.isEmpty && !s.source.snapshot.ops.contains { $0.kind == .hit })
}

/// Порядок id ссылок — порядок первого появления, одинаковые цели — одна (как `ShapedText.linkTargets`): тап по
/// каждому куску открывает свою цель.
@Test @UIActor func repeatedTargetsShareOneIdAndEachPieceOpensItsOwnTarget() {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    (Text("x").link("a") + Text(" ") + Text("y").link("b") + Text(" ") + Text("z").link("a")).onOpenURL { log.opened.append($0) }
    Spacer()
  })
  s.commit()
  let hits = s.source.snapshot.ops.filter { $0.kind == .hit }
  #expect(s.elements.gestures.count == 2 && hits.count == 3)
  for h in hits.sorted(by: { $0.frame.origin.x < $1.frame.origin.x }) { fire(s, .tap, at: h.frame.origin + h.frame.size / 2) }
  #expect(log.opened == ["a", "b", "a"])
}

/// Hit-op ссылки — по рамке глифов после сдвига выравнивания (решение 3 плана 15), а не по рамке ноды.
@Test @UIActor func linkHitFollowsTheAlignmentShift() throws {
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    Text("сайт").link("a").frame(width: 300).multilineTextAlignment(.center)
    Spacer()
  })
  s.commit()
  let snap = s.source.snapshot
  let text = try #require(snap.ops.first { $0.kind == .text }), hit = try #require(snap.ops.first { $0.kind == .hit })
  let rect = try #require(snap.texts[Int(text.paint)].shaped.links.first).rect
  #expect(text.frame.origin.x > 100)                           // рамка глифов сдвинута к центру 300-точечной рамки
  #expect(hit.frame == Rect(origin: text.frame.origin + rect.origin, size: rect.size))
}

/// Новый обработчик `.onOpenURL` при пересборке родителя доходит до ссылки, но окружение не меняется (id — из бокса
/// модификатора): поддерево не пересобирается целиком.
@Test @UIActor func onOpenURLKeepsItsIdAcrossRebuildsAndCallsTheLatestHandler() {
  let log = Log()
  struct V: View {
    let tag: String; let log: Log
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Text("сайт").link("u").onOpenURL { [log, tag] in log.opened.append(tag + $0) }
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

/// Без `.onOpenURL` тап по ссылке — ничего (openURL по умолчанию), но цель есть: тап не уходит предку.
@Test @UIActor func defaultOpenURLDoesNothing() {
  let log = Log()
  let s = Scene(viewport: SIMD2(300, 100))
  s.setContent(VStack(alignment: .leading, spacing: 0) {
    Text("сайт").link("u").onTapGesture { log.held += 1 }
    Spacer()
  })
  s.commit()
  let hit = s.source.snapshot.ops.last { $0.kind == .hit }!
  fire(s, .tap, at: hit.frame.origin + hit.frame.size / 2)
  #expect(log.held == 0)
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
