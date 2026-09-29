import Foundation   // exp, cos, sin

/// Как значение идёт к цели (спек §9, решение 4): кубическая Безье или кривая easings.net за фиксированное время,
/// или пружина по замкнутой формуле затухающего осциллятора. Значения — SIMD4<Float>: цвет, радиусы, отступы, точка
/// укладываются в 4 компоненты.
public struct Animation: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    /// CSS cubic-bezier: концы (0,0) и (1,1), контрольные точки (x1, y1), (x2, y2).
    case curve(x1: Double, y1: Double, x2: Double, y2: Double, duration: Double)
    /// Кривая easings.net за duration секунд (точная формула, не приближение Безье: Elastic и Bounce им не выражаются).
    case easing(Easing, duration: Double)
    /// response — период незатухающих колебаний (с), dampingFraction — ζ (1 — критическое затухание).
    case spring(response: Double, dampingFraction: Double)
    /// Таймлайн `.keyframeAnimator` (решение 1 плана 20) за duration секунд. Сам таймлайн (ключи — массив) — в записи
    /// таблицы (`AnimationTable.Entry.timeline`), не здесь: Animation остаётся тривиальной. С ARC-полем Swift копирует
    /// `Animation?` через метаданные (value witness), а реконсиляция передаёт её на каждой ноде — build 2k +70 %.
    case keyframes(duration: Double)
  }
  let kind: Kind

  public static func linear(duration: Double = 0.35) -> Animation {
    Animation(kind: .curve(x1: 0, y1: 0, x2: 1, y2: 1, duration: duration))
  }
  public static func easeIn(duration: Double = 0.35) -> Animation {
    Animation(kind: .curve(x1: 0.42, y1: 0, x2: 1, y2: 1, duration: duration))
  }
  public static func easeOut(duration: Double = 0.35) -> Animation {
    Animation(kind: .curve(x1: 0, y1: 0, x2: 0.58, y2: 1, duration: duration))
  }
  public static func easeInOut(duration: Double = 0.35) -> Animation {
    Animation(kind: .curve(x1: 0.42, y1: 0, x2: 0.58, y2: 1, duration: duration))
  }
  /// Любая из 30 кривых easings.net: `withAnimation(.easing(.easeOutBack, duration: 0.5)) { … }`.
  public static func easing(_ e: Easing, duration: Double = 0.35) -> Animation {
    Animation(kind: .easing(e, duration: duration))
  }
  public static func spring(response: Double = 0.5, dampingFraction: Double = 0.825) -> Animation {
    precondition(response > 0 && dampingFraction > 0, "пружина: response и dampingFraction должны быть > 0")
    return Animation(kind: .spring(response: response, dampingFraction: dampingFraction))
  }
  /// Пружина почти без отскока — как `.default` у SwiftUI.
  public static let `default` = Animation.spring()

  /// Задержка старта, с (решение 9 плана 14): до неё значение — from. Хранится как startDelay — имя `delay` занято
  /// одноимённым публичным модификатором ниже (fix round 1, M1).
  public private(set) var startDelay: Double = 0
  /// Сколько раз пройти кривую: 1 — без повтора, Int.max — вечно.
  public private(set) var repeats = 1
  /// Чётные проходы — обратно.
  public private(set) var autoreverses = false

  public func delay(_ seconds: Double) -> Animation { var a = self; a.startDelay = max(0, seconds); return a }
  /// Как `repeatCount(_:autoreverses:)` у SwiftUI; только у кривых (у пружины повтора нет — precondition).
  public func repeatCount(_ n: Int, autoreverses: Bool = true) -> Animation {
    precondition(n >= 1, "repeatCount: n ≥ 1")
    precondition(duration != nil, "повтор — только у кривых, не у пружины")
    var a = self; a.repeats = n; a.autoreverses = autoreverses; return a
  }
  /// Как `repeatForever(autoreverses:)` у SwiftUI: не оседает никогда — снимается сменой значения или уходом ноды.
  public func repeatForever(autoreverses: Bool = true) -> Animation { repeatCount(.max, autoreverses: autoreverses) }
  public var repeatsForever: Bool { repeats == .max }
  /// Транзакция `withAnimation(_:completionCriteria:_:completion:)` (задача 8 плана 21); 0 — без completion. Едет с
  /// анимацией в записи AnimationTable, так её получают и переходы с призраками, и FLIP; в Node не хранится.
  var group: UInt32 = 0

  /// Когда анимация логически закончена (`.logicallyComplete`), с от старта: задержка и все проходы кривой или
  /// таймлайна; у пружины — response (воспринимаемая длительность, как у SwiftUI), хвост оседания не в счёт. Вечный
  /// повтор — ∞.
  var logicalDuration: Double {
    if repeatsForever { return .infinity }
    if case .spring(let response, _) = kind { return startDelay + response }
    return startDelay + Double(repeats) * (duration ?? 0)
  }

  /// Длительность одного прохода кривой или таймлайна; у пружины — nil.
  var duration: Double? {
    switch kind {
    case .curve(_, _, _, _, let d), .easing(_, let d): d
    case .keyframes(let d): d
    case .spring: nil
    }
  }

  /// Время внутри текущего прохода (решение 9 плана 14): минус задержка, по модулю прохода, обратный ход — зеркально;
  /// после последнего прохода — конец последнего (обратного — начало). У чётного числа проходов с autoreverses
  /// последний (обратный) проход кончается в 0 — то есть value(...) в конце вернёт `from`, а не `to` (fix round 1,
  /// M2): по контракту решения 9 («presentation = to, как у SwiftUI») конец даёт не `value()` сам по себе, а
  /// AnimationTable.tickAnimations, которая на осевшей записи пишет `e.to` — см. `write(e.node, e.property, done ?
  /// e.to : v)` в AnimationTable.swift. Прямой вызов value()/local() в обход таблицы этот снап не получит.
  func local(_ t: Double) -> Double {
    let t = t - startDelay
    guard repeats > 1, let d = duration, d > 0, t > 0 else { return t }
    if repeats != .max, t >= Double(repeats) * d { return autoreverses && repeats % 2 == 0 ? 0 : d }
    let k = (t / d).rounded(.down)
    let u = t - k * d
    return autoreverses && Int(k) % 2 == 1 ? d - u : u
  }

  /// Порог «на месте»: |отклонение от цели| (0.001 pt, 0.001 доли цвета).
  static let settleEpsilon = 1e-3
  /// Порог «стоит»: |скорость|, единиц в секунду.
  static let velocityEpsilon = 1e-2
  /// Пружина с экстремальными параметрами не должна висеть вечно.
  static let maxSpringDuration = 10.0
  /// Шаг численной производной (скорость для перенаправления и остановки пружины).
  static let derivativeStep = 1e-3

  /// Значение через t секунд после старта: from → to, v0 — начальная скорость (единиц/с; её учитывает только пружина).
  /// Вид keyframes берёт timeline записи: компоненты — по своим дорожкам от from (v0 не берёт: первый отрезок — с места),
  /// без дорожки — to; «стоящих» компонент у него нет: 0 → 100 → 0 едет и при from == to.
  /// Компоненты, равные у from и to и без начальной скорости, возвращаются как есть — две ∞ не дают NaN (решение 2).
  /// С ненулевой v0 равная компонента едет (перенаправление ровно в текущий presentation сохраняет импульс). NaN это
  /// не даёт: у ∞-компоненты v0 всегда 0 — start не анимирует меняющиеся не-конечные, а velocity обнуляет замершие.
  func value(from: SIMD4<Float>, to: SIMD4<Float>, velocity v0: SIMD4<Float>, at t: Double,
             timeline: KeyframeTimeline? = nil) -> SIMD4<Float> {
    let t = local(t)   // задержка и повтор (решение 9 плана 14)
    let raw: SIMD4<Float>
    switch kind {
    case .curve(let x1, let y1, let x2, let y2, let d):
      let p = Float(Animation.bezier(x1, y1, x2, y2, at: d > 0 ? min(1, max(0, t / d)) : 1))
      raw = from + (to - from) * p
    case .easing(let e, let d):
      let p = Float(e.progress(d > 0 ? min(1, max(0, t / d)) : 1))
      raw = from + (to - from) * p
    case .spring(let response, let zeta):
      let x = Animation.springDisplacement(x0: SIMD4<Double>(from - to), v0: SIMD4<Double>(v0),
                                           response: response, zeta: zeta, t: max(0, t))
      raw = to + SIMD4<Float>(x)
    case .keyframes:
      guard let timeline else { preconditionFailure("keyframes без таймлайна") }
      return timeline.value(from: from, to: to, at: t)
    }
    return raw.replacing(with: to, where: Animation.frozen(from, to, v0))
  }

  /// Компоненты, которые стоят на месте: from == to и нет начальной скорости.
  static func frozen(_ from: SIMD4<Float>, _ to: SIMD4<Float>, _ v0: SIMD4<Float>) -> SIMDMask<SIMD4<Int32>> {
    (from .== to) .& (v0 .== SIMD4<Float>.zero)
  }

  /// Скорость в момент t: центральная разность с шагом derivativeStep (в t = 0 — односторонняя). t < 0 зажимается в 0:
  /// иначе при t == -derivativeStep t0 и t1 совпадут (оба 0) и деление даст NaN.
  /// Немirror-повтор (autoreverses == false, fix round 1, I1): local(t) — пила, со скачком на каждом t = startDelay +
  /// k·d. Окно [t0, t1], накрывшее скачок, даёт центральной разностью всплеск ~(to − from) / derivativeStep вместо
  /// настоящей скорости — если так, берём одностороннюю разность внутри прохода самого t: [t, t1], когда t0
  /// провалился в предыдущий проход, или [t0, t], когда t1 залетел в следующий. Mirror-повтор (autoreverses == true)
  /// — треугольная волна: она непрерывна везде, включая пик прохода, скачка нет — там центральная разность просто
  /// усредняет её в ноль, это ожидаемо и особого случая не требует.
  func velocity(from: SIMD4<Float>, to: SIMD4<Float>, velocity v0: SIMD4<Float>, at t: Double,
                timeline: KeyframeTimeline? = nil) -> SIMD4<Float> {
    let t = max(0, t)
    var t0 = max(0, t - Animation.derivativeStep), t1 = t + Animation.derivativeStep
    if repeats > 1, !autoreverses {
      let lt = local(t)
      if local(t0) > lt { t0 = t } else if local(t1) < lt { t1 = t }
    }
    let d = (value(from: from, to: to, velocity: v0, at: t1, timeline: timeline)
             - value(from: from, to: to, velocity: v0, at: t0, timeline: timeline)) / Float(t1 - t0)
    if case .keyframes = kind { return d }   // стоящих компонент нет (см. value)
    return d.replacing(with: SIMD4<Float>.zero, where: Animation.frozen(from, to, v0))
  }

  /// Закончилась ли: кривая и таймлайн — по длительности; пружина — когда и отклонение, и скорость ниже порогов (но не позже
  /// maxSpringDuration).
  func isSettled(from: SIMD4<Float>, to: SIMD4<Float>, velocity v0: SIMD4<Float>, at t: Double) -> Bool {
    isSettled(from: from, to: to, velocity: v0, at: t, value: value(from: from, to: to, velocity: v0, at: t))
  }

  /// То же с уже посчитанным `value(from:to:velocity:at: t)`: tick считает значение записи один раз на кадр.
  /// `true` здесь не означает, что `value` равно `to`: у чётного числа проходов с autoreverses последний проход —
  /// обратный, `local(t)` (см. её комментарий) кончается в 0, и переданное `value` в этот момент — `from` (fix round
  /// 1, M2). На `to` его снаружи снапает `AnimationTable.tickAnimations` (`write(e.node, e.property, done ? e.to :
  /// v)`), как и требует решение 9 («presentation = to, как у SwiftUI»); только этот вызов возвращает `true` сюда.
  func isSettled(from: SIMD4<Float>, to: SIMD4<Float>, velocity v0: SIMD4<Float>, at t: Double, value: SIMD4<Float>) -> Bool {
    if let d = duration { return repeatsForever ? false : t - startDelay >= Double(repeats) * d }
    // Пружина. Локальное время — только для проверок времени; velocity (через value/local) вычитает задержку сама — ей
    // абсолютное t (решение M1 финальной волны плана 14: было t − 2·delay).
    let lt = t - startDelay
    if lt < 0 { return false }
    if lt >= Animation.maxSpringDuration { return true }
    let x = (value - to).replacing(with: SIMD4<Float>.zero, where: Animation.frozen(from, to, v0))
    let v = velocity(from: from, to: to, velocity: v0, at: t)
    let e = Float(Animation.settleEpsilon), ev = Float(Animation.velocityEpsilon)
    return (x * x).max() < e * e && (v * v).max() < ev * ev
  }

  /// Отклонение от цели x(t) осциллятора x'' + 2ζω0 x' + ω0² x = 0, x(0) = x0, x'(0) = v0, ω0 = 2π / response.
  // ponytail: при ζ → 1, но не ровно 1, делитель стремится к 0 (wd у недодемпфированной ветки, r2 − r1 у
  // передемпфированной). В Double это численно безвредно: худшее ≈ 4e-4 при |x0| ≤ 1000 для ζ = 1 ± 1e-16…1e-6.
  // Если проявится — брать критическую ветку при |ζ − 1| < ε.
  static func springDisplacement(x0: SIMD4<Double>, v0: SIMD4<Double>, response: Double, zeta: Double, t: Double) -> SIMD4<Double> {
    let w0 = 2 * Double.pi / response
    if zeta < 1 {
      let wd = w0 * (1 - zeta * zeta).squareRoot()
      return exp(-zeta * w0 * t) * (x0 * cos(wd * t) + (v0 + zeta * w0 * x0) / wd * sin(wd * t))
    }
    if zeta == 1 {
      return exp(-w0 * t) * (x0 + (v0 + w0 * x0) * t)
    }
    let s = (zeta * zeta - 1).squareRoot()
    let r1 = -w0 * (zeta - s), r2 = -w0 * (zeta + s)
    let c2 = (v0 - r1 * x0) / (r2 - r1)
    return (x0 - c2) * exp(r1 * t) + c2 * exp(r2 * t)
  }

  /// y(x) кубической Безье с концами (0,0) и (1,1): параметр s из x(s) = x — Ньютоном (8 шагов), если он не сошёлся
  /// до 1e-6 — бисекцией.
  static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, at x: Double) -> Double {
    if x <= 0 { return 0 }
    if x >= 1 { return 1 }
    func bx(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * x1 + 3 * (1 - s) * s * s * x2 + s * s * s }
    func by(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * s * y1 + 3 * (1 - s) * s * s * y2 + s * s * s }
    func dx(_ s: Double) -> Double { 3 * (1 - s) * (1 - s) * x1 + 6 * (1 - s) * s * (x2 - x1) + 3 * s * s * (1 - x2) }
    var s = x
    for _ in 0..<8 {
      let d = dx(s)
      if abs(d) < 1e-6 { break }
      let next = s - (bx(s) - x) / d
      if next < 0 || next > 1 { break }
      s = next
    }
    if abs(bx(s) - x) > 1e-6 {
      var lo = 0.0, hi = 1.0
      for _ in 0..<40 {
        s = (lo + hi) / 2
        if bx(s) < x { lo = s } else { hi = s }
      }
    }
    return by(s)
  }
}

/// Ключ дорожки (решение 1 плана 20) — во что `KeyframeTrackBuilder` превращает `LinearKeyframe`, `CubicKeyframe`,
/// `SpringKeyframe` и `MoveKeyframe`: отрезок длиной duration от значения конца предыдущего ключа к value.
public struct Keyframe: Equatable, Sendable {
  enum Kind: UInt8, Sendable { case linear, cubic, spring, move }
  var kind: Kind
  var value: Float
  var duration: Double
  /// Пружина spring-ключа: response и ζ; у прочих — 0.
  var response = 0.0
  var damping = 0.0

  init(_ kind: Kind, _ value: Float, duration: Double, response: Double = 0, damping: Double = 0) {
    precondition(duration >= 0 && duration.isFinite, "ключ: duration — конечная и ≥ 0")
    self.kind = kind; self.value = value; self.duration = duration; self.response = response; self.damping = damping
  }
}

/// Таймлайн keyframe-анимации (решение 1 плана 20): до 4 дорожек — по компонентам SIMD4 свойства, у каждой свои ключи и
/// времена; живёт в записи таблицы (`AnimationTable.Entry.timeline`). Ключи всех дорожек подряд в одном массиве (одна
/// аллокация — на старте, tick не аллоцирует): компонента c —
/// `keys[ends[c − 1] ..< ends[c]]` (ends[−1] = 0), пусто — дорожки нет. duration — наибольшая из дорожек.
struct KeyframeTimeline: Equatable, Sendable {
  var keys: [Keyframe]
  var ends: SIMD4<Int16>
  var duration: Double

  /// Значение в момент t (локальное время записи): компонента с дорожкой — по ключам от from, без дорожки — to.
  func value(from: SIMD4<Float>, to: SIMD4<Float>, at t: Double) -> SIMD4<Float> {
    var r = to
    var lo = 0
    var c = 0
    while c < 4 {
      let hi = Int(ends[c])
      if hi > lo { r[c] = sample(lo, hi, from: from[c], at: t) }
      lo = hi
      c += 1
    }
    return r
  }

  /// Конечные значения дорожек поверх m: компоненты без дорожки — m (решение 1: модель обёртки).
  func finalValues(over m: SIMD4<Float>) -> SIMD4<Float> {
    var r = m
    var lo = 0
    var c = 0
    while c < 4 {
      let hi = Int(ends[c])
      if hi > lo { r[c] = keys[hi - 1].value }
      lo = hi
      c += 1
    }
    return r
  }

  /// Дорожка keys[lo..<hi] в момент t: проход по отрезкам с значением p и скоростью v начала отрезка (у первого — s0 и 0).
  /// linear — по прямой; cubic — Эрмит с касательными Катмулла — Рома по времени (в начале — входящая скорость, в конце —
  /// (следующий − начало) / (время между ними), у последнего ключа — 0): скорость на стыках непрерывна; spring —
  /// пружина от p и v к value, обрезанная по duration (следующий отрезок — от её места и скорости); move и нулевая
  /// длительность — скачок, скорость 0. После последнего ключа — его значение.
  private func sample(_ lo: Int, _ hi: Int, from s0: Float, at t: Double) -> Float {
    guard t >= 0 else { return s0 }
    var p = Double(s0), v = 0.0, t0 = 0.0
    var k = lo
    while k < hi {
      let key = keys[k]
      k += 1
      let d = key.duration, target = Double(key.value)
      if key.kind == .move || d == 0 { p = target; v = 0; continue }
      let u = t - t0
      switch key.kind {
      case .linear:
        if u < d { return Float(p + (target - p) * u / d) }
        v = (target - p) / d
        p = target
      case .cubic:
        let m1 = k < hi ? (Double(keys[k].value) - p) / (d + keys[k].duration) : 0
        if u < d {
          let s = u / d, s2 = s * s, s3 = s2 * s
          let h = (2 * s3 - 3 * s2 + 1) * p + (s3 - 2 * s2 + s) * d * v + (3 * s2 - 2 * s3) * target + (s3 - s2) * d * m1
          return Float(h)
        }
        v = m1
        p = target
      case .spring:
        // ponytail: последняя пружина, обрезанная по duration, не доходит до value — когда таймлайн оседает, значение
        // щёлкает из x(d) в конец (у сердца демо — 0.003 масштаба). Апгрейд — оседать по пружине, а не по duration.
        if u < d { return Float(target + KeyframeTimeline.spring(p - target, v, key, at: u)) }
        let e = Animation.derivativeStep
        let x = KeyframeTimeline.spring(p - target, v, key, at: d)
        v = (KeyframeTimeline.spring(p - target, v, key, at: d + e) - KeyframeTimeline.spring(p - target, v, key, at: d - e)) / (2 * e)
        p = target + x
      case .move:
        break
      }
      t0 += d
    }
    return Float(p)
  }

  /// Отклонение пружины ключа от цели: одна компонента `Animation.springDisplacement`.
  @inline(__always) private static func spring(_ x0: Double, _ v0: Double, _ key: Keyframe, at t: Double) -> Double {
    Animation.springDisplacement(x0: SIMD4(x0, 0, 0, 0), v0: SIMD4(v0, 0, 0, 0), response: key.response,
                                 zeta: key.damping, t: t).x
  }
}

/// Что анимируется (спек §9, решение 2): поля PaintProps, LayoutProps, смещение ноды, её трансформ (`.transform` —
/// масштаб и поворот, решение 6 плана 8), сдвиг трансформа в долях frame (`.translation`, решение 1 плана 9)
/// размытие поддерева (`.blur`, решение 5 плана 12), конец дуги (`.trimTo`, решение 2 плана 17) и параметры эффекта слоя
/// (`.effect`, решение 2 плана 20). Значение —
/// SIMD4<Float>, неиспользуемые компоненты — 0.
@frozen public enum AnimatableProperty: UInt8, CaseIterable, Hashable, Sendable {
  case fill, fill2, borderColor, shadowColor, radii, shadowOffset, borderWidth, shadowBlur, opacity
  case minSize, maxSize, padding, spacing, alignment, flexGrow
  case offset, transform, translation
  /// Размытие поддерева (решение 5 плана 12) — paint, последним: rawValue прежних случаев не сдвигаются.
  case blur
  /// Конец дуги (решение 2 плана 17, кольцо прогресса) — paint, последним по той же причине.
  case trimTo
  /// Параметры эффекта слоя (решение 2 плана 20, `RenderTree.effects`) — не paint и не layout (как offset), последним.
  case effect

  /// Число случаев — для индексных циклов: синтезированный allCases — вычисляемое свойство, аллоцирует массив.
  public static let count: UInt8 = 21
  public static let paintCases: [AnimatableProperty] = [.fill, .fill2, .borderColor, .shadowColor, .radii, .shadowOffset,
                                                        .borderWidth, .shadowBlur, .opacity, .blur, .trimTo]
  public static let layoutCases: [AnimatableProperty] = [.minSize, .maxSize, .padding, .spacing, .alignment, .flexGrow]

  public var isLayout: Bool {
    switch self {
    case .minSize, .maxSize, .padding, .spacing, .alignment, .flexGrow: true
    default: false
    }
  }

  func get(_ p: PaintProps) -> SIMD4<Float> {
    switch self {
    case .fill: p.fill.simd
    case .fill2: p.fill2.simd
    case .borderColor: p.borderColor.simd
    case .shadowColor: p.shadowColor.simd
    case .radii: p.radii
    case .shadowOffset: SIMD4(p.shadowOffset.x, p.shadowOffset.y, 0, 0)
    case .borderWidth: SIMD4(p.borderWidth, 0, 0, 0)
    case .shadowBlur: SIMD4(p.shadowBlur, 0, 0, 0)
    case .opacity: SIMD4(p.opacity, 0, 0, 0)
    case .blur: SIMD4(p.blur, 0, 0, 0)
    case .trimTo: SIMD4(p.trimTo, 0, 0, 0)
    default: preconditionFailure("\(self) — не свойство PaintProps")
    }
  }

  func set(_ p: inout PaintProps, _ v: SIMD4<Float>) {
    switch self {
    case .fill: p.fill = RGBA(r: v.x, g: v.y, b: v.z, a: v.w)
    case .fill2: p.fill2 = RGBA(r: v.x, g: v.y, b: v.z, a: v.w)
    case .borderColor: p.borderColor = RGBA(r: v.x, g: v.y, b: v.z, a: v.w)
    case .shadowColor: p.shadowColor = RGBA(r: v.x, g: v.y, b: v.z, a: v.w)
    case .radii: p.radii = v
    case .shadowOffset: p.shadowOffset = SIMD2(v.x, v.y)
    case .borderWidth: p.borderWidth = v.x
    case .shadowBlur: p.shadowBlur = v.x
    case .opacity: p.opacity = v.x
    case .blur: p.blur = v.x
    case .trimTo: p.trimTo = v.x
    default: preconditionFailure("\(self) — не свойство PaintProps")
    }
  }

  func get(_ l: LayoutProps) -> SIMD4<Float> {
    switch self {
    case .minSize: SIMD4(l.minSize.x, l.minSize.y, 0, 0)
    case .maxSize: SIMD4(l.maxSize.x, l.maxSize.y, 0, 0)
    case .padding: SIMD4(l.padding.top, l.padding.leading, l.padding.bottom, l.padding.trailing)
    case .spacing: SIMD4(l.spacing, 0, 0, 0)
    case .alignment: SIMD4(l.alignment.x, l.alignment.y, 0, 0)
    case .flexGrow: SIMD4(l.flexGrow, 0, 0, 0)
    default: preconditionFailure("\(self) — не свойство LayoutProps")
    }
  }

  func set(_ l: inout LayoutProps, _ v: SIMD4<Float>) {
    switch self {
    case .minSize: l.minSize = SIMD2(v.x, v.y)
    case .maxSize: l.maxSize = SIMD2(v.x, v.y)
    case .padding: l.padding = Insets(top: v.x, leading: v.y, bottom: v.z, trailing: v.w)
    case .spacing: l.spacing = v.x
    case .alignment: l.alignment = SIMD2(v.x, v.y)
    case .flexGrow: l.flexGrow = v.x
    default: preconditionFailure("\(self) — не свойство LayoutProps")
    }
  }
}

/// Кривые easings.net (10 семейств × in / out / inOut) по формулам сайта. Back и Elastic выходят за [0, 1] —
/// перелёт, как у пружины; остальные монотонны внутри [0, 1].
public enum Easing: UInt8, CaseIterable, Sendable {
  case easeInSine, easeOutSine, easeInOutSine
  case easeInQuad, easeOutQuad, easeInOutQuad
  case easeInCubic, easeOutCubic, easeInOutCubic
  case easeInQuart, easeOutQuart, easeInOutQuart
  case easeInQuint, easeOutQuint, easeInOutQuint
  case easeInExpo, easeOutExpo, easeInOutExpo
  case easeInCirc, easeOutCirc, easeInOutCirc
  case easeInBack, easeOutBack, easeInOutBack
  case easeInElastic, easeOutElastic, easeInOutElastic
  case easeInBounce, easeOutBounce, easeInOutBounce

  /// Прогресс в доле длительности x ∈ [0, 1]: 0 → 0, 1 → 1.
  public func progress(_ x: Double) -> Double {
    let c1 = 1.70158, c2 = c1 * 1.525, c3 = c1 + 1
    let c4 = 2 * Double.pi / 3, c5 = 2 * Double.pi / 4.5
    switch self {
    case .easeInSine: return 1 - cos(x * .pi / 2)
    case .easeOutSine: return sin(x * .pi / 2)
    case .easeInOutSine: return -(cos(.pi * x) - 1) / 2
    case .easeInQuad: return x * x
    case .easeOutQuad: return 1 - (1 - x) * (1 - x)
    case .easeInOutQuad: let y = 2 - 2 * x; return x < 0.5 ? 2 * x * x : 1 - y * y / 2
    case .easeInCubic: return x * x * x
    case .easeOutCubic: let y = 1 - x; return 1 - y * y * y
    case .easeInOutCubic: let y = 2 - 2 * x; return x < 0.5 ? 4 * x * x * x : 1 - y * y * y / 2
    case .easeInQuart: return x * x * x * x
    case .easeOutQuart: let y = 1 - x; return 1 - y * y * y * y
    case .easeInOutQuart: let y = 2 - 2 * x; return x < 0.5 ? 8 * x * x * x * x : 1 - y * y * y * y / 2
    case .easeInQuint: return x * x * x * x * x
    case .easeOutQuint: let y = 1 - x; return 1 - y * y * y * y * y
    case .easeInOutQuint: let y = 2 - 2 * x; return x < 0.5 ? 16 * x * x * x * x * x : 1 - y * y * y * y * y / 2
    case .easeInExpo: return x == 0 ? 0 : pow(2, 10 * x - 10)
    case .easeOutExpo: return x == 1 ? 1 : 1 - pow(2, -10 * x)
    case .easeInOutExpo:
      if x == 0 || x == 1 { return x }
      return x < 0.5 ? pow(2, 20 * x - 10) / 2 : (2 - pow(2, -20 * x + 10)) / 2
    case .easeInCirc: return 1 - (1 - x * x).squareRoot()
    case .easeOutCirc: return (1 - (x - 1) * (x - 1)).squareRoot()
    case .easeInOutCirc:
      let y = 2 - 2 * x
      return x < 0.5 ? (1 - (1 - 4 * x * x).squareRoot()) / 2 : ((1 - y * y).squareRoot() + 1) / 2
    case .easeInBack: return c3 * x * x * x - c1 * x * x
    case .easeOutBack: let y = x - 1; return 1 + c3 * y * y * y + c1 * y * y
    case .easeInOutBack:
      let y = 2 * x, z = 2 * x - 2
      return x < 0.5
        ? y * y * ((c2 + 1) * y - c2) / 2
        : (z * z * ((c2 + 1) * z + c2) + 2) / 2
    case .easeInElastic:
      if x == 0 || x == 1 { return x }
      return -pow(2, 10 * x - 10) * sin((x * 10 - 10.75) * c4)
    case .easeOutElastic:
      if x == 0 || x == 1 { return x }
      return pow(2, -10 * x) * sin((x * 10 - 0.75) * c4) + 1
    case .easeInOutElastic:
      if x == 0 || x == 1 { return x }
      return x < 0.5
        ? -(pow(2, 20 * x - 10) * sin((20 * x - 11.125) * c5)) / 2
        : pow(2, -20 * x + 10) * sin((20 * x - 11.125) * c5) / 2 + 1
    case .easeInBounce: return 1 - Easing.bounceOut(1 - x)
    case .easeOutBounce: return Easing.bounceOut(x)
    case .easeInOutBounce:
      return x < 0.5 ? (1 - Easing.bounceOut(1 - 2 * x)) / 2 : (1 + Easing.bounceOut(2 * x - 1)) / 2
    }
  }

  /// easeOutBounce: четыре параболы — удар об пол и три затухающих отскока.
  private static func bounceOut(_ x: Double) -> Double {
    let n1 = 7.5625, d1 = 2.75
    if x < 1 / d1 { return n1 * x * x }
    if x < 2 / d1 { let y = x - 1.5 / d1; return n1 * y * y + 0.75 }
    if x < 2.5 / d1 { let y = x - 2.25 / d1; return n1 * y * y + 0.9375 }
    let y = x - 2.625 / d1
    return n1 * y * y + 0.984375
  }
}
