#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

private struct Badge: UIViewRepresentable {
  let text: String
  @MainActor func makeUIView() -> UILabel { UILabel() }
  @MainActor func updateUIView(_ v: UILabel) { v.text = text }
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
  #expect(row0.superview === sv)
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
#endif
