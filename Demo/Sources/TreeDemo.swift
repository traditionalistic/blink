import Foundation   // sin
import QuartzCore   // CACurrentMediaTime
import Blink

/// 40 рядов × 50 ячеек (зеркало GridScene в TreeBenchmark): каждый кадр меняется spacing рядов → relayout 2k нод.
@UIActor final class TreeDemo {
  nonisolated let scene: Scene
  private var rows: [Int32] = []
  private var task: Task<Void, Never>?

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1), root: .vstack)
  }

  func start() {
    guard task == nil else { return }
    if rows.isEmpty { buildGrid() }
    // ponytail: тик по Task.sleep; планировщик кадров по vsync и коалесцирование — подпроект 3.
    task = Task { @UIActor [self] in
      while !Task.isCancelled {
        tick(Float(CACurrentMediaTime()))
        scene.commit()
        try? await Task.sleep(for: .milliseconds(8))
      }
    }
  }

  func stop() { task?.cancel(); task = nil }

  private func buildGrid() {
    for r in 0..<40 {
      let row = scene.tree.makeNode(.frame, layout: LayoutProps(minSize: SIMD2(0, 18), maxSize: SIMD2(.infinity, 18)))
      let h = scene.tree.makeNode(.hstack, layout: LayoutProps(spacing: 2))
      scene.tree.appendChild(row, to: scene.root); scene.tree.appendChild(h, to: row)
      for c in 0..<50 {
        let cell = scene.tree.makeNode(.rect, layout: LayoutProps(flexGrow: 1),
                                       paint: PaintProps(fill: RGBA(r: 0.3 + Float(c) / 100, g: 0.5, b: 0.2 + Float(r) / 80),
                                                         radii: c % 4 == 0 ? SIMD4(repeating: 3) : .zero))
        scene.tree.appendChild(cell, to: h)
      }
      rows.append(h)
    }
  }

  private func tick(_ t: Float) {
    for (i, row) in rows.enumerated() {
      var p = scene.tree.layout[Int(row)]
      p.spacing = 2 + 2 * sin(t * 2 + Float(i) * 0.3)
      scene.tree.setLayout(row, p)
    }
  }
}
