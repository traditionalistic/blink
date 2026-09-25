import Testing
@testable import Blink

@UIActor private final class Clock { var now = 0.0 }

/// Полоса 40, прижатая к низу пробелом: едет вверх вместе с клавиатурой.
private struct Pinned: View {
  var body: some View {
    VStack(spacing: 0) {
      Spacer()
      Rectangle(fill: .white).frame(height: 40)
    }
  }
}

@Test @UIActor func keyboardInsetShrinksRootAndAnimates() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 400))
  s.clock = { clock.now }
  s.setContent(Pinned()); s.commit()
  let bar = { Int(s.tree.children(of: s.tree.children(of: s.root)[0])[1]) }
  #expect(s.tree.frames[bar()].origin.y == 360)
  s.setKeyboardInset(300, duration: 0.25)
  s.commit()                                                           // t = 0: ещё внизу, но кадры уже просит
  #expect(s.tree.frames[bar()].origin.y == 360 && s.source.isAnimating)
  clock.now = 0.125; s.commit()
  let mid = s.tree.frames[bar()].origin.y
  #expect(mid < 360 && mid > 60)
  clock.now = 0.3; s.commit()
  #expect(s.tree.frames[bar()].origin.y == 60 && s.keyboardInset == 300 && !s.source.isAnimating)
  #expect(s.commit() == false)                                         // осела — тихо
  s.setKeyboardInset(0, duration: 0)
  s.commit()
  #expect(s.tree.frames[bar()].origin.y == 360 && s.keyboardInset == 0)
}
