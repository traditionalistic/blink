import Foundation
import AVFoundation
import Blink

// Оверлеи демо-ленты (задача 12 плана 21): зум щипком, hero-полёт и просмотр поста, шторка комментариев, меню ⋯. Все
// лежат в корневом `ZStack` экрана (`FeedScreen.overlays`) и позиционируются в его координатах: рамки строк
// (`FeedBook.mediaFrames`, `menuFrames` — `.onGeometryChange`, координаты сцены) минус начало корня.

/// Сеанс зума (инвентарь п. 25–27): страница поднята из строки в корневой оверлей по своей рамке; масштаб — от щипка в
/// пределах [1, 4] вокруг точки, где он начался, смещение — за центром касаний. Меняется только на начале и конце
/// сеанса (@State экрана); масштаб и сдвиг каждого кадра — в `FeedZoomDriver`.
struct FeedZoom: Equatable {
  let session: Int
  let post: Int
  let page: Int
  let kind: FeedMediaKind
  /// Рамка страницы в координатах корня экрана на начало щипка.
  let frame: Rect
  let anchor: UnitPoint
  let start: SIMD2<Float>

  static let maxScale: Float = 4
  static let maxDim: Float = 0.8
}

/// Масштаб и сдвиг идущего зума. Кадры щипка пишут их сюда (класс вне @State, как `FeedBook`), а `apply` переносит их
/// в @State самого оверлея: кадр пересобирает только оверлей, не экран с его `List`. Возврат — та же запись внутри
/// `withAnimation`: анимируется @State оверлея, и completion транзакции ждёт его.
@UIActor final class FeedZoomDriver {
  private(set) var scale: Float = 1
  private(set) var shift: SIMD2<Float> = .zero
  /// Щипок отпущен, идёт возврат: новый щипок начинает новый сеанс.
  var ending = false
  /// Запись в @State оверлея: ставит его `.onAppear`, снимает `.onDisappear`.
  var apply: (@UIActor (Float, SIMD2<Float>) -> Void)?
  nonisolated init() {}

  func begin() {
    scale = 1
    shift = .zero
    ending = false
  }

  func update(scale s: Float, shift d: SIMD2<Float>) {
    scale = s
    shift = d
    apply?(s, d)
  }
}

/// Зум (инвентарь п. 26): затемнение до 0.8 растёт с масштабом (полное — к ×2), копия страницы — тот же источник
/// (видео — тот же плеер, решение 5 плана 21), а сама страница в строке прозрачна (`PostRow.hiddenPage`). Касаний и
/// VoiceOver не берёт — щипок ведёт цель в строке.
struct FeedZoomOverlay: View, Equatable {
  let zoom: FeedZoom
  let media: FeedMediaView
  let driver: FeedZoomDriver
  @State private var scale: Float = 1
  @State private var shift: SIMD2<Float> = .zero

  nonisolated static func == (a: FeedZoomOverlay, b: FeedZoomOverlay) -> Bool {
    a.zoom == b.zoom && a.media == b.media && a.driver === b.driver
  }

  var body: some View {
    let f = zoom.frame
    ZStack(alignment: .topLeading) {
      Rectangle(fill: .black).opacity(min(1, max(0, scale - 1)) * FeedZoom.maxDim).ignoresSafeArea()
      media.frame(width: f.width, height: f.height)
        .scaleEffect(scale, anchor: zoom.anchor)
        .offset(x: f.x + shift.x, y: f.y + shift.y)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onAppear {
      scale = driver.scale
      shift = driver.shift
      driver.apply = { s, d in
        scale = s
        shift = d
      }
    }
    .onDisappear { driver.apply = nil }
  }
}

/// Поза копии hero: сдвиг от места в просмотре, масштаб вокруг центра, затемнение фона.
struct FeedPose: Equatable {
  var offset: SIMD2<Float> = .zero
  var scale: Float = 1
  var dim: Float = 1
}

/// Hero-полёт (инвентарь п. 16): копия страницы разложена по рамке медиа в просмотре и летит из позы `from` в `to` —
/// туда (из рамки в ленте) и обратно (из позы жеста закрытия в рамку в ленте).
struct FeedHero: Equatable {
  let session: Int
  let post: Int
  let page: Int
  let kind: FeedMediaKind
  /// Рамка медиа в просмотре, координаты корня.
  let rect: Rect
  let from: FeedPose
  let to: FeedPose
  let opening: Bool
  var arrived = false
  var pose: FeedPose { arrived ? to : from }
}

/// Копия hero над затемнением. Первая публикация — в позе `from` (совпадает с источником), `.onAppear` запускает полёт:
/// анимации нужна нода, уже нарисованная в старой позе. Затемнение — заслон: пока летит, лента под ним не листается.
struct FeedHeroOverlay: View, Equatable {
  let hero: FeedHero
  let media: FeedMediaView
  let onAppear: @UIActor () -> Void

  nonisolated static func == (a: FeedHeroOverlay, b: FeedHeroOverlay) -> Bool { a.hero == b.hero && a.media == b.media }

  var body: some View {
    let p = hero.pose, r = hero.rect
    ZStack(alignment: .topLeading) {
      Rectangle(fill: .black).opacity(p.dim).contentShape().ignoresSafeArea()
      media.frame(width: r.width, height: r.height)
        .scaleEffect(p.scale)
        .offset(x: r.x + p.offset.x, y: r.y + p.offset.y)
    }
    .accessibilityHidden(true)
    .onAppear { onAppear() }
  }
}

/// Просмотр поста (инвентарь п. 16–18): чёрный фон, медиа по центру (карусель — пейджинг), закрыть, счётчик, описание.
/// Закрытие — как `FeedDismissPanGesture` Stratoapp: только вправо, горизонтальный `.onDrag` всего просмотра, сдвиг —
/// `max(0, x) · 0.55` (медиа едет и сжимается до 0.9 за 420 pt, фон светлеет); коммит — 28 % ширины (и прогноз броска
/// `predictedEndTranslation` правее нуля: бросок назад отменяет) или скорость вправо 800 pt/с. Карусель отдаёт жесту
/// закрытия только начальный край (`.scrollEdgeHandoff(.leading)`, задача 6): с первой страницы вправо её pan не
/// начинается, как у `FeedDismissPanArbitration`; с последней влево — обычная резинка карусели.
struct FeedViewer: View, Equatable {
  let post: FeedPost
  let startPage: Int
  /// Рамка медиа, координаты корня; ширина корня — доля коммита.
  let rect: Rect
  let width: Float
  let active: Bool
  let library: FeedMedia.Library?
  let player: AVPlayer?
  let palette: FeedPalette
  /// Просмотр опубликован (hero можно снять — он уже закрыт просмотром на той же странице).
  let onShown: @UIActor () -> Void
  let onPage: @UIActor (Int) -> Void
  let onVideo: @UIActor (Bool) -> Void
  /// Закрыть: поза медиа на отпускании (для полёта обратно) и текущая страница.
  let onClose: @UIActor (_ pose: FeedPose, _ page: Int) -> Void
  @State private var dx: Float = 0
  @State private var selectedPage: Int?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let resistance: Float = 0.55
  static let commitFraction: Float = 0.28
  static let commitVelocity: Float = 800

  nonisolated static func == (a: FeedViewer, b: FeedViewer) -> Bool {
    a.post == b.post && a.startPage == b.startPage && a.rect == b.rect && a.width == b.width && a.active == b.active
      && a.library == b.library && a.player === b.player && a.palette == b.palette
  }

  private var progress: Float { min(1, dx / max(width, 1)) }
  private var scale: Float { 1 - 0.1 * min(1, dx / 420) }
  private var dim: Float { 1 - progress * 0.7 }
  private var page: Int { selectedPage ?? startPage }

  var body: some View {
    ZStack(alignment: .topLeading) {
      Rectangle(fill: .black).opacity(dim).contentShape().ignoresSafeArea()
      media
        .frame(width: rect.width, height: rect.height)
        .scaleEffect(scale)
        .offset(x: dx)
        .padding(Insets(top: rect.y, leading: rect.x))   // место — раскладкой: зеркало UIScrollView карусели там же
      chrome.opacity(1 - progress)
    }
    .onDrag(axis: .horizontal, changed: { v in dx = max(0, v.translation.x) * FeedViewer.resistance },
            ended: { ended($0) })
    .accessibilityHidden(!active)
    .accessibilityAction(.escape) { close() }
    .onScrollVisibilityChange(threshold: 0.98) { if $0 && active { onShown() } }
    .onChange(of: active && post.media[page] == .video, initial: true) { _, playing in onVideo(playing) }
  }

  @ViewBuilder private var media: some View {
    if post.media.count > 1 {
      PagedScrollView(ids: Array(post.media.indices), pageSize: rect.size,
                      selection: Binding(get: { page }, set: { value in
                        if let value { selectMediaPage(value) }
                      }),
                      edgeHandoff: .leading) { mediaPage($0) }
      .accessibilityIdentifier("feed.viewer.carousel")
    } else {
      mediaPage(0)
    }
  }

  private func selectMediaPage(_ page: Int) {
    guard post.media.indices.contains(page) else { return }
    selectedPage = page
    onPage(page)
  }

  private func mediaPage(_ k: Int) -> some View {
    let many = post.media.count > 1
    let kind = post.media[k]
    return FeedMediaView(kind: kind, library: library, player: kind == .video ? player : nil,
                         placeholder: palette.skeleton)
      .accessibilityLabel((kind == .video ? "Видео" : kind == .gif ? "GIF" : "Фото")
                          + (many ? " \(k + 1) из \(post.media.count)" : ""))
      .accessibilityIdentifier("feed.viewer.media.\(k)")
  }

  /// Закрыть (стекло 44 pt), «N / M» у карусели и описание снизу; при закрытии жестом гаснут.
  private var chrome: some View {
    VStack(alignment: .leading, spacing: 0) {
      ZStack {
        HStack(spacing: 0) {
          ZStack { Image(systemName: "xmark").font(Font(size: 17, weight: 600)) }
            .frame(width: 44, height: 44)
            .glassEffect()
            .onTapGesture { close() }
            .accessibilityLabel("Закрыть")
            .accessibilityIdentifier("feed.viewer.close")
          Spacer()
        }
        if post.media.count > 1 {
          Text("\(page + 1) / \(post.media.count)").font(FeedFont.small)
            .padding(Insets(top: 0, leading: 12, bottom: 0, trailing: 12))
            .frame(height: 32)
            .glassEffect()
            .accessibilityLabel("Страница медиа")
            .accessibilityValue("\(page + 1) / \(post.media.count)")
            .accessibilityAdjustableAction { direction in
              selectMediaPage(page + (direction == .increment ? 1 : -1))
            }
            .accessibilityIdentifier("feed.viewer.counter")
        }
      }
      Spacer()
      FeedPost.caption(post, accent: palette.accent).lineLimit(3)
        .accessibilityIdentifier("feed.viewer.caption.\(post.id)")
    }
    .padding(Insets(top: 8, leading: 16, bottom: 16, trailing: 16))
    .foregroundColor(.white)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func ended(_ v: DragValue) {
    let d = max(0, v.translation.x) * FeedViewer.resistance
    let far = d >= width * FeedViewer.commitFraction && v.predictedEndTranslation.x > 0
    let thrown = d > 0 && v.velocity.x >= FeedViewer.commitVelocity
    if !v.isCancelled && (far || thrown) {
      close()
    } else {
      withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.85)) { dx = 0 }
    }
  }

  private func close() { onClose(FeedPose(offset: SIMD2(dx, 0), scale: scale, dim: dim), page) }
}

/// Комментарий шторки: генерируется по посту.
struct FeedComment: Identifiable, Equatable, Sendable {
  let id: Int
  let author: Int
  let text: String
  let likes: Int
  let time: String

  private static let texts = [
    "Очень красиво!", "Где это снято?", "Какой свет", "@mark_design посмотри, это же наш маршрут", "Хочу туда же",
    "Лучший кадр недели", "Сколько шли до этой точки? Выглядит так, будто полдня в гору", "А какая камера?",
    "Невероятно", "Сохранила себе", "Жду продолжения", "Подписываюсь на каждое слово",
  ]

  /// 24 комментария поста (счётчик в метаданных — общий, в шторке — первые).
  static func make(for p: FeedPost) -> [FeedComment] {
    (0..<24).map { i in
      FeedComment(id: i, author: (p.id + i * 5) % FeedPost.authors.count, text: texts[(p.id + i) % texts.count],
                  likes: (i * 37 + p.id * 11) % 140, time: "\(i + 1) ч")
    }
  }
}

/// Строка комментария: аватар, имя и время, текст, лайки — один элемент VoiceOver. Своего `.onDrag` нет: отдача у края
/// учитывает только самую внутреннюю drag-цель под пальцем (задача 6) — цель в строке забрала бы у шторки жест у верха.
private struct CommentRow: View, Equatable {
  let comment: FeedComment
  let library: FeedMedia.Library?
  let palette: FeedPalette
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      FeedAvatar(url: library?.avatar(comment.author), size: 32, palette: palette)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(FeedPost.authors[comment.author].name).fontWeight(600).lineLimit(1).font(FeedFont.small)
            .layoutPriority(1)
          Text(comment.time).foregroundColor(palette.secondary).font(FeedFont.caption)
        }
        Text(comment.text)
      }
      .flexGrow(1)
      VStack(spacing: 2) {
        Image(systemName: "heart").font(Font(size: 13, weight: 400))
        Text(FeedPost.format(comment.likes)).font(FeedFont.caption)
      }
      .foregroundColor(palette.secondary)
    }
    .padding(Insets(top: 8, leading: 16, bottom: 8, trailing: 16))
    .accessibilityElement()
    .accessibilityIdentifier("feed.comment.\(comment.id)")
  }
}

/// `List` комментариев. Отдельная view — кадры жеста шторки её не пересобирают. Верх отдаёт жест шторке
/// (`.scrollEdgeHandoff(.top)`): у верха списка палец вниз тянет шторку, а не резинку; не у верха — листает список.
/// Нижняя вставка — часть шторки ниже экрана на детенте 0.5: последние комментарии доезжают до края экрана.
private struct CommentsList: View, Equatable {
  let comments: [FeedComment]
  let bottomInset: Float
  let library: FeedMedia.Library?
  let palette: FeedPalette
  var body: some View {
    List(comments, id: \.id, estimatedRowHeight: 64) { c in
      CommentRow(comment: c, library: library, palette: palette)
    }
    .scrollEdgeHandoff(.top)
    .accessibilityIdentifier("feed.comments.list")
    .safeAreaInset(edge: .bottom) { Rectangle(fill: .clear).frame(height: bottomInset) }
  }
}

/// Шторка комментариев (инвентарь п. 57): детенты 0.5 и 5/6 высоты экрана. Шторка разложена на 5/6 и сдвинута вниз
/// на скрытую часть (`offset` анимируется, высота — нет). Жест — вертикальный `.onDrag` всей шторки: у шапки — сразу,
/// над списком — у его верха (отдача края). Выше 5/6 — резинка 0.3; отпустил — ближайший к прогнозу броска
/// (`predictedEndTranslation`) детент, ближе к нулю — закрыть. Для VoiceOver — значение детента и действия
/// «Развернуть»/«Свернуть»/«Закрыть» на шапке.
struct FeedCommentsSheet: View, Equatable {
  let comments: [FeedComment]
  /// Высота корня экрана.
  let height: Float
  let library: FeedMedia.Library?
  let palette: FeedPalette
  let onClose: @UIActor () -> Void
  @State private var expanded = false
  @State private var drag: Float = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let half: Float = 0.5
  static let full: Float = 5.0 / 6

  nonisolated static func == (a: FeedCommentsSheet, b: FeedCommentsSheet) -> Bool {
    a.comments == b.comments && a.height == b.height && a.library == b.library
      && a.palette == b.palette
  }

  var body: some View {
    let full = height * FeedCommentsSheet.full
    let shown = height * (expanded ? FeedCommentsSheet.full : FeedCommentsSheet.half)
    VStack(spacing: 0) {
      header
      CommentsList(comments: comments, bottomInset: full - shown, library: library, palette: palette)
        .frame(maxHeight: .infinity)
    }
    .frame(height: full)
    .background(palette.background, cornerRadius: 16)
    // Шторка стоит на низу безопасной области: фон тянется под индикатор дома и закрывает нижние скругления.
    .background(alignment: .bottom) { Rectangle(fill: palette.background).frame(height: 80).offset(y: 60) }
    .offset(y: full - shown + drag)
    .onDrag(axis: .vertical, changed: { v in drag = resisted(v.translation.y, shown: shown, full: full) },
            ended: { settle($0, shown: shown, full: full) })
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { onClose() }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
  }

  private var header: some View {
    VStack(spacing: 8) {
      Capsule().fill(palette.secondary).frame(width: 36, height: 5).opacity(0.5)
      Text("Комментарии").fontWeight(700)
    }
    .padding(Insets(top: 8, bottom: 12))
    .frame(maxWidth: .infinity)
    .accessibilityElement()
    .accessibilityValue(expanded ? "развёрнута" : "наполовину")
    .accessibilityAction(named: expanded ? "Свернуть" : "Развернуть") { setExpanded(!expanded) }
    .accessibilityAction(named: "Закрыть") { onClose() }
    .accessibilityIdentifier("feed.comments.header")
  }

  private var animation: Animation {
    reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.86)
  }

  private func setExpanded(_ e: Bool) {
    withAnimation(animation) { expanded = e; drag = 0 }
  }

  /// Сдвиг вниз (+) — как палец; выше 5/6 — с сопротивлением 0.3.
  private func resisted(_ t: Float, shown: Float, full: Float) -> Float {
    let visible = shown - t
    return visible <= full ? t : shown - (full + (visible - full) * 0.3)
  }

  private func settle(_ v: DragValue, shown: Float, full: Float) {
    guard !v.isCancelled else { setExpanded(expanded); return }
    let end = shown - v.predictedEndTranslation.y
    var target: Float = 0
    for d in [height * FeedCommentsSheet.half, full] where abs(d - end) < abs(target - end) { target = d }
    if target == 0 { onClose() } else { setExpanded(target == full) }
  }
}

/// Меню ⋯ (инвентарь п. 56): рамка кнопки на момент тапа, координаты сцены.
struct FeedMenu: Equatable {
  let post: Int
  let anchor: Rect
}

/// Стеклянная карточка меню 220 pt (как `PublicationActionMenu` Stratoapp для чужой публикации: скачать, пожаловаться,
/// заблокировать). Модальна для VoiceOver, escape закрывает; закрывает и тап мимо (подложка — у экрана).
struct FeedMenuCard: View, Equatable {
  let palette: FeedPalette
  let onSelect: @UIActor (String) -> Void
  let onClose: @UIActor () -> Void

  static let width: Float = 220
  static let rowHeight: Float = 48
  static let items: [(id: String, title: String, symbol: String)] = [
    ("download", "Скачать", "arrow.down.to.line"), ("report", "Пожаловаться", "exclamationmark.bubble"),
    ("block", "Заблокировать", "hand.raised"),
  ]
  static var height: Float { rowHeight * Float(items.count) }

  nonisolated static func == (a: FeedMenuCard, b: FeedMenuCard) -> Bool { a.palette == b.palette }

  var body: some View {
    VStack(spacing: 0) {
      ForEach(0..<FeedMenuCard.items.count) { i in row(FeedMenuCard.items[i]) }
    }
    .frame(width: FeedMenuCard.width)
    .glassEffect(in: .roundedRect(cornerRadius: 18))
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { onClose() }
  }

  private func row(_ item: (id: String, title: String, symbol: String)) -> some View {
    let color = item.id == "block" ? palette.like : palette.text
    return HStack(spacing: 10) {
      Text(item.title)
      Spacer()
      Image(systemName: item.symbol).font(Font(size: 17, weight: 500))
    }
    .foregroundColor(color)
    .padding(Insets(leading: 16, trailing: 16))
    .frame(height: FeedMenuCard.rowHeight)
    .onTapGesture { onSelect(item.id) }
    .accessibilityElement()
    .accessibilityAddTraits(.button)
    .accessibilityIdentifier("feed.menu.\(item.id)")
  }
}
