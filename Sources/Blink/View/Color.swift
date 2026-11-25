import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// An sRGB color with a value for each appearance. A color can also fill a view's proposed area.
public struct Color: PrimitiveView, Hashable, Sendable {
  private let light: RGBA
  private let dark: RGBA

  public nonisolated init(_ value: RGBA) { self.init(light: value, dark: value) }

  public nonisolated init(light: RGBA, dark: RGBA) {
    self.light = light
    self.dark = dark
  }

  /// Loads both appearances of a named color resource. Returns nil if the resource cannot be loaded as sRGB.
  public nonisolated init?(named name: String, bundle: Bundle? = nil) {
    #if canImport(UIKit)
    self.init(variants: { scheme in
      let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
      return UIColor(named: name, in: bundle, compatibleWith: traits)?.resolvedColor(with: traits).cgColor
    })
    #else
    guard let color = NSColor(named: name, bundle: bundle) else { return nil }
    self.init(variants: { Self.components(of: color, in: $0) })
    #endif
  }

  public nonisolated func resolve(in scheme: ColorScheme) -> RGBA { scheme == .dark ? dark : light }

  public static func _reconcile(_ view: Self, _ reconciler: inout Reconciler) {
    let scheme = reconciler.store.environments[Int(reconciler.env)].colorScheme
    reconciler.leaf(Self.self, kind: .rect, paint: PaintProps(fill: view.resolve(in: scheme)))
  }

  private nonisolated static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)

  private nonisolated init?(variants: (ColorScheme) -> CGColor?) {
    func resolve(_ scheme: ColorScheme) -> RGBA? {
      guard let space = Self.sRGB,
            let components = variants(scheme)?.converted(to: space, intent: .defaultIntent, options: nil)?.components,
            components.count == 4 else { return nil }
      return RGBA(r: Float(components[0]), g: Float(components[1]), b: Float(components[2]), a: Float(components[3]))
    }
    guard let light = resolve(.light), let dark = resolve(.dark) else { return nil }
    self.init(light: light, dark: dark)
  }
}

extension Color {
  #if canImport(UIKit)
  private nonisolated init(system color: UIColor, fallback: Color) {
    self = Color(variants: { scheme in
      let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
      return color.resolvedColor(with: traits).cgColor
    }) ?? fallback
  }

  public nonisolated static let primary = Color(system: .label, fallback: .labelFallback)
  public nonisolated static let secondary = Color(system: .secondaryLabel, fallback: .secondaryFallback)
  public nonisolated static let systemBackground = Color(system: .systemBackground, fallback: .backgroundFallback)
  public nonisolated static let secondarySystemBackground = Color(system: .secondarySystemBackground, fallback: .surfaceFallback)
  public nonisolated static let systemBlue = Color(system: .systemBlue, fallback: .blueFallback)
  #else
  private nonisolated static func components(of color: NSColor, in scheme: ColorScheme) -> CGColor? {
    let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    var value: CGColor?
    appearance?.performAsCurrentDrawingAppearance { value = color.usingColorSpace(.sRGB)?.cgColor }
    return value
  }

  private nonisolated init(system color: NSColor, fallback: Color) {
    self = Color(variants: { Self.components(of: color, in: $0) }) ?? fallback
  }

  public nonisolated static let primary = Color(system: .labelColor, fallback: .labelFallback)
  public nonisolated static let secondary = Color(system: .secondaryLabelColor, fallback: .secondaryFallback)
  public nonisolated static let systemBackground = Color(system: .windowBackgroundColor, fallback: .backgroundFallback)
  public nonisolated static let secondarySystemBackground = Color(system: .controlBackgroundColor, fallback: .surfaceFallback)
  public nonisolated static let systemBlue = Color(system: .systemBlue, fallback: .blueFallback)
  #endif

  private nonisolated static let labelFallback = Color(light: .black, dark: .white)
  private nonisolated static let backgroundFallback = Color(light: .white, dark: .black)
  private nonisolated static let secondaryFallback = Color(light: RGBA(r: 0.36, g: 0.36, b: 0.38),
                                                            dark: RGBA(r: 0.65, g: 0.65, b: 0.67))
  private nonisolated static let surfaceFallback = Color(light: RGBA(r: 0.94, g: 0.94, b: 0.96),
                                                          dark: RGBA(r: 0.11, g: 0.11, b: 0.12))
  private nonisolated static let blueFallback = Color(light: RGBA(r: 0, g: 0.48, b: 1), dark: RGBA(r: 0.04, g: 0.52, b: 1))
}

extension View {
  /// Applies an inherited color whose appearance is resolved by each descendant.
  public func foregroundStyle(_ color: Color) -> _EnvironmentModifier<Self, Color?> {
    environment(\.adaptiveForegroundColor, color)
  }

  /// Sets the inherited accent for Blink toggles, sliders, and progress indicators.
  public func tint(_ color: Color) -> _EnvironmentModifier<Self, Color?> {
    environment(\.tintColor, color)
  }

  public func background(_ color: Color, cornerRadius: Float = 0,
                         ignoresSafeAreaEdges edges: Edge.Set = .all) -> some View {
    ColorBackground(color: color, cornerRadius: cornerRadius, edges: edges, content: self)
  }
}

private struct ColorBackground<Content: View>: View {
  let color: Color
  let cornerRadius: Float
  let edges: Edge.Set
  let content: Content
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    content.background(color.resolve(in: scheme), cornerRadius: cornerRadius, ignoresSafeAreaEdges: edges)
  }
}
