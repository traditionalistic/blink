import Synchronization
import Blink

/// Плитка: цвет, радиус, размер, поворот и подъём зависят от on — всё анимируемое. Внешняя рамка ячейки фиксирована,
/// поэтому размер плитки не двигает соседей.
struct AnimTile: View, Equatable {
  let on: Bool
  var body: some View {
    Rectangle(fill: on ? RGBA(r: 0.95, g: 0.45, b: 0.3) : RGBA(r: 0.25, g: 0.5, b: 0.9), radius: on ? 6 : 3)
      .frame(width: on ? 28 : 18, height: on ? 28 : 18)
      .rotationEffect(.degrees(on ? 45 : 0))
      .offset(y: on ? -4 : 0)
  }
}

/// Шапка меняет высоту и радиус, 192 плитки — всё по фазе (кривая easings.net из AnimDemo); тап переключает плитку пружиной;
/// карточку тянут пальцем по прогнозу касания (predictedTouches) — она не отстаёт на кадр, наклоняется за ним и чуть
/// увеличивается, отпущенная возвращается пружиной. Цель жеста внутри трансформов: хит следует за наклоном.
/// Карточка — белая с наклонной полосой, обрезана скруглением 16: полоса режется краем и под наклоном карточки (форма clip'а, план 11).
struct AnimScreen: View {
  var phase: Bool
  @State private var flipped: Set<Int> = []
  @State private var drag = SIMD2<Float>.zero
  @State private var dragging = false

  var body: some View {
    VStack(spacing: 12) {
      Rectangle(fill: phase ? RGBA(r: 0.2, g: 0.25, b: 0.45) : RGBA(r: 0.4, g: 0.2, b: 0.3), radius: phase ? 24 : 8)
        .frame(height: phase ? 150 : 110)
      VStack(spacing: 4) {
        ForEach(0..<16) { r in
          HStack(spacing: 4) {
            ForEach(0..<12) { c in
              AnimTile(on: phase != flipped.contains(r * 12 + c))
                .frame(width: 28, height: 28)
                .onTapGesture {
                  withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { flipped.formSymmetricDifference([r * 12 + c]) }
                }
            }
          }
        }
      }
      ZStack {
        Rectangle(fill: .white)
        Rectangle(fill: RGBA(r: 0.95, g: 0.45, b: 0.3)).frame(width: 40, height: 200).rotationEffect(.degrees(30))
      }
      .frame(width: 160, height: 90)
      .cornerRadius(16)
        .onDrag(changed: { value in
                  if !dragging { withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { dragging = true } }
                  drag = value.predictedTranslation
                },
                ended: { _ in
                  withAnimation(.spring(response: 0.45, dampingFraction: 0.5)) { drag = .zero; dragging = false }
                })
        .rotationEffect(.degrees(drag.x / 12))
        .scaleEffect(dragging ? 1.06 : 1)
        .offset(x: drag.x, y: drag.y)
    }
    .padding(16)
  }
}

/// Каждые 1.2 с — setContent с другой фазой под очередную из 30 кривых easings.net (0.8 с); кадры между тиками —
/// vsync'и сцены (решение 6). Имя кривой оверлей читает с main — индекс в Atomic.
@UIActor final class AnimDemo {
  nonisolated let scene: Scene
  nonisolated let easingIndex = Atomic<UInt8>(0)
  private var task: Task<Void, Never>?
  private var phase = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  /// Кривая текущей фазы (для оверлея).
  nonisolated var easing: Easing { Easing(rawValue: easingIndex.load(ordering: .relaxed))! }

  func start() {
    guard task == nil else { return }
    scene.setContent(AnimScreen(phase: phase))      // тот же тип — обновление значения, @State плиток сохраняется
    task = Task { @UIActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1.2))
        // weak: без stop() цикл иначе держал бы себя вечно (задача владеет self, self — задачей).
        guard let self, !Task.isCancelled else { return }
        phase.toggle()
        let next = (easingIndex.load(ordering: .relaxed) + 1) % UInt8(Easing.allCases.count)
        easingIndex.store(next, ordering: .relaxed)
        withAnimation(.easing(easing, duration: 0.8)) { scene.setContent(AnimScreen(phase: phase)) }
      }
    }
  }

  func stop() { task?.cancel(); task = nil }
}
