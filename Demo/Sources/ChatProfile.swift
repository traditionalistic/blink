import Blink

/// Доводка шапки-героя профиля (решение 5 плана 19): скролл, отпущенный между «развёрнута» (верх контента под баром) и
/// «свёрнута» (вкладки у бара, `distance` ниже), доезжает до ближайшего из двух; за «свёрнута» — цель UIKit. Чистая
/// функция цели: main зовёт её синхронно в `scrollViewWillEndDragging`.
struct HeroSnap: ScrollTargetBehavior, Equatable {
  let distance: Double
  func updateTarget(_ target: inout ScrollTarget, context: ScrollTargetBehaviorContext) {
    let top = -context.contentInsets.x          // «развёрнута»: смещение UIScrollView у верха под верхним отступом
    let y = target.offset.y - top
    guard y > 0, y < distance else { return }
    target.offset.y = top + (y < distance / 2 ? 0 : distance)
  }
}

/// Профиль чата (решение 5 плана 19): оверлей во весь экран по тапу на заголовок шапки. `ScrollView` под баром с
/// крестиком: шапка-герой (аватар с кольцом сторис, имя), которую `HeroSnap` ставит «развёрнута»/«свёрнута»; вкладки —
/// `.stickyHeader()`, прилипают под баром, пока контент едет под ними. Вкладки — простой `HStack`, не горизонтальный
/// `ScrollView`: зеркало UIScrollView внутри липкого не прилипает (ponytail решения 3 плана 19). `.stickyHeader()` —
/// последний модификатор вкладок: модификаторы после него остались бы на обычном месте. Модальность — как у меню
/// (решение 5, 7 плана 18): `.isModal` и escape закрывает; id `profile` — у элементов оверлея без своего id.
struct ChatProfile: View, Equatable {
  let palette: ChatPalette
  var name = "Blink"
  var showsOwnBar = true
  let onClose: @UIActor () -> Void
  @State private var tab = 0

  nonisolated static func == (a: ChatProfile, b: ChatProfile) -> Bool {
    a.palette == b.palette && a.name == b.name && a.showsOwnBar == b.showsOwnBar
  }

  private static let heroHeight: Float = 240
  private static let tabs = [("Медиа", "profile-tab-media"), ("Файлы", "profile-tab-files"),
                             ("Ссылки", "profile-tab-links")]

  @ViewBuilder
  var body: some View {
    if showsOwnBar {
      profileContent
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { onClose() }
        .accessibilityIdentifier("profile")
    } else {
      profileContent.accessibilityAction(.escape) { onClose() }
    }
  }

  private var profileContent: some View {
    ZStack {
      Rectangle(fill: palette.background)
        .ignoresSafeArea()
        .accessibilityHidden(true)
      ScrollView {
        hero
        tabBar
        content
      }
      .scrollTargetBehavior(HeroSnap(distance: Double(ChatProfile.heroHeight)))
      .ignoresSafeArea(.container, edges: showsOwnBar ? .top : [])
      .safeAreaInset(edge: .top) { if showsOwnBar { bar } }
    }
    .foregroundColor(palette.text)
  }

  private var bar: some View {
    ZStack {
      Text("Профиль").font(.headline)
      HStack(spacing: 0) {
        Text("✕")
          .font(Font(size: 20, weight: 600))
          .frame(width: 44, height: 44)
          .onTapGesture { onClose() }
          .accessibilityLabel("Закрыть")
          .accessibilityIdentifier("profile-close")
        Spacer()
      }
    }
    .frame(maxWidth: .infinity)
    .padding(Insets(top: 0, leading: 8, bottom: 0, trailing: 8))
    .background(.bar)
    .contentShape()   // заслон: касания бара не уходят скроллу под ним (I3 плана 14)
  }

  /// Аватар — радиальный градиент (решение 4 плана 19) в кольце сторис с круглыми концами дуги.
  private var hero: some View {
    VStack(spacing: 10) {
      ZStack {
        Circle().fill(RadialGradient(colors: [RGBA(r: 0.55, g: 0.75, b: 1, a: 1), RGBA(r: 0.12, g: 0.3, b: 0.85, a: 1)],
                                     center: UnitPoint(x: 0.35, y: 0.3), endRadius: 70))
          .padding(8)
        Circle()
          .trim(from: 0.04, to: 0.96)
          .stroke(ChatScreen.storyRing, style: StrokeStyle(lineWidth: 4, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
      .frame(width: 112, height: 112)
      .accessibilityHidden(true)
      Text(name).font(.title2)
      Text("в сети").foregroundColor(palette.secondaryText)
    }
    .frame(maxWidth: .infinity)
    .frame(height: ChatProfile.heroHeight)
  }

  private var tabBar: some View {
    HStack(spacing: 0) {
      ForEach(0..<3) { i in
        Text(ChatProfile.tabs[i].0)
          .font(.subheadline)
          .foregroundColor(i == tab ? palette.accent : palette.secondaryText)
          .padding(Insets(top: 12, leading: 0, bottom: 12, trailing: 0))
          .frame(maxWidth: .infinity)
          .onTapGesture { tab = i }
          .accessibilityAddTraits(i == tab ? .selected : [])
          .accessibilityIdentifier(ChatProfile.tabs[i].1)
      }
    }
    .background(palette.background)   // непрозрачный: контент едет под прилипшими вкладками
    .stickyHeader()
  }

  @ViewBuilder private var content: some View {
    switch tab {
    case 0: ForEach(0..<12) { r in mediaRow(r) }
    case 1: ForEach(0..<30) { i in row("Файл \(i + 1).pdf", "\(120 + i * 37) КБ") }
    default: ForEach(0..<30) { i in row("blink.dev/demo/\(i + 1)", "Ссылка из чата") }
    }
  }

  /// Плитки медиа — радиальные градиенты восьми оттенков: таблица стопов дерева интернирует одинаковые (8 записей).
  private func mediaRow(_ r: Int) -> some View {
    HStack(spacing: 2) {
      ForEach(0..<3) { c in
        let hue = Float((r * 3 + c) % 8) / 8
        RoundedRectangle(cornerRadius: 2)
          .fill(RadialGradient(colors: [RGBA(r: 0.4 + 0.6 * hue, g: 0.8, b: 1 - 0.6 * hue, a: 1),
                                        RGBA(r: 0.1, g: 0.15 + 0.3 * hue, b: 0.35, a: 1)], endRadius: 90))
          .frame(height: 124)
          .frame(maxWidth: .infinity)
      }
    }
    .padding(Insets(top: 0, leading: 0, bottom: 2, trailing: 0))
  }

  private func row(_ title: String, _ subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
      Text(subtitle).font(.caption).foregroundColor(palette.secondaryText)
    }
    .padding(Insets(top: 10, leading: 16, bottom: 10, trailing: 16))
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
