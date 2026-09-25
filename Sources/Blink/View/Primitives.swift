import Foundation
import os

public enum HorizontalAlignment: Float, Sendable { case leading = 0, center = 0.5, trailing = 1 }
public enum VerticalAlignment: Float, Sendable { case top = 0, center = 0.5, bottom = 1 }

public struct Alignment: Equatable, Sendable {
  public var horizontal: HorizontalAlignment
  public var vertical: VerticalAlignment
  public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) { self.horizontal = horizontal; self.vertical = vertical }
  public static let center = Alignment(horizontal: .center, vertical: .center)
  public static let topLeading = Alignment(horizontal: .leading, vertical: .top)
  public static let top = Alignment(horizontal: .center, vertical: .top)
  public static let topTrailing = Alignment(horizontal: .trailing, vertical: .top)
  public static let leading = Alignment(horizontal: .leading, vertical: .center)
  public static let trailing = Alignment(horizontal: .trailing, vertical: .center)
  public static let bottomLeading = Alignment(horizontal: .leading, vertical: .bottom)
  public static let bottom = Alignment(horizontal: .center, vertical: .bottom)
  public static let bottomTrailing = Alignment(horizontal: .trailing, vertical: .bottom)
  var simd: SIMD2<Float> { SIMD2(horizontal.rawValue, vertical.rawValue) }
}

/// Заливка прямоугольника (нода .rect). Заполняет ограниченные constraints, сжимается при неограниченных (решение 8 плана 2).
public struct Rectangle: PrimitiveView, Equatable {
  public var paint: PaintProps
  public init(fill: RGBA, radii: SIMD4<Float> = .zero) { paint = PaintProps(fill: fill, radii: radii) }
  public init(fill: RGBA, radius: Float) { self.init(fill: fill, radii: SIMD4(repeating: radius)) }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.leaf(Self.self, kind: .rect, paint: view.paint)
  }
}

/// Вертикальный стек (нода .vstack): alignment — по cross-оси x.
public struct VStack<Content: View>: PrimitiveView {
  public var alignment: HorizontalAlignment
  public var spacing: Float
  public let content: Content
  public init(alignment: HorizontalAlignment = .center, spacing: Float = 0, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.spacing = spacing; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .vstack, layout: LayoutProps(alignment: SIMD2(view.alignment.rawValue, 0), spacing: view.spacing), content: view.content)
  }
}

/// Горизонтальный стек (нода .hstack): alignment — по cross-оси y.
public struct HStack<Content: View>: PrimitiveView {
  public var alignment: VerticalAlignment
  public var spacing: Float
  public let content: Content
  public init(alignment: VerticalAlignment = .center, spacing: Float = 0, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.spacing = spacing; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .hstack, layout: LayoutProps(alignment: SIMD2(0, view.alignment.rawValue), spacing: view.spacing), content: view.content)
  }
}

/// Наложение (нода .zstack): дети по alignment, размер — объединение детей.
public struct ZStack<Content: View>: PrimitiveView {
  public var alignment: Alignment
  public let content: Content
  public init(alignment: Alignment = .center, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .zstack, layout: LayoutProps(alignment: view.alignment.simd), content: view.content)
  }
}

/// Растяжимый пробел в стеке (нода .spacer, flexGrow 1).
public struct Spacer: PrimitiveView, Equatable {
  public nonisolated init() {}
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.leaf(Self.self, kind: .spacer, layout: LayoutProps(flexGrow: 1))
  }
}

/// Текстовый лист (нода .text). Шрифт (разрешённый по Dynamic Type) и цвет — из окружения (.font/.foregroundColor), лимит строк — свой.
/// Equatable: при пересборке родителя равные Text не трогают ноду (setText сравнивает props).
public struct Text: PrimitiveView, Equatable {
  public var string: String
  public var maxLines: Int32 = 0
  public nonisolated init(_ s: String) { string = s }
  /// 0 — без лимита; последняя строка усекается с «…».
  public nonisolated func lineLimit(_ n: Int) -> Text { var t = self; t.maxLines = Int32(n); return t }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let env = r.store.environments[Int(r.env)]
    r.text(Self.self, TextProps(view.string, font: env.font.resolved(for: env.dynamicTypeSize), maxLines: view.maxLines,
                                rightToLeft: env.layoutDirection == .rightToLeft), color: env.foregroundColor)
  }
}

/// Картинка (нода .image): заполняет constraints — размер задаёт .frame(); по умолчанию растягивается,
/// scaledToFit() вписывает по центру. Декод — в фоне по первому появлению на экране (решение 8).
public struct Image: PrimitiveView, Equatable {
  public var source: ImageSource
  public var fit = false
  public nonisolated init(url: URL) { source = .file(url) }
  public nonisolated init(data: Data) { source = .data(data) }
  /// Ресурс бандла по имени с расширением ("logo.png"). Нет такого — лог и пустой источник: картинка не рисуется
  /// (раньше молча уходили в путь относительно текущей папки процесса).
  public nonisolated init(named name: String, bundle: Bundle = .main) {
    if let url = bundle.url(forResource: name, withExtension: nil) {
      source = .file(url)
    } else {
      Signposts.diagnostics.error("Image(named:): ресурса \(name, privacy: .public) нет в \(bundle.bundlePath, privacy: .public)")
      source = .data(Data())
    }
  }
  public nonisolated func scaledToFit() -> Image { var i = self; i.fit = true; return i }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.image(Self.self, id: ImageRegistry.shared.id(for: view.source), fit: view.fit)
  }
}
