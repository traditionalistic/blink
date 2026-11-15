#if canImport(UIKit)
import UIKit
#endif

/// Однострочное поле ввода (план 25), как `TextField(_:text:)` SwiftUI: документ, IME, каретку и выделение ведёт
/// системный UITextField острова, Blink — Binding, идентичность и раскладку. Правка уходит в Binding через очередь
/// сцены, ту же, что у жестов: тап после правки видит её текст. Ширина — предложенная, высота — строка поля.
public struct TextField: PrimitiveView {
  let title: String
  let text: Binding<String>

  public init(_ title: String, text: Binding<String>) {
    self.title = title
    self.text = text
  }

  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    guard let islands = r.islands, let scene = r.owner as? Scene else {
      preconditionFailure("TextField вне Scene — у Reconciler нет IslandRegistry")
    }
    let (e, created) = r.match(Self.self, node: .island) { TextFieldBox(islands) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: TextFieldBox.self)
    if created {
      box.element = e
      r.store.register(box)
    }
    box.binding = view.text
    box.title = view.title
    box.adopt(view.text.wrappedValue)
    r.islandLeaf(e, box, box.content(scene), created: created)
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
  var title = ""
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
    TextFieldContent(field: field, title: title, text: text, generation: generation, session: acked.session,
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

/// Значение острова поля — patch, который UIActor отдаёт main'у: заголовок, текст модели, её поколение и последняя
/// обработанная правка (сессия и номер). Сцена — слабо: реестр живёт в ней, а view может её пережить.
struct TextFieldContent: _Island {
  let field: UInt32
  let title: String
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

  init(_ c: TextFieldContent) {
    Self.issued &+= 1
    id = Self.issued
    field = c.field
    scene = c.scene
    generation = c.generation
  }

  /// Документ изменился (ввод, вставка, автоисправление): строка — в очередь сцены.
  func edited(_ text: String) {
    guard let scene else { return }
    seq &+= 1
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
    return c.text == document ? nil : c.text
  }

  /// Teardown: сессия больше ничего не шлёт.
  func end() { scene = nil }
}

#if canImport(UIKit)
/// UITextField поля, сессия — в нём. `.editingChanged` — UIAction, а не target-action: та идёт через UIApplication и
/// без неё (тесты без host-приложения) не доходит. Действие поле держит само — оно ловит поле слабо.
final class NativeTextField: UITextField {
  static let editAction = UIAction.Identifier("dev.blink.textField.edited")
  let session: TextFieldSession

  init(_ c: TextFieldContent) {
    session = TextFieldSession(c)
    super.init(frame: .zero)
    text = c.text
    placeholder = c.title
    addAction(UIAction(identifier: Self.editAction) { [weak self] _ in
      guard let self else { return }
      session.edited(text ?? "")
    }, for: .editingChanged)
  }

  required init?(coder: NSCoder) { fatalError("NativeTextField: только программно") }
}

extension TextFieldContent: UIViewRepresentable {
  @MainActor func makeUIView() -> NativeTextField { NativeTextField(self) }

  @MainActor func updateUIView(_ f: NativeTextField) {
    if f.placeholder != title { f.placeholder = title }
    if let t = f.session.patch(self, document: f.text ?? "") { f.text = t }
  }

  /// Ширина — предложенная, высота — строка поля по его шрифту.
  @MainActor func sizeThatFits(_ proposal: SIMD2<Float>, uiView f: NativeTextField) -> SIMD2<Float>? {
    let h = f.sizeThatFits(CGSize(width: CGFloat(proposal.x), height: .greatestFiniteMagnitude)).height
    return SIMD2(proposal.x, Float(h.rounded(.up)))
  }

  /// Teardown (поле удалено, host отцеплен): фокус отдан, затем сессия молчит и действие снято. Фокус — первым:
  /// уходя, UIKit может дописать документ (принять автоисправление, завершить marked text) — эта правка ещё
  /// уходит живому владельцу.
  @MainActor static func dismantleUIView(_ f: NativeTextField) {
    f.resignFirstResponder()
    f.session.end()
    f.removeAction(identifiedBy: NativeTextField.editAction, for: .editingChanged)
  }
}
#else
extension TextFieldContent {
  /// Без UIKit нативного документа нет (host Blink — только iOS): view — одна сессия, patch писать некуда.
  @MainActor func _makeView() -> AnyObject { TextFieldSession(self) }
  @MainActor func _updateView(_ view: AnyObject) {}
}
#endif
