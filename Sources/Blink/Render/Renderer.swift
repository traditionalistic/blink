import Metal
import simd

/// Только render thread. Держит pipelines, depth state, ring-буферы.
public final class Renderer: @unchecked Sendable {
  public static let colorFormat: MTLPixelFormat = .bgra8Unorm
  static let depthFormat: MTLPixelFormat = .depth32Float

  public let context: MetalContext
  private let rectOpaque: MTLRenderPipelineState
  private let rectBlend: MTLRenderPipelineState
  private let quadBlend: MTLRenderPipelineState
  private let depthWrite: MTLDepthStencilState
  private let depthTestOnly: MTLDepthStencilState
  private let rects: RingBuffer
  private let quads: RingBuffer
  private let uniforms: RingBuffer
  private let affines: RingBuffer
  private let shapes: RingBuffer
  public let textures: TextureTable
  /// Внутри — несинхронизированные словари (кэш глифов, состояния картинок), которые мутирует `nextFrame`
  /// поставщика кадров: ресурсы одного Renderer'а ведёт не больше одного FrameSource одновременно.
  public let glyphs: GlyphAtlas
  public let images: ImageStore
  private var depthTexture: MTLTexture?
  /// Один дескриптор на весь срок жизни: per-frame MTLRenderPassDescriptor() — это аллокация в горячем цикле.
  private let pass = MTLRenderPassDescriptor()

  public init(context: MetalContext) throws {
    self.context = context
    let d = context.device, lib = context.library

    func pipeline(_ label: String, vertex: String, fragment: String, opaque: Bool) throws -> MTLRenderPipelineState {
      let consts = MTLFunctionConstantValues()
      var flag = opaque
      consts.setConstantValue(&flag, type: .bool, index: 0)
      let v = try lib.makeFunction(name: vertex, constantValues: consts)
      let f = try lib.makeFunction(name: fragment, constantValues: consts)
      let desc = MTLRenderPipelineDescriptor()
      desc.label = label
      desc.vertexFunction = v
      desc.fragmentFunction = f
      desc.depthAttachmentPixelFormat = Renderer.depthFormat
      let ca = desc.colorAttachments[0]!
      ca.pixelFormat = Renderer.colorFormat
      ca.isBlendingEnabled = !opaque
      ca.sourceRGBBlendFactor = .one            // premultiplied
      ca.sourceAlphaBlendFactor = .one
      ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
      ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      return try d.makeRenderPipelineState(descriptor: desc)
    }
    // ponytail: opaque pass без AA и blending, чтобы TBDR отбрасывал скрытые фрагменты.
    // Края непиксельных rect жёсткие. AA для opaque вернём, если это станет заметно.
    rectOpaque = try pipeline("rect.opaque", vertex: "rect_vertex", fragment: "rect_fragment", opaque: true)
    rectBlend = try pipeline("rect.blend", vertex: "rect_vertex", fragment: "rect_fragment", opaque: false)
    quadBlend = try pipeline("quad.blend", vertex: "quad_vertex", fragment: "quad_fragment", opaque: false)

    let dw = MTLDepthStencilDescriptor()
    dw.depthCompareFunction = .less; dw.isDepthWriteEnabled = true
    depthWrite = d.makeDepthStencilState(descriptor: dw)!
    let dt = MTLDepthStencilDescriptor()
    dt.depthCompareFunction = .less; dt.isDepthWriteEnabled = false
    depthTestOnly = d.makeDepthStencilState(descriptor: dt)!

    rects = RingBuffer(device: d, label: "rects", initialLength: 4096 * MemoryLayout<RectInstance>.stride)
    quads = RingBuffer(device: d, label: "quads", initialLength: 4096 * MemoryLayout<QuadInstance>.stride)
    uniforms = RingBuffer(device: d, label: "uniforms", initialLength: 256)
    affines = RingBuffer(device: d, label: "transforms", initialLength: 256 * MemoryLayout<Affine2D>.stride)
    shapes = RingBuffer(device: d, label: "shapes", initialLength: 64 * MemoryLayout<ShapeClip>.stride)
    textures = TextureTable(device: d)
    glyphs = GlyphAtlas(device: d, textures: textures)
    images = ImageStore(device: d, textures: textures)

    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1
  }

  private func depthTexture(for target: MTLTexture) -> MTLTexture {
    if let t = depthTexture, t.width == target.width, t.height == target.height { return t }
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.depthFormat, width: target.width, height: target.height, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = context.device.supportsFamily(.apple1) ? .memoryless : .private
    let t = context.device.makeTexture(descriptor: desc)!
    depthTexture = t
    return t
  }

  /// Вызывающий держит в полёте не больше кадров, чем слотов у RingBuffer (3), иначе запись
  /// затрёт буфер, который ещё читает GPU. Этот гейт — семафор `inflight` в FrameLoop.
  public func encode(_ frame: FrameBatches, uniforms u: Uniforms, into commandBuffer: MTLCommandBuffer,
                     target: MTLTexture, clear: RGBA) {
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(clear.r), green: Double(clear.g), blue: Double(clear.b), alpha: Double(clear.a))
    pass.depthAttachment.texture = depthTexture(for: target)

    guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
    #if DEBUG
    enc.label = "blink.frame"   // String → NSString: аллокация, в Release не нужна
    #endif
    let rectBuf = rects.write(frame.rects)
    let quadBuf = quads.write(frame.quads)
    let uniBuf = uniforms.write(u)
    let xfBuf = affines.write(frame.transforms)
    let shapeBuf = shapes.write(frame.shapes)
    enc.setVertexBuffer(uniBuf, offset: 0, index: 1)
    enc.setVertexBuffer(xfBuf, offset: 0, index: 3)
    enc.setFragmentBuffer(uniBuf, offset: 0, index: 1)       // пиксель в точках для формы clip'а (решение 1 плана 11)
    enc.setFragmentBuffer(shapeBuf, offset: 0, index: 4)
    bindTextures(enc)

    let scale = u.scale
    var lastClip: Int32 = -1
    func setClip(_ clip: Int32) {
      if clip == lastClip { return }
      lastClip = clip
      let c = frame.clips[Int(clip)]
      let x = min(target.width, max(0, Int(c.x * scale))), y = min(target.height, max(0, Int(c.y * scale)))
      let w = min(target.width - x, Int((c.maxX * scale).rounded(.up)) - x)
      let h = min(target.height - y, Int((c.maxY * scale).rounded(.up)) - y)
      enc.setScissorRect(MTLScissorRect(x: x, y: y, width: max(0, w), height: max(0, h)))
    }

    enc.setDepthStencilState(depthWrite)
    enc.setRenderPipelineState(rectOpaque)
    enc.setVertexBuffer(rectBuf, offset: 0, index: 0)
    enc.setFragmentBuffer(rectBuf, offset: 0, index: 0)
    for b in frame.opaque {
      setClip(b.clip)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(b.count), baseInstance: Int(b.start))
    }

    enc.setDepthStencilState(depthTestOnly)
    var current: DisplayList.Kind? = nil
    for b in frame.transparent {
      if b.kind != current {
        current = b.kind
        switch b.kind {
        case .rect:
          enc.setRenderPipelineState(rectBlend)
          enc.setVertexBuffer(rectBuf, offset: 0, index: 0); enc.setFragmentBuffer(rectBuf, offset: 0, index: 0)
        case .quad:
          enc.setRenderPipelineState(quadBlend)
          enc.setVertexBuffer(quadBuf, offset: 0, index: 0); enc.setFragmentBuffer(quadBuf, offset: 0, index: 0)
        case .layer: continue
        }
      }
      setClip(b.clip)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(b.count), baseInstance: Int(b.start))
    }
    enc.endEncoding()
  }

  func bindTextures(_ enc: MTLRenderCommandEncoder) { textures.bind(enc) }
}
