import Synchronization

/// Смещения скроллов (решение 2). Правда — UIScrollView на main, он пишет сюда на каждом сдвиге; render thread читает
/// в начале кадра, UIActor — в начале commit. Ключ — ScrollPayload.id. `version` растёт на каждой записи, меняющей
/// таблицу: по ней render thread перерисовывает кадр без нового snapshot'а (спек §3: скролл не ждёт UIActor).
public final class ScrollOffsets: Sendable {
  private struct State {
    var byID: [UInt32: SIMD2<Double>] = [:]
    var version: UInt64 = 0
  }
  private let state = Mutex(State())

  public init() {}

  public func set(_ id: UInt32, _ o: SIMD2<Double>) {
    state.withLock { s in
      guard s.byID[id] != o else { return }
      s.byID[id] = o
      s.version &+= 1
    }
  }

  /// Скролл удалён из дерева (Scene по RenderTree.freedScrollIDs).
  public func remove(_ id: UInt32) {
    state.withLock { s in
      if s.byID.removeValue(forKey: id) != nil { s.version &+= 1 }
    }
  }

  public var version: UInt64 { state.withLock { $0.version } }

  public func offset(_ id: UInt32) -> SIMD2<Double>? { state.withLock { $0.byID[id] } }

  /// Сдвиг op-пространства (текущее смещение − anchor) на каждый скролл snapshot'а, под одним замком. Скролла нет в
  /// таблице (main ещё не завёл UIScrollView) — смещение, под которое делал culling UIActor. Без аллокаций, если у
  /// `out` хватает capacity. Возвращает версию, с которой прочитано.
  public func deltas(for scrolls: ContiguousArray<FrameSnapshot.ScrollInfo>, into out: inout ContiguousArray<SIMD2<Float>>) -> UInt64 {
    state.withLock { s in
      out.removeAll(keepingCapacity: true)
      var i = 0
      while i < scrolls.count {
        let info = scrolls[i]
        out.append(info.delta(s.byID[info.id] ?? info.offset))
        i += 1
      }
      return s.version
    }
  }
}
