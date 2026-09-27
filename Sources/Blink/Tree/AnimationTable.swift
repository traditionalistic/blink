/// Идущие анимации (спек §9, решение 1): одна запись на (нода, свойство). Живёт в RenderTree, как textCache:
/// освобождение ноды снимает её записи, tick — функция (дерево, время) → presentation в массивах дерева.
public struct AnimationTable: Sendable {
  struct Entry: Sendable {
    var node: Int32
    var property: AnimatableProperty
    var from: SIMD4<Float>
    var to: SIMD4<Float>
    var velocity: SIMD4<Float>
    var start: Double
    var animation: Animation
  }

  private(set) var entries: ContiguousArray<Entry> = []
  /// (нода, свойство) → индекс в entries. Удаление — перенос последней записи на место удалённой.
  private var index: [UInt32: Int32] = [:]

  init() {}

  public var count: Int { entries.count }
  public var isEmpty: Bool { entries.isEmpty }

  // ponytail: node << 5 оставляет под property 5 бит (нужно 5, count == 20); у ноды — старшие 27 бит UInt32.
  // Индекс ноды ≥ 2^27 обрежется и столкнётся с чужим ключом. Апгрейд-путь: UInt64(bitPattern: node) << 5 | rawValue.
  private static func key(_ node: Int32, _ p: AnimatableProperty) -> UInt32 {
    UInt32(bitPattern: node) << 5 | UInt32(p.rawValue)
  }

  /// Цель идущей анимации свойства ноды или nil.
  func target(_ node: Int32, _ p: AnimatableProperty) -> SIMD4<Float>? {
    guard let i = index[Self.key(node, p)] else { return nil }
    return entries[Int(i)].to
  }

  /// Запись ноды по свойству или nil — для проверок вроде `animation.repeatsForever` в dropForeverAnimations.
  func entry(_ node: Int32, _ p: AnimatableProperty) -> Entry? {
    guard let i = index[Self.key(node, p)] else { return nil }
    return entries[Int(i)]
  }

  /// Осталась ли у ноды хоть одна анимация (до 20 поисков, ранний выход на первом совпадении). Её вызывающий —
  /// refreshAnimatingFlag: в конце каждого медленного сеттера (setLayout/setPaint/setOffset — там, где нода уже
  /// анимируется или анимация стартует/отменяется) и при каждой снятой на tick'е записи — решить, снимать ли
  /// NodeFlags.animating.
  // ponytail: у ноды без записей — все 20 поисков в словаре, конец дуги (`.trimTo`) проверяется последним. Массовое оседание
  // 4000 записей стоит ≈ 0.8 мс. Апгрейд-путь — битовая маска свойств на ноду вместо поисков.
  func hasAny(_ node: Int32) -> Bool {
    var r: UInt8 = 0
    while r < AnimatableProperty.count {
      if index[Self.key(node, AnimatableProperty(rawValue: r)!)] != nil { return true }
      r += 1
    }
    return false
  }

  /// Новая анимация или перенаправление идущей (решение 4): старт из current (presentation) в момент time; у
  /// перенаправленной — со скоростью, которую прежняя имела в этот момент. false — меняется не-конечная компонента
  /// (например, ∞ → 50 в maxSize): анимировать нечего, вызывающий пишет значение сразу.
  mutating func start(_ node: Int32, _ p: AnimatableProperty, current: SIMD4<Float>, to: SIMD4<Float>,
                      animation: Animation, time: Double) -> Bool {
    let finite = ((current - current) .== .zero) .& ((to - to) .== .zero)   // x − x = 0 только у конечных
    if any((current .!= to) .& .!finite) { return false }
    let k = Self.key(node, p)
    if let i = index[k] {
      let e = entries[Int(i)]
      let v0 = e.animation.velocity(from: e.from, to: e.to, velocity: e.velocity, at: time - e.start)
      entries[Int(i)] = Entry(node: node, property: p, from: current, to: to, velocity: v0, start: time, animation: animation)
    } else {
      index[k] = Int32(entries.count)
      entries.append(Entry(node: node, property: p, from: current, to: to, velocity: .zero, start: time, animation: animation))
    }
    return true
  }

  mutating func cancel(_ node: Int32, _ p: AnimatableProperty) {
    guard let i = index[Self.key(node, p)] else { return }
    removeEntry(at: Int(i))
  }

  mutating func removeAll(node: Int32) {
    var r: UInt8 = 0
    while r < AnimatableProperty.count {
      cancel(node, AnimatableProperty(rawValue: r)!)
      r += 1
    }
  }

  /// Снять запись i: на её место — последняя, её индекс правится. Без аллокаций.
  mutating func removeEntry(at i: Int) {
    let e = entries[i]
    index.removeValue(forKey: Self.key(e.node, e.property))
    let last = entries.count - 1
    if i != last {
      entries[i] = entries[last]
      index[Self.key(entries[i].node, entries[i].property)] = Int32(i)
    }
    entries.removeLast()
  }
}

extension AnimatableProperty {
  /// Часть трансформа (решение 1 плана 9): масштаб с поворотом или сдвиг.
  func get(_ t: Transform2D) -> SIMD4<Float> {
    switch self {
    case .transform: SIMD4(t.scale.x, t.scale.y, t.rotation, 0)
    case .translation: SIMD4(t.translation.x, t.translation.y, 0, 0)
    default: preconditionFailure("\(self) — не часть Transform2D")
    }
  }
}

extension RenderTree {
  public var isAnimating: Bool { !animations.isEmpty }

  /// Tick (спек §9, решение 5): presentation всех идущих анимаций на момент time → в массивы дерева. Paint и смещение —
  /// paintGeneration, layout-свойства — markNeedsLayout. Закончившиеся пишут ровно цель и уходят из таблицы.
  /// Функция (таблица, время): другого состояния не читает. Без аллокаций.
  // ponytail: перелёт (Back, Elastic, недодемпфированная пружина) не зажимается: layout зажимает размеры в диапазон
  // родителя, радиус < 0 рисует прямые углы, opacity ≤ 0 отсекается, цвета зажимает render target. Единственный
  // артефакт — тень «щёлкает», когда blur переходит через 0. Зажимать здесь, если появится свойство без такой защиты.
  public mutating func tickAnimations(at time: Double) {
    var i = 0
    var paintChanged = false
    while i < animations.entries.count {
      let e = animations.entries[i]
      let t = time - e.start
      let v = e.animation.value(from: e.from, to: e.to, velocity: e.velocity, at: t)   // один раз: его же берёт проверка
      let done = e.animation.isSettled(from: e.from, to: e.to, velocity: e.velocity, at: t, value: v)
      write(e.node, e.property, done ? e.to : v)
      if e.property.isLayout { markNeedsLayout(e.node) } else { paintChanged = true }
      if done {
        animations.removeEntry(at: i)
        refreshAnimatingFlag(e.node)
        if nodes[Int(e.node)].flags.contains(.ghost), !nodes[Int(e.node)].flags.contains(.animating) {
          settledGhosts.append(e.node)                     // освобождение меняет записи — после цикла
        }
      } else {
        i += 1
      }
    }
    // Осевшие призраки (решение 2 плана 9): их поддеревья уходят из дерева; родитель перекладывается.
    var g = 0
    while g < settledGhosts.count {
      let node = settledGhosts[g]
      g += 1
      if nodes[Int(node)].flags.contains(.ghost) { removeSubtree(node); paintChanged = true }
    }
    settledGhosts.removeAll(keepingCapacity: true)
    if paintChanged { paintGeneration &+= 1 }
  }

  /// Модель paint: presentation, где у анимируемых свойств — цели (решение 1).
  public func modelPaint(_ i: Int32) -> PaintProps {
    var m = paint[Int(i)]
    guard nodes[Int(i)].flags.contains(.animating) else { return m }
    var k = 0
    while k < AnimatableProperty.paintCases.count {
      let prop = AnimatableProperty.paintCases[k]
      k += 1
      if let t = animations.target(i, prop) { prop.set(&m, t) }
    }
    return m
  }

  public func modelLayout(_ i: Int32) -> LayoutProps {
    var m = layoutProps[Int(i)]
    guard nodes[Int(i)].flags.contains(.animating) else { return m }
    var k = 0
    while k < AnimatableProperty.layoutCases.count {
      let prop = AnimatableProperty.layoutCases[k]
      k += 1
      if let t = animations.target(i, prop) { prop.set(&m, t) }
    }
    return m
  }

  public func modelOffset(_ i: Int32) -> SIMD2<Float> {
    guard nodes[Int(i)].flags.contains(.animating), let t = animations.target(i, .offset) else { return offsets[Int(i)] }
    return SIMD2(t.x, t.y)
  }

  /// Модель трансформа: presentation с целями идущих анимаций масштаба с поворотом и сдвига (решение 1 плана 9;
  /// масштаб/поворот — решение 6 плана 8).
  public func modelTransform(_ i: Int32) -> Transform2D {
    var m = transforms[Int(i)]
    guard nodes[Int(i)].flags.contains(.animating) else { return m }
    if let t = animations.target(i, .transform) { m.scale = SIMD2(t.x, t.y); m.rotation = t.z }
    if let t = animations.target(i, .translation) { m.translation = SIMD2(t.x, t.y) }
    return m
  }

  func present(_ i: Int32, _ p: AnimatableProperty) -> SIMD4<Float> {
    switch p {
    case .offset:
      let o = offsets[Int(i)]
      return SIMD4(o.x, o.y, 0, 0)
    case .transform, .translation:
      return p.get(transforms[Int(i)])
    default:
      return p.isLayout ? p.get(layoutProps[Int(i)]) : p.get(paint[Int(i)])
    }
  }

  mutating func write(_ i: Int32, _ p: AnimatableProperty, _ v: SIMD4<Float>) {
    let n = Int(i)
    switch p {
    case .offset: offsets[n] = SIMD2(v.x, v.y)
    case .transform:
      transforms[n].scale = SIMD2(v.x, v.y)
      transforms[n].rotation = v.z
    case .translation:
      transforms[n].translation = SIMD2(v.x, v.y)
    default:
      if p.isLayout { p.set(&layoutProps[n], v) } else { p.set(&paint[n], v) }
    }
  }

  /// Флаг animating снимается, когда у ноды не осталось записей.
  mutating func refreshAnimatingFlag(_ i: Int32) {
    if nodes[Int(i)].flags.contains(.animating), !animations.hasAny(i) { nodes[Int(i)].flags.remove(.animating) }
  }

  /// Снять вечные записи ноды i (решение 9 плана 14): presentation = цель, как у осевшей записи в tickAnimations —
  /// иначе уходящая нода с repeatForever не осела бы никогда. Обновляет .animating. Вызывается из beginRemoval;
  /// вечные анимации потомков призрака не трогает — они идут, пока он доигрывает, и уходят вместе с ним (free()).
  mutating func dropForeverAnimations(_ i: Int32) {
    var r: UInt8 = 0
    while r < AnimatableProperty.count {
      let p = AnimatableProperty(rawValue: r)!
      r += 1
      guard let e = animations.entry(i, p), e.animation.repeatsForever else { continue }
      write(i, p, e.to)
      animations.cancel(i, p)
    }
    refreshAnimatingFlag(i)
  }
}
