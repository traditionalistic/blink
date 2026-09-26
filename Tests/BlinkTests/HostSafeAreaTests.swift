#if canImport(UIKit)
import Testing
import UIKit
@testable import Blink

/// Решение 1 плана 14: safe area host'а уходит сцене (физически: left → leading) — по смене вставок и при attach сцены к
/// host'у, у которого вставки уже есть; отцепленная сцена возвращается к нулю. Вставки UIKit считает только в окне —
/// host лежит в view контроллера с additionalSafeAreaInsets.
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
  // Смена сцены на host'е в окне: вставки не меняются (safeAreaInsetsDidChange нет) — новую синхронизирует attach.
  let second = Scene(viewport: SIMD2(100, 100))
  await Task { @UIActor in second.setContent(Rectangle(fill: .white)); second.commit() }.value
  let loop2 = try view.attach(scene: second)
  defer { loop2.stop() }
  #expect(await eventually { second.safeArea == want && scene.safeArea == .zero })
  view.detach()
  #expect(await eventually { second.safeArea == .zero })
}
#endif
