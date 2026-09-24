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
  public var gradientAxis: Float       // 88  0 none, 1 горизонтально, 2 вертикально
  public var depth: Float              // 92  0 = ближе к зрителю, 1 = дальше
  public var transform: UInt32         // 96  индекс в FrameBatches.transforms (решение 4 плана 8), 0 — тождество
  public var _pad0: Float = 0          // 100 до stride 112: выравнивание float4 в MSL
  public var _pad1: Float = 0          // 104
  public var _pad2: Float = 0          // 108
  public init(origin: SIMD2<Float>, size: SIMD2<Float>, radii: SIMD4<Float> = .zero,
              color0: SIMD4<Float>, color1: SIMD4<Float>? = nil, borderColor: SIMD4<Float> = .zero,
              borderWidth: Float = 0, blur: Float = 0, gradientAxis: Float = 0, depth: Float = 0,
              transform: UInt32 = 0) {
    self.origin = origin; self.size = size; self.radii = radii
    self.color0 = color0; self.color1 = color1 ?? color0; self.borderColor = borderColor
    self.borderWidth = borderWidth; self.blur = blur; self.gradientAxis = gradientAxis; self.depth = depth
    self.transform = transform
  }
}

/// 64 байта. uv в [0,1] по текстуре слота `slot` из TextureTable.
@frozen public struct QuadInstance: Sendable {
  public var origin: SIMD2<Float>   // 0
  public var size: SIMD2<Float>     // 8
  public var uv0: SIMD2<Float>      // 16
  public var uv1: SIMD2<Float>      // 24
  public var tint: SIMD4<Float>     // 32
  public var slot: UInt32           // 48
  public var depth: Float           // 52
  public var transform: UInt32      // 56  индекс в FrameBatches.transforms (решение 4 плана 8), 0 — тождество
  public var _pad: Float = 0        // 60
  public init(origin: SIMD2<Float>, size: SIMD2<Float>, uv0: SIMD2<Float> = .zero, uv1: SIMD2<Float> = SIMD2(1, 1),
              tint: SIMD4<Float> = SIMD4(1, 1, 1, 1), slot: UInt32, depth: Float = 0, transform: UInt32 = 0) {
    self.origin = origin; self.size = size; self.uv0 = uv0; self.uv1 = uv1
    self.tint = tint; self.slot = slot; self.depth = depth; self.transform = transform
  }
}

/// 16 байт. viewport в points, scale = pixels per point.
@frozen public struct Uniforms: Sendable {
  public var viewport: SIMD2<Float>
  public var scale: Float
  public var _pad: Float = 0
  public init(viewport: SIMD2<Float>, scale: Float) { self.viewport = viewport; self.scale = scale }
}
