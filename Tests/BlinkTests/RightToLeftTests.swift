import Testing
@testable import Blink

@UIActor private final class Clock { var now = 0.0 }

/// Три полосы 10, 20, 30 подряд (стек 60) у leading-края строки шириной 100.
private struct Row: View {
  var body: some View {
    HStack(spacing: 0) {
      Rectangle(fill: .white).frame(width: 10)
      Rectangle(fill: .white).frame(width: 20)
      Rectangle(fill: .white).frame(width: 30)
    }
    .frame(width: 100, height: 10, alignment: .leading)
  }
}

/// Столбец (42 × 20) с выравниванием leading у leading-края рамки 100 × 20: полоса 30 и такая же с отступом leading 12.
private struct Column: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Rectangle(fill: .white).frame(width: 30, height: 10)
      Rectangle(fill: .white).frame(width: 30, height: 10).padding(Insets(leading: 12))
    }
    .frame(width: 100, height: 20, alignment: .leading)
  }
}

/// Горизонтальный скролл 100 × 40 с контентом 300.
private struct Strip: View {
  var body: some View {
    ScrollView(.horizontal) {
      Rectangle(fill: .white).frame(width: 150)
      Rectangle(fill: .white).frame(width: 150)
    }
    .frame(width: 100, height: 40)
  }
}

private struct Mover: View {
  var shown: Bool
  var body: some View {
    ZStack { if shown { Rectangle(fill: .white).frame(width: 20, height: 20).transition(.move(edge: .leading)) } }
      .frame(width: 100, height: 100)
  }
}

@UIActor private func xs(_ s: Scene, _ n: Int32) -> [Float] { s.tree.children(of: n).map { s.tree.frames[Int($0)].origin.x } }

@Test @UIActor func hstackMirrorsInRightToLeft() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Row())
  s.commit()
  let row = s.tree.children(of: s.root)[0], stack = s.tree.children(of: row)[0]
  #expect(xs(s, row) == [40] && xs(s, stack) == [50, 30, 0])   // стек у правого края рамки: полосы на 90, 70, 40
  s.updateEnvironment { $0.layoutDirection = .leftToRight }
  s.commit()
  #expect(xs(s, row) == [0] && xs(s, stack) == [0, 10, 30])
}

@Test @UIActor func alignmentAndPaddingMirror() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Column())
  s.commit()
  let column = s.tree.children(of: s.root)[0], stack = s.tree.children(of: column)[0]
  #expect(xs(s, column) == [58] && xs(s, stack) == [12, 0])  // leading — справа (полоса на 70); padding 42 шириной
  #expect(xs(s, s.tree.children(of: stack)[1]) == [0])      // отступ leading 12 — справа от полосы
}

@Test @UIActor func directionIsScopedByEnvironmentModifier() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack(spacing: 0) { Row(); Row().environment(\.layoutDirection, .rightToLeft) })
  s.commit()
  let rows = s.tree.children(of: s.tree.children(of: s.root)[0])
  #expect(xs(s, rows[0]) == [0] && xs(s, s.tree.children(of: rows[0])[0]) == [0, 10, 30])
  #expect(xs(s, rows[1]) == [40] && xs(s, s.tree.children(of: rows[1])[0]) == [50, 30, 0])
}

@Test @UIActor func horizontalScrollContentStartsAtTheRightInRightToLeft() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Strip())
  s.commit()
  let scroll = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  #expect(xs(s, scroll) == [150, 0])                        // отражено по ширине контента 300
  #expect(s.source.snapshot.scrolls.first?.rightToLeft == true)
}

@Test @UIActor func moveEdgeLeadingComesFromTheRightInRightToLeft() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(Mover(shown: false)); s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Mover(shown: true)) }
  s.commit()
  let zstack = s.tree.children(of: s.tree.children(of: s.root)[0])[0]
  #expect(s.tree.transforms[Int(s.tree.children(of: zstack)[0])].translation == SIMD2(1, 0))
}

@Test @UIActor func textTakesDirectionFromEnvironment() {
  var r = Reconciler()
  let root = r.tree.makeNode(.zstack)
  r.setRoot(VStack { Text("a"); Text("שלום").environment(\.layoutDirection, .rightToLeft) }, under: root)
  let texts = r.tree.children(of: r.tree.children(of: root)[0])
  #expect(!r.tree.texts[Int(r.tree.nodes[Int(texts[0])].payload)].props.rightToLeft)
  #expect(r.tree.texts[Int(r.tree.nodes[Int(texts[1])].payload)].props.rightToLeft)
}

/// Строка настроек в RTL (финальное ревью I1): подпись с flexGrow шире своего текста — блок глифов у правого края рамки,
/// а не у левого (рядом с контролом).
@Test @UIActor func rightToLeftTextHugsTheRightEdgeOfAWiderFrame() {
  let s = Scene(viewport: SIMD2(300, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(HStack(spacing: 0) { Text("Звук").flexGrow(1); Rectangle(fill: .white).frame(width: 50) }.frame(width: 300))
  s.commit()
  let snap = s.source.snapshot
  let op = snap.ops.first { $0.kind == .text }!
  let shaped = snap.texts[Int(op.paint)].shaped
  #expect(shaped.size.x < 100)                                     // рамка текста — 250 (300 − 50), текст уже
  #expect(abs(op.frame.origin.x + shaped.size.x - 300) <= 1)       // правый край текста — правый край рамки
}
