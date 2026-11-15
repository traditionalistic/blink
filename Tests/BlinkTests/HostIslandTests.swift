#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

private struct Badge: UIViewRepresentable {
  let text: String
  @MainActor func makeUIView() -> UILabel { UILabel() }
  @MainActor func updateUIView(_ v: UILabel) { v.text = text }
  /// Teardown считается в tag самого view: exact-once без счётчика, общего для параллельных тестов.
  @MainActor static func dismantleUIView(_ v: UILabel) { v.tag += 1 }
}

/// Полоса 30, бейдж 60×20 по центру, скролл высотой 100 с двадцатью бейджами по 40 pt.
private struct Page: View {
  var text: String
  var show = true
  var body: some View {
    VStack {
      Rectangle(fill: .white).frame(height: 30)
      if show { Badge(text: text).frame(width: 60, height: 20) }
      ScrollView { ForEach(0..<20) { i in Badge(text: "row \(i)").frame(height: 40) } }.frame(height: 100)
    }
  }
}

@MainActor private func label(_ view: BlinkHostView, _ text: String) -> UILabel? {
  view.islandViews.values.lazy.compactMap { $0.view as? UILabel }.first { $0.text == text }
}

/// Два перекрывающихся острова верхнего уровня (тот же frame, alignment .center); третий — между ними по объявлению.
private struct Stack: View {
  var third = false
  var body: some View {
    ZStack {
      Badge(text: "A").frame(width: 60, height: 20)
      if third { Badge(text: "C").frame(width: 60, height: 20) }
      Badge(text: "B").frame(width: 60, height: 20)
    }
  }
}

@MainActor
@Test func islandViewsAreCreatedPlacedAndUpdated() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  let a = try #require(label(view, "A"))
  #expect(a.superview === view && a.frame == CGRect(x: 20, y: 30, width: 60, height: 20) && !a.isHidden)
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.subviews.firstIndex(of: a)! > view.subviews.firstIndex(of: sv)!)   // остров над UIScrollView зеркала
  let row3 = try #require(label(view, "row 3"))
  #expect(row3.superview === sv && row3.frame.minY == 120)                 // координаты контента скролла
  await Task { @UIActor in scene.setContent(Page(text: "B")) }.value
  #expect(await eventuallyOnMain { a.text == "B" })                       // тот же view, updateUIView
  await Task { @UIActor in scene.setContent(Page(text: "B", show: false)) }.value
  #expect(await eventuallyOnMain { a.superview == nil })                  // удалённый из дерева остров снят
  #expect(a.tag == 1)                                                      // teardown — один раз, до снятия
}

/// Острова верхнего уровня — в порядке отрисовки snapshot'а (не по superview на момент появления): B объявлен вторым
/// (рисуется поверх A) → выше в subviews; C, вставленный между ними по объявлению, встаёт между ними и в зеркале.
@MainActor
@Test func topLevelIslandsKeepPaintOrder() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 100)) { $0.setContent(Stack()) }
  defer { loop.stop() }
  let a = try #require(label(view, "A"))
  let b = try #require(label(view, "B"))
  #expect(view.subviews.firstIndex(of: a)! < view.subviews.firstIndex(of: b)!)
  await Task { @UIActor in scene.setContent(Stack(third: true)) }.value
  #expect(await eventuallyOnMain {
    guard let c = label(view, "C"), let ia = view.subviews.firstIndex(of: a),
          let ic = view.subviews.firstIndex(of: c), let ib = view.subviews.firstIndex(of: b) else { return false }
    return ia < ic && ic < ib
  })
}

/// Смещение 600: видимо [600, 700), с запасом [400, 900) — строки 10…19; строка 0 ушла из кадра и спрятана.
@MainActor
@Test func culledIslandHidesAndKeepsItsView() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  let row0 = try #require(label(view, "row 0"))
  let sv = try #require(view.scrollViews.values.first)
  sv.contentOffset = CGPoint(x: 0, y: 600)
  #expect(await eventuallyOnMain { row0.isHidden && label(view, "row 15")?.isHidden == false })
  #expect(row0.superview === sv && row0.tag == 0)                          // culling — не teardown
  _ = scene
}

@MainActor
@Test func hostGesturesIgnoreTouchesInsideIslands() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  let a = try #require(label(view, "A"))
  let sv = try #require(view.scrollViews.values.first)
  #expect(view.ownsTouch(on: view) && view.ownsTouch(on: sv) && !view.ownsTouch(on: a))
  _ = scene
}

@MainActor
@Test func islandViewsTakePartInAccessibility() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.contains { ($0 as? UILabel)?.text == "A" } == true })
  let sv = try #require(view.scrollViews.values.first)
  #expect(sv.accessibilityElements?.contains { ($0 as? UILabel)?.text == "row 1" } == true)
  _ = scene
}

/// Остров, который UIKit находит hit-test'ом (UILabel касаний не принимает).
private struct Knob: UIViewRepresentable {
  @MainActor func makeUIView() -> UIView { UIView() }
  @MainActor func updateUIView(_ v: UIView) {}
}

/// Решение 8 плана 14: остров на весь host, над ним плашка с жестом (75…125) — касание острова под плашкой host'у, мимо
/// неё — острову.
@MainActor
@Test func touchOnAnIslandUnderAnOverlayGoesToTheHost() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) {
    $0.setContent(ZStack { Knob(); Rectangle(fill: .black).frame(height: 50).onTapGesture {} })
  }
  defer { loop.stop(); withExtendedLifetime(scene) {} }
  let knob = try #require(view.islandViews.values.first?.view)
  #expect(view.hitTest(CGPoint(x: 50, y: 100), with: nil) === view)
  #expect(view.hitTest(CGPoint(x: 50, y: 10), with: nil) === knob)
}

private struct Gated: View {
  var on: Bool
  var body: some View {
    VStack {
      Knob().allowsHitTesting(on).frame(height: 50)
      Badge(text: "L").frame(height: 20)
    }
  }
}

/// `.allowsHitTesting(false)` у острова: его UIView касаний не принимает; включили снова — принимает. Остров, который
/// касаний не принимает сам (UILabel), своё значение сохраняет — включённый, он съел бы тап строки под ним.
@MainActor
@Test func islandWithoutHitTestingTakesNoTouchesUntilEnabledAgain() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Gated(on: false)) }
  defer { loop.stop() }
  let knob = try #require(view.islandViews.values.first { !($0.view is UILabel) }?.view)
  let l = try #require(label(view, "L"))
  #expect(!knob.isUserInteractionEnabled && !l.isUserInteractionEnabled)
  await Task { @UIActor in scene.setContent(Gated(on: true)) }.value
  #expect(await eventuallyOnMain { knob.isUserInteractionEnabled })
  #expect(!l.isUserInteractionEnabled)
}

/// detach() снимает зеркало целиком: острова вне superview, словари пусты, accessibility host'а — уже не список сцены;
/// новый commit сцены зеркало не возвращает (наблюдатель снят).
@MainActor
@Test func detachDropsTheMirror() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(100, 200)) { $0.setContent(Page(text: "A")) }
  defer { loop.stop() }
  _ = view.accessibilityElements
  #expect(await eventuallyOnMain { view.accessibilityElements?.contains { ($0 as? UILabel)?.text == "A" } == true })
  let a = try #require(label(view, "A"))
  let row1 = try #require(label(view, "row 1"))
  view.detach()
  #expect(a.superview == nil && row1.superview == nil && view.scene == nil)
  #expect(a.tag == 1 && row1.tag == 1)                                     // teardown каждого — один раз
  #expect(view.islandViews.isEmpty && view.scrollViews.isEmpty && view.hostElements.isEmpty)
  #expect(view.accessibilityElements?.contains { ($0 as? UILabel)?.text == "A" } != true)
  await Task { @UIActor in scene.setContent(Page(text: "B")); scene.commit() }.value
  try? await Task.sleep(for: .milliseconds(50))
  #expect(view.islandViews.isEmpty && a.superview == nil && a.tag == 1)
}
#endif
