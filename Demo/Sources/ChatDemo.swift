import UIKit
import Blink

struct ChatMessage: Identifiable, Equatable, Sendable {
  let id: Int
  let text: String
  let outgoing: Bool
}

/// Цвета чата по теме (решение 10 плана 14): фон и текст экрана, входящие/исходящие пузыри. `Material.bar`
/// (шапка, композер) тонируется по `colorScheme` сам (решение 6) — здесь только цвета вне материалов.
struct ChatPalette: Equatable, Sendable {
  let background: RGBA
  let incoming: RGBA
  let outgoing: RGBA
  let text: RGBA
  let secondaryText: RGBA

  static func of(_ scheme: ColorScheme) -> ChatPalette {
    scheme == .dark
      ? ChatPalette(background: RGBA(r: 0.08, g: 0.08, b: 0.1), incoming: RGBA(r: 0.22, g: 0.22, b: 0.26),
                    outgoing: RGBA(r: 0.23, g: 0.48, b: 0.96), text: RGBA(r: 0.95, g: 0.95, b: 0.97),
                    secondaryText: RGBA(r: 0.6, g: 0.6, b: 0.64))
      : ChatPalette(background: RGBA(r: 0.96, g: 0.96, b: 0.97), incoming: RGBA(r: 0.9, g: 0.9, b: 0.92),
                    outgoing: RGBA(r: 0.15, g: 0.45, b: 0.98), text: RGBA(r: 0.07, g: 0.07, b: 0.09),
                    secondaryText: RGBA(r: 0.45, g: 0.45, b: 0.48))
  }
}

/// Пузырь по тексту: исходящие синие (белый текст), входящие по палитре; ширина — до 280. Палитра — параметром (решение
/// 10 плана 14): копия в контекстном меню рисуется вне ленты, своего окружения `foregroundColor` нет.
struct Pill: View, Equatable {
  let message: ChatMessage
  let palette: ChatPalette
  var body: some View {
    Text(message.text)
      .foregroundColor(message.outgoing ? .white : palette.text)
      .padding(Insets(top: 8, leading: 12, bottom: 8, trailing: 12))
      .background(message.outgoing ? palette.outgoing : palette.incoming, cornerRadius: 18)
      .frame(maxWidth: 280)
  }
}

/// Строка ленты: пузырь у своего края (исходящие справа). Рамку пишет сам пузырь, не строка (решение 11 финальной волны
/// плана 14): копия и панель меню встают по пузырю, и у исходящего панель — у правого края, под ним.
struct Bubble: View, Equatable {
  let message: ChatMessage
  let palette: ChatPalette
  let book: FrameBook
  nonisolated static func == (a: Bubble, b: Bubble) -> Bool {
    a.message == b.message && a.palette == b.palette && a.book === b.book
  }
  var body: some View {
    let id = message.id, book = book
    HStack(spacing: 0) {
      if message.outgoing { Spacer() }
      Pill(message: message, palette: palette)
        .onGeometryChange(for: Rect.self, of: { $0.frame }) { book.frames[id] = $0 }
      if !message.outgoing { Spacer() }
    }
    .padding(Insets(top: 3, leading: 10, bottom: 3, trailing: 10))
  }
}

/// Три точки «печатает…» (решение 9 плана 14): каскадная пульсация — общий триггер `on`, у каждой точки свой `delay`
/// в `repeatForever`, поэтому они «бегут» друг за другом, хотя анимация стартует один раз (`onAppear`).
struct TypingDots: View {
  let color: RGBA
  @State private var on = false
  var body: some View {
    HStack(spacing: 4) {
      ForEach(0..<3) { i in
        Rectangle(fill: color, radius: 3.5)
          .frame(width: 7, height: 7)
          .opacity(on ? 1 : 0.3)
          .animation(.easeInOut(duration: 0.45).repeatForever().delay(Double(i) * 0.15), value: on)
      }
    }
    .onAppear { on = true }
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

/// Входящие ленты и «печатает…»: таймер ведёт ChatDemo (останавливается вместе со сценой), экран подписывается
/// на onAppear (решение 10 плана 14).
@UIActor final class ChatFeed {
  var deliver: (@UIActor () -> Void)?
  var typing: (@UIActor (Bool) -> Void)?
  nonisolated init() {}
}

/// Книжка рамок вне @State (решение 7 плана 14): пузыри пишут её на каждом кадре прокрутки, композер — на каждом кадре
/// клавиатуры; запись в @State пересобирала бы экран каждый кадр (решение M6 финальной волны плана 14).
/// ponytail: рамки ушедших сообщений не вытесняются — на масштабе демо это десятки записей; апгрейд — снимать в
/// onDisappear строки.
@UIActor final class FrameBook {
  var frames: [Int: Rect] = [:]
  var composer = Rect.zero
  nonisolated init() {}
}

/// Контекстное меню сообщения: сама запись, рамка пузыря и верх композера на момент долгого нажатия (решение 10 плана
/// 14; верх — граница, до которой панель помещается под пузырём).
struct ChatMenu: Equatable {
  let message: ChatMessage
  let frame: Rect
  let composerTop: Float
}

/// Лента чата (планы 13–14): прижата к низу; шапка и композер — бары в безопасной области (материал до края экрана),
/// лента уходит под них; долгое нажатие на пузырь открывает контекстное меню (затемнение, копия пузыря, панель
/// действий); «печатает…» перед каждым входящим; цвета — по теме.
struct ChatScreen: View {
  let feed: ChatFeed
  @State private var messages = ChatScreen.history(from: 1000, count: 60)
  @State private var oldest = 1000
  @State private var loading = false
  @State private var draft = ""
  @State private var atBottom = true
  @State private var scroller = ScrollController()
  @State private var next = 100_000
  @State private var typing = false
  @State private var book = FrameBook()
  /// Высота композера — отступ «↓» от низа (решение 7 плана 14). Только высота: рамка едет с клавиатурой каждый кадр, её
  /// держит FrameBook (решение M6 финальной волны плана 14).
  @State private var composerHeight: Float = 0
  @State private var origin = SIMD2<Float>.zero
  @State private var menu: ChatMenu?
  @Environment(\.colorScheme) private var colorScheme

  private static let panelWidth: Float = 200
  // ponytail: высота пункта — оценка (симулятор не рисует текст, точный intrinsic height не проверить здесь).
  private static let panelItemHeight: Float = 44

  private var palette: ChatPalette { .of(colorScheme) }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      List(messages, estimatedRowHeight: 44) { m in
        Bubble(message: m, palette: palette, book: book)
          .onLongPressGesture { openMenu(m) }
          .onAppear { if m.id == oldest { loadOlder() } }
      }
      .defaultScrollAnchor(.bottom)
      .scrollController(scroller)
      .onScrollGeometryChange(for: Bool.self, of: { $0.distanceToBottom < 40 }) { _, v in atBottom = v }
      .ignoresSafeArea(.container, edges: .top)
      .safeAreaInset(edge: .top) { header }
      .safeAreaInset(edge: .bottom) {
        composer.onGeometryChange(for: Rect.self, of: { $0.frame }) { f in
          book.composer = f
          if composerHeight != f.size.y { composerHeight = f.size.y }
        }
      }
      if !atBottom {
        ZStack { Text("↓").font(Font(size: 20, weight: 700)) }
          .frame(width: 44, height: 44)
          .background(RGBA(r: 0.3, g: 0.3, b: 0.35), cornerRadius: 22)
          .onTapGesture { scroller.scrollTo(edge: .bottom, animated: true) }
          .accessibilityLabel("Вниз")
          .padding(Insets(bottom: composerHeight + 12, trailing: 16))
      }
      if let menu { menuOverlay(menu) }
    }
    .background(palette.background)
    .foregroundColor(palette.text)
    .onGeometryChange(for: SIMD2<Float>.self, of: { $0.frame.origin }) { origin = $0 }
    .onAppear {
      feed.deliver = { receive() }
      feed.typing = { typing = $0 }
    }
  }

  /// Шапка на всю ширину: Spacer'ы по бокам — `.frame(maxWidth: .infinity)` в Blink не растягивает (ConstrainedBox
  /// Flutter: ребёнок в свободных constraints остаётся своего размера), и бар был шириной с текст — заслон тоже (I3).
  private var header: some View {
    HStack(spacing: 0) {
      Spacer()
      VStack(spacing: 2) {
        Text("Blink").font(Font(size: 17, weight: 600))
        if typing {
          HStack(spacing: 4) { Text("печатает").foregroundColor(palette.secondaryText); TypingDots(color: palette.secondaryText) }
        } else {
          Text("в сети").foregroundColor(palette.secondaryText)
        }
      }
      Spacer()
    }
    .padding(Insets(top: 8, leading: 16, bottom: 8, trailing: 16))
    .background(.bar)
    .contentShape()   // фон касаний не заслоняет: без заслона долгое нажатие и прокрутка шли бы ленте под баром (I3)
  }

  private var composer: some View {
    HStack(spacing: 10) {
      // flexGrow ПОСЛЕДНИМ: он должен остаться на прямом ребёнке HStack'а — модификатор поверх (opacity — свой
      // .zstack) иначе прячет его на уровень глубже, и стек делит место как без flex-детей (поле не растёт).
      ChatFieldIsland(text: draft) { draft = $0 }
        .frame(height: 36)
        .opacity(menu == nil ? 1 : 0.35)
        .flexGrow(1)
      ZStack { Text("↑").font(Font(size: 18, weight: 700)) }
        .frame(width: 36, height: 36)
        .background(RGBA(r: 0.23, g: 0.48, b: 0.96), cornerRadius: 18)
        .onTapGesture { send() }
        .accessibilityLabel("Отправить")
    }
    .padding(Insets(top: 10, leading: 12, bottom: 10, trailing: 12))
    .background(.bar)
    .contentShape()   // заслон ленты под баром (I3); поле и «↑» — выше него в порядке отрисовки, касания получают
  }

  /// Оверлей меню (решение 10 плана 14): затемнение на весь экран (тап закрывает), копия пузыря на месте оригинала
  /// (рамки — в координатах сцены, `origin` переводит их в координаты корневого ZStack) и панель действий. Жест
  /// затемнения — ВНУТРИ `.ignoresSafeArea()`: снаружи он ловил бы только слот, и полоса статус-бара открывала бы ленту
  /// под меню (решение I2 финальной волны плана 14).
  private func menuOverlay(_ m: ChatMenu) -> some View {
    ZStack(alignment: .topLeading) {
      Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0.35))
        .onTapGesture { closeMenu() }
        .ignoresSafeArea()
      Pill(message: m.message, palette: palette)
        .frame(width: m.frame.size.x, height: m.frame.size.y)
        .offset(x: m.frame.origin.x - origin.x, y: m.frame.origin.y - origin.y)
        .scaleEffect(1.03)
      menuPanel(m)
    }
    .transition(.opacity)
  }

  /// Панель «Ответить / Копировать / Удалить»: под пузырём, если помещается над композером, иначе над ним; у края
  /// пузыря — у исходящего правого, у входящего левого.
  private func menuPanel(_ m: ChatMenu) -> some View {
    let height = ChatScreen.panelItemHeight * 3
    let gap: Float = 8
    let below = m.frame.maxY + gap
    let fits = below + height <= m.composerTop
    let y = fits ? below : m.frame.origin.y - gap - height
    let x = m.message.outgoing ? m.frame.maxX - ChatScreen.panelWidth : m.frame.origin.x
    return VStack(spacing: 0) {
      menuItem("Ответить") { closeMenu() }
      menuItem("Копировать") { closeMenu() }
      menuItem("Удалить", destructive: true) {
        withAnimation { messages.removeAll { $0.id == m.message.id } }
        closeMenu()
      }
    }
    .frame(width: ChatScreen.panelWidth)
    .background(.regular, cornerRadius: 14)
    .contentShape()
    .offset(x: x - origin.x, y: y - origin.y)
  }

  private func menuItem(_ title: String, destructive: Bool = false, action: @escaping @UIActor () -> Void) -> some View {
    Text(title)
      .foregroundColor(destructive ? RGBA(r: 0.96, g: 0.24, b: 0.2) : palette.text)
      .padding(12)
      .frame(maxWidth: .infinity)
      .onTapGesture { action() }
  }

  private func openMenu(_ m: ChatMessage) {
    guard let f = book.frames[m.id] else { return }
    let top = book.composer.origin.y
    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { menu = ChatMenu(message: m, frame: f, composerTop: top) }
  }

  private func closeMenu() {
    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { menu = nil }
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

/// Сцена статична: commit'ы — от ввода, прокрутки, подгрузки, входящих и «печатает…». Входящие идут, только пока
/// сцена на экране: 2.5 с тишины → «печатает…» → 1.5 с → входящее (решение 10 плана 14).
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
        try? await Task.sleep(for: .seconds(2.5))
        guard !Task.isCancelled else { return }
        feed.typing?(true)
        try? await Task.sleep(for: .seconds(1.5))
        guard !Task.isCancelled else { return }
        feed.deliver?()
        feed.typing?(false)
      }
    }
  }

  /// «Печатает…» гасится вместе с лентой: иначе остановка посреди 1.5 с оставила бы его висеть до следующего цикла.
  func stop() { task?.cancel(); task = nil; feed.typing?(false) }
}
