import Testing
@testable import Blink

/// Спек §12: скрипт входов → кадры → snapshot'ы; два прогона с нуля дают одинаковые ops.
private struct Row: View {
  var n: Int
  @State fileprivate var on = false
  var body: some View {
    HStack(spacing: 1) {
      ForEach(0..<n) { i in Rectangle(fill: RGBA(r: Float(i) / 10, g: on ? 1 : 0, b: 0)).flexGrow(1) }
    }.frame(height: 10)
  }
}

private struct Screen: View {
  var rows: [Int]
  var body: some View { VStack(spacing: 2) { ForEach(rows, id: \.self) { Row(n: $0) } } }
}

private struct Replay: Equatable {
  var ops: [[FrameSnapshot.Op]] = []
  var paints: [[PaintProps]] = []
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
  }
  return out
}

@Test @UIActor func replayIsDeterministic() {
  let a = replay(), b = replay()
  #expect(a == b)
  #expect(a.ops[0].count == 10 && a.ops[3].count == 9)          // rect-op на ячейку: 3+5+2 и 7+2; frame/стеки без заливки op не дают
  #expect(a.ops[0].allSatisfy { $0.kind == .rect })
  #expect(a.paints[2].filter { $0.fill.g == 1 }.isEmpty)          // до мутации зелёных нет
  #expect(a.paints[3].filter { $0.fill.g == 1 }.count == 2)       // ряд id 2 (две ячейки) стал зелёным в том же кадре
  #expect(a.ops[4] == a.ops[3] && a.paints[4] == a.paints[3])     // повтор скрипта без изменений — тот же кадр
}
