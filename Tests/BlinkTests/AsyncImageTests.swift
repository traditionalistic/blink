import Foundation
import Testing
@testable import Blink

private final class AsyncImageProtocol: URLProtocol, @unchecked Sendable {
  private static let png = Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAAXNSR0IArs4c6QAAADhlWElmTU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAAqACAAQAAAABAAAACKADAAQAAAABAAAACAAAAAC2TFloAAAAF0lEQVQYGWNkYPj/nwEPYMIjB5YaHgoAEF0CDh+PWwkAAAAASUVORK5CYII="
  )!

  override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "blink.test" }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url,
          let response = HTTPURLResponse(url: url, statusCode: url.path == "/missing" ? 404 : 200,
                                         httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])
    else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: url.path == "/invalid" ? Data([1, 2, 3]) : Self.png)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private func imageSession() -> URLSession {
  let configuration = URLSessionConfiguration.ephemeral
  configuration.protocolClasses = [AsyncImageProtocol.self]
  return URLSession(configuration: configuration)
}

@Test @UIActor func asyncImageDownloadsAValidatedFileForTheLifetimeOfTheImage() async throws {
  let session = imageSession()
  defer { session.invalidateAndCancel() }
  var image: Image? = try await AsyncImageFile.load(URL(string: "https://blink.test/image")!, session: session)
  guard case .file(let file) = image?.source else {
    Issue.record("The downloaded image should use a local file")
    return
  }
  #expect(ImageDecoder.decode(.file(file), maxPixel: 8)?.width == 8)
  image = nil
  #expect(!FileManager.default.fileExists(atPath: file.path))

  await #expect(throws: URLError(.badServerResponse)) {
    try await AsyncImageFile.load(URL(string: "https://blink.test/missing")!, session: session)
  }
  await #expect(throws: CocoaError(.fileReadCorruptFile)) {
    try await AsyncImageFile.load(URL(string: "https://blink.test/invalid")!, session: session)
  }
}

@Test @UIActor func asyncImageChangesPhaseWhenItsURLChanges() async throws {
  let scene = Scene(viewport: SIMD2(100, 100))
  let session = imageSession()
  defer { session.invalidateAndCancel() }
  var phase = ""
  func install(_ path: String?) {
    let url = path.flatMap { URL(string: "https://blink.test/\($0)") }
    scene.setContent(AsyncImage(url: url, session: session) { result in
      switch result {
      case .empty: Text("empty").onAppear { phase = "empty" }
      case .success: Text("success").onAppear { phase = "success" }
      case .failure: Text("failure").onAppear { phase = "failure" }
      }
    })
    scene.commit()
  }
  func waitFor(_ target: String) async throws -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(3)
    while clock.now < deadline, phase != target {
      try await Task.sleep(for: .milliseconds(5))
    }
    return phase == target
  }

  install(nil)
  #expect(phase == "empty")
  install("image")
  try #require(await waitFor("success"))
  install("missing")
  #expect(phase == "empty")
  try #require(await waitFor("failure"))
  install(nil)
  #expect(phase == "empty")
}
