#if canImport(UIKit)
import UIKit

/// Остров из UIView (спек §11, решение 7 плана 7) — как UIViewRepresentable у SwiftUI: makeUIView — когда остров впервые
/// попал в кадр, и снова после detach()/attach host'а (view зеркала при этом выбрасываются); updateUIView — сразу после
/// make и после каждой реконсиляции острова (пересобран его родитель). Обе — на main; значение view строится на UIActor
/// и уходит на main, отсюда Sendable (замыкания `@UIActor` Sendable). UIKit-объекты в значении не хранить — создавать в
/// makeUIView: реестр может отпустить старое значение на UIActor. Размер задаёт sizeThatFits, без него — .frame():
/// intrinsic size UIKit Blink не читает. View всегда поверх Metal. Остров внутри элемента accessibility или цели тапа
/// VoiceOver не видит: элемент закрывает своё поддерево.
public protocol UIViewRepresentable: _Island {
  associatedtype UIViewType: UIView
  @MainActor func makeUIView() -> UIViewType
  @MainActor func updateUIView(_ view: UIViewType)
  /// Свой размер (решение 3 плана 16): proposal — (предложенная листу ширина, ∞; без границы — ширина host'а), ответ —
  /// конечный (иначе пропускается с диагностикой); лист острова встаёт в него, зажатый constraints. nil (по умолчанию) —
  /// остров заполняет constraints. Host зовёт на main после updateUIView, при смене предложенной ширины и по
  /// BlinkIsland.invalidateSize; новый размер — следующим commit'ом.
  @MainActor func sizeThatFits(_ proposal: SIMD2<Float>, uiView: UIViewType) -> SIMD2<Float>?
  /// Teardown перед снятием view (план 25), как у SwiftUI: остров удалён из дерева или host отцеплен — снять цели,
  /// делегаты, фокус. Culling его не зовёт: спрятанный view хранит состояние. Reattach host'а создаст новый view
  /// makeUIView. По умолчанию ничего.
  @MainActor static func dismantleUIView(_ uiView: UIViewType)
}

extension UIViewRepresentable {
  @MainActor public func _makeView() -> AnyObject { makeUIView() }
  @MainActor public func _updateView(_ view: AnyObject) { updateUIView(view as! UIViewType) }
  @MainActor public func sizeThatFits(_ proposal: SIMD2<Float>, uiView: UIViewType) -> SIMD2<Float>? { nil }
  @MainActor public func _sizeThatFits(_ proposal: SIMD2<Float>, view: AnyObject) -> SIMD2<Float>? {
    sizeThatFits(proposal, uiView: view as! UIViewType)
  }
  @MainActor public static func dismantleUIView(_ uiView: UIViewType) {}
  @MainActor public static func _dismantleView(_ view: AnyObject) { dismantleUIView(view as! UIViewType) }
}

/// Острова host'а (решение 3 плана 16).
public enum BlinkIsland {
  /// Размер острова устарел без новой версии его значения (в поле набран текст): host, в котором лежит view, перемерит
  /// остров sizeThatFits по предложенной ширине; сменился размер — сцене, лист перераскладывается следующим
  /// commit'ом (ponytail: кадр задержки между сменой содержимого и раскладкой). view — view острова или его потомок;
  /// вне host'а — ничего.
  @MainActor public static func invalidateSize(_ view: UIView) {
    var v: UIView? = view
    while let w = v {
      if let host = w as? BlinkHostView { host.invalidateIslandSize(view); return }
      v = w.superview
    }
  }
}
#endif
