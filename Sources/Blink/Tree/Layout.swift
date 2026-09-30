extension RenderTree {
  /// Раскладывает поддерево `root` под `constraints`: пишет frames (в координатах родителя), layoutCache,
  /// снимает dirty-флаги. Чистая: результат зависит только от дерева, constraints и origin. Нода без dirty-флагов
  /// и с теми же constraints пропускается вместе с поддеревом (кэш, спек §5). Origin корня — `origin` (safe area
  /// сцены, решение 1 плана 14).
  public mutating func layout(root: Int32, constraints: BoxConstraints, origin: SIMD2<Float> = .zero) {
    textCache.nextGeneration()
    _ = layoutNode(root, constraints)
    frames[Int(root)].origin = origin
  }

  /// Возвращает размер и пишет frames[i].size; origin ноды ставит родитель после возврата.
  mutating func layoutNode(_ i: Int32, _ c: BoxConstraints) -> SIMD2<Float> {
    let n = Int(i)
    let flags = nodes[n].flags
    if flags.contains(.laidOut), flags.isDisjoint(with: .dirty), layoutCache[n] == c {
      return frames[n].size
    }
    let size: SIMD2<Float>
    switch nodes[n].kind {
    case .rect: size = c.biggest
    case .spacer: size = c.min                       // в стеке растёт через flexGrow, см. layoutStack
    case .text: size = layoutText(n, c)
    case .image:                                    // без intrinsic size (решение 8): как rect; символ — свой размер
      let own = layoutProps[n].maxSize              // (решение 3 плана 21, `Reconciler.image`)
      size = own.x.isFinite ? c.constrain(own) : c.biggest
    case .island:                                   // свой размер (решение 3 плана 16), без него — заполняет
      size = islandSizes[UInt32(bitPattern: nodes[n].payload)].map { c.constrain($0) } ?? c.biggest
    case .padding: size = layoutPadding(n, c)
    case .frame: size = layoutFrame(n, c)
    case .zstack, .effect: size = layoutZStack(n, c)   // эффект слоя (решение 2 плана 20) — обёртка, как .zstack
    case .hstack: size = layoutStack(n, c, main: 0)
    case .vstack: size = layoutStack(n, c, main: 1)
    case .scroll: size = layoutScroll(n, c)
    case .list: size = layoutList(n, c)
    case .free: preconditionFailure("layout свободного слота \(i)")
    }
    assert(size.x.isFinite && size.y.isFinite, "layout дал не-конечный размер у ноды \(i)")   // NaN/inf ломают clip и culling
    frames[n].size = size
    if nodes[n].flags.contains(.rightToLeft) { mirrorChildren(n, size) }
    layoutCache[n] = c
    nodes[n].flags.subtract(.dirty)
    nodes[n].flags.insert(.laidOut)
    return size
  }

  /// Первый ребёнок начиная с c, который участвует в раскладке: призраки уходящих нод (решение 2 плана 9) — нет,
  /// их frame остаётся последним (раскладка призрака заморожена, см. `NodeFlags.ghost`). `Reconciler.place`
  /// повторяет этот цикл у себя (почему — там).
  @inline(__always) func live(_ c: Int32) -> Int32 {
    var c = c
    while c != RenderTree.none && nodes[Int(c)].flags.contains(.ghost) { c = nodes[Int(c)].nextSibling }
    return c
  }

  /// Эффективный flexGrow ребёнка стека (решение 2 плана 16): свой, иначе — единственного живого ребёнка обёртки
  /// (`.zstack` или `.effect` с одним живым ребёнком, `.padding`, `.frame` без флагов и без своих границ — `.flexGrow`),
  /// вниз по цепочке. Frame-нода без флагов, но с границами (императивный ConstrainedBox) задаёт размер сама — flex ребёнка
  /// (скролла) через неё не идёт, как раньше. Payload обёртки (жест, доступность, safe area) не мешает. Без
  /// аллокаций; цепочки короткие.
  /// `main` — main-ось стека-родителя: рамка с заданным `max = ∞` по ней — flex 1 (идиома SwiftUI
  /// `.frame(maxWidth: .infinity)` делит свободное место стека); nil (ZStack) — без этого правила: такая рамка и в
  /// ослабленных constraints берёт всё предложенное.
  /// Рамка с флагами только поперёк `main` (`.frame(height: 44)` в HStack) и без своих границ по `main` — прозрачна, как
  /// рамка без флагов: её main-constraints проходят насквозь (`c.enforcing` с min 0 и max ∞), так что
  /// `.frame(maxWidth: .infinity).frame(height: 44)` и `.flexGrow(1).frame(height: 44)` делят место стека (решение M1
  /// финальной волны плана 16). ponytail: ZStack (`main: nil`) сквозь флаговую рамку не смотрит — у `.flexGrow(1)
  /// .frame(height: 44).background(…)` доля доходит до рамки, но обнимающий `Text` внутри остаётся своей ширины;
  /// `.frame(maxWidth: .infinity)` внутри берёт долю сам. Апгрейд — передавать main-ось стека через обёртки.
  /// Рамка соотношения сторон (`.aspectRatio`) задаёт размер сама — flex сквозь неё не идёт; накладка и подложка
  /// (`.overlay`/`.background { }`, решение 2 плана 21) пропускают flex базы (`passThrough`).
  @inline(__always) func effectiveFlexGrow(_ i: Int32, main: Int?) -> Float {
    var k = Int(i)
    while true {
      let g = layoutProps[k].flexGrow
      if g > 0 { return g }
      switch nodes[k].kind {
      case .zstack, .padding, .effect: break
      case .frame:
        let f = layoutProps[k].frameFlags
        if let m = main {
          typealias F = LayoutProps.FrameFlag
          if f & (m == 0 ? F.maxX : F.maxY) != 0, layoutProps[k].maxSize[m] == .infinity { return 1 }
          if f != 0, f & ~(m == 0 ? F.minY | F.maxY : F.minX | F.maxX) == 0,   // флаги только поперёк main
             layoutProps[k].minSize[m] == 0, layoutProps[k].maxSize[m] == .infinity { break }
        }
        guard f == 0, layoutProps[k].minSize == .zero, layoutProps[k].maxSize == SIMD2(repeating: .infinity) else { return 0 }
      default: return 0
      }
      let c = passThrough(k)
      guard c != RenderTree.none else { return 0 }
      k = Int(c)
    }
  }

  /// Ребёнок, сквозь которого обёртка k отдаёт стеку flex и приоритет: база накладки/подложки, иначе единственный живой;
  /// none — детей нет или их несколько.
  @inline(__always) func passThrough(_ k: Int) -> Int32 {
    if nodes[k].kind == .zstack && layoutProps[k].frameFlags != 0 { return base(k) }
    let c = live(nodes[k].firstChild)
    return c != RenderTree.none && live(nodes[Int(c)].nextSibling) == RenderTree.none ? c : RenderTree.none
  }

  /// База накладки (первый живой ребёнок) или подложки (последний живой) у zstack с этими флагами (решение 2 плана 21).
  func base(_ k: Int) -> Int32 {
    var c = live(nodes[k].firstChild)
    guard layoutProps[k].frameFlags & LayoutProps.FrameFlag.background != 0 else { return c }
    var last = c
    while c != RenderTree.none { last = c; c = live(nodes[Int(c)].nextSibling) }
    return last
  }

  /// Приоритет ребёнка стека (`.layoutPriority`, решение 2 плана 21): свой, иначе — ребёнка обёртки вниз по цепочке,
  /// как flex (`passThrough`): `.layoutPriority(1).padding(4)` ≡ `.padding(4).layoutPriority(1)`. 0 — не задан.
  func layoutPriority(_ i: Int32) -> Float {
    var k = Int(i)
    while true {
      let p = layoutProps[k].layoutPriority
      if p != 0 { return p }
      switch nodes[k].kind {
      case .zstack, .padding, .effect, .frame: break
      default: return 0
      }
      let c = passThrough(k)
      guard c != RenderTree.none else { return 0 }
      k = Int(c)
    }
  }

  /// RTL (решение 2 плана 10): дети уже расставлены слева направо — отразить их по ширине ноды (у скролла — по ширине
  /// контента, если он шире: первый ребёнок горизонтального — у правого края контента). Порядок стека, выравнивания,
  /// leading/trailing отступов и верхний левый угол обёрток зеркалятся этим одним шагом.
  private mutating func mirrorChildren(_ n: Int, _ size: SIMD2<Float>) {
    var w = size.x
    if nodes[n].kind == .scroll { w = max(w, scrolls[Int(nodes[n].payload)].contentSize.x) }
    var c = live(nodes[n].firstChild)
    while c != RenderTree.none {
      let k = Int(c)
      frames[k].origin.x = w - frames[k].origin.x - frames[k].size.x
      c = live(nodes[k].nextSibling)
    }
  }

  /// Intrinsic size текста под maxWidth = c.max.x, зажатый в constraints. Быстрый путь: у ноды уже есть shaped,
  /// подходящий этой ширине (та же wrapWidth, либо без переносов и влезает) — ни словаря, ни хеша строки.
  private mutating func layoutText(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    // Сырой makeNode(.text) без setText оставляет payload none: текста нет — нулевой размер под constraints.
    guard nodes[n].payload != RenderTree.none else { return c.constrain(.zero) }
    let t = Int(nodes[n].payload)
    let maxWidth = c.max.x
    if let s = texts[t].shaped, s.wrapWidth == maxWidth || (s.wrapWidth == .infinity && s.size.x <= maxWidth) {
      return c.constrain(s.size)
    }
    let s = textCache.shaped(texts[t].props, maxWidth: maxWidth)
    texts[t].shaped = s
    return c.constrain(s.size)
  }

  /// Отрицательный отступ по оси у ноды с записью safe area (расширение, решение 2 плана 14): ребёнок получает
  /// constraints шире и встаёт в (−left, −top), а размер ноды по этой оси — не меньше того, что ребёнок занял бы в её
  /// constraints: гибкое содержимое (child = c.max + e) даёт прежние c.max, фиксированное — свой размер. Иначе нода, чьё
  /// содержимое расширение не поглощает, уменьшалась бы, съезжала с края, и settleSafeArea колебался бы без конца.
  /// Обычный `.padding` с отрицательным отступом — `child + inset`, слот ужимается (наложение соседей, как у SwiftUI):
  /// правило только для нод с записью (payload ≠ none), решение I1 финальной волны плана 14.
  private mutating func layoutPadding(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let p = layoutProps[n].padding
    let inset = SIMD2(p.horizontal, p.vertical)
    let child = live(nodes[n].firstChild)
    guard child != RenderTree.none else { return c.constrain(inset) }
    assert(live(nodes[Int(child)].nextSibling) == RenderTree.none, "у \(nodes[n].kind) ноды \(n) больше одного ребёнка")
    let cc = BoxConstraints(min: pointwiseMax(c.min - inset, .zero), max: pointwiseMax(c.max - inset, .zero))
    let cs = layoutNode(child, cc)
    frames[Int(child)].origin = SIMD2(p.leading, p.top)
    var size = cs + inset
    if nodes[n].payload != RenderTree.none {   // запись safe area (_SafeAreaModifier)
      if inset.x < 0 { size.x = max(size.x, min(cs.x, c.max.x)) }
      if inset.y < 0 { size.y = max(size.y, min(cs.y, c.max.y)) }
    }
    return c.constrain(size)
  }

  /// Frame (решение 1 плана 16). Ось без флагов — Flutter ConstrainedBox: свои [min, max], зажатые в constraints
  /// родителя, ребёнок в 0. Ось с флагами — как у SwiftUI: предложение p = c.max (∞ — «нет предложения»); ребёнку —
  /// [0, clamp(p, min, max)]; рамка — clamp(p ?? ребёнок, min ?? ребёнок, max ?? ребёнок) (min > max — побеждает min),
  /// зажатая в c; ребёнок встаёт в ней по alignment. Нет ребёнка — ребёнок нулевого размера.
  private mutating func layoutFrame(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let f = layoutProps[n].frameFlags
    let child = live(nodes[n].firstChild)
    guard f != 0 else {   // без флагов (.flexGrow, императивный ConstrainedBox) — прежний путь, без лишней работы
      let cc = c.enforcing(min: layoutProps[n].minSize, max: layoutProps[n].maxSize)
      guard child != RenderTree.none else { return cc.biggest }
      assert(live(nodes[Int(child)].nextSibling) == RenderTree.none, "у \(nodes[n].kind) ноды \(n) больше одного ребёнка")
      let cs = layoutNode(child, cc)
      frames[Int(child)].origin = .zero
      return cc.constrain(cs)
    }
    if f & (LayoutProps.FrameFlag.aspectFit | LayoutProps.FrameFlag.aspectFill) != 0 { return layoutAspect(n, c, child) }
    let l = layoutProps[n]
    var cc = c.enforcing(min: l.minSize, max: l.maxSize)
    var k = 0
    while k < 2 {
      let minBit: UInt8 = k == 0 ? LayoutProps.FrameFlag.minX : LayoutProps.FrameFlag.minY, maxBit = minBit << 1
      if f & (minBit | maxBit) != 0 {
        let lo: Float = f & minBit != 0 ? l.minSize[k] : 0, hi: Float = f & maxBit != 0 ? l.maxSize[k] : .infinity
        cc.min[k] = 0
        cc.max[k] = max(lo, min(c.max[k], hi))   // c.max = ∞ и hi = ∞ — ∞ (без предложения)
      }
      k += 1
    }
    var cs = SIMD2<Float>.zero
    var size = cc.biggest
    if child != RenderTree.none {
      assert(live(nodes[Int(child)].nextSibling) == RenderTree.none, "у \(nodes[n].kind) ноды \(n) больше одного ребёнка")
      cs = layoutNode(child, cc)
      size = cc.constrain(cs)
    }
    var again = false
    k = 0
    while k < 2 {
      let minBit: UInt8 = k == 0 ? LayoutProps.FrameFlag.minX : LayoutProps.FrameFlag.minY, maxBit = minBit << 1
      if f & (minBit | maxBit) != 0 {
        let p = c.max[k].isFinite ? c.max[k] : cs[k]
        let lo = f & minBit != 0 ? l.minSize[k] : cs[k], hi = f & maxBit != 0 ? l.maxSize[k] : cs[k]
        size[k] = min(max(max(lo, min(p, hi)), c.min[k]), c.max[k])
        // Без предложения min раздвинул рамку шире ребёнка: предложить ему размер рамки (SwiftUI так ставит ребёнка) —
        // жадный (rect, картинка, остров, скролл) в [0, ∞] дал бы 0. Обнимающий останется своего размера.
        if !c.max[k].isFinite && size[k] > cs[k] && child != RenderTree.none { cc.max[k] = size[k]; again = true }
      }
      k += 1
    }
    if again {
      cs = layoutNode(child, cc)
      k = 0
      while k < 2 {
        let bits: UInt8 = k == 0 ? LayoutProps.FrameFlag.minX | LayoutProps.FrameFlag.maxX
                                 : LayoutProps.FrameFlag.minY | LayoutProps.FrameFlag.maxY
        if f & bits == 0 { size[k] = min(max(cs[k], cc.min[k]), cc.max[k]) }
        k += 1
      }
    }
    if child != RenderTree.none { frames[Int(child)].origin = (size - cs) * l.alignment }
    return size
  }

  /// Соотношение сторон (решение 2 плана 21, `.aspectRatio`): предложение p = c.max; ребёнку — [0, наибольший (fit)
  /// или наименьший покрывающий (fill) прямоугольник с r = ширина / высота в p]. Ось без предела (строка List) — из
  /// ограниченной; обе без предела (или r не > 0) — ребёнку p как есть, соотношение не действует. Нода — размер ребёнка,
  /// зажатый в c, ребёнок по центру: fill вылезает за c поровну с краёв, как у SwiftUI (обрезает `.clipped()`).
  private mutating func layoutAspect(_ n: Int, _ c: BoxConstraints, _ child: Int32) -> SIMD2<Float> {
    let r = layoutProps[n].aspectRatio
    let fill = layoutProps[n].frameFlags & LayoutProps.FrameFlag.aspectFill != 0
    var p = c.max
    if r > 0 && r.isFinite {
      switch (p.x.isFinite, p.y.isFinite) {
      case (true, true):
        let w = fill ? max(p.x, p.y * r) : min(p.x, p.y * r)
        p = SIMD2(w, w / r)
      case (true, false): p.y = p.x / r
      case (false, true): p.x = p.y * r
      case (false, false): break
      }
    }
    // Без ребёнка — как frame без ребёнка: ось без предела (обе при негодном r) — min, не ∞.
    guard child != RenderTree.none else { return c.constrain(BoxConstraints(min: .zero, max: p).biggest) }
    assert(live(nodes[Int(child)].nextSibling) == RenderTree.none, "у \(nodes[n].kind) ноды \(n) больше одного ребёнка")
    let cs = layoutNode(child, BoxConstraints(min: .zero, max: p))
    let size = c.constrain(cs)
    frames[Int(child)].origin = (size - cs) / 2
    return size
  }

  /// ZStack: дети — в ослабленных constraints (min 0). Единственный flex-ребёнок (решение 2 плана 16) — в
  /// constraints как есть: обёртка `.opacity`/`.background`/жеста над `.flexGrow` отдаёт ему долю стека целиком.
  /// С флагом накладки/подложки — `layoutOverlay`.
  private mutating func layoutZStack(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    if layoutProps[n].frameFlags != 0 { return layoutOverlay(n, c) }
    let first = live(nodes[n].firstChild)
    let single = first != RenderTree.none && live(nodes[Int(first)].nextSibling) == RenderTree.none
    let cc = single && effectiveFlexGrow(first, main: nil) > 0 ? c : BoxConstraints(min: .zero, max: c.max)
    var size = c.min
    var child = first
    while child != RenderTree.none {
      size = pointwiseMax(size, layoutNode(child, cc))
      child = live(nodes[Int(child)].nextSibling)
    }
    size = c.constrain(size)
    let align = layoutProps[n].alignment
    child = live(nodes[n].firstChild)
    while child != RenderTree.none {
      let k = Int(child)
      frames[k].origin = (size - frames[k].size) * align
      child = live(nodes[k].nextSibling)
    }
    return size
  }

  /// Накладка и подложка (решение 2 плана 21, `.overlay`/`.background { }`): база (`base`) меряется, как единственный
  /// ребёнок ZStack, и задаёт размер ноды; остальные дети — в [0, размер базы], встают в её рамке по alignment. База —
  /// в левом верхнем углу ноды, как содержимое прочих обёрток-модификаторов (нода больше базы только под min родителя).
  /// ponytail: база — одна нода; база без ноды (`if` без ветки) или из нескольких (ForEach) — базой считается крайняя
  /// нода по порядку, накладка тогда меряется сама. Апгрейд — счётчик нод базы в payload обёртки.
  private mutating func layoutOverlay(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let b = base(n)
    guard b != RenderTree.none else { return c.min }
    let cc = effectiveFlexGrow(b, main: nil) > 0 ? c : BoxConstraints(min: .zero, max: c.max)
    let bs = layoutNode(b, cc)
    frames[Int(b)].origin = .zero
    let oc = BoxConstraints(min: .zero, max: bs)
    let align = layoutProps[n].alignment
    var child = live(nodes[n].firstChild)
    while child != RenderTree.none {
      let k = Int(child)
      if child != b { frames[k].origin = (bs - layoutNode(child, oc)) * align }
      child = live(nodes[k].nextSibling)
    }
    return c.constrain(bs)
  }

  /// Flex по модели Flutter. Размер по main: max[main], если есть flex-дети и он конечен, иначе сумма детей + spacing.
  /// Неограниченный main (контент скролла): делить нечего — flex не действует, все дети меряются по себе (решение M2
  /// ревью плана 16; раньше flex-дети получали 0, и обёрнутый flex-контент схлопывался или наезжал на соседей).
  private mutating func layoutStack(_ n: Int, _ c: BoxConstraints, main: Int) -> SIMD2<Float> {
    let cross = 1 - main
    let props = layoutProps[n]
    let bounded = c.max[main].isFinite
    var used: Float = 0, totalGrow: Float = 0, crossMax: Float = 0, count = 0

    // Проход 1: дети без flex, main без ограничений, cross loose.
    var child = live(nodes[n].firstChild)
    while child != RenderTree.none {
      let k = Int(child)
      count += 1
      let grow = bounded ? effectiveFlexGrow(child, main: main) : 0
      if grow > 0 {
        totalGrow += grow
      } else {
        var cc = BoxConstraints(min: .zero, max: c.max)
        cc.max[main] = .infinity
        let s = layoutNode(child, cc)
        used += s[main]; crossMax = max(crossMax, s[cross])
      }
      child = live(nodes[k].nextSibling)
    }
    let gaps = props.spacing * Float(max(0, count - 1))
    used += gaps
    // Переполнение (решение 2 плана 21): дети с меньшим `.layoutPriority` перемеряются с остатком; без приоритетов —
    // как было. Холодный путь — отдельной функцией.
    if bounded && used > c.max[main] { shrinkByPriority(n, c, main: main, gaps: gaps, used: &used, crossMax: &crossMax) }

    // Проход 2: остаток делится по flexGrow, main tight.
    if totalGrow > 0 {
      let free = max(0, c.max[main] - used)
      child = live(nodes[n].firstChild)
      while child != RenderTree.none {
        let k = Int(child)
        let grow = effectiveFlexGrow(child, main: main)
        if grow > 0 {
          var cc = BoxConstraints(min: .zero, max: c.max)
          let share = free * grow / totalGrow
          cc.min[main] = share; cc.max[main] = share
          let s = layoutNode(child, cc)
          used += s[main]; crossMax = max(crossMax, s[cross])
        }
        child = live(nodes[k].nextSibling)
      }
    }

    var size = SIMD2<Float>(repeating: 0)
    size[main] = totalGrow > 0 ? c.max[main] : used
    size[cross] = crossMax
    size = c.constrain(size)

    // Проход 3: расстановка.
    var pos: Float = 0
    child = live(nodes[n].firstChild)
    while child != RenderTree.none {
      let k = Int(child)
      let s = frames[k].size
      var o = SIMD2<Float>(repeating: 0)
      o[main] = pos
      o[cross] = (size[cross] - s[cross]) * props.alignment[cross]
      frames[k].origin = o
      pos += s[main] + props.spacing
      child = live(nodes[k].nextSibling)
    }
    return size
  }

  /// Переполненный ограниченный стек (решение 2 плана 21): никто из не-flex детей не задал `.layoutPriority` — ничего
  /// (дети вылезают, как раньше). Иначе уровни приоритета сверху вниз получают остаток места по main: уровень, что
  /// влезает, остаётся как измерен; не влезающий перемеряется — ребёнку доля остатка поровну между ещё не
  /// перемеренными детьми уровня (недобранное переходит следующим); ниже — что осталось, вплоть до 0. `Text` в
  /// меньшей доле переносится или усекается «…». Flex-дети в проходе 1 не мерились и здесь не участвуют.
  /// ponytail: доля — поровну в порядке детей; у SwiftUI дети уровня сортируются по гибкости, и нижним уровням
  /// заранее оставляется их минимум. Апгрейд — те же два шага, если лента упрётся.
  @inline(never)
  private mutating func shrinkByPriority(_ n: Int, _ c: BoxConstraints, main: Int, gaps: Float, used: inout Float,
                                        crossMax: inout Float) {
    var level = -Float.infinity, any = false
    var child = live(nodes[n].firstChild)
    while child != RenderTree.none {
      if effectiveFlexGrow(child, main: main) == 0 {
        let p = layoutPriority(child)
        any = any || p != 0
        level = max(level, p)
      }
      child = live(nodes[Int(child)].nextSibling)
    }
    guard any else { return }
    var avail = max(0, c.max[main] - gaps)
    while true {
      // Сумма и число детей уровня; следующий уровень — наибольший приоритет ниже текущего.
      var sum: Float = 0, count = 0, next = -Float.infinity, found = false
      child = live(nodes[n].firstChild)
      while child != RenderTree.none {
        if effectiveFlexGrow(child, main: main) == 0 {
          let p = layoutPriority(child)
          if p == level { sum += frames[Int(child)].size[main]; count += 1 }
          else if p < level && (!found || p > next) { next = p; found = true }
        }
        child = live(nodes[Int(child)].nextSibling)
      }
      if sum > avail {
        sum = 0
        child = live(nodes[n].firstChild)
        while child != RenderTree.none {
          if effectiveFlexGrow(child, main: main) == 0 && layoutPriority(child) == level {
            var cc = BoxConstraints(min: .zero, max: c.max)
            cc.max[main] = max(0, avail - sum) / Float(count)
            sum += layoutNode(child, cc)[main]
            count -= 1
          }
          child = live(nodes[Int(child)].nextSibling)
        }
      }
      avail = max(0, avail - sum)
      guard found else { break }
      level = next
    }
    used = gaps; crossMax = 0
    let cross = 1 - main
    child = live(nodes[n].firstChild)
    while child != RenderTree.none {
      if effectiveFlexGrow(child, main: main) == 0 {
        let s = frames[Int(child)].size
        used += s[main]; crossMax = max(crossMax, s[cross])
      }
      child = live(nodes[Int(child)].nextSibling)
    }
  }

  /// Scroll (решение 1): сам занимает предложенное, дети — стек по его оси с неограниченной main-осью; размер
  /// стека — contentSize в payload (его прокручивает UIScrollView). По неограниченной поперечной оси (горизонтальный
  /// скролл в строке List или в стеке вертикального скролла) — размер содержимого, как у SwiftUI (задача 11b плана 21).
  private mutating func layoutScroll(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let payload = nodes[n].payload
    precondition(payload != RenderTree.none, "scroll-нода \(n) без setScroll")
    let p = Int(payload)
    var size = c.biggest
    let main = Int(scrolls[p].axis.rawValue), cross = 1 - main
    var cc = BoxConstraints(min: .zero, max: c.max)
    cc.max[main] = .infinity
    let content = layoutStack(n, cc, main: main)
    scrolls[p].contentSize = content
    if !c.max[cross].isFinite { size[cross] = c.constrain(content)[cross] }
    return size
  }

  /// Строки List (решение 5): ширина — вся предложенная, высота строки — своя (tight width, высота без предела).
  /// Измеренные высоты уходят в RowHeights; строки ставятся подряд от base (верх окна). Размер ноды — (ширина,
  /// сумма высот строк от origin вниз): строки выше origin — отступ над контентом (решение 2 плана 13).
  /// ponytail: после смены Dynamic Type строки, измеренные раньше, держат старые высоты, пока их не пересоберут —
  /// contentSize и индикатор врут, прокрутка назад перемеряет строки скачками (якоря нет). Апгрейд — переоценить
  /// непостроенные строки на envChanged или поправлять высоты с сохранением якоря.
  private mutating func layoutList(_ n: Int, _ c: BoxConstraints) -> SIMD2<Float> {
    let p = Int(nodes[n].payload)
    let w = c.hasBoundedWidth ? c.max.x : c.min.x
    let rc = BoxConstraints(min: SIMD2(w, 0), max: SIMD2(w, .infinity))
    let first = Int(lists[p].first)
    var row = first
    var y: Float = 0
    var child = live(nodes[n].firstChild)
    // Липкий заголовок выше окна (решение 3 плана 19) — первый живой ребёнок: мерится, как строка, и встаёт на своё место
    // в контенте, prefix(stickyRow) − base, когда base известен.
    let stickyRow = Int(lists[p].stickyRow)
    var sticky = RenderTree.none
    if stickyRow >= 0 && stickyRow < first && child != RenderTree.none {
      sticky = child
      lists[p].heights.set(stickyRow, layoutNode(child, rc).y)
      child = live(nodes[Int(child)].nextSibling)
    }
    while child != RenderTree.none {
      let k = Int(child)
      let s = layoutNode(child, rc)
      lists[p].heights.set(row, s.y)
      frames[k].origin = SIMD2(0, y)
      y += s.y
      row += 1
      child = live(nodes[k].nextSibling)
    }
    assert(row - first == Int(lists[p].built), "у .list \(n) \(row - first) детей, а окно — \(lists[p].built) строк")
    lists[p].base = lists[p].heights.prefix(first)
    if sticky != RenderTree.none {
      frames[Int(sticky)].origin = SIMD2(0, Float(lists[p].heights.prefix(stickyRow) - lists[p].base))
    }
    let lead = lists[p].lead
    // Призраки строк (решение 1 плана 19) layout пропускает, их frames — от base окна: сменилось base − lead — сдвинуть
    // их на разницу, на месте в координатах UIScrollView.
    let anchor = lists[p].base - lead
    if anchor != lists[p].ghostAnchor {
      let d = Float(lists[p].ghostAnchor - anchor)
      lists[p].ghostAnchor = anchor
      var g = nodes[n].firstChild
      while g != RenderTree.none {
        if nodes[Int(g)].flags.contains(.ghost) { frames[Int(g)].origin.y += d }
        g = nodes[Int(g)].nextSibling
      }
    }
    return c.constrain(SIMD2(w, Float(lists[p].heights.total - lead)))
  }
}
