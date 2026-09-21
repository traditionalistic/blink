import Foundation   // sin
import QuartzCore   // CACurrentMediaTime
import Blink

/// Та же сетка 40×50, что TreeDemo, но через View (зеркало BenchGrid в DeclarativeBenchmark): каждый тик —
/// setContent с новой фазой → полный rebuild 4081 нод → layout → snapshot.
struct Grid: View {
  var phase: Float
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<40) { r in
        HStack(spacing: 2 + 2 * sin(phase * 2 + Float(r) * 0.3)) {
          ForEach(0..<50) { c in
            Rectangle(fill: RGBA(r: 0.3 + Float(c) / 100, g: 0.5, b: 0.2 + Float(r) / 80),
                      radii: c % 4 == 0 ? SIMD4(repeating: 3) : .zero)
              .flexGrow(1)
          }
        }
        .frame(height: 18)
      }
    }
  }
}

@UIActor final class DeclarativeDemo {
  nonisolated let scene: Scene
  private var task: Task<Void, Never>?
  private var t0: Double = 0

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1), root: .zstack)
  }

  func start() {
    guard task == nil else { return }
    t0 = CACurrentMediaTime()   // elapsed, не абсолютное время: см. TreeDemo
    // ponytail: тик по Task.sleep 4 мс, как в TreeDemo; setContent сам планирует commit, явный commit() здесь —
    // чтобы стадии попали в этот же тик (плановый commit потом находит чистое дерево и стоит ~0).
    task = Task { @UIActor [weak self] in
      while !Task.isCancelled {
        // weak: без stop() цикл иначе держал бы себя вечно (задача владеет self, self — задачей).
        guard let self else { return }
        scene.setContent(Grid(phase: Float(CACurrentMediaTime() - t0)))
        scene.commit()
        try? await Task.sleep(for: .milliseconds(4), tolerance: .zero)
      }
    }
  }

  func stop() { task?.cancel(); task = nil }
}
