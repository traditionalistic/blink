import UIKit
import Blink

struct ChatMessage: Identifiable, Equatable, Sendable {
  let id: Int
  let text: String
  let outgoing: Bool
}

/// Пузырь по тексту: исходящие справа синие, входящие слева серые, ширина — до 280.
struct Bubble: View, Equatable {
  let message: ChatMessage
  var body: some View {
    HStack(spacing: 0) {
      if message.outgoing { Spacer() }
      Text(message.text)
        .padding(Insets(top: 8, leading: 12, bottom: 8, trailing: 12))
        .background(message.outgoing ? RGBA(r: 0.23, g: 0.48, b: 0.96) : RGBA(r: 0.22, g: 0.22, b: 0.26), cornerRadius: 18)
        .frame(maxWidth: 280)
      if !message.outgoing { Spacer() }
    }
    .padding(Insets(top: 3, leading: 10, bottom: 3, trailing: 10))
  }
}

/// Поле композера: как TextFieldIsland демо `form`, но пустое значение (после отправки) стирает и набираемый текст.
struct ChatFieldIsland: UIViewRepresentable {
  let text: String
  let onChange: @UIActor (String) -> Void

  @MainActor func makeUIView() -> BlinkTextField {
    let f = BlinkTextField()
    f.borderStyle = .roundedRect
    f.autocorrectionType = .no
    f.addAction(UIAction { [weak f] _ in
      guard let f, let change = f.onChange else { return }
      let t = f.text ?? ""
      Task { @UIActor in change(t) }
    }, for: .editingChanged)
    return f
  }

  @MainActor func updateUIView(_ f: BlinkTextField) {
    f.onChange = onChange
    f.placeholder = "Сообщение"
    f.accessibilityIdentifier = "chat-field"
    if f.text != text, !f.isFirstResponder || text.isEmpty { f.text = text }
  }
}

/// Входящие ленты: таймер ведёт ChatDemo (останавливается вместе со сценой), экран подписывается на onAppear.
@UIActor final class ChatFeed {
  var deliver: (@UIActor () -> Void)?
  nonisolated init() {}
}

/// Лента чата (план 13): прижата к низу; первая строка появилась — подгрузка 40 старых сверху (видимое не прыгает);
/// входящие каждые 4 с (у низа — видны сразу, выше — лента стоит); «↓» — когда не у низа; композер с материалом.
struct ChatScreen: View {
  let feed: ChatFeed
  @State private var messages = ChatScreen.history(from: 1000, count: 60)
  @State private var oldest = 1000
  @State private var loading = false
  @State private var draft = ""
  @State private var atBottom = true
  @State private var scroller = ScrollController()
  @State private var next = 100_000

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      VStack(spacing: 0) {
        Rectangle(fill: RGBA(r: 0.12, g: 0.12, b: 0.16)).frame(height: 150)   // под оверлеем
        List(messages, estimatedRowHeight: 44) { m in
          Bubble(message: m).onAppear { if m.id == oldest { loadOlder() } }
        }
        .defaultScrollAnchor(.bottom)
        .scrollController(scroller)
        .onScrollGeometryChange(for: Bool.self, of: { $0.distanceToBottom < 40 }) { _, v in atBottom = v }
        composer
      }
      if !atBottom {
        ZStack { Text("↓").font(Font(size: 20, weight: 700)) }
          .frame(width: 44, height: 44)
          .background(RGBA(r: 0.3, g: 0.3, b: 0.35), cornerRadius: 22)
          .onTapGesture { scroller.scrollTo(edge: .bottom, animated: true) }
          .accessibilityLabel("Вниз")
          .padding(Insets(bottom: 100, trailing: 16))
      }
    }
    .foregroundColor(RGBA(r: 0.95, g: 0.95, b: 0.97))
    .onAppear { feed.deliver = { receive() } }
  }

  private var composer: some View {
    HStack(spacing: 10) {
      ChatFieldIsland(text: draft) { draft = $0 }.frame(height: 36).flexGrow(1)
      ZStack { Text("↑").font(Font(size: 18, weight: 700)) }
        .frame(width: 36, height: 36)
        .background(RGBA(r: 0.23, g: 0.48, b: 0.96), cornerRadius: 18)
        .onTapGesture { send() }
        .accessibilityLabel("Отправить")
    }
    .padding(Insets(top: 10, leading: 12, bottom: 34, trailing: 12))
    .background(Material(radius: 20, tint: RGBA(r: 0.1, g: 0.1, b: 0.12, a: 0.6)))
  }

  private func send() {
    let t = draft.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { return }
    messages.append(ChatMessage(id: next, text: t, outgoing: true))
    next += 1
    draft = ""
    scroller.scrollTo(edge: .bottom, animated: false)   // сразу к низу и прижатие: новое сообщение встанет внизу
  }

  private func loadOlder() {
    guard !loading, oldest > 0 else { return }
    loading = true
    Task { @UIActor in
      try? await Task.sleep(for: .milliseconds(300))
      let count = min(40, oldest)
      messages.insert(contentsOf: ChatScreen.history(from: oldest - count, count: count), at: 0)
      oldest -= count
      loading = false
    }
  }

  private func receive() {
    messages.append(ChatMessage(id: next, text: ChatScreen.text(next), outgoing: false))
    next += 1
  }

  nonisolated static func history(from start: Int, count: Int) -> [ChatMessage] {
    (start..<start + count).map { ChatMessage(id: $0, text: text($0), outgoing: $0 % 3 == 0) }
  }

  nonisolated static func text(_ i: Int) -> String {
    let phrases = ["Привет!", "Как дела?", "Смотри, что нашёл: длинное сообщение, чтобы строка переносилась и высота пузыря расходилась с оценкой",
                   "Ок", "Давай вечером созвонимся, обсудим план на выходные и список покупок", "👍"]
    return "\(phrases[i % phrases.count]) · \(i)"
  }
}

/// Сцена статична: commit'ы — от ввода, прокрутки, подгрузки и входящих. Входящие идут, только пока сцена на экране.
@UIActor final class ChatDemo {
  nonisolated let scene: Scene
  private let feed = ChatFeed()
  private var started = false
  private var task: Task<Void, Never>?

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  func start() {
    if !started {
      started = true
      scene.setContent(ChatScreen(feed: feed))
    }
    guard task == nil else { return }
    let feed = feed
    task = Task { @UIActor in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(4))
        guard !Task.isCancelled else { return }
        feed.deliver?()
      }
    }
  }

  func stop() { task?.cancel(); task = nil }
}
