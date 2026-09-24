import Blink

/// Кнопка сцены: плашка с подписью, тап — действие. Подпись — элемент accessibility (Maestro тапает по ней).
struct DemoButton: View {
  let title: String
  let action: @UIActor () -> Void
  var body: some View {
    ZStack {
      Rectangle(fill: RGBA(r: 0.25, g: 0.3, b: 0.5), radius: 10)
      Text(title)
    }
    .frame(height: 44)
    .onTapGesture { action() }
    .flexGrow(1)
  }
}

/// Шапка под оверлеем, три кнопки, баннер (выезжает сверху под withAnimation) и столбец карточек: приходят слева с
/// opacity, уходят сжатием, соседи съезжают (FLIP) — всё под `.animation(.spring, value: items)`.
struct TransitionsScreen: View {
  @State private var items: [Int] = [0, 1, 2]
  @State private var next = 3
  @State private var banner = true

  var body: some View {
    VStack(spacing: 12) {
      Rectangle(fill: RGBA(r: 0.12, g: 0.12, b: 0.16)).frame(height: 150)
      HStack(spacing: 12) {
        DemoButton(title: "Добавить") { items.insert(next, at: 0); next += 1 }
        DemoButton(title: "Удалить") { if !items.isEmpty { items.removeLast() } }
        DemoButton(title: "Баннер") { withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { banner.toggle() } }
      }
      if banner {
        Rectangle(fill: RGBA(r: 0.95, g: 0.6, b: 0.25), radius: 14).frame(height: 60)
          .transition(.move(edge: .top).combined(with: .opacity))
      }
      VStack(spacing: 8) {
        ForEach(items, id: \.self) { i in
          Rectangle(fill: TransitionsScreen.color(i), radius: 10).frame(height: 44)
            .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                    removal: .scale.combined(with: .opacity)))
        }
      }
      .animation(.spring(response: 0.45, dampingFraction: 0.75), value: items)
    }
    .padding(16)
    .foregroundColor(RGBA(r: 0.95, g: 0.95, b: 0.97))
  }

  static func color(_ i: Int) -> RGBA {
    let h = Float(i % 8) / 8
    return RGBA(r: 0.4 + 0.5 * h, g: 0.7 - 0.4 * h, b: 0.9 - 0.3 * h)
  }
}

/// Сцена статична: commit'ы — от тапов и vsync'ов идущих анимаций.
@UIActor final class TransitionsDemo {
  nonisolated let scene: Scene
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  func start() {
    guard !started else { return }
    started = true
    scene.setContent(TransitionsScreen())
  }

  func stop() {}
}
