#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

/// Решение 1 плана 14: safe area host'а уходит сцене (физически: left → leading), отцепленная сцена возвращается к нулю.
/// Вставки UIKit считает только в окне — host лежит в view контроллера с additionalSafeAreaInsets.
@MainActor
@Test func hostForwardsItsSafeAreaToTheSceneAndDetachResetsIt() async throws {
  let (view, scene, loop) = try await host { $0.setContent(Rectangle(fill: .white)) }
  let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
  let vc = UIViewController()
  vc.additionalSafeAreaInsets = UIEdgeInsets(top: 20, left: 0, bottom: 10, right: 0)
  w.rootViewController = vc
  w.isHidden = false
  defer { loop.stop(); view.removeFromSuperview(); w.rootViewController = nil; w.isHidden = true }
  view.frame = w.bounds
  vc.view.addSubview(view)
  #expect(await eventuallyOnMain { w.layoutIfNeeded(); return view.safeAreaInsets.top >= 20 })
  let i = view.safeAreaInsets
  let want = Insets(top: Float(i.top), leading: Float(i.left), bottom: Float(i.bottom), trailing: Float(i.right))
  #expect(await eventually { scene.safeArea == want })
  view.detach()
  #expect(await eventually { scene.safeArea == .zero })
}
#endif
