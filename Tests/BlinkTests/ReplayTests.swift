import Testing
@testable import Blink

/// Спек §12: скрипт входов → кадры → snapshot'ы; два прогона с нуля дают одинаковые ops.
private struct Row: View {
  var n: Int
  @State fileprivate var on = false
  var body: some View {
    HStack(spacing: 1) {
      ForEach(0..<n) { i in Rectangle(fill: RGBA(r: Float(i) / 10, g: on ? 1 : 0, b: 0)).flexGrow(1) }
      Text("\(n)")
    }.frame(height: 10)
  }
}

private struct Screen: View {
  var rows: [Int]
  var body: some View { VStack(spacing: 2) { ForEach(rows, id: \.self) { Row(n: $0) } } }
}

private struct TextSig: Equatable { var glyphs: [Glyph]; var size: SIMD2<Float>; var color: RGBA }

private struct Replay: Equatable {
  var ops: [[FrameSnapshot.Op]] = []
  var paints: [[PaintProps]] = []
  var texts: [[TextSig]] = []
}

@UIActor private func replay() -> Replay {
  let scene = Scene(viewport: SIMD2(64, 64))
  var out = Replay()
  var snap = FrameSnapshot()
  let script: [[Int]] = [[3, 5, 2], [5, 3, 2], [5, 3, 2, 7], [7, 2], [7, 2]]
  for (i, rows) in script.enumerated() {
    scene.setContent(Screen(rows: rows))
    if i == 3 {
      // мутация состояния второго ряда (id 2) вне body: invalidate → needsBuild → тот же commit пересобирает ряд
      let rowElements = scene.elements.children(of: scene.elements.children(of: scene.elements.children(of: scene.rootElement)[0])[0])
      let box = scene.elements.boxes[Int(rowElements[1])] as! ViewBox<Row>
      box.view.on = true
    }
    scene.commit()
    SnapshotBuilder.build(scene.tree, root: scene.root, viewport: scene.viewport, into: &snap)
    out.ops.append(Array(snap.ops)); out.paints.append(Array(snap.paint))
    out.texts.append(snap.texts.map { TextSig(glyphs: Array($0.shaped.glyphs), size: $0.shaped.size, color: $0.color) })
  }
  return out
}

@Test @UIActor func replayIsDeterministic() {
  let a = replay(), b = replay()
  #expect(a == b)
  #expect(a.ops[0].count == 13 && a.ops[3].count == 11)                     // 10 rect + 3 text; 9 rect + 2 text
  #expect(a.ops[0].filter { $0.kind == .rect }.count == 10 && a.texts[0].count == 3)
  #expect(a.texts[0][0].glyphs.count == 1 && a.texts[2][3].glyphs.count == 1)   // "3", "7"
  #expect(a.paints[2].filter { $0.fill.g == 1 }.isEmpty)
  #expect(a.paints[3].filter { $0.fill.g == 1 }.count == 2)
  #expect(a.ops[4] == a.ops[3] && a.paints[4] == a.paints[3] && a.texts[4] == a.texts[3])
}
