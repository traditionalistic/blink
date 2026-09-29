#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

@MainActor
@Test func keyboardOverlapAndRevealArithmetic() {
  let b = CGRect(x: 0, y: 0, width: 390, height: 844)
  #expect(BlinkHostView.keyboardInset(guide: CGRect(x: 0, y: 508, width: 390, height: 336), bounds: b) == 336)
  #expect(BlinkHostView.keyboardInset(guide: CGRect(x: 0, y: 844, width: 390, height: 336), bounds: b) == 0)   // спрятана
  #expect(BlinkHostView.revealDelta(fieldMaxY: 600, visibleBottom: 508) == 108)                      // 600 + 16 − 508
  #expect(BlinkHostView.revealDelta(fieldMaxY: 400, visibleBottom: 508) == 0)
}

/// Решение 4 плана 20: перекрытие по рамке клавиатуры на iPad (host 820 × 1180).
@MainActor
@Test func keyboardInsetOfDockedUndockedFloatingAndHiddenKeyboards() {
  let b = CGRect(x: 0, y: 0, width: 820, height: 1180)
  #expect(BlinkHostView.keyboardInset(guide: CGRect(x: 0, y: 800, width: 820, height: 380), bounds: b) == 380)   // пристыкована
  #expect(BlinkHostView.keyboardInset(guide: CGRect(x: 0, y: 500, width: 820, height: 300), bounds: b) == 680)   // отстыкована, поднята
  #expect(BlinkHostView.keyboardInset(guide: CGRect(x: 250, y: 900, width: 320, height: 250), bounds: b) == 0)   // плавающая
  #expect(BlinkHostView.keyboardInset(guide: CGRect(x: 0, y: 1180, width: 820, height: 0), bounds: b) == 0)      // спрятана
  #expect(BlinkHostView.keyboardInset(guide: .zero, bounds: b) == 0)                                             // рамки ещё нет
  #expect(BlinkHostView.keyboardInset(guide: CGRect(x: 0, y: -100, width: 820, height: 1400), bounds: b) == 1180)   // не больше host'а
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
/// из них в 0; keyboardWillChangeFrame таким host'ам без окна даёт 0 (keyboardInset(guide:bounds:) считает по bounds,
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

  /// Сцена не во весь экран (Slide Over, Split View, Stage Manager): окно сдвинуто вниз на 200, его низ — низ экрана.
  /// Кадр клавиатуры в уведомлении — в координатах экрана; из координат окна вышло бы 644 − 508 = 136.
  @Test func keyboardFrameIsConvertedFromScreenCoordinates() {
    let w = UIWindow(frame: CGRect(x: 0, y: 200, width: 390, height: 644))
    let view = BlinkHostView(frame: w.bounds)
    w.addSubview(view)
    defer { view.removeFromSuperview(); hideKeyboard() }
    showKeyboard()
    #expect(view.keyboardOverlap == 336)
  }

  /// Рамка guide сменилась без уведомления (отстыкованную тащат): вставка сцене сразу, без анимации; дробное
  /// расхождение не толкает; в блоке анимации UIKit (клавиатуры) — с его длительностью. Часы сцены стоят, кадров vsync
  /// нет — анимированная вставка застывает на старте.
  @Test func keyboardGuideMoveSetsTheInsetWithoutAnimation() async throws {
    let (view, scene, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Rectangle(fill: .white)) }
    loop.stop()
    await Task { @UIActor in let t = scene.animationStartTime(); scene.clock = { t } }.value
    view.keyboardGuideDidChange(CGRect(x: 0, y: 344, width: 390, height: 300))
    #expect(view.keyboardOverlap == 500)
    #expect(await eventually { scene.keyboardInset == 500 && !scene.source.isAnimating })
    view.keyboardGuideDidChange(CGRect(x: 0, y: 344.3, width: 390, height: 300))  // пиксельное округление guide
    #expect(view.keyboardOverlap == 500)
    view.keyboardGuideDidChange(CGRect(x: 35, y: 344, width: 320, height: 250))    // плавающая — не закрывает
    #expect(await eventually { scene.keyboardInset == 0 && !scene.source.isAnimating })
    UIView.animate(withDuration: 0.25) { view.keyboardGuideDidChange(CGRect(x: 0, y: 544, width: 390, height: 300)) }
    #expect(view.keyboardOverlap == 300)
    #expect(await eventually { scene.source.isAnimating && scene.keyboardInset == 0 })   // едет, стоит на старте
  }

  /// Проводка трекера: host в окне с нижней safe area, перекрытие от уведомления без настоящей клавиатуры — раскладка
  /// host'а читает рамку трекера (guide внизу, высота 0) и сбрасывает его в 0. Без чтения в layoutSubviews осталось бы
  /// 336, с usesBottomSafeArea guide стоял бы на safe area — её высота.
  @Test func hostLayoutReadsTheKeyboardTracker() {
    let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let vc = UIViewController()
    vc.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 0)
    w.rootViewController = vc
    w.isHidden = false
    let view = BlinkHostView(frame: w.bounds)
    vc.view.addSubview(view)
    defer { view.removeFromSuperview(); w.rootViewController = nil; w.isHidden = true; hideKeyboard() }
    w.layoutIfNeeded()
    #expect(view.safeAreaInsets.bottom >= 34)
    showKeyboard()
    #expect(view.keyboardOverlap == 336)
    view.setNeedsLayout()
    view.layoutIfNeeded()
    #expect(view.keyboardOverlap == 0)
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
