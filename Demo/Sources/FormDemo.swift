import UIKit
import Blink

/// UISwitch острова: изменение уходит на UIActor замыканием из последнего updateUIView (строка могла пересобраться
/// с новым).
final class BlinkSwitch: UISwitch {
  var onChange: (@UIActor (Bool) -> Void)?
}

struct SwitchIsland: UIViewRepresentable {
  let isOn: Bool
  let label: String
  let id: String
  let onChange: @UIActor (Bool) -> Void

  @MainActor func makeUIView() -> BlinkSwitch {
    let s = BlinkSwitch()
    s.addAction(UIAction { [weak s] _ in
      guard let s, let change = s.onChange else { return }
      let on = s.isOn
      Task { @UIActor in change(on) }
    }, for: .valueChanged)
    return s
  }

  @MainActor func updateUIView(_ s: BlinkSwitch) {
    s.onChange = onChange
    s.accessibilityLabel = label
    s.accessibilityIdentifier = id
    if s.isOn != isOn { s.setOn(isOn, animated: true) }
  }
}

/// Шапка под оверлеем, под ней ScrollView: заголовок (trait header), поле имени, приветствие, дюжина строк «название +
/// переключатель», счётчик включённых и поле «Комментарий» внизу (клавиатура). Поля — библиотечные TextField (план 25):
/// имя — однострочное, комментарий растёт до 13 строк, дальше прокручивается внутри; автоисправление выключено
/// на всей форме — признак наследуется окружением. Острова (поля, переключатели) едут вместе с контентом скролла —
/// лежат в его UIScrollView. Заголовок — стиль .title: растёт с Dynamic Type; в RTL переключатели слева.
struct FormScreen: View {
  private enum Field: Hashable { case name, password }
  static let titles = ["Уведомления", "Звук", "Тёмная тема", "Геолокация", "Автообновление", "Сотовые данные",
                       "Bluetooth", "Синхронизация", "Резервная копия", "Аналитика", "Подсказки", "Жесты"]
  static let fieldInsets = Insets(top: 12, leading: 12, bottom: 12, trailing: 12)
  @State private var enabled: Set<Int> = [0]
  @State private var name = ""
  @State private var comment = ""
  @State private var password = ""
  @State private var notes = ""
  @State private var noteFontSize = 16.0
  @FocusState private var focus: Field?

  var body: some View {
    VStack(spacing: 0) {
      Rectangle().fill(Blink.Color.systemBackground).frame(height: 170)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("Настройки").font(.system(.title, weight: 700)).accessibilityAddTraits(.header)
          TextField("Имя", text: $name)
            .textContentType(.name)
            .submitLabel(.next)
            .focused($focus, equals: .name)
            .onSubmit { focus = .password }
            .padding(FormScreen.fieldInsets)
            .background(Blink.Color.secondarySystemBackground, cornerRadius: 10)
            .accessibilityIdentifier("name-field")
          Text(name.isEmpty ? "Имя не задано" : "Привет, \(name)!").foregroundStyle(.secondary)
          SecureField("Пароль", text: $password)
            .textContentType(.password)
            .submitLabel(.done)
            .focused($focus, equals: .password)
            .onSubmit { focus = nil }
            .padding(FormScreen.fieldInsets)
            .background(Blink.Color.secondarySystemBackground, cornerRadius: 10)
            .accessibilityIdentifier("password-field")
          ForEach(0..<FormScreen.titles.count) { i in
            if i == 6 {
              Toggle(FormScreen.titles[i], isOn: Binding(get: { enabled.contains(i) }, set: { setEnabled(i, $0) }))
                .frame(minHeight: 52)
                .accessibilityIdentifier("switch-\(i)")
            } else {
              HStack(spacing: 12) {
                Text(FormScreen.titles[i]).flexGrow(1)
                SwitchIsland(isOn: enabled.contains(i), label: FormScreen.titles[i], id: "switch-\(i)") { on in
                  setEnabled(i, on)
                }
                .frame(width: 51, height: 31)
              }
              .frame(minHeight: 52)   // подпись, перенесённая на крупном тексте, растит строку
            }
          }
          Text("Включено: \(enabled.count)")
          VStack(alignment: .leading, spacing: 0) {
            Text("Размер текста заметок")
            Slider("Размер текста заметок", value: $noteFontSize, in: 12...24, step: 1)
              .accessibilityIdentifier("notes-font-size")
          }
          TextEditor(text: $notes)
            .font(.system(size: Float(noteFontSize)))
            .frame(height: 100)
            .background(Blink.Color.secondarySystemBackground, cornerRadius: 10)
            .accessibilityLabel("Заметки")
            .accessibilityIdentifier("notes-editor")
          // Поле в самом низу формы (решение 6 плана 10): клавиатура его не закрывает — скролл выезжает, корень укорачивается.
          TextField("Комментарий", text: $comment, axis: .vertical)
            .lineLimit(1...13)
            .padding(FormScreen.fieldInsets)
            .background(Blink.Color.secondarySystemBackground, cornerRadius: 10)
            .accessibilityIdentifier("comment-field")
        }
        .padding(16)
        .autocorrectionDisabled()
      }
    }
    .foregroundStyle(.primary)
    .tint(.systemBlue)
    .background(Blink.Color.systemBackground)
  }

  private func setEnabled(_ index: Int, _ on: Bool) {
    if on { enabled.insert(index) } else { enabled.remove(index) }
  }
}

/// Сцена статична: commit'ы — от ввода, прокрутки и переключателей.
@UIActor final class FormDemo {
  nonisolated let scene: Scene
  private var started = false

  nonisolated init(viewport: SIMD2<Float>) {
    scene = Scene(viewport: viewport, clearColor: RGBA(r: 0.08, g: 0.08, b: 0.1))
  }

  func start() {
    guard !started else { return }
    started = true
    scene.setContent(FormScreen())
  }

  /// Сцена держит состояние между показами (как list).
  func stop() {}
}
