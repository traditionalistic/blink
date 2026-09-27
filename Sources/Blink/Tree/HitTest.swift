/// Hit-test по snapshot'у (спек §7, решение 7). Чистая: (snapshot, сдвиги скроллов, точка, маска) → id цели.
public enum HitTester {
  /// Индекс верхнего hit-op'а (цель или заслон), содержащего p (координаты сцены), с учётом clip'ов, сдвигов скроллов
  /// (deltas — как у DisplayListBuilder; пусто — сдвиги под offset UIActor) и трансформов; nil — ничего hit-testable
  /// (решение 8 плана 14). Верхний — последний в painter's order. ponytail: заливки без жестов не заслоняют — кнопка под
  /// непрозрачной плашкой без жестов всё ещё нажимается; заслон — `.contentShape()`. Не горячий путь (раз на жест):
  /// стеки — массивы.
  /// Трансформ цели — экранным преобразованием (`screenTransforms`, решение 4 плана 8): оно уже учитывает сдвиги
  /// скроллов между целью и её ближайшим трансформированным предком; обратное — точка экрана, плюс сдвиг того же
  /// скролла, что и у нетрансформированной цели, — op-пространство. Вырожденное — цель не попадается.
  /// Трансформ clip'а (`Op.transform` — внешняя часть цепочки, не сложенная в frame) — прямым: f (op-пространство
  /// минус сдвиг скроллов, как у нетрансформированного clip'а) — вход `screenTransforms`, результат — экранный clip.
  public static func topmost(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>> = [], at p: SIMD2<Float>) -> Int? {
    var screen: ContiguousArray<Affine2D> = [], screenShifts: ContiguousArray<SIMD2<Float>> = []
    if s.transforms.count > 1 { s.screenTransforms(deltas: deltas, into: &screen, shifts: &screenShifts) }
    var clips: [Rect] = [], shifts: [SIMD2<Float>] = []
    var clip = Rect.infinite, t = SIMD2<Float>.zero
    var found: Int?
    for (i, op) in s.ops.enumerated() {
      let f = op.frame.offset(by: -t)
      switch op.kind {
      case .pushClip:
        clips.append(clip)
        clip = clip.intersection(op.transform == 0 ? f : screen[Int(op.transform)].bounds(f))
      case .popClip:
        clip = clips.removeLast()
      case .pushScroll:
        shifts.append(t)
        let k = Int(op.paint)
        t += k < deltas.count ? deltas[k] : s.scrolls[k].delta(s.scrolls[k].offset)
      case .popScroll:
        t = shifts.removeLast()
      case .hit:
        guard clip.contains(p) else { break }
        if op.transform == 0 {
          if f.contains(p) { found = i }
        } else if let inv = screen[Int(op.transform)].inverted(), op.frame.contains(inv.apply(p) + t) {
          found = i
        }
      case .rect, .text, .image, .pushGroup, .popGroup, .backdrop:
        break
      }
    }
    return found
  }

  /// Цель жеста mask в p (решение 8 плана 14): верхний hit-op решает — его маска подходит — он; иначе ближайший
  /// объемлющий (hit-op с индексом раньше и `end` дальше) с подходящей маской; иначе nil — цели ниже заслонены.
  public static func hit(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>> = [], at p: SIMD2<Float>,
                         mask: GestureMask) -> UInt32? {
    target(s, deltas: deltas, at: p, mask: mask)?.id
  }

  /// Как hit, но вся запись цели: host'у нужны её ось и выдержка (решение 4 плана 16).
  public static func target(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>> = [], at p: SIMD2<Float>,
                            mask: GestureMask) -> FrameSnapshot.HitTarget? {
    guard let top = topmost(s, deltas: deltas, at: p) else { return nil }
    let t = s.hits[Int(s.ops[top].paint)]
    if !t.mask.isDisjoint(with: mask) { return t }
    var found: FrameSnapshot.HitTarget?
    var i = 0
    while i < top {
      let op = s.ops[i]
      if op.kind == .hit {
        let a = s.hits[Int(op.paint)]
        if a.end > Int32(top), !a.mask.isDisjoint(with: mask) { found = a }   // pre-order: позже — глубже
      }
      i += 1
    }
    return found
  }
}
