import Foundation   // sin
import QuartzCore   // CACurrentMediaTime
import CoreGraphics
import ImageIO
import Blink

/// Зеркало LabelGrid из TextBenchmark (решение 14): 70 × 29 лейблов, spacing рядов плывёт по синусу.
struct LabelGrid: View {
  var phase: Float
  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<70) { r in
        HStack(spacing: 2 + 2 * sin(phase * 2 + Float(r) * 0.3)) {
          ForEach(0..<29) { c in Text("\(r * 29 + c)") }
        }.frame(height: 10.6)
      }
    }.font(Font(size: 8))
  }
}

/// Заголовок с эмодзи и картинкой над сеткой лейблов. Картинка — сгенерированный PNG (в демо нет ассетов).
struct TextScreen: View {
  var phase: Float
  var image: Data
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      LabelGrid(phase: phase)                                   // 742 pt; оверлей накрывает только левый верх
      HStack(spacing: 8) {
        Image(data: image).scaledToFit().frame(width: 36, height: 36)
        Text("Blink text 2k 👋 — шейпинг на UIActor, глифы в атласе на render thread")
          .lineLimit(2).font(Font(size: 14, weight: 600))     // lineLimit — метод Text, до модификаторов окружения
      }
      .padding(Insets(top: 4, leading: 8, bottom: 8, trailing: 8))
    }
    .foregroundColor(RGBA(r: 0.92, g: 0.92, b: 0.95))
  }
}

@UIActor final class TextDemo {
  nonisolated let scene: Scene
  private var task: Task<Void, Never>?
  private var t0: Double = 0
  private let image = TextDemo.makeImage()

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1), root: .zstack)
  }

  /// 64×64 PNG: горизонтальный градиент оранжевый → синий.
  nonisolated static func makeImage() -> Data {
    let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    for x in 0..<64 {
      let t = CGFloat(x) / 63
      ctx.setFillColor(CGColor(red: 1 - t, green: 0.5 - t * 0.3, blue: t, alpha: 1))
      ctx.fill(CGRect(x: x, y: 0, width: 1, height: 64))
    }
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
  }

  func start() {
    guard task == nil else { return }
    t0 = CACurrentMediaTime()
    // Тик 4 мс и явный commit, как в DeclarativeDemo.
    task = Task { @UIActor [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        scene.setContent(TextScreen(phase: Float(CACurrentMediaTime() - t0), image: image))
        scene.commit()
        try? await Task.sleep(for: .milliseconds(4), tolerance: .zero)
      }
    }
  }

  func stop() { task?.cancel(); task = nil }
}
