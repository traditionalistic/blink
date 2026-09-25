import Testing
@testable import Blink

@Test func textStylesScaleWithDynamicType() {
  #expect(Font.body.resolved(for: .large) == Font(size: 17, weight: 400))
  #expect(Font.body.resolved(for: .accessibility5).size == 53 && Font.body.resolved(for: .xSmall).size == 14)
  #expect(Font.headline.weight == 600 && Font.headline.resolved(for: .xxxLarge) == Font(size: 23, weight: 600))
  #expect(Font.caption2.resolved(for: .accessibility5).size == 40 && Font.largeTitle.resolved(for: .large).size == 34)
}

@Test func fixedSizeIgnoresDynamicTypeAndCustomScalesLikeItsStyle() {
  #expect(Font(size: 20).resolved(for: .accessibility5) == Font(size: 20))
  #expect(Font.system(size: 20).textStyle == nil)
  #expect(Font(size: 34, weight: 700, relativeTo: .body).resolved(for: .accessibility5) == Font(size: 106, weight: 700))
}

@Test @UIActor func textReshapesWhenDynamicTypeChanges() {
  let s = Scene(viewport: SIMD2(400, 400))
  s.setContent(VStack { Text("Blink") })
  s.commit()
  let text = { s.tree.children(of: s.tree.children(of: s.root)[0])[0] }
  let before = s.tree.frames[Int(text())].size
  s.updateEnvironment { $0.dynamicTypeSize = .accessibility5 }
  s.commit()
  let after = s.tree.frames[Int(text())].size
  #expect(after.x > before.x * 2.5 && after.y > before.y * 2.5)                  // 53 / 17 ≈ 3.1
  s.setContent(VStack { Text("Blink").font(.system(size: 17)) })
  s.commit()
  #expect(s.tree.frames[Int(text())].size == before)                             // фиксированный не растёт
}
