import Blink
import Foundation

struct ChatPhotoCropScreen: View {
  let photo: BlinkPickedPhoto
  let finish: @MainActor @Sendable (BlinkPickedPhoto?) -> Void
  private let original: PhotoCrop
  @State private var crop: PhotoCrop
  @State private var square = false
  @State private var exporting: Task<Void, Never>?
  @State private var exportFailed = false

  init(photo: BlinkPickedPhoto, finish: @escaping @MainActor @Sendable (BlinkPickedPhoto?) -> Void) {
    let original = PhotoCrop(aspectRatio: photo.pixelSize.x / photo.pixelSize.y)
    self.photo = photo
    self.original = original
    self.finish = finish
    _crop = State(wrappedValue: original)
  }

  var body: some View {
    VStack(spacing: 12) {
      PhotoCropCanvas(imageSize: photo.pixelSize, crop: $crop) {
        Image(url: photo.url)
      }
      .allowsHitTesting(exporting == nil)
      .accessibilityLabel("Кадр фотографии")
      .accessibilityValue(square ? "Квадрат" : "Исходное соотношение")
      .accessibilityIdentifier("chat-crop-canvas")
      .accessibilityAction(named: "Сдвинуть влево") { move(SIMD2(-0.1, 0)) }
      .accessibilityAction(named: "Сдвинуть вправо") { move(SIMD2(0.1, 0)) }
      .accessibilityAction(named: "Сдвинуть вверх") { move(SIMD2(0, -0.1)) }
      .accessibilityAction(named: "Сдвинуть вниз") { move(SIMD2(0, 0.1)) }

      VStack(spacing: 2) {
        HStack(spacing: 12) {
          Button(square ? "Исходное" : "Квадрат") {
            square.toggle()
            crop.aspectRatio = square ? 1 : original.aspectRatio
            crop.translation = .zero
          }
          .frame(minHeight: 44)
          .accessibilityIdentifier("chat-crop-ratio")
          Spacer()
          Button("Повернуть") { crop.angle.radians += .pi / 2 }
            .frame(minHeight: 44)
            .accessibilityHint("На 90 градусов по часовой стрелке")
            .accessibilityIdentifier("chat-crop-rotate")
          Spacer()
          Button("Сбросить") { square = false; crop = original }.frame(minHeight: 44)
        }
        Slider("Масштаб", value: Binding(get: { Double(crop.zoom) }, set: { crop.zoom = Float($0) }), in: 1...5, step: 0.25)
          .accessibilityIdentifier("chat-crop-zoom")
      }
      .disabled(exporting != nil)

      if exportFailed { Text("Не удалось обработать фото. Повторите отправку.").font(.footnote) }
      HStack {
        Button("Отмена") { cancel() }.frame(minHeight: 44).accessibilityIdentifier("chat-crop-cancel")
        Spacer()
        if exporting != nil { ProgressView("Обработка фото").frame(width: 30, height: 30) }
        Button("Отправить") { send() }
          .frame(minHeight: 44)
          .disabled(exporting != nil)
          .accessibilityIdentifier("chat-crop-send")
      }
    }
    .padding(16)
    .foregroundColor(.white)
    .background(RGBA(r: 0.08, g: 0.08, b: 0.10))
    .accessibilityAction(.escape) { cancel() }
  }

  private func move(_ delta: SIMD2<Float>) {
    guard exporting == nil, let placement = crop.placement(imageSize: photo.pixelSize, fitting: photo.pixelSize) else { return }
    var next = crop
    next.translation = placement.offset / placement.cropSize + delta
    if let clamped = next.placement(imageSize: photo.pixelSize, fitting: photo.pixelSize) {
      next.translation = clamped.offset / clamped.cropSize
      crop = next
    }
  }

  private func cancel() {
    exporting?.cancel()
    exporting = nil
    Task { @MainActor in finish(nil) }
  }

  private func send() {
    guard exporting == nil else { return }
    exportFailed = false
    let selection = crop
    exporting = Task { @UIActor in
      do {
        let output = selection == original ? photo : try await photo.cropped(selection)
        guard !Task.isCancelled else { return }
        await finish(output)
      } catch {
        guard !Task.isCancelled else { return }
        exporting = nil
        exportFailed = true
      }
    }
  }
}
