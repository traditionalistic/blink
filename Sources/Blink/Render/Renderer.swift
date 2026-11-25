import Metal
import os   // Logger: интерполяция OSLogMessage требует импорта в файле вызова
import simd

/// Текстура слоя кадра (решение 4 плана 12): занятая часть — size пикселей от левого верхнего угла.
struct LayerTexture {
  var texture: MTLTexture
  var depth: MTLTexture?
  var size: SIMD2<Int>
}

/// Как читать текстуру слоя или источник размытия (решение 4 плана 12): uv = origin + uv·size, зажатый в [lo, hi] —
/// занятую часть текстуры без полутекселя у края. step, sigma, radius, saturation — только у размытия; refraction, rim —
/// только у композита стекла (решение 3 плана 20, `glass_fragment`). Зеркало `Sampling` в Shaders.metal, 64 байта.
struct Sampling {
  var origin: SIMD2<Float>
  var size: SIMD2<Float>
  var lo: SIMD2<Float>
  var hi: SIMD2<Float>
  var step: SIMD2<Float> = .zero
  var sigma: Float = 0
  var radius: Int32 = 0
  var saturation: Float = 1
  var refraction: Float = 0
  var rim: Float = 0
  var _pad: Float = 0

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

/// Параметры эффекта слоя его фрагментной функции (решение 2 плана 20): зеркало `BlinkLayerEffect` в Shaders.metal и в
/// функциях приложения (там `pad` можно не объявлять), 64 байта — fragment buffer 6. size — рамка слоя, inset — от её угла
/// до рамки ноды, экранные points; time — время показа кадра, с, по модулю часа (Float: абсолютное время устройства за
/// дни работы теряет точность до десятков мс).
struct BlinkLayerEffect {
  var parameters: SIMD4<Float>
  var size: SIMD2<Float>
  var inset: SIMD2<Float>
  var time: Float
  var pad: SIMD3<Float> = .zero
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
  /// Композит подложки-стекла (решение 3 плана 20): преломление и кромка у края её формы.
  private let glassBlend: MTLRenderPipelineState
  /// Размытие (решение 4 плана 12): треугольник на весь viewport, без depth и blending.
  private let downsample: MTLRenderPipelineState
  private let blurPass: MTLRenderPipelineState
  /// Проход размытия: только цвет, содержимое вне viewport'а не нужно — выборки зажаты в занятую часть.
  private let fsPass = MTLRenderPassDescriptor()
  private let depthWrite: MTLDepthStencilState
  private let depthTestOnly: MTLDepthStencilState
  private let rects: RingBuffer
  private let quads: RingBuffer
  private let affines: RingBuffer
  private let shapes: RingBuffer
  /// Буфер стопов градиентов (решение 4 плана 19) и его таблица: новый — только когда таблица кадра сменилась
  /// (`gradientStops`). Не кольцо: прежний держат командные буферы в полёте (retained references), пока не отработают.
  private var stops: MTLBuffer
  private var stopsVersion: UInt64 = 0
  public let textures: TextureTable
  /// Внутри — несинхронизированные словари (кэш глифов, состояния картинок), которые мутирует `nextFrame`
  /// поставщика кадров: ресурсы одного Renderer'а ведёт не больше одного FrameSource одновременно.
  public let glyphs: GlyphAtlas
  public let images: ImageStore
  /// Текстуры слоёв (решение 4 плана 12).
  let pool: TexturePool
  /// Текстура слоя кадра по индексу слоя; nil — ещё не нарисован.
  private var layerTextures: ContiguousArray<LayerTexture?> = []
  /// Размытая копия слоя эффекта с `blur` > 0 (тень по альфе, Task 10 плана 21) по индексу слоя: texture(1) его функции.
  private var blurredTextures: ContiguousArray<LayerTexture?> = []
  private var depthTexture: MTLTexture?
  /// Один дескриптор на весь срок жизни: per-frame MTLRenderPassDescriptor() — это аллокация в горячем цикле.
  private let pass = MTLRenderPassDescriptor()
  /// Pipeline'ы эффектов слоя по функции (решение 2 плана 20, бандл — Task 10 плана 21): quad_vertex + функция из
  /// библиотеки Blink, иначе из библиотеки приложения, а с бандлом — из его библиотеки; nil — функции там нет (композит
  /// обычный, предупреждение в лог — один раз на функцию). Ключ — функция, а не id: id — индекс таблицы своего дерева, а
  /// Renderer может рисовать сцены разных деревьев.
  private var effectPipelines: [EffectFunction: MTLRenderPipelineState?] = [:]
  /// `default.metallib` бандлов (главного — у функций без бандла), загружается при первой функции из него; nil — его нет.
  private var libraries: [Bundle: MTLLibrary?] = [:]

  private struct FrameBuffers {
    let rects: MTLBuffer
    let quads: MTLBuffer
    let transforms: MTLBuffer
    let shapes: MTLBuffer
    let stops: MTLBuffer
  }

  public init(context: MetalContext) throws {
    self.context = context
    let d = context.device, lib = context.library
    textures = TextureTable(device: d)

    func pipeline(_ label: String, vertex: String, fragment: String, opaque: Bool) throws -> MTLRenderPipelineState {
      let consts = MTLFunctionConstantValues()
      var flag = opaque
      consts.setConstantValue(&flag, type: .bool, index: 0)
      let v = try lib.makeFunction(name: vertex, constantValues: consts)
      let f = try lib.makeFunction(name: fragment, constantValues: consts)
      return try d.makeRenderPipelineState(descriptor: Renderer.descriptor(label, vertex: v, fragment: f, opaque: opaque))
    }
    // ponytail: opaque pass без AA и blending, чтобы TBDR отбрасывал скрытые фрагменты.
    // Края непиксельных rect жёсткие. AA для opaque вернём, если это станет заметно.
    rectOpaque = try pipeline("rect.opaque", vertex: "rect_vertex", fragment: "rect_fragment", opaque: true)
    rectBlend = try pipeline("rect.blend", vertex: "rect_vertex", fragment: "rect_fragment", opaque: false)
    let quadFragment = textures.isBindless ? "quad_fragment" : "quad_bound_fragment"
    quadBlend = try pipeline("quad.blend", vertex: "quad_vertex", fragment: quadFragment, opaque: false)
    layerBlend = try pipeline("layer.blend", vertex: "quad_vertex", fragment: "layer_fragment", opaque: false)
    glassBlend = try pipeline("glass.blend", vertex: "quad_vertex", fragment: "glass_fragment", opaque: false)

    func fsPipeline(_ label: String, fragment: String) throws -> MTLRenderPipelineState {
      let desc = MTLRenderPipelineDescriptor()
      desc.label = label
      desc.vertexFunction = lib.makeFunction(name: "fs_vertex")
      desc.fragmentFunction = lib.makeFunction(name: fragment)
      desc.colorAttachments[0].pixelFormat = Renderer.colorFormat
      return try d.makeRenderPipelineState(descriptor: desc)
    }
    downsample = try fsPipeline("layer.downsample", fragment: "downsample_fragment")
    blurPass = try fsPipeline("layer.blur", fragment: "blur_fragment")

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
    stops = d.makeBuffer(length: MemoryLayout<GradientStop>.stride, options: .storageModeShared)!   // пустая таблица
    glyphs = GlyphAtlas(device: d, textures: textures)
    images = ImageStore(device: d, textures: textures)
    pool = TexturePool(device: d)

    pass.colorAttachments[0].storeAction = .store
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1
    fsPass.colorAttachments[0].loadAction = .dontCare; fsPass.colorAttachments[0].storeAction = .store
  }

  /// Pipeline в цель кадра или слоя: depth, premultiplied blending (opaque — без него).
  private static func descriptor(_ label: String, vertex: MTLFunction, fragment: MTLFunction,
                                 opaque: Bool) -> MTLRenderPipelineDescriptor {
    let desc = MTLRenderPipelineDescriptor()
    desc.label = label
    desc.vertexFunction = vertex
    desc.fragmentFunction = fragment
    desc.depthAttachmentPixelFormat = Renderer.depthFormat
    let ca = desc.colorAttachments[0]!
    ca.pixelFormat = Renderer.colorFormat
    ca.isBlendingEnabled = !opaque
    ca.sourceRGBBlendFactor = .one            // premultiplied
    ca.sourceAlphaBlendFactor = .one
    ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
    ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    return desc
  }

  /// Pipeline эффекта слоя с функцией fn (решение 2 плана 20) — из кэша; впервые — сборка: функция без бандла — из
  /// библиотеки Blink, иначе главного бандла; с бандлом — из его `default.metallib` (Task 10 плана 21). Нет её (или сборка
  /// упала) — nil навсегда и одно предупреждение в лог.
  /// ponytail: сборка — синхронно на render thread в кадре первого эффекта с этой функцией (без кэша шейдеров Metal — до
  /// десятков мс, рывок первого кадра). Апгрейд — асинхронная сборка с обычным композитом, пока pipeline не готов.
  private func effectPipeline(_ fn: EffectFunction) -> MTLRenderPipelineState? {
    if let p = effectPipelines[fn] { return p }
    let name = fn.name, b = fn.bundle ?? .main
    let lib = context.library
    var f = fn.bundle == nil ? lib.makeFunction(name: name) : nil
    if f == nil {
      if libraries[b] == nil { libraries[b] = .some(try? context.device.makeDefaultLibrary(bundle: b)) }
      f = libraries[b]??.makeFunction(name: name)
    }
    var p: MTLRenderPipelineState? = nil
    if let f, let v = lib.makeFunction(name: "quad_vertex") {
      do {
        p = try context.device.makeRenderPipelineState(descriptor: Renderer.descriptor("layer.effect", vertex: v, fragment: f,
                                                                                         opaque: false))
      } catch {
        Signposts.diagnostics.error("""
          layerEffect: pipeline \(name, privacy: .public) не собрался: \(String(describing: error), privacy: .public) \
          — обычный композит
          """)
      }
    } else {
      Signposts.diagnostics.error("""
        layerEffect: функции \(name, privacy: .public) нет в библиотеках (бандл \(b.bundlePath, privacy: .public)) \
        — обычный композит
        """)
    }
    effectPipelines[fn] = .some(p)
    return p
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
  /// `target` должен читаться шейдером (`.shaderRead`), когда у слоя 0 есть подложки (решение 3 плана 12: захват их
  /// читает цель кадра) — для `CAMetalLayer` это `framebufferOnly = false` (решение M7 финальной волны плана 12).
  public func encode(_ frame: FrameBatches, uniforms u: Uniforms, into commandBuffer: MTLCommandBuffer,
                     target: MTLTexture, clear: RGBA) {
    let buffers = FrameBuffers(rects: rects.write(frame.rects), quads: quads.write(frame.quads),
                               transforms: affines.write(frame.transforms), shapes: shapes.write(frame.shapes),
                               stops: gradientStops(frame.gradients, version: frame.gradientsVersion))
    layerTextures.removeAll(keepingCapacity: true)
    blurredTextures.removeAll(keepingCapacity: true)
    var i = 0
    while i < frame.layers.count { layerTextures.append(nil); blurredTextures.append(nil); i += 1 }
    i = 0
    while i < frame.steps.count {
      let step = frame.steps[i]
      i += 1
      switch step.kind {
      case .draw:
        draw(frame.segments[Int(step.index)], frame, buffers, u, commandBuffer, target: target, clear: clear)
      case .blur:
        let l = Int(step.index)
        guard let t = layerTextures[l] else { break }
        let b = blurChain(commandBuffer, source: t.texture, map: Sampling(texture: t), size: t.size,
                          sigma: frame.layers[l].blur * u.scale, saturation: 1)
        // У эффекта (тень по альфе, Task 10 плана 21) — копия рядом: функции нужны и слой, и его размытие.
        if frame.layers[l].effect != 0 { blurredTextures[l] = b } else { layerTextures[l] = b }
      case .capture:
        capture(Int(step.index), frame, u, commandBuffer, target: target)
      }
    }
    layerTextures.removeAll(keepingCapacity: true)
    blurredTextures.removeAll(keepingCapacity: true)
    pool.endFrame()
  }

  /// Буфер стопов таблицы g (решение 4 плана 19). Тот же, если в нём та же таблица: сравнение по версии
  /// (`RenderTree.gradientsVersion`, уникальна на процесс — таблицы разных деревьев одной длины не спутаются; решение I1
  /// финальной волны плана 19). Иначе — новый буфер (аллокация только при смене таблицы).
  private func gradientStops(_ g: ContiguousArray<GradientStop>, version: UInt64) -> MTLBuffer {
    guard !g.isEmpty, version != stopsVersion else { return stops }   // пуста — шейдер стопы не читает
    stops = g.withUnsafeBytes {
      context.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)!
    }
    stopsVersion = version
    return stops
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
        let t = pool.acquire(width: px.x, height: px.y, depth: true, exact: frame.layers[layer].effect != 0)
        layerTextures[layer] = LayerTexture(texture: t.color, depth: t.depth, size: px)
      }
      let t = layerTextures[layer]!
      color = t.texture
      depth = t.depth!
      size = t.size
      uu = Uniforms(viewport: rect.size, scale: u.scale, origin: rect.origin, scene: u.scene)   // сцена — кадра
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
    enc.setFragmentBuffer(b.stops, offset: 0, index: 5)   // стопы rect'ам; композит слоя кладёт сюда Sampling (.rect)
    let bindless = textures.isBindless
    var k = Int(seg.transparentStart)
    while bindless && k < Int(seg.transparentEnd) {   // таблица текстур — только проходам с квадами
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
        let slot = Int(frame.quads[Int(batch.start)].slot)
        guard let t = layerTextures[slot] else { continue }
        var s = Sampling(texture: t)
        if frame.layers[slot].backdrop {   // стекло (решение 3 плана 20); у материала — нули, layer_fragment их не читает
          s.refraction = frame.layers[slot].parameters.x
          s.rim = frame.layers[slot].parameters.y
        }
        enc.setFragmentTexture(t.texture, index: 0)
        enc.setFragmentBytes(&s, length: MemoryLayout<Sampling>.stride, index: 5)
      }
      if batch.kind != current {
        current = batch.kind
        switch batch.kind {
        case .rect:
          enc.setRenderPipelineState(rectBlend)
          enc.setVertexBuffer(b.rects, offset: 0, index: 0); enc.setFragmentBuffer(b.rects, offset: 0, index: 0)
          enc.setFragmentBuffer(b.stops, offset: 0, index: 5)   // после композита слоя там его Sampling
        case .quad:
          enc.setRenderPipelineState(quadBlend)
          enc.setVertexBuffer(b.quads, offset: 0, index: 0); enc.setFragmentBuffer(b.quads, offset: 0, index: 0)
        case .layer:
          enc.setRenderPipelineState(layerBlend)
          enc.setVertexBuffer(b.quads, offset: 0, index: 0); enc.setFragmentBuffer(b.quads, offset: 0, index: 0)
        }
      }
      if batch.kind == .layer {
        // Эффект слоя (решение 2 плана 20): его функция вместо layer_fragment, параметры — в буфер 6. Следующий батч
        // ставит свой pipeline заново (current = nil). Функции нет — остаётся обычный композит.
        let slot = Int(frame.quads[Int(batch.start)].slot)
        let l = frame.layers[slot]
        if l.effect != 0, let p = effectPipeline(frame.effectFunctions[Int(l.effect) - 1]) {
          var e = BlinkLayerEffect(parameters: l.parameters, size: l.rect.size, inset: l.inset,
                                   time: Float(frame.time.truncatingRemainder(dividingBy: 3600)))
          enc.setFragmentBytes(&e, length: MemoryLayout<BlinkLayerEffect>.stride, index: 6)
          // Размытая копия (тень по альфе, Task 10 плана 21) — texture(1), её карта со сдвигом копии — buffer 5; без
          // размытия — сам слой. Функции, которым она не нужна, их не читают.
          if let c = blurredTextures[slot] ?? layerTextures[slot] {
            var s = Sampling(texture: c)
            s.origin = -l.offset / l.rect.size * s.size
            enc.setFragmentTexture(c.texture, index: 1)
            enc.setFragmentBytes(&s, length: MemoryLayout<Sampling>.stride, index: 5)
          }
          enc.setRenderPipelineState(p)
          current = nil
        } else if l.backdrop, l.parameters != .zero {
          // Стекло (решение 3 плана 20): свой композит, параметры — в Sampling (выше).
          enc.setRenderPipelineState(glassBlend)
          current = nil
        }
      }
      setClip(batch.clip)
      if !bindless && batch.kind == .quad {
        drawBoundQuads(batch, frame.quads, into: enc)
      } else {
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(batch.count),
                           baseInstance: Int(batch.start))
      }
    }
    enc.endEncoding()
  }

  /// Tier 1 binds one texture per draw. Combine only adjacent quads so alpha blending
  /// keeps the same painter's order as the bindless path.
  private func drawBoundQuads(_ batch: Batch, _ instances: ContiguousArray<QuadInstance>,
                             into encoder: MTLRenderCommandEncoder) {
    let end = Int(batch.start + batch.count)
    var start = Int(batch.start)
    while start < end {
      let slot = instances[start].slot & 0x7fff_ffff
      var next = start + 1
      while next < end, instances[next].slot & 0x7fff_ffff == slot { next += 1 }
      if let texture = textures.texture(at: slot) {
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                               instanceCount: next - start, baseInstance: start)
      }
      start = next
    }
  }

  /// Захват подложки (решение 3 плана 12): рамка слоя-подложки из текущей цели родителя (кадр или текстура слоя) —
  /// пиксели под рамкой, за краем цели — крайний пиксель; размыть с насыщенностью.
  private func capture(_ index: Int, _ frame: FrameBatches, _ u: Uniforms, _ cb: MTLCommandBuffer, target: MTLTexture) {
    let layer = frame.layers[index]
    let parent = Int(layer.parent)
    let source: MTLTexture, origin: SIMD2<Float>, used: SIMD2<Float>
    if parent == 0 {
      source = target
      origin = u.origin
      used = SIMD2(Float(target.width), Float(target.height))
    } else {
      guard let p = layerTextures[parent] else { return }
      source = p.texture
      origin = frame.layers[parent].rect.origin
      used = SIMD2(Float(p.size.x), Float(p.size.y))
    }
    let full = SIMD2(Float(source.width), Float(source.height))
    let size = SIMD2(Int((layer.rect.size.x * u.scale).rounded()), Int((layer.rect.size.y * u.scale).rounded()))
    let map = Sampling(origin: (layer.rect.origin - origin) * u.scale / full,
                       size: SIMD2(Float(size.x), Float(size.y)) / full, lo: 0.5 / full, hi: (used - 0.5) / full)
    layerTextures[index] = blurChain(cb, source: source, map: map, size: size, sigma: layer.blur * u.scale,
                                     saturation: layer.saturation)
  }

  /// Размытие (решение 4 плана 12): источник по карте map (size пикселей) — уменьшение вдвое, пока σ/(2f) ≥ 2 px
  /// (f ≤ 16), затем раздельный Гаусс по уровню (горизонталь, потом вертикаль с насыщенностью). Возвращает текстуру
  /// уровня: композит растягивает её линейной фильтрацией. sigma — в пикселях источника.
  private func blurChain(_ cb: MTLCommandBuffer, source: MTLTexture, map: Sampling, size: SIMD2<Int>, sigma: Float,
                         saturation: Float) -> LayerTexture {
    var src = source, srcMap = map, w = size.x, h = size.y
    var f: Float = 1
    while f < 16, sigma / (f * 2) >= 2 {
      f *= 2
      w = (w + 1) / 2
      h = (h + 1) / 2
      let dst = pool.acquire(width: w, height: h, depth: false).color
      fsDraw(downsample, cb, from: src, into: dst, size: SIMD2(w, h), params: srcMap)
      src = dst
      srcMap = Sampling(texture: LayerTexture(texture: dst, depth: nil, size: SIMD2(w, h)))
    }
    let s = max(sigma / f, 0.3)
    // ponytail (M8 финальной волны плана 12): радиус зажат в 12 тапов — при f, упёршемся в потолок 16 (σ выше ~21 pt
    // на масштабе 3x, `blur(radius: 50)`), 3σ уровня превышает 12, и хвост ядра отрезается — размытие визуально
    // слабее запрошенного. Апгрейд-путь: поднять потолок f до 64 или увеличить порог тапов выше 12.
    let radius = Int32(min(12, (3 * s).rounded(.up)))
    var hMap = srcMap
    hMap.step = SIMD2(1 / Float(src.width), 0)
    hMap.sigma = s
    hMap.radius = radius
    let hTex = pool.acquire(width: w, height: h, depth: false).color
    fsDraw(blurPass, cb, from: src, into: hTex, size: SIMD2(w, h), params: hMap)
    var vMap = Sampling(texture: LayerTexture(texture: hTex, depth: nil, size: SIMD2(w, h)))
    vMap.step = SIMD2(0, 1 / Float(hTex.height))
    vMap.sigma = s
    vMap.radius = radius
    vMap.saturation = saturation
    let vTex = pool.acquire(width: w, height: h, depth: false).color
    fsDraw(blurPass, cb, from: hTex, into: vTex, size: SIMD2(w, h), params: vMap)
    return LayerTexture(texture: vTex, depth: nil, size: SIMD2(w, h))
  }

  /// Один проход размытия: треугольник на viewport size пикселей цели dst, источник — src по карте params.
  private func fsDraw(_ pipeline: MTLRenderPipelineState, _ cb: MTLCommandBuffer, from src: MTLTexture,
                      into dst: MTLTexture, size: SIMD2<Int>, params: Sampling) {
    fsPass.colorAttachments[0].texture = dst
    guard let enc = cb.makeRenderCommandEncoder(descriptor: fsPass) else { return }
    #if DEBUG
    enc.label = "blink.blur"
    #endif
    var p = params
    enc.setRenderPipelineState(pipeline)
    enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(size.x), height: Double(size.y), znear: 0, zfar: 1))
    enc.setFragmentTexture(src, index: 0)
    enc.setFragmentBytes(&p, length: MemoryLayout<Sampling>.stride, index: 0)
    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    enc.endEncoding()
  }

  func bindTextures(_ enc: MTLRenderCommandEncoder) { textures.bind(enc) }
}
