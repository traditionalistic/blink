import Foundation

/// An action with a caller-provided label. The label supplies the button's appearance.
public struct Button<Label: View>: View {
  let action: @UIActor () -> Void
  let label: Label
  @Environment(\.isEnabled) private var isEnabled

  public init(action: @escaping @UIActor () -> Void, @ViewBuilder label: () -> Label) {
    self.action = action
    self.label = label()
  }

  public var body: some View {
    label
      .onTapGesture { if isEnabled { action() } }
      .accessibilityAddTraits(isEnabled ? .button : [.button, .notEnabled])
  }
}

extension Button where Label == Text {
  public init(_ title: String, action: @escaping @UIActor () -> Void) {
    self.init(action: action) { Text(title) }
  }
}

private enum ControlEnabledKey: EnvironmentKey {
  static let defaultValue = true
}

extension EnvironmentValues {
  public var isEnabled: Bool {
    get { self[ControlEnabledKey.self] }
    set { if newValue != isEnabled { self[ControlEnabledKey.self] = newValue } }
  }
}

extension View {
  /// Disables controls in this subtree. An enclosing disabled state takes precedence.
  public func disabled(_ disabled: Bool) -> some View {
    ControlAvailability(content: self, disabled: disabled)
  }
}

private struct ControlAvailability<Content: View>: View {
  let content: Content
  let disabled: Bool
  @Environment(\.isEnabled) private var isEnabled

  var body: some View { content.environment(\.isEnabled, isEnabled && !disabled) }
}

/// A title with a decorative icon.
public struct Label<Title: View, Icon: View>: View {
  let title: Title
  let icon: Icon

  public init(@ViewBuilder title: () -> Title, @ViewBuilder icon: () -> Icon) {
    self.title = title()
    self.icon = icon()
  }

  public var body: some View {
    HStack(spacing: 8) {
      icon.accessibilityHidden()
      title
    }
  }
}

extension Label where Title == Text, Icon == Image {
  public init(_ title: String, systemImage: String) {
    self.init { Text(title) } icon: { Image(systemName: systemImage) }
  }
}

/// A labelled on/off control backed by a binding.
public struct Toggle<Label: View>: View {
  let isOn: Binding<Bool>
  let label: Label
  private var tint: RGBA?
  @Environment(\.resolvedTintColor) private var inheritedTint
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.layoutDirection) private var direction

  public init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
    self.isOn = isOn
    self.label = label()
  }

  public func tint(_ color: RGBA) -> Self {
    var copy = self
    copy.tint = color
    return copy
  }

  public var body: some View {
    let on = isOn.wrappedValue
    let offset: Float = (on == (direction == .leftToRight)) ? 10 : -10
    Button(action: {
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { isOn.wrappedValue.toggle() }
    }) {
      HStack(spacing: 12) {
        label
        Spacer()
        ZStack {
          Capsule().fill(on ? tint ?? inheritedTint ?? RGBA(r: 0.19, g: 0.60, b: 0.29) : RGBA(r: 0.45, g: 0.45, b: 0.48))
          Circle().fill(.white).frame(width: 27, height: 27).offset(x: offset)
        }
        .frame(width: 51, height: 31)
        .accessibilityHidden()
      }
      .frame(minHeight: 44)
    }
    .accessibilityAddTraits(.toggleButton)
    .accessibilityValue(on ? "1" : "0")
  }
}

extension Toggle where Label == Text {
  public init(_ title: String, isOn: Binding<Bool>) { self.init(isOn: isOn) { Text(title) } }
}

public enum ProgressViewStyle: Sendable { case automatic, linear, circular }

/// Shows a completion fraction, or an activity indicator when value is nil.
public struct ProgressView: View {
  let fraction: Float?
  let title: String
  private var style = ProgressViewStyle.automatic
  private var fill: RGBA?
  private var track: RGBA?
  @Environment(\.resolvedTintColor) private var inheritedTint
  @Environment(\.foregroundColor) private var foregroundColor
  @Environment(\.layoutDirection) private var direction
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(_ title: String = "Progress", value: Double? = nil, total: Double = 1) {
    self.title = title
    self.fraction = value.map { value in
      guard value.isFinite, total.isFinite, total > 0 else { return 0 }
      return Float(min(max(value / total, 0), 1))
    }
  }

  public func progressViewStyle(_ style: ProgressViewStyle) -> Self {
    var copy = self
    copy.style = style
    return copy
  }

  public func tint(_ color: RGBA) -> Self {
    var copy = self
    copy.fill = color
    return copy
  }

  public func trackTint(_ color: RGBA) -> Self {
    var copy = self
    copy.track = color
    return copy
  }

  private var circular: Bool { style == .circular || (style == .automatic && fraction == nil) }
  private var color: RGBA { fill ?? inheritedTint ?? foregroundColor }
  private var trackColor: RGBA {
    track ?? RGBA(r: color.r, g: color.g, b: color.b, a: color.a * 0.24)
  }

  public var body: some View {
    ZStack {
      if let fraction {
        indicator(fraction, phase: 0, indeterminate: false)
      } else {
        TimelineView(.animation(paused: reduceMotion)) { context in
          let phase = reduceMotion ? 0.5 : Float(context.time.truncatingRemainder(dividingBy: 1.2) / 1.2)
          indicator(0.25, phase: phase, indeterminate: true)
        }
      }
    }
    .accessibilityLabel(title)
    .accessibilityValue(fraction.map { "\(Int(($0 * 100).rounded())) %" } ?? "In progress")
  }

  @ViewBuilder private func indicator(_ fraction: Float, phase: Float, indeterminate: Bool) -> some View {
    if circular {
      ZStack {
        Circle().stroke(trackColor, lineWidth: 3)
        Circle().trim(from: 0, to: fraction)
          .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .rotationEffect(.degrees(360 * phase - 90))
      }
      .frame(minWidth: 20, minHeight: 20)
    } else {
      let x = indeterminate ? (1 - cos(phase * 2 * .pi)) / 2 : 0
      let anchor = UnitPoint(x: direction == .leftToRight ? x : 1 - x, y: 0.5)
      Rectangle(fill: trackColor)
        .overlay {
          Rectangle(fill: color).scaleEffect(x: fraction, anchor: anchor)
        }
        .frame(height: 3)
    }
  }
}
