import Foundation

/// A horizontal slider that updates a bound value by touch or accessibility adjustment.
public struct Slider: View {
  let value: Binding<Double>
  let bounds: ClosedRange<Double>
  let step: Double?
  let title: String
  @State private var trackGeometry = SIMD2<Float>.zero
  @Environment(\.layoutDirection) private var direction
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.resolvedTintColor) private var inheritedTint

  private static let thumbRadius: Float = 12
  private static let tint = RGBA(r: 0.18, g: 0.50, b: 0.95)

  public init(_ title: String = "Value", value: Binding<Double>, in bounds: ClosedRange<Double> = 0...1,
              step: Double? = nil) {
    self.title = title
    self.value = value
    self.bounds = bounds
    let span = bounds.upperBound - bounds.lowerBound
    self.step = step.flatMap { $0.isFinite && $0 > 0 && (span / $0).isFinite ? $0 : nil }
  }

  private var span: Double { bounds.upperBound - bounds.lowerBound }
  private var enabled: Bool { isEnabled && span.isFinite && span > 0 }
  private var current: Double {
    let candidate = value.wrappedValue
    return candidate.isFinite ? clamp(candidate) : bounds.lowerBound
  }
  private var fraction: Float { span > 0 && span.isFinite ? Float((current - bounds.lowerBound) / span) : 0 }
  private var travel: Float { max(0, trackGeometry.y - 2 * Self.thumbRadius) }

  public var body: some View {
    let rtl = direction == .rightToLeft
    ZStack {
      ZStack {
        Capsule().fill(RGBA(r: 0.46, g: 0.46, b: 0.48))
        Rectangle(fill: inheritedTint ?? Self.tint)
          .scaleEffect(x: fraction, anchor: rtl ? .trailing : .leading)
      }
      .frame(height: 4)
      .clipShape(.capsule)
      .padding(Insets(leading: Self.thumbRadius, trailing: Self.thumbRadius))
      Circle().fill(.white).frame(width: 2 * Self.thumbRadius, height: 2 * Self.thumbRadius)
        .offset(x: (rtl ? 0.5 - fraction : fraction - 0.5) * travel)
    }
    .frame(minWidth: 44, minHeight: 44)
    .opacity(enabled ? 1 : 0.55)
    .onGeometryChange(for: SIMD2<Float>.self, of: { SIMD2($0.frame.x, $0.frame.width) }) { trackGeometry = $0 }
    .onSpatialTapGesture { setFromPoint($0.x) }
    .onDrag(axis: .horizontal, changed: { setFromPoint($0.location.x) })
    .accessibilityLabel(title)
    .accessibilityValue(current.formatted(.number.precision(.fractionLength(0...3))))
    .accessibilityAddTraits(enabled ? [] : .notEnabled)
    .accessibilityAdjustableAction { adjust($0) }
  }

  private func clamp(_ value: Double) -> Double { min(max(value, bounds.lowerBound), bounds.upperBound) }

  private func setFromPoint(_ x: Float) {
    guard enabled, travel > 0, x.isFinite else { return }
    let progress = Double(min(max((x - trackGeometry.x - Self.thumbRadius) / travel, 0), 1))
    let proposed = bounds.lowerBound + (direction == .rightToLeft ? 1 - progress : progress) * span
    let snapped: Double
    if let step {
      let index = ((proposed - bounds.lowerBound) / step).rounded()
      let gridPoint = clamp(bounds.lowerBound.addingProduct(index, step))
      snapped = bounds.upperBound - proposed < abs(gridPoint - proposed) ? bounds.upperBound : gridPoint
    } else {
      snapped = clamp(proposed)
    }
    if value.wrappedValue != snapped { value.wrappedValue = snapped }
  }

  private func adjust(_ direction: AccessibilityAdjustmentDirection) {
    guard enabled else { return }
    let change: Double
    if let step {
      let index = (current - bounds.lowerBound) / step
      let nearest = index.rounded()
      let normalized = abs(index - nearest) <= index.ulp * 4 ? nearest : index
      let next = direction == .increment ? floor(normalized) + 1 : ceil(normalized) - 1
      change = clamp(bounds.lowerBound.addingProduct(next, step))
    } else {
      let delta = span / 10
      change = clamp(current + (direction == .increment ? delta : -delta))
    }
    if value.wrappedValue != change { value.wrappedValue = change }
  }
}
