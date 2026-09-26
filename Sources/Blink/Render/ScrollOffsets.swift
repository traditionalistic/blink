import Synchronization

/// Смещения скроллов (решение 2). Правда — UIScrollView на main, он пишет сюда на каждом сдвиге; render thread читает
/// в начале кадра, UIActor — в начале commit. Ключ — ScrollPayload.id. `version` растёт на каждой записи, меняющей
/// таблицу: по ней render thread перерисовывает кадр без нового snapshot'а (спек §3: скролл не ждёт UIActor).
/// К смещению main пишет поправку UIActor, которую уже применил (решение 3 плана 13); эффективное смещение под
/// snapshot или дерево с поправкой `shift` — смещение main'а плюс ещё не применённое `shift − запись.shift`.
public final class ScrollOffsets: Sendable {
  private struct Entry: Equatable {
    var offset: SIMD2<Double>
    var shift: SIMD2<Double>
  }
  private struct State {
    var byID: [UInt32: Entry] = [:]
    var version: UInt64 = 0
  }
  private let state = Mutex(State())

  public init() {}

  /// Main: смещение UIScrollView и накопленная поправка, которую он уже применил. true — запись изменилась.
  @discardableResult
  public func set(_ id: UInt32, _ o: SIMD2<Double>, shift: SIMD2<Double> = .zero) -> Bool {
    state.withLock { s in
      let e = Entry(offset: o, shift: shift)
      guard s.byID[id] != e else { return false }
      s.byID[id] = e
      s.version &+= 1
      return true
    }
  }

  /// Скролл удалён из дерева (Scene по RenderTree.freedScrollIDs).
  public func remove(_ id: UInt32) {
    state.withLock { s in
      if s.byID.removeValue(forKey: id) != nil { s.version &+= 1 }
    }
  }

  public var version: UInt64 { state.withLock { $0.version } }

  /// Смещение main'а как есть.
  public func offset(_ id: UInt32) -> SIMD2<Double>? { state.withLock { $0.byID[id]?.offset } }

  /// Смещение под поправку `shift` (дерево UIActor'а, snapshot): плюс то, чего main ещё не применил.
  public func offset(_ id: UInt32, shift: SIMD2<Double>) -> SIMD2<Double>? {
    state.withLock { s in s.byID[id].map { $0.offset + (shift - $0.shift) } }
  }

  /// Сдвиг op-пространства (эффективное смещение − anchor) на каждый скролл snapshot'а, под одним замком. Скролла нет в
  /// таблице (main ещё не завёл UIScrollView) — смещение, под которое делал culling UIActor. Без аллокаций, если у
  /// `out` хватает capacity. Возвращает версию, с которой прочитано.
  public func deltas(for scrolls: ContiguousArray<FrameSnapshot.ScrollInfo>, into out: inout ContiguousArray<SIMD2<Float>>) -> UInt64 {
    state.withLock { s in
      out.removeAll(keepingCapacity: true)
      var i = 0
      while i < scrolls.count {
        let info = scrolls[i]
        let o = s.byID[info.id].map { $0.offset + (info.shift - $0.shift) } ?? info.offset
        out.append(info.delta(o))
        i += 1
      }
      return s.version
    }
  }
}
