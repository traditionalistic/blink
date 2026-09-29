/// Свойство обёртки `.keyframeAnimator`, которое ведёт дорожка (решение 1 плана 20): opacity — paint, offsetX/offsetY —
/// смещение, scale/scaleX/scaleY/rotation — трансформ (масштаб вокруг центра). rotation — в градусах по часовой, как
/// `rotationEffect(.degrees)`.
public enum KeyframeProperty: Sendable {
  case opacity, offsetX, offsetY, scale, scaleX, scaleY, rotation

  /// Свойство таблицы анимаций и компоненты его SIMD4, которые ведёт дорожка.
  var target: (property: AnimatableProperty, components: ClosedRange<Int>) {
    switch self {
    case .opacity: (.opacity, 0...0)
    case .offsetX: (.offset, 0...0)
    case .offsetY: (.offset, 1...1)
    case .scale: (.transform, 0...1)
    case .scaleX: (.transform, 0...0)
    case .scaleY: (.transform, 1...1)
    case .rotation: (.transform, 2...2)
    }
  }
}

/// По прямой к value за duration секунд.
public struct LinearKeyframe: Sendable {
  let key: Keyframe
  public init(_ value: Float, duration: Double) { key = Keyframe(.linear, value, duration: duration) }
}

/// Сплайн Катмулла — Рома через соседние ключи: скорость на стыках непрерывна, с места и в конце дорожки — 0.
public struct CubicKeyframe: Sendable {
  let key: Keyframe
  public init(_ value: Float, duration: Double) { key = Keyframe(.cubic, value, duration: duration) }
}

/// Пружина от значения и скорости начала отрезка к value, обрезанная по duration. spring — `.spring(…)`.
public struct SpringKeyframe: Sendable {
  let key: Keyframe
  public init(_ value: Float, duration: Double, spring: Animation = .spring()) {
    guard case .spring(let response, let zeta) = spring.kind else { preconditionFailure("SpringKeyframe: spring — не .spring") }
    key = Keyframe(.spring, value, duration: duration, response: response, damping: zeta)
  }
}

/// Скачок в value (0 с).
public struct MoveKeyframe: Sendable {
  let key: Keyframe
  public init(_ value: Float) { key = Keyframe(.move, value, duration: 0) }
}

/// Ключи дорожки подряд: `KeyframeTrack(.offsetY) { CubicKeyframe(-40, duration: 0.3); SpringKeyframe(0, duration: 0.5) }`.
@resultBuilder public enum KeyframeTrackBuilder {
  public static func buildExpression(_ k: LinearKeyframe) -> Keyframe { k.key }
  public static func buildExpression(_ k: CubicKeyframe) -> Keyframe { k.key }
  public static func buildExpression(_ k: SpringKeyframe) -> Keyframe { k.key }
  public static func buildExpression(_ k: MoveKeyframe) -> Keyframe { k.key }
  public static func buildBlock(_ keys: Keyframe...) -> [Keyframe] { keys }
}

/// Дорожка свойства: ключи подряд, первый — от текущего места.
public struct KeyframeTrack: Equatable, Sendable {
  let property: KeyframeProperty
  let keys: [Keyframe]
  public init(_ property: KeyframeProperty, @KeyframeTrackBuilder content: () -> [Keyframe]) {
    self.property = property
    keys = content()
  }
}

/// Дорожки `.keyframeAnimator` подряд.
@resultBuilder public enum KeyframesBuilder {
  public static func buildBlock(_ tracks: KeyframeTrack...) -> [KeyframeTrack] { tracks }
}

extension KeyframeTimeline {
  /// Таймлайн свойства p из дорожек (решение 1 плана 20): у компоненты — последняя дорожка, что её ведёт; поворот —
  /// градусы → радианы. nil — у p нет ни одного ключа.
  init?(_ tracks: [KeyframeTrack], for p: AnimatableProperty) {
    var keys: [Keyframe] = [], ends = SIMD4<Int16>.zero, duration = 0.0
    for c in 0..<4 {
      if let track = tracks.last(where: { $0.property.target.property == p && $0.property.target.components.contains(c) }) {
        var d = 0.0
        for var k in track.keys {
          if track.property == .rotation { k.value = Angle.degrees(k.value).radians }
          d += k.duration
          keys.append(k)
        }
        duration = max(duration, d)
      }
      precondition(keys.count <= Int(Int16.max), "таймлайн: больше \(Int16.max) ключей")
      ends[c] = Int16(keys.count)
    }
    guard !keys.isEmpty else { return nil }
    self.init(keys: keys, ends: ends, duration: duration)
  }
}

/// Бокс `.keyframeAnimator`: trigger, повтор и дорожки прошлого прохода.
final class KeyframeBox<T: Equatable>: ElementBox {
  var trigger: T
  var repeating: Bool
  var tracks: [KeyframeTrack]
  init(_ trigger: T, _ repeating: Bool, _ tracks: [KeyframeTrack]) {
    self.trigger = trigger; self.repeating = repeating; self.tracks = tracks
  }
}

/// Keyframe-анимация (решение 1 плана 20): обёртка .zstack, как у `.offset` — без анимации тождество. Смена trigger
/// играет дорожки с текущего места: по записи `AnimationTable` на opacity, смещение и трансформ обёртки, кадры идут
/// tick'ом без пересборки view. repeating — по кругу с появления, заново при смене дорожек; снятый повтор ставит обёртку
/// в конечные значения. Модель обёртки — конечные значения дорожек. Reduce Motion: смещение и трансформ — сразу в конец,
/// opacity играет.
/// ponytail: FLIP (решение 5 плана 9) делит с обёрткой канал смещения — обёртка с идущими дорожками смещения при
/// перестановке соседей под анимацией не едет со старого места, а встаёт на новое сразу (дорожки идут дальше). Апгрейд —
/// своё свойство сдвига раскладки, которое snapshot складывает с offset (см. `RenderTree.slide`).
public struct _KeyframeModifier<Content: View, T: Equatable>: PrimitiveView {
  let trigger: T
  let repeating: Bool
  let tracks: [KeyframeTrack]
  let content: Content
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .zstack) { KeyframeBox(view.trigger, view.repeating, view.tracks) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: KeyframeBox<T>.self)
    let n = r.store.elements[Int(e)].node
    let play = created ? view.repeating
      : box.trigger != view.trigger || view.repeating && (!box.repeating || box.tracks != view.tracks)
    if play || box.repeating && !view.repeating {
      let reduce = r.store.environments[Int(r.env)].accessibilityReduceMotion
      for p in [AnimatableProperty.opacity, .offset, .transform] {
        // Свойство без дорожек (или повтор снят) теряет вечную запись прошлых дорожек.
        guard play, let timeline = KeyframeTimeline(view.tracks, for: p) else { r.tree.dropForeverAnimation(n, p); continue }
        // Дорожки, запущенные транзакцией с completion, — её записи (задача 8 плана 21); повтор идёт сам по себе, как
        // keyframeAnimator у SwiftUI, и её completion не держит.
        r.tree.startKeyframes(n, p, timeline, repeating: view.repeating, animated: !reduce || p == .opacity,
                              group: view.repeating ? 0 : r.animation?.group ?? 0, time: r.time)
      }
    }
    box.trigger = view.trigger; box.repeating = view.repeating; box.tracks = view.tracks
    r.place(n)
    let saved = (r.parentNode, r.prevNode)
    r.parentNode = n; r.prevNode = RenderTree.none
    r.children(of: e) { $0.child(view.content) }
    (r.parentNode, r.prevNode) = saved
    r.finish(e)
  }
}

extension View {
  /// Как `keyframeAnimator(initialValue:trigger:)` у SwiftUI, но дорожки ведут свойства обёртки (`KeyframeProperty`), а
  /// не значение: `.keyframeAnimator(trigger: likes) { KeyframeTrack(.offsetY) { SpringKeyframe(-40, duration: 0.3) … } }`.
  public func keyframeAnimator<T: Equatable>(trigger: T, repeating: Bool = false,
                                             @KeyframesBuilder tracks: () -> [KeyframeTrack]) -> _KeyframeModifier<Self, T> {
    .init(trigger: trigger, repeating: repeating, tracks: tracks(), content: self)
  }
}
