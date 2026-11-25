import Foundation
import AVFoundation
import os

public enum HorizontalAlignment: Float, Sendable { case leading = 0, center = 0.5, trailing = 1 }
public enum VerticalAlignment: Float, Sendable { case top = 0, center = 0.5, bottom = 1 }

public struct Alignment: Equatable, Sendable {
  public var horizontal: HorizontalAlignment
  public var vertical: VerticalAlignment
  public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) { self.horizontal = horizontal; self.vertical = vertical }
  public static let center = Alignment(horizontal: .center, vertical: .center)
  public static let topLeading = Alignment(horizontal: .leading, vertical: .top)
  public static let top = Alignment(horizontal: .center, vertical: .top)
  public static let topTrailing = Alignment(horizontal: .trailing, vertical: .top)
  public static let leading = Alignment(horizontal: .leading, vertical: .center)
  public static let trailing = Alignment(horizontal: .trailing, vertical: .center)
  public static let bottomLeading = Alignment(horizontal: .leading, vertical: .bottom)
  public static let bottom = Alignment(horizontal: .center, vertical: .bottom)
  public static let bottomTrailing = Alignment(horizontal: .trailing, vertical: .bottom)
  var simd: SIMD2<Float> { SIMD2(horizontal.rawValue, vertical.rawValue) }
}

/// Заливка прямоугольника (нода .rect). Заполняет ограниченные constraints, сжимается при неограниченных (решение 8 плана 2).
public struct Rectangle: PrimitiveView, Equatable {
  public var paint: PaintProps
  public init() { self.init(fill: .clear) }
  public init(fill: RGBA, radii: SIMD4<Float> = .zero) { paint = PaintProps(fill: fill, radii: radii) }
  public init(fill: RGBA, radius: Float) { self.init(fill: fill, radii: SIMD4(repeating: radius)) }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.leaf(Self.self, kind: .rect, paint: view.paint)
  }
}

/// Вертикальный стек (нода .vstack): alignment — по cross-оси x.
public struct VStack<Content: View>: PrimitiveView {
  public var alignment: HorizontalAlignment
  public var spacing: Float
  public let content: Content
  public init(alignment: HorizontalAlignment = .center, spacing: Float = 0, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.spacing = spacing; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .vstack, layout: LayoutProps(alignment: SIMD2(view.alignment.rawValue, 0), spacing: view.spacing), content: view.content)
  }
}

/// Горизонтальный стек (нода .hstack): alignment — по cross-оси y.
public struct HStack<Content: View>: PrimitiveView {
  public var alignment: VerticalAlignment
  public var spacing: Float
  public let content: Content
  public init(alignment: VerticalAlignment = .center, spacing: Float = 0, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.spacing = spacing; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .hstack, layout: LayoutProps(alignment: SIMD2(0, view.alignment.rawValue), spacing: view.spacing), content: view.content)
  }
}

/// Наложение (нода .zstack): дети по alignment, размер — объединение детей.
public struct ZStack<Content: View>: PrimitiveView {
  public var alignment: Alignment
  public let content: Content
  public init(alignment: Alignment = .center, @ViewBuilder content: () -> Content) {
    self.alignment = alignment; self.content = content()
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.container(Self.self, kind: .zstack, layout: LayoutProps(alignment: view.alignment.simd), content: view.content)
  }
}

/// Растяжимый пробел в стеке (нода .spacer, flexGrow 1).
public struct Spacer: PrimitiveView, Equatable {
  public nonisolated init() {}
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.leaf(Self.self, kind: .spacer, layout: LayoutProps(flexGrow: 1))
  }
}

/// Текстовый лист (нода .text). Шрифт (разрешённый по Dynamic Type) — из окружения (.font); цвет — свой базовый
/// (`Text.foregroundColor`), иначе из окружения (`View.foregroundColor`); лимит строк — свой, без него — `.lineLimit`.
/// Спаны, выравнивание строк и межстрочный интервал — Task 3 плана 15 (решение 6): спаны — свои (склеены `+`/модификаторами),
/// выравнивание и интервал — из окружения (`.multilineTextAlignment`/`.lineSpacing`), хвост — свой (`.trailingReserve`).
/// Equatable: при пересборке родителя равные Text не трогают ноду (setText сравнивает props).
public struct Text: PrimitiveView, Equatable {
  // nonisolated: чистые данные значимого типа — `Text` строят и читают (`+`, модификаторы, тесты) вне @UIActor,
  // как и `init`/`lineLimit` ниже (были nonisolated уже до Task 3); без этого конформанс `View` (`@UIActor`) выводит
  // изоляцию на сами поля, и любое обращение к ним вне UIActor (в т.ч. `Text + Text` и тесты Task 3) не собирается.
  public nonisolated var string: String
  public nonisolated var maxLines: Int32 = 0
  /// Атрибуты по UTF-16 диапазонам: непересекающиеся, по возрастанию (инвариант поддерживают `+` и модификаторы).
  public nonisolated var spans: ContiguousArray<TextSpan> = []
  /// Место под хвост последней строки (решение 3 плана 15), points; `.trailingReserve(width:height:relativeTo:)`.
  public nonisolated var reserve: SIMD2<Float> = .zero
  /// Стиль, за которым `reserve` масштабируется Dynamic Type (решение I3 финальной волны плана 15); nil — как есть.
  public nonisolated var reserveStyle: Font.TextStyle?
  /// Базовый цвет текста — `Text.foregroundColor(_:)` (решение I1 финальной волны плана 15): не спан, а цвет ноды
  /// (индекс палитры 0) вместо цвета окружения — анимируется, как он, и не перешейпливает текст. nil — окружение.
  public nonisolated var color: RGBA?
  public nonisolated init(_ s: String) { string = s }
  /// 0 — без лимита; последняя строка усекается с «…».
  public nonisolated func lineLimit(_ n: Int) -> Text { var t = self; t.maxLines = Int32(n); return t }

  /// Склеивает строки; спаны второго сдвигаются на длину первого в UTF-16 (решение 6 плана 15). `maxLines`/`reserve`
  /// результата — от левой части (правые проигрывают, как отдельный текст без хвоста/лимита). Базовый цвет у склейки
  /// один (решение I1 финальной волны плана 15): равны — остаётся; разные — цвет каждой части уходит спаном на неё
  /// (внутренние спаны со своим цветом побеждают), у склейки — nil (окружение).
  /// ponytail: склейка копирует спаны левой части — свёртка n частей O(n²); чат склеивает единицы частей.
  public nonisolated static func + (lhs: Text, rhs: Text) -> Text {
    var t = lhs, rhs = rhs
    if lhs.color != rhs.color {
      if let c = lhs.color { t = t.applyingWholeText(TextAttributes(color: c)) }
      if let c = rhs.color { rhs = rhs.applyingWholeText(TextAttributes(color: c)) }
      t.color = nil
    }
    t.string += rhs.string
    let shift = lhs.string.utf16.count
    var shifted = rhs.spans
    for i in shifted.indices { shifted[i].range = (shifted[i].range.lowerBound + shift)..<(shifted[i].range.upperBound + shift) }
    t.spans.append(contentsOf: shifted)
    return t
  }

  /// Модификатор на весь текст (решение 6 плана 15): промежутки без спанов получают спан с `a`; у существующих
  /// спанов доливаются только незаданные поля `a` (`fillingUnset`) — внутреннее (более узкое) побеждает. Соседние
  /// спаны с равными атрибутами склеиваются. Пустая строка — без спанов.
  fileprivate nonisolated func applyingWholeText(_ a: TextAttributes) -> Text {
    let end = string.utf16.count
    var built: ContiguousArray<TextSpan> = []
    built.reserveCapacity(spans.count + 1)
    var pos = 0
    for span in spans {
      if span.range.lowerBound > pos { built.append(TextSpan(range: pos..<span.range.lowerBound, attributes: a)) }
      var inner = span.attributes
      inner.fillingUnset(from: a)
      built.append(TextSpan(range: span.range, attributes: inner))
      pos = span.range.upperBound
    }
    if pos < end { built.append(TextSpan(range: pos..<end, attributes: a)) }
    var merged: ContiguousArray<TextSpan> = []
    for span in built {
      if let last = merged.indices.last, merged[last].range.upperBound == span.range.lowerBound, merged[last].attributes == span.attributes {
        merged[last].range = merged[last].range.lowerBound..<span.range.upperBound
      } else {
        merged.append(span)
      }
    }
    var t = self
    t.spans = merged
    return t
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let env = r.store.environments[Int(r.env)]
    // Резерв со стилем — тем же отношением размеров, что `Font(size:relativeTo:)` (решение I3 финальной волны плана 15).
    var reserve = view.reserve
    if let style = view.reserveStyle { reserve *= Font(size: 1, relativeTo: style).resolved(for: env.dynamicTypeSize).size }
    // Свой лимит ближе `.lineLimit` окружения (план 25); Int окружения — в Int32 насыщением.
    var maxLines = view.maxLines
    if maxLines == 0, env.extras != nil, let limit = env.lineLimit { maxLines = Int32(clamping: limit.max) }
    r.text(Self.self, TextProps(view.string, font: env.font.resolved(for: env.dynamicTypeSize), maxLines: maxLines,
                                rightToLeft: env.layoutDirection == .rightToLeft, spans: view.spans, alignment: env.textAlignment,
                                lineSpacing: env.lineSpacing, trailingReserve: reserve), color: view.color ?? env.foregroundColor)
  }
}

extension Text {
  public nonisolated func bold() -> Text { applyingWholeText(TextAttributes(weight: 700)) }
  /// Вес 100…900, как CSS. Шейпер округляет вес спана до шага 100 (аудит памяти плана 15): таблица шрифтов только
  /// растёт, и произвольный Float заводил бы свой CTFont на каждое значение — 450 рисуется как 500.
  public nonisolated func fontWeight(_ weight: Float) -> Text { applyingWholeText(TextAttributes(weight: weight)) }
  public nonisolated func italic() -> Text { applyingWholeText(TextAttributes(italic: true)) }
  public nonisolated func monospaced() -> Text { applyingWholeText(TextAttributes(monospaced: true)) }
  /// Перегрузка на `Text` (решение 6 плана 15): базовый цвет этого текста вместо цвета окружения (решение I1 финальной
  /// волны) — индекс палитры 0, `paint.fill` ноды: смена цвета анимируется под `withAnimation`, как у
  /// `View.foregroundColor`, и не шейпит текст заново. Спаны со своим цветом побеждают; уже заданный цвет — тоже
  /// (внутренний модификатор побеждает, как у остальных).
  public nonisolated func foregroundColor(_ c: RGBA) -> Text { var t = self; t.color = t.color ?? c; return t }
  public nonisolated func underline(_ isActive: Bool = true, color: RGBA? = nil) -> Text {
    isActive ? applyingWholeText(TextAttributes(underline: true, underlineColor: color)) : self
  }
  public nonisolated func strikethrough(_ isActive: Bool = true, color: RGBA? = nil) -> Text {
    isActive ? applyingWholeText(TextAttributes(strikethrough: true, strikethroughColor: color)) : self
  }
  /// Фон-подсветка всего текста (решение 6 плана 15), например под совпадение поиска.
  public nonisolated func highlight(_ color: RGBA) -> Text { applyingWholeText(TextAttributes(background: color)) }
  /// Ссылка на весь текст (решение 5 плана 15): тап по ней зовёт обработчик ближайшего `.onLinkTap` с `target`;
  /// долгое нажатие и тап мимо ссылок уходят предку. Без `.onLinkTap` ссылка для касаний — обычный текст: тап уходит
  /// предку (пузырь с `.onTapGesture` нажимается и по ссылке).
  /// VoiceOver (решение 4 плана 18): при `.onLinkTap` ссылки — действия элемента «Ссылка: <видимый текст>», подпись —
  /// строка целиком. ponytail: ротора ссылок нет — апгрейд: `accessibilityCustomRotors` по ссылкам кадра. ponytail: с `.onLinkTap` элемент без своей цели тапа (решение 2 плана 18) активируется тапом в
  /// центре рамки — центр на ссылке открывает ссылку; элемент с целью (пузырь с `.onTapGesture`) активирует её.
  public nonisolated func link(_ target: String) -> Text { applyingWholeText(TextAttributes(link: target)) }
  /// Место под хвост последней строки (время в пузыре), points. `relativeTo` — стиль шрифта хвоста: резерв задан при
  /// `.large` и растёт с Dynamic Type тем же отношением, что `Font(size:relativeTo:)` (решение I3 финальной волны плана
  /// 15) — иначе хвост крупного размера налезал бы на текст. nil — фиксированный.
  public nonisolated func trailingReserve(width: Float, height: Float, relativeTo style: Font.TextStyle? = nil) -> Text {
    var t = self; t.reserve = SIMD2(width, height); t.reserveStyle = style; return t
  }
}

/// Свой `AttributeScope` (решение 6 плана 15) — цвета текста/фона для `Text(AttributedString)`, которых нет в
/// стандартных scope'ах Foundation. `RGBA` не Codable: ключи только `AttributedStringKey` (не `CodableAttributedStringKey`),
/// кодирование/декодирование scope'а с ними не требуется — заводить `RGBA: Codable` незачем (ponytail).
public struct BlinkAttributes: AttributeScope {
  public struct ForegroundColor: AttributedStringKey {
    public typealias Value = RGBA
    public static let name = "BlinkForegroundColor"
  }
  public struct BackgroundColor: AttributedStringKey {
    public typealias Value = RGBA
    public static let name = "BlinkBackgroundColor"
  }
  public let foregroundColor: ForegroundColor
  public let backgroundColor: BackgroundColor
}

extension Text {
  /// Переводит `AttributedString` (решение 6 плана 15): `inlinePresentationIntent` → вес/курсив/моно/зачёркивание,
  /// `link` → `link`, `BlinkAttributes.foregroundColor`/`backgroundColor` → `color`/`background`. UTF-16 диапазон
  /// run'а — `NSRange(_:in:)`, верно для суррогатных пар (эмодзи).
  public nonisolated init(_ a: AttributedString) {
    string = String(a.characters)
    var built: ContiguousArray<TextSpan> = []
    for run in a.runs {
      let r = NSRange(run.range, in: a)
      guard r.length > 0 else { continue }
      var attrs = TextAttributes()
      if let intent = run.inlinePresentationIntent {
        if intent.contains(.stronglyEmphasized) { attrs.weight = 700 }
        if intent.contains(.emphasized) { attrs.italic = true }
        if intent.contains(.code) { attrs.monospaced = true }
        if intent.contains(.strikethrough) { attrs.strikethrough = true }
      }
      if let link = run.link { attrs.link = link.absoluteString }
      if let fg = run[BlinkAttributes.ForegroundColor.self] { attrs.color = fg }
      if let bg = run[BlinkAttributes.BackgroundColor.self] { attrs.background = bg }
      if attrs == TextAttributes() { continue }          // обычный текст между разметкой — без спана
      built.append(TextSpan(range: r.location..<(r.location + r.length), attributes: attrs))
    }
    spans = built
  }

  /// `Text(markdown:)` (решение 6 плана 15): только инлайновая разметка (**bold**, *italic*, `code`, [text](url)),
  /// пробелы как введены. Невалидная разметка — исходная строка без атрибутов (не падает и не теряет текст).
  public nonisolated init(markdown s: String) {
    let a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    self.init(a)
  }
}

/// Картинка (нода .image): заполняет constraints — размер задаёт .frame(); по умолчанию растягивается,
/// scaledToFit() вписывает по центру, scaledToFill() покрывает рамку, лишнее срезается по центру (решение 2 плана 21).
/// Декод — в фоне по первому появлению на экране (решение 8).
/// Символ (`Image(systemName:)`, решение 3 плана 21) — со своим размером от размера и веса шрифта окружения и вписан;
/// по умолчанию шаблон: растр белый, цвет — `foregroundColor` окружения. Картинка каталога и файл — оригинал;
/// `.renderingMode(_:)` меняет режим.
/// `.fadeIn(duration:)` (решение 4 плана 21): не готовая к первому показу проявляется после декода за `duration`.
public struct Image: PrimitiveView, Equatable, Sendable {
  /// Режим цвета (как у SwiftUI): `.template` — только альфа картинки, цвет — `foregroundColor` окружения;
  /// `.original` — свои цвета.
  public enum TemplateRenderingMode: Hashable, Sendable { case template, original }

  public var source: ImageSource
  private var file: AsyncImageFile?
  public var fit = false
  public var fill = false
  /// nil — по источнику: у символа `.template`, у остальных `.original`.
  public var renderingMode: TemplateRenderingMode?
  /// Длительность проявления после декода, с; 0 — без затухания. Ставит только `fadeIn` — он чистит негодные значения.
  public internal(set) var fadeDuration: Double = 0
  public nonisolated init(url: URL) { source = .file(url) }
  nonisolated init(file: AsyncImageFile) { source = .file(file.url); self.file = file }
  public nonisolated init(data: Data) { source = .data(data) }
  /// SF Symbol. Размер и вес — шрифта окружения при реконсиляции (здесь нули); нет такого символа — пустая картинка
  /// нулевого размера и одно сообщение в лог.
  public nonisolated init(systemName: String) { source = .symbol(name: systemName, pointSize: 0, weight: 0); fit = true }
  /// Картинка asset catalog бандла (`Assets.car`; nil — `.main`), как `Image(_:bundle:)` у SwiftUI. Файл бандла по
  /// имени с расширением — `Image(named:)`.
  public nonisolated init(_ name: String, bundle: Bundle? = nil) {
    source = .asset(name: name, bundlePath: (bundle ?? .main).bundlePath)
  }
  /// Ресурс бандла по имени с расширением ("logo.png"). Нет такого — лог и пустой источник: картинка не рисуется
  /// (раньше молча уходили в путь относительно текущей папки процесса).
  public nonisolated init(named name: String, bundle: Bundle = .main) {
    if let url = bundle.url(forResource: name, withExtension: nil) {
      source = .file(url)
    } else {
      Signposts.diagnostics.error("Image(named:): ресурса \(name, privacy: .public) нет в \(bundle.bundlePath, privacy: .public)")
      source = .data(Data())
    }
  }
  public nonisolated func scaledToFit() -> Image { var i = self; i.fit = true; i.fill = false; return i }
  /// Покрыть рамку с сохранением пропорций: лишнее срезается по центру через uv (как `VideoLayer` с `.fill`), без
  /// `.clipped()`.
  public nonisolated func scaledToFill() -> Image { var i = self; i.fill = true; i.fit = false; return i }
  public nonisolated func renderingMode(_ mode: TemplateRenderingMode) -> Image { var i = self; i.renderingMode = mode; return i }
  /// Проявиться за `duration` после декода, если картинка не была готова, когда её квад впервые попал в кадр (как
  /// кроссфейд загруженного фото). Готовая заранее (prefetch строк за краем скролла) появляется сразу. Только render
  /// thread: UIActor о готовности не узнаёт. Отрицательная или бесконечная длительность — 0.
  public nonisolated func fadeIn(duration: Double = 0.2) -> Image {
    var i = self; i.fadeDuration = duration.isFinite ? max(0, duration) : 0; return i
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    var source = view.source, size: SIMD2<Float>? = nil, mode = view.renderingMode ?? .original
    if case .symbol(let name, _, _) = source {   // размер и вес — шрифта окружения; по умолчанию шаблон
      let env = r.store.environments[Int(r.env)]
      let f = env.font.resolved(for: env.dynamicTypeSize)
      source = .symbol(name: name, pointSize: f.size, weight: f.weight)
      size = PlatformImage.symbolSize(source)
      mode = view.renderingMode ?? .template
    }
    r.image(Self.self, id: ImageRegistry.shared.id(for: source), fit: view.fit, fill: view.fill,
            tint: mode == .template ? r.store.environments[Int(r.env)].foregroundColor : nil, size: size,
            fade: view.fadeDuration)
  }
}

/// Анимированная картинка GIF/APNG/WebP (решение 3 плана 17): нода .image с битом анимации. Все кадры декодируются в
/// фоне в атлас одной текстуры, кадр по времени показа выбирает render thread — UIActor не участвует. Цикл
/// бесконечный. Вне экрана не тикает. Файл с одним кадром — как `Image`. fit — как у `Image.scaledToFit()`, fill — как
/// у `Image.scaledToFill()`, `fadeIn` — как у `Image.fadeIn(duration:)`.
/// Источник — лучше `.file`: байты `.data` ImageRegistry держит до конца процесса, а анимированные файлы велики (аудит
/// памяти MA3).
public struct AnimatedImage: PrimitiveView, Equatable {
  public var source: ImageSource
  public var fit: Bool
  public var fill = false
  /// Длительность проявления после декода, с; 0 — без затухания. Ставит только `fadeIn` — он чистит негодные значения.
  public internal(set) var fadeDuration: Double = 0
  public nonisolated init(_ source: ImageSource, fit: Bool = true) { self.source = source; self.fit = fit }
  public nonisolated func scaledToFill() -> AnimatedImage { var i = self; i.fill = true; i.fit = false; return i }
  public nonisolated func fadeIn(duration: Double = 0.2) -> AnimatedImage {
    var i = self; i.fadeDuration = duration.isFinite ? max(0, duration) : 0; return i
  }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.image(Self.self, id: ImageRegistry.shared.id(for: view.source), fit: view.fit, fill: view.fill, animated: true,
            fade: view.fadeDuration)
  }
}

/// Видео (решение 4 плана 17): нода .image с битом видео и id записи VideoRegistry. Кадры `player.currentItem` тянет
/// render thread (AVPlayerItemVideoOutput → CVMetalTextureCache), пока видео на экране; играет — кадр перестраивается
/// по частоте видео, на паузе — нет. Плеером (play/pause, item, звук, AirPlay, PiP) управляет приложение на main.
/// Размер задаёт .frame(); gravity — как кадр ложится в рамку. Поворот дорожки (`preferredTransform`, кратный 90°:
/// вертикальное видео камеры) учитывается — и в gravity. Удаление view (и уход сцены) снимает output с item'а и запись.
/// Все слои одного плеера делят запись, output и последний кадр (решение 5 плана 21): второй слой — оверлей над строкой
/// ленты — рисует кадр сразу, и на паузе.
/// ponytail: при уходе с переходом призрак без видео, если плеер не показывает другой слой, — запись снята вместе с
/// элементом; апгрейд — отпускать её с призраком.
public struct VideoLayer: PrimitiveView, Equatable {
  public var player: AVPlayer
  public var gravity: VideoGravity
  public nonisolated init(player: AVPlayer, gravity: VideoGravity = .fill) { self.player = player; self.gravity = gravity }
  public nonisolated static func == (a: Self, b: Self) -> Bool { a.player === b.player && a.gravity == b.gravity }
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: .image) { VideoBox() }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: VideoBox.self)
    if created || box.player !== view.player {                  // другой плеер на том же месте — своя запись
      if !created { VideoRegistry.shared.remove(box.id) }
      box.id = VideoRegistry.shared.add(view.player)
      box.player = view.player
    }
    let n = r.store.elements[Int(e)].node
    r.tree.setImage(n, box.id, fit: view.gravity == .fit, video: true)
    r.place(n)
    r.finish(e)
  }
}

/// Бокс видео: элемент держит ссылку на запись VideoRegistry своего плеера (счётчик слоёв, решение 5 плана 21) и плеер.
/// Удаление элемента отпускает её в `willFree` (id 0 — отпущено); уход всей сцены `willFree` не зовёт (ElementStore
/// рушится целиком) — тогда её отпускает `deinit` (решение I1 ревью Task 4). `remove` потокобезопасен: deinit бывает на
/// любом треде, output с item'а снимает main.
final class VideoBox: ElementBox {
  var id: UInt32 = 0
  var player: AVPlayer?
  override func willFree() {
    VideoRegistry.shared.remove(id)
    id = 0
  }
  deinit { VideoRegistry.shared.remove(id) }
}
