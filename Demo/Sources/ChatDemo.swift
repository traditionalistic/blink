import UIKit
import CoreGraphics
import Foundation
import AVFoundation
import Blink

/// Тип медиа сообщения: фото (решение 6 плана 16), GIF и кружок-видео (решение 5 плана 17).
enum MediaKind: Sendable, Equatable { case none, photo, gif, video }

struct ChatMessage: Identifiable, Equatable, Sendable {
  let id: Int
  let text: String
  let outgoing: Bool
  let media: MediaKind
  /// Строка-дата ленты (решение 5 плана 19): не сообщение, а липкий заголовок дня (`stickyHeaders(where:)`); text —
  /// подпись.
  let isDate: Bool
  init(id: Int, text: String, outgoing: Bool, media: MediaKind = .none, isDate: Bool = false) {
    self.id = id; self.text = text; self.outgoing = outgoing; self.media = media; self.isDate = isDate
  }
}

/// Цвета чата по теме (решение 10 плана 14): фон и текст экрана, входящие/исходящие пузыри. `Material.bar`
/// (шапка, композер) тонируется по `colorScheme` сам (решение 6) — здесь только цвета вне материалов.
struct ChatPalette: Equatable, Sendable {
  let background: RGBA
  let incoming: RGBA
  let outgoing: RGBA
  let text: RGBA
  let secondaryText: RGBA
  /// Ссылки и упоминания на входящем пузыре (план 15; финальная волна — по теме): янтарный на тёмном сером, тёмно-синий
  /// на светлом сером (контраст ≥ 4.5:1; янтарный там читался плохо).
  let accent: RGBA
  /// На исходящем синем пузыре — янтарный в обеих темах: пузырь один и тот же, тёмный акцент на нём не виден.
  static let outgoingAccent = RGBA(r: 1, g: 0.78, b: 0.2, a: 1)

  /// Исходящие пузыри (решение 5 плана 19): один градиент на весь экран (`space: .scene`) — цвет пузыря по его месту на
  /// экране, сверху `outgoing` темы, у композера — глубокий синий (белый текст на нём контрастнее).
  var outgoingGradient: LinearGradient {
    LinearGradient(colors: [outgoing, RGBA(r: 0.06, g: 0.22, b: 0.72)], axis: .vertical, space: .scene)
  }

  static func of(_ scheme: ColorScheme) -> ChatPalette {
    scheme == .dark
      ? ChatPalette(background: RGBA(r: 0.08, g: 0.08, b: 0.1), incoming: RGBA(r: 0.22, g: 0.22, b: 0.26),
                    outgoing: RGBA(r: 0.23, g: 0.48, b: 0.96), text: RGBA(r: 0.95, g: 0.95, b: 0.97),
                    secondaryText: RGBA(r: 0.6, g: 0.6, b: 0.64), accent: RGBA(r: 1, g: 0.78, b: 0.2))
      : ChatPalette(background: RGBA(r: 0.96, g: 0.96, b: 0.97), incoming: RGBA(r: 0.9, g: 0.9, b: 0.92),
                    outgoing: RGBA(r: 0.15, g: 0.45, b: 0.98), text: RGBA(r: 0.07, g: 0.07, b: 0.09),
                    secondaryText: RGBA(r: 0.45, g: 0.45, b: 0.48), accent: RGBA(r: 0, g: 0.36, b: 0.85))
  }
}

/// Пузырь по тексту: исходящие синие (белый текст), входящие по палитре; ширина — до 280. Палитра — параметром (решение
/// 10 плана 14): копия в контекстном меню рисуется вне ленты, своего окружения `foregroundColor` нет.
/// Время в хвосте (план 15, решение 3): `ZStack.bottomTrailing` — текст сообщения с резервом под последней строкой,
/// время рядом. Влезает на последнюю строку — время встаёт там; не влезает — шейпер сам добавляет строку под хвост.
/// Резерв — под время `.caption2` при `.large` (32×13 и зазор) и растёт с ним по Dynamic Type (`relativeTo:`).
/// Исходящий — градиент сцены (`ChatPalette.outgoingGradient`), входящий — цвет палитры.
struct Pill: View, Equatable {
  let message: ChatMessage
  let palette: ChatPalette
  var body: some View {
    let content = ZStack(alignment: .bottomTrailing) {
      ChatScreen.markdownText(message.text, accent: message.outgoing ? ChatPalette.outgoingAccent : palette.accent)
        .foregroundColor(message.outgoing ? .white : palette.text)
        .trailingReserve(width: 44, height: 14, relativeTo: .caption2)
      Text(ChatScreen.time(for: message.id))
        .font(.caption2)
        .foregroundColor(message.outgoing ? RGBA(r: 1, g: 1, b: 1, a: 0.75) : palette.secondaryText)
    }
    .padding(Insets(top: 8, leading: 12, bottom: 8, trailing: 12))
    if message.outgoing {
      content.background(palette.outgoingGradient, cornerRadius: 18).frame(maxWidth: 280)
    } else {
      content.background(palette.incoming, cornerRadius: 18).frame(maxWidth: 280)
    }
  }
}

/// Миниатюра фото в ленте (решение 6 плана 16): 200×140, картинка — один из восьми градиентов, сгенерированных один
/// раз (`ChatScreen.photoData`). Сама не открывает просмотр — тап навешивает `Bubble` (у копии в контекстном меню его
/// нет). Карточка (решение 5 плана 17): тонкая рамка и скруглённая тень — `.shadow` сливается в обёртку `.border`
/// (та же нода: Ruling 1 плана 17), у обеих — радиус 14, как у `.cornerRadius` картинки под ними.
/// Исходящее фото — кольцо загрузки (`Circle().trim`, решение 5 плана 17; круглые концы — `StrokeStyle`, решение 5 плана
/// 19): на появление едет 0→1 за 0.8 с, затем гаснет — как «отправка» без настоящей загрузки. Кольцо — свой `@State`,
/// поэтому нужен явный `==` (как у `Bubble`).
private struct PhotoThumb: View, Equatable {
  let message: ChatMessage
  @State private var uploadProgress: Float = 0
  @State private var ringOpacity: Float = 1
  /// Ревью Task 5 плана 17 (минор M3): строку могла переиспользовать виртуализация List внутри окна аплоада
  /// (≤ 1.3 с) — без отмены таск дописал бы в уже отброшенный `@State`.
  @State private var uploadTask: Task<Void, Never>?

  nonisolated static func == (a: PhotoThumb, b: PhotoThumb) -> Bool { a.message == b.message }

  var body: some View {
    ZStack {
      Image(data: ChatScreen.photoData[message.id % ChatScreen.photoData.count])
        .frame(width: 200, height: 140)
        .cornerRadius(14)
        .border(RGBA(r: 1, g: 1, b: 1, a: 0.18), width: 1, cornerRadius: 14)
        .shadow(color: RGBA(r: 0, g: 0, b: 0, a: 0.35), radius: 6, x: 0, y: 3)
      if message.outgoing {
        Circle()
          .trim(from: 0, to: uploadProgress)
          .stroke(RGBA(r: 1, g: 1, b: 1, a: 0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .rotationEffect(.degrees(-90))
          .frame(width: 26, height: 26)
          .opacity(ringOpacity)
      }
    }
    .onAppear { if message.outgoing { startUpload() } }
    .onDisappear { uploadTask?.cancel(); uploadTask = nil }
  }

  private func startUpload() {
    withAnimation(.linear(duration: 0.8)) { uploadProgress = 1 }
    uploadTask = Task { @UIActor in
      try? await Task.sleep(for: .milliseconds(900))
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.4)) { ringOpacity = 0 }
    }
  }
}

/// Сообщение-GIF (решение 5 плана 17): анимированная картинка, сгенерированная демо при запуске (`DemoMedia`) —
/// градиент со сдвигом на кадр. До готовности (декод/генерация в фоне) — нейтральная плашка тех же размеров.
private struct GifBubble: View, Equatable {
  let source: ImageSource?
  var body: some View {
    if let source {
      AnimatedImage(source)
        .frame(width: 160, height: 160)
        .cornerRadius(14)
        .accessibilityLabel("GIF")
        .accessibilityAddTraits(.image)   // решение 7 плана 18: трейт «изображение», как у Image
    } else {
      RoundedRectangle(cornerRadius: 14).fill(RGBA(r: 0.2, g: 0.2, b: 0.24, a: 1)).frame(width: 160, height: 160)
    }
  }
}

/// Статичная афиша видео для копии в контекстном меню (решение 5 плана 17): не настоящий `VideoLayer` — вторая живая
/// запись `VideoRegistry` на тот же плеер ради статичной копии — лишняя трата (ponytail); апгрейд — снимок кадра.
private struct VideoPoster: View {
  var body: some View {
    ZStack {
      Circle().fill(RGBA(r: 0.16, g: 0.16, b: 0.2, a: 1))
      Text("▶").font(Font(size: 28, weight: 700)).foregroundColor(RGBA(r: 1, g: 1, b: 1, a: 0.9))
    }
    .frame(width: 200, height: 200)
  }
}

/// Кружок-видео (решение 5 плана 17): `VideoLayer` в `.clipShape(.capsule)` 200×200; тап — play/pause (тот же
/// вложенный одиночный тап, что у `PhotoThumb.onOpenPhoto`, — не конфликтует с двойным тапом ❤️ у `Bubble` снаружи).
/// Кольцо прогресса — по времени показа, повёрнутое на −90° (начало сверху). Без своего `@State` (ревью Task 5
/// плана 17, C1): плеер, `playing` и `progress` — у `ChatScreen` (через `Bubble`), опрос 10 Гц — её же `Task`, который
/// `ChatDemo.stop()` умеет остановить вместе со сценой (`.onDisappear` этой строки не приходит при смене сцены демо —
/// тот же корень, что у записи голоса). Не `player.addPeriodicTimeObserver`: тот отдаёт callback на GCD-очередь, не
/// изолированную статически в UIActor (свой `@globalActor`, не MainActor). AVPlayer — `AVQueuePlayer` с
/// `AVPlayerLooper`: 2-секундное видео крутится по кругу родной петлёй AVFoundation, без ручного seek на конец.
private struct VideoBubble: View, Equatable {
  let player: AVPlayer?
  let playing: Bool
  let progress: Float
  let onToggle: @UIActor () -> Void

  nonisolated static func == (a: VideoBubble, b: VideoBubble) -> Bool {
    a.player === b.player && a.playing == b.playing && a.progress == b.progress
  }

  var body: some View {
    ZStack {
      if let player {
        VideoLayer(player: player)
          .frame(width: 200, height: 200)
          .clipShape(.capsule)
      } else {
        Circle().fill(RGBA(r: 0.16, g: 0.16, b: 0.2, a: 1)).frame(width: 200, height: 200)
      }
      Circle()
        .trim(from: 0, to: progress)
        .stroke(RGBA(r: 1, g: 1, b: 1, a: 0.9), lineWidth: 3)
        .rotationEffect(.degrees(-90))
        .frame(width: 200, height: 200)
        .allowsHitTesting(false)
    }
    .onTapGesture { onToggle() }   // на всём кружке, не только на VideoLayer: работает и до готовности плеера (no-op)
    // Подпись и value раздельно (решение 7 плана 18): VoiceOver читает «Видеосообщение, Воспроизводится/Пауза».
    // Адресная активация (решение 2 плана 18) шлёт `.tap` этому onTapGesture — play/pause — независимо от центра
    // слитого элемента пузыря. До готовности плеера — тоже «Пауза» (тап — no-op, тот же экран, что и позже).
    .accessibilityLabel("Видеосообщение")
    .accessibilityValue(playing ? "Воспроизводится" : "Пауза")
  }
}

/// Строка ленты: пузырь у своего края (исходящие справа). Рамку пишет сам пузырь, не строка (решение 11 финальной волны
/// плана 14): копия и панель меню встают по пузырю, и у исходящего панель — у правого края, под ним.
/// Свайп влево (решение 6 плана 16, `.onDrag(axis: .horizontal)`) отвечает на сообщение: смещение — с сопротивлением
/// после 60 pt, отпустил — пружина назад; сдвиг больше 60 — `onReply`. Двойной тап — ❤️ (`liked`, у ChatScreen —
/// снаружи, чтобы соседние строки не пересобирались зря: сравнение Bubble по `liked` пропускает чужие). Смещение
/// свайпа — свой @State: частые кадры драга пересобирали бы всю ленту, будь оно в @State у ChatScreen (решение M6
/// финальной волны плана 14, тот же довод, что у FrameBook).
struct Bubble: View, Equatable {
  let message: ChatMessage
  let palette: ChatPalette
  let book: FrameBook
  let liked: Bool
  /// Источник GIF-сообщения и плеер кружка-видео (решение 5 плана 17) — единственные на весь чат, генерируются
  /// демо в фоне (`DemoMedia`) и приходят снаружи, а не из самого сообщения: до готовности оба `nil`.
  let gifSource: ImageSource?
  let videoPlayer: AVPlayer?
  /// `playing`/`progress` кружка-видео — тоже снаружи (ревью Task 5, C1): у ЧУЖИХ строк (не `.video`) вызывающий
  /// (`ChatScreen.body`) подставляет константы (`false`/`0`) независимо от реального состояния, поэтому смена
  /// прогресса 10 раз в секунду не задевает их `==` и не пересобирает всю ленту — меняется только строка видео.
  let videoPlaying: Bool
  let videoProgress: Float
  let onToggleLike: @UIActor (Int) -> Void
  let onReply: @UIActor (ChatMessage) -> Void
  let onOpenPhoto: @UIActor (ChatMessage) -> Void
  let onToggleVideo: @UIActor () -> Void
  /// «Меню» как действие VoiceOver (решение 7 плана 18) — тот же `openMenu`, что и у долгого нажатия снаружи
  /// (`.onLongPressGesture` на строке List): жест долгого нажатия остаётся там (кадр гостом не важен, это не
  /// accessibility-модификатор), действие — здесь, на тесной рамке пузыря.
  let onOpenMenu: @UIActor (ChatMessage) -> Void
  @State private var offset: Float = 0
  /// Триггер полёта ❤️ (решение 5 плана 20): растёт только на лайк двойным тапом. Свой @State строки, как `offset`.
  @State private var likeFlights = 0

  nonisolated static func == (a: Bubble, b: Bubble) -> Bool {
    a.message == b.message && a.palette == b.palette && a.book === b.book && a.liked == b.liked
      && a.gifSource == b.gifSource && a.videoPlayer === b.videoPlayer
      && a.videoPlaying == b.videoPlaying && a.videoProgress == b.videoProgress
  }

  var body: some View {
    let id = message.id, book = book
    HStack(spacing: 0) {
      if message.outgoing { Spacer() }
      ZStack(alignment: .bottomLeading) {
        switch message.media {
        case .photo:
          PhotoThumb(message: message)
            .onGeometryChange(for: Rect.self, of: { $0.frame }) { book.frames[id] = $0 }
            .onTapGesture { onOpenPhoto(message) }
            .accessibilityLabel("Фото \(message.id)")   // Image своего текста нет: цель для Maestro (уникальна по id)
            .accessibilityIdentifier("chat-photo")   // решение 7 плана 18: id для Maestro (`accessibilityIdentifier` → `id`)
        case .gif:
          GifBubble(source: gifSource)
            .onGeometryChange(for: Rect.self, of: { $0.frame }) { book.frames[id] = $0 }
        case .video:
          VideoBubble(player: videoPlayer, playing: videoPlaying, progress: videoProgress, onToggle: onToggleVideo)
            .onGeometryChange(for: Rect.self, of: { $0.frame }) { book.frames[id] = $0 }
        case .none:
          Pill(message: message, palette: palette)
            .onGeometryChange(for: Rect.self, of: { $0.frame }) { book.frames[id] = $0 }
        }
        // Полёт реакции (решение 5 плана 20): обёртка keyframe-дорожек живёт всегда (пустая без лайка), ❤️ внутри
        // неё появляется `.scale`-переходом. Дорожки — со старта (`MoveKeyframe`) правее и выше угла, внутри пузыря:
        // x к углу по прямой, y дугой вверх и вниз (cubic), масштаб — пружинный пульс; модель обёртки — концы дорожек
        // (0, 0, 1), так что ❤️ встаёт в угол (-4, 6). Триггер — счётчик лайков (`likeFlights`), не `liked`: снятие
        // ❤️ не летит.
        ZStack {
          if liked { Text("❤️").offset(x: -4, y: 6).transition(.scale) }
        }
        .keyframeAnimator(trigger: likeFlights) {
          KeyframeTrack(.offsetX) { MoveKeyframe(60); LinearKeyframe(0, duration: 0.6) }
          KeyframeTrack(.offsetY) {
            MoveKeyframe(-20); CubicKeyframe(-56, duration: 0.3); CubicKeyframe(0, duration: 0.3)
          }
          KeyframeTrack(.scale) {
            SpringKeyframe(1.6, duration: 0.25, spring: .spring(response: 0.2, dampingFraction: 0.6))
            SpringKeyframe(1, duration: 0.45, spring: .spring(response: 0.3, dampingFraction: 0.55))
          }
        }
      }
      .offset(x: offset)
      .onDrag(axis: .horizontal, changed: { v in
        let raw = min(0, v.translation.x)
        offset = raw > -60 ? raw : -60 + (raw + 60) * 0.3   // сопротивление после 60 pt
      }, ended: { v in
        let raw = min(0, v.translation.x)
        if raw < -60 { onReply(message) }
        withAnimation(.spring()) { offset = 0 }
      })
      .onTapGesture(count: 2) {
        if !liked { likeFlights += 1 }   // полёт — только на лайк
        withAnimation { onToggleLike(message.id) }
      }
      // Действия VoiceOver пузыря (решение 7 плана 18): на этой тесной ZStack, не на внешнем HStack с Spacer —
      // иначе рамка слитого элемента растянулась бы на всю строку, и центр (тап-фоллбэк, Maestro `tapOn`) попадал бы
      // не в пузырь. Подпись и value медиа-частей (Фото/GIF/видео) сливаются в подпись/value этого элемента, ссылки
      // текста — в действия следом за этими трижды (решение 4 плана 18, через `.onLinkTap` на ChatScreen).
      .accessibilityAction(named: "Ответить") { onReply(message) }
      .accessibilityAction(named: liked ? "Убрать реакцию" : "Нравится") { onToggleLike(message.id) }
      .accessibilityAction(named: "Меню") { onOpenMenu(message) }
      if !message.outgoing { Spacer() }
    }
    .padding(Insets(top: 3, leading: 10, bottom: 3, trailing: 10))
  }
}

/// Строка-дата ленты (решение 5 плана 19): плашка по центру. Липкая — `stickyHeaders(where:)` у List: прилипает под
/// шапкой, пока её день едет под ней, следующая дата выталкивает её. Трейт заголовка — ротор VoiceOver «Заголовки».
private struct DateHeader: View, Equatable {
  let text: String
  let palette: ChatPalette
  var body: some View {
    HStack(spacing: 0) {
      Spacer()
      Text(text)
        .font(.caption)
        .foregroundColor(palette.text)
        .padding(Insets(top: 4, leading: 10, bottom: 4, trailing: 10))
        .background(palette.incoming, cornerRadius: 11)
        .contentShape()   // прилипшая плашка — заслон: иначе тап/меню/свайп ушли бы пузырю под ней (I2 финала плана 19)
        .accessibilityAddTraits(.header)
        .accessibilityIdentifier("chat-date")   // цель Maestro (chat.yaml)
      Spacer()
    }
    .padding(Insets(top: 6, leading: 0, bottom: 6, trailing: 0))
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

/// Остров композера (решение 6 плана 16): `UITextView`, сам себе delegate (как `BlinkTextField` — сам себе цель
/// action). Изменение уходит `onChange` замыканием из последнего `updateUIView` (поле могло пересобраться с новым), и
/// сразу же `BlinkIsland.invalidateSize` — не дожидаясь круга через UIActor и обратно, иначе поле дёргалось бы кадром
/// позже набора.
final class BlinkTextView: UITextView, UITextViewDelegate {
  var onChange: (@UIActor (String) -> Void)?

  func textViewDidChange(_ textView: UITextView) {
    if let change = onChange {
      let t = textView.text ?? ""
      Task { @UIActor in change(t) }
    }
    BlinkIsland.invalidateSize(textView)
  }
}

struct ChatTextView: UIViewRepresentable {
  let text: String
  let onChange: @UIActor (String) -> Void

  @MainActor func makeUIView() -> BlinkTextView {
    let v = BlinkTextView()
    v.delegate = v
    v.backgroundColor = .clear
    v.font = .preferredFont(forTextStyle: .body)
    v.isScrollEnabled = false
    v.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
    return v
  }

  @MainActor func updateUIView(_ v: BlinkTextView) {
    v.onChange = onChange
    v.accessibilityIdentifier = "chat-field"
    if v.text != text, !v.isFirstResponder || text.isEmpty { v.text = text }
  }

  /// Растёт до 5 строк, дальше — прокрутка внутри (решение 6 плана 16): высота — `sizeThatFits` на предложенной
  /// ширине, зажатая пятью строками текста; `isScrollEnabled` включается тем же порогом.
  @MainActor func sizeThatFits(_ p: SIMD2<Float>, uiView v: BlinkTextView) -> SIMD2<Float>? {
    let w = CGFloat(p.x)
    let fit = v.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude))
    let lineHeight = v.font?.lineHeight ?? UIFont.preferredFont(forTextStyle: .body).lineHeight
    let maxHeight = lineHeight * 5 + v.textContainerInset.top + v.textContainerInset.bottom
    v.isScrollEnabled = fit.height > maxHeight + 0.5
    return SIMD2(p.x, Float(min(fit.height, maxHeight)))
  }
}

/// Входящие ленты и «печатает…»: таймер ведёт ChatDemo (останавливается вместе со сценой), экран подписывается
/// на onAppear (решение 10 плана 14).
@UIActor final class ChatFeed {
  var deliver: (@UIActor () -> Void)?
  var typing: (@UIActor (Bool) -> Void)?
  /// Гасит «открыто: …» в шапке и отменяет её 2‑секундный таймер (план 15, решение 5) — вместе со сценой, как typing.
  var stopOpened: (@UIActor () -> Void)?
  /// Останавливает кружок-видео и его 10 Гц опрос прогресса (ревью Task 5 плана 17, C1) — вместе со сценой, как
  /// `stopOpened`: `.onDisappear` не приходит при смене сцены демо (тот же корень, что у записи голоса, решение
  /// 6fe49ba), а плеер и бесконечный `Task` без этого крючка продолжали бы жить и дёргать UIActor после переключения.
  var stopVideo: (@UIActor () -> Void)?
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

/// Страница просмотра фото (решение 6 плана 16): во весь экран, `.onPinch` — зум вокруг центра страницы (`scaleEffect`
/// с якорем по умолчанию; центр касаний `PinchValue.center` не используется), отпустил — пружина к 1. Тап где угодно на
/// странице закрывает просмотр: фото — `.scaledToFit()` во всю страницу, отдельного «фона» под letterboxing внутри
/// страницы не выгородить, поэтому тап по нему и тап по чёрной подложке снаружи (края safe area) закрывают одинаково.
private struct PhotoPage: View, Equatable {
  let message: ChatMessage
  let size: SIMD2<Float>
  let onClose: @UIActor () -> Void
  @State private var scale: Float = 1

  nonisolated static func == (a: PhotoPage, b: PhotoPage) -> Bool { a.message == b.message && a.size == b.size }

  var body: some View {
    Image(data: ChatScreen.photoData[message.id % ChatScreen.photoData.count])
      .scaledToFit()
      .frame(width: size.x, height: size.y)
      .scaleEffect(scale)
      .onPinch(changed: { v in scale = v.scale }, ended: { _ in withAnimation { scale = 1 } })
      .onTapGesture { onClose() }
      .accessibilityLabel("Просмотр фото")   // цель Maestro: видна, пока открыт просмотр (как «Копировать» у меню)
      .accessibilityIdentifier("chat-photo-viewer")   // chat-a11y.yaml закрывает и проверяет по id (I1 ревью задачи 4)
  }
}

/// Лента чата (планы 13–14): прижата к низу; шапка и композер — бары в безопасной области (материал до края экрана),
/// лента уходит под них; долгое нажатие на пузырь открывает контекстное меню (затемнение, копия пузыря, панель
/// действий); «печатает…» перед каждым входящим; цвета — по теме.
struct ChatScreen: View {
  let feed: ChatFeed
  @State private var messages = ChatScreen.seedHistory()
  @State private var oldest = 1000
  /// GIF-сообщение и кружок-видео (решение 5 плана 17): `DemoMedia` генерирует их в фоне при появлении сцены,
  /// `nil` до готовности — `GifBubble`/`VideoBubble` рисуют плашку-заглушку тех же размеров.
  @State private var gifSource: ImageSource?
  @State private var videoPlayer: AVQueuePlayer?
  /// `AVPlayerLooper` должен жить, пока крутится петля — иначе видео останавливается на конце (решение 5 плана 17).
  @State private var videoLooper: AVPlayerLooper?
  @State private var videoPlaying = false
  @State private var videoProgress: Float = 0
  /// Опрос прогресса видео 10 Гц (ревью Task 5 плана 17, C1): у `ChatScreen`, не у `VideoBubble` — свою строку List
  /// вправе пересобрать заново в любой момент (виртуализация), а этот `Task` должен остановиться по одному явному
  /// сигналу (`stopVideo()`, из `ChatDemo.stop()`), не по чужому `.onDisappear`, который при смене сцены не приходит.
  @State private var videoPollTask: Task<Void, Never>?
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
  /// Размер экрана (решение 6 плана 16): просмотр фото раскладывает страницы по нему — во всю ширину/высоту.
  @State private var viewport = SIMD2<Float>.zero
  @State private var menu: ChatMenu?
  /// Открытая ссылка (план 15, решение 5): шапка показывает «открыто: <url>» 2 с вместо «в сети», затем сама гасит.
  @State private var opened: String?
  @State private var openedTask: Task<Void, Never>?
  /// Ответ на сообщение (решение 6 плана 16): полоса над композером, сброс — крестиком или отправкой.
  @State private var replyTo: ChatMessage?
  /// Лайки (решение 6 плана 16): id сообщений с ❤️. Снаружи Bubble (не свой @State строки) — панель меню читать не
  /// должна, но само множество достаточно маленькое, а Bubble сравнивается по `liked` этого сообщения, так что чужие
  /// строки при переключении одной не пересобираются.
  @State private var liked: Set<Int> = []
  /// Растворяемые «Удалить» (решение 5 плана 20): id → прогресс 1 у `.layerEffect(.dissolve)` строки. Снаружи строки,
  /// как `liked`: призрак удалённой строки остаётся той же нодой с прогрессом 1 — назад не проявляется.
  @State private var dissolving: Set<Int> = []
  @State private var viewingPhoto: ChatMessage?
  /// Профиль по тапу на заголовок шапки (решение 5 плана 19): оверлей `ChatProfile` во весь экран.
  @State private var profileOpen = false
  /// Палец держит ленту (`.onScrollPhaseChange`, решение 5 плана 19): «Вниз» прячется, пока пользователь сам листает.
  @State private var feedDragging = false
  /// Запись голосового (решение 6 плана 16): фиктивный таймер — Task на @State, тикает раз в секунду.
  @State private var recording = false
  @State private var recordSeconds = 0
  @State private var cancelArmed = false
  @State private var recordTask: Task<Void, Never>?
  @Environment(\.colorScheme) private var colorScheme

  private static let panelWidth: Float = 200
  /// Вставка и удаление сообщений (решение 5 плана 19): пружина без заметного перелёта — строки окна едут FLIP'ом.
  private static let feedAnimation = Animation.spring(response: 0.35, dampingFraction: 0.85)
  // ponytail: высота пункта — оценка (симулятор не рисует текст, точный intrinsic height не проверить здесь).
  private static let panelItemHeight: Float = 44

  private var palette: ChatPalette { .of(colorScheme) }

  /// Градиенты для демо-фото (решение 6 плана 16): восемь вариантов, каждый через CGContext — PNG в память один раз;
  /// `static let` инициализируется Swift лениво и потокобезопасно, а восемь картинок 200×140 дёшевы (десятки
  /// микросекунд), поэтому это и есть вариант «сгенерировать один раз при старте сцены» из брифа — без выноса в фон.
  nonisolated static let photoData: [Data] = (0..<8).map(gradientPNG)

  private nonisolated static func gradientPNG(_ i: Int) -> Data {
    let w = 200, h = 140
    let hue = CGFloat(i) / 8
    let cs = CGColorSpaceCreateDeviceRGB()
    let c0 = UIColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).cgColor
    let c1 = UIColor(hue: (hue + 0.22).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.45, alpha: 1).cgColor
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let gradient = CGGradient(colorsSpace: cs, colors: [c0, c1] as CFArray, locations: [0, 1])
    else { return Data() }
    ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: CGFloat(w), y: CGFloat(h)), options: [])
    guard let cg = ctx.makeImage() else { return Data() }
    return UIImage(cgImage: cg).pngData() ?? Data()
  }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      List(messages, estimatedRowHeight: 44) { m in
        if m.isDate {
          DateHeader(text: m.text, palette: palette)
        } else {
          // videoPlaying/videoProgress — константы (false/0) для всех строк, кроме самой .video (см. Bubble): иначе
          // 10 Гц прогресса пересобирала бы всю ленту, а не одну строку кружка.
          Bubble(message: m, palette: palette, book: book, liked: liked.contains(m.id),
                 gifSource: gifSource, videoPlayer: videoPlayer,
                 videoPlaying: m.media == .video ? videoPlaying : false,
                 videoProgress: m.media == .video ? videoProgress : 0,
                 onToggleLike: { toggleLike($0) }, onReply: { replyTo = $0 }, onOpenPhoto: { openPhoto($0) },
                 onToggleVideo: { toggleVideo() }, onOpenMenu: { openMenu($0) })
            .layerEffect(.dissolve(progress: dissolving.contains(m.id) ? 1 : 0))
            .onLongPressGesture { openMenu(m) }
            .onAppear { if m.id == oldest { loadOlder() } }
            // Переход строки (решение 1 плана 19) — самый внешний модификатор её содержимого: под `feedAnimation`
            // новое сообщение проявляется, пока лента въезжает снизу (FLIP окна), удалённое — после «Таноса»
            // (`.layerEffect` выше, решение 5 плана 20) — гаснет призраком.
            .transition(.opacity)
        }
      }
      .stickyHeaders(where: { $0.isDate })
      .defaultScrollAnchor(.bottom)
      .scrollController(scroller)
      .onScrollGeometryChange(for: Bool.self, of: { $0.distanceToBottom < 40 }) { _, v in atBottom = v }
      .onScrollPhaseChange { _, phase in
        let dragging = phase == .interacting
        if dragging != feedDragging { feedDragging = dragging }   // пишем только смену: запись @State — пересборка
      }
      .ignoresSafeArea(.container, edges: .top)
      .safeAreaInset(edge: .top) { header }
      .safeAreaInset(edge: .bottom) {
        composer.onGeometryChange(for: Rect.self, of: { $0.frame }) { f in
          book.composer = f
          if composerHeight != f.size.y { composerHeight = f.size.y }
        }
      }
      if !atBottom && !feedDragging {
        // Стекло (решение 5 плана 20): капсула 44×44 — круг, как прежняя заливка; рамка касаний та же.
        ZStack { Text("↓").font(Font(size: 20, weight: 700)) }
          .frame(width: 44, height: 44)
          .glassEffect()
          .onTapGesture { scroller.scrollTo(edge: .bottom, animated: true) }
          .accessibilityLabel("Вниз")
          .accessibilityIdentifier("chat-down")   // решение 7 плана 18
          .padding(Insets(bottom: composerHeight + 12, trailing: 16))
      }
      if let menu { menuOverlay(menu) }
      if let viewingPhoto { photoViewer(from: viewingPhoto) }
      if profileOpen {
        ChatProfile(palette: palette) { closeProfile() }
          .transition(.opacity)   // внешний модификатор вставляемой view: переход срабатывает (правило плана 9)
      }
    }
    .background(palette.background)
    .foregroundColor(palette.text)
    .onLinkTap { openLink($0) }
    .onGeometryChange(for: SIMD2<Float>.self, of: { $0.frame.origin }) { origin = $0 }
    .onGeometryChange(for: SIMD2<Float>.self, of: { $0.size }) { viewport = $0 }
    .onAppear {
      feed.deliver = { receive() }
      feed.typing = { typing = $0 }
      feed.stopOpened = { openedTask?.cancel(); opened = nil; if recording { stopRecording() } }   // и запись: onDisappear при смене сцены не приходит
      feed.stopVideo = { stopVideo() }   // видео и его опрос — тоже со сценой (ревью Task 5 плана 17, C1)
      loadDemoMedia()
    }
    .onDisappear { stopRecording() }   // Task таймера записи сам с экраном не уходит (минор ревью задачи 5)
  }

  /// GIF и видео демо-чата (решение 5 плана 17): `DemoMedia` — actor, кодирование идёт на его исполнителе, а не на
  /// UIActor — не блокирует сборку кадров. `guard` — на случай повторного `onAppear` (переключение сцен демо):
  /// TASK'и не плодятся, `DemoMedia` всё равно кеширует результат. GIF — файлом в tmp, как видео (ревью Task 5,
  /// ruling): `.data`-источник `ImageRegistry` держит вечно, `.file` — только путь.
  private func loadDemoMedia() {
    if gifSource == nil {
      Task { @UIActor in
        guard let url = await DemoMedia.shared.gif() else { return }
        gifSource = .file(url)
      }
    }
    if videoPlayer == nil {
      Task { @UIActor in
        guard let url = await DemoMedia.shared.video() else { return }
        let item = AVPlayerItem(url: url)
        let q = AVQueuePlayer()
        videoLooper = AVPlayerLooper(player: q, templateItem: item)   // держит петлю живой, пока жив videoLooper
        videoPlayer = q
      }
    }
  }

  /// Play/pause кружка-видео (решение 5 плана 17): опрос прогресса 10 Гц стартует только пока видео играет — на
  /// паузе перестраивать (невидимо неизменное) кольцо незачем.
  private func toggleVideo() {
    guard let player = videoPlayer else { return }
    if videoPlaying {
      player.pause()
      videoPollTask?.cancel(); videoPollTask = nil
    } else {
      player.play()
      startVideoPolling()
    }
    videoPlaying.toggle()
  }

  private func startVideoPolling() {
    guard videoPollTask == nil, let player = videoPlayer else { return }
    videoPollTask = Task { @UIActor in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(100))
        guard !Task.isCancelled else { return }
        if let item = player.currentItem {
          let d = item.duration.seconds
          guard d.isFinite, d > 0 else { continue }
          let p = Float(min(max(player.currentTime().seconds / d, 0), 1))
          // Между опросами кольцо ведёт сам фреймворк (линейно за период опроса, каждый кадр), без display link в
          // приложении; новый круг петли — сразу к началу, без анимации назад.
          if p >= videoProgress { withAnimation(.linear(duration: 0.1)) { videoProgress = p } } else { videoProgress = p }
        }
      }
    }
  }

  /// Останавливает видео и его опрос вместе со сценой (ревью Task 5 плана 17, C1): вызывается из
  /// `feed.stopVideo` — `ChatDemo.stop()` зовёт его при смене сцены демо, когда `.onDisappear` строки не приходит
  /// (сцена не размонтируется, только перестаёт рисоваться) — иначе плеер и Task крутились бы вечно, деля UIActor
  /// с той сценой, что сейчас на экране.
  private func stopVideo() {
    videoPollTask?.cancel(); videoPollTask = nil
    videoPlayer?.pause()
    videoPlaying = false
  }

  /// Шапка на всю ширину (`.frame(maxWidth: .infinity)`, решение 1 плана 16): бар шириной с текст дал бы и заслон
  /// шириной с текст (I3). Кольца сторис (решение 5 плана 17) — строкой над заголовком.
  private var header: some View {
    VStack(spacing: 8) {
      storyRow
      VStack(spacing: 2) {
        // Тап по заголовку — профиль (решение 5 плана 19). Жест на самом тексте, не на VStack с «в сети»: элемент
        // VoiceOver и цель Maestro — по-прежнему ровно «Blink».
        Text("Blink").font(Font(size: 17, weight: 600))
          .onTapGesture { openProfile() }
          .accessibilityIdentifier("chat-title")
        if let opened {
          Text("открыто: \(opened)").lineLimit(1).foregroundColor(palette.secondaryText)
        } else if typing {
          HStack(spacing: 4) { Text("печатает").foregroundColor(palette.secondaryText); TypingDots(color: palette.secondaryText) }
        } else {
          Text("в сети").foregroundColor(palette.secondaryText)
        }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(Insets(top: 8, leading: 16, bottom: 8, trailing: 16))
    .background(.bar)
    .contentShape()   // фон касаний не заслоняет: без заслона долгое нажатие и прокрутка шли бы ленте под баром (I3)
  }

  /// Кольца сторис у аватаров шапки (решение 5 плана 17): конический градиент по контуру аватара, повёрнутый на
  /// −90° (шов сверху, как у кольца прогресса — `.rotationEffect(.degrees(-90))`, решение 2 плана 17). Аватары —
  /// не фото (в демо их нет), просто цветные кружки: этого достаточно, чтобы показать API дуги/градиента.
  private var storyRow: some View {
    HStack(spacing: 10) { ForEach(0..<5) { i in storyAvatar(i) } }
  }

  private static let storyColors: [RGBA] = [
    RGBA(r: 1, g: 0.35, b: 0.3, a: 1), RGBA(r: 0.25, g: 0.7, b: 1, a: 1), RGBA(r: 0.2, g: 0.85, b: 0.5, a: 1),
    RGBA(r: 1, g: 0.4, b: 0.7, a: 1), RGBA(r: 0.5, g: 0.5, b: 1, a: 1),
  ]

  /// Кольцо сторис (решение 5 плана 19): многоцветный угловой градиент — таблица стопов. Первый цвет повторён последним:
  /// шов (последний → первый) не рвёт цвет. Общий с аватаром профиля (`ChatProfile`).
  static let storyRing = AngularGradient(colors: [
    RGBA(r: 1, g: 0.8, b: 0.2, a: 1), RGBA(r: 1, g: 0.45, b: 0.2, a: 1), RGBA(r: 0.95, g: 0.2, b: 0.55, a: 1),
    RGBA(r: 0.55, g: 0.25, b: 0.95, a: 1), RGBA(r: 1, g: 0.8, b: 0.2, a: 1),
  ])

  private func storyAvatar(_ i: Int) -> some View {
    ZStack {
      Circle().fill(ChatScreen.storyColors[i % ChatScreen.storyColors.count])
      Circle().stroke(ChatScreen.storyRing, lineWidth: 2.5).rotationEffect(.degrees(-90))
    }
    .frame(width: 40, height: 40)
  }

  /// Композер (решение 6 плана 16): полоса ответа над ним, если есть `replyTo`; поле — растущий `ChatTextView`, кроме
  /// записи (тогда — «● 0:03 ← отмена»); справа — «↑» c текстом или 🎤 без него. Круглые кнопки — стекло (решение 5
  /// плана 20): «↑» — с синим тоном отправки, 🎤 при записи — с красным. iPad: композер идёт за отстыкованной
  /// клавиатурой (`keyboardLayoutGuide` host'а, решение 4 плана 20), плавающая его не поднимает — проверка на
  /// устройстве.
  private var composer: some View {
    VStack(spacing: 0) {
      if let replyTo { replyBar(replyTo) }
      HStack(spacing: 10) {
        if recording {
          recordingIndicator
        } else {
          // Остров всегда над Metal (§11): под меню — приглушён, под просмотром фото — прозрачность 0 (M2 финальной
          // волны плана 16), иначе набранный текст и каретка висели бы поверх чёрного просмотра. Опасити 0 выводит
          // остров из кадра: host прячет view (`isHidden`) — касаний он тоже не берёт.
          ChatTextView(text: draft) { draft = $0 }
            .frame(minHeight: 36)
            .opacity(viewingPhoto != nil || profileOpen ? 0 : (menu == nil ? 1 : 0.35))
            .flexGrow(1)
        }
        trailingButton
      }
      .padding(Insets(top: 10, leading: 12, bottom: 10, trailing: 12))
    }
    .background(.bar)
    .contentShape()   // заслон ленты под баром (I3); поле и кнопка — выше него в порядке отрисовки, касания получают
  }

  private func replyBar(_ m: ChatMessage) -> some View {
    HStack(spacing: 8) {
      // Как в пузыре — через markdownText: сырой `**`, `` ` `` и `[…](…)` не видны (минор ревью задачи 5).
      (Text("Ответ: ") + ChatScreen.markdownText(m.text, accent: palette.accent)).lineLimit(1)
        .foregroundColor(palette.secondaryText).flexGrow(1)
      Text("✕").padding(6).onTapGesture { replyTo = nil }.accessibilityLabel("Отменить ответ")
    }
    .padding(Insets(top: 6, leading: 12, bottom: 0, trailing: 12))
  }

  private var recordingIndicator: some View {
    Text("● \(ChatScreen.duration(recordSeconds)) ← отмена")
      .foregroundColor(cancelArmed ? RGBA(r: 0.96, g: 0.24, b: 0.2, a: 1) : palette.text)
      .flexGrow(1)
  }

  @ViewBuilder private var trailingButton: some View {
    if draft.isEmpty {
      ZStack { Text("🎤").font(Font(size: 16, weight: 400)) }
        .frame(width: 36, height: 36)
        .glassEffect(recording ? .regular.tint(RGBA(r: 0.96, g: 0.24, b: 0.2, a: 0.75)) : .regular)
        .onLongPressGesture(minimumDuration: 0.3, perform: { startRecording() },
                            onChanged: { v in
                              // Пишем только смену (M3 финальной волны): запись @State пересобирает весь экран.
                              let armed = v.translation.x < -100
                              if armed != cancelArmed { cancelArmed = armed }
                            },
                            // Отмена системой (звонок, Центр управления) — не «отпустил» (M4 финальной волны плана 16).
                            onEnded: { v in v.isCancelled || cancelArmed ? cancelRecording() : sendVoice() })
        .accessibilityLabel("Голосовое сообщение")
        .accessibilityIdentifier("chat-record")   // решение 7 плана 18
    } else {
      ZStack { Text("↑").font(Font(size: 18, weight: 700)) }
        .frame(width: 36, height: 36)
        .glassEffect(.regular.tint(RGBA(r: 0.23, g: 0.48, b: 0.96, a: 0.75)))
        .onTapGesture { send() }
        .accessibilityLabel("Отправить")
        .accessibilityIdentifier("chat-send")   // решение 7 плана 18
    }
  }

  /// Просмотр фото (решение 6 плана 16): чёрный фон на весь экран, а страницы — фото начиная с тронутого и дальше по
  /// времени. ponytail: только вперёд — `ScrollController` прыгает по строкам List, а не по произвольному смещению
  /// ScrollView, так что открыть ровно на тронутой странице проще, отфильтровав более ранние, чем прыгать в середину
  /// готовой ленты. Апгрейд — произвольный прыжок, когда понадобится прокрутка и назад.
  private func photoViewer(from tapped: ChatMessage) -> some View {
    let pages = messages.filter { $0.media == .photo && $0.id >= tapped.id }
    return ZStack {
      // Подложка — не элемент VoiceOver (F1 финального ревью): иначе безымянная «кнопка» во весь экран получала бы фокус
      // первой и закрывала просмотр двойным тапом; закрыть — escape оверлея.
      Rectangle(fill: RGBA(r: 0, g: 0, b: 0))
        .ignoresSafeArea()
        .onTapGesture { viewingPhoto = nil }
        .accessibilityHidden(true)
      ScrollView(.horizontal) {
        HStack(spacing: 0) {
          ForEach(pages, id: \.id) { m in
            PhotoPage(message: m, size: viewport) { viewingPhoto = nil }
          }
        }
      }
      .scrollTargetBehavior(.paging)
      .scrollIndicators(.hidden)
    }
    .transition(.opacity)
    // Модальность (решение 5, 7 плана 18): как у меню — escape закрывает просмотр, как тап по фото/фону.
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { viewingPhoto = nil }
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
        .accessibilityHidden(true)                          // как подложка просмотра фото (F1): закрыть — escape
      // Копия — картинка, не цель: ссылки в ней не нажимаются, тап по ней закрывает меню затемнением.
      menuCopy(m.message)
        .frame(width: m.frame.size.x, height: m.frame.size.y)
        .offset(x: m.frame.origin.x - origin.x, y: m.frame.origin.y - origin.y)
        .scaleEffect(1.03)
        .allowsHitTesting(false)
        .accessibilityHidden(true)                        // VoiceOver начинает с «Ответить»: двойной тап по копии упал бы на затемнение и закрыл меню (N2)
      menuPanel(m)
    }
    .transition(.opacity)
    // Модальность (решение 5, 7 плана 18): пока меню открыто, host отдаёт VoiceOver только это поддерево
    // (включая ленту под ним — она вне поддерева и не достижима); escape (двупальцевый Z) закрывает, как тап по
    // затемнению.
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { closeMenu() }
  }

  @ViewBuilder private func menuCopy(_ message: ChatMessage) -> some View {
    switch message.media {
    case .photo: PhotoThumb(message: message)
    case .gif: GifBubble(source: gifSource)
    case .video: VideoPoster()
    case .none: Pill(message: message, palette: palette)
    }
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
      menuItem("Ответить") { replyTo = m.message; closeMenu() }
      menuItem("Копировать") { closeMenu() }
      menuItem("Удалить", destructive: true) {
        closeMenu()
        delete(m.message.id)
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

  /// Просмотр фото (M2 финальной волны плана 16): скрытое под ним поле отдаёт клавиатуру — иначе она закрывала бы низ
  /// просмотра, а набор шёл бы в невидимое поле. Острова вне кадра `updateUIView` не получают, поэтому — через UIKit.
  private func openPhoto(_ m: ChatMessage) {
    viewingPhoto = m
    resignKeyboard()
  }

  /// Профиль (решение 5 плана 19): поле под ним скрыто, как под просмотром фото, — клавиатуру тоже отдаёт.
  private func openProfile() {
    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { profileOpen = true }
    resignKeyboard()
  }

  private func closeProfile() {
    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { profileOpen = false }
  }

  private func resignKeyboard() {
    Task { @MainActor in
      UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
  }

  private func closeMenu() {
    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { menu = nil }
  }

  /// Тап по ссылке/упоминанию (план 15, решение 5 — `.onLinkTap`): шапка на 2 с показывает «открыто: <url>», новый тап
  /// перезапускает таймер; `feed.stopOpened` (ChatDemo.stop) отменяет его вместе со сценой. Цель — декодированная:
  /// Markdown отдаёт `blink://user/Иван` percent-encoded.
  private func openLink(_ url: String) {
    openedTask?.cancel()
    opened = url.removingPercentEncoding ?? url
    openedTask = Task { @UIActor in
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      opened = nil
    }
  }

  private func send() {
    let t = draft.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { return }
    // Под анимацией (решение 5 плана 19): у низа прижатая лента въезжает вверх на высоту нового, оно проявляется.
    withAnimation(ChatScreen.feedAnimation) { messages.append(ChatMessage(id: next, text: t, outgoing: true)) }
    next += 1
    draft = ""
    replyTo = nil
    scroller.scrollTo(edge: .bottom, animated: false)   // сразу к низу и прижатие: новое сообщение встанет внизу
  }

  /// «Удалить» (решение 5 плана 20): сперва «Танос» — `LayerEffect.dissolve` строки 0 → 1 за 0.8 с, затем удаление из
  /// данных под `feedAnimation` — призрак строки (уже прозрачный) гаснет переходом плана 19, соседи съезжают FLIP'ом.
  /// ponytail: конца анимации у `withAnimation` нет (completion) — удаление по `Task.sleep` той же длительности;
  /// апгрейд — `withAnimation(_:completionCriteria:_:completion:)`, когда появится.
  private func delete(_ id: Int) {
    withAnimation(.linear(duration: 0.8)) { _ = dissolving.insert(id) }
    Task { @UIActor in
      try? await Task.sleep(for: .seconds(0.8))
      withAnimation(ChatScreen.feedAnimation) { messages.removeAll { $0.id == id } }
      dissolving.remove(id)
    }
  }

  private func toggleLike(_ id: Int) {
    if liked.contains(id) { liked.remove(id) } else { liked.insert(id) }
  }

  private func startRecording() {
    recording = true
    recordSeconds = 0
    cancelArmed = false
    recordTask = Task { @UIActor in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        recordSeconds += 1
      }
    }
  }

  private func stopRecording() {
    recordTask?.cancel()
    recordTask = nil
    recording = false
    cancelArmed = false
  }

  private func cancelRecording() { stopRecording() }

  private func sendVoice() {
    let label = "🎤 \(ChatScreen.duration(recordSeconds))"
    stopRecording()
    withAnimation(ChatScreen.feedAnimation) { messages.append(ChatMessage(id: next, text: label, outgoing: true)) }
    next += 1
    replyTo = nil   // как send(): ответ ушёл вместе с сообщением
    scroller.scrollTo(edge: .bottom, animated: false)
  }

  /// Длительность записи как «0:03» (решение 6 плана 16): демо не переходит через минуту, поэтому минуты не считаются.
  nonisolated static func duration(_ seconds: Int) -> String { "0:" + (seconds < 10 ? "0" : "") + "\(seconds)" }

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

  /// Объявление входящего (решение 6, 7 плана 18): `.post()` сам проверяет VoiceOver — здесь ничего дополнительно
  /// не проверяется.
  private func receive() {
    let text = ChatScreen.text(next)
    withAnimation(ChatScreen.feedAnimation) { messages.append(ChatMessage(id: next, text: text, outgoing: false)) }
    next += 1
    AccessibilityNotification.Announcement("Новое сообщение: \(text)").post()
  }

  /// Страница истории; перед каждым 20-м id — строка-дата (решение 5 плана 19): id −1 − i, не пересекается с сообщениями.
  /// Страницы `loadOlder()` кратны 20 — дни не рвутся на стыке.
  nonisolated static func history(from start: Int, count: Int) -> [ChatMessage] {
    (start..<start + count).flatMap { i -> [ChatMessage] in
      let m = ChatMessage(id: i, text: text(i), outgoing: i % 3 == 0, media: i % 7 == 0 ? .photo : .none)
      return i % 20 == 0 ? [ChatMessage(id: -1 - i, text: dateLabel(i), outgoing: false, isDate: true), m] : [m]
    }
  }

  /// Подпись дня (решение 5 плана 19): 20 id — один день; последний день начальной истории (1040…, и всё новое) —
  /// «Сегодня», до него «Вчера», дальше — число и месяц назад от 28 сентября 2026 (полдень UTC — тот же день в зонах
  /// UTC−11…+11).
  nonisolated static func dateLabel(_ i: Int) -> String {
    let daysAgo = (1040 - i) / 20
    if daysAgo == 0 { return "Сегодня" }
    if daysAgo == 1 { return "Вчера" }
    let day = Date(timeIntervalSince1970: 1_790_596_800 - Double(daysAgo) * 86_400)
    return day.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "ru_RU")))
  }

  /// Начальная история со вкраплённым GIF (id 1058) и кружком-видео (id 1059) — решение 5 плана 17. Не в
  /// `history(from:count:)` самой: её же зовёт `loadOlder()` на более старые страницы, и там эти id не повторились бы,
  /// но эти двое — единственные на весь чат, поэтому подмена — только в этой, самой первой партии. Последние два id
  /// партии (не где-то в середине) — GIF/видео тогда попадают в окно виртуализации List сразу при открытии сцены, без
  /// докрутки: длинная докрутка по живой, растущей ленте (фоновые «входящие» ChatDemo) — see NEEDS_CONTEXT в отчёте,
  /// дальний тап после долгой прокрутки по факту промахивался (жест долетал не туда). «Фото 1057» — по-прежнему
  /// третье с конца, как до этого плана: инвариант старого комментария в chat.yaml не сдвинут.
  /// `outgoing` берётся из уже посчитанного `history()` (не задаётся заново), чтобы не дублировать её модуль.
  private nonisolated static func seedHistory() -> [ChatMessage] {
    var h = history(from: 1000, count: 60)
    if let i = h.firstIndex(where: { $0.id == 1058 }) { h[i] = ChatMessage(id: 1058, text: "", outgoing: h[i].outgoing, media: .gif) }
    if let i = h.firstIndex(where: { $0.id == 1059 }) { h[i] = ChatMessage(id: 1059, text: "", outgoing: h[i].outgoing, media: .video) }
    return h
  }

  /// Markdown-источники (план 15, решение 7): **жирный**, *курсив*, `код`, [ссылка](url) и упоминание `@Имя` —
  /// вперемешку, чтобы `markdownText` шейпила все виды спанов. «Ок» (i % 6 == 3) и «👍» — как раньше, без разметки.
  nonisolated static func text(_ i: Int) -> String {
    let phrases = ["Привет, @Иван! Ты видел **новый** релиз?", "Как дела? *Расскажи*, если будет время",
                   "Смотри — [Blink](https://github.com) на `Metal`, без UIKit. Длинное сообщение, чтобы строка переносилась и высота пузыря расходилась с оценкой",
                   "Ок", "Давай вечером созвонимся с @Иван, обсудим план на выходные и список покупок", "👍"]
    return "\(phrases[i % phrases.count]) · \(i)"
  }

  /// Упоминание `@Имя` → ссылка `blink://user/<имя>` (план 15, решение 7): подменяется до парсинга Markdown, чтобы
  /// сработать через тот же `Text(markdown:)`, что и `**жирный**`/`[ссылка](url)`. После парсинга обеим ссылкам
  /// (Markdown их не оформляет сама) ставится цвет акцента: обычной — с подчёркиванием, упоминанию — без.
  /// `Regex` — локальный (не `static let`): сам тип не `Sendable`, а на масштабе демо (сообщение строится не каждый
  /// кадр — Equatable гасит повтор) пересборка литерала на вызов дешевле, чем заводить обходной изолированный кэш.
  /// `@` — только не после буквы/цифры, `/` и `` ` `` (решение M8 финальной волны плана 15): e-mail, URL и `` `@код` ``
  /// не переписываются. Символ перед `@` — группой и обратно в замену, а не lookbehind: lookbehind регэкспов Swift —
  /// не во всех рантаймах iOS 18.
  nonisolated static func markdownText(_ raw: String, accent: RGBA) -> Text {
    let mention = /(^|[^\w\/`])@([\p{L}\p{N}_]+)/
    let expanded = raw.replacing(mention) { m in "\(m.output.1)[@\(m.output.2)](blink://user/\(m.output.2))" }
    var t = Text(markdown: expanded)
    for i in t.spans.indices {
      guard let link = t.spans[i].attributes.link else { continue }
      t.spans[i].attributes.color = accent
      t.spans[i].attributes.underline = !link.hasPrefix("blink://user/")
    }
    return t
  }

  /// Время в хвосте — фиктивное, по id (план 15, решение 7): не часы показа, а стабильная функция сообщения, чтобы
  /// пузырь не «тикал» между коммитами.
  nonisolated static func time(for id: Int) -> String {
    let m = ((id % (24 * 60)) + 24 * 60) % (24 * 60)
    let h = m / 60, mm = m % 60
    return (h < 10 ? "0" : "") + "\(h):" + (mm < 10 ? "0" : "") + "\(mm)"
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

  /// «Печатает…» и «открыто: …» гасятся вместе с лентой: иначе остановка посреди их окна оставила бы висеть до
  /// следующего цикла/тапа.
  func stop() { task?.cancel(); task = nil; feed.typing?(false); feed.stopOpened?(); feed.stopVideo?() }
}
