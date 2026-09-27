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
/// Предложение — предложенная ширина 300, а не рамка 200 (поправка I2 ревью задачи 2).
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
  #expect(scene.source.snapshot.islands.map(\.proposal) == [300])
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

/// Пустой остров у нижнего края clip'а (решение I1 ревью задачи 2): композер под лентой с flex, без вставки снизу, —
/// лист 300 × 0 в y = 400, ровно на maxY viewport'а; он в кадре. В HStack без flex предложение по ширине — ∞.
@Test @UIActor func emptyIslandOnTheClipEdgeIsInTheFrame() throws {
  let scene = Scene(viewport: SIMD2(300, 400))
  scene.setContent(VStack(spacing: 0) { Rectangle(fill: .white).flexGrow(1); HStack { Probe() } })
  scene.commit()
  let (n, _) = try islandNode(scene)
  #expect(scene.tree.frames[n].size == SIMD2(0, 0))
  let items = scene.source.snapshot.islands
  #expect(items.count == 1 && items.first?.origin.y == 400 && items.first?.proposal == .infinity)
}

/// Пустой остров внутри clip-обёртки (`.cornerRadius`, `.clipped()`): обёртка той же нулевой высоты спускается к нему
/// без pushClip. Та же обёртка за краем кадра (y = 500 при viewport 400) остров культит.
@Test @UIActor func emptyIslandInsideAClippingWrapperIsInTheFrame() throws {
  let scene = Scene(viewport: SIMD2(300, 400))
  scene.setContent(VStack { Rectangle(fill: .white).frame(height: 30); Probe().cornerRadius(18) })
  scene.commit()
  #expect(scene.source.snapshot.islands.map(\.size) == [SIMD2(300, 0)])
  #expect(!scene.source.snapshot.ops.contains { $0.kind == .pushClip })
  scene.setContent(VStack { Rectangle(fill: .white).frame(height: 30); Probe().clipped() })
  scene.commit()
  #expect(scene.source.snapshot.islands.count == 1)
  scene.setContent(VStack(spacing: 0) { Rectangle(fill: .white).frame(height: 500); Probe().clipped() })
  scene.commit()
  #expect(scene.source.snapshot.islands.isEmpty)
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
/// по предложенной ширине 100 → сцена раскладывает по высоте текста. Набранный текст (без новой версии острова) доходит через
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

/// В HStack без flex main-ось без границы: лист без размера 0 × 300, предложенная ширина ∞ — меряется шириной host'а
/// (100); лист встаёт в (100, высота текста).
@MainActor
@Test func islandWithUnboundedProposalIsMeasuredWithTheHostWidth() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 300)) { $0.setContent(HStack { Note(text: "A") }) }
  defer { loop.stop() }
  let label = try #require(view.islandViews.values.first?.view as? UILabel)
  let h = textHeight(label, width: 100)
  #expect(await eventually { islandSize(scene) == SIMD2(100, h) })
  #expect(await eventuallyOnMain { label.frame.size == CGSize(width: 100, height: CGFloat(h)) })
}

/// Метка по ширине текста (поправка I2 ревью задачи 2): ширина — своя, не предложенная.
private struct Hug: UIViewRepresentable {
  let text: String
  @MainActor func makeUIView() -> UILabel {
    let l = UILabel()
    l.numberOfLines = 0
    return l
  }
  @MainActor func updateUIView(_ v: UILabel) { v.text = text }
  @MainActor func sizeThatFits(_ p: SIMD2<Float>, uiView v: UILabel) -> SIMD2<Float>? {
    let s = v.sizeThatFits(CGSize(width: CGFloat(p.x), height: .greatestFiniteMagnitude))
    return SIMD2(Float(s.width), Float(s.height))
  }
}

@MainActor private func natural(_ l: UILabel, width: CGFloat) -> SIMD2<Float> {
  let s = l.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
  return SIMD2(Float(s.width), Float(s.height))
}

/// Остров по ширине текста сжимается («Hi»), а удлинённый текст меряется снова по предложенной ширине 300, не по узкой
/// рамке: лист встаёт в естественный размер (~196 × 20), а не в столбик по слову.
@MainActor
@Test func huggingIslandGrowsBackToTheOfferedWidth() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(300, 300)) {
    $0.setContent(VStack { Rectangle(fill: .white).frame(height: 30); Hug(text: "Hi") })
  }
  defer { loop.stop() }
  let label = try #require(view.islandViews.values.first?.view as? UILabel)
  let hi = natural(label, width: 300)
  #expect(hi.x < 50)
  #expect(await eventually { islandSize(scene) == hi })
  label.text = "one two three four five six"
  let long = natural(label, width: 300)
  #expect(long.x > 150 && long.y == hi.y)
  BlinkIsland.invalidateSize(label)
  #expect(await eventually { islandSize(scene) == long })
}

/// Новая версия острова (setContent, без invalidateSize) перемеряет его. Композер под лентой с flex без вставки снизу:
/// пустой лист стоит ровно на нижнем краю кадра (решение I1 ревью задачи 2) — и всё равно создан и измерен.
@MainActor
@Test func newIslandVersionRemeasuresAndAnEdgeIslandIsMeasured() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 300)) {
    $0.setContent(VStack(spacing: 0) { Rectangle(fill: .white).flexGrow(1); Note(text: "A") })
  }
  defer { loop.stop() }
  let label = try #require(view.islandViews.values.first?.view as? UILabel)
  let one = textHeight(label, width: 100)
  #expect(await eventually { islandSize(scene) == SIMD2(100, one) })
  let text = "one two three four five six seven eight nine ten"
  await Task { @UIActor in scene.setContent(VStack(spacing: 0) { Rectangle(fill: .white).flexGrow(1); Note(text: text) }) }.value
  #expect(await eventuallyOnMain { label.text == text })
  let many = textHeight(label, width: 100)
  #expect(many > one)
  #expect(await eventually { islandSize(scene) == SIMD2(100, many) })
}

/// Размер без ответа или бесконечный (решение M3 ревью задачи 2): не уходит сцене — main пишет диагностику с типом
/// острова, сцена не падает на UIActor; лист заполняет.
private struct Endless: UIViewRepresentable {
  @MainActor func makeUIView() -> UIView { UIView() }
  @MainActor func updateUIView(_ v: UIView) {}
  @MainActor func sizeThatFits(_ p: SIMD2<Float>, uiView v: UIView) -> SIMD2<Float>? { SIMD2(p.x, .infinity) }
}

@MainActor
@Test func nonFiniteAnswerIsSkippedOnMain() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 300)) { $0.setContent(ZStack { Endless() }) }
  defer { loop.stop() }
  let slot = try #require(view.islandViews.values.first)
  #expect(!slot.sent && slot.size == nil)
  #expect(await eventually { islandSize(scene) == SIMD2(100, 300) && scene.tree.islandSizes.isEmpty })
}

/// Размер, снятый, пока host отцеплен (решение M4 ревью задачи 2): новый host шлёт первый замер и тогда, когда он nil, —
/// у сцены не остаётся размера прошлого host'а.
private struct Switchable: UIViewRepresentable {
  let sized: Bool
  @MainActor func makeUIView() -> UIView { UIView() }
  @MainActor func updateUIView(_ v: UIView) {}
  @MainActor func sizeThatFits(_ p: SIMD2<Float>, uiView v: UIView) -> SIMD2<Float>? { sized ? SIMD2(p.x, 40) : nil }
}

@MainActor
@Test func firstMeasureAfterReattachAlwaysGoesOut() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 300)) { $0.setContent(ZStack { Switchable(sized: true) }) }
  #expect(await eventually { islandSize(scene) == SIMD2(100, 40) })
  view.detach()
  loop.stop()
  await Task { @UIActor in scene.setContent(ZStack { Switchable(sized: false) }); scene.commit() }.value
  #expect(await Task { @UIActor in islandSize(scene) == SIMD2(100, 40) }.value)   // никто не перемерил
  let v2 = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 300))
  let loop2 = try v2.attach(scene: scene)
  defer { loop2.stop() }
  #expect(await eventually { islandSize(scene) == SIMD2(100, 300) && scene.tree.islandSizes.isEmpty })
}
#endif
