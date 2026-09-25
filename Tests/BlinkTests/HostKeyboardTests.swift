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

/// Высота 844 — больше, чем у host'ов других тестов (≤ 400): уведомление, дошедшее до них, их не задевает.
@MainActor
@Test func keyboardNotificationsDriveSceneInset() async throws {
  let (view, scene, loop) = try await host(size: SIMD2(390, 844)) { $0.setContent(Rectangle(fill: .white)) }
  defer { loop.stop() }
  NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
    UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 508, width: 390, height: 336)),
    UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
  ])
  #expect(view.keyboardOverlap == 336)
  #expect(await eventually { scene.keyboardInset == 336 })
  NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: [
    UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
  ])
  #expect(view.keyboardOverlap == 0)
  #expect(await eventually { scene.keyboardInset == 0 })
}
#endif
