import Testing
@testable import Blink

/// Лист, чьи цвет и размер — из окружения корня. Equatable без входов: без смены окружения его body не зовётся.
private struct Swatch: View, Equatable {
  @Environment(\.layoutDirection) private var direction
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View {
    Rectangle(fill: direction == .rightToLeft ? .white : .black)
      .frame(width: Float(size.rawValue) + 1, height: reduceMotion ? 20 : 10)
  }
}

/// root → VStack → frame → rect.
@UIActor private func swatchRect(_ s: Scene) -> Int { Int(s.tree.children(of: s.tree.children(of: s.tree.children(of: s.root)[0])[0])[0]) }

@Test @UIActor func rootEnvironmentChangeRebuildsEquatableSubtree() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { Swatch() })
  s.commit()
  #expect(s.tree.paint[swatchRect(s)].fill == .black && s.tree.frames[swatchRect(s)].size == SIMD2(4, 10))
  s.updateEnvironment { e in
    e.layoutDirection = .rightToLeft; e.dynamicTypeSize = .accessibility5; e.accessibilityReduceMotion = true
  }
  s.commit()
  #expect(s.environment.layoutDirection == .rightToLeft && s.environment.dynamicTypeSize == .accessibility5)
  #expect(s.tree.paint[swatchRect(s)].fill == .white && s.tree.frames[swatchRect(s)].size == SIMD2(12, 20))
}

@UIActor private final class BodyLog { var calls = 0 }

/// Equatable-лист, считающий вызовы body (явный return — без result builder'а).
private struct Counted: View, Equatable {
  let log: BodyLog
  nonisolated static func == (a: Self, b: Self) -> Bool { true }
  var body: some View { log.calls += 1; return Rectangle(fill: .white) }
}

@Test @UIActor func unchangedEnvironmentIsQuiet() {
  let log = BodyLog()
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { Counted(log: log) })
  s.commit()
  s.updateEnvironment { $0.layoutDirection = .leftToRight }            // то же значение — ничего
  #expect(log.calls == 1 && s.commit() == false)
  s.updateEnvironment { $0.dynamicTypeSize = .xLarge }                 // другое — пересборка без Equatable-пропуска
  #expect(log.calls == 2)
}

@Test @UIActor func environmentBeforeContentAppliesToFirstBuild() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.setContent(VStack { Swatch() })
  s.commit()
  #expect(s.tree.paint[swatchRect(s)].fill == .white)
}

@Test @UIActor func modifierSlotsFollowRootChange() {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(VStack { Swatch() }.environment(\.foregroundColor, .white))    // слот модификатора — копия корня
  s.commit()
  s.updateEnvironment { $0.layoutDirection = .rightToLeft }
  s.commit()
  #expect(s.tree.paint[swatchRect(s)].fill == .white)
}
