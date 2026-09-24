#if canImport(UIKit)
import UIKit

/// Остров из UIView (спек §11, решение 7 плана 7) — как UIViewRepresentable у SwiftUI: makeUIView — один раз, когда
/// остров впервые попал в кадр; updateUIView — сразу после make и после каждой реконсиляции острова (пересобран его
/// родитель). Обе — на main; значение view строится на UIActor и уходит на main, отсюда Sendable (замыкания `@UIActor`
/// Sendable). Размер задаёт .frame(): intrinsic size у острова нет. View всегда поверх Metal.
public protocol UIViewRepresentable: _Island {
  associatedtype UIViewType: UIView
  @MainActor func makeUIView() -> UIViewType
  @MainActor func updateUIView(_ view: UIViewType)
}

extension UIViewRepresentable {
  @MainActor public func _makeView() -> AnyObject { makeUIView() }
  @MainActor public func _updateView(_ view: AnyObject) { updateUIView(view as! UIViewType) }
}
#endif
