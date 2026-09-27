import Testing
@testable import Blink

private typealias Item = FrameSnapshot.AccessibilityItem

@UIActor private func scene<V: View>(_ v: V) -> Scene {
  let s = Scene(viewport: SIMD2(200, 400))
  s.enableAccessibility()
  s.setContent(v)
  s.commit()
  return s
}

/// Остров-заглушка без UIKit (как Probe в IslandTests.swift): для проверки диапазона модального достаточно записи
/// `.island`, содержимое view не важно.
private final class DummyView {}
private struct Probe: _Island {
  @MainActor func _makeView() -> AnyObject { DummyView() }
  @MainActor func _updateView(_ view: AnyObject) {}
}

/// Контроллерское решение 5 плана 18: единственный трейт `.isModal` — как одинокий `.accessibilityIdentifier` или
/// `.escape`: нода-контейнер, не элемент, — иначе оверлей слился бы в один элемент, и внутри ничего было бы не
/// сфокусировать. Совмещённый с действием — тоже контейнер; совмещённый с подписью (или другим трейтом) — элемент.
@Test @UIActor func isModalAloneIsAContainerCombinedIsAnElement() {
  let alone = scene(VStack { Text("a"); Text("b") }.accessibilityAddTraits(.isModal))
  #expect(alone.source.snapshot.accessibility.map(\.kind) == [.container, .element, .element])
  #expect(Item.resolve(alone.source.snapshot.accessibility).map(\.props.label) == ["a", "b"])   // контейнер не в ответе

  let withEscape = scene(VStack { Text("a") }.accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal))
  #expect(withEscape.source.snapshot.accessibility.map(\.kind) == [.container, .element])

  let withLabel = scene(VStack { Text("a") }.accessibilityLabel("Menu").accessibilityAddTraits(.isModal))
  #expect(withLabel.source.snapshot.accessibility.map(\.kind) == [.element])
  #expect(withLabel.source.snapshot.accessibility[0].props.traits.contains(.isModal))
}

/// Модальный фильтр (решение 5 плана 18): последняя в pre-order модальная запись — та, чьё поддерево host отдаёт
/// VoiceOver; escape внутри неё достаёт элементы даже сквозь границу скролла (как в задаче 2).
@Test @UIActor func modalRangeKeepsOnlyTheLastModalSubtree() throws {
  let s = scene(VStack {
    Text("лента")
    VStack { Text("тост") }.accessibilityAddTraits(.isModal)                    // ранний оверлей — не последний
    VStack {
      Text("меню")
      ScrollView { Text("пункт") }.frame(height: 40)
    }.accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal)          // последний — открыт VoiceOver
  })
  let items = s.source.snapshot.accessibility
  let range = try #require(Item.modalRange(items))
  #expect(items[range.lowerBound].kind == .container && items[range.lowerBound].props.traits.contains(.isModal))
  #expect(range.upperBound == items.count)
  let r = Item.resolve(items, in: range)
  #expect(r.map(\.kind) == [.element, .scroll, .element])
  #expect(r.filter { $0.kind == .element }.map(\.props.label) == ["меню", "пункт"])
  // Наследование escape сквозь границу скролла — как в задаче 2, но теперь в отфильтрованном диапазоне.
  #expect(r.filter { $0.kind == .element }.map { $0.props.actions.map(\.kind) } == [[.escape], [.escape]])
}

/// Без модальных записей диапазон не найден, и `resolve(_:in:)` без range даёт то же, что старый `resolve(_:)`.
@Test @UIActor func noModalGivesNilRangeAndFullResolve() {
  let s = scene(VStack { Text("a"); Text("b") })
  let items = s.source.snapshot.accessibility
  #expect(Item.modalRange(items) == nil)
  #expect(Item.resolve(items, in: nil).map(\.props.label) == Item.resolve(items).map(\.props.label))
}

/// Остров и скролл вне модального поддерева не входят в него (решение 5 плана 18): host их не отдаст VoiceOver.
/// Внутри — острова остаются как обычно.
@Test @UIActor func modalRangeHidesIslandsAndScrollsOutsideIt() throws {
  let s = scene(VStack {
    Probe().frame(width: 20, height: 20)
    ScrollView { Text("вне") }.frame(height: 30)
    VStack {
      Text("меню")
      Probe().frame(width: 20, height: 20)
    }.accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal)
  })
  let items = s.source.snapshot.accessibility
  let range = try #require(Item.modalRange(items))
  let r = Item.resolve(items, in: range)
  #expect(r.map(\.kind) == [.element, .island])
}

/// Модальный внутри контента скролла (C1 ревью задачи 3): предок-скролл лежит до диапазона (visitScroll пишет его
/// запись перед контентом), и обычный обход её пропускает бы — но без неё зеркало предка выпало бы из достижимого
/// дерева хоста вместе со всем модальным поддеревом. `resolve` отдаёт его первой записью — обычной `.scroll`, до
/// содержимого диапазона; сосед по скроллу ("row") в диапазон не входит и в ответе не появляется.
@Test @UIActor func resolveKeepsTheEnclosingScrollChainOfANestedModal() throws {
  let s = scene(ScrollView {
    VStack {
      Text("row")
      VStack { Text("Меню") }.accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal)
    }
  })
  let items = s.source.snapshot.accessibility
  let range = try #require(Item.modalRange(items))
  let r = Item.resolve(items, in: range)
  #expect(r.map(\.kind) == [.scroll, .element])
  #expect(r[0].kind == .scroll && r[0].container == -1)          // предок — на верхнем уровне host'а
  #expect(r.filter { $0.kind == .element }.map(\.props.label) == ["Меню"])   // "row" снаружи диапазона отсутствует
}

/// Двухуровневая вложенность (C1, продолжение): оба скролла-предка приходят по порядку от внешнего к внутреннему,
/// каждый — обычной записью своего уровня, и хвост диапазона — по-прежнему только содержимое модального.
@Test @UIActor func resolveKeepsTwoLevelsOfEnclosingScrolls() throws {
  let s = scene(ScrollView {
    ScrollView {
      VStack { Text("Меню") }.accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal)
    }.frame(height: 40)
  })
  let items = s.source.snapshot.accessibility
  let range = try #require(Item.modalRange(items))
  let r = Item.resolve(items, in: range)
  #expect(r.map(\.kind) == [.scroll, .scroll, .element])
  #expect(r[0].container == -1 && r[1].container == r[0].index)   // внешний скролл держит внутренний
}

/// Оверлей частично за пределами viewport (M2 ревью задачи 3): `modalRange`/`resolve` не смотрят на геометрию —
/// culling решило это раньше и безусловно (контейнер вообще не проверяет clip), так что найденный уголок ничего не
/// меняет в диапазоне.
@Test @UIActor func modalRangeStillFindsAPartlyOffscreenModal() throws {
  let s = scene(
    Text("Меню").accessibilityAction(.escape) {}.accessibilityAddTraits(.isModal)
      .frame(width: 40, height: 40).offset(x: 190, y: 390)   // viewport 200×400: почти всё поддерево — за экраном
  )
  let items = s.source.snapshot.accessibility
  let range = try #require(Item.modalRange(items))
  #expect(Item.resolve(items, in: range).map(\.props.label) == ["Меню"])
}

/// Граница модального (F4 финального ревью, решение: срез): ни escape, ни magic tap внешнего контейнера внутрь
/// `.isModal`-оверлея без своих не наследуются — внешнее «назад» не должно срабатывать из меню, magic tap — за
/// компанию, ради простоты правила. Вне модального (без него) те же элементы их получили бы.
@Test @UIActor func escapeAndMagicTapDoNotCrossTheModalBoundary() throws {
  let s = scene(VStack {
    Text("лента")
    VStack { Text("меню") }.accessibilityAddTraits(.isModal)
  }.accessibilityAction(.escape) {}.accessibilityAction(.magicTap) {})
  let items = s.source.snapshot.accessibility
  #expect(Item.resolve(items).map { $0.props.actions.map(\.kind) } == [[.escape, .magicTap], [.escape, .magicTap]])
  let range = try #require(Item.modalRange(items))
  let r = Item.resolve(items, in: range)
  #expect(r.map(\.props.label) == ["меню"])
  #expect(r[0].props.actions.isEmpty)
}
