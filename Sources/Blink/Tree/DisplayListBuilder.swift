public enum DisplayListBuilder {
  /// Render thread. Детерминирована по snapshot'у и сдвигам скроллов (и атласу — мемоизации растеризации).
  /// Исключение — ветка `.image`: `images.resolve` при первом обращении запускает фоновый декод (побочный эффект).
  /// `scrollDeltas[k]` — сдвиг op-пространства k-го скролла snapshot'а (ScrollOffsets.deltas); пусто — сдвиги под
  /// offset UIActor (headless-тесты). Текст и картинки вне текущего clip не рисуются, но готовятся (решение 4):
  /// глифы растеризуются в атлас, декод запрашивается — prefetch строк за краем скролла. Rect'ы режет scissor и,
  /// у скруглённых/повёрнутых clip'ов, форма (SDF в инстансе, план 11).
  /// opacity умножает альфу каждого примитива (спек §6); группы (.pushGroup) и подложки (.backdrop) — слои DisplayList
  /// (план 12), эффект слоя — группа с функцией (решение 2 плана 20).
  /// Преобразования (решение 4 плана 8): в начале кадра `list.transforms` — экранные преобразования snapshot'а под
  /// сдвиги скроллов, индекс у инстанса — индекс op'а; текст и картинки культятся по образу.
  /// `time` — время показа кадра (решение 3 плана 17): по нему анимированная картинка выбирает кадр, а
  /// `list.nextImageFrame` получает ближайшую смену кадра среди видимых. Видимое видео (решение 4) тянет по нему новый
  /// кадр из AVPlayerItemVideoOutput и попадает в `list.videos`. Затухание картинки (решение 4 плана 21) — тоже по
  /// нему: opacity квада × (time − shown) / duration, пока < 1, и `nextImageFrame` — этот же кадр (следующий строится).
  public static func build(_ s: FrameSnapshot, scale: Float = 1, glyphs: GlyphAtlas? = nil, images: ImageStore? = nil,
                           time: Double = 0, scrollDeltas: ContiguousArray<SIMD2<Float>> = [], into list: inout DisplayList) {
    list.reset()
    list.gradients = s.gradients
    list.gradientsVersion = s.gradientsVersion
    list.effectFunctions = s.effectFunctions
    list.time = time
    // Экран кадра (решение C1 финальной волны плана 12): слои не выходят за него дальше, чем на 3σ. Снимки, собранные
    // руками в тестах, оставляют viewport нулевым — там список остаётся неограниченным (list.screen == .infinite).
    if s.viewport.x > 0 && s.viewport.y > 0 { list.screen = Rect(origin: .zero, size: s.viewport) }
    if s.transforms.count > 1 { list.loadTransforms(s, deltas: scrollDeltas) }   // reset уже оставил [.identity]
    // Индексный цикл, а не for-in: в Debug for-in по ContiguousArray идёт через witness-корутину
    // `Collection.subscript`, и её кадр — malloc на элемент. Конкретный `s.ops[i]` — обычный getter.
    var i = 0
    var tinted = 0   // следующий тон шаблона в s.imageTints
    var faded = 0    // следующая длительность затухания в s.imageFades
    while i < s.ops.count {
      let op = s.ops[i]
      i += 1
      let frame = op.frame.offset(by: -list.translation)
      switch op.kind {
      case .pushClip:
        let scissor = op.transform == 0 ? frame : list.transforms[Int(op.transform)].bounds(frame)
        // Форма (решение 4 плана 11): скругление или неосевое экранное преобразование — край режет SDF, scissor — по
        // ограничивающему прямоугольнику; осевой прямоугольник режет scissor сам.
        var shape: ShapeClip? = nil
        var axisAligned = false
        if op.paint >= 0 {
          let info = s.clipShapes[Int(op.paint)]
          let screen = list.transforms[Int(info.transform)]
          axisAligned = screen.c0.y == 0 && screen.c1.x == 0
          if info.radii != .zero || !axisAligned {
            shape = ShapeClip(frame: info.frame.offset(by: -list.translation), radii: info.radii, screen: screen)
          }
        }
        // Осевая форма режет сама (SDF) — scissor не сужаем, а держим текущим (решение M2 финальной волны плана 11):
        // иначе каждый повторяющийся clip (аватарка строки List) заводит новый индекс scissor'а и рвёт батч квадов.
        // Повёрнутая форма остаётся на bbox-scissor'е (SDF там всё равно точный, сужение экономит фрагменты вне bbox).
        // ponytail: текст/картинки за краем осевой формы больше не отсекаются scissor'ом заранее — рисуются и режутся
        // SDF'ом во фрагментном шейдере (чуть больше фрагментов, зато батчи не рвутся). «Крест» — derived внутри
        // DisplayList.pushClip (решение M4).
        list.pushClip(shape != nil && axisAligned ? list.currentClip : scissor, shape: shape)
      case .popClip: list.popClip()
      case .pushScroll:
        let k = Int(op.paint)
        list.pushTranslation(k < scrollDeltas.count ? scrollDeltas[k] : s.scrolls[k].delta(s.scrolls[k].offset))
      case .popScroll: list.popTranslation()
      case .pushSticky: list.pushTranslation(SIMD2(0, -s.stickyShift(Int(op.paint), deltas: scrollDeltas)))
      case .popSticky: list.popTranslation()
      case .hit: break
      case .pushGroup: pushGroup(s, op, frame, scale, &list)
      case .popGroup:
        list.popGroup(scale: scale)
      case .backdrop:
        // Подложка (решение 6 плана 12): композит — по образу рамки; скругление или неосевое преобразование — форма
        // (SDF режет край композита), как у clip'а. У стекла (решение 3 плана 20) форма — всегда: из неё SDF края. Код —
        // здесь: вынос в @inline(never)-функцию, как pushGroup, стоил `effects 2k` +12 %.
        let e = s.effects[Int(op.paint)]
        let m = list.transforms[Int(op.transform)]
        let k = abs(m.c0.x * m.c1.y - m.c1.x * m.c0.y).squareRoot()
        let axisAligned = m.c0.y == 0 && m.c1.x == 0
        let glass = SIMD2(e.parameters.x, e.parameters.y)
        let shape = e.radii != .zero || !axisAligned || glass != .zero ? ShapeClip(frame: frame, radii: e.radii, screen: m) : nil
        list.addBackdrop(op.transform == 0 ? frame : m.bounds(frame), shape: shape, blur: e.blur * k,
                         saturation: e.saturation, opacity: op.opacity, scale: scale, glass: glass)
      case .rect:
        let xf = UInt32(op.transform)
        let p = s.paint[Int(op.paint)]
        let a = SIMD4<Float>(1, 1, 1, op.opacity)
        // ponytail: тень дуги — тень всей формы (v1-тень и так без рамки: у обводки — тень диска). Апгрейд — trim и
        // рамка в инстансе тени.
        if p.hasShadow {
          list.addRect(RectInstance(origin: frame.origin + p.shadowOffset, size: frame.size, radii: p.radii,
                                    color0: p.shadowColor.simd * a, blur: p.shadowBlur, transform: xf))
        }
        // Таблица (решение 4 плана 19): стопы вместо fill2, color1 — множитель opacity; флаги paint — те же биты style;
        // бит 5 — обводка по центру (заливка под полосой — до контура, Task 9 плана 21).
        if p.hasFill {
          let table = gradientInTable(p.gradient, s.gradients)
          let style = UInt32(p.gradientAxis) | UInt32(p.gradientFlags) | (p.centeredStroke ? 32 : 0)
            | (table ? UInt32(bitPattern: p.gradient) << 8 : 0)
          list.addRect(RectInstance(origin: frame.origin, size: frame.size, radii: p.radii, color0: p.fill.simd * a,
                                    color1: table ? a : p.gradientAxis == 0 ? nil : p.fill2.simd * a,
                                    borderColor: p.borderColor.simd * a, borderWidth: p.borderWidth, style: style,
                                    transform: xf, trimFrom: p.trimFrom, trimTo: p.trimTo))
        }
      case .text:
        let run = s.texts[Int(op.paint)]
        let t = run.shaped
        if let glyphs {
          glyphs.prepare(scale: scale)   // идемпотентно; здесь единственное место, где атлас переходит на новый scale
          // Префетч (решение 4 плана 5): глифы растеризуются в атлас независимо от clip'а — строки за краем скролла
          // готовы заранее. Culling ниже режет только рисование (квады и прямоугольники оформления), не прогрев.
          if t.placedEpoch != glyphs.epoch { place(t, scale: scale, in: glyphs) }
        }
        let xf = UInt32(op.transform)
        guard (xf == 0 ? frame : list.transforms[Int(xf)].bounds(frame)).intersects(list.currentClip) else { break }
        let a = SIMD4<Float>(1, 1, 1, op.opacity)
        let tint = run.color.simd * a
        // Оформление (решение 4 плана 15): фоны спанов — до глифов, подчёркивание/зачёркивание — после, в том же
        // op'е; оба прохода не зависят от атласа (headless-тесты без него видят только прямоугольники). Два
        // индексных прохода по одному массиву decorations (не разбит на группы по kind заранее) — дешевле сортировки,
        // decorations на обычный текст пусты. Culling — как у глифов, по рамке текста (guard выше).
        var d = 0
        while d < t.decorations.count {
          let dec = t.decorations[d]
          d += 1
          guard dec.kind == .background else { continue }
          list.addRect(RectInstance(origin: frame.origin + dec.rect.origin, size: dec.rect.size, radii: SIMD4(repeating: 2),
                                    color0: color(dec.color, tint, t.colors, a), transform: xf))
        }
        // Origin текста — к целому пикселю: субпиксель глифов посчитан относительно него (решение 5 плана 4).
        // ponytail: под трансформом глифы растеризованы в scale контекста — увеличенный текст мылится, а привязка
        // origin к пикселю op-пространства на экране ничего не значит. Апгрейд-путь: растеризовать глифы в
        // масштабе преобразования (scale · sqrt|det|) и привязывать к пикселю образ origin'а.
        let o = SIMD2((frame.origin.x * scale).rounded(), (frame.origin.y * scale).rounded())
        let inv = 1 / scale
        if let glyphs {
          // Локальная копия (COW, без аллокации): иначе каждый глиф — разыменование ссылки на класс.
          let placed = t.placed
          var g = 0
          while g < placed.count {
            let p = placed[g]
            g += 1
            list.addQuad(QuadInstance(origin: (o + p.origin) * inv, size: p.size * inv, uv0: p.uv0, uv1: p.uv1,
                                      tint: p.isColor ? a : color(p.color, tint, t.colors, a), slot: glyphs.slot, transform: xf))
          }
        }
        // Линии — от того же снапнутого origin, y и толщина — целыми пикселями (решение M7 финальной волны плана 15):
        // иначе полоса в 1 pt мылится на @3x и сидит до полпикселя мимо глифов. Не тоньше пикселя.
        d = 0
        while d < t.decorations.count {
          let dec = t.decorations[d]
          d += 1
          guard dec.kind != .background else { continue }
          let y = (o.y + (dec.rect.origin.y * scale).rounded()) * inv
          let h = max(1, (dec.rect.size.y * scale).rounded()) * inv
          list.addRect(RectInstance(origin: SIMD2(o.x * inv + dec.rect.origin.x, y), size: SIMD2(dec.rect.size.x, h),
                                    radii: .zero, color0: color(dec.color, tint, t.colors, a), transform: xf))
        }
      case .image:
        // Шаблон (решение 3 плана 21): растр белый, цвет — тон квада. До любого break: тоны идут подряд по op'ам.
        let template = ImagePayload.isTemplate(op.paint)
        var tint = SIMD4<Float>(1, 1, 1, op.opacity)
        if template {
          tint *= s.imageTints[tinted].simd
          tinted += 1
        }
        var fade: Float = 0   // затухание (решение 4 плана 21), тоже до любого break
        if ImagePayload.isFading(op.paint) {
          fade = s.imageFades[faded]
          faded += 1
        }
        guard let images else { break }
        let (id, fit) = ImagePayload.decode(op.paint)
        let xf = UInt32(op.transform)
        let visible = (xf == 0 ? frame : list.transforms[Int(xf)].bounds(frame)).intersects(list.currentClip)
        let video = ImagePayload.isVideo(op.paint)
        let resolved: ImageStore.Resolved?
        if video {
          // Видео (решение 4 плана 17): вне экрана кадры не тянутся; на экране — новый кадр на время показа.
          guard visible else { break }
          if !list.videos.contains(id) { list.videos.append(id) }   // слои одного плеера делят id — опрос один
          resolved = images.videos.resolve(id, time: time)
        } else {
          // ponytail: размер декода (maxPixel) не учитывает масштаб трансформа — увеличенная картинка мылится.
          // Апгрейд-путь: декодировать в масштабе преобразования (px · sqrt|det| у list.transforms[op.transform]).
          // Передекод под запрос крупнее и покрывающий запрос fill — в ImageStore.resolve (решение 4 плана 21).
          let px = frame.size * scale
          resolved = images.resolve(id, maxPixel: Int(max(px.x, px.y).rounded(.up)),
                                    fill: ImagePayload.isFill(op.paint) ? px : nil,
                                    animated: ImagePayload.isAnimated(op.paint), time: time, template: template,
                                    visible: visible)
        }
        guard let img = resolved, visible else { break }   // декод запрошен или готов, квад — только на экране
        list.nextImageFrame = min(list.nextImageFrame, img.next)   // вне экрана не тикает
        if fade > 0 {
          let k = Float((time - img.shown) / Double(fade))   // shown −∞ (не пропускалась) — k = ∞
          if k < 1 {
            tint.w *= max(k, 0)
            list.nextImageFrame = min(list.nextImageFrame, time)
          }
        }
        var f = frame, uv0 = img.uv0, uv1 = img.uv1
        if fit {   // вписать по центру с сохранением пропорций
          let k = min(frame.size.x / img.size.x, frame.size.y / img.size.y)
          let sz = img.size * k
          f = Rect(origin: frame.origin + (frame.size - sz) / 2, size: sz)
        } else if video || ImagePayload.isFill(op.paint) {
          // .fill (видео; `scaledToFill`, решение 2 плана 21): заполнить с сохранением пропорций, лишнее по центру срезают
          // uv — внутри uv картинки (у анимированной — её ячейка атласа).
          let k = max(frame.size.x / img.size.x, frame.size.y / img.size.y)
          let part = frame.size / (img.size * k)
          let span = uv1 - uv0
          uv0 += span * (1 - part) / 2
          uv1 = uv0 + span * part
        }
        // Поворот дорожки видео (решение I2 ревью Task 4): uv выше — в осях экрана, здесь — в оси текстуры; 90°/270°
        // меняют оси местами — это делает quad_vertex по биту 31 slot'а (uv0/uv1 сами поворот не выражают).
        var slot = img.slot
        switch img.turns {
        case 1: (uv0, uv1) = (SIMD2(uv0.y, 1 - uv0.x), SIMD2(uv1.y, 1 - uv1.x)); slot |= QuadInstance.transposeUV
        case 2: (uv0, uv1) = (1 - uv0, 1 - uv1)
        case 3: (uv0, uv1) = (SIMD2(1 - uv0.y, uv0.x), SIMD2(1 - uv1.y, uv1.x)); slot |= QuadInstance.transposeUV
        default: break
        }
        list.addQuad(QuadInstance(origin: f.origin, size: f.size, uv0: uv0, uv1: uv1, tint: tint, slot: slot,
                                  transform: xf))
      }
    }
    // Боковые таблицы идут в ногу с op'ами (SnapshotBuilder пишет их тем же порядком): расхождение — выход за индекс
    // на render-потоке у следующего снимка.
    assert(tinted == s.imageTints.count && faded == s.imageFades.count,
           "тоны \(tinted)/\(s.imageTints.count), затухания \(faded)/\(s.imageFades.count)")
  }

  /// Группа (решение 5 плана 12) или эффект слоя (решение 2 плана 20) op'а; frame — рамка op'а на экране без
  /// преобразования. Отдельно и не inline: код эффекта в теле цикла по op'ам стоил кадру без групп ≈ 1.5 ns на op
  /// (`display list + batches 2k` +4 %), а групп на кадр — десятки.
  @inline(never)
  private static func pushGroup(_ s: FrameSnapshot, _ op: FrameSnapshot.Op, _ frame: Rect, _ scale: Float,
                                _ list: inout DisplayList) {
    let e = s.effects[Int(op.paint)]
    let m = list.transforms[Int(op.transform)]
    // σ в экранных points (решение 5 плана 12): × масштаб экранного преобразования √|det|.
    let k = abs(m.c0.x * m.c1.y - m.c1.x * m.c0.y).squareRoot()
    if e.function != 0 {
      // Эффект слоя: слой — образ рамки ноды, раздутой на запас выборки (под трансформом — ограничивающий прямоугольник);
      // у размытой копии (`.contentShadow`) сдвиг — образ сдвига ноды.
      let wide = frame.insetBy(-e.inset)
      list.pushEffect(op.transform == 0 ? wide : m.bounds(wide), frame: op.transform == 0 ? frame : m.bounds(frame),
                      function: e.function, parameters: e.parameters, scale: scale, blur: e.blur * k,
                      offset: m.linear(e.offset))
      return
    }
    list.pushGroup(opacity: op.opacity, blur: e.blur * k)
  }

  /// Цвет спана или оформления (решение 4 плана 15): 0 — цвет текста (`tint` = paint.fill · opacity, уже готов),
  /// иначе — палитра `ShapedText.colors`, умноженная на ту же opacity `a`.
  @inline(__always)
  private static func color(_ k: UInt16, _ tint: SIMD4<Float>, _ palette: ContiguousArray<RGBA>, _ a: SIMD4<Float>) -> SIMD4<Float> {
    k == 0 ? tint : palette[Int(k)].simd * a
  }

  /// Id таблицы, который шейдер может читать (решение M2 финальной волны плана 19): заголовок `id − 1` в таблице и все
  /// его стопы (location заголовка — их число, ≥ 1) до её конца. `PaintProps.gradient` публичный — императивный id вне
  /// таблицы снимка (или на стопе) иначе увёл бы `gradient_at` за конец буфера. Сравнения во Float: NaN — false.
  @inline(__always)
  private static func gradientInTable(_ id: Int32, _ g: ContiguousArray<GradientStop>) -> Bool {
    guard id > 0 && Int(id) <= g.count else { return false }
    let n = g[Int(id) - 1].location
    return n >= 1 && Float(id - 1) + n < Float(g.count)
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
      t.placed.append(PlacedGlyph(origin: SIMD2(fx, px.y.rounded()) + e.offset, size: e.size, uv0: e.uv0, uv1: e.uv1,
                                  isColor: e.isColor, color: g.color))
    }
    t.placedEpoch = atlas.epoch
  }
}
