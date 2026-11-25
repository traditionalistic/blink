import Testing
@testable import Blink

// Многоцветные и радиальный градиенты, градиент сцены, круглые концы дуги (решение 4 плана 19). Пиксели — rect-инстансы
// (путь snapshot → DisplayListBuilder → шейдер целиком), без TextureTable.

@UIActor private func snapshot(_ v: some View) -> FrameSnapshot {
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(v)
  s.commit()
  return s.source.snapshot
}

@UIActor private func render(_ v: some View, size: (Int, Int), clear: RGBA = .black) throws -> Pixels {
  let snap = snapshot(v)
  return try PixelHarness.render(size: size, clear: clear) { DisplayListBuilder.build(snap, into: &$0) }
}

private func firstPaint(_ snap: FrameSnapshot) -> PaintProps {
  snap.paint[Int(snap.ops.first { $0.kind == .rect }!.paint)]
}

private let red = RGBA(r: 1, g: 0, b: 0), green = RGBA(r: 0, g: 1, b: 0), blue = RGBA(r: 0, g: 0, b: 1)
private let white = RGBA(r: 1, g: 1, b: 1)

private struct AppearanceGradient: ShapeStyle {
  func resolve(in environment: EnvironmentValues) -> LinearGradient {
    LinearGradient(colors: environment.colorScheme == .dark ? [blue, red] : [red, blue], axis: .horizontal)
  }
}

@Test @UIActor func resolvedShapeStyleKeepsItsOutlineAcrossAppearanceChanges() {
  let scene = Scene(viewport: SIMD2(100, 100))
  scene.setContent(Rectangle().fill(AppearanceGradient()).strokeBorder(.white, lineWidth: 4))
  scene.commit()
  let light = firstPaint(scene.source.snapshot)
  #expect(light.fill == red && light.fill2 == blue && light.gradientAxis == 1)
  #expect(light.borderColor == .white && light.borderWidth == 4 && !light.centeredStroke)

  scene.updateEnvironment { $0.colorScheme = .dark }
  scene.commit()
  let dark = firstPaint(scene.source.snapshot)
  #expect(dark.fill == blue && dark.fill2 == red && dark.gradientAxis == 1)
  #expect(dark.borderColor == .white && dark.borderWidth == 4 && !dark.centeredStroke)
}

@Test @UIActor func resolvedBackgroundUsesTheSameRoundedPaintForItsShadow() {
  let view = Spacer().frame(width: 60, height: 40)
    .background(AppearanceGradient(), cornerRadius: 8, ignoresSafeAreaEdges: .all)
    .shadow(radius: 3)
  let paint = firstPaint(snapshot(view))
  #expect(paint.fill == red && paint.fill2 == blue && paint.gradientAxis == 1)
  #expect(paint.radii == SIMD4(repeating: 8) && paint.shadowBlur == 3 && paint.safeAreaEdges.isEmpty)
}

@Test @UIActor func linearGradientStrokeBorderStaysInsideTheShape() {
  let gradient = LinearGradient(colors: [red, blue], axis: .horizontal)
  let paint = firstPaint(snapshot(Capsule().strokeBorder(gradient, style: StrokeStyle(lineWidth: 5))))
  #expect(paint.gradientIsBorder && paint.borderWidth == 5 && !paint.centeredStroke)
}

// MARK: - Линейный

/// Рамка 41 pt: центр пикселя 20 — ровно t = 0.5, второй стоп.
@Test @UIActor func threeColorLinearGradientIsTheSecondColorInTheMiddle() throws {
  let g = LinearGradient(colors: [red, green, blue], axis: .horizontal)
  let bg = try render(Rectangle(fill: .clear).frame(width: 41, height: 10).background(g), size: (41, 10))
  #expect(near(bg[20, 5], 0, 255, 0))
  #expect(near(bg[0, 5], 255, 0, 0, tol: 8) && near(bg[40, 5], 0, 0, 255, tol: 8))
  #expect(near(bg[10, 5], 128, 128, 0, tol: 8))   // между первым и вторым: t ≈ 0.256
  let shape = try render(RoundedRectangle(cornerRadius: 0).fill(g).frame(width: 41, height: 10), size: (41, 10))
  #expect(near(shape[20, 5], 0, 255, 0))
}

/// Два стопа не на концах (0.2 и 0.8) — не пара цветов на [0, 1]: до первого и после последнего — их цвета.
@Test @UIActor func twoInnerStopsHoldTheirColorsOutsideTheirRange() throws {
  let g = LinearGradient(stops: [.init(color: red, location: 0.2), .init(color: blue, location: 0.8)], axis: .horizontal)
  let p = try render(Rectangle(fill: .clear).frame(width: 50, height: 10).background(g), size: (50, 10))
  #expect(near(p[4, 5], 255, 0, 0) && near(p[45, 5], 0, 0, 255))   // t = 0.09 / 0.91
  #expect(near(p[25, 5], 122, 0, 133, tol: 4))                       // t = 0.51 → доля 0.517 пути
}

/// Полупрозрачный стоп между непрозрачными (решение 4): стопы premultiplied, и такой rect — в прозрачном проходе. Серый
/// фон 0.5, середина — красный с альфой 0.5 поверх: (0.75, 0.25, 0.25). Непрозрачный проход дал бы (0.5, 0, 0), стопы
/// в straight alpha — (1, 0.25, 0.25).
@Test @UIActor func translucentStopBlendsOverTheBackground() throws {
  let g = LinearGradient(colors: [red, RGBA(r: 1, g: 0, b: 0, a: 0.5), red], axis: .horizontal)
  let p = try render(Rectangle(fill: .clear).frame(width: 41, height: 10).background(g), size: (41, 10),
                     clear: RGBA(r: 0.5, g: 0.5, b: 0.5))
  #expect(near(p[20, 5], 191, 64, 64))
  #expect(near(p[0, 5], 255, 0, 0, tol: 6))
}

// MARK: - Линейный любого направления (Task 9 плана 21)

/// `.topLeading` → `.bottomTrailing`: t — проекция на отрезок между точками рамки (изолинии перпендикулярны ему в points,
/// как у SwiftUI). Квадрат 41: угол — первый цвет, противоположный — последний, центр — середина; (20, 0) и (0, 20) — на
/// одной изолинии. Рамка 81×41: у (80, 0) t = 0.794 (в долях рамки было бы 0.5 — второй цвет).
@Test @UIActor func diagonalGradientRunsFromCornerToCorner() throws {
  let g = LinearGradient(colors: [red, green, blue], startPoint: .topLeading, endPoint: .bottomTrailing)
  let p = try render(Rectangle(fill: .clear).frame(width: 41, height: 41).background(g), size: (41, 41))
  #expect(near(p[0, 0], 255, 0, 0, tol: 8) && near(p[40, 40], 0, 0, 255, tol: 8))
  #expect(near(p[20, 20], 0, 255, 0))
  #expect(near(p[20, 0], 124, 131, 0, tol: 4) && near(p[0, 20], Int(p[20, 0].r), Int(p[20, 0].g), 0, tol: 1))
  let wide = try render(Rectangle(fill: .clear).frame(width: 81, height: 41).background(g), size: (81, 41))
  #expect(near(wide[0, 0], 255, 0, 0, tol: 8) && near(wide[80, 40], 0, 0, 255, tol: 8) && near(wide[40, 20], 0, 255, 0))
  #expect(near(wide[80, 0], 0, 105, 150, tol: 4))
}

/// `axis:` — частный случай точек: те же точки дают тот же paint (два цвета — быстрый путь, без таблицы), а обратное
/// направление с обратными цветами (проекция на вектор, таблица) — те же пиксели.
@Test @UIActor func axisIsTheSpecialCaseOfStartAndEndPoints() throws {
  for (axis, start, end) in [(Axis.horizontal, UnitPoint.leading, UnitPoint.trailing), (.vertical, .top, .bottom)] {
    let old = LinearGradient(colors: [red, blue], axis: axis)
    #expect(old.startPoint == start && old.endPoint == end)
    func rect(_ g: LinearGradient) -> some View { Rectangle(fill: .clear).frame(width: 41, height: 41).background(g) }
    let same = LinearGradient(colors: [red, blue], startPoint: start, endPoint: end)
    #expect(firstPaint(snapshot(rect(same))) == firstPaint(snapshot(rect(old))))
    let a = try render(rect(old), size: (41, 41))
    let b = try render(rect(LinearGradient(colors: [blue, red], startPoint: end, endPoint: start)), size: (41, 41))
    for k in stride(from: 0, to: 41, by: 4) {
      let (x, y) = axis == .horizontal ? (k, 20) : (20, k)
      #expect(near(b[x, y], Int(a[x, y].r), Int(a[x, y].g), Int(a[x, y].b), tol: 1), "\(axis) \(k)")
    }
  }
}

/// Обводка кольца диагональным градиентом (кольца сторис): круг 40 с отступом 10, линия ρ ∈ [18, 22], центр (30, 30).
/// Левая верхняя часть — ближе к первому цвету, правая нижняя — к последнему, правая верхняя — середина; внутри пусто.
/// Сплошная обводка поверх — градиента больше нет.
@Test @UIActor func ringStrokedWithALinearGradient() throws {
  let g = LinearGradient(colors: [red, blue], startPoint: .topLeading, endPoint: .bottomTrailing)
  let p = try render(Circle().stroke(g, lineWidth: 4).frame(width: 40, height: 40).padding(10), size: (60, 60))
  #expect(p[15, 15].r > 180 && p[15, 15].b < 75)
  #expect(p[44, 44].b > 180 && p[44, 44].r < 75)
  #expect(near(p[44, 15], 128, 0, 128, tol: 6))
  #expect(near(p[30, 30], 0, 0, 0) && near(p[3, 3], 0, 0, 0))
  let solid = firstPaint(snapshot(Circle().stroke(g, style: StrokeStyle(lineWidth: 4)).stroke(blue, lineWidth: 2)
    .frame(width: 40, height: 40)))
  #expect(solid.gradientAxis == 0 && solid.gradient == 0 && solid.borderColor == blue)
}

// MARK: - Радиальный

/// Рамка 41×41: центр (20.5, 20.5) — центр пикселя 20. Радиус 20: пиксель (30, 20) — ровно на половине, угол — за краем.
@Test @UIActor func radialGradientIsTheFirstColorInTheCenterAndTheLastAtTheEdge() throws {
  let g = RadialGradient(colors: [red, green, blue], endRadius: 20)
  let bg = try render(Rectangle(fill: .clear).frame(width: 41, height: 41).background(g), size: (41, 41))
  #expect(near(bg[20, 20], 255, 0, 0))
  #expect(near(bg[30, 20], 0, 255, 0))
  #expect(near(bg[0, 0], 0, 0, 255) && near(bg[40, 40], 0, 0, 255))
  // Центр и начальный радиус: центр в левом верхнем углу, до радиуса 10 — первый цвет.
  let off = try render(Rectangle(fill: .clear).frame(width: 41, height: 41)
    .background(RadialGradient(colors: [red, blue], center: .topLeading, startRadius: 10, endRadius: 30)), size: (41, 41))
  #expect(near(off[5, 5], 255, 0, 0) && near(off[40, 40], 0, 0, 255))
  let circle = try render(Circle().fill(g).frame(width: 41, height: 41), size: (41, 41))
  #expect(near(circle[20, 20], 255, 0, 0) && near(circle[30, 20], 0, 255, 0) && near(circle[0, 0], 0, 0, 0))
}

// MARK: - Угловой

/// Кольцо 40×40, `strokeBorder` 4: ρ ∈ [16, 20], центр (20, 20). Стопы — на четвертях оборота от 3 часов по часовой;
/// после последнего — его цвет. Пиксели чуть по часовой от 3, 6, 9 и 12 часов.
@Test @UIActor func fourColorAngularGradientPaintsTheQuarters() throws {
  let g = AngularGradient(stops: [.init(color: red, location: 0), .init(color: green, location: 0.25),
                                  .init(color: blue, location: 0.5), .init(color: white, location: 0.75)])
  let p = try render(Circle().strokeBorder(g, lineWidth: 4).frame(width: 40, height: 40), size: (40, 40))
  #expect(near(p[38, 20], 255, 0, 0, tol: 8))       // 3 часа
  #expect(near(p[19, 38], 0, 255, 0, tol: 8))       // 6 часов
  #expect(near(p[1, 19], 0, 0, 255, tol: 8))        // 9 часов
  #expect(near(p[20, 1], 255, 255, 255, tol: 8))    // 12 часов
  #expect(near(p[20, 20], 0, 0, 0))                 // дырка кольца
}

// MARK: - Пространство сцены

/// Один вертикальный градиент сцены у двух прямоугольников друг под другом: t — по точке в сцене (высота 100), а не в
/// своей рамке. Цвета у прямоугольников разные, на стыке — непрерывны, и в одной точке сцены — тот же, что у одного
/// прямоугольника на всю высоту.
@Test @UIActor func sceneSpaceGradientDependsOnTheScenePointNotTheFrame() throws {
  let g = LinearGradient(colors: [red, blue], axis: .vertical, space: .scene)
  let two = try render(VStack(spacing: 0) {
    Rectangle(fill: .clear).frame(width: 20, height: 50).background(g)
    Rectangle(fill: .clear).frame(width: 20, height: 50).background(g)
  }, size: (100, 100))
  let one = try render(Rectangle(fill: .clear).frame(width: 20, height: 100).background(g), size: (100, 100))
  #expect(near(two[10, 25], 190, 0, 65, tol: 4) && near(two[10, 75], 62, 0, 193, tol: 4))   // t = 0.255 / 0.755
  #expect(near(two[10, 49], Int(two[10, 50].r), 0, Int(two[10, 50].b), tol: 4))            // стык: 0.495 → 0.505
  #expect(near(one[10, 25], Int(two[10, 25].r), 0, Int(two[10, 25].b), tol: 1))
  #expect(near(one[10, 75], Int(two[10, 75].r), 0, Int(two[10, 75].b), tol: 1))
  // Три цвета (таблица) — тоже по сцене: стык прямоугольников — середина сцены, второй цвет.
  let g3 = LinearGradient(colors: [red, green, blue], axis: .vertical, space: .scene)
  let three = try render(VStack(spacing: 0) {
    Rectangle(fill: .clear).frame(width: 20, height: 50).background(g3)
    Rectangle(fill: .clear).frame(width: 20, height: 50).background(g3)
  }, size: (100, 100))
  #expect(near(three[10, 49], 0, 255, 0, tol: 8) && near(three[10, 50], 0, 255, 0, tol: 8))
}

// MARK: - Круглые концы дуги

/// Дуга 0…0.25 кольца 40×40 (`strokeBorder` 4, средняя линия ρ = 18): диски концов радиуса 2 с центрами (38, 20) и
/// (20, 38). Пиксель (37, 19) — за лучом 3 часов, в диске; (37, 17) — дальше радиуса диска; (19, 37) — за лучом 6 часов.
@Test @UIActor func roundCapPaintsBeyondTheArcEndWithinHalfTheLineWidth() throws {
  let round = try render(Circle().trim(from: 0, to: 0.25)
    .strokeBorder(white, style: StrokeStyle(lineWidth: 4, lineCap: .round)).frame(width: 40, height: 40), size: (40, 40))
  #expect(near(round[37, 19], 255, 255, 255) && near(round[19, 37], 255, 255, 255))
  #expect(near(round[37, 17], 0, 0, 0) && near(round[17, 37], 0, 0, 0))
  #expect(near(round[32, 32], 255, 255, 255) && near(round[7, 7], 0, 0, 0))   // сама дуга — как была
  let butt = try render(Circle().trim(from: 0, to: 0.25)
    .strokeBorder(white, style: StrokeStyle(lineWidth: 4)).frame(width: 40, height: 40), size: (40, 40))
  #expect(near(butt[37, 19], 0, 0, 0) && near(butt[19, 37], 0, 0, 0))
  // По центру контура и угловым градиентом: круг 40 с отступом 10 — средняя линия ρ = 20, диск начала — (50, 30).
  let centered = try render(Circle().trim(from: 0, to: 0.25)
    .stroke(AngularGradient(colors: [white, white]), style: StrokeStyle(lineWidth: 4, lineCap: .round))
    .frame(width: 40, height: 40).padding(10), size: (60, 60))
  #expect(near(centered[49, 29], 255, 255, 255) && near(centered[49, 27], 0, 0, 0))
}

// MARK: - Таблица дерева

@Test func internGivesTheSameIDForTheSameGradient() {
  var t = RenderTree()
  let three = _GradientEntry(stops: Gradient(colors: [red, green, blue]).stops, header: .zero)
  let a = t.internGradient(three)
  let b = t.internGradient(_GradientEntry(stops: Gradient(colors: [red, green, blue]).stops, header: .zero))
  let c = t.internGradient(_GradientEntry(stops: Gradient(colors: [red, green, blue]).stops, header: SIMD4(0.5, 0.5, 0, 10)))
  #expect(a == 1 && a == b && c != a)
  #expect(t.gradients.count == 8)                  // два заголовка по три стопа: повтор не дописывает
}

/// Декларативный путь: фигура и `.background` с одним градиентом — одна запись, и пересборка её не дописывает.
private struct Pair: View {
  var gradient: LinearGradient
  var body: some View {
    VStack {
      RoundedRectangle(cornerRadius: 4).fill(gradient).frame(width: 40, height: 20)
      Rectangle(fill: .clear).frame(width: 40, height: 20).background(gradient)
    }
  }
}

@Test @UIActor func sameGradientInTwoViewsSharesOneTableEntry() throws {
  let g = LinearGradient(colors: [red, green, blue], axis: .horizontal)
  let s = Scene(viewport: SIMD2(100, 100))
  s.setContent(Pair(gradient: g))
  s.commit()
  s.setContent(Pair(gradient: LinearGradient(colors: [red, green, blue], axis: .horizontal)))
  s.commit()
  let snap = s.source.snapshot
  let ids = snap.ops.filter { $0.kind == .rect }.map { snap.paint[Int($0.paint)].gradient }
  try #require(ids.count == 2)
  #expect(ids[0] != 0 && ids[0] == ids[1] && snap.gradients.count == 4)
}

/// Два цвета на концах [0, 1] (и `colors:`, и `stops:`) — прежний быстрый путь: едут под анимацией. Больше цветов —
/// таблица: id и флаг сцены встают сразу (неанимируемые, как gradientAxis).
@UIActor private final class Clock { var now = 0.0 }

private struct Swatch: View {
  var gradient: LinearGradient
  var body: some View { RoundedRectangle(cornerRadius: 0).fill(gradient).frame(width: 40, height: 40) }
}

@Test @UIActor func twoColorGradientAnimatesAndATableGradientJumps() {
  let clock = Clock()
  let s = Scene(viewport: SIMD2(100, 100))
  s.clock = { clock.now }
  s.setContent(Swatch(gradient: LinearGradient(colors: [red, blue], axis: .horizontal)))
  s.commit()
  withAnimation(.linear(duration: 1)) {
    s.setContent(Swatch(gradient: LinearGradient(stops: [.init(color: red, location: 0), .init(color: green, location: 1)],
                                                 axis: .horizontal)))
  }
  s.commit()
  clock.now = 0.5
  s.commit()
  #expect(firstPaint(s.source.snapshot).fill2 == RGBA(r: 0, g: 0.5, b: 0.5))
  withAnimation(.linear(duration: 1)) {
    s.setContent(Swatch(gradient: LinearGradient(colors: [red, green, blue], axis: .horizontal, space: .scene)))
  }
  s.commit()
  let p = firstPaint(s.source.snapshot)
  #expect(p.gradient != 0 && p.gradientFlags & PaintProps.GradientFlag.scene != 0)
}

/// Один Renderer, два кадра с разными таблицами одной длины: буфер стопов пересобирается по содержимому, не по длине.
@Test @UIActor func rendererRebuildsTheStopBufferWhenTheTableChanges() throws {
  let ctx = try MetalContext.make()
  let renderer = try Renderer(context: ctx)
  func frame(_ colors: [RGBA]) -> FrameBatches {
    let snap = snapshot(Rectangle(fill: .clear).frame(width: 41, height: 10)
      .background(LinearGradient(colors: colors, axis: .horizontal)))
    var list = DisplayList()
    DisplayListBuilder.build(snap, into: &list)
    var f = FrameBatches()
    BatchBuilder.build(list, into: &f)
    return f
  }
  let a = PixelHarness.render(frame([red, green, blue]), size: (41, 10), renderer: renderer)
  let b = PixelHarness.render(frame([blue, red, green]), size: (41, 10), renderer: renderer)
  #expect(near(a[20, 5], 0, 255, 0) && near(b[20, 5], 255, 0, 0))
}
