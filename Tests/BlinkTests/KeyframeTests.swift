import Testing
@testable import Blink

/// Часы, которые двигает тест (класс, а не захваченная var: UIActor-замыкание в Swift 6 — Sendable).
@UIActor private final class Clock { var now = 0.0 }

/// Квадрат 10 × 10 с keyframe-обёрткой снаружи: обёртка — первая нода под корнем.
private struct Keyed: View {
  var trigger: Int
  var repeating = false
  var tracks: [KeyframeTrack]
  var body: some View {
    Rectangle(fill: .white).frame(width: 10, height: 10)
      .keyframeAnimator(trigger: trigger, repeating: repeating, tracks: all)   // не литерал — builder не применяется
  }
  func all() -> [KeyframeTrack] { tracks }
}

/// Прыжок: y 0 → 100 → 0 за 0.5 + 0.5 с.
private let hop = KeyframeTrack(.offsetY) {
  LinearKeyframe(100, duration: 0.5)
  LinearKeyframe(0, duration: 0.5)
}

@UIActor private func scene(_ clock: Clock, reduceMotion: Bool = false) -> Scene {
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  if reduceMotion { s.updateEnvironment { $0.accessibilityReduceMotion = true } }
  return s
}

@UIActor private func wrapper(_ s: Scene) -> Int { Int(s.tree.children(of: s.root)[0]) }

/// Маунт с trigger 0, смена на 1 в t = 0 и смещение y обёртки в моменты times (по возрастанию).
@UIActor private func offsetsY(_ tracks: [KeyframeTrack], at times: [Double]) -> [Float] {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Keyed(trigger: 0, tracks: tracks)); s.commit()
  s.setContent(Keyed(trigger: 1, tracks: tracks)); s.commit()
  return times.map { t in clock.now = t; s.commit(); return s.tree.offsets[wrapper(s)].y }
}

@Test @UIActor func linearKeyframesHitTheirValuesOnTime() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Keyed(trigger: 0, tracks: [hop])); s.commit()
  #expect(!s.tree.isAnimating)                                             // без repeating появление не играет
  s.setContent(Keyed(trigger: 1, tracks: [hop])); s.commit()
  #expect(s.tree.isAnimating && s.tree.animations.count == 1)
  clock.now = 0.25; s.commit()
  #expect(abs(s.tree.offsets[wrapper(s)].y - 50) < 1e-3)
  clock.now = 0.5; s.commit()
  #expect(abs(s.tree.offsets[wrapper(s)].y - 100) < 1e-3)
  clock.now = 1; s.commit()
  #expect(s.tree.offsets[wrapper(s)] == .zero && !s.tree.isAnimating)
}

/// Катмулл — Ром: в ключах значения точные, на стыке скорость непрерывна (односторонние производные второго порядка
/// слева и справа совпадают; у линейных ключей там скачок 200 → −120).
@Test @UIActor func cubicKeyframesPassThroughKeysWithContinuousVelocity() {
  let track = KeyframeTrack(.offsetY) {
    CubicKeyframe(100, duration: 0.5)
    CubicKeyframe(40, duration: 0.5)
    CubicKeyframe(0, duration: 0.5)
  }
  let h = 0.01
  let y = offsetsY([track], at: [0.5 - 2 * h, 0.5 - h, 0.5, 0.5 + h, 0.5 + 2 * h, 1, 1.5])
  #expect(abs(y[2] - 100) < 1e-3 && abs(y[5] - 40) < 1e-3 && y[6] == 0)
  let left = (3 * y[2] - 4 * y[1] + y[0]) / Float(2 * h)
  let right = (-3 * y[2] + 4 * y[3] - y[4]) / Float(2 * h)
  #expect(abs(left - right) < 1, "скорость слева \(left), справа \(right)")
  #expect(abs(left - 40) < 1)                                              // касательная (40 − 0) / (1 − 0)
}

@Test @UIActor func springKeyframeArrivesByTheEndOfItsSegment() {
  let track = KeyframeTrack(.offsetY) {
    SpringKeyframe(100, duration: 1.5, spring: .spring(response: 0.3, dampingFraction: 0.8))
    LinearKeyframe(0, duration: 0.5)
  }
  let y = offsetsY([track], at: [0.1, 1.45, 1.75])
  #expect(y[0] > 0 && y[0] < 100)
  #expect(abs(y[1] - 100) < 0.5)
  #expect(abs(y[2] - 50) < 0.5)                                            // следующий отрезок — от конца пружины
}

@Test @UIActor func moveKeyframeJumps() {
  let track = KeyframeTrack(.offsetY) {
    LinearKeyframe(50, duration: 0.5)
    MoveKeyframe(100)
    LinearKeyframe(100, duration: 0.5)
  }
  let y = offsetsY([track], at: [0.49, 0.51])
  #expect(abs(y[0] - 49) < 1e-3 && y[1] == 100)
}

/// Дорожки x и y одного свойства — одна запись, у каждой свои ключи и времена; длительность — наибольшая.
@Test @UIActor func tracksOfOneComponentPropertyRunOnTheirOwnTimes() {
  let clock = Clock()
  let s = scene(clock)
  let tracks = [
    KeyframeTrack(.offsetX) { LinearKeyframe(100, duration: 1) },
    KeyframeTrack(.offsetY) {
      LinearKeyframe(30, duration: 0.3)
      LinearKeyframe(0, duration: 0.3)
    },
  ]
  s.setContent(Keyed(trigger: 0, tracks: tracks)); s.commit()
  s.setContent(Keyed(trigger: 1, tracks: tracks)); s.commit()
  #expect(s.tree.animations.count == 1)
  clock.now = 0.3; s.commit()
  #expect(abs(s.tree.offsets[wrapper(s)].x - 30) < 1e-3 && abs(s.tree.offsets[wrapper(s)].y - 30) < 1e-3)
  clock.now = 0.8; s.commit()
  #expect(abs(s.tree.offsets[wrapper(s)].x - 80) < 1e-3 && s.tree.offsets[wrapper(s)].y == 0 && s.tree.isAnimating)
  clock.now = 1; s.commit()
  #expect(s.tree.offsets[wrapper(s)] == SIMD2(100, 0) && !s.tree.isAnimating)
}

/// Масштаб и поворот — одна запись `.transform`; поворот в градусах по часовой, внутри — радианы.
@Test @UIActor func scaleAndRotationTracksDriveTheTransform() {
  let clock = Clock()
  let s = scene(clock)
  let tracks = [
    KeyframeTrack(.scale) { LinearKeyframe(2, duration: 1) },
    KeyframeTrack(.rotation) { LinearKeyframe(90, duration: 1) },
  ]
  s.setContent(Keyed(trigger: 0, tracks: tracks)); s.commit()
  s.setContent(Keyed(trigger: 1, tracks: tracks)); s.commit()
  clock.now = 0.5; s.commit()
  let t = s.tree.transforms[wrapper(s)]
  #expect(abs(t.scale.x - 1.5) < 1e-4 && abs(t.scale.y - 1.5) < 1e-4 && abs(t.rotation - .pi / 4) < 1e-4)
  #expect(s.tree.modelTransform(Int32(wrapper(s))).rotation == Angle.degrees(90).radians)   // модель — конец
}

@Test @UIActor func onlyAChangedTriggerRestarts() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Keyed(trigger: 0, tracks: [hop])); s.commit()
  s.setContent(Keyed(trigger: 1, tracks: [hop])); s.commit()
  clock.now = 0.25; s.setContent(Keyed(trigger: 1, tracks: [hop])); s.commit()   // тот же trigger — не с начала
  clock.now = 0.5; s.commit()
  #expect(abs(s.tree.offsets[wrapper(s)].y - 100) < 1e-3)
  clock.now = 1.2; s.commit()
  s.setContent(Keyed(trigger: 1, tracks: [hop])); s.commit()
  #expect(!s.tree.isAnimating)
  s.setContent(Keyed(trigger: 2, tracks: [hop])); s.commit()                     // новый — заново
  clock.now = 1.45; s.commit()
  #expect(abs(s.tree.offsets[wrapper(s)].y - 50) < 1e-3)
}

/// Новый trigger посреди полёта: первый отрезок — от текущего presentation (y 50 → 100 за 0.5 с).
@Test @UIActor func aTriggerMidFlightRestartsFromThePresentation() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Keyed(trigger: 0, tracks: [hop])); s.commit()
  s.setContent(Keyed(trigger: 1, tracks: [hop])); s.commit()
  clock.now = 0.25; s.commit()
  s.setContent(Keyed(trigger: 2, tracks: [hop])); s.commit()
  clock.now = 0.5; s.commit()
  #expect(abs(s.tree.offsets[wrapper(s)].y - 75) < 1e-3 && s.tree.animations.count == 1)
}

/// repeating: играет с появления по кругу — в t и t + длительность одно значение; не оседает.
@Test @UIActor func repeatingLoopsFromAppearance() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Keyed(trigger: 0, repeating: true, tracks: [hop])); s.commit()
  var y: [Float] = []
  for t in [0.25, 0.75, 1.25, 1.75, 10.25] {
    clock.now = t; s.commit()
    y.append(s.tree.offsets[wrapper(s)].y)
  }
  #expect(abs(y[0] - 50) < 1e-3 && abs(y[1] - 50) < 1e-3)
  #expect(abs(y[2] - y[0]) < 1e-3 && abs(y[3] - y[1]) < 1e-3 && abs(y[4] - y[0]) < 1e-3)
  #expect(s.tree.isAnimating)
  s.setContent(Keyed(trigger: 0, repeating: false, tracks: [hop])); s.commit()   // повтор снят — стоит в конце
  #expect(!s.tree.isAnimating && s.tree.offsets[wrapper(s)] == .zero)
}

/// Спиннер с повтором, перезапущенный на полпути (новый trigger в t = 0.5, поворот π): круг — с покоя, полный оборот, а не
/// пол-оборота с места перезапуска; дальние круги начинаются с покоя, а не с π.
@Test @UIActor func aRepeatingSpinnerRestartedHalfwayTurnsAFullTurnFromRest() {
  let clock = Clock()
  let s = scene(clock)
  let spin = [KeyframeTrack(.rotation) { LinearKeyframe(360, duration: 1) }]
  s.setContent(Keyed(trigger: 0, repeating: true, tracks: spin)); s.commit()
  clock.now = 0.5; s.commit()
  #expect(abs(s.tree.transforms[wrapper(s)].rotation - .pi) < 1e-4)
  s.setContent(Keyed(trigger: 1, repeating: true, tracks: spin)); s.commit()
  var r: [Float] = []
  for t in [0.75, 1.25, 1.5, 1.75, 10.75] { clock.now = t; s.commit(); r.append(s.tree.transforms[wrapper(s)].rotation) }
  #expect(abs(r[0] - .pi / 2) < 1e-4 && abs(r[1] - 3 * .pi / 2) < 1e-4)   // четверть и три четверти оборота
  #expect(abs(r[2]) < 1e-4)                                                // начало следующего круга — покой
  #expect(abs(r[3] - r[0]) < 1e-4 && abs(r[4] - r[0]) < 1e-4)              // дальние круги — те же
}

/// Точка индикатора с вечным прыжком под баннером, который вставляется анимированно.
private struct Typing: View {
  var show: Bool
  var body: some View {
    VStack(spacing: 0) {
      if show { Rectangle(fill: .white).frame(width: 10, height: 20) }
      Rectangle(fill: .white).frame(width: 10, height: 10).keyframeAnimator(trigger: 0, repeating: true) { hop }
    }
  }
}

/// FLIP соседа не снимает keyframe-дорожки: обёртка встаёт на новое место сразу, прыжок идёт дальше по кругу.
@Test @UIActor func layoutAnimationKeepsARepeatingKeyframeLoop() {
  let clock = Clock()
  let s = scene(clock)
  s.setContent(Typing(show: false)); s.commit()
  clock.now = 0.1; s.commit()
  withAnimation(.linear(duration: 1)) { s.setContent(Typing(show: true)) }
  s.commit()
  let dot = s.tree.children(of: s.tree.children(of: s.root)[0])[1]
  #expect(s.tree.animations.entry(dot, .offset)?.timeline != nil)
  var y: [Float] = []
  for t in [0.25, 1.25] { clock.now = t; s.commit(); y.append(s.tree.offsets[Int(dot)].y) }
  #expect(abs(y[0] - 50) < 1e-3 && abs(y[1] - 50) < 1e-3)
}

/// Reduce Motion: смещение — сразу в конечное значение, opacity играет.
@Test @UIActor func reduceMotionJumpsMovementButPlaysOpacity() {
  let clock = Clock()
  let s = scene(clock, reduceMotion: true)
  let tracks = [
    KeyframeTrack(.offsetY) { LinearKeyframe(100, duration: 1) },
    KeyframeTrack(.opacity) { LinearKeyframe(0.2, duration: 1) },
  ]
  s.setContent(Keyed(trigger: 0, tracks: tracks)); s.commit()
  s.setContent(Keyed(trigger: 1, tracks: tracks)); s.commit()
  #expect(s.tree.offsets[wrapper(s)] == SIMD2(0, 100))
  clock.now = 0.5; s.commit()
  #expect(abs(s.tree.paint[wrapper(s)].opacity - 0.6) < 1e-4)
}
