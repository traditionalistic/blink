#if canImport(UIKit)
import UIKit
#endif

public enum SensoryFeedback: Equatable, Sendable {
  public enum Weight: Equatable, Sendable { case light, medium, heavy }

  case selection, success, warning, error
  case impact(weight: Weight = .medium, intensity: Double = 1)
}

extension View {
  /// Воспроизводит тактильный отклик при смене trigger. Первое значение задаёт начальную точку.
  public func sensoryFeedback<Value: Equatable>(_ feedback: SensoryFeedback, trigger: Value,
                                                 condition: @escaping @UIActor (Value, Value) -> Bool = { _, _ in true })
    -> _ChangeModifier<Self, Value> {
    sensoryFeedback(trigger: trigger) { old, new in condition(old, new) ? feedback : nil }
  }

  public func sensoryFeedback<Value: Equatable>(trigger: Value,
                                                 _ feedback: @escaping @UIActor (Value, Value) -> SensoryFeedback?)
    -> _ChangeModifier<Self, Value> {
    onChange(of: trigger) { old, new in
      if let selected = feedback(old, new) {
        #if canImport(UIKit)
        Task { @MainActor in selected.play() }
        #endif
      }
    }
  }
}

#if canImport(UIKit)
extension SensoryFeedback {
  @MainActor func play() {
    switch self {
    case .selection:
      UISelectionFeedbackGenerator().selectionChanged()
    case .success, .warning, .error:
      let type: UINotificationFeedbackGenerator.FeedbackType = self == .success ? .success : self == .warning ? .warning : .error
      UINotificationFeedbackGenerator().notificationOccurred(type)
    case .impact(let weight, let intensity):
      let style: UIImpactFeedbackGenerator.FeedbackStyle = switch weight {
      case .light: .light
      case .medium: .medium
      case .heavy: .heavy
      }
      guard intensity.isFinite, intensity > 0 else { return }
      UIImpactFeedbackGenerator(style: style).impactOccurred(intensity: CGFloat(min(1, intensity)))
    }
  }
}
#endif
