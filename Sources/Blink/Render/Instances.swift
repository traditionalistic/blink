import simd

@frozen public struct RGBA: Hashable, Sendable {
  public var r: Float, g: Float, b: Float, a: Float
  public init(r: Float, g: Float, b: Float, a: Float = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
  public static let white = RGBA(r: 1, g: 1, b: 1)
  public static let black = RGBA(r: 0, g: 0, b: 0)
  public static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)
  @inlinable public var simd: SIMD4<Float> { SIMD4(r, g, b, a) }
  @inlinable public var isOpaque: Bool { a >= 1 }
}

/// Зеркало `RectInstance` в Shaders.metal. Straight alpha, премультипликация в шейдере.
/// 112 байт. Меняешь поле здесь, меняй в MSL и в InstancesTests.
@frozen public struct RectInstance: Sendable {
  public var origin: SIMD2<Float>      // 0   points
  public var size: SIMD2<Float>        // 8
  public var radii: SIMD4<Float>       // 16  tl, tr, br, bl
  public var color0: SIMD4<Float>      // 32  fill / gradient start
  public var color1: SIMD4<Float>      // 48  gradient end (== color0 если axis == 0)
  public var borderColor: SIMD4<Float> // 64
  public var borderWidth: Float        // 80
  public var blur: Float               // 84  > 0: это тень, ширина размытия
  /// Вид градиента и флаги (решение 4 плана 19). Биты 0–2 — вид: 0 нет, 1 горизонтально, 2 вертикально (color0 → color1
  /// по заливке), 3 — угловой рамки (решение 2 плана 17: borderColor на 3 часах (+x) → color1 по часовой, как у
  /// SwiftUI), 4 — радиальный заливки (только таблица). Бит 3 — линейный в пространстве сцены (`Uniforms.scene`), бит 4 —
  /// круглые концы дуги. Биты 8–31 — индекс заголовка градиента в буфере стопов + 1 (id таблицы дерева); 0 — два цвета.
  /// С таблицей стопы (premultiplied) заменяют пару цветов, а color1 — множитель (1, 1, 1, opacity).
  public var style: UInt32             // 88
  public var depth: Float              // 92  0 = ближе к зрителю, 1 = дальше
  public var transform: UInt32         // 96  индекс в FrameBatches.transforms (решение 4 плана 8), 0 — тождество
  /// Индекс формы clip'а в FrameBatches.shapes (решение 2 плана 11); 0 — формы нет. Ставит DisplayList.
  public var shape: UInt32 = 0         // 100
  /// Дуга (решение 2 плана 17): доли окружности по часовой от 3 часов (+x), как у SwiftUI; `trimTo − trimFrom < 1` —
  /// рисуется только клин [trimFrom, trimTo] (≤ 0 — ничего), иначе форма целиком.
  public var trimFrom: Float = 0       // 104
  public var trimTo: Float = 1         // 108
  /// `shape` не параметр: DisplayList.addRect всегда его переопределяет (решение M4 финальной волны плана 11).
  public init(origin: SIMD2<Float>, size: SIMD2<Float>, radii: SIMD4<Float> = .zero,
              color0: SIMD4<Float>, color1: SIMD4<Float>? = nil, borderColor: SIMD4<Float> = .zero,
              borderWidth: Float = 0, blur: Float = 0, style: UInt32 = 0, depth: Float = 0,
              transform: UInt32 = 0, trimFrom: Float = 0, trimTo: Float = 1) {
    self.origin = origin; self.size = size; self.radii = radii
    self.color0 = color0; self.color1 = color1 ?? color0; self.borderColor = borderColor
    self.borderWidth = borderWidth; self.blur = blur; self.style = style; self.depth = depth
    self.transform = transform; self.trimFrom = trimFrom; self.trimTo = trimTo
  }
}

/// 64 байта. uv в [0,1] по текстуре слота `slot` из TextureTable. Бит 31 `slot` — `transposeUV`: uv угла квада
/// берётся по переставленным осям (поворот видео на 90°/270°); слот — биты 0–30.
@frozen public struct QuadInstance: Sendable {
  public static let transposeUV: UInt32 = 1 << 31
  public var origin: SIMD2<Float>   // 0
  public var size: SIMD2<Float>     // 8
  public var uv0: SIMD2<Float>      // 16
  public var uv1: SIMD2<Float>      // 24
  public var tint: SIMD4<Float>     // 32
  public var slot: UInt32           // 48
  public var depth: Float           // 52
  public var transform: UInt32      // 56  индекс в FrameBatches.transforms (решение 4 плана 8), 0 — тождество
  /// Индекс формы clip'а в FrameBatches.shapes (решение 2 плана 11); 0 — формы нет. Ставит DisplayList.
  public var shape: UInt32 = 0      // 60
  /// `shape` не параметр: DisplayList.addQuad всегда его переопределяет (решение M4 финальной волны плана 11).
  public init(origin: SIMD2<Float>, size: SIMD2<Float>, uv0: SIMD2<Float> = .zero, uv1: SIMD2<Float> = SIMD2(1, 1),
              tint: SIMD4<Float> = SIMD4(1, 1, 1, 1), slot: UInt32, depth: Float = 0, transform: UInt32 = 0) {
    self.origin = origin; self.size = size; self.uv0 = uv0; self.uv1 = uv1
    self.tint = tint; self.slot = slot; self.depth = depth; self.transform = transform
  }
}

/// Форма clip'а (решение 1 плана 11): скруглённый прямоугольник size с радиусами radii в своих локальных точках
/// (origin — (0, 0)) и обратное экранное преобразование — экран (points) → локальные точки. parent — объемлющая форма
/// (0 — нет). Зеркало `ShapeClip` в Shaders.metal (решение M5 финальной волны плана 11: имена совпадают — раньше MSL
/// структура называлась `ClipShape`, как и публичный API-enum). 64 байта. Индекс 0 буфера форм — `.none`, «формы нет».
@frozen public struct ShapeClip: Sendable {
  public var inverse: Affine2D          // 0
  public var size: SIMD2<Float>         // 24
  public var radii: SIMD4<Float>        // 32  tl, tr, br, bl
  public var parent: UInt32             // 48
  public var _pad0: UInt32 = 0          // 52
  public var _pad1: UInt32 = 0          // 56
  public var _pad2: UInt32 = 0          // 60
  public init(inverse: Affine2D, size: SIMD2<Float>, radii: SIMD4<Float>, parent: UInt32) {
    self.inverse = inverse; self.size = size; self.radii = radii; self.parent = parent
  }
  /// Форма рамки frame (точки op-пространства после сдвигов скроллов) под экранным преобразованием screen.
  /// nil — преобразование вырожденное: обращать нечего (и поддерево под ним невидимо).
  public init?(frame: Rect, radii: SIMD4<Float>, screen: Affine2D) {
    guard let inv = screen.inverted() else { return nil }
    self.init(inverse: Affine2D(c0: inv.c0, c1: inv.c1, t: inv.t - frame.origin), size: frame.size, radii: radii, parent: 0)
  }
  public static let none = ShapeClip(inverse: .identity, size: .zero, radii: .zero, parent: 0)
}

/// 32 байта. viewport — размер цели в points, origin — её левый верхний угол на экране (решение 4 плана 12: слой рисует
/// свой кусок экрана в свою текстуру в экранных координатах), scale = pixels per point. scene — размер сцены в points
/// (решение 4 плана 19, градиент сцены): у прохода кадра — его viewport, у слоя — viewport кадра.
@frozen public struct Uniforms: Sendable {
  public var viewport: SIMD2<Float>       // 0
  public var scale: Float                 // 8
  public var _pad: Float = 0              // 12
  public var origin: SIMD2<Float>         // 16
  public var scene: SIMD2<Float>          // 24
  public init(viewport: SIMD2<Float>, scale: Float, origin: SIMD2<Float> = .zero, scene: SIMD2<Float>? = nil) {
    self.viewport = viewport; self.scale = scale; self.origin = origin; self.scene = scene ?? viewport
  }
}

/// Запись буфера стопов (решение 4 плана 19, `RenderTree.gradients`): зеркало `GradientStop` в Shaders.metal, 32 байта.
/// Градиент — заголовок и за ним его стопы: у заголовка color — `_GradientEntry.header` (радиальный: центр x, центр y в
/// долях рамки, начальный и конечный радиусы в points; линейный по точкам: x0, y0, x1, y1 в долях; прочие — 0), location —
/// число стопов, dash/gap/phase — штрих обводки круга в points (Task 9 плана 21; 0 — нет); у стопа color —
/// premultiplied, location — доля в [0, 1], не убывает, штрих — 0. Штрих — в бывшем хвостовом паддинге (stride 32).
@frozen public struct GradientStop: Equatable, Sendable {
  public var color: SIMD4<Float>          // 0
  public var location: Float              // 16
  public var dash: Float                  // 20
  public var gap: Float                   // 24
  public var phase: Float                 // 28
  public init(color: SIMD4<Float>, location: Float, dash: Float = 0, gap: Float = 0, phase: Float = 0) {
    self.color = color; self.location = location; self.dash = dash; self.gap = gap; self.phase = phase
  }
}
