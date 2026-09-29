import Foundation
import AVFoundation
import Blink

// Демо-лента (решение 11 плана 21, задача 11): социальная лента по образцу Stratoapp
// (docs/superpowers/analysis/2026-09-29-stratoapp-feed-inventory.md) на API подпроекта 21. Зум, hero-просмотр,
// шторка комментариев и меню ⋯ — задача 12: корневой ZStack `FeedScreen` — место их оверлеев, рамки медиа —
// `FeedBook.mediaFrames`.

/// Шрифт ленты — «Avenir Next» (решение 11): на корне сцены; символы берут из окружения только размер и вес.
enum FeedFont {
  static let family = "Avenir Next"
  static let body = Font.custom(family, size: 15, relativeTo: .body)
  static let caption = Font.custom(family, size: 12, relativeTo: .caption)
  static let small = Font.custom(family, size: 13, weight: 600, relativeTo: .footnote)
  static let wordmark = Font.custom(family, size: 20, weight: 700, relativeTo: .headline)
}

/// Цвета ленты по теме, как `ChatPalette`.
struct FeedPalette: Equatable, Sendable {
  let background: RGBA
  let text: RGBA
  let secondary: RGBA
  let accent: RGBA
  let like: RGBA
  let skeleton: RGBA
  let highlight: RGBA

  var badgeFill: RGBA { RGBA(r: accent.r, g: accent.g, b: accent.b, a: 0.14) }
  /// Нижнее затухание к краю экрана (инвентарь п. 62): от прозрачного фона к фону.
  var fade: LinearGradient {
    LinearGradient(colors: [RGBA(r: background.r, g: background.g, b: background.b, a: 0), background], axis: .vertical)
  }
  /// Полоса шиммера скелетона: прозрачный → блик → прозрачный (3 стопа, инвентарь п. 41).
  var shimmer: LinearGradient {
    let clear = RGBA(r: highlight.r, g: highlight.g, b: highlight.b, a: 0)
    return LinearGradient(colors: [clear, highlight, clear], axis: .horizontal)
  }
  /// Кольцо сторис — диагональный градиент (`LinearGradient(startPoint:endPoint:)`, решение 9).
  static let story = LinearGradient(colors: [RGBA(r: 1, g: 0.8, b: 0.2), RGBA(r: 1, g: 0.4, b: 0.25),
                                             RGBA(r: 0.93, g: 0.2, b: 0.55), RGBA(r: 0.55, g: 0.25, b: 0.95)],
                                    startPoint: .bottomLeading, endPoint: .topTrailing)

  static func of(_ scheme: ColorScheme) -> FeedPalette {
    scheme == .dark
      ? FeedPalette(background: RGBA(r: 0.06, g: 0.06, b: 0.07), text: RGBA(r: 0.96, g: 0.96, b: 0.97),
                    secondary: RGBA(r: 0.6, g: 0.6, b: 0.64), accent: RGBA(r: 0.45, g: 0.62, b: 1),
                    like: RGBA(r: 1, g: 0.23, b: 0.3), skeleton: RGBA(r: 0.16, g: 0.16, b: 0.18),
                    highlight: RGBA(r: 1, g: 1, b: 1, a: 0.12))
      : FeedPalette(background: RGBA(r: 0.97, g: 0.97, b: 0.98), text: RGBA(r: 0.07, g: 0.07, b: 0.09),
                    secondary: RGBA(r: 0.45, g: 0.45, b: 0.48), accent: RGBA(r: 0.1, g: 0.38, b: 0.9),
                    like: RGBA(r: 0.93, g: 0.15, b: 0.25), skeleton: RGBA(r: 0.88, g: 0.88, b: 0.9),
                    highlight: RGBA(r: 1, g: 1, b: 1, a: 0.6))
  }
}

// MARK: - Модель

/// Медиа поста: фото из `FeedMedia.photoSizes`, видео или GIF (общие с чатом, `DemoMedia`).
enum FeedMediaKind: Equatable, Sendable { case photo(Int), video, gif }

struct FeedStory: Equatable, Sendable {
  let id: Int
  let name: String
  let avatar: Int
  let segments: Int
  /// Первые `viewed` сегментов просмотрены — серые (под Differentiate Without Color — пунктир).
  let viewed: Int
}

/// Пост ленты. Генерируется по номеру (`make`), лайк и закладка меняются в `FeedScreen.posts`.
struct FeedPost: Identifiable, Equatable, Sendable {
  let id: Int
  let author: Int
  let location: String
  let media: [FeedMediaKind]
  /// Высота / ширина слота медиа: наибольшее среди медиа, зажатое в [1/1.91, 16/9] (инвентарь п. 40).
  let heightRatio: Float
  let caption: String
  var likes: Int
  var liked = false
  var saved = false
  let comments: Int
  let date: String

  var hasVideo: Bool { media.contains(.video) }
  /// «N / M» на стекле — только у карусели из одних фото (инвентарь п. 24).
  var showsCounter: Bool { media.count > 1 && !media.contains { if case .photo = $0 { false } else { true } } }

  static let authors: [(name: String, badge: String?)] = [
    ("anna.k", nil), ("mark_design", "дизайнер"), ("blink.team", "команда"), ("sasha.travel", nil),
    ("kate_photo", "автор"), ("очень.длинное.имя.автора.ленты.blink", "автор"), ("dmitry.dev", nil),
    ("olga.art", "PRO"),
    ("ivan.runs", nil), ("maria_cooks", "автор"), ("lev.music", nil), ("nina.books", nil),
  ]
  private static let locations = [
    "Москва, Патриаршие пруды", "Санкт-Петербург, Новая Голландия", "Казань, Кремль", "Сочи, Морской порт",
    "Екатеринбург", "Калининград, остров Канта", "Владивосток, Русский мост",
  ]
  /// Первая — длинная: у поста 0 описание упирается в две строки («ещё», feed.yaml).
  private static let captions = [
    "Утро на Патриарших: туман, кофе и первые лучи над прудом. Гуляли с @mark_design до самого обеда, говорили про новый проект и про то, как успеть всё до зимы #утро #москва #blink",
    "Новый релиз ленты уже в тестфлайте #blink #ios",
    "Смотри, как @kate_photo собрала этот кадр за один вечер #фото",
    "Выходные у моря, никакого ноутбука. Только книги, солнце и долгие прогулки по набережной до самого заката #отпуск #море",
    "Кадр дня #фото",
    "Спасибо @blink.team за приглашение на митап! Было много вопросов про Metal, анимации и доступность — ответы выложим отдельным постом #митап #metal",
  ]
  private static let dateStyle = Date.RelativeFormatStyle(presentation: .named, unitsStyle: .wide,
                                                          locale: Locale(identifier: "ru_RU"))

  /// Пост номер i. 0 — фото 16:9 с длинным описанием и 87 лайками (без K: «нравится 88» после двойного тапа), 1 —
  /// карусель из четырёх фото (счётчик «1 / 4»), 2 — видео, 5 — GIF; дальше — видео, смешанные и фото-карусели по
  /// модулю, остальное — одно фото.
  static func make(_ i: Int) -> FeedPost {
    let n = FeedMedia.photoSizes.count
    let media: [FeedMediaKind]
    switch i {
    case 0: media = [.photo(0)]
    case 1: media = [.photo(1), .photo(2), .photo(5), .photo(3)]
    case 2: media = [.video]
    case 5: media = [.gif]
    default:
      if i % 10 == 2 { media = [.video] }
      else if i % 9 == 7 { media = [.photo(i % n), .video, .photo((i + 1) % n)] }
      else if i % 4 == 1 { media = (0..<(2 + (i / 4) % 4)).map { .photo((i + $0) % n) } }
      else { media = [.photo(i % n)] }
    }
    let likes = i == 0 ? 87 : [312, 1_234, 12_400, 999, 250_000, 1_200_000, 48][i % 7] + i * 3
    return FeedPost(id: i, author: i % authors.count, location: locations[i % locations.count], media: media,
                    heightRatio: ratio(media), caption: captions[i % captions.count], likes: likes,
                    comments: [4, 18, 1_250, 96, 23_400, 7][i % 6] + i,
                    date: Date(timeIntervalSinceNow: -Double(i + 1) * 2_700).formatted(dateStyle))
  }

  /// Пост pull-to-refresh: id −n (сгенерированные — от 0), сверху ленты.
  static func fresh(_ n: Int) -> FeedPost {
    let media = [FeedMediaKind.photo(n % FeedMedia.photoSizes.count)]
    return FeedPost(id: -n, author: 2, location: "Москва", media: media, heightRatio: ratio(media),
                    caption: "Свежий пост после обновления №\(n) #новое", likes: 0, comments: 0, date: "только что")
  }

  private static func ratio(_ media: [FeedMediaKind]) -> Float {
    var r: Float = 0
    for m in media {
      if case .photo(let i) = m {
        let s = FeedMedia.photoSizes[i % FeedMedia.photoSizes.count]
        r = max(r, Float(s.h) / Float(s.w))
      } else {
        r = max(r, 1)   // видео и GIF демо — квадратные
      }
    }
    return min(max(r, 1 / 1.91), 16 / 9)
  }

  /// Счётчик «1.2K»/«3.4M» (инвентарь п. 54): десятые вниз — 999 999 не станет «1000K».
  static func format(_ n: Int) -> String {
    func short(_ v: Double, _ suffix: String) -> String {
      let t = (v * 10).rounded(.down) / 10
      return (t == t.rounded() ? String(Int(t)) : String(format: "%.1f", t)) + suffix
    }
    if n < 1_000 { return "\(n)" }
    if n < 1_000_000 { return short(Double(n) / 1_000, "K") }
    return short(Double(n) / 1_000_000, "M")
  }

  /// Описание (инвентарь п. 50–52): имя жирным, хэштеги — цветом акцента, упоминания — ещё и ссылкой
  /// `feed://user/<ник>` (тап — `.onLinkTap` экрана, тост). Обычные слова идут одним куском между метками.
  static func caption(_ p: FeedPost, accent: RGBA) -> Text {
    var t = Text(authors[p.author].name).bold()
    var plain = " "
    for word in p.caption.split(separator: " ") {
      let w = String(word)
      if w.hasPrefix("#") || w.hasPrefix("@") {
        let tag = Text(w).foregroundColor(accent)
        t = t + Text(plain) + (w.hasPrefix("@") ? tag.link("feed://user/" + w.dropFirst()) : tag)
        plain = " "
      } else {
        plain += w + " "
      }
    }
    return plain == " " ? t : t + Text(String(plain.dropLast()))
  }

  static let stories: [FeedStory] = (0..<10).map { i in
    let segments = 1 + i % 4
    return FeedStory(id: i, name: authors[(i + 1) % authors.count].name, avatar: i + 1, segments: segments,
                     viewed: i < 3 ? 0 : (i % 3 == 0 ? segments : i % segments))
  }
}

/// Рамки и страницы вне @State (как `FrameBook` чата): пишутся на кадрах прокрутки — запись в @State пересобирала бы
/// экран каждый кадр.
/// ponytail: записи ушедших постов не вытесняются — на масштабе демо это сотни Int; апгрейд — снимать в onDisappear.
@UIActor final class FeedBook {
  /// Страница карусели по посту: строка List, ушедшая из окна, теряет свой скролл, — `.onAppear` возвращает страницу
  /// `scrollTo(x:)` (`.scrollPosition` отложен планом, так же делает Stratoapp).
  var pages: [Int: Int] = [:]
  /// Рамка медиа поста в координатах сцены — для зума и hero задачи 12.
  var mediaFrames: [Int: Rect] = [:]
  /// Оттяжка ленты за верх, pt (точная, без квантования `FeedScreen.pull`).
  var pull: Float = 0
  /// Прогресс скрытия навбара 0…1 на 72 pt прокрутки (инвентарь п. 7).
  var headerProgress: Float = 0
  var loadingMore = false
  nonisolated init() {}
}

/// Плееры видео по посту (решение 5 плана 21: один плеер — одна запись `VideoRegistry`, сколько бы слоёв его ни
/// показывали — задача 12 переносит тот же плеер в зум). `AVQueuePlayer` + `AVPlayerLooper` — петля, как у чата. Звук —
/// один на всю ленту, по умолчанию выключен (инвентарь п. 29). Плеер живёт, пока пост в окне List: и на паузе он держит
/// декодер с его тредами — десятки плееров пролистанной ленты раздували процесс до сотни тредов CoreMedia.
@UIActor final class FeedPlayers {
  private struct Entry { let player: AVQueuePlayer; let looper: AVPlayerLooper }
  private var entries: [Int: Entry] = [:]
  private var muted = true
  nonisolated init() {}

  /// Плеер поста: заводится при первом показе (идемпотентно — body зовёт на каждой сборке строки).
  func player(for post: Int, url: URL) -> AVPlayer {
    if let e = entries[post] { return e.player }
    let q = AVQueuePlayer()
    q.isMuted = muted
    entries[post] = Entry(player: q, looper: AVPlayerLooper(player: q, templateItem: AVPlayerItem(url: url)))
    return q
  }

  /// Пост ушёл из окна List: плеер и декодер отпускаются, вернётся — заведётся новый (с начала ролика).
  func release(_ post: Int) {
    guard let e = entries.removeValue(forKey: post) else { return }
    e.looper.disableLooping()
    e.player.pause()
  }

  func setMuted(_ m: Bool) {
    muted = m
    for e in entries.values { e.player.isMuted = m }
  }

  func pauseAll() { for e in entries.values { e.player.pause() } }
}

/// Крючки сцены для `FeedDemo.stop()`: `.onDisappear` при смене сцены демо не приходит (как `ChatFeed`).
@UIActor final class FeedHooks {
  var stop: (@UIActor () -> Void)?
  nonisolated init() {}
}

// MARK: - Строки

/// Аватар: картинка 4:3 `scaledToFill` в круге (решение 2), до готовности файлов — серый круг.
private struct FeedAvatar: View, Equatable {
  let url: URL?
  let size: Float
  let palette: FeedPalette
  var body: some View {
    if let url {
      Image(url: url).scaledToFill().fadeIn().frame(width: size, height: size).clipShape(.capsule)
    } else {
      Circle().fill(palette.skeleton).frame(width: size, height: size)
    }
  }
}

/// Кольцо сторис сегментами (инвентарь п. 42, 68): по сегменту на историю, непросмотренные — диагональным градиентом
/// (`.stroke(LinearGradient)`), просмотренные — серые, под Differentiate Without Color — пунктиром `[w, 2w]`
/// (`StrokeStyle(dash:)`, решение 9). Начало — сверху (поворот −90°).
private struct StoryRing: View, Equatable {
  let segments: Int
  let viewed: Int
  let dashed: Bool
  let gray: RGBA
  var body: some View {
    ZStack { ForEach(0..<segments) { k in segment(k) } }.rotationEffect(.degrees(-90))
  }

  @ViewBuilder private func segment(_ k: Int) -> some View {
    let gap: Float = segments > 1 ? 0.03 : 0
    let from = Float(k) / Float(segments) + gap / 2, to = Float(k + 1) / Float(segments) - gap / 2
    if k < viewed {
      Circle().trim(from: from, to: to)
        .stroke(gray, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: dashed ? [2, 4] : []))
    } else {
      Circle().trim(from: from, to: to).stroke(FeedPalette.story, style: StrokeStyle(lineWidth: 3, lineCap: .round))
    }
  }
}

/// Своя сторис с кольцом загрузки (инвентарь п. 43): прогресс шагами по 4 % за 0.25 с, между шагами — линейно; дошёл —
/// обычное кольцо. Значение для VoiceOver («45 %») — задача 12.
/// ponytail: прогресс — @State строки: строка сторис, ушедшая из окна List, начинает загрузку заново; апгрейд — модель
/// загрузки вне строки, как у Stratoapp.
private struct OwnStory: View, Equatable {
  let avatar: URL?
  let palette: FeedPalette
  @State private var progress: Float = 0
  @State private var upload: Task<Void, Never>?

  nonisolated static func == (a: OwnStory, b: OwnStory) -> Bool { a.avatar == b.avatar && a.palette == b.palette }

  var body: some View {
    VStack(spacing: 4) {
      ZStack {
        FeedAvatar(url: avatar, size: 62, palette: palette)
        if progress < 1 {
          Circle().stroke(palette.skeleton, lineWidth: 3)
          Circle().trim(from: 0, to: progress)
            .stroke(palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .rotationEffect(.degrees(-90))
        } else {
          StoryRing(segments: 1, viewed: 0, dashed: false, gray: palette.secondary)
        }
      }
      .frame(width: 72, height: 72)
      .overlay(alignment: .bottomTrailing) {
        ZStack { Image(systemName: "plus").font(Font(size: 11, weight: 700)).foregroundColor(.white) }
          .frame(width: 22, height: 22)
          .background(palette.accent, cornerRadius: 11)
      }
      Text("Ваша история").lineLimit(1).font(FeedFont.caption).frame(width: 80)
    }
    .frame(width: 88)
    .accessibilityIdentifier("feed.story.mine")
    .onAppear { startUpload() }
    .onDisappear { upload?.cancel(); upload = nil }
  }

  private func startUpload() {
    guard upload == nil, progress < 1 else { return }
    upload = Task { @UIActor in
      while progress < 1, !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        withAnimation(.linear(duration: 0.25)) { progress = min(1, progress + 0.04) }
      }
    }
  }
}

private struct StoryCell: View, Equatable {
  let story: FeedStory
  let avatar: URL?
  let dashed: Bool
  let palette: FeedPalette
  var body: some View {
    VStack(spacing: 4) {
      ZStack {
        FeedAvatar(url: avatar, size: 62, palette: palette)
        StoryRing(segments: story.segments, viewed: story.viewed, dashed: dashed, gray: palette.secondary)
      }
      .frame(width: 72, height: 72)
      Text(story.name).lineLimit(1).font(FeedFont.caption)
        .foregroundColor(story.viewed == story.segments ? palette.secondary : palette.text)
        .frame(width: 80)
    }
    .frame(width: 88)
    .accessibilityIdentifier("feed.story.\(story.id)")
  }
}

/// Лента сторис (инвентарь п. 42, 45, 46): горизонтальный `ScrollView`, аватары 72 pt, отступы 8/12. Оттяжка за
/// начало — «липкая» капля (`blur` + `alphaThreshold`, решение 10) растёт от края к своей сторис; отпустил дальше
/// 72 pt — тост «Новая история».
private struct StoryRail: View, Equatable {
  let stories: [FeedStory]
  let library: FeedMedia.Library?
  let palette: FeedPalette
  let onNewStory: @UIActor () -> Void
  /// Оттяжка за начало, pt (целые): пишется только при оттяжке — пересобирает одну эту строку.
  @State private var pull: Float = 0
  @Environment(\.accessibilityDifferentiateWithoutColor) private var dwc

  static let trigger: Float = 72

  nonisolated static func == (a: StoryRail, b: StoryRail) -> Bool {
    a.stories == b.stories && a.library == b.library && a.palette == b.palette
  }

  /// ponytail: горизонтальный `ScrollView` в строке List (высота без предела) получает высоту 0 — `layoutScroll` берёт
  /// `c.biggest` и по поперечной оси, а не высоту содержимого, как SwiftUI. Высота строки — от невидимого образца
  /// ячейки (подпись растёт с Dynamic Type), лента — накладкой на него (предложение накладке — размер базы). Апгрейд —
  /// скролл по неограниченной поперечной оси обнимает содержимое.
  var body: some View {
    VStack(spacing: 4) {
      Rectangle(fill: .clear).frame(width: 72, height: 72)
      Text("Ag").lineLimit(1).font(FeedFont.caption)
    }
    .padding(Insets(top: 8, leading: 0, bottom: 10, trailing: 0))
    .frame(maxWidth: .infinity)
    .opacity(0)
    .accessibilityHidden(true)
    .overlay { rail }
    .overlay(alignment: .topLeading) { if pull > 1 { blob } }
  }

  private var rail: some View {
    ScrollView(.horizontal) {
      HStack(alignment: .top, spacing: 8) {
        OwnStory(avatar: library?.avatar(0), palette: palette)
        ForEach(stories, id: \.id) { s in
          StoryCell(story: s, avatar: library?.avatar(s.avatar), dashed: dwc, palette: palette)
        }
      }
      .padding(Insets(top: 8, leading: 8, bottom: 10, trailing: 12))
    }
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.always)
    .onScrollGeometryChange(for: Float.self, of: { g in Float(max(0, -g.contentOffset.x)).rounded() }) { _, p in
      pull = p
    }
    .onScrollPhaseChange { old, new in
      if old == .interacting && new != .interacting && pull >= StoryRail.trigger { onNewStory() }
    }
    .accessibilityIdentifier("feed.stories")
  }

  /// Капля: бусина у края и бусина, идущая за оттяжкой к своей сторис; размытие и порог альфы сливают их перемычкой,
  /// пока они близко.
  private var blob: some View {
    let d = min(pull, StoryRail.trigger)
    return ZStack(alignment: .leading) {
      Circle().fill(palette.accent).frame(width: 28, height: 28).offset(x: -12)
      Circle().fill(palette.accent).frame(width: 22, height: 22).offset(x: d * 0.7 - 10)
    }
    .frame(width: 100, height: 72, alignment: .leading)
    .blur(radius: 5)
    .layerEffect(.alphaThreshold(margin: 15))
    .padding(Insets(top: 8))
    .allowsHitTesting(false)
  }
}

/// Сердце двойного тапа (инвентарь п. 28): keyframes масштаба 0.6 → 1 → 1 → 0.85 и прозрачности 0 → 1 → 1 → 0 на
/// обёртке, тень по форме сердца — `.contentShadow` (решение 10). Масштаб — снаружи тени; прозрачность — над
/// `.compositingGroup()`, не прямо над нелинейной тенью (Task 10). Модель обёртки — конец дорожек: прозрачна; сердце
/// в дереве, только пока идёт вспышка (`visible`).
private struct HeartBurst: View, Equatable {
  let trigger: Int
  let visible: Bool
  var body: some View {
    ZStack {
      if visible {
        Image(systemName: "heart.fill").font(Font(size: 88, weight: 400)).foregroundColor(.white)
          .contentShadow(color: RGBA(r: 0, g: 0, b: 0, a: 0.35), radius: 12)
          .compositingGroup()
      }
    }
    .keyframeAnimator(trigger: trigger) {
      KeyframeTrack(.scale) {
        MoveKeyframe(0.6)
        SpringKeyframe(1, duration: 0.25, spring: .spring(response: 0.25, dampingFraction: 0.55))
        LinearKeyframe(1, duration: 0.25)
        LinearKeyframe(0.85, duration: 0.2)
      }
      KeyframeTrack(.opacity) {
        MoveKeyframe(0)
        LinearKeyframe(1, duration: 0.1)
        LinearKeyframe(1, duration: 0.4)
        LinearKeyframe(0, duration: 0.2)
      }
    }
    .allowsHitTesting(false)
  }
}

/// Видео поста: автоплей по видимости (`.onScrollVisibilityChange`, решение 7) — больше половины рамки в видимой части
/// ближайшего скролла (у страницы карусели — самой карусели, под лентой и экраном): играет только текущая страница.
private struct VideoTile: View, Equatable {
  let player: AVPlayer
  nonisolated static func == (a: VideoTile, b: VideoTile) -> Bool { a.player === b.player }
  var body: some View {
    VideoLayer(player: player)
      .onScrollVisibilityChange(threshold: 0.5) { visible in if visible { player.play() } else { player.pause() } }
  }
}

/// Точки карусели окном по 5 (инвентарь п. 23): окно едет за страницей, крайние точки окна, за которыми есть ещё, —
/// вполовину.
private struct PageDots: View, Equatable {
  let count: Int
  let page: Int
  let active: RGBA
  let inactive: RGBA
  var body: some View {
    let start = count <= 5 ? 0 : min(max(page - 2, 0), count - 5)
    let end = min(count, start + 5)
    HStack(spacing: 5) {
      ForEach(start..<end) { i in
        Circle().fill(i == page ? active : inactive).frame(width: 8, height: 8)
          .scaleEffect((i == start && start > 0) || (i == end - 1 && end < count) ? 0.5 : 1)
      }
    }
  }
}

/// Пост одной строкой List: шапка 56 pt, медиа, действия, описание, метаданные (инвентарь §2). Своё состояние строки —
/// страница карусели, раскрытие описания и вспышка сердца: их смена пересобирает только эту строку.
struct PostRow: View, Equatable {
  let post: FeedPost
  let palette: FeedPalette
  let width: Float
  let library: FeedMedia.Library?
  /// Видео — только у постов с видео (у остальных nil), звук — у остальных константа: смена не трогает их `==`.
  let videoURL: URL?
  let muted: Bool
  let players: FeedPlayers
  let book: FeedBook
  let onLike: @UIActor (_ id: Int, _ doubleTap: Bool) -> Void
  let onSave: @UIActor (Int) -> Void
  let onShare: @UIActor () -> Void
  let onToggleMute: @UIActor () -> Void
  @State private var page = 0
  @State private var expanded = false
  @State private var truncated = false
  /// Триггер вспышки сердца и сколько вспышек ещё идёт (двойной тап посреди вспышки перезапускает дорожки).
  @State private var bursts = 0
  @State private var bursting = 0
  @State private var carousel = ScrollController()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  nonisolated static func == (a: PostRow, b: PostRow) -> Bool {
    a.post == b.post && a.palette == b.palette && a.width == b.width && a.library == b.library
      && a.videoURL == b.videoURL && a.muted == b.muted && a.players === b.players && a.book === b.book
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      media
      VStack(alignment: .leading, spacing: 0) {
        actions
        description
        metadata
      }
    }
    .padding(Insets(bottom: 14))
  }

  /// Шапка 56 pt (инвентарь п. 116): аватар 34, имя с бейджем — у имени `.layoutPriority(1)`, бейдж усекается первым
  /// (решение 2), адрес, ⋯ (меню — задача 12).
  private var header: some View {
    let author = FeedPost.authors[post.author]
    return HStack(spacing: 10) {
      FeedAvatar(url: library?.avatar(post.author), size: 34, palette: palette)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 6) {
          Text(author.name).fontWeight(600).lineLimit(1).layoutPriority(1)
          if let badge = author.badge {
            Text(badge).fontWeight(600).lineLimit(1).foregroundColor(palette.accent).font(FeedFont.caption)
              .padding(Insets(top: 1, leading: 6, bottom: 1, trailing: 6))
              .background(palette.badgeFill, cornerRadius: 6)
          }
        }
        Text(post.location).lineLimit(1).foregroundColor(palette.secondary).font(FeedFont.caption)
      }
      .flexGrow(1)
      Image(systemName: "ellipsis").font(Font(size: 17, weight: 600)).frame(width: 44, height: 44)
        .accessibilityLabel("Действия с публикацией")
        .accessibilityIdentifier("feed.post.\(post.id).menu")
    }
    .padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 2))
    .frame(height: 56)
    .accessibilityIdentifier("feed.post.\(post.id).header")
  }

  /// Медиа по соотношению поста (`.aspectRatio`, решение 2) на всю ширину: одно или карусель; поверх — сердце, счётчик
  /// «N / M» и кнопка звука (соседи страниц, не их части: у каждого свой элемент VoiceOver).
  private var media: some View {
    let hr = post.heightRatio
    let id = post.id, book = book
    return ZStack {
      if post.media.count > 1 { carouselView(hr) } else { page(0) }
      HeartBurst(trigger: bursts, visible: bursting > 0)
    }
    .aspectRatio(1 / hr)
    .overlay(alignment: .topTrailing) { if post.showsCounter { counter } }
    .overlay(alignment: .bottomTrailing) { if post.hasVideo { muteButton } }
    .onGeometryChange(for: Rect.self, of: { $0.frame }) { book.mediaFrames[id] = $0 }
  }

  /// Страница медиа: двойной тап — лайк и сердце; подпись и id — цель Maestro и VoiceOver.
  private func page(_ k: Int) -> some View {
    let many = post.media.count > 1
    return mediaContent(k)
      .onTapGesture(count: 2) { doubleTap() }
      .accessibilityLabel(label(k) + (many ? " \(k + 1) из \(post.media.count)" : ""))
      .accessibilityIdentifier(many ? "feed.post.\(post.id).media.\(k)" : "feed.post.\(post.id).media")
  }

  private func label(_ k: Int) -> String {
    switch post.media[k] {
    case .photo: "Фото"
    case .video: "Видео"
    case .gif: "GIF"
    }
  }

  /// Фото — `scaledToFill` с проявлением после декода (решения 2, 4); GIF — анимированный, под Reduce Motion — первый
  /// кадр (инвентарь п. 35); видео — тот же плеер поста при любой пересборке. До готовности файлов — плашка.
  @ViewBuilder private func mediaContent(_ k: Int) -> some View {
    switch post.media[k] {
    case .photo(let i):
      if let url = library?.photo(i) {
        Image(url: url).scaledToFill().fadeIn()
      } else {
        Rectangle(fill: palette.skeleton)
      }
    case .gif:
      if let url = library?.gif {
        if reduceMotion {
          Image(url: url).scaledToFill().fadeIn()
        } else {
          AnimatedImage(.file(url)).scaledToFill().fadeIn()
        }
      } else {
        Rectangle(fill: palette.skeleton)
      }
    case .video:
      if let videoURL {
        let players = players, id = post.id
        VideoTile(player: players.player(for: id, url: videoURL)).onDisappear { players.release(id) }
      } else {
        Rectangle(fill: palette.skeleton)
      }
    }
  }

  /// Карусель (инвентарь п. 20–21): пейджинг, резинка только по размеру; страница — по смещению, в `FeedBook` и в
  /// точки/счётчик; вернувшаяся в окно строка встаёт на свою страницу в `.onAppear`.
  private func carouselView(_ hr: Float) -> some View {
    ScrollView(.horizontal) {
      HStack(spacing: 0) {
        ForEach(0..<post.media.count) { k in page(k).frame(width: width, height: width * hr) }
      }
    }
    .scrollTargetBehavior(.paging)
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize)
    .scrollController(carousel)
    .onScrollGeometryChange(for: Int.self, of: { g in
      g.containerSize.x > 0 ? Int((g.contentOffset.x / g.containerSize.x).rounded()) : 0
    }) { _, p in pageChanged(p) }
    .accessibilityIdentifier("feed.post.\(post.id).carousel")
    .onAppear { restorePage() }
  }

  private func pageChanged(_ raw: Int) {
    let p = min(max(raw, 0), post.media.count - 1)
    book.pages[post.id] = p
    if p != page { withAnimation(.easeInOut(duration: 0.2)) { page = p } }
  }

  private func restorePage() {
    guard let p = book.pages[post.id], p > 0 else { return }
    page = p
    carousel.scrollTo(x: Double(Float(p) * width))
  }

  /// «N / M» на стекле 30 pt (инвентарь п. 24). Текст — подпись элемента: Maestro ищет «2 / 4».
  private var counter: some View {
    Text("\(page + 1) / \(post.media.count)").foregroundColor(.white).font(FeedFont.small)
      .padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 12))
      .frame(height: 30)
      .glassEffect()
      .accessibilityIdentifier("feed.post.\(post.id).counter")
      .padding(12)
  }

  /// Звук (инвентарь п. 29): символ на стекле 32 pt, касание — 44 pt.
  private var muteButton: some View {
    ZStack {
      Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(Font(size: 14, weight: 600))
        .foregroundColor(.white)
    }
    .frame(width: 32, height: 32)
    .glassEffect()
    .padding(6)
    .onTapGesture { onToggleMute() }
    .accessibilityLabel(muted ? "Включить звук" : "Выключить звук")
    .accessibilityIdentifier("feed.post.\(post.id).mute")
    .padding(6)
  }

  /// Двойной тап: вспышка (не под Reduce Motion, как у Stratoapp) и лайк, если его ещё нет. Сердце уходит из дерева в
  /// completion транзакции (решение 8) — он ждёт конца keyframe-дорожек, запущенных ею.
  private func doubleTap() {
    if !reduceMotion {
      withAnimation(.linear(duration: 0.2)) {
        bursts += 1
        bursting += 1
      } completion: {
        bursting -= 1
      }
    }
    onLike(post.id, true)
  }

  /// Действия (инвентарь п. 118): символы-шаблоны (решение 3) 24 pt в касании 44, лайк — красным; у каждой кнопки своя
  /// подпись (у `Image(systemName:)` её нет). Точки карусели — по центру ряда.
  private var actions: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 0) {
        icon(post.liked ? "heart.fill" : "heart", tint: post.liked ? palette.like : palette.text)
          .onTapGesture { onLike(post.id, false) }
          .accessibilityLabel(post.liked ? "Убрать лайк" : "Лайк")
          .accessibilityIdentifier("feed.post.\(post.id).like")
        icon("bubble.right", tint: palette.text)
          .accessibilityLabel("Комментарии")
          .accessibilityIdentifier("feed.post.\(post.id).comments")
        icon("paperplane", tint: palette.text)
          .onTapGesture { onShare() }
          .accessibilityLabel("Поделиться")
          .accessibilityIdentifier("feed.post.\(post.id).share")
        Spacer()
        icon(post.saved ? "bookmark.fill" : "bookmark", tint: palette.text)
          .onTapGesture { onSave(post.id) }
          .accessibilityLabel(post.saved ? "Убрать из сохранённого" : "Сохранить")
          .accessibilityIdentifier("feed.post.\(post.id).save")
      }
      .padding(Insets(top: 4, leading: 4, bottom: 0, trailing: 4))
      .overlay {
        if post.media.count > 1 {
          PageDots(count: post.media.count, page: page, active: palette.accent, inactive: palette.skeleton)
        }
      }
      Text("нравится \(FeedPost.format(post.likes))").fontWeight(600)
        .padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 12))
        .accessibilityIdentifier("feed.post.\(post.id).likes")
    }
  }

  private func icon(_ name: String, tint: RGBA) -> some View {
    Image(systemName: name).font(Font(size: 22, weight: 400)).foregroundColor(tint).frame(width: 44, height: 44)
  }

  /// Описание (инвентарь п. 53): две строки; «ещё» — по `onTruncationChange` (решение 7), пока свёрнуто; раскрытие —
  /// смена `lineLimit` под пружиной: FLIP листа (решение 8) плавно сдвигает всё ниже, в строке и в List.
  private var description: some View {
    VStack(alignment: .leading, spacing: 0) {
      FeedPost.caption(post, accent: palette.accent)
        .lineLimit(expanded ? 0 : 2)
        .onTruncationChange { t in if !expanded { truncated = t } }
        .accessibilityIdentifier("feed.post.\(post.id).description")
      if expanded || truncated {
        Text(expanded ? "свернуть" : "ещё").foregroundColor(palette.secondary)
          .padding(Insets(top: 6, leading: 0, bottom: 6, trailing: 24))
          .onTapGesture { toggleExpanded() }
          .accessibilityIdentifier("feed.post.\(post.id).more")
      }
    }
    .padding(Insets(top: 6, leading: 12, bottom: 0, trailing: 12))
  }

  private func toggleExpanded() {
    withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) { expanded.toggle() }
  }

  /// Метаданные (инвентарь п. 120): «Посмотреть комментарии (N)» (шторка — задача 12) и относительная дата.
  private var metadata: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Посмотреть комментарии (\(FeedPost.format(post.comments)))").foregroundColor(palette.secondary)
      Text(post.date).foregroundColor(palette.secondary).font(FeedFont.caption)
    }
    .padding(Insets(top: 6, leading: 12, bottom: 0, trailing: 12))
    .accessibilityIdentifier("feed.post.\(post.id).metadata")
  }
}

/// Футер-спиннер пагинации (инвентарь п. 3): дуга, вращаемая повторяющимися keyframes; `.onAppear` строки —
/// сентинел следующей страницы (id строки — от числа постов: после догрузки это новая строка и новый onAppear).
private struct FeedFooter: View, Equatable {
  let palette: FeedPalette
  var body: some View {
    Circle().trim(from: 0, to: 0.72)
      .stroke(palette.secondary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
      .frame(width: 24, height: 24)
      .keyframeAnimator(trigger: 0, repeating: true) {
        KeyframeTrack(.rotation) { MoveKeyframe(0); LinearKeyframe(360, duration: 0.9) }
      }
      .frame(maxWidth: .infinity, minHeight: 64)
      .accessibilityLabel("Загрузка")
      .accessibilityIdentifier("feed.footer")
  }
}

/// Скелетон холодного старта (инвентарь п. 41): строки List — пять кружков сторис или пост (шапка, блок медиа 264 pt,
/// строки текста); по каждому блоку бежит полоса блика за 0.8 с (под Reduce Motion — стоит). Уходят переходом строк
/// List под той же анимацией, под которой приходит лента, — crossfade.
private struct SkeletonRow: View, Equatable {
  let stories: Bool
  let palette: FeedPalette
  let width: Float
  @State private var sweep = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  nonisolated static func == (a: SkeletonRow, b: SkeletonRow) -> Bool {
    a.stories == b.stories && a.palette == b.palette && a.width == b.width
  }

  var body: some View {
    content.onAppear {
      guard !reduceMotion else { return }
      withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { sweep = true }
    }
  }

  @ViewBuilder private var content: some View {
    if stories {
      HStack(spacing: 16) { ForEach(0..<5) { _ in block(64, 64, 32) } }
        .padding(Insets(top: 12, leading: 12, bottom: 12, trailing: 12))
    } else {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          block(34, 34, 17)
          VStack(alignment: .leading, spacing: 6) { block(120, 10, 5); block(80, 8, 4) }
        }
        .padding(Insets(leading: 12))
        block(width, 264, 0)
        VStack(alignment: .leading, spacing: 8) {
          block(width * 0.6, 10, 5); block(width * 0.8, 10, 5); block(width * 0.4, 10, 5)
        }
        .padding(Insets(leading: 12))
      }
      .padding(Insets(top: 12, bottom: 20))
    }
  }

  private func block(_ w: Float, _ h: Float, _ r: Float) -> some View {
    RoundedRectangle(cornerRadius: r).fill(palette.skeleton)
      .frame(width: w, height: h)
      .overlay(alignment: .leading) {
        RoundedRectangle(cornerRadius: 0).fill(palette.shimmer)
          .frame(width: width * 0.7)
          .offset(x: sweep ? width : -width * 0.7)
      }
      .clipShape(.roundedRect(cornerRadius: r))
  }
}

/// «Липкая» капля pull-to-refresh (инвентарь п. 8–9): пилюля и капля, уходящая вниз за оттяжкой ленты; размытие и порог
/// альфы (решение 10). Лежит под лентой — стеклянная пилюля-вордмарк навбара над ней её преломляет. Идёт обновление —
/// капля качается повторяющимися keyframes (под Reduce Motion — стоит).
private struct RefreshBlob: View, Equatable {
  let pull: Float
  let refreshing: Bool
  let color: RGBA
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  nonisolated static func == (a: RefreshBlob, b: RefreshBlob) -> Bool {
    a.pull == b.pull && a.refreshing == b.refreshing && a.color == b.color
  }

  var body: some View {
    let drop = refreshing ? 24 : min(pull, FeedScreen.refreshTrigger * 1.35) * 0.8
    ZStack(alignment: .top) {
      Capsule().fill(color).frame(width: 76, height: 36)
      Circle().fill(color).frame(width: 24, height: 24)
        .offset(y: 8 + drop)
        .keyframeAnimator(trigger: refreshing, repeating: refreshing && !reduceMotion) {
          KeyframeTrack(.offsetY) {
            MoveKeyframe(0); CubicKeyframe(12, duration: 0.35); CubicKeyframe(0, duration: 0.35)
          }
        }
    }
    .frame(width: 110, height: 150, alignment: .top)
    .blur(radius: 5)
    .layerEffect(.alphaThreshold(margin: 15))
  }
}

// MARK: - Экран

/// Лента (решение 11 плана 21): навбар из стеклянных кнопок над `List` (сторис, посты, футер пагинации). Навбар
/// прячется при прокрутке вниз; pull-to-refresh — своя «липкая» капля по резинке List и фазе прокрутки; холодный старт —
/// скелетон 0.8 с, затем crossfade строк. Корневой ZStack — место оверлеев задачи 12 (зум, просмотр, шторка, меню).
struct FeedScreen: View {
  let hooks: FeedHooks
  @State private var posts = (0..<60).map(FeedPost.make)
  @State private var next = 60
  @State private var freshCount = 0
  @State private var library: FeedMedia.Library?
  @State private var videoURL: URL?
  @State private var loaded = false
  @State private var headerHidden = false
  /// Оттяжка ленты за верх, квантованная шагом 2.5 pt (32 шага до ×1.35 порога, как у лоадера Stratoapp): пересборка
  /// экрана — не на каждый кадр оттяжки.
  @State private var pull: Float = 0
  @State private var refreshing = false
  @State private var muted = true
  @State private var toast: String?
  @State private var toastTask: Task<Void, Never>?
  @State private var width: Float = 0
  @State private var scroller = ScrollController()
  @State private var book = FeedBook()
  @State private var players = FeedPlayers()
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Порог pull-to-refresh: minimumTouchTarget + spacing.md (инвентарь п. 8).
  static let refreshTrigger: Float = 60
  /// Сдвиг скрытого навбара: уезжает за верх экрана целиком.
  private static let hiddenOffset: Float = -160

  private var palette: FeedPalette { .of(colorScheme) }

  private enum Row { case skeleton(stories: Bool), stories, post(FeedPost), footer }
  private struct Item { let id: Int; let row: Row }

  /// Строки List: до загрузки — скелетон, потом сторис, посты и футер. Id футера — от числа постов (сентинел).
  private var items: [Item] {
    guard loaded else {
      return [Item(id: -2_000_000, row: .skeleton(stories: true))]
        + (1...3).map { Item(id: -2_000_000 - $0, row: .skeleton(stories: false)) }
    }
    var out = [Item(id: -1_000_000, row: .stories)]
    out.reserveCapacity(posts.count + 2)
    for p in posts { out.append(Item(id: p.id, row: .post(p))) }
    out.append(Item(id: 1_000_000 + posts.count, row: .footer))
    return out
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      ZStack { if pull > 0 || refreshing { RefreshBlob(pull: pull, refreshing: refreshing, color: palette.accent) } }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(Insets(top: 6))
      timeline
      RoundedRectangle(cornerRadius: 0).fill(palette.fade)
        .frame(height: 60)
        .ignoresSafeArea(.container, edges: .bottom)
        .allowsHitTesting(false)
      if let toast { toastView(toast) }
    }
    .background(palette.background)
    .foregroundColor(palette.text)
    .font(FeedFont.body)
    .onLinkTap { openLink($0) }
    .onGeometryChange(for: Float.self, of: { $0.size.x }) { width = $0 }
    .onAppear { appear() }
  }

  private var timeline: some View {
    List(items, id: \.id, estimatedRowHeight: 560) { item in row(item) }
      .scrollController(scroller)
      .scrollDisabled(!loaded)
      .onScrollGeometryChange(for: Float.self, of: { Float($0.contentOffset.y + $0.contentInsets.x) }) { old, new in
        scrolled(old, new)
      }
      .onScrollPhaseChange { old, new in phaseChanged(old, new) }
      .accessibilityIdentifier("feed.timeline")
      .ignoresSafeArea(.container, edges: .vertical)
      .safeAreaInset(edge: .top) { navBar }
  }

  /// Строка: переход — самый внешний модификатор (правило плана 9): crossfade скелетона и вставка свежих постов.
  @ViewBuilder private func row(_ item: Item) -> some View {
    switch item.row {
    case .skeleton(let stories):
      SkeletonRow(stories: stories, palette: palette, width: width).transition(.opacity)
    case .stories:
      StoryRail(stories: FeedPost.stories, library: library, palette: palette,
                onNewStory: { showToast("Новая история") })
        .transition(.opacity)
    case .post(let p):
      PostRow(post: p, palette: palette, width: width, library: library, videoURL: p.hasVideo ? videoURL : nil,
              muted: p.hasVideo ? muted : true, players: players, book: book,
              onLike: { like($0, $1) }, onSave: { save($0) }, onShare: { showToast("Ссылка скопирована") },
              onToggleMute: { toggleMute() })
        .transition(.opacity)
    case .footer:
      FeedFooter(palette: palette).onAppear { loadMore() }.transition(.opacity)
    }
  }

  /// Навбар (инвентарь п. 63): профиль, пилюля-вордмарк по центру (тап — к началу ленты), колокол с бейджем, «+».
  /// Прячется сдвигом за верх, под Reduce Motion — прозрачностью (инвентарь п. 7).
  private var navBar: some View {
    ZStack {
      HStack(spacing: 10) {
        glassButton("person.crop.circle", label: "Профиль", id: "feed.profile") { showToast("Профиль") }
        Spacer()
        bell
        glassButton("plus", label: "Создать пост", id: "feed.compose") { showToast("Новый пост") }
      }
      Text("Blink").font(FeedFont.wordmark)
        .padding(Insets(top: 4, leading: 20, bottom: 4, trailing: 20))
        .glassEffect()
        .onTapGesture { scroller.scrollTo(edge: .top, animated: true) }
        .accessibilityIdentifier("feed.wordmark")
    }
    .padding(Insets(top: 4, leading: 16, bottom: 8, trailing: 16))
    .offset(y: headerHidden && !reduceMotion ? FeedScreen.hiddenOffset : 0)
    .opacity(headerHidden && reduceMotion ? 0 : 1)
    .allowsHitTesting(!headerHidden)
    .accessibilityHidden(headerHidden)   // под Reduce Motion — прозрачен, но на месте: VoiceOver не должен его находить
  }

  private func glassButton(_ symbol: String, label: String, id: String,
                           action: @escaping @UIActor () -> Void) -> some View {
    ZStack { Image(systemName: symbol).font(Font(size: 19, weight: 500)) }
      .frame(width: 44, height: 44)
      .glassEffect()
      .onTapGesture { action() }
      .accessibilityLabel(label)
      .accessibilityIdentifier(id)
  }

  private var bell: some View {
    ZStack(alignment: .topTrailing) {
      ZStack { Image(systemName: "bell").font(Font(size: 19, weight: 500)) }
        .frame(width: 44, height: 44)
        .glassEffect()
      Text("3").foregroundColor(.white).font(Font.custom(FeedFont.family, size: 11, weight: 700))
        .padding(Insets(top: 1, leading: 5, bottom: 1, trailing: 5))
        .background(palette.like, cornerRadius: 8)
        .offset(x: 4, y: -2)
    }
    .onTapGesture { showToast("Уведомления") }
    .accessibilityLabel("Уведомления")
    .accessibilityValue("3 новых")
    .accessibilityIdentifier("feed.notifications")
  }

  private func toastView(_ text: String) -> some View {
    Text(text).fontWeight(600)
      .padding(Insets(top: 10, leading: 18, bottom: 10, trailing: 18))
      .glassEffect()
      .accessibilityIdentifier("feed.toast")
      .padding(Insets(bottom: 28))
      .transition(AnyTransition.move(edge: .bottom).combined(with: .opacity))
  }

  // MARK: Прокрутка

  /// y — смещение от верха ленты под навбаром (0 — у верха, < 0 — оттяжка). Оттяжка — в каплю; навбар — прогресс на
  /// 72 pt прокрутки вниз, прячется за половиной (инвентарь п. 7), у верха — показан. @State пишется только на смене.
  private func scrolled(_ old: Float, _ y: Float) {
    book.pull = max(0, -y)
    let q = min(FeedScreen.refreshTrigger * 1.35, (book.pull / 2.5).rounded() * 2.5)
    if q != pull { pull = q }
    book.headerProgress = y <= 1 ? 0 : min(1, max(0, book.headerProgress + (y - old) / 72))
    let hide = book.headerProgress > 0.5
    if hide != headerHidden { withAnimation(.easeInOut(duration: 0.25)) { headerHidden = hide } }
  }

  /// Палец отпустил ленту дальше порога — обновление (инвентарь п. 8: коммит на конце interacting).
  private func phaseChanged(_ old: ScrollPhase, _ new: ScrollPhase) {
    guard old == .interacting, new != .interacting, book.pull >= FeedScreen.refreshTrigger, !refreshing else { return }
    refreshing = true
    Task { @UIActor in
      try? await Task.sleep(for: .milliseconds(900))
      freshCount += 1
      // Лента у верха прижата к нему: вставка сверху видна, соседи съезжают FLIP'ом, новая строка проявляется.
      withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { posts.insert(FeedPost.fresh(freshCount), at: 0) }
      refreshing = false
    }
  }

  /// Следующая страница: +20 постов за 0.6 с (сеть — имитация).
  private func loadMore() {
    guard !book.loadingMore else { return }
    book.loadingMore = true
    Task { @UIActor in
      try? await Task.sleep(for: .milliseconds(600))
      posts += (next..<next + 20).map(FeedPost.make)
      next += 20
      book.loadingMore = false
    }
  }

  // MARK: Действия

  private func like(_ id: Int, _ doubleTap: Bool) {
    guard let i = posts.firstIndex(where: { $0.id == id }), !(doubleTap && posts[i].liked) else { return }
    posts[i].liked.toggle()
    posts[i].likes += posts[i].liked ? 1 : -1
  }

  private func save(_ id: Int) {
    guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
    posts[i].saved.toggle()
  }

  private func toggleMute() {
    muted.toggle()
    players.setMuted(muted)
  }

  /// Упоминание `feed://user/<ник>` — тост «@ник» (инвентарь п. 52: тап перехватывается, не системный переход).
  private func openLink(_ url: String) {
    let raw = url.removingPercentEncoding ?? url
    showToast(raw.hasPrefix("feed://user/") ? "@" + raw.dropFirst("feed://user/".count) : raw)
  }

  /// Тост снизу на 2.5 с (инвентарь п. 59), новый — перезапускает таймер.
  private func showToast(_ text: String) {
    toastTask?.cancel()
    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { toast = text }
    toastTask = Task { @UIActor in
      try? await Task.sleep(for: .seconds(2.5))
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.25)) { toast = nil }
    }
  }

  /// Медиа генерируются в фоне (`FeedMedia`, `DemoMedia`), скелетон держится 0.8 с и уходит crossfade'ом строк.
  /// Повторный onAppear (смена сцен демо) ничего не перезапускает.
  private func appear() {
    let players = players
    hooks.stop = { players.pauseAll() }
    guard !loaded else { return }
    Task { @UIActor in library = await FeedMedia.shared.load() }
    Task { @UIActor in videoURL = await DemoMedia.shared.video() }
    Task { @UIActor in
      try? await Task.sleep(for: .milliseconds(800))
      withAnimation(.easeInOut(duration: 0.3)) { loaded = true }
    }
  }
}

/// Сцена статична: commit'ы — от прокрутки, касаний, загрузок и таймеров экрана.
@UIActor final class FeedDemo {
  nonisolated let scene: Scene
  private let hooks = FeedHooks()
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.06, g: 0.06, b: 0.07))
  }

  func start() {
    guard !started else { return }
    started = true
    scene.setContent(FeedScreen(hooks: hooks))
  }

  /// Видео не играют за чужой сценой.
  func stop() { hooks.stop?() }
}
