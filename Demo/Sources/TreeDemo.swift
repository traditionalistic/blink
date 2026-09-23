import Foundation   // sin
import QuartzCore   // CACurrentMediaTime
import Blink

/// 40 рядов × 50 ячеек (зеркало GridScene в TreeBenchmark): каждый кадр меняется spacing рядов → relayout 2k нод.
@UIActor final class TreeDemo {
  nonisolated let scene: Scene
  private var rows: [Int32] = []
  private var task: Task<Void, Never>?
  private var t0: Double = 0   // база отсчёта: см. start()

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1), root: .vstack)
  }

  func start() {
    guard task == nil else { return }
    if rows.isEmpty { buildGrid() }
    // Фаза — время от старта, а не абсолютный CACurrentMediaTime: у Float32 ulp на величине «секунды с
    // загрузки» (10^5…10^6) уже 8…31 мс, соседние тики схлопывались бы в одно значение, setLayout не менял бы
    // дерево, commit() возвращал бы false — кадр не рисуется и не попадает в fps.
    t0 = CACurrentMediaTime()
    // ponytail: тик по Task.sleep; планировщик кадров по vsync и коалесцирование — подпроект 3.
    // 4 мс, а не 8: fps в оверлее = min(частота commit'ов, vsync) — FrameLoop засчитывает кадр только когда
    // nextFrame вернул true, то есть на новом поколении snapshot'а. Период тика при 8 мс — это 8 мс + tick +
    // commit + leeway таймера, то есть заведомо больше 8.33 мс, и оверлей показывал бы ~105–115 даже когда
    // все стадии внутри бюджета. Вдвое более частый тик упирает fps в vsync, а не в собственный сон цикла.
    task = Task { @UIActor [weak self] in
      while !Task.isCancelled {
        // weak: без stop() цикл иначе держал бы себя вечно (задача владеет self, self — задачей).
        guard let self else { return }
        tick(Float(CACurrentMediaTime() - t0))
        scene.commit()
        try? await Task.sleep(for: .milliseconds(4), tolerance: .zero)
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
      var p = scene.tree.modelLayout(row)   // модель, не presentation: с идущей анимацией сеттер сравнивает с ней
      p.spacing = 2 + 2 * sin(t * 2 + Float(i) * 0.3)
      scene.tree.setLayout(row, p)
    }
  }
}
