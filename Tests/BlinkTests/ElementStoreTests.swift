import Testing
@testable import Blink

private struct A {}; private struct B {}

@Test @UIActor func elementLinksInsertDetachRemove() {
  var s = ElementStore()
  let idA = ObjectIdentifier(A.self), idB = ObjectIdentifier(B.self)
  let root = s.make(typeID: idA, node: 7, box: nil, env: 0)
  let x = s.make(typeID: idB, node: RenderTree.none, box: nil, env: 0)
  let y = s.make(typeID: idB, node: 3, box: nil, env: 0)
  let z = s.make(typeID: idA, node: RenderTree.none, box: nil, env: 0)
  s.insertChild(y, into: root, after: ElementStore.none)
  s.insertChild(x, into: root, after: ElementStore.none)
  s.insertChild(z, into: root, after: y)
  #expect(s.children(of: root) == [x, y, z])
  #expect(s.elements[Int(root)].firstChild == x && s.elements[Int(root)].lastChild == z)
  #expect(s.elements[Int(y)].parent == root && s.elements[Int(y)].typeID == idB && s.elements[Int(y)].node == 3)
  #expect(s.count == 4)

  s.detach(y)
  #expect(s.children(of: root) == [x, z] && s.elements[Int(y)].parent == ElementStore.none && s.count == 4)
  s.insertChild(y, into: z, after: ElementStore.none)
  #expect(s.children(of: z) == [y])

  s.remove(z)                                   // z и его ребёнок y во freeList, дети раньше родителя
  #expect(s.children(of: root) == [x] && s.freeList == [y, z] && s.count == 2)
  let reused = s.make(typeID: idA, node: RenderTree.none, box: nil, env: 0)
  #expect(reused == z && s.elements[Int(reused)].flags == .needsBuild && s.elements[Int(reused)].firstChild == ElementStore.none)
}

@Test @UIActor func markNeedsBuildPropagatesAndStopsEarly() {
  var s = ElementStore()
  let id = ObjectIdentifier(A.self)
  let root = s.make(typeID: id, node: RenderTree.none, box: nil, env: 0)
  let mid = s.make(typeID: id, node: RenderTree.none, box: nil, env: 0)
  let leaf = s.make(typeID: id, node: RenderTree.none, box: nil, env: 0)
  s.insertChild(mid, into: root, after: ElementStore.none); s.insertChild(leaf, into: mid, after: ElementStore.none)
  for e in [root, mid, leaf] { s.elements[Int(e)].flags = [] }
  s.markNeedsBuild(leaf)
  #expect(s.elements[Int(leaf)].flags == .needsBuild)
  #expect(s.elements[Int(mid)].flags == .hasDirtyChild && s.elements[Int(root)].flags == .hasDirtyChild)
  #expect(s.isDirty(root) && s.isDirty(mid))
  s.elements[Int(root)].flags = []                 // предок «случайно» чист — ранний выход на mid не должен туда дойти
  s.markNeedsBuild(leaf)
  #expect(s.elements[Int(root)].flags == [])       // ранний выход на mid (уже помечен): это и есть инвариант «помечен ⇒ все предки помечены»
}

@Test @UIActor func environmentsStartWithDefaultSlot() {
  var s = ElementStore()
  #expect(s.environments.count == 1)
  let slot = s.pushEnvironment(EnvironmentValues())
  #expect(slot == 1 && s.environments.count == 2)
}
