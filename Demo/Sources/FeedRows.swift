import Foundation
import AVFoundation
import Blink

// Строки демо-ленты (задачи 11–12 плана 21): сторис, пост, футер, скелетон, капля pull-to-refresh и медиа поста, общее
// с оверлеями (`FeedOverlays.swift`). Экран и состояние — `FeedDemo.swift`.

/// Аватар: картинка 4:3 `scaledToFill` в круге (решение 2), до готовности файлов — серый круг.
struct FeedAvatar: View, Equatable {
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

/// Медиа поста по виду — одно у строки и оверлеев (зум, hero, просмотр): фото `scaledToFill` (решение 2), GIF (под
/// Reduce Motion — первый кадр, инвентарь п. 35), видео — слой плеера поста: оверлей берёт тот же плеер, и его слой
/// рисует кадр сразу (решение 5 плана 21). Проявление после декода (решение 4) — только в строке: в оверлее картинка
/// уже готова. До готовности файлов — плашка.
struct FeedMediaView: View, Equatable {
  let kind: FeedMediaKind
  let library: FeedMedia.Library?
  let player: AVPlayer?
  let placeholder: RGBA
  var fades = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  nonisolated static func == (a: FeedMediaView, b: FeedMediaView) -> Bool {
    a.kind == b.kind && a.library == b.library && a.player === b.player && a.placeholder == b.placeholder
      && a.fades == b.fades
  }

  var body: some View {
    let fade: Double = fades ? 0.2 : 0
    switch kind {
    case .photo(let i):
      if let url = library?.photo(i) {
        Image(url: url).scaledToFill().fadeIn(duration: fade)
      } else {
        Rectangle(fill: placeholder)
      }
    case .gif:
      if let url = library?.gif {
        if reduceMotion {
          Image(url: url).scaledToFill().fadeIn(duration: fade)
        } else {
          AnimatedImage(.file(url)).scaledToFill().fadeIn(duration: fade)
        }
      } else {
        Rectangle(fill: placeholder)
      }
    case .video:
      if let player { VideoLayer(player: player) } else { Rectangle(fill: placeholder) }
    }
  }
}

/// Кольцо сторис сегментами (инвентарь п. 42, 68): по сегменту на историю, непросмотренные — диагональным градиентом
/// (`.stroke(LinearGradient)`), просмотренные — серые, под Differentiate Without Color — пунктиром `[w, 2w]`
/// (`StrokeStyle(dash:)`, решение 9). Начало — сверху (поворот −90°).
struct StoryRing: View, Equatable {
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

/// Своя сторис с кольцом загрузки (инвентарь п. 43, 66–67): прогресс шагами по 4 % за 0.25 с, между шагами — линейно;
/// дошёл — обычное кольцо. Загрузка идёт при появлении, тап (и действие VoiceOver «Новая история») публикует новую —
/// загрузка с нуля. Для VoiceOver кольцо — значение «N %» (у Stratoapp — `ProgressView` через
/// `accessibilityRepresentation`; здесь значение того же элемента, представление отложено планом).
/// ponytail: прогресс — @State строки: строка сторис, ушедшая из окна List, начинает загрузку заново; апгрейд — модель
/// загрузки вне строки, как у Stratoapp.
struct OwnStory: View, Equatable {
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
    .onTapGesture { newStory() }
    .accessibilityValue(progress < 1 ? "\(Int((progress * 100).rounded())) %" : "опубликована")
    .accessibilityAction(named: "Новая история") { newStory() }
    .accessibilityIdentifier("feed.story.mine")
    .onAppear { startUpload() }
    .onDisappear { upload?.cancel(); upload = nil }
  }

  /// Новая история: загрузка с нуля (идущая — отменяется: её сменяет новая).
  private func newStory() {
    upload?.cancel()
    upload = nil
    progress = 0
    startUpload()
  }

  private func startUpload() {
    guard upload == nil, progress < 1 else { return }
    upload = Task { @UIActor in
      while progress < 1, !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        withAnimation(.linear(duration: 0.25)) { progress = min(1, progress + 0.04) }
      }
      if !Task.isCancelled { upload = nil }
    }
  }
}

struct StoryCell: View, Equatable {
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
struct StoryRail: View, Equatable {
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

  var body: some View {
    rail.overlay(alignment: .topLeading) { if pull > 1 { blob } }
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
struct HeartBurst: View, Equatable {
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

/// Видео поста в строке: автоплей по видимости (`.onScrollVisibilityChange`, решение 7) — больше половины рамки в
/// видимой части ближайшего скролла (у страницы карусели — самой карусели, под лентой и экраном): играет только текущая
/// страница. Строка ушла из окна List — плеер отпускается (если пост не открыт в оверлее, `FeedPlayers.hold`).
private struct VideoTile: View, Equatable {
  let post: Int
  let player: AVPlayer
  let players: FeedPlayers
  nonisolated static func == (a: VideoTile, b: VideoTile) -> Bool { a.post == b.post && a.player === b.player }
  var body: some View {
    let players = players, post = post
    VideoLayer(player: player)
      .onScrollVisibilityChange(threshold: 0.5) { players.setVisible(post, $0) }
      .onAppear { players.rowAppeared(post) }
      .onDisappear { players.release(post) }
  }
}

/// Точки карусели окном по 5 (инвентарь п. 23): окно едет за страницей, крайние точки окна, за которыми есть ещё, —
/// вполовину.
struct PageDots: View, Equatable {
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

/// Обработчики строки поста — от экрана, одни на все строки (в `==` строки не входят).
struct FeedPostActions {
  let like: @UIActor (_ id: Int, _ doubleTap: Bool) -> Void
  let save: @UIActor (Int) -> Void
  let share: @UIActor (Int) -> Void
  let toggleMute: @UIActor () -> Void
  /// Тап по странице k медиа — hero-полёт в просмотр (задача 12).
  let open: @UIActor (_ id: Int, _ page: Int) -> Void
  /// Щипок по странице k — зум в корневом оверлее; конец — возврат.
  let zoom: @UIActor (_ id: Int, _ page: Int, PinchValue) -> Void
  let zoomEnded: @UIActor (Int) -> Void
  let comments: @UIActor (Int) -> Void
  let menu: @UIActor (Int) -> Void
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
  /// Страница, поднятая в оверлей (зум, hero, просмотр), — прозрачна, но остаётся в дереве: слой видео строки живёт,
  /// пока оверлей показывает тот же плеер (передача кадра — между живущими одновременно `VideoLayer`, задача 5). У
  /// остальных постов nil.
  let hiddenPage: Int?
  let players: FeedPlayers
  let book: FeedBook
  let on: FeedPostActions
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
      && a.videoURL == b.videoURL && a.muted == b.muted && a.hiddenPage == b.hiddenPage && a.players === b.players
      && a.book === b.book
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
  /// (решение 2), адрес, ⋯ — меню у кнопки (её рамка — в `FeedBook.menuFrames`).
  private var header: some View {
    let author = FeedPost.authors[post.author]
    let id = post.id, book = book, on = on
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
        .onGeometryChange(for: Rect.self, of: { $0.frame }) { book.menuFrames[id] = $0 }
        .onTapGesture { on.menu(id) }
        .accessibilityLabel("Действия с публикацией")
        .accessibilityIdentifier("feed.post.\(post.id).menu")
    }
    .padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 2))
    .frame(height: 56)
    .accessibilityIdentifier("feed.post.\(post.id).header")
  }

  /// Медиа по соотношению поста (`.aspectRatio`, решение 2) на всю ширину: одно или карусель; поверх — сердце, счётчик
  /// «N / M» и кнопка звука (соседи страниц, не их части: у каждого свой элемент VoiceOver). Рамка — в
  /// `FeedBook.mediaFrames`: по ней зум и hero поднимают страницу в оверлей.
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
    .onDisappear { book.mediaFrames.removeValue(forKey: id) }
  }

  /// Страница медиа: тап — просмотр (одиночный ждёт провала двойного), двойной тап — лайк и сердце, щипок — зум;
  /// подпись и id — цель Maestro и VoiceOver (активация VoiceOver — тот же тап: просмотр).
  private func page(_ k: Int) -> some View {
    let many = post.media.count > 1
    let id = post.id, on = on
    return mediaContent(k)
      .opacity(hiddenPage == k ? 0 : 1)
      .onTapGesture(count: 2) { doubleTap() }
      .onTapGesture { on.open(id, k) }
      .onPinch(changed: { on.zoom(id, k, $0) }, ended: { _ in on.zoomEnded(id) })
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

  /// Видео — тот же плеер поста при любой пересборке, с автоплеем по видимости; остальное — `FeedMediaView`.
  @ViewBuilder private func mediaContent(_ k: Int) -> some View {
    if post.media[k] == .video, let videoURL {
      VideoTile(post: post.id, player: players.player(for: post.id, url: videoURL), players: players)
    } else {
      FeedMediaView(kind: post.media[k], library: library, player: nil, placeholder: palette.skeleton, fades: true)
    }
  }

  /// Карусель (инвентарь п. 20–21): пейджинг, резинка только по размеру; страница — по смещению, в `FeedBook` и в
  /// точки/счётчик; вернувшаяся в окно строка встаёт на свою страницу в `.onAppear`. Контроллер — в `FeedBook`:
  /// просмотр поста, закрываясь на другой странице, листает строку на неё.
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
    .onDisappear { forgetCarousel() }
  }

  private func pageChanged(_ raw: Int) {
    let p = min(max(raw, 0), post.media.count - 1)
    book.pages[post.id] = p
    if p != page { withAnimation(.easeInOut(duration: 0.2)) { page = p } }
  }

  /// Строка ушла из окна List: контроллер её карусели больше не нужен (страница — в `pages`). Только свой: запись могла
  /// уже поставить новая строка того же поста.
  private func forgetCarousel() {
    if book.carousels[post.id] === carousel { book.carousels[post.id] = nil }
  }

  private func restorePage() {
    book.carousels[post.id] = carousel
    guard let p = book.pages[post.id], p > 0 else { return }
    page = p
    carousel.scrollTo(x: Double(Float(p) * width))
  }

  /// «N / M» на стекле 32 pt (инвентарь п. 24). Текст — подпись элемента: Maestro ищет «2 / 4».
  private var counter: some View {
    Text("\(page + 1) / \(post.media.count)").foregroundColor(.white).font(FeedFont.small)
      .padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 12))
      .frame(height: 32)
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
    .onTapGesture { on.toggleMute() }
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
    on.like(post.id, true)
  }

  /// Действия (инвентарь п. 118): символы-шаблоны (решение 3) 24 pt в касании 44, лайк — красным; у каждой кнопки своя
  /// подпись (у `Image(systemName:)` её нет). Точки карусели — по центру ряда.
  private var actions: some View {
    let id = post.id, on = on
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 0) {
        icon(post.liked ? "heart.fill" : "heart", tint: post.liked ? palette.like : palette.text)
          .onTapGesture { on.like(id, false) }
          .accessibilityLabel(post.liked ? "Убрать лайк" : "Лайк")
          .accessibilityIdentifier("feed.post.\(id).like")
        icon("bubble.right", tint: palette.text)
          .onTapGesture { on.comments(id) }
          .accessibilityLabel("Комментарии")
          .accessibilityIdentifier("feed.post.\(id).comments")
        icon("paperplane", tint: palette.text)
          .onTapGesture { on.share(id) }
          .accessibilityLabel("Поделиться")
          .accessibilityIdentifier("feed.post.\(id).share")
        Spacer()
        icon(post.saved ? "bookmark.fill" : "bookmark", tint: palette.text)
          .onTapGesture { on.save(id) }
          .accessibilityLabel(post.saved ? "Убрать из сохранённого" : "Сохранить")
          .accessibilityIdentifier("feed.post.\(id).save")
      }
      .padding(Insets(top: 4, leading: 4, bottom: 0, trailing: 4))
      .overlay {
        if post.media.count > 1 {
          PageDots(count: post.media.count, page: page, active: palette.accent, inactive: palette.skeleton)
        }
      }
      Text("нравится \(FeedPost.format(post.likes))").fontWeight(600)
        .padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 12))
        .accessibilityIdentifier("feed.post.\(id).likes")
    }
  }

  private func icon(_ name: String, tint: RGBA) -> some View {
    Image(systemName: name).font(Font(size: 22, weight: 400)).foregroundColor(tint).frame(width: 44, height: 44)
  }

  /// Описание (инвентарь п. 53): две строки; «ещё» — по `onTruncationChange` (решение 7), пока свёрнуто; раскрытие —
  /// смена `lineLimit` под пружиной: FLIP листа (решение 8) плавно сдвигает всё ниже, в строке и в List. Касание
  /// «ещё» — не меньше 44 pt при прежнем месте в раскладке: рамка 44 pt, отрицательный отступ возвращает по 6 pt сверху
  /// и снизу (как компенсирующий padding Stratoapp, `FeedPostRows.swift:275-281`).
  private var description: some View {
    VStack(alignment: .leading, spacing: 0) {
      FeedPost.caption(post, accent: palette.accent)
        .lineLimit(expanded ? 0 : 2)
        .onTruncationChange { t in if !expanded { truncated = t } }
        .accessibilityIdentifier("feed.post.\(post.id).description")
      if expanded || truncated {
        Text(expanded ? "свернуть" : "ещё").foregroundColor(palette.secondary)
          .padding(Insets(trailing: 24))
          .frame(minHeight: 44, alignment: .leading)
          .onTapGesture { toggleExpanded() }
          .accessibilityIdentifier("feed.post.\(post.id).more")
          .padding(Insets(top: -6, bottom: -6))
      }
    }
    .padding(Insets(top: 6, leading: 12, bottom: 0, trailing: 12))
  }

  private func toggleExpanded() {
    withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) { expanded.toggle() }
  }

  /// Метаданные (инвентарь п. 120): «Посмотреть комментарии (N)» — шторка комментариев, и относительная дата.
  private var metadata: some View {
    let id = post.id, on = on
    return VStack(alignment: .leading, spacing: 4) {
      Text("Посмотреть комментарии (\(FeedPost.format(post.comments)))").foregroundColor(palette.secondary)
        .onTapGesture { on.comments(id) }
        .accessibilityIdentifier("feed.post.\(id).viewComments")
      Text(post.date).foregroundColor(palette.secondary).font(FeedFont.caption)
    }
    .padding(Insets(top: 6, leading: 12, bottom: 0, trailing: 12))
    .accessibilityIdentifier("feed.post.\(id).metadata")
  }
}

/// Футер-спиннер пагинации (инвентарь п. 3): дуга, вращаемая повторяющимися keyframes; `.onAppear` строки —
/// сентинел следующей страницы (id строки — от числа постов: после догрузки это новая строка и новый onAppear).
struct FeedFooter: View, Equatable {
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
struct SkeletonRow: View, Equatable {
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
struct RefreshBlob: View, Equatable {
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
