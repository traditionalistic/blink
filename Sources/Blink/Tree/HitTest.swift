/// Hit-test по snapshot'у (спек §7, решение 7). Чистая: (snapshot, сдвиги скроллов, точка, маска) → id цели.
public enum HitTester {
  /// id верхней цели с жестом из mask, содержащей p (координаты сцены), с учётом clip'ов и сдвигов скроллов (deltas —
  /// как у DisplayListBuilder; пусто — сдвиги под offset UIActor). Верхняя — последняя в painter's order: из вложенных
  /// целей побеждает внутренняя. ponytail: ноды без целей не заслоняют — кнопка под непрозрачной плашкой без жестов
  /// всё ещё нажимается; заслонение — когда появятся модальные слои. Не горячий путь (раз на жест): стеки — массивы.
  /// Трансформ цели — экранным преобразованием (`screenTransforms`, решение 4 плана 8): оно уже учитывает сдвиги
  /// скроллов между целью и её ближайшим трансформированным предком; обратное — точка экрана, плюс сдвиг того же
  /// скролла, что и у нетрансформированной цели, — op-пространство. Вырожденное — цель не попадается.
  /// Трансформ clip'а (`Op.transform` — внешняя часть цепочки, не сложенная в frame) — прямым: f (op-пространство
  /// минус сдвиг скроллов, как у нетрансформированного clip'а) — вход `screenTransforms`, результат — экранный clip.
  public static func hit(_ s: FrameSnapshot, deltas: ContiguousArray<SIMD2<Float>> = [], at p: SIMD2<Float>,
                         mask: GestureMask) -> UInt32? {
    var screen: ContiguousArray<Affine2D> = [], screenShifts: ContiguousArray<SIMD2<Float>> = []
    if s.transforms.count > 1 { s.screenTransforms(deltas: deltas, into: &screen, shifts: &screenShifts) }
    var clips: [Rect] = [], shifts: [SIMD2<Float>] = []
    var clip = Rect.infinite, t = SIMD2<Float>.zero
    var found: UInt32?
    for op in s.ops {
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
        let h = s.hits[Int(op.paint)]
        guard !h.mask.isDisjoint(with: mask), clip.contains(p) else { break }
        if op.transform == 0 {
          if f.contains(p) { found = h.id }
        } else if let inv = screen[Int(op.transform)].inverted(), op.frame.contains(inv.apply(p) + t) {
          found = h.id
        }
      case .rect, .text, .image, .pushGroup, .popGroup, .backdrop:
        break
      }
    }
    return found
  }
}
