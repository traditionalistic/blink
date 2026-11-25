import Foundation
import QuartzCore

/// Расписание `TimelineView` (решение 1 плана 22): только `.animation`, как у SwiftUI, — пересборка на каждом кадре
/// дисплея. `minimumInterval` — не чаще раза в столько секунд; `paused` — кадры не просит, собирается только с
/// родителем.
public struct AnimationTimelineSchedule: Sendable, Equatable {
  public let minimumInterval: Double?
  public let paused: Bool
  public static var animation: AnimationTimelineSchedule { .init(minimumInterval: nil, paused: false) }
  public static func animation(minimumInterval: Double? = nil, paused: Bool = false) -> AnimationTimelineSchedule {
    .init(minimumInterval: minimumInterval, paused: paused)
  }
}

/// Контекст сборки содержимого: `time` — host time кадра (база `CACurrentMediaTime()` и `CMClockGetHostTimeClock()`),
/// `date` — он же настенными часами, считается по требованию: кадр, где его не читают, не зовёт часы. `cadence` у
/// SwiftUI — не делаем.
public struct TimelineViewDefaultContext: Sendable {
  public let time: Double
  public var date: Date { Date(timeIntervalSinceNow: time - CACurrentMediaTime()) }
}

/// Как `TimelineView(.animation)` у SwiftUI (решения 1–3 плана 22): пока в дереве и не `paused`, содержимое
/// пересобирается на каждом commit'е, где время кадра сдвинулось вперёд, с `context.time` — временем показа этого
/// кадра; сцена просит кадры, пока есть хоть одна такая. Body предков не зовётся — только элемент TimelineView.
/// Пересборка поддерева на каждом кадре: держите содержимое маленьким, неизменные части — Equatable-view.
public struct TimelineView<Content: View>: PrimitiveView {
  let schedule: AnimationTimelineSchedule
  let content: @UIActor (TimelineViewDefaultContext) -> Content
  public init(_ schedule: AnimationTimelineSchedule,
              @ViewBuilder content: @escaping @UIActor (TimelineViewDefaultContext) -> Content) {
    self.schedule = schedule; self.content = content
  }

  /// Родитель собирает содержимое со временем прохода; активная — в реестр `SceneHooks.timelines`, paused — вон.
  public static func _reconcile(_ view: Self, _ r: inout Reconciler) {
    let (e, created) = r.match(Self.self, node: nil) { TimelineBox(view) }
    let box = unsafeDowncast(r.store.boxes[Int(e)]!, to: TimelineBox<Content>.self)
    if created { box.element = e; box.hooks = r.hooks } else { box.view = view }
    box.interval = view.schedule.minimumInterval ?? 0
    r.hooks?.timelines[e] = view.schedule.paused ? nil : box
    box.build(&r, e)
  }
}

/// Запись реестра TimelineView (решение 3 плана 22): элемент, время прошлой сборки и minimumInterval — Scene.commit
/// метит элемент по ним, не зная типа содержимого. Удаление элемента снимает запись.
@UIActor class AnyTimelineBox: ElementBox {
  var element: Int32 = ElementStore.none
  weak var hooks: SceneHooks?
  var interval = 0.0
  var last = -Double.infinity
  override func willFree() { hooks?.timelines[element] = nil }
}

/// Бокс TimelineView: последнее значение view — для пересборки по кадру без родителя (как `ViewBox.rebuild`).
final class TimelineBox<Content: View>: AnyTimelineBox {
  var view: TimelineView<Content>
  init(_ v: TimelineView<Content>) { view = v }

  /// Кадр или срабатывание подписки. Токен взведён — содержимое не подписывается заново (Reconciler.quiet).
  override func rebuild(_ r: inout Reconciler, element e: Int32) {
    let saved = (r.parentNode, r.prevNode, r.env, r.quiet)
    r.parentNode = r.nearestNode(above: e)
    r.prevNode = r.nodeBefore(e)
    r.env = r.store.elements[Int(e)].env
    r.quiet = e
    build(&r, e)
    (r.parentNode, r.prevNode, r.env, r.quiet) = saved
  }

  func build(_ r: inout Reconciler, _ e: Int32) {
    last = r.time
    let context = TimelineViewDefaultContext(time: r.time)
    let content = Reconciler.observe(e, quiet: r.quiet, box: self, owner: r.owner) { view.content(context) }
    let saved = r.observing
    r.observing = e
    r.children(of: e) { $0.child(content) }
    r.observing = saved
    r.finish(e)
  }
}
