#if canImport(UIKit)
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// The UIKit system picker needs no permission to read the rest of the photo library.
/// Keep the picker bridge alive until completion. A nil photo indicates user cancellation.
@MainActor public final class BlinkPhotoPicker: NSObject, PHPickerViewControllerDelegate {
  private var completion: ((Result<BlinkPickedPhoto?, Error>) -> Void)?

  @discardableResult
  public func present(from presenter: UIViewController,
                      completion: @escaping (Result<BlinkPickedPhoto?, Error>) -> Void) -> Bool {
    guard self.completion == nil, presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil else { return false }
    var configuration = PHPickerConfiguration()
    configuration.filter = .images
    configuration.selectionLimit = 1
    configuration.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: configuration)
    picker.modalPresentationStyle = .fullScreen
    picker.delegate = self
    self.completion = completion
    presenter.present(picker, animated: true)
    return true
  }

  public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    guard picker.delegate === self else { return }
    picker.delegate = nil
    let provider = results.first?.itemProvider
    picker.dismiss(animated: true) { [weak self] in
      guard let self else { return }
      guard let provider else { self.finish(.success(nil)); return }
      guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true })
      else { self.finish(.failure(CocoaError(.fileReadUnsupportedScheme))); return }
      provider.loadFileRepresentation(forTypeIdentifier: type) { @Sendable [weak self] url, error in
        let result = Result<BlinkPickedPhoto?, Error> {
          if let error { throw error }
          guard let url else { throw CocoaError(.fileReadUnknown) }
          return try BlinkPickedPhoto(copying: url)
        }
        Task { @MainActor in self?.finish(result) }
      }
    }
  }

  private func finish(_ result: Result<BlinkPickedPhoto?, Error>) {
    let callback = completion
    completion = nil
    callback?(result)
  }
}

public enum BlinkShareItem: Sendable {
  case text(String)
  case url(URL)
  case photo(BlinkPickedPhoto)
}

@MainActor public enum BlinkShareSheet {
  /// Presents the system share sheet. Source geometry is in the anchor view's coordinates.
  @discardableResult
  public static func present(_ items: [BlinkShareItem], from presenter: UIViewController,
                             sourceView: UIView, sourceRect: CGRect? = nil) -> Bool {
    guard !items.isEmpty, let window = presenter.viewIfLoaded?.window, sourceView.window === window,
          presenter.presentedViewController == nil else { return false }
    let objects: [Any] = items.map {
      switch $0 {
      case .text(let value): return value
      case .url(let value): return value
      case .photo(let value): return value.url
      }
    }
    let controller = UIActivityViewController(activityItems: objects, applicationActivities: nil)
    controller.completionWithItemsHandler = { _, _, _, _ in withExtendedLifetime(items) {} }
    if let popover = controller.popoverPresentationController {
      popover.sourceView = sourceView
      popover.sourceRect = sourceRect ?? CGRect(x: sourceView.bounds.midX, y: sourceView.bounds.midY, width: 1, height: 1)
      if sourceRect == nil { popover.permittedArrowDirections = [] }
    }
    presenter.present(controller, animated: true)
    return true
  }
}
#endif
