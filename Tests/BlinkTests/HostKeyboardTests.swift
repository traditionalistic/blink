#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@MainActor
@Test func keyboardOverlapAndRevealArithmetic() {
  let b = CGRect(x: 0, y: 0, width: 390, height: 844)
  #expect(BlinkHostView.overlap(ofKeyboard: CGRect(x: 0, y: 508, width: 390, height: 336), in: b) == 336)
  #expect(BlinkHostView.overlap(ofKeyboard: CGRect(x: 0, y: 844, width: 390, height: 336), in: b) == 0)   // спрятана
  #expect(BlinkHostView.revealDelta(fieldMaxY: 600, visibleBottom: 508) == 108)                      // 600 + 16 − 508
  #expect(BlinkHostView.revealDelta(fieldMaxY: 400, visibleBottom: 508) == 0)
}

/// View острова, считающий себя первым ответчиком: фокус ввода без окна и клавиатуры.
private final class FocusedView: UIView { override var isFirstResponder: Bool { true } }

private struct Field: UIViewRepresentable {
  @MainActor func makeUIView() -> FocusedView { FocusedView() }
  @MainActor func updateUIView(_ v: FocusedView) {}
}

/// Форма 390 × 844: скролл, поле 44 внизу его контента (700…744); carousel — поле шириной 200 в горизонтальной
/// карусели; bar > 0 — полоса такой высоты под скроллом.
private struct Form: View {
  var bar: Float = 0
  var carousel = false
  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        Rectangle(fill: .white).frame(height: 700)
        if carousel {
          ScrollView(.horizontal) { Field().frame(width: 200, height: 44) }.frame(height: 44)
        } else {
          Field().frame(height: 44)
        }
      }
      if bar > 0 { Rectangle(fill: .white).frame(height: bar) }
    }
  }
}

/// Скролл фиксированной высоты 300 сверху, под ним пробел: поле (200…244) видно и над клавиатурой; корень
/// укорачивается за счёт пробела, скролл не сдвигается.
private struct Card: View {
  var body: some View {
    VStack(spacing: 0) {
      ScrollView { Rectangle(fill: .white).frame(height: 200); Field().frame(height: 44) }.frame(height: 300)
      Spacer()
    }
  }
}

/// Клавиатура 336 снизу экрана 844 (верх — 508), без анимации.
@MainActor private func showKeyboard() {
  NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
    UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 508, width: 390, height: 336)),
    UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
  ])
}

@MainActor private func hideKeyboard() {
  NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: [
    UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
  ])
}

/// Решение R2 доводки плана 13: уведомления клавиатуры глобальны и доходят до КАЖДОГО живого host'а, в том числе
/// маленьких host'ов других тестов (≤ 400, вне окна) — keyboardWillHide безусловно сбрасывает вставку сцены каждого
/// из них в 0; keyboardWillChangeFrame таким host'ам без окна даёт 0 (overlap(ofKeyboard:in:) считает по bounds,
/// а не по экрану — маленький bounds с клавиатурой screen-координат не пересекается), так что их не задевает не
/// уведомление, а геометрия. Между собой тесты этого файла идут по очереди, каждый кончается keyboardWillHide.
@Suite(.serialized) @MainActor struct HostKeyboardTests {
  @Test func keyboardNotificationsDriveSceneInset() async throws {
    let (view, scene, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Rectangle(fill: .white)) }
    defer { loop.stop() }
    showKeyboard()
    #expect(view.keyboardOverlap == 336)
    #expect(await eventually { scene.keyboardInset == 336 })
    hideKeyboard()
    #expect(view.keyboardOverlap == 0)
    #expect(await eventually { scene.keyboardInset == 0 })
  }

  /// Смена сцены при открытой клавиатуре: отцепленная отдаёт вставку, прицепленная сразу её получает.
  @Test func keyboardInsetFollowsTheAttachedScene() async throws {
    let (view, a, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Rectangle(fill: .white)) }
    defer { hideKeyboard() }
    showKeyboard()
    #expect(await eventually { a.keyboardInset == 336 })
    let b = Scene(viewport: SIMD2(390, 844))
    await Task { @UIActor in b.setContent(Rectangle(fill: .white)); b.commit() }.value
    loop.stop()
    let loop2 = try view.attach(scene: b)
    defer { loop2.stop() }
    #expect(await eventually { a.keyboardInset == 0 && b.keyboardInset == 336 })
    hideKeyboard()
    #expect(await eventually { b.keyboardInset == 0 })
  }

  /// Путь открытия поля целиком: остров с фокусом в скролле у низа host'а, клавиатура его закрывает — скролл едет.
  @Test func keyboardRevealsTheFocusedIsland() async throws {
    let (view, scene, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Form()) }
    defer { withExtendedLifetime(scene) {}; loop.stop(); hideKeyboard() }   // host держит сцену слабо
    let sv = try #require(view.scrollViews.values.first)
    #expect(view.islandViews.count == 1 && sv.frame.maxY == 844)
    showKeyboard()
    #expect(await eventuallyOnMain { sv.contentOffset.y > 0 })
  }

  /// Полоса под скроллом: низ скролла поднимается на всю вставку — после открытия и усадки вставки поле над низом
  /// скролла, а не под полосой.
  @Test func keyboardRevealTargetsTheShrunkScroll() async throws {
    let (view, scene, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Form(bar: 60)) }
    defer { withExtendedLifetime(scene) {}; loop.stop(); hideKeyboard() }   // host держит сцену слабо
    let sv = try #require(view.scrollViews.values.first)
    let field = try #require(view.islandViews.values.first?.view)
    #expect(sv.frame.maxY == 784)
    showKeyboard()
    #expect(await eventuallyOnMain { sv.frame.maxY == 448 && field.convert(field.bounds, to: view).maxY <= sv.frame.maxY })
  }

  /// Скролл фиксированной высоты над пробелом: поле уже над клавиатурой, усадка корня скролл не двигает — смещение 0
  /// и сразу по уведомлению, и после раскладки со вставкой.
  @Test func keyboardLeavesAVisibleFieldInAFixedHeightScrollAlone() async throws {
    let (view, scene, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Card()) }
    defer { withExtendedLifetime(scene) {}; loop.stop(); hideKeyboard() }
    let sv = try #require(view.scrollViews.values.first)
    #expect(sv.frame.maxY == 300 && view.islandViews.count == 1)
    showKeyboard()
    #expect(await eventually { scene.keyboardInset == 336 })
    view.syncMirror()   // проход после раскладки: геометрия зеркала не сменилась, и сам он мог не прийти
    #expect(sv.contentOffset.y == 0 && sv.frame.maxY == 300)
  }

  /// Клавиатура открылась, пока сцены нет: перекрытие host всё равно запомнил — прицепленная сцена сразу укорочена.
  @Test func sceneAttachedUnderAnOpenKeyboardGetsTheInset() async throws {
    let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    defer { hideKeyboard() }
    showKeyboard()
    #expect(view.keyboardOverlap == 336)
    let scene = Scene(viewport: SIMD2(390, 844))
    await Task { @UIActor in scene.setContent(Rectangle(fill: .white)); scene.commit() }.value
    let loop = try view.attach(scene: scene)
    defer { loop.stop() }
    #expect(await eventually { scene.keyboardInset == 336 })
  }

  /// Поле в горизонтальной карусели: едет вертикальный скролл снаружи, карусель по y не сдвигается.
  @Test func keyboardRevealScrollsTheNearestVerticalScroll() async throws {
    let (view, scene, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Form(carousel: true)) }
    defer { withExtendedLifetime(scene) {}; loop.stop(); hideKeyboard() }   // host держит сцену слабо
    let outer = try #require(view.scrollViews.values.first { $0.superview === view })
    let carousel = try #require(view.scrollViews.values.first { $0.superview === outer })
    showKeyboard()
    #expect(await eventuallyOnMain { outer.contentOffset.y > 0 })
    #expect(carousel.contentOffset.y == 0)
  }
}
#endif
