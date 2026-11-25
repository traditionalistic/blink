import Foundation

/// Бокс `Text` со ссылками (решение 5 плана 15): цель жеста (`GestureBox`, маска `.tap`) на каждую ссылку, в порядке
/// `ShapedText.linkTargets`. Только у текста со ссылками: простой `Text` бокса не держит (элемент без аллокации, как
/// до плана 15); ссылки пропали — бокс снимается. Цели зарегистрированы всегда, а в дерево (`linkIDs`) выходят, только
/// пока над текстом есть `.onLinkTap` или явно заданное `openURL`.
final class TextLinksBox: ElementBox {
  var links: ContiguousArray<GestureBox> = []
  /// Цель ссылки k; `links[k].on.tap` читает её отсюда в момент тапа.
  var targets: ContiguousArray<String> = []
  /// Имя действия accessibility ссылки k (решение 4 плана 18): «Ссылка: <видимый текст>».
  var names: ContiguousArray<String> = []
  var opener: LinkTapBox?
  var openURL: OpenURLAction?

  var isInteractive: Bool { opener != nil || openURL != nil }

  func tap(_ index: Int) {
    let target = targets[index]
    if let opener { opener.handler(target) }
    else if let openURL, let url = URL(string: target), url.scheme != nil { openURL(url) }
  }
}

extension Reconciler {
  /// Ссылки текста e с нодой n (решение 5 плана 15): уникальные цели спанов в порядке первого появления — тот же
  /// порядок, что у шейпера (`ShapedText.linkTargets`, спаны обрезаются по строке так же), так что `linkIDs[k]` — цель
  /// `linkTargets[k]`. Недостающие GestureBox заводятся и регистрируются, лишние снимаются с реестра; id и действия
  /// accessibility (`linkActions`, решение 4 плана 18) — в payload текста (`setTextLinks`), только когда набор целей,
  /// видимый текст ссылки или наличие маршрута изменились. Тап использует последний маршрут из окружения текста.
  /// walk false — props те же, что на прошлом reconcile (`setText` не писал): цели бокса уже им соответствуют, обход
  /// спанов пропускается. Маршрут проверяется при каждом reconcile, потому что он зависит от окружения.
  mutating func textLinks(_ e: Int32, _ n: Int32, _ props: TextProps, walk: Bool) {
    var box = store.boxes[Int(e)].map { unsafeDowncast($0, to: TextLinksBox.self) }
    var k = walk ? 0 : box?.links.count ?? 0, length = -1, changed = false
    var i = walk ? 0 : props.spans.count
    while i < props.spans.count {
      defer { i += 1 }
      guard let target = props.spans[i].attributes.link else { continue }
      if length < 0 { length = props.string.utf16.count }
      let range = props.spans[i].range
      guard max(0, range.lowerBound) < min(length, range.upperBound) else { continue }
      if let b = box, b.targets[..<k].contains(target) { continue }
      let b: TextLinksBox
      if let box { b = box } else { b = TextLinksBox(); box = b; store.boxes[Int(e)] = b }
      let name = "Ссылка: " + Self.linkText(props, from: i, length: length)
      if k < b.links.count {
        if b.targets[k] != target { b.targets[k] = target }
        if b.names[k] != name { b.names[k] = name; changed = true }
      } else {
        let g = GestureBox()
        store.register(g)
        let index = k
        g.on.tap = { [weak b] in b?.tap(index) }
        b.links.append(g); b.targets.append(target); b.names.append(name)
        changed = true
      }
      k += 1
    }
    guard let b = box else { return }
    let values = store.environments[Int(env)]
    let route = values.textLinkRoute
    let opener = route.id == 0 ? nil : store.boxes[Int(route.element)] as? LinkTapBox
    let had = b.isInteractive
    b.opener = opener?.id == route.id ? opener : nil
    b.openURL = b.opener == nil ? values.inlineOpenURL : nil
    if b.isInteractive != had { changed = true }
    while b.links.count > k {
      store.gestures[b.links.removeLast().id] = nil; b.targets.removeLast(); b.names.removeLast(); changed = true
    }
    guard changed else { return }
    if !b.isInteractive {
      tree.setTextLinks(n, [], actions: [])
    } else {
      tree.setTextLinks(n, ContiguousArray(b.links.lazy.map(\.id)), actions: ContiguousArray(zip(b.links, b.names).lazy.map {
        AccessibilityActionRef(kind: .named($1), id: $0.id)
      }))
    }
    if k == 0 { store.boxes[Int(e)] = nil }
  }

  /// Видимый текст ссылки спана `first` (решение 4 плана 18): он и примыкающие за ним спаны той же цели
  /// (`[**жирная** ссылка](url)` — несколько спанов), в пределах строки. Повтор цели дальше в тексте — не в имени.
  /// ponytail: префикс «Ссылка: » не локализован; апгрейд — строка из окружения/бандла приложения.
  static func linkText(_ props: TextProps, from first: Int, length: Int) -> String {
    let target = props.spans[first].attributes.link
    var end = props.spans[first].range.upperBound
    var j = first + 1
    while j < props.spans.count, props.spans[j].range.lowerBound == end, props.spans[j].attributes.link == target {
      end = props.spans[j].range.upperBound
      j += 1
    }
    let u = props.string.utf16
    let lo = u.index(u.startIndex, offsetBy: max(0, props.spans[first].range.lowerBound))
    return String(props.string[lo..<u.index(u.startIndex, offsetBy: min(length, end))])
  }
}
