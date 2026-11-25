import Foundation
import AVFoundation
import Blink

// Демо-лента (решение 11 плана 21, задачи 11–12): социальная лента по образцу Stratoapp
// (docs/superpowers/analysis/2026-09-29-stratoapp-feed-inventory.md) на API подпроекта 21. Здесь — модель, экран и его
// состояние; строки — `FeedRows.swift`, оверлеи (зум, hero и просмотр, шторка комментариев, меню ⋯) —
// `FeedOverlays.swift`.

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
  var viewerPages: [Int: Int] = [:]
  /// Рамка медиа поста в координатах сцены: откуда зум и hero поднимают страницу и куда hero возвращает её.
  var mediaFrames: [Int: Rect] = [:]
  /// Рамка ⋯ поста в координатах сцены — якорь меню.
  var menuFrames: [Int: Rect] = [:]
  /// Контроллер карусели строки, пока строка в окне List (снимается в `.onDisappear`, страница остаётся в `pages`):
  /// просмотр, закрытый на другой странице, листает на неё строку.
  var carousels: [Int: ScrollController] = [:]
  /// Номер сеанса оверлея (зум, hero): completion прежнего сеанса не снимает новый.
  var sessions = 0
  /// Масштаб и сдвиг идущего зума — вне @State экрана: кадр щипка пересобирает только оверлей.
  let zoom = FeedZoomDriver()
  /// Оттяжка ленты за верх, pt (точная, без квантования `FeedScreen.pull`).
  var pull: Float = 0
  /// Прогресс скрытия навбара 0…1 на 72 pt прокрутки (инвентарь п. 7).
  var headerProgress: Float = 0
  var loadingMore = false
  nonisolated init() {}
}

/// Плееры видео по посту (решение 5 плана 21: один плеер — одна запись `VideoRegistry`, сколько бы слоёв его ни
/// показывали — зум, hero и просмотр показывают тот же плеер). `AVQueuePlayer` + `AVPlayerLooper` — петля, как у чата.
/// Звук — один на всю ленту, по умолчанию выключен (инвентарь п. 29). Плеер живёт, пока пост в окне List: и на паузе
/// он держит декодер с его тредами — десятки плееров пролистанной ленты раздували процесс до сотни тредов CoreMedia.
/// Исключение — пост, открытый в оверлее (`hold`): его плеер показывает зум, hero или просмотр, и строка, ушедшая из
/// окна тем временем, его не отпускает — отпустит закрытие оверлея.
@UIActor final class FeedPlayers {
  private struct Entry { let player: AVQueuePlayer; let looper: AVPlayerLooper }
  private var entries: [Int: Entry] = [:]
  /// Посты, чьё видео сейчас видно (`onScrollVisibilityChange`): их возобновляет возврат на сцену.
  private var visible: Set<Int> = []
  /// Посты, чья строка с видео сейчас в окне List.
  private var rows: Set<Int> = []
  /// Пост, открытый в оверлее.
  private var held: Int?
  private var viewerActive = false
  private var viewerVideo: Int?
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

  /// Строка поста с видео вошла в окно List.
  func rowAppeared(_ post: Int) { rows.insert(post) }

  /// Строка ушла из окна List: плеер и декодер отпускаются (вернётся — заведётся новый, с начала ролика), если пост не
  /// открыт в оверлее.
  func release(_ post: Int) {
    rows.remove(post)
    visible.remove(post)
    if post != held { drop(post) }
  }

  /// Пост открыт в оверлее (nil — закрыт). Закрытый, чья строка уже ушла из окна, отпускается.
  func hold(_ post: Int?) {
    let old = held
    held = post
    if let old, old != post, !rows.contains(old) { drop(old) }
  }

  private func drop(_ post: Int) {
    guard let e = entries.removeValue(forKey: post) else { return }
    e.looper.disableLooping()
    e.player.pause()
  }

  func setMuted(_ m: Bool) {
    muted = m
    for e in entries.values { e.player.isMuted = m }
  }

  /// Автоплей: видно больше половины — играет, иначе пауза.
  func setVisible(_ post: Int, _ v: Bool) {
    if v { visible.insert(post) }
    else { visible.remove(post) }
    updatePlayback(post)
  }

  func setViewerActive(_ active: Bool) {
    viewerActive = active
    if !active { viewerVideo = nil }
    resume()
  }

  func setViewerVideo(_ post: Int, playing: Bool) {
    let previous = viewerVideo
    if playing { viewerVideo = post }
    else if viewerVideo == post { viewerVideo = nil }
    if let previous, previous != post { updatePlayback(previous) }
    updatePlayback(post)
  }

  private func updatePlayback(_ post: Int) {
    if viewerActive ? viewerVideo == post : visible.contains(post) { entries[post]?.player.play() }
    else { entries[post]?.player.pause() }
  }

  func pauseAll() { for e in entries.values { e.player.pause() } }

  /// Возврат на сцену: видимые снова играют (их видимость за время паузы не менялась — нового вызова не будет).
  func resume() { for p in entries.keys { updatePlayback(p) } }
}

/// Крючки сцены для `FeedDemo.start()`/`stop()`: `.onAppear`/`.onDisappear` при смене сцены демо не приходят (как
/// `ChatFeed`).
@UIActor final class FeedHooks {
  var start: (@UIActor () -> Void)?
  var stop: (@UIActor () -> Void)?
  nonisolated init() {}
}

// MARK: - Экран

/// Лента (решение 11 плана 21): навбар из стеклянных кнопок над `List` (сторис, посты, футер пагинации). Навбар
/// прячется при прокрутке вниз; pull-to-refresh — своя «липкая» капля по резинке List и фазе прокрутки; холодный старт —
/// скелетон 0.8 с, затем crossfade строк. Поверх ленты — оверлеи (`FeedOverlays.swift`): зум щипком, hero-полёт в
/// просмотр поста, шторка комментариев, меню ⋯; их рамки — в координатах корня (`root`).
struct FeedScreen: View {
  let hooks: FeedHooks
  let share: @MainActor @Sendable (String) -> Void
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
  /// Рамка корня в координатах сцены: оверлеи переводят в неё рамки строк.
  @State private var root = Rect.zero
  @State private var zoom: FeedZoom?
  @State private var hero: FeedHero?
  @State private var viewing: Viewing?
  @State private var sheet: [FeedComment]?
  @State private var menu: FeedMenu?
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
  /// Текущий пост и страница, скрытая в соответствующей строке ленты.
  private struct Viewing: Equatable { let post: Int; let page: Int }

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
      overlays
      if let toast { toastView(toast) }
    }
    .background(palette.background)
    .foregroundColor(palette.text)
    .font(FeedFont.body)
    .onLinkTap { openLink($0) }
    .onGeometryChange(for: Rect.self, of: { $0.frame }) { f in
      root = f
      width = f.size.x
    }
    .onAppear { appear() }
  }

  private var timeline: some View {
    let on = actions
    return List(items, id: \.id, estimatedRowHeight: 560) { item in row(item, on) }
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
  @ViewBuilder private func row(_ item: Item, _ on: FeedPostActions) -> some View {
    switch item.row {
    case .skeleton(let stories):
      SkeletonRow(stories: stories, palette: palette, width: width).transition(.opacity)
    case .stories:
      StoryRail(stories: FeedPost.stories, library: library, palette: palette,
                onNewStory: { showToast("Новая история") })
        .transition(.opacity)
    case .post(let p):
      PostRow(post: p, palette: palette, width: width, library: library, videoURL: p.hasVideo ? videoURL : nil,
              muted: p.hasVideo ? muted : true, hiddenPage: hiddenPage(p.id), players: players, book: book, on: on)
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
      // «Обновить» для VoiceOver (инвентарь п. 66): pull-to-refresh без жеста — к началу ленты и обновление.
      Text("Blink").font(FeedFont.wordmark)
        .padding(Insets(top: 4, leading: 20, bottom: 4, trailing: 20))
        .glassEffect()
        .onTapGesture { scroller.scrollTo(edge: .top, animated: true) }
        .accessibilityAction(named: "Обновить") {
          scroller.scrollTo(edge: .top, animated: true)
          refresh()
        }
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
    Button(action: action) {
      ZStack { Image(systemName: symbol).font(Font(size: 19, weight: 500)) }
        .frame(width: 44, height: 44)
        .glassEffect()
    }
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
    guard old == .interacting, new != .interacting, book.pull >= FeedScreen.refreshTrigger else { return }
    refresh()
  }

  /// Обновление (сеть — имитация 0.9 с): свежий пост сверху; VoiceOver слышит объявление.
  private func refresh() {
    guard !refreshing else { return }
    refreshing = true
    Task { @UIActor in
      try? await Task.sleep(for: .milliseconds(900))
      freshCount += 1
      // Лента у верха прижата к нему: вставка сверху видна, соседи съезжают FLIP'ом, новая строка проявляется.
      withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { posts.insert(FeedPost.fresh(freshCount), at: 0) }
      refreshing = false
      AccessibilityNotification.Announcement("Лента обновлена").post()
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

  // MARK: Оверлеи

  /// Оверлеи в координатах корня, снизу вверх: зум, просмотр, копия hero (над просмотром: снимается, когда он встал на
  /// страницу), шторка с затемнением, меню с ловушкой тапа мимо.
  private var overlays: some View {
    ZStack(alignment: .topLeading) {
      if let zoom { FeedZoomOverlay(zoom: zoom, media: overlayMedia(zoom.post, zoom.kind), driver: book.zoom) }
      if let viewing { viewer(viewing) }
      if let hero {
        FeedHeroOverlay(hero: hero, media: overlayMedia(hero.post, hero.kind)) { flyHero() }
      }
      if sheet != nil {
        Rectangle(fill: RGBA(r: 0, g: 0, b: 0, a: 0.35))
          .onTapGesture { closeComments() }
          .ignoresSafeArea()
          .accessibilityHidden(true)   // закрыть для VoiceOver — escape шторки или действие шапки
          .transition(.opacity)
      }
      if let sheet {
        FeedCommentsSheet(comments: sheet, height: root.height, library: library, palette: palette) { closeComments() }
          .transition(.move(edge: .bottom))
      }
      if menu != nil {
        Rectangle(fill: .clear).onTapGesture { closeMenu() }.ignoresSafeArea().accessibilityHidden(true)
      }
      if let menu { menuCard(menu) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func viewer(_ viewing: Viewing) -> some View {
    let selection = Binding<Int?>(get: { self.viewing?.post }, set: { id in
      if let id { selectViewerPost(id) }
    })
    return PagedScrollView(.vertical, ids: posts.map(\.id), pageSize: root.size, selection: selection) { id in
      if let post = post(id) {
        let active = id == viewing.post
        FeedViewer(post: post, startPage: book.viewerPages[id] ?? book.pages[id] ?? 0,
                   rect: viewerRect(post), width: root.width, active: active, library: library,
                   player: active && post.hasVideo ? player(id) : nil, palette: palette,
                   onShown: { if hero?.opening == true && hero?.post == id { hero = nil } },
                   onPage: { book.viewerPages[id] = $0 },
                   onVideo: { playing in
                     if !playing || self.viewing?.post == id { players.setViewerVideo(id, playing: playing) }
                   },
                   onClose: { pose, page in
                     if self.viewing?.post == id { closeViewer(pose, page) }
                   })
      }
    }
    .accessibilityIdentifier("feed.viewer.posts")
    .accessibilityAddTraits(.isModal)
  }

  private func selectViewerPost(_ id: Int) {
    guard viewing != nil, viewing?.post != id else { return }
    viewing = Viewing(post: id, page: book.pages[id] ?? 0)
    players.hold(id)
    if posts.suffix(3).contains(where: { $0.id == id }) { loadMore() }
  }

  private var actions: FeedPostActions {
    FeedPostActions(like: { like($0, $1) }, save: { save($0) }, share: { id in
      guard let post = post(id) else { return }
      let caption = post.caption
      Task { @MainActor in share(caption) }
    },
                    toggleMute: { toggleMute() }, open: { openPost($0, $1) }, zoom: { zoomChanged($0, $1, $2) },
                    zoomEnded: { zoomEnded($0) }, comments: { openComments($0) }, menu: { openMenu($0) })
  }

  /// Страница поднята в оверлей (зум, hero, просмотр) — в строке прозрачна.
  private func hiddenPage(_ id: Int) -> Int? {
    if let z = zoom, z.post == id { return z.page }
    if let h = hero, h.post == id { return h.page }
    if let v = viewing, v.post == id { return v.page }
    return nil
  }

  private func post(_ id: Int) -> FeedPost? { posts.first { $0.id == id } }

  private func player(_ id: Int) -> AVPlayer? { videoURL.map { players.player(for: id, url: $0) } }

  private func overlayMedia(_ id: Int, _ kind: FeedMediaKind) -> FeedMediaView {
    FeedMediaView(kind: kind, library: library, player: kind == .video ? player(id) : nil,
                  placeholder: palette.skeleton)
  }

  /// Рамка сцены → координаты корня.
  private func local(_ f: Rect) -> Rect { Rect(origin: f.origin - root.origin, size: f.size) }

  private var overlayAnimation: Animation {
    reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.86)
  }

  /// Щипок по странице (инвентарь п. 25): первый кадр поднимает её в оверлей по рамке медиа — тем же commit'ом она
  /// прозрачна в строке; дальше масштаб в [1, 4] вокруг точки начала и сдвиг за центром касаний. @State экрана
  /// меняется только на начале и конце сеанса: кадры щипка идут через `FeedZoomDriver` в @State самого оверлея.
  private func zoomChanged(_ id: Int, _ k: Int, _ v: PinchValue) {
    let driver = book.zoom
    if zoom == nil || driver.ending {
      guard hero == nil, viewing == nil, let p = post(id), let f = book.mediaFrames[id], !f.isEmpty else { return }
      book.sessions += 1
      let a = (v.center - f.origin) / f.size
      driver.begin()
      zoom = FeedZoom(session: book.sessions, post: id, page: k, kind: p.media[k], frame: local(f),
                      anchor: UnitPoint(x: min(max(a.x, 0), 1), y: min(max(a.y, 0), 1)), start: v.center)
      players.hold(id)
    }
    guard let z = zoom, z.post == id else { return }
    driver.update(scale: min(max(v.scale, 1), FeedZoom.maxScale), shift: v.center - z.start)
  }

  /// Отпустил — пружиной назад; страница возвращается в строку в completion (решение 8: по осадке, не по таймеру).
  private func zoomEnded(_ id: Int) {
    let driver = book.zoom
    guard let z = zoom, z.post == id, !driver.ending else { return }
    let session = z.session
    driver.ending = true
    withAnimation(overlayAnimation, completionCriteria: .removed) {
      driver.update(scale: 1, shift: .zero)
    } completion: {
      guard zoom?.session == session else { return }
      zoom = nil
      players.hold(nil)
    }
  }

  /// Медиа в просмотре — по центру корня, во всю ширину (выше корня — по высоте); соотношение — поста.
  private func viewerRect(_ p: FeedPost) -> Rect {
    let w = min(root.width, root.height / p.heightRatio), h = w * p.heightRatio
    return Rect(x: (root.width - w) / 2, y: (root.height - h) / 2, width: w, height: h)
  }

  /// Поза копии, разложенной по rect, в которой она совпадает с рамкой r: масштаб по ширине (соотношение одно), сдвиг
  /// центров.
  private func pose(of r: Rect, in rect: Rect) -> FeedPose {
    FeedPose(offset: (r.origin + r.size / 2) - (rect.origin + rect.size / 2), scale: r.width / max(rect.width, 1),
             dim: 0)
  }

  /// Тап по странице (инвентарь п. 16): hero-копия встаёт на место страницы, а та прозрачна в строке; полёт — с
  /// `.onAppear` копии (`flyHero`).
  private func openPost(_ id: Int, _ k: Int) {
    guard zoom == nil, hero == nil, viewing == nil, sheet == nil, menu == nil, let p = post(id),
          let f = book.mediaFrames[id], !f.isEmpty else { return }
    let rect = viewerRect(p)
    book.sessions += 1
    hero = FeedHero(session: book.sessions, post: id, page: k, kind: p.media[k], rect: rect,
                    from: pose(of: local(f), in: rect), to: FeedPose(), opening: true)
    players.hold(id)
  }

  /// Полёт копии из `from` в `to`. По его концу (completion, `.removed` — пружина осела): туда — открыть просмотр
  /// (копию снимет его `onShown`, когда карусель встанет на страницу), обратно — снять копию, страница вернётся в
  /// строку.
  private func flyHero() {
    guard let h = hero, !h.arrived else { return }
    let session = h.session
    withAnimation(overlayAnimation, completionCriteria: .removed) {
      hero?.arrived = true
    } completion: {
      guard let h = hero, h.session == session else { return }
      if h.opening {
        book.viewerPages[h.post] = h.page
        players.setViewerActive(true)
        viewing = Viewing(post: h.post, page: h.page)
      } else {
        hero = nil
        players.hold(nil)
      }
    }
  }

  /// Закрыть просмотр (жест, кнопка, escape): строка ленты листается на страницу просмотра, копия летит из позы
  /// отпускания в рамку медиа строки. Строки нет (рамки нет) — просмотр просто закрывается.
  private func closeViewer(_ from: FeedPose, _ page: Int) {
    guard let v = viewing, let p = post(v.post) else { return }
    viewing = nil
    book.viewerPages.removeAll(keepingCapacity: true)
    players.setViewerActive(false)
    if let f = book.mediaFrames[p.id], page != book.pages[p.id] ?? 0 {
      book.carousels[p.id]?.scrollTo(x: Double(Float(page) * f.width))
    }
    book.pages[p.id] = page
    guard let f = book.mediaFrames[p.id], f.intersects(root) else {
      scroller.scrollTo(id: p.id, anchor: .center)
      players.hold(nil)
      return
    }
    let rect = viewerRect(p)
    book.sessions += 1
    hero = FeedHero(session: book.sessions, post: p.id, page: page, kind: p.media[page], rect: rect, from: from,
                    to: pose(of: local(f), in: rect), opening: false)
  }

  private func openComments(_ id: Int) {
    guard sheet == nil, let p = post(id) else { return }
    withAnimation(overlayAnimation) { sheet = FeedComment.make(for: p) }
  }

  private func closeComments() { withAnimation(overlayAnimation) { sheet = nil } }

  /// Меню ⋯ (инвентарь п. 56): у кнопки по её рамке — под ней, если помещается, иначе над ней; правый край — у кнопки.
  private func openMenu(_ id: Int) {
    guard menu == nil, let f = book.menuFrames[id] else { return }
    withAnimation(overlayAnimation) { menu = FeedMenu(post: id, anchor: local(f)) }
  }

  private func closeMenu() { withAnimation(overlayAnimation) { menu = nil } }

  private func menuSelected(_ item: String) {
    closeMenu()
    showToast(["download": "Сохранено в фото", "report": "Жалоба отправлена", "block": "Автор скрыт из ленты"][item]
              ?? item)
  }

  /// Карточка встаёт раскладкой (отступом), а не `.offset`: масштаб перехода — вокруг угла у кнопки в рамке с отступом.
  private func menuCard(_ m: FeedMenu) -> some View {
    let h = FeedMenuCard.height
    let below = m.anchor.maxY + 4
    let fits = below + h <= root.height - 8
    let y = max(8, fits ? below : m.anchor.y - 4 - h)
    let x = max(8, m.anchor.maxX - 6 - FeedMenuCard.width)
    return FeedMenuCard(palette: palette, onSelect: { menuSelected($0) }, onClose: { closeMenu() })
      .padding(Insets(top: y, leading: x))
      .transition(AnyTransition.scale(scale: 0.85, anchor: UnitPoint(x: 1, y: fits ? y / (y + h) : 1))
        .combined(with: .opacity))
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
    hooks.start = { players.resume() }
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
  private let share: @MainActor @Sendable (String) -> Void
  private let hooks = FeedHooks()
  private var started = false

  nonisolated init(viewport: SIMD2<Float>, share: @escaping @MainActor @Sendable (String) -> Void) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.06, g: 0.06, b: 0.07))
    self.share = share
  }

  /// Первый вызов ставит экран; следующие (возврат на сцену) возобновляют видимые видео.
  func start() {
    guard !started else { hooks.start?(); return }
    started = true
    scene.setContent(FeedScreen(hooks: hooks, share: share))
  }

  /// Видео не играют за чужой сценой.
  func stop() { hooks.stop?() }
}
