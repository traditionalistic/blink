import Foundation
import CoreGraphics
import ImageIO
import Blink

/// Строка списка: аватар (одна из ListDemo.avatarCount картинок), заголовок, описание в одну или две строки, галочка.
/// Equatable по (index, checked, avatar): сдвиг окна не пересчитывает body оставшихся строк, тап — только тронутой.
struct ListRowView: View, Equatable {
  let index: Int
  let checked: Bool
  let avatar: URL
  var body: some View {
    HStack(spacing: 10) {
      Image(url: avatar).frame(width: 40, height: 40).clipShape(.capsule)
      VStack(alignment: .leading, spacing: 2) {
        Text("Row \(index)").font(Font(size: 16, weight: 600))
        Text(ListRowView.detail(index)).lineLimit(2).font(Font(size: 13))
      }
      .flexGrow(1)
      Text(checked ? "✓" : " ").font(Font(size: 18, weight: 700)).accessibilityHidden()
    }
    .padding(Insets(top: 8, leading: 12, bottom: 8, trailing: 12))
  }

  /// Каждая третья строка — короткая, остальные переносятся на вторую строку: высоты расходятся с оценкой.
  static func detail(_ i: Int) -> String {
    i % 3 == 0 ? "Короткое описание"
      : "Описание подлиннее: строка \(i) переносится на вторую строку, и высота строки расходится с оценкой"
  }
}

/// Шапка под оверлеем и список на остаток экрана; отмеченные строки — состояние экрана, а не строки: строка, ушедшая
/// из окна List, теряет свой @State, а галочка должна пережить прокрутку. Аватар — круг (clipShape, решение 5 плана 11).
/// Снизу — композер с материалом над списком (подложка, план 12).
struct ListScreen: View {
  let avatars: [URL]
  @State private var checked: Set<Int> = []
  var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        Rectangle(fill: RGBA(r: 0.12, g: 0.12, b: 0.16)).frame(height: 170)
        List(0..<100_000, estimatedRowHeight: 64) { i in
          ListRowView(index: i, checked: checked.contains(i), avatar: avatars[i % avatars.count])
            .onTapGesture { if checked.contains(i) { checked.remove(i) } else { checked.insert(i) } }
            .accessibilityAddTraits(checked.contains(i) ? .selected : [])
        }
      }
      // Композер чата (план 12): строки уходят под бар с материалом — подложка размыта на лету при прокрутке.
      HStack(spacing: 10) {
        ZStack(alignment: .leading) {
          Rectangle(fill: RGBA(r: 1, g: 1, b: 1, a: 0.12), radius: 18)
          Text("Сообщение").foregroundColor(RGBA(r: 0.7, g: 0.7, b: 0.75)).padding(Insets(leading: 14))
        }
        .frame(height: 36)
        .flexGrow(1)
        Rectangle(fill: RGBA(r: 0.3, g: 0.55, b: 1), radius: 18).frame(width: 36, height: 36)
      }
      .padding(Insets(top: 10, leading: 12, bottom: 34, trailing: 12))
      .background(Material(radius: 20, tint: RGBA(r: 0.1, g: 0.1, b: 0.12, a: 0.6)))
    }
    .foregroundColor(RGBA(r: 0.92, g: 0.92, b: 0.95))
  }
}

/// Сцена статична: commit'ы приходят от скролла (scrollDidChange) и тапов (dispatch → @State). Тика нет.
@UIActor final class ListDemo {
  nonisolated let scene: Scene
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1), root: .zstack)
  }

  /// Пункт 4 фикс-волны: avatarCount PNG (не 48) — окно List их все не вмещает, и evict() реально запускается на
  /// устройстве. avatarCount обязан быть больше TextureTable.capacity (пункт 7 той же волны поднял его до 256):
  /// иначе весь пул аватарок за полный проход списка просто осядет в текстурах и вытеснять станет нечего —
  /// 200 (число из брифа) с capacity 256 эту цель не достигают, отсюда запас в 44. Кодирование avatarCount PNG —
  /// не UIActor-работа: считаем detached, потом одним прыжком возвращаемся и ставим контент.
  nonisolated static let avatarCount = TextureTable.capacity + 44

  func start() {
    guard !started else { return }
    started = true
    Task { @UIActor [self] in
      let avatars = await Task.detached { ListDemo.makeAvatars() }.value
      scene.setContent(ListScreen(avatars: avatars))
    }
  }

  /// Сцена держит состояние между показами: при возврате список на том же месте (смещение — в ScrollOffsets).
  func stop() {}

  /// avatarCount PNG 96×96 с разными оттенками во временной папке: file-URL — тот же путь декода, что у настоящих
  /// картинок, и больше разных картинок, чем помещается в TextureTable сразу, — есть что вытеснять (пункты 4, 7).
  nonisolated static func makeAvatars() -> [URL] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("blink-avatars", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (0..<avatarCount).map { k in
      let url = dir.appendingPathComponent("\(k).png")
      if FileManager.default.fileExists(atPath: url.path) { return url }
      let ctx = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 96 * 4,
                          space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
      let h = CGFloat(k) / CGFloat(avatarCount)
      ctx.setFillColor(CGColor(red: 0.5 + 0.5 * sin(h * 6.28), green: 0.5 + 0.5 * sin(h * 6.28 + 2.1),
                               blue: 0.5 + 0.5 * sin(h * 6.28 + 4.2), alpha: 1))
      ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: 96, height: 96))
      let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
      CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
      CGImageDestinationFinalize(dest)
      return url
    }
  }
}
