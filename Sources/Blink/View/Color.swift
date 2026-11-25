import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// An sRGB color that can adapt to light, dark, and increased-contrast appearances.
public struct Color: PrimitiveView, Hashable, Sendable {
  private let light: RGBA
  private let dark: RGBA
  private let highContrastLight: RGBA
  private let highContrastDark: RGBA

  public nonisolated init(_ value: RGBA) { self.init(light: value, dark: value) }

  public nonisolated init(light: RGBA, dark: RGBA) {
    self.init(light: light, dark: dark, highContrastLight: light, highContrastDark: dark)
  }

  public nonisolated init(light: RGBA, dark: RGBA, highContrastLight: RGBA, highContrastDark: RGBA) {
    self.light = light
    self.dark = dark
    self.highContrastLight = highContrastLight
    self.highContrastDark = highContrastDark
  }

  /// Loads a named color resource as sRGB. UIKit loads both contrast variants.
  /// AppKit resolves colors using the system contrast at initialization.
  public nonisolated init?(named name: String, bundle: Bundle? = nil) {
    #if canImport(UIKit)
    self.init(variants: { scheme, contrast in
      let traits = Self.traits(for: scheme, contrast: contrast)
      return UIColor(named: name, in: bundle, compatibleWith: traits)?.resolvedColor(with: traits).cgColor
    })
    #else
    guard let color = NSColor(named: name, bundle: bundle) else { return nil }
    self.init(appKitColor: color)
    #endif
  }

  /// Resolves the standard-contrast value for the given appearance.
  public nonisolated func resolve(in scheme: ColorScheme) -> RGBA { scheme == .dark ? dark : light }

  public nonisolated func resolve(in scheme: ColorScheme, contrast: ColorSchemeContrast) -> RGBA {
    guard contrast == .increased else { return resolve(in: scheme) }
    return scheme == .dark ? highContrastDark : highContrastLight
  }

  public static func _reconcile(_ view: Self, _ reconciler: inout Reconciler) {
    let environment = reconciler.store.environments[Int(reconciler.env)]
    reconciler.leaf(Self.self, kind: .rect, paint: PaintProps(fill: view.resolve(in: environment)))
  }

  private nonisolated static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)

  private nonisolated init?(variants: (ColorScheme, ColorSchemeContrast) -> CGColor?) {
    func resolve(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> RGBA? {
      guard let space = Self.sRGB,
            let components = variants(scheme, contrast)?.converted(to: space, intent: .defaultIntent, options: nil)?.components,
            components.count == 4 else { return nil }
      return RGBA(r: Float(components[0]), g: Float(components[1]), b: Float(components[2]), a: Float(components[3]))
    }
    guard let light = resolve(.light, .standard), let dark = resolve(.dark, .standard) else { return nil }
    self.init(light: light, dark: dark, highContrastLight: resolve(.light, .increased) ?? light,
              highContrastDark: resolve(.dark, .increased) ?? dark)
  }
}

extension Color {
  #if canImport(UIKit)
  private nonisolated static func traits(for scheme: ColorScheme, contrast: ColorSchemeContrast) -> UITraitCollection {
    UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
      .replacing(UITraitAccessibilityContrast.self, value: contrast == .increased ? .high : .normal)
  }

  private nonisolated init(system color: UIColor, fallback: Color) {
    self = Color(variants: { scheme, contrast in
      color.resolvedColor(with: Self.traits(for: scheme, contrast: contrast)).cgColor
    }) ?? fallback
  }

  public nonisolated static let primary = Color(system: .label, fallback: .labelFallback)
  public nonisolated static let secondary = Color(system: .secondaryLabel, fallback: .secondaryFallback)
  public nonisolated static let systemBackground = Color(system: .systemBackground, fallback: .backgroundFallback)
  public nonisolated static let secondarySystemBackground = Color(system: .secondarySystemBackground, fallback: .surfaceFallback)
  public nonisolated static let systemBlue = Color(system: .systemBlue, fallback: .blueFallback)
  #else
  private nonisolated init?(appKitColor color: NSColor) {
    self.init(variants: { scheme, contrast in
      // AppKit selects contrast using the user's system preference.
      guard contrast == .standard else { return nil }
      let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      var value: CGColor?
      appearance?.performAsCurrentDrawingAppearance { value = color.usingColorSpace(.sRGB)?.cgColor }
      return value
    })
  }

  private nonisolated init(system color: NSColor, fallback: Color) {
    self = Color(appKitColor: color) ?? fallback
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
                         ignoresSafeAreaEdges edges: Edge.Set = .all) -> _StyledBackground<Self, Color> {
    _StyledBackground(content: self, style: color, cornerRadius: cornerRadius, edges: edges)
  }
}
