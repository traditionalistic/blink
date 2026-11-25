import Foundation

public enum AsyncImagePhase: Sendable {
  case empty
  case success(Image)
  case failure(any Error)

  public var image: Image? {
    if case .success(let image) = self { return image }
    return nil
  }

  public var error: (any Error)? {
    if case .failure(let error) = self { return error }
    return nil
  }
}

/// Loads a local file or an HTTP image and builds content for the current phase.
/// Changing the URL or removing the view cancels the previous request.
public struct AsyncImage<Content: View>: View {
  let url: URL?
  let session: URLSession
  let content: @UIActor (AsyncImagePhase) -> Content
  @State private var result: LoadedPhase?

  public init(url: URL?, @ViewBuilder content: @escaping @UIActor (AsyncImagePhase) -> Content) {
    self.init(url: url, session: .shared, content: content)
  }

  init(url: URL?, session: URLSession, @ViewBuilder content: @escaping @UIActor (AsyncImagePhase) -> Content) {
    self.url = url
    self.session = session
    self.content = content
  }

  private struct LoadedPhase: Sendable {
    let url: URL
    let phase: AsyncImagePhase
  }

  public var body: some View {
    content(result?.url == url ? result?.phase ?? .empty : .empty)
      .task(id: url) {
        result = nil
        guard let url else { return }
        let phase: AsyncImagePhase
        do { phase = .success(try await AsyncImageFile.load(url, session: session)) }
        catch { phase = .failure(error) }
        guard !Task.isCancelled else { return }
        result = LoadedPhase(url: url, phase: phase)
      }
  }
}

extension AsyncImage where Content == DefaultAsyncImageContent {
  public init(url: URL?) { self.init(url: url) { DefaultAsyncImageContent(phase: $0) } }
}

public struct DefaultAsyncImageContent: View {
  let phase: AsyncImagePhase

  public var body: some View {
    if let image = phase.image {
      image.scaledToFit()
    } else {
      Rectangle(fill: RGBA(r: 0.5, g: 0.5, b: 0.5, a: 0.18))
    }
  }
}

/// Keeps transferred bytes on disk and usable by the renderer while the Image is held.
final class AsyncImageFile: Sendable, Equatable {
  let url: URL

  private init(url: URL) { self.url = url }
  static func == (a: AsyncImageFile, b: AsyncImageFile) -> Bool { a === b }
  deinit { try? FileManager.default.removeItem(at: url) }

  static func load(_ url: URL, session: URLSession) async throws -> Image {
    try Task.checkCancellation()
    if url.isFileURL {
      try validate(url)
      try Task.checkCancellation()
      return Image(url: url)
    }
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
      throw URLError(.unsupportedURL)
    }
    let (staging, response) = try await session.download(from: url)
    defer { try? FileManager.default.removeItem(at: staging) }
    guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
      throw URLError(.badServerResponse)
    }
    try Task.checkCancellation()
    try validate(staging)

    let file = AsyncImageFile(url: FileManager.default.temporaryDirectory
      .appendingPathComponent("blink-image-\(UUID().uuidString)"))
    try FileManager.default.moveItem(at: staging, to: file.url)
    try Task.checkCancellation()
    return Image(file: file)
  }

  private static func validate(_ url: URL) throws {
    guard ImageDecoder.decode(.file(url), maxPixel: 16) != nil else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }
}
