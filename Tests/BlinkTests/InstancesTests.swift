import Testing
@testable import Blink

@Test func instanceLayoutsMatchShaderContract() {
  #expect(MemoryLayout<RectInstance>.stride == 112)
  #expect(MemoryLayout<RectInstance>.alignment == 16)
  #expect(MemoryLayout<QuadInstance>.stride == 64)
  #expect(MemoryLayout<Uniforms>.stride == 16)
  #expect(MemoryLayout<RectInstance>.offset(of: \.origin) == 0)
  #expect(MemoryLayout<RectInstance>.offset(of: \.size) == 8)
  #expect(MemoryLayout<RectInstance>.offset(of: \.radii) == 16)
  #expect(MemoryLayout<RectInstance>.offset(of: \.color0) == 32)
  #expect(MemoryLayout<RectInstance>.offset(of: \.color1) == 48)
  #expect(MemoryLayout<RectInstance>.offset(of: \.borderColor) == 64)
  #expect(MemoryLayout<RectInstance>.offset(of: \.borderWidth) == 80)
  #expect(MemoryLayout<RectInstance>.offset(of: \.blur) == 84)
  #expect(MemoryLayout<RectInstance>.offset(of: \.gradientAxis) == 88)
  #expect(MemoryLayout<RectInstance>.offset(of: \.depth) == 92)
  #expect(MemoryLayout<RectInstance>.offset(of: \.transform) == 96)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.origin) == 0)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.size) == 8)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.uv0) == 16)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.uv1) == 24)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.tint) == 32)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.slot) == 48)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.depth) == 52)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.transform) == 56)
  #expect(MemoryLayout<QuadInstance>.offset(of: \._pad) == 60)
  #expect(MemoryLayout<Uniforms>.offset(of: \.viewport) == 0)
  #expect(MemoryLayout<Uniforms>.offset(of: \.scale) == 8)
  #expect(MemoryLayout<Uniforms>.offset(of: \._pad) == 12)
  #expect(MemoryLayout<Affine2D>.stride == 24)
  #expect(MemoryLayout<Affine2D>.offset(of: \.c0) == 0)
  #expect(MemoryLayout<Affine2D>.offset(of: \.c1) == 8)
  #expect(MemoryLayout<Affine2D>.offset(of: \.t) == 16)
}

@Test func rgbaToSIMDIsStraightAlpha() {
  let c = RGBA(r: 1, g: 0.5, b: 0, a: 0.25)
  #expect(c.simd == SIMD4<Float>(1, 0.5, 0, 0.25))
  #expect(c.isOpaque == false)
  #expect(RGBA.white.isOpaque)
}
