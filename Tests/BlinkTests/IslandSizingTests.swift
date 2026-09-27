import Testing
@testable import Blink

/// Остров без UIKit (как в IslandTests): размер ему задаёт тест через Scene.setIslandSize — то, что host делает после
/// sizeThatFits на main (решение 3 плана 16).
private struct Probe: _Island {
  @MainActor func _makeView() -> AnyObject { ProbeView() }
  @MainActor func _updateView(_ view: AnyObject) {}
}

@MainActor private final class ProbeView {}

private struct Screen: View {
  var show = true
  var body: some View {
    VStack {
      Rectangle(fill: .white).frame(height: 30)
      if show { Probe() }
    }
  }
}

@UIActor private func islandNode(_ scene: Scene) throws -> (node: Int, id: UInt32) {
  let n = try #require(scene.tree.nodes.firstIndex { $0.kind == .island })
  return (n, UInt32(bitPattern: scene.tree.nodes[n].payload))
}

/// VStack в 300×400: ребёнок без flex получает main-ось без границы и cross [0, 300]. Без размера лист заполняет:
/// ширина 300, высота — min неограниченной оси, 0. Такой остров всё равно в кадре (иначе main не создал бы его view и не
/// измерил бы его никогда). Размер (200, 44) — `c.constrain`: 200 × 44, по центру cross-оси (x = 50) под полосой (y = 30).
@Test @UIActor func sizedIslandLaysOutBySizeAndNilFillsAgain() throws {
  let scene = Scene(viewport: SIMD2(300, 400))
  scene.setContent(Screen())
  scene.commit()
  let (n, id) = try islandNode(scene)
  #expect(scene.tree.frames[n].size == SIMD2(300, 0))
  #expect(scene.source.snapshot.islands.map(\.size) == [SIMD2(300, 0)])
  scene.setIslandSize(id, SIMD2(200, 44))
  #expect(scene.commit())
  #expect(scene.tree.frames[n] == Rect(x: 50, y: 30, width: 200, height: 44))
  #expect(scene.source.snapshot.islands.map(\.size) == [SIMD2(200, 44)])
  scene.setIslandSize(id, SIMD2(200, 44))
  #expect(!scene.commit())                                              // тот же размер — дерево не грязное
  scene.setIslandSize(id, nil)
  #expect(scene.commit())
  #expect(scene.tree.frames[n].size == SIMD2(300, 0))
}

/// Размер не выходит за constraints: в ZStack 300×400 (loose) лист шире предложения зажат до 300.
@Test @UIActor func islandSizeIsConstrained() throws {
  let scene = Scene(viewport: SIMD2(300, 400))
  scene.setContent(ZStack { Probe() })
  scene.commit()
  let (n, id) = try islandNode(scene)
  #expect(scene.tree.frames[n].size == SIMD2(300, 400))
  scene.setIslandSize(id, SIMD2(500, 44))
  scene.commit()
  #expect(scene.tree.frames[n].size == SIMD2(300, 44))
}

/// id островов не переиспользуются: удаление снимает обе записи (нода и размер), а размер, запоздавший с main после
/// удаления, запись не воскрешает.
@Test @UIActor func removingTheIslandDropsItsSizeEntry() throws {
  let scene = Scene(viewport: SIMD2(300, 400))
  scene.setContent(Screen())
  scene.commit()
  let (n, id) = try islandNode(scene)
  scene.setIslandSize(id, SIMD2(200, 44))
  scene.commit()
  #expect(scene.tree.islandNodes[id] == Int32(n) && scene.tree.islandSizes[id] == SIMD2(200, 44))
  scene.setContent(Screen(show: false))
  scene.commit()
  #expect(scene.tree.islandNodes[id] == nil && scene.tree.islandSizes[id] == nil)
  scene.setIslandSize(id, SIMD2(10, 10))
  #expect(scene.tree.islandSizes[id] == nil && !scene.commit())
}

#if canImport(UIKit)
import UIKit

/// Метка, которая меряет себя (решение 3 плана 16): ширина — предложенная, высота — текста на этой ширине.
private struct Note: UIViewRepresentable {
  let text: String
  @MainActor func makeUIView() -> UILabel {
    let l = UILabel()
    l.numberOfLines = 0
    return l
  }
  @MainActor func updateUIView(_ v: UILabel) { v.text = text }
  @MainActor func sizeThatFits(_ p: SIMD2<Float>, uiView v: UILabel) -> SIMD2<Float>? {
    SIMD2(p.x, Float(v.sizeThatFits(CGSize(width: CGFloat(p.x), height: .greatestFiniteMagnitude)).height))
  }
}

@MainActor private func textHeight(_ l: UILabel, width: CGFloat) -> Float {
  Float(l.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
}

/// Размер листа острова на UIActor.
@UIActor private func islandSize(_ scene: Scene) -> SIMD2<Float>? {
  scene.tree.nodes.firstIndex { $0.kind == .island }.map { scene.tree.frames[$0].size }
}

/// Host 100×300, остров в VStack под полосой 30: без размера лист 100 × 0 (main-ось стека без границы), host меряет его
/// по ширине рамки 100 → сцена раскладывает по высоте текста. Набранный текст (без новой версии острова) доходит через
/// BlinkIsland.invalidateSize; сузившаяся рамка (viewport 60) — перемером по новой ширине.
@MainActor
@Test func hostMeasuresTheIslandAndTheSceneLaysItOut() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 300)) {
    $0.setContent(VStack { Rectangle(fill: .white).frame(height: 30); Note(text: "A") })
  }
  defer { loop.stop() }
  let label = try #require(view.islandViews.values.first?.view as? UILabel)
  let one = textHeight(label, width: 100)
  #expect(one > 0)
  #expect(await eventually { islandSize(scene) == SIMD2(100, one) })
  #expect(await eventuallyOnMain { label.frame.size == CGSize(width: 100, height: CGFloat(one)) })

  label.text = "one two three four five six seven eight nine ten"
  let many = textHeight(label, width: 100)
  #expect(many > one)
  BlinkIsland.invalidateSize(label)
  #expect(await eventually { islandSize(scene) == SIMD2(100, many) })
  #expect(await eventuallyOnMain { label.frame.size == CGSize(width: 100, height: CGFloat(many)) })

  await Task { @UIActor in scene.viewport = SIMD2(60, 300) }.value
  let narrow = textHeight(label, width: 60)
  #expect(narrow > many)
  #expect(await eventually { islandSize(scene) == SIMD2(60, narrow) })
}

/// В HStack без flex main-ось без границы: лист без размера 0 × 300 — рамки по ширине нет, предложение — ширина host'а
/// (100); лист встаёт в (100, высота текста), перемер по настоящей ширине 100 даёт тот же размер.
@MainActor
@Test func islandWithoutFrameWidthIsMeasuredWithTheHostWidth() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 300)) { $0.setContent(HStack { Note(text: "A") }) }
  defer { loop.stop() }
  let label = try #require(view.islandViews.values.first?.view as? UILabel)
  let h = textHeight(label, width: 100)
  #expect(await eventually { islandSize(scene) == SIMD2(100, h) })
  #expect(await eventuallyOnMain { label.frame.size == CGSize(width: 100, height: CGFloat(h)) })
}
#endif
