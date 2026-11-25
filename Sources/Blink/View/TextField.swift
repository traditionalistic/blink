/// Поле ввода (план 25), как `TextField` SwiftUI: документ, IME, каретку и выделение ведёт системный view острова
/// (UITextField, вертикальное — UITextView), Blink — Binding, идентичность и раскладку. Правка уходит в Binding через
/// очередь сцены, ту же, что у жестов: тап после правки видит её текст. Заголовок — подпись поля и, без prompt, его
/// подсказка; prompt — простой текст подсказки. Ширина — предложенная; высота однострочного — строка поля,
/// вертикального — его строки в пределах `.lineLimit`, дальше текст прокручивается внутри.
public struct TextField: PrimitiveView {
  let title: String
  let text: Binding<String>
  let selection: Binding<TextSelection?>?
  let prompt: Text?
  let axis: Axis

  public init(_ title: String, text: Binding<String>, prompt: Text? = nil, axis: Axis = .horizontal) {
    self.init(title, text: text, selection: nil, prompt: prompt, axis: axis)
  }

  public init(_ title: String, text: Binding<String>, selection: Binding<TextSelection?>?,
              prompt: Text? = nil, axis: Axis = .horizontal) {
    self.title = title
    self.text = text
    self.selection = selection
    self.prompt = prompt
    self.axis = axis
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    if view.axis == .vertical {
      r.textInput(VerticalTextField.self, .vertical, title: view.title, prompt: view.prompt, text: view.text,
                  selection: view.selection)
    } else {
      r.textInput(Self.self, .field, title: view.title, prompt: view.prompt, text: view.text, selection: view.selection)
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
  let selection: Binding<TextSelection?>?

  public init(text: Binding<String>) { self.init(text: text, selection: nil) }

  public init(text: Binding<String>, selection: Binding<TextSelection?>?) {
    self.text = text
    self.selection = selection
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    r.textInput(Self.self, .editor, title: "", prompt: nil, text: view.text, selection: view.selection)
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
                                         text: Binding<String>, selection: Binding<TextSelection?>? = nil) {
    guard let islands, let scene = owner as? Scene else {
      preconditionFailure("\(Identity.self) вне Scene — у Reconciler нет IslandRegistry")
    }
    let (e, created) = match(Identity.self, node: .island) { TextFieldBox(islands, scene: scene) }
    let box = unsafeDowncast(store.boxes[Int(e)]!, to: TextFieldBox.self)
    if created {
      box.element = e
      box.field = store.issueID()
      scene.textFields[box.field] = box
    }
    let values = store.environments[Int(env)]
    box.binding = text
    box.selectionBinding = selection
    box.updateFocus(values[FocusRequestsKey.self])
    box.submitHandlers = values[SubmitHandlersKey.self]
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
  /// id в Scene.textFields: правка из очереди сцены находит владельца по нему.
  var field: UInt32 = 0
  /// Свой элемент: правка пересобирает его — patch уходит и без инвалидации чужого состояния.
  var element = ElementStore.none
  var binding = Binding<String>.constant("")
  private weak var scene: Scene?
  var selectionBinding: Binding<TextSelection?>?
  var submitHandlers: [SubmitBox] = []
  private var selectionValue: (selection: TextSelection, text: String)?
  private var focus: [FocusRequest] = []
  var setup = TextFieldSetup()
  private var text = ""
  private var generation: UInt64 = 0
  private var acked = (session: UInt64(0), epoch: UInt64(0), seq: UInt64(0))
  /// Строка последней правки, которую getter сразу после setter'а не вернул: отверг, нормализовал или отстаёт
  /// (`Binding(get: { value }, set: onChange)` — value снят при body родителя, свежий будет после его пересборки).
  private var unconfirmed: String?

  init(_ registry: IslandRegistry, scene: Scene) {
    self.scene = scene
    super.init(registry)
  }

  /// Значение getter'а, отличное от модели, — программная замена (новое поколение): правки документа, сделанные до неё,
  /// её не отменят. Исключение — значение, равное неподтверждённой правке: это getter догнал setter, а не программа;
  /// модель принимает его без нового поколения, и patch остаётся эхом, ограниченным номером правки. Пределы: запись
  /// программой ровно этой строки, пока подтверждения нет, тоже примется эхом (не перебьёт ввод, сделанный после неё);
  /// присваивание прежнего значения не заметить вовсе.
  func adopt(_ value: String) {
    guard value != text || (selectionBinding != nil && !value.utf8.elementsEqual(text.utf8)) else { return }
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
    guard e.session > acked.session || (e.session == acked.session && e.epoch >= acked.epoch && e.seq > acked.seq)
    else { return }
    adopt(binding.wrappedValue)
    if e.basis == generation {
      if e.changedText {
        unconfirmed = e.text
        binding.wrappedValue = e.text
        text = binding.wrappedValue
        if text == e.text { unconfirmed = nil }
      }
      guard scene.textFields[field] === self else { return }
      if let selectionBinding, text.utf8.elementsEqual(e.text.utf8), let offsets = e.selection,
         let selection = TextSelection(offsets, in: text), selectionBinding.wrappedValue != selection {
        selectionValue = (selection, text)
        selectionBinding.wrappedValue = selection
      }
    }
    acked = (e.session, e.epoch, e.seq)
    guard scene.textFields[field] === self else { return }   // setter убрал поле из дерева
    scene.invalidate(element: element)
  }

  func updateFocus(_ requests: [FocusRequest]) {
    for old in focus where !requests.contains(where: { $0.target === old.target }) {
      old.target.update(field, nil, false, old.target.request.revision)
    }
    focus = requests
  }

  func focused(_ event: TextFocusEvent) {
    let valid = event.requests.filter { request in
      focus.contains { $0.target === request.target } && request.revision == request.target.request.revision
    }
    if event.focused {
      var groups: Set<UInt64> = []
      for request in valid.reversed() where groups.insert(request.target.group).inserted {
        let preferred = valid.last { $0.target.group == request.target.group && $0.wanted } ?? request
        preferred.target.update(field, event.session, true, preferred.revision)
      }
    } else {
      for request in valid { request.target.update(field, event.session, false, request.revision) }
    }
  }

  func submit(_ event: TextSubmission, in scene: Scene) {
    guard let activation = event.activation else {
      for handler in submitHandlers where handler.triggers.contains(.text) {
        guard scene.textFields[field] === self else { return }
        handler.action?()
      }
      return
    }

    adopt(binding.wrappedValue)
    let targetStillMatches = focus.contains { $0.target === activation.descriptor.focus }
    let accepts = activation.basis == generation && targetStillMatches
    let submitted = text
    if activation.descriptor.clears {
      guard activation.session > acked.session || (activation.session == acked.session &&
        activation.epoch > acked.epoch && activation.seq > acked.seq) else { return }
      acked = (activation.session, activation.epoch, activation.seq)
      if accepts {
        unconfirmed = nil
        binding.wrappedValue = ""
        text = binding.wrappedValue
        if text.isEmpty {
          if let selectionBinding, let selection = TextSelection(0..<0, in: text),
             scene.textFields[field] === self {
            selectionValue = (selection, text)
            selectionBinding.wrappedValue = selection
          }
        } else {
          generation &+= 1
          #if DEBUG
          print("Blink Send: the text binding rejected the empty draft")
          #endif
        }
      }
      guard scene.textFields[field] === self else { return }
      scene.invalidate(element: element)
    }
    guard accepts, let gesture = scene.elements.gestures[activation.gesture] as? SubmitGestureBox,
          gesture.activation == activation.descriptor else { return }
    gesture.action?(submitted)
  }

  override func willFree() {
    scene?.textFields[field] = nil
    updateFocus([])
    super.willFree()
  }

  /// Пересборка своего элемента после правки (родитель не пересобирался): getter — окончательный, patch — в реестр.
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    guard let scene = r.owner as? Scene else { preconditionFailure("TextField вне Scene") }
    adopt(binding.wrappedValue)
    registry.update(id, content(scene))
    r.finish(e)
  }

  func content(_ scene: Scene) -> TextFieldContent {
    var selection: Range<Int>?
    if let requested = selectionBinding?.wrappedValue {
      if selectionValue?.selection != requested { selectionValue = (requested, text) }
      if selectionValue?.text.utf8.elementsEqual(text.utf8) == true { selection = requested.offsets(in: text) }
    } else {
      selectionValue = nil
    }
    return TextFieldContent(field: field, setup: setup, text: text, generation: generation, session: acked.session,
                            epoch: acked.epoch, seq: acked.seq, scene: scene, focus: focus.map { $0.target.request },
                            tracksSelection: selectionBinding != nil, selection: selection)
  }
}

/// Правка нативного документа (main → UIActor очередью сцены, план 25): строка снята на main до постановки.
struct TextEdit: Sendable {
  let field: UInt32
  /// Сессия и номер правки в ней.
  let session: UInt64
  let epoch: UInt64
  let seq: UInt64
  /// Поколение модели, на котором стоял документ, когда его правили.
  let basis: UInt64
  let text: String
  let changedText: Bool
  let selection: Range<Int>?
}

/// Значение острова поля — patch, который UIActor отдаёт main'у: настройка, текст модели, её поколение и последняя
/// обработанная правка (сессия и номер). Сцена — слабо: реестр живёт в ней, а view может её пережить.
struct TextFieldContent: _Island {
  let field: UInt32
  let setup: TextFieldSetup
  let text: String
  let generation: UInt64
  let session: UInt64
  let epoch: UInt64
  let seq: UInt64
  weak let scene: Scene?
  let focus: [FocusRequest]
  let tracksSelection: Bool
  let selection: Range<Int>?
}

/// Native-сессия поля (main, план 25): одна на view, созданный host'ом (reattach — новая), со своим id — не индексом
/// элемента, который переиспользуется. Нумерует правки документа и решает, писать ли patch в документ. Владельца не
/// держит (только id поля), сцену — слабо: view, переживший teardown, поле или сцену, ничего не шлёт.
@MainActor final class TextFieldSession {
  private static var issued: UInt64 = 0
  let id: UInt64
  let field: UInt32
  private(set) weak var scene: Scene?
  /// Номер последней правки этой сессии.
  private var seq: UInt64 = 0
  private var epoch: UInt64 = 0
  /// Поколение модели, на котором стоит документ; правка несёт его.
  private var generation: UInt64
  /// Patch, отложенный до конца composition (последний пришедший).
  private var pending: TextFieldContent?
  /// Строка документа, какой сессия знает её последней: отправленная правкой или записанная patch'ем.
  private var last = ""
  private var lastSelection: Range<Int>?
  var tracksSelection = false
  var focus: [FocusRequest] = []
  var handledFocus: [UInt64: UInt64] = [:]
  var writing = false

  init(_ c: TextFieldContent) {
    Self.issued &+= 1
    id = Self.issued
    field = c.field
    scene = c.scene
    generation = c.generation
  }

  /// Документ изменился (ввод, вставка, автоисправление): строка — в очередь сцены. Та же, что сессия уже знает, —
  /// не правка: уведомление UIKit после commit'а, записанного в resume, или unmark без смены строки.
  func edited(_ text: String, selection: Range<Int>? = nil) {
    let changed = text != last || (tracksSelection && !text.utf8.elementsEqual(last.utf8))
    guard let scene, changed || (tracksSelection && selection != lastSelection) else { return }
    seq &+= 1
    last = text
    lastSelection = selection
    scene.dispatch(TextEdit(field: field, session: id, epoch: epoch, seq: seq, basis: generation, text: text,
                            changedText: changed, selection: selection))
  }

  func focused(_ focused: Bool) {
    guard !focus.isEmpty else { return }
    scene?.dispatch(TextFocusEvent(field: field, session: id, focused: focused, requests: focus))
  }

  func submit() { scene?.dispatch(TextSubmission(field: field)) }

  func targets(_ descriptor: SubmitActivation) -> Bool {
    scene != nil && focus.contains { $0.target === descriptor.focus }
  }

  func activate(_ descriptor: SubmitActivation, gesture: UInt32) -> Bool {
    guard let scene, targets(descriptor) else { return false }
    if descriptor.clears {
      seq &+= 1
      epoch &+= 1
      last = ""
      lastSelection = tracksSelection ? 0..<0 : nil
    }
    let activation = TextSubmission.Activation(gesture: gesture, descriptor: descriptor, session: id, epoch: epoch,
                                               seq: seq, basis: generation)
    scene.dispatch(TextSubmission(field: field, activation: activation))
    return true
  }

  func rememberSelection(_ offsets: Range<Int>?) { lastSelection = offsets }

  /// Пришёл patch: текст для документа или nil — документ не трогать. Новое поколение — замена: документ идёт к ней
  /// поверх любых правок. Иначе это подтверждение правок, и оно пишется, только если UIActor разобрал последнюю
  /// правку этой сессии (у новой сессии без правок — любую): старое эхо, и пустое тоже, новый ввод не перетирает.
  /// Равную строку не присваивать — это сбросило бы выделение.
  func patch(_ c: TextFieldContent, document: String) -> String? {
    guard accepts(c) else { return nil }
    generation = c.generation
    last = c.text
    return c.text != document || (tracksSelection && !c.text.utf8.elementsEqual(document.utf8)) ? c.text : nil
  }

  func accepts(_ c: TextFieldContent) -> Bool {
    c.generation > generation || (c.generation == generation &&
      (c.session == id ? c.epoch == epoch && c.seq == seq : seq == 0))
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
  func resume(document: @autoclosure () -> String, composing: Bool,
              selection: @autoclosure () -> Range<Int>? = nil) -> TextFieldContent? {
    guard !composing, let c = pending else { return nil }
    pending = nil
    edited(document(), selection: selection())
    return c
  }

  /// Teardown: сессия больше ничего не шлёт и не применяет.
  func end() {
    scene = nil
    pending = nil
    focus = []
    handledFocus = [:]
  }
}

#if !canImport(UIKit)
extension TextFieldContent {
  /// Без UIKit нативного документа нет (host Blink — только iOS): view — одна сессия, patch писать некуда.
  @MainActor func _makeView() -> AnyObject { TextFieldSession(self) }
  @MainActor func _updateView(_ view: AnyObject) {}
}
#endif
