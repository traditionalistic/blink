import Blink

/// Две перекрытые плашки-круга: красная и синяя со сдвигом.
struct OverlapPair: View {
  var body: some View {
    ZStack(alignment: .topLeading) {
      Rectangle(fill: RGBA(r: 0.95, g: 0.3, b: 0.25), radius: 30).frame(width: 60, height: 60)
      Rectangle(fill: RGBA(r: 0.25, g: 0.45, b: 0.95), radius: 30).frame(width: 60, height: 60).offset(x: 30, y: 0)
    }
    .frame(width: 90, height: 60, alignment: .topLeading)   // ZStack 60 × 60 (offset раскладку не трогает) — у левого края
  }
}

/// Эффекты (план 12): слева пара с opacity 0.5 без группы (перекрытие темнее), справа — та же в compositingGroup (одна
/// прозрачность); надпись размывается по тапу (анимированный blur); панель с материалом таскается над цветными полосами —
/// подложка размывается на лету.
struct EffectsScreen: View {
  @State private var blurred = false
  @State private var drag = SIMD2<Float>.zero
  @State private var base = SIMD2<Float>.zero

  var body: some View {
    ZStack(alignment: .topLeading) {
      VStack(spacing: 0) {
        ForEach(0..<14) { i in Rectangle(fill: EffectsScreen.stripe(i)).frame(height: 64) }
      }
      VStack(alignment: .leading, spacing: 24) {
        Rectangle(fill: .clear).frame(height: 150)   // под оверлеем
        HStack(spacing: 40) {
          OverlapPair().opacity(0.5)
          OverlapPair().compositingGroup().opacity(0.5)
        }
        Text("Размыть").font(Font(size: 34, weight: 700)).padding(12)
          .blur(radius: blurred ? 6 : 0)
          .onTapGesture { withAnimation(.easeInOut(duration: 0.5)) { blurred.toggle() } }
      }
      .padding(Insets(leading: 24))
      ZStack { Text("Материал").font(Font(size: 20, weight: 600)) }
        .frame(width: 220, height: 120)
        .background(Material(radius: 20, tint: RGBA(r: 1, g: 1, b: 1, a: 0.3)), cornerRadius: 24)
        .onDrag(changed: { drag = $0.translation }, ended: { v in base += v.translation; drag = .zero })
        .offset(x: 80 + base.x + drag.x, y: 480 + base.y + drag.y)
    }
    .foregroundColor(RGBA(r: 0.1, g: 0.1, b: 0.12))
  }

  static func stripe(_ i: Int) -> RGBA {
    let h = Float(i % 7) / 7
    return RGBA(r: 0.5 + 0.5 * h, g: 0.9 - 0.5 * h, b: 0.4 + 0.3 * h)
  }
}

/// Сцена статична: commit'ы — от тапов, перетаскивания и vsync'ов анимации размытия.
@UIActor final class EffectsDemo {
  nonisolated let scene: Scene
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  func start() {
    guard !started else { return }
    started = true
    scene.setContent(EffectsScreen())
  }

  func stop() {}
}
