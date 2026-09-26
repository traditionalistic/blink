import Metal
import simd

/// Текстура слоя кадра (решение 4 плана 12): занятая часть — size пикселей от левого верхнего угла.
struct LayerTexture {
  var texture: MTLTexture
  var depth: MTLTexture?
  var size: SIMD2<Int>
}

/// Как читать текстуру слоя или источник размытия (решение 4 плана 12): uv = origin + uv·size, зажатый в [lo, hi] —
/// занятую часть текстуры без полутекселя у края. step, sigma, radius, saturation — только у размытия. Зеркало
/// `Sampling` в Shaders.metal, 64 байта.
struct Sampling {
  var origin: SIMD2<Float>
  var size: SIMD2<Float>
  var lo: SIMD2<Float>
  var hi: SIMD2<Float>
  var step: SIMD2<Float> = .zero
  var sigma: Float = 0
  var radius: Int32 = 0
  var saturation: Float = 1
  var _pad0: Float = 0
  var _pad1: Float = 0
  var _pad2: Float = 0

  init(origin: SIMD2<Float>, size: SIMD2<Float>, lo: SIMD2<Float>, hi: SIMD2<Float>) {
    self.origin = origin; self.size = size; self.lo = lo; self.hi = hi
  }

  /// Вся занятая часть текстуры t: uv слоя [0, 1] ложится на неё.
  init(texture t: LayerTexture) {
    let full = SIMD2(Float(t.texture.width), Float(t.texture.height))
    let used = SIMD2(Float(t.size.x), Float(t.size.y))
    self.init(origin: .zero, size: used / full, lo: 0.5 / full, hi: (used - 0.5) / full)
  }
}

/// Только render thread. Держит pipelines, depth state, ring-буферы, пул текстур слоёв.
public final class Renderer: @unchecked Sendable {
  public static let colorFormat: MTLPixelFormat = .bgra8Unorm
  static let depthFormat: MTLPixelFormat = .depth32Float

  public let context: MetalContext
  private let rectOpaque: MTLRenderPipelineState
  private let rectBlend: MTLRenderPipelineState
  private let quadBlend: MTLRenderPipelineState
  /// Композит слоя (решение 4 плана 12): quad_vertex + текстура слоя напрямую.
  private let layerBlend: MTLRenderPipelineState
  private let depthWrite: MTLDepthStencilState
  private let depthTestOnly: MTLDepthStencilState
  private let rects: RingBuffer
  private let quads: RingBuffer
  private let affines: RingBuffer
  private let shapes: RingBuffer
  public let textures: TextureTable
  /// Внутри — несинхронизированные словари (кэш глифов, состояния картинок), которые мутирует `nextFrame`
  /// поставщика кадров: ресурсы одного Renderer'а ведёт не больше одного FrameSource одновременно.
  public let glyphs: GlyphAtlas
  public let images: ImageStore
  /// Текстуры слоёв (решение 4 плана 12).
  let pool: TexturePool
  /// Текстура слоя кадра по индексу слоя; nil — ещё не нарисован.
  private var layerTextures: ContiguousArray<LayerTexture?> = []
  private var depthTexture: MTLTexture?
  /// Один дескриптор на весь срок жизни: per-frame MTLRenderPassDescriptor() — это аллокация в горячем цикле.
  private let pass = MTLRenderPassDescriptor()

  private struct FrameBuffers {
    let rects: MTLBuffer
    let quads: MTLBuffer
    let transforms: MTLBuffer
    let shapes: MTLBuffer
  }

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
    layerBlend = try pipeline("layer.blend", vertex: "quad_vertex", fragment: "layer_fragment", opaque: false)

    let dw = MTLDepthStencilDescriptor()
    dw.depthCompareFunction = .less; dw.isDepthWriteEnabled = true
    depthWrite = d.makeDepthStencilState(descriptor: dw)!
    let dt = MTLDepthStencilDescriptor()
    dt.depthCompareFunction = .less; dt.isDepthWriteEnabled = false
    depthTestOnly = d.makeDepthStencilState(descriptor: dt)!

    rects = RingBuffer(device: d, label: "rects", initialLength: 4096 * MemoryLayout<RectInstance>.stride)
    quads = RingBuffer(device: d, label: "quads", initialLength: 4096 * MemoryLayout<QuadInstance>.stride)
    affines = RingBuffer(device: d, label: "transforms", initialLength: 256 * MemoryLayout<Affine2D>.stride)
    shapes = RingBuffer(device: d, label: "shapes", initialLength: 64 * MemoryLayout<ShapeClip>.stride)
    textures = TextureTable(device: d)
    glyphs = GlyphAtlas(device: d, textures: textures)
    images = ImageStore(device: d, textures: textures)
    pool = TexturePool(device: d)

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
  /// Шаги кадра (решение 2 плана 12): проходы сегментов, размытие групп, захват подложек — в порядке `frame.steps`.
  public func encode(_ frame: FrameBatches, uniforms u: Uniforms, into commandBuffer: MTLCommandBuffer,
                     target: MTLTexture, clear: RGBA) {
    let buffers = FrameBuffers(rects: rects.write(frame.rects), quads: quads.write(frame.quads),
                               transforms: affines.write(frame.transforms), shapes: shapes.write(frame.shapes))
    layerTextures.removeAll(keepingCapacity: true)
    var i = 0
    while i < frame.layers.count { layerTextures.append(nil); i += 1 }
    i = 0
    while i < frame.steps.count {
      let step = frame.steps[i]
      i += 1
      switch step.kind {
      case .draw:
        draw(frame.segments[Int(step.index)], frame, buffers, u, commandBuffer, target: target, clear: clear)
      case .blur, .capture:
        break   // Task 3
      }
    }
    layerTextures.removeAll(keepingCapacity: true)
    pool.endFrame()
  }

  /// Проход сегмента (решение 2 плана 12): цель — кадр (слой 0) или текстура слоя; uniforms — кусок экрана цели.
  private func draw(_ seg: FrameBatches.Segment, _ frame: FrameBatches, _ b: FrameBuffers, _ u: Uniforms,
                    _ cb: MTLCommandBuffer, target: MTLTexture, clear: RGBA) {
    let layer = Int(seg.layer)
    var uu = u
    let color: MTLTexture, depth: MTLTexture, size: SIMD2<Int>
    if layer == 0 {
      color = target
      depth = depthTexture(for: target)
      size = SIMD2(target.width, target.height)
      pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(clear.r), green: Double(clear.g),
                                                          blue: Double(clear.b), alpha: Double(clear.a))
    } else {
      let rect = frame.layers[layer].rect
      if layerTextures[layer] == nil {
        let px = SIMD2(Int((rect.size.x * u.scale).rounded()), Int((rect.size.y * u.scale).rounded()))
        let t = pool.acquire(width: px.x, height: px.y, depth: true)
        layerTextures[layer] = LayerTexture(texture: t.color, depth: t.depth, size: px)
      }
      let t = layerTextures[layer]!
      color = t.texture
      depth = t.depth!
      size = t.size
      uu = Uniforms(viewport: rect.size, scale: u.scale, origin: rect.origin)
      pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    }
    pass.colorAttachments[0].texture = color
    pass.colorAttachments[0].loadAction = seg.load ? .load : .clear
    pass.depthAttachment.texture = depth
    guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
    #if DEBUG
    enc.label = layer == 0 ? "blink.frame" : "blink.layer"   // String → NSString: аллокация, в Release не нужна
    #endif
    if layer != 0 {
      enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(size.x), height: Double(size.y), znear: 0, zfar: 1))
    }
    enc.setVertexBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 1)
    enc.setFragmentBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 1)   // пиксель и сдвиг для формы clip'а
    enc.setVertexBuffer(b.transforms, offset: 0, index: 3)
    enc.setFragmentBuffer(b.shapes, offset: 0, index: 4)
    var k = Int(seg.transparentStart)
    while k < Int(seg.transparentEnd) {   // таблица текстур — только проходам с квадами
      if frame.transparent[k].kind == .quad { bindTextures(enc); break }
      k += 1
    }

    let scale = u.scale, origin = uu.origin
    var lastClip: Int32 = -1
    func setClip(_ clip: Int32) {
      if clip == lastClip { return }
      lastClip = clip
      let c = frame.clips[Int(clip)].offset(by: -origin)
      let x = min(size.x, max(0, Int(c.x * scale))), y = min(size.y, max(0, Int(c.y * scale)))
      let w = min(size.x - x, Int((c.maxX * scale).rounded(.up)) - x)
      let h = min(size.y - y, Int((c.maxY * scale).rounded(.up)) - y)
      enc.setScissorRect(MTLScissorRect(x: x, y: y, width: max(0, w), height: max(0, h)))
    }

    enc.setDepthStencilState(depthWrite)
    enc.setRenderPipelineState(rectOpaque)
    enc.setVertexBuffer(b.rects, offset: 0, index: 0)
    enc.setFragmentBuffer(b.rects, offset: 0, index: 0)
    k = Int(seg.opaqueStart)
    while k < Int(seg.opaqueEnd) {
      let batch = frame.opaque[k]
      k += 1
      setClip(batch.clip)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(batch.count),
                         baseInstance: Int(batch.start))
    }

    enc.setDepthStencilState(depthTestOnly)
    var current: DisplayList.Kind? = nil
    k = Int(seg.transparentStart)
    while k < Int(seg.transparentEnd) {
      let batch = frame.transparent[k]
      k += 1
      if batch.kind == .layer {
        // Слой без текстуры (живой, но ни одного прохода — все элементы под пустым clip'ом) не композитится.
        guard let t = layerTextures[Int(frame.quads[Int(batch.start)].slot)] else { continue }
        var s = Sampling(texture: t)
        enc.setFragmentTexture(t.texture, index: 0)
        enc.setFragmentBytes(&s, length: MemoryLayout<Sampling>.stride, index: 5)
      }
      if batch.kind != current {
        current = batch.kind
        switch batch.kind {
        case .rect:
          enc.setRenderPipelineState(rectBlend)
          enc.setVertexBuffer(b.rects, offset: 0, index: 0); enc.setFragmentBuffer(b.rects, offset: 0, index: 0)
        case .quad:
          enc.setRenderPipelineState(quadBlend)
          enc.setVertexBuffer(b.quads, offset: 0, index: 0); enc.setFragmentBuffer(b.quads, offset: 0, index: 0)
        case .layer:
          enc.setRenderPipelineState(layerBlend)
          enc.setVertexBuffer(b.quads, offset: 0, index: 0); enc.setFragmentBuffer(b.quads, offset: 0, index: 0)
        }
      }
      setClip(batch.clip)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(batch.count),
                         baseInstance: Int(batch.start))
    }
    enc.endEncoding()
  }

  func bindTextures(_ enc: MTLRenderCommandEncoder) { textures.bind(enc) }
}
