#if canImport(UIKit)
import UIKit

/// Остров из UIView (спек §11, решение 7 плана 7) — как UIViewRepresentable у SwiftUI: makeUIView — когда остров впервые
/// попал в кадр, и снова после detach()/attach host'а (view зеркала при этом выбрасываются); updateUIView — сразу после
/// make и после каждой реконсиляции острова (пересобран его родитель). Обе — на main; значение view строится на UIActor
/// и уходит на main, отсюда Sendable (замыкания `@UIActor` Sendable). UIKit-объекты в значении не хранить — создавать в
/// makeUIView: реестр может отпустить старое значение на UIActor. Размер задаёт .frame(): intrinsic size у острова нет.
/// View всегда поверх Metal. Остров внутри элемента accessibility или цели тапа VoiceOver не видит: элемент закрывает
/// своё поддерево.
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
