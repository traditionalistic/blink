import Testing
@testable import Blink

@Test func metalContextLoadsShaderLibrary() throws {
  let ctx = try MetalContext.make()
  #expect(ctx.library.functionNames.contains("blink_probe_vertex"))
}
