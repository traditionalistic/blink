/// Поле ввода (план 25), как `TextField` SwiftUI: документ, IME, каретку и выделение ведёт системный view острова
/// (UITextField, вертикальное — UITextView), Blink — Binding, идентичность и раскладку. Правка уходит в Binding через
/// очередь сцены, ту же, что у жестов: тап после правки видит её текст. Заголовок — подпись поля и, без prompt, его
/// подсказка; prompt — простой текст подсказки. Ширина — предложенная; высота однострочного — строка поля,
/// вертикального — его строки в пределах `.lineLimit`, дальше текст прокручивается внутри.
public struct TextField: PrimitiveView {
  let title: String
  let text: Binding<String>
  let prompt: Text?
  let axis: Axis

  public init(_ title: String, text: Binding<String>, prompt: Text? = nil, axis: Axis = .horizontal) {
    self.title = title
    self.text = text
    self.prompt = prompt
    self.axis = axis
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    if view.axis == .vertical {
      r.textInput(VerticalTextField.self, .vertical, title: view.title, prompt: view.prompt, text: view.text)
    } else {
      r.textInput(Self.self, .field, title: view.title, prompt: view.prompt, text: view.text)
    }
  }
}

/// Поле пароля, как `SecureField` SwiftUI: однострочное, текст скрыт; тот же владелец и протокол, что у TextField.
public struct SecureField: PrimitiveView {
  let title: String
  let text: Binding<String>
  let prompt: Text?

  public init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
    self.title = title
    self.text = text
    self.prompt = prompt
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.textInput(Self.self, .secure, title: view.title, prompt: view.prompt, text: view.text)
  }
}

/// Многострочный редактор, как `TextEditor(text:)` SwiftUI: занимает предложенное место и прокручивается внутри —
/// своего размера не меряет (документ не перемеряется на каждый символ); высоту задаёт `.frame`.
public struct TextEditor: PrimitiveView {
  let text: Binding<String>

  public init(text: Binding<String>) { self.text = text }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.textInput(Self.self, .editor, title: "", prompt: nil, text: view.text)
  }
}

/// Идентичность вертикального TextField: смена axis — другое поле (UITextView вместо UITextField), а не перенастройка.
private struct VerticalTextField: PrimitiveView {
  static func _reconcile(_ view: Self, _ r: inout Reconciler) {}
}

/// Настройка поля (план 25) — всё, что main кладёт в native view, кроме текста: вид, заголовок и подсказка, стиль из
/// окружения (шрифт уже разрешён по Dynamic Type), признаки ввода, лимит строк вертикального. Equatable: main
/// перенастраивает view, только когда она сменилась.
struct TextFieldSetup: Equatable, Sendable {
  enum Kind: UInt8, Sendable { case field, secure, vertical, editor }
  var kind = Kind.field
  var title = ""
  var prompt: String?
  var font = Font.body
  var color = RGBA.white
  var alignment = TextAlignment.leading
  var rightToLeft = false
  var traits = TextInputTraits()
  var lines: LineLimits?
}

extension Reconciler {
  /// Лист поля ввода (план 25). Identity — идентичность элемента (тип поля, у TextField ещё и axis). Каждая
  /// реконсиляция обновляет Binding и настройку из окружения и читает getter (замена — новое поколение).
  mutating func textInput<Identity: View>(_: Identity.Type, _ kind: TextFieldSetup.Kind, title: String, prompt: Text?,
                                          text: Binding<String>) {
    guard let islands, let scene = owner as? Scene else {
      preconditionFailure("\(Identity.self) вне Scene — у Reconciler нет IslandRegistry")
    }
    let (e, created) = match(Identity.self, node: .island) { TextFieldBox(islands) }
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: TextFieldBox.self)
    if created {
      box.element = e
      store.register(box)
    }
    let values = store.environments[Int(env)]
    box.binding = text
    box.setup = TextFieldSetup(kind: kind, title: title, prompt: prompt?.string,
                               font: values.font.resolved(for: values.dynamicTypeSize), color: values.foregroundColor,
                               alignment: values.textAlignment, rightToLeft: values.layoutDirection == .rightToLeft,
                               traits: values.textInputTraits, lines: kind == .vertical ? values.lineLimit : nil)
    box.adopt(text.wrappedValue)
    islandLeaf(e, box, box.content(scene), created: created)
  }
}

/// Владелец поля (план 25) — бокс его элемента-острова: живёт, пока поле в дереве, и переживает native-сессии (detach,
/// reattach host'а). Binding — из последней реконсиляции: правку получает текущий setter, а не замороженный при
/// makeUIView. Модель — текст, каким его последним прочёл getter, поколение программных замен и последняя
/// обработанная правка; всё это уходит на main patch'ем (TextFieldContent). Patch пишется только при сборке —
/// реконсиляцией поля или пересборкой его элемента (rebuild): после пересборки родителей getter уже свежий.
final class TextFieldBox: IslandBox {
  /// id в ElementStore.fields: правка из очереди сцены находит владельца по нему.
  var field: UInt32 = 0
  /// Свой элемент: правка пересобирает его — patch уходит и без инвалидации чужого состояния.
  var element = ElementStore.none
  var binding = Binding<String>.constant("")
  var setup = TextFieldSetup()
  private var text = ""
  private var generation: UInt64 = 0
  private var acked = (session: UInt64(0), seq: UInt64(0))
  /// Строка последней правки, которую getter сразу после setter'а не вернул: отверг, нормализовал или отстаёт
  /// (`Binding(get: { value }, set: onChange)` — value снят при body родителя, свежий будет после его пересборки).
  private var unconfirmed: String?

  /// Значение getter'а, отличное от модели, — программная замена (новое поколение): правки документа, сделанные до неё,
  /// её не отменят. Исключение — значение, равное неподтверждённой правке: это getter догнал setter, а не программа;
  /// модель принимает его без нового поколения, и patch остаётся эхом, ограниченным номером правки. Пределы: запись
  /// программой ровно этой строки, пока подтверждения нет, тоже примется эхом (не перебьёт ввод, сделанный после неё);
  /// присваивание прежнего значения не заметить вовсе.
  func adopt(_ value: String) {
    guard value != text else { return }
    text = value
    if value == unconfirmed {
      unconfirmed = nil
      return
    }
    unconfirmed = nil
    generation &+= 1
  }

  /// UIActor, очередь сцены: правка нативного документа. Сперва — замена, которую программа сделала после прошлого
  /// чтения: правка документа до замены отбрасывается. Иначе — текущий setter и сразу getter: отвергнувший или
  /// нормализовавший Binding вернёт своё. Patch уходит ближайшей сборкой своего элемента — и без инвалидации
  /// (setter вне состояния view, constant), и уже после пересборки родителя, чей getter отставал. Предел: отстающий
  /// getter до пересборки не покажет и программную запись — правка, разобранная в это окно, её перепишет.
  func edited(_ e: TextEdit, in scene: Scene) {
    adopt(binding.wrappedValue)
    if e.basis == generation {
      binding.wrappedValue = e.text
      text = binding.wrappedValue
      unconfirmed = text == e.text ? nil : e.text
    }
    acked = (e.session, e.seq)
    guard scene.elements.fields[field] === self else { return }   // setter убрал поле из дерева
    scene.invalidate(element: element)
  }

  /// Пересборка своего элемента после правки (родитель не пересобирался): getter — окончательный, patch — в реестр.
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    guard let scene = r.owner as? Scene else { preconditionFailure("TextField вне Scene") }
    adopt(binding.wrappedValue)
    registry.update(id, content(scene))
    r.finish(e)
  }

  func content(_ scene: Scene) -> TextFieldContent {
    TextFieldContent(field: field, setup: setup, text: text, generation: generation, session: acked.session,
                     seq: acked.seq, scene: scene)
  }
}

/// Правка нативного документа (main → UIActor очередью сцены, план 25): строка снята на main до постановки.
struct TextEdit: Sendable {
  let field: UInt32
  /// Сессия и номер правки в ней.
  let session: UInt64
  let seq: UInt64
  /// Поколение модели, на котором стоял документ, когда его правили.
  let basis: UInt64
  let text: String
}

/// Значение острова поля — patch, который UIActor отдаёт main'у: настройка, текст модели, её поколение и последняя
/// обработанная правка (сессия и номер). Сцена — слабо: реестр живёт в ней, а view может её пережить.
struct TextFieldContent: _Island {
  let field: UInt32
  let setup: TextFieldSetup
  let text: String
  let generation: UInt64
  let session: UInt64
  let seq: UInt64
  weak let scene: Scene?
}

/// Native-сессия поля (main, план 25): одна на view, созданный host'ом (reattach — новая), со своим id — не индексом
/// элемента, который переиспользуется. Нумерует правки документа и решает, писать ли patch в документ. Владельца не
/// держит (только id поля), сцену — слабо: view, переживший teardown, поле или сцену, ничего не шлёт.
@MainActor final class TextFieldSession {
  private static var issued: UInt64 = 0
  let id: UInt64
  private let field: UInt32
  private weak var scene: Scene?
  /// Номер последней правки этой сессии.
  private var seq: UInt64 = 0
  /// Поколение модели, на котором стоит документ; правка несёт его.
  private var generation: UInt64
  /// Patch, отложенный до конца composition (последний пришедший).
  private var pending: TextFieldContent?
  /// Строка документа, какой сессия знает её последней: отправленная правкой или записанная patch'ем.
  private var last = ""

  init(_ c: TextFieldContent) {
    Self.issued &+= 1
    id = Self.issued
    field = c.field
    scene = c.scene
    generation = c.generation
  }

  /// Документ изменился (ввод, вставка, автоисправление): строка — в очередь сцены. Та же, что сессия уже знает, —
  /// не правка: уведомление UIKit после commit'а, записанного в resume, или unmark без смены строки.
  func edited(_ text: String) {
    guard let scene, text != last else { return }
    seq &+= 1
    last = text
    scene.dispatch(TextEdit(field: field, session: id, seq: seq, basis: generation, text: text))
  }

  /// Пришёл patch: текст для документа или nil — документ не трогать. Новое поколение — замена: документ идёт к ней
  /// поверх любых правок. Иначе это подтверждение правок, и оно пишется, только если UIActor разобрал последнюю
  /// правку этой сессии (у новой сессии без правок — любую): старое эхо, и пустое тоже, новый ввод не перетирает.
  /// Равную строку не присваивать — это сбросило бы выделение.
  func patch(_ c: TextFieldContent, document: String) -> String? {
    if c.generation != generation {
      generation = c.generation
    } else if c.session == id ? c.seq != seq : seq != 0 {
      return nil
    }
    guard c.text != document else { return nil }
    last = c.text
    return c.text
  }

  /// Пришёл patch. Идёт composition (marked text, Writing Tools) — отложить его целиком, последний: ради эха документ и
  /// выделение не трогаются, замена или нормализация ляжет на её конце. nil — сейчас ничего не применять.
  func admit(_ c: TextFieldContent, composing: Bool) -> TextFieldContent? {
    if composing {
      pending = c
      return nil
    }
    pending = nil
    return c
  }

  /// Composition могла кончиться (unmark, смена выделения, конец редактирования — строка при этом могла не смениться):
  /// отложенный patch — один раз; его эхо по-прежнему ограничено номером правки (patch). Документ сперва уходит
  /// правкой: commit, сменивший строку, UIKit объявляет выделением раньше правки — без этого эхо прежней marked-правки
  /// сочлось бы последним и вернуло старую строку поверх commit'а. Без отложенной замены остаётся результат UIKit;
  /// отложенная (новое поколение) побеждает commit. document читается, только когда есть отложенный.
  func resume(document: @autoclosure () -> String, composing: Bool) -> TextFieldContent? {
    guard !composing, let c = pending else { return nil }
    pending = nil
    edited(document())
    return c
  }

  /// Teardown: сессия больше ничего не шлёт и не применяет.
  func end() {
    scene = nil
    pending = nil
  }
}

#if !canImport(UIKit)
extension TextFieldContent {
  /// Без UIKit нативного документа нет (host Blink — только iOS): view — одна сессия, patch писать некуда.
  @MainActor func _makeView() -> AnyObject { TextFieldSession(self) }
  @MainActor func _updateView(_ view: AnyObject) {}
}
#endif
