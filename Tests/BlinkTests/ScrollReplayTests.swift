import Testing
@testable import Blink

/// Спек §12: replay со скроллом — скрипт (смещение, тап) → кадры → snapshot'ы; два прогона с нуля дают одно и то же.
private struct PickList: View {
  @State fileprivate var picked = -1
  var body: some View {
    List(0..<500, estimatedRowHeight: 24) { i in
      HStack {
        Text("item \(i)")
        Spacer()
        Text(i == picked ? "✓" : "")
      }
      .frame(height: i % 3 == 0 ? 30 : 20)
      .onTapGesture { picked = i }
    }
  }
}

private struct ScrollReplay: Equatable {
  var ops: [[FrameSnapshot.Op]] = []
  var scrolls: [[FrameSnapshot.ScrollInfo]] = []
  var hits: [[UInt32]] = []
  var picked: [Int] = []
}

@UIActor private func replay() -> ScrollReplay {
  let scene = Scene(viewport: SIMD2(120, 200))
  scene.setContent(PickList())
  scene.commit()
  let id = scene.tree.scroll(scene.tree.children(of: scene.root)[0]).id
  let script: [(y: Double, tap: SIMD2<Float>?)] = [(0, nil), (300, SIMD2(10, 50)), (1200, nil), (900, SIMD2(10, 10)), (900, nil)]
  var out = ScrollReplay()
  var snap = FrameSnapshot()
  for step in script {
    scene.scrollOffsets.set(id, SIMD2(0, step.y))
    scene.commit()
    if let p = step.tap, let target = scene.source.hitTest(p, mask: .tap) {
      scene.handle(GestureEvent(kind: .tap, target: target, location: p))
      scene.commit()
    }
    SnapshotBuilder.build(scene.tree, root: scene.root, viewport: scene.viewport, into: &snap)
    out.ops.append(Array(snap.ops))
    out.scrolls.append(Array(snap.scrolls))
    out.hits.append(snap.hits.map(\.id))
    out.picked.append((scene.elements.boxes[Int(scene.rootElement)] as! ViewBox<PickList>).view.picked)
  }
  return out
}

@Test @UIActor func scrollReplayIsDeterministic() {
  let a = replay(), b = replay()
  #expect(a == b)
  #expect(a.scrolls[1][0].offset == SIMD2(0, 300) && a.scrolls[2][0].anchor.y > 0)
  #expect(a.picked[0] == -1 && a.picked[1] >= 0 && a.picked[3] != a.picked[1])   // тапы попали в строки
  #expect(a.ops[4] == a.ops[3] && a.hits[4] == a.hits[3])                         // то же смещение — тот же кадр
}
