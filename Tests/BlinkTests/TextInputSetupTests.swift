import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import Blink

/// Сцена с одним полем: значение его острова (patch) после commit'а.
@UIActor private func content<V: View>(_ v: V, environment: (inout EnvironmentValues) -> Void = { _ in }) throws
  -> TextFieldContent {
  let scene = Scene(viewport: SIMD2(300, 300))
  scene.updateEnvironment(environment)
  scene.setContent(v)
  scene.commit()
  let id = try #require(scene.source.snapshot.islands.first).id
  return try #require(scene.islands.entry(id)?.content as? TextFieldContent)
}

@UIActor private func lines<V: View>(_ v: V) throws -> LineLimits? { try content(v).setup.lines }

@UIActor private var empty: Binding<String> { .constant("") }

/// `.lineLimit` (план 25): View-модификатор после других модификаторов доходит до вертикального поля через холодное
/// окружение; границы нормализуются (min ≥ 1, max ≥ min) без traps, ближайший к полю побеждает, nil снимает лимит.
/// Однострочному полю лимит не нужен.
@Test @UIActor func lineLimitIsNormalizedAndReachesTheFieldThroughOtherModifiers() throws {
  let field = TextField("Message", text: empty, axis: .vertical)
  #expect(try lines(field.font(.body).padding(4).lineLimit(1...13)) == LineLimits(min: 1, max: 13))
  #expect(try lines(field.lineLimit(5)) == LineLimits(min: 1, max: 5))
  #expect(try lines(field.lineLimit(0)) == LineLimits(min: 1, max: 1))
  #expect(try lines(field.lineLimit(-3...(-1))) == LineLimits(min: 1, max: 1))
  #expect(try lines(field.lineLimit(4...4)) == LineLimits(min: 4, max: 4))
  #expect(try lines(field.lineLimit(Int.min...Int.max)) == LineLimits(min: 1, max: Int.max))
  #expect(try lines(field.lineLimit(2...3).padding(2).lineLimit(9)) == LineLimits(min: 2, max: 3))
  #expect(try lines(field.lineLimit(nil).lineLimit(3)) == nil)
  #expect(try lines(field) == nil)
  #expect(try lines(TextField("Name", text: empty).lineLimit(3)) == nil)
}

/// Тот же `.lineLimit` у Text (как у SwiftUI): свой `Text.lineLimit` ближе и побеждает; огромный лимит не падает.
@Test @UIActor func viewLineLimitReachesTextAndKeepsTextOwnLimit() throws {
  func maxLines<V: View>(_ v: V) throws -> Int32 {
    let scene = Scene(viewport: SIMD2(300, 300))
    scene.setContent(v)
    scene.commit()
    let n = try #require(scene.tree.nodes.firstIndex { $0.kind == .text })
    return scene.tree.texts[Int(scene.tree.nodes[n].payload)].props.maxLines
  }
  #expect(try maxLines(VStack { Text("a") }.padding(2).lineLimit(2)) == 2)
  #expect(try maxLines(VStack { Text("a").lineLimit(3) }.lineLimit(2)) == 3)
  #expect(try maxLines(VStack { Text("a") }.lineLimit(Int.max)) == Int32.max)
  #expect(try maxLines(VStack { Text("a") }.lineLimit(4...8)) == 8)
  #expect(try maxLines(Text("a")) == 0)
}

/// Признаки ввода наследуются холодным окружением, по полю независимо: внешний задаёт одно, внутренний — другое, у
/// одного поля ближайший побеждает. Без модификаторов — системные значения (nil).
@Test @UIActor func traitsInheritThroughTheEnvironmentNearestWins() throws {
  let nested = VStack { TextField("Name", text: empty).autocorrectionDisabled() }
    .textInputAutocapitalization(.words).autocorrectionDisabled(false)
  #expect(try content(nested).setup.traits
          == TextInputTraits(autocapitalization: .words, autocorrectionDisabled: true))
  let nearest = TextField("Name", text: empty).textInputAutocapitalization(.never).padding(2)
    .textInputAutocapitalization(.words)
  #expect(try content(nearest).setup.traits.autocapitalization == .never)
  #expect(try content(SecureField("Password", text: empty)).setup.traits == TextInputTraits())
  #if canImport(UIKit)
  let typed = TextField("Mail", text: empty).keyboardType(.emailAddress).padding(2).textContentType(.emailAddress)
  #expect(try content(typed).setup.traits == TextInputTraits(keyboard: UIKeyboardType.emailAddress.rawValue,
                                                             contentType: UITextContentType.emailAddress.rawValue))
  #endif
}

/// Стиль поля — из окружения, уже разрешённый: шрифт по Dynamic Type (и своё семейство), цвет, выравнивание,
/// направление. prompt — подсказка, заголовок остаётся подписью.
@Test @UIActor func styleIsResolvedForTheField() throws {
  let large: (inout EnvironmentValues) -> Void = { $0.dynamicTypeSize = .accessibility5 }
  let styled = TextField("Name", text: empty, prompt: Text("Your name")).font(.body).foregroundColor(RGBA(r: 1, g: 0, b: 0))
    .multilineTextAlignment(.center).environment(\.layoutDirection, .rightToLeft)
  let s = try content(styled, environment: large).setup
  #expect(s.font == Font.body.resolved(for: .accessibility5) && s.color == RGBA(r: 1, g: 0, b: 0))
  #expect(s.alignment == .center && s.rightToLeft && s.title == "Name" && s.prompt == "Your name")
  let custom = try content(TextEditor(text: empty).font(.custom("Avenir Next", size: 15, relativeTo: .body)),
                           environment: large).setup.font
  #expect(custom.family == "Avenir Next" && custom.textStyle == nil && custom.size > 40)
  #expect(try content(TextField("Name", text: empty)).setup.prompt == nil)
}

private struct Switcher: View {
  let vertical: Bool
  let text: Binding<String>
  var body: some View { TextField("Name", text: text, axis: vertical ? .vertical : .horizontal) }
}

/// Вид поля — часть его идентичности: UITextField и UITextView не взаимозаменяемы, смена axis даёт новое поле (новый
/// владелец и остров); модель — снова из Binding.
@Test @UIActor func kindIsPartOfTheFieldIdentity() throws {
  #expect(try content(TextField("a", text: empty)).setup.kind == .field)
  #expect(try content(TextField("a", text: empty, axis: .vertical)).setup.kind == .vertical)
  #expect(try content(SecureField("a", text: empty)).setup.kind == .secure)
  #expect(try content(TextEditor(text: empty)).setup.kind == .editor)
  let scene = Scene(viewport: SIMD2(300, 300))
  let text = Binding<String>.constant("draft")
  scene.setContent(Switcher(vertical: false, text: text))
  scene.commit()
  let first = try #require(scene.source.snapshot.islands.first).id
  scene.setContent(Switcher(vertical: true, text: text))
  scene.commit()
  let second = try #require(scene.source.snapshot.islands.first).id
  let c = try #require(scene.islands.entry(second)?.content as? TextFieldContent)
  #expect(second != first && scene.islands.entry(first) == nil)
  #expect(c.setup.kind == .vertical && c.text == "draft" && scene.elements.fields.count == 1)
}
