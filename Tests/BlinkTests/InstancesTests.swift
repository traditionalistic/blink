import Testing
@testable import Blink

@Test func instanceLayoutsMatchShaderContract() {
  #expect(MemoryLayout<RectInstance>.stride == 96)
  #expect(MemoryLayout<RectInstance>.alignment == 16)
  #expect(MemoryLayout<QuadInstance>.stride == 64)
  #expect(MemoryLayout<Uniforms>.stride == 16)
  #expect(MemoryLayout<RectInstance>.offset(of: \.color1) == 48)
  #expect(MemoryLayout<RectInstance>.offset(of: \.depth) == 92)
  #expect(MemoryLayout<QuadInstance>.offset(of: \.slot) == 48)
}

@Test func rgbaToSIMDIsStraightAlpha() {
  let c = RGBA(r: 1, g: 0.5, b: 0, a: 0.25)
  #expect(c.simd == SIMD4<Float>(1, 0.5, 0, 0.25))
  #expect(c.isOpaque == false)
  #expect(RGBA.white.isOpaque)
}
