extension Edge {
  /// Набор краёв (как `Edge.Set` SwiftUI). leading/trailing — логические: в RTL leading — правый край.
  public struct Set: OptionSet, Sendable, Hashable {
    public var rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let top = Set(rawValue: 1)
    public static let leading = Set(rawValue: 2)
    public static let bottom = Set(rawValue: 4)
    public static let trailing = Set(rawValue: 8)
    public static let all: Set = [.top, .leading, .bottom, .trailing]
    public static let horizontal: Set = [.leading, .trailing]
    public static let vertical: Set = [.top, .bottom]
  }
}

/// Край по вертикали (`.safeAreaInset(edge:)`).
public enum VerticalEdge: Sendable, Equatable { case top, bottom }

/// Что безопасная область вычитает (как `SafeAreaRegions` SwiftUI): чёлку, скругления и home indicator — `.container`,
/// клавиатуру — `.keyboard`.
public struct SafeAreaRegions: OptionSet, Sendable, Hashable {
  public var rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let container = SafeAreaRegions(rawValue: 1)
  public static let keyboard = SafeAreaRegions(rawValue: 2)
  public static let all: SafeAreaRegions = [.container, .keyboard]
}

/// Запись safe area у .padding-ноды (решения 2, 5 плана 14). Отступ ноды пишет settleSafeArea, не reconcile.
public struct SafeAreaPayload: Sendable {
  public enum Mode: Equatable, Sendable {
    /// `.ignoresSafeArea`: расширить до края экрана на касающихся краях.
    case ignore(edges: Edge.Set, regions: SafeAreaRegions)
  }
  public internal(set) var node: Int32
  public internal(set) var mode: Mode
}

extension RenderTree {
  /// Запись safe area на .padding-ноде: payload — слот в safeAreas (со своим free list). Изменилась — needsLayout.
  public mutating func setSafeArea(_ i: Int32, _ mode: SafeAreaPayload.Mode) {
    let n = Int(i)
    precondition(nodes[n].kind == .padding, "setSafeArea на ноде \(nodes[n].kind)")
    let slot = nodes[n].payload
    if slot == RenderTree.none {
      let p = SafeAreaPayload(node: i, mode: mode)
      if let s = freeSafeAreas.popLast() { safeAreas[Int(s)] = p; nodes[n].payload = s }
      else { safeAreas.append(p); nodes[n].payload = Int32(safeAreas.count - 1) }
      markNeedsLayout(i)
    } else if safeAreas[Int(slot)].mode != mode {
      safeAreas[Int(slot)].mode = mode
      markNeedsLayout(i)
    }
  }

  /// Нужен ли проход settleSafeArea: есть записи. (Task 2 добавит: или у скролла остались отступы — запись удалили,
  /// их надо снять.)
  public var hasSafeAreaWork: Bool { safeAreas.count > freeSafeAreas.count }

  /// Рамка ноды в координатах сцены по раскладке (без `.offset` и трансформов); nil — нода внутри скролла.
  public func sceneFrame(_ i: Int32) -> Rect? {
    var r = frames[Int(i)]
    var p = nodes[Int(i)].parent
    while p != RenderTree.none {
      let k = Int(p)
      if nodes[k].kind == .scroll || nodes[k].kind == .list { return nil }
      r.origin += frames[k].origin
      p = nodes[k].parent
    }
    return r
  }

  /// После layout (решения 2, 5 плана 14): отступы нод safe area и отступы контента скроллов по свежим рамкам. `safe` —
  /// физические вставки сцены (без клавиатуры), `keyboard` — её вставка. margins — скретч по слотам scrolls. true —
  /// отступ какой-то ноды сменился (нужен ещё проход layout). Без аллокаций при сохранённых ёмкостях.
  @discardableResult
  public mutating func settleSafeArea(viewport: SIMD2<Float>, safe: Insets, keyboard: Float,
                                      margins scratch: inout ContiguousArray<SIMD2<Float>>) -> Bool {
    scratch.removeAll(keepingCapacity: true)
    var s = 0
    while s < scrolls.count { scratch.append(.zero); s += 1 }   // не append(contentsOf:): тот аллоцирует в Debug
    var changed = false
    var k = 0
    while k < safeAreas.count {
      let e = safeAreas[k]
      k += 1
      let n = e.node
      guard n != RenderTree.none, nodes[Int(n)].flags.contains(.laidOut), !nodes[Int(n)].flags.contains(.ghost) else { continue }
      var want = Insets.zero
      if let f = sceneFrame(n) {
        switch e.mode {
        case .ignore(let edges, let regions):
          let rtl = nodes[Int(n)].flags.contains(.rightToLeft)
          let depth = ignoredDepth(f, edges: edges, regions: regions, rtl: rtl, viewport: viewport, safe: safe,
                                   keyboard: keyboard)
          want = Insets(top: -depth.top, leading: -(rtl ? depth.trailing : depth.leading), bottom: -depth.bottom,
                        trailing: -(rtl ? depth.leading : depth.trailing))
          // Task 2: глубина верха/низа — в отступы скроллов содержимого, касающихся этих краёв.
        }
      }
      if layoutProps[Int(n)].padding != want {
        var l = layoutProps[Int(n)]
        l.padding = want
        setLayout(n, l)
        changed = true
      }
    }
    // Task 2: применить scratch к scrolls (setScrollMargins).
    return changed
  }

  /// Глубина расширения по физическим краям (leading — левый): край, которого рамка касается (±0.5 pt от края безопасной
  /// области), — до края экрана; низ — до края области без проигнорированных регионов.
  private func ignoredDepth(_ f: Rect, edges: Edge.Set, regions: SafeAreaRegions, rtl: Bool, viewport: SIMD2<Float>,
                            safe: Insets, keyboard: Float) -> Insets {
    let container = regions.contains(.container)
    let left: Edge.Set = rtl ? .trailing : .leading, right: Edge.Set = rtl ? .leading : .trailing
    let bottomInset = max(safe.bottom, keyboard)
    let keep = max(container ? 0 : safe.bottom, regions.contains(.keyboard) ? 0 : keyboard)
    var e = Insets.zero
    if edges.contains(.top), container, f.origin.y <= safe.top + 0.5 { e.top = max(0, f.origin.y) }
    if edges.contains(left), container, f.origin.x <= safe.leading + 0.5 { e.leading = max(0, f.origin.x) }
    if edges.contains(right), container, f.maxX >= viewport.x - safe.trailing - 0.5 { e.trailing = max(0, viewport.x - f.maxX) }
    if edges.contains(.bottom), f.maxY >= viewport.y - bottomInset - 0.5 { e.bottom = max(0, viewport.y - keep - f.maxY) }
    return e
  }
}

extension Rect {
  /// Рамка заливки, растянутая до края экрана на краях из edges, которых она касается (решение 3 плана 14). safe —
  /// вставки кадра (низ — с клавиатурой), физические.
  func extendedToScreen(_ edges: Edge.Set, rtl: Bool, safe: Insets, viewport: SIMD2<Float>) -> Rect {
    let left: Edge.Set = rtl ? .trailing : .leading, right: Edge.Set = rtl ? .leading : .trailing
    var lo = origin, hi = SIMD2(maxX, maxY)
    if edges.contains(.top), lo.y <= safe.top + 0.5 { lo.y = min(lo.y, 0) }
    if edges.contains(left), lo.x <= safe.leading + 0.5 { lo.x = min(lo.x, 0) }
    if edges.contains(.bottom), hi.y >= viewport.y - safe.bottom - 0.5 { hi.y = max(hi.y, viewport.y) }
    if edges.contains(right), hi.x >= viewport.x - safe.trailing - 0.5 { hi.x = max(hi.x, viewport.x) }
    return Rect(origin: lo, size: hi - lo)
  }
}
