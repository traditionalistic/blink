import Testing
import Metal
@testable import Blink

@Test func ringBufferCyclesThroughSlotsAndGrows() throws {
  let ctx = try MetalContext.make()
  let ring = RingBuffer(device: ctx.device, label: "test", initialLength: 64, slots: 3)
  let a = ring.next(minimumLength: 16)
  let b = ring.next(minimumLength: 16)
  let c = ring.next(minimumLength: 16)
  let d = ring.next(minimumLength: 16)
  #expect(a !== b && b !== c && a !== c)
  #expect(a === d)
  let big = ring.next(minimumLength: 1000)
  #expect(big.length >= 1000)
  #expect(big.length >= 2 * 64)   // рост удвоением, не впритык
}

@Test func ringBufferWritesArrayBytes() throws {
  let ctx = try MetalContext.make()
  let ring = RingBuffer(device: ctx.device, label: "test", initialLength: 16, slots: 3)
  let items: ContiguousArray<Float> = [1, 2, 3, 4, 5]
  let buf = ring.write(items)
  let back = UnsafeBufferPointer(start: buf.contents().assumingMemoryBound(to: Float.self), count: 5)
  #expect(Array(back) == [1, 2, 3, 4, 5])
}
