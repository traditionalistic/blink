import Synchronization

/// Смещения скроллов (решение 2). Правда — UIScrollView на main, он пишет сюда на каждом сдвиге; render thread читает
/// в начале кадра, UIActor — в начале commit. Ключ — ScrollPayload.id. `version` растёт на каждой записи, меняющей
/// таблицу: по ней render thread перерисовывает кадр без нового snapshot'а (спек §3: скролл не ждёт UIActor).
/// К смещению main пишет поправку UIActor, которую уже применил (решение 3 плана 13); эффективное смещение под
/// snapshot или дерево с поправкой `shift` — смещение main'а плюс ещё не применённое `shift − запись.shift`. Рядом —
/// фаза прокрутки (решение 2 плана 19): её тоже пишет main, UIActor переносит в дерево.
public final class ScrollOffsets: Sendable {
  private struct Entry {
    var offset: SIMD2<Double>
    var shift: SIMD2<Double>
    var phase = ScrollPhase.idle
  }
  private struct State {
    var byID: [UInt32: Entry] = [:]
    var version: UInt64 = 0
  }
  private let state = Mutex(State())
  /// Будильник FrameLoop'а (решение 4 плана 23): после записи, поменявшей таблицу, — уснувший цикл перерисует кадр по
  /// новой версии. Ставит `SnapshotSource.onWake`. Полем структуры — как хук кадра у SnapshotSource.
  private struct Wake { var call: (@Sendable () -> Void)? }
  private let wake = Mutex(Wake())

  public init() {}

  func onChange(_ f: @escaping @Sendable () -> Void) { wake.withLock { $0.call = f } }

  /// Будит цикл, если таблица поменялась (вне замка таблицы); возвращает `changed`.
  private func woke(_ changed: Bool) -> Bool {
    if changed { wake.withLock { $0 }.call?() }
    return changed
  }

  /// Main: смещение UIScrollView и накопленная поправка, которую он уже применил. true — запись изменилась.
  @discardableResult
  public func set(_ id: UInt32, _ o: SIMD2<Double>, shift: SIMD2<Double> = .zero) -> Bool {
    woke(state.withLock { s in
      let old = s.byID[id]
      guard old?.offset != o || old?.shift != shift else { return false }
      s.byID[id] = Entry(offset: o, shift: shift, phase: old?.phase ?? .idle)
      s.version &+= 1
      return true
    })
  }

  /// Main: фаза прокрутки скролла (решение 2 плана 19). Записи смещения ещё нет (main не завёл UIScrollView) — ничего.
  /// true — фаза сменилась.
  @discardableResult
  public func setPhase(_ id: UInt32, _ phase: ScrollPhase) -> Bool {
    woke(state.withLock { s in
      guard let old = s.byID[id]?.phase, old != phase else { return false }
      s.byID[id]?.phase = phase
      s.version &+= 1
      return true
    })
  }

  public func phase(_ id: UInt32) -> ScrollPhase? { state.withLock { $0.byID[id]?.phase } }

  /// Скролл удалён из дерева (Scene по RenderTree.freedScrollIDs).
  public func remove(_ id: UInt32) {
    _ = woke(state.withLock { s in
      guard s.byID.removeValue(forKey: id) != nil else { return false }
      s.version &+= 1
      return true
    })
  }

  public var version: UInt64 { state.withLock { $0.version } }

  /// Смещение main'а как есть.
  public func offset(_ id: UInt32) -> SIMD2<Double>? { state.withLock { $0.byID[id]?.offset } }

  /// Смещение под поправку `shift` (дерево UIActor'а, snapshot): плюс то, чего main ещё не применил.
  public func offset(_ id: UInt32, shift: SIMD2<Double>) -> SIMD2<Double>? {
    state.withLock { s in s.byID[id].map { $0.offset + (shift - $0.shift) } }
  }

  /// Смещение под поправку и фаза под одним замком (Scene.syncScrolls).
  func offsetAndPhase(_ id: UInt32, shift: SIMD2<Double>) -> (offset: SIMD2<Double>, phase: ScrollPhase)? {
    state.withLock { s in s.byID[id].map { ($0.offset + (shift - $0.shift), $0.phase) } }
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
