#if canImport(UIKit)
import UIKit
#endif

/// Признаки ввода поля (план 25): клавиатура, тип содержимого, автокапитализация, автоисправление. Наследуются холодным
/// окружением (EnvironmentExtras) — сцена без полей их не хранит и не читает. Один ключ на все: модификатор пишет своё
/// поле (путь ключа через `textInputTraits`), остальные остаются от предка. nil — системное значение. Клавиатура и тип
/// содержимого — сырые значения UIKit: ядро и Mac-тесты — без UIKit.
struct TextInputTraits: Equatable, Sendable {
  var keyboard: Int?
  var contentType: String?
  var autocapitalization: TextInputAutocapitalization?
  var autocorrectionDisabled = false
  var returnKey: SubmitLabel?
}

/// Автокапитализация ввода, как `TextInputAutocapitalization` SwiftUI.
public struct TextInputAutocapitalization: Equatable, Sendable {
  /// Значение UITextAutocapitalizationType.
  let raw: Int
  public static let never = Self(raw: 0)
  public static let words = Self(raw: 1)
  public static let sentences = Self(raw: 2)
  public static let characters = Self(raw: 3)
}

/// Лимит строк `.lineLimit` (план 25), нормализованный: min ≥ 1, max ≥ min. Int как есть — без сужения и traps;
/// `Text` сужает до Int32 насыщением.
public struct LineLimits: Equatable, Sendable {
  let min: Int
  let max: Int
  init(min: Int, max: Int) {
    self.min = Swift.max(1, min)
    self.max = Swift.max(self.min, max)
  }
}

private enum TextInputTraitsKey: EnvironmentKey { static let defaultValue = TextInputTraits() }
private enum LineLimitKey: EnvironmentKey { static let defaultValue: LineLimits? = nil }

extension EnvironmentValues {
  var textInputTraits: TextInputTraits {
    get { self[TextInputTraitsKey.self] }
    set { self[TextInputTraitsKey.self] = newValue }
  }
  /// nil — без лимита.
  var lineLimit: LineLimits? {
    get { self[LineLimitKey.self] }
    set { self[LineLimitKey.self] = newValue }
  }
}

extension View {
  public func submitLabel(_ label: SubmitLabel) -> _EnvironmentModifier<Self, SubmitLabel?> {
    environment(\.textInputTraits.returnKey, label)
  }

  public func textInputAutocapitalization(_ autocapitalization: TextInputAutocapitalization?)
    -> _EnvironmentModifier<Self, TextInputAutocapitalization?> {
    environment(\.textInputTraits.autocapitalization, autocapitalization)
  }
  public func autocorrectionDisabled(_ disable: Bool = true) -> _EnvironmentModifier<Self, Bool> {
    environment(\.textInputTraits.autocorrectionDisabled, disable)
  }
  /// Не больше limit строк (nil — без лимита): вертикальному полю — рост до limit, `Text` без своего лимита — усечение.
  /// Свой `Text.lineLimit` ближе и побеждает, как у SwiftUI.
  public func lineLimit(_ limit: Int?) -> _EnvironmentModifier<Self, LineLimits?> {
    environment(\.lineLimit, limit.map { LineLimits(min: 1, max: $0) })
  }
  /// Вертикальное поле — от lowerBound до upperBound строк, дальше прокрутка внутри; `Text` — не больше upperBound.
  public func lineLimit(_ limit: ClosedRange<Int>) -> _EnvironmentModifier<Self, LineLimits?> {
    environment(\.lineLimit, LineLimits(min: limit.lowerBound, max: limit.upperBound))
  }
}

#if canImport(UIKit)
extension View {
  public func keyboardType(_ type: UIKeyboardType) -> _EnvironmentModifier<Self, Int?> {
    environment(\.textInputTraits.keyboard, type.rawValue)
  }
  public func textContentType(_ textContentType: UITextContentType?) -> _EnvironmentModifier<Self, String?> {
    environment(\.textInputTraits.contentType, textContentType?.rawValue)
  }
}
#endif
