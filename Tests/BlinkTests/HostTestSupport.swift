#if canImport(UIKit)
import UIKit
@testable import Blink

/// Ждёт (≤ 1 с), пока условие на UIActor не станет истинным: commit'ы из scrollDidChange и события из dispatch
/// приходят Task'ами.
func eventually(_ cond: @escaping @UIActor () -> Bool) async -> Bool {
  for _ in 0..<200 {
    if await Task(operation: { @UIActor in cond() }).value { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return false
}

/// То же для условия на main: зеркало UIKit обновляется прыжком на main после commit'а.
@MainActor func eventuallyOnMain(_ cond: () -> Bool) async -> Bool {
  for _ in 0..<200 {
    if cond() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return false
}

/// Контент строится внутри замыкания на UIActor: view-значение, созданное на main, в Swift 6 туда не передать.
/// Сцену вызывающий держит сам (`BlinkHostView.scene` слабый).
@MainActor
func host(size: SIMD2<Float> = SIMD2(100, 100), _ content: @escaping @UIActor @Sendable (Scene) -> Void) async throws
  -> (BlinkHostView, Scene, FrameLoop) {
  let view = BlinkHostView(frame: CGRect(x: 0, y: 0, width: CGFloat(size.x), height: CGFloat(size.y)))
  let scene = Scene(viewport: size)
  await Task { @UIActor in content(scene); scene.commit() }.value
  let loop = try view.attach(scene: scene)
  return (view, scene, loop)
}
#endif
