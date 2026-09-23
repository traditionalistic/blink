public enum DisplayListBuilder {
  /// Render thread. Идемпотентна: `list` определяется snapshot (и атласом — мемоизацией растеризации).
  /// Исключение — ветка `.image`: `images.resolve` при первом обращении запускает фоновый декод (побочный
  /// эффект), и попадёт ли картинка в список, зависит от того, успел ли декод.
  /// Rect-op → тень (если есть), затем заливка/бордер; text-op → квад на глиф из атласа; image — Task 6.
  /// opacity умножает альфу каждого примитива (спек §6, v1).
  public static func build(_ s: FrameSnapshot, scale: Float = 1, glyphs: GlyphAtlas? = nil, images: ImageStore? = nil, into list: inout DisplayList) {
    list.reset()
    // Индексный цикл, а не for-in: в Debug for-in по ContiguousArray идёт через witness-корутину
    // `Collection.subscript`, и её кадр — malloc на элемент. Конкретный `s.ops[i]` — обычный getter.
    var i = 0
    while i < s.ops.count {
      let op = s.ops[i]
      i += 1
      switch op.kind {
      case .pushClip: list.pushClip(op.frame)
      case .popClip: list.popClip()
      case .rect:
        let p = s.paint[Int(op.paint)]
        let a = SIMD4<Float>(1, 1, 1, op.opacity)
        if p.hasShadow {
          list.addRect(RectInstance(origin: op.frame.origin + p.shadowOffset, size: op.frame.size, radii: p.radii,
                                    color0: p.shadowColor.simd * a, blur: p.shadowBlur))
        }
        if p.hasFill {
          list.addRect(RectInstance(origin: op.frame.origin, size: op.frame.size, radii: p.radii,
                                    color0: p.fill.simd * a, color1: p.gradientAxis == 0 ? nil : p.fill2.simd * a,
                                    borderColor: p.borderColor.simd * a, borderWidth: p.borderWidth,
                                    gradientAxis: Float(p.gradientAxis)))
        }
      case .text:
        guard let glyphs else { break }
        glyphs.prepare(scale: scale)   // идемпотентно; здесь единственное место, где атлас переходит на новый scale
        let run = s.texts[Int(op.paint)]
        let t = run.shaped
        if t.placedEpoch != glyphs.epoch { place(t, scale: scale, in: glyphs) }
        // Origin текста — к целому пикселю: субпиксель глифов посчитан относительно него (решение 5).
        let o = SIMD2((op.frame.origin.x * scale).rounded(), (op.frame.origin.y * scale).rounded())
        let a = SIMD4<Float>(1, 1, 1, op.opacity)
        let tint = run.color.simd * a
        let inv = 1 / scale
        // Локальная копия (COW, без аллокации): иначе каждый глиф — разыменование ссылки на класс.
        let placed = t.placed
        var g = 0
        while g < placed.count {
          let p = placed[g]
          g += 1
          list.addQuad(QuadInstance(origin: (o + p.origin) * inv, size: p.size * inv, uv0: p.uv0, uv1: p.uv1,
                                    tint: p.isColor ? a : tint, slot: glyphs.slot))
        }
      case .image:
        guard let images else { break }
        let (id, fit) = ImagePayload.decode(op.paint)
        let px = op.frame.size * scale
        guard let img = images.resolve(id, maxPixel: Int(max(px.x, px.y).rounded(.up))) else { break }
        var frame = op.frame
        if fit {   // вписать по центру с сохранением пропорций
          let k = min(op.frame.size.x / img.size.x, op.frame.size.y / img.size.y)
          let s = img.size * k
          frame = Rect(origin: op.frame.origin + (op.frame.size - s) / 2, size: s)
        }
        list.addQuad(QuadInstance(origin: frame.origin, size: frame.size, tint: SIMD4(1, 1, 1, op.opacity), slot: img.slot))
      case .pushScroll, .popScroll, .hit:
        // Сдвиг op-пространства и hit-test — Task 3 (ScrollOffsets, HitTester); здесь только держим switch
        // исчерпывающим, без трансляции координат.
        break
      }
    }
  }

  /// Размещение глифов текста при эпохе атласа: субпиксельная треть — от дробной части x, bbox — из атласа.
  /// Пишет render-thread-only кэш ShapedText.placed (решение 4).
  static func place(_ t: ShapedText, scale: Float, in atlas: GlyphAtlas) {
    t.placed.removeAll(keepingCapacity: true)
    var i = 0
    while i < t.glyphs.count {
      let g = t.glyphs[i]
      i += 1
      let px = g.position * scale
      let fx = px.x.rounded(.down)
      let sub = UInt8(min(2, Int((px.x - fx) * 3)))
      guard let e = atlas.resolve(font: g.font, glyph: g.id, sub: sub) else { continue }
      t.placed.append(PlacedGlyph(origin: SIMD2(fx, px.y.rounded()) + e.offset, size: e.size, uv0: e.uv0, uv1: e.uv1, isColor: e.isColor))
    }
    t.placedEpoch = atlas.epoch
  }
}
