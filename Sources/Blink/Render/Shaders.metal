#include <metal_stdlib>
using namespace metal;

// scene — размер сцены в points (решение 4 плана 19): у слоя — кадра, не слоя.
struct Uniforms { float2 viewport; float scale; float pad; float2 origin; float2 scene; };

struct RectInstance {
  float2 origin; float2 size;
  float4 radii;          // tl, tr, br, bl
  float4 color0; float4 color1; float4 borderColor;
  float borderWidth; float blur; uint style; float depth;
  uint transform; uint shape; float trimFrom; float trimTo;
};

// style (решение 4 плана 19): биты 0–2 — вид градиента (0 нет, 1 по x, 2 по y, 3 угловой рамки, 4 радиальный, 5 линейный
// по точкам, 6 он же рамки — Task 9 плана 21), бит 3 — линейный в пространстве сцены, бит 4 — круглые концы дуги и
// штрихов, бит 5 — обводка по центру контура (`PaintProps.centeredStroke`: заливка кончается на середине полосы), биты
// 8–31 — индекс заголовка в буфере стопов + 1.
constant uint kGradientKind = 7u;
constant uint kSceneSpace = 8u;
constant uint kRoundCap = 16u;
constant uint kCenteredStroke = 32u;

// Запись буфера стопов (решение 4 плана 19): зеркало Swift GradientStop, 32 байта. Заголовок: color — у радиального (центр
// x, центр y в долях рамки, начальный и конечный радиусы в points), у линейного по точкам (x0, y0, x1, y1) в долях;
// location — число стопов; dash, gap, phase — штрих обводки круга в points (0 — нет). Стоп: color premultiplied, location.
struct GradientStop { float4 color; float location; float dash; float gap; float phase; };

struct QuadInstance {
  float2 origin; float2 size; float2 uv0; float2 uv1;
  float4 tint; uint slot; float depth; uint transform; uint shape;
};

// Преобразование инстанса (решение 4 плана 8): p ↦ c0·p.x + c1·p.y + t. Зеркало Swift Affine2D, 24 байта.
struct Affine { float2 c0; float2 c1; float2 t; };

static inline float2 apply(constant Affine& a, float2 p) { return a.c0 * p.x + a.c1 * p.y + a.t; }

// Форма clip'а (решение 1 плана 11): зеркало Swift ShapeClip, 64 байта.
struct ShapeClip { Affine inv; float2 size; float4 radii; uint parent; uint pad0; uint pad1; uint pad2; };

// ponytail: 256 слотов; поднять или сделать страницы, когда упрёмся. Обязана совпадать с Swift
// TextureTable.capacity (там же — комментарий, указывающий обратно на kTextureSlots).
constant uint kTextureSlots = 256;
struct TextureTable { array<texture2d<float>, kTextureSlots> tex; };

constant bool kOpaque [[function_constant(0)]];

// Triangle strip: 0:(0,0) 1:(1,0) 2:(0,1) 3:(1,1)
static inline float2 unit_corner(uint vid) { return float2(vid & 1u, vid >> 1u); }

static inline float4 to_clip(float2 p, constant Uniforms& u, float depth) {
  float2 ndc = (p - u.origin) / u.viewport * 2.0 - 1.0;
  return float4(ndc.x, -ndc.y, depth, 1.0);
}

struct RectVarying { float4 position [[position]]; float2 local; float px [[flat]]; uint iid [[flat]]; };

vertex RectVarying rect_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant RectInstance* rects [[buffer(0)]],
                               constant Uniforms& u [[buffer(1)]],
                               constant Affine* transforms [[buffer(3)]]) {
  RectInstance r = rects[iid];
  constant Affine& a = transforms[r.transform];
  // Пиксель экрана в точках rect'а: масштаб преобразования — корень из |det|. AA и запас вершин — в этих точках.
  // ponytail: масштаб изотропный (sqrt|det|) — при неравномерном масштабе края одной оси размыты, а AA-ramp другой
  // обрезан запасом вершин. Апгрейд-путь: fwidth(d) во фрагменте и запас по осям |c_other| / (|det|·scale).
  float px = 1.0 / (u.scale * max(sqrt(abs(a.c0.x * a.c1.y - a.c1.x * a.c0.y)), 1e-4));
  float pad = kOpaque ? 0.0 : max(r.blur * 3.0, px); // тень выходит за bounds; AA-ramp нужен запас в 1px
  float2 local = unit_corner(vid) * (r.size + 2.0 * pad) - pad;
  RectVarying o;
  o.position = to_clip(apply(a, r.origin + local), u, r.depth);
  o.local = local;
  o.px = px;
  o.iid = iid;
  return o;
}

// p относительно центра, half = size/2. Возвращает расстояние в points, < 0 внутри.
static inline float sd_rounded_box(float2 p, float2 halfSize, float4 radii) {
  float rad = (p.y < 0.0) ? ((p.x < 0.0) ? radii.x : radii.y)
                          : ((p.x < 0.0) ? radii.w : radii.z);
  rad = min(rad, min(halfSize.x, halfSize.y));   // radii = 999 = пилюля, а не исчезнувший rect
  float2 q = abs(p) - halfSize + rad;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - rad;
}

// Доля оборота точки p (относительно центра, y вниз) по часовой от 3 часов (+x), [0, 1) — как у SwiftUI.
static inline float turn_of(float2 p) { return fract(atan2(p.y, p.x) * M_1_PI_F * 0.5 + 1.0); }

// Клин дуги [from, to] (решение 2 плана 17): расстояние в points, < 0 внутри. Концы плоские — лучи из центра, каждый
// режет полуплоскость (s0 — по часовой от луча начала, s1 — против часовой от луча конца). Клин до половины оборота —
// их пересечение (max), шире — объединение (min). Границы полуплоскостей — прямые через центр, не лучи: у клина или
// зазора уже пикселя они почти совпадают, и напротив дуги AA-рампа дала бы «призрак» до 0.5 покрытия. Третья
// полуплоскость (sm, по биссектрисе дуги) — надмножество узкого клина и подмножество широкого: форму и расстояния у
// концов не меняет, отрезает только противоположную половину (I1 ревью Task 2 плана 17).
static inline float sd_arc(float2 p, float from, float to) {
  float a0 = 2.0 * M_PI_F * from, a1 = 2.0 * M_PI_F * to, am = M_PI_F * (from + to);
  float s0 = dot(p, float2(sin(a0), -cos(a0)));
  float s1 = dot(p, float2(-sin(a1), cos(a1)));
  float sm = -dot(p, float2(cos(am), sin(am)));
  return to - from <= 0.5 ? max(max(s0, s1), sm) : min(min(s0, s1), sm);
}

// Покрытие точки экрана p (points) формами clip'а (решение 1 плана 11): произведение AA-покрытий цепочки, 1 — формы нет.
// Пиксель — в локальных точках формы: sqrt|det inv| / scale. ponytail: цепочка — до 4 форм; глубже внешние не
// применяются, а осевая форма своего scissor'а не заводит (батчи квадов, план 11) — поддерево 5+ вложенных осевых форм
// может выйти за внешнюю. Апгрейд-путь — при глубине ≥ 5 scissor по рамкам выпавших внешних форм в DisplayListBuilder.
static inline float clip_coverage(constant ShapeClip* shapes, uint s, float2 p, float scale) {
  float cov = 1.0;
  for (uint k = 0; k < 4u && s != 0u; ++k) {
    constant ShapeClip& c = shapes[s];
    float2 q = apply(c.inv, p);
    float2 hs = c.size * 0.5;   // half — зарезервированное имя типа в MSL
    float d = sd_rounded_box(q - hs, hs, c.radii);
    float px = sqrt(abs(c.inv.c0.x * c.inv.c1.y - c.inv.c1.x * c.inv.c0.y)) / scale;
    cov *= saturate(0.5 - d / max(px, 1e-4));
    s = c.parent;
  }
  return cov;
}

// Цвет градиента таблицы в доле t (решение 4 плана 19): h — заголовок, за ним стопы; до первого и после последнего —
// их цвета, между соседними — линейно (premultiplied).
static inline float4 gradient_at(constant GradientStop* g, uint h, float t) {
  uint k = h + 1u, last = h + uint(g[h].location);
  if (t <= g[k].location) return g[k].color;
  while (k < last && t > g[k + 1u].location) ++k;
  if (k == last) return g[last].color;
  return mix(g[k].color, g[k + 1u].color, (t - g[k].location) / max(g[k + 1u].location - g[k].location, 1e-6));
}

static inline float4 premultiplied(float4 c) { return float4(c.rgb * c.a, c.a); }

fragment float4 rect_fragment(RectVarying in [[stage_in]],
                              constant RectInstance* rects [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]],
                              constant ShapeClip* shapes [[buffer(4)]],
                              constant GradientStop* stops [[buffer(5)]]) {
  RectInstance r = rects[in.iid];
  float2 halfSize = r.size * 0.5;
  float2 p = in.local - halfSize;
  float d = sd_rounded_box(p, halfSize, r.radii);
  float px = in.px;

  // Premultiplied до любого смешивания: рамки с заливкой (I2 ревью Task 2 плана 17 — в straight alpha кромка рамки к
  // прозрачной заливке давала тёмную кайму) и цветов градиента (решение 4 плана 19 — середина к цвету с другой альфой
  // темнела).
  float4 fill = premultiplied(r.color0);
  float4 border = premultiplied(r.borderColor);
  uint kind = r.style & kGradientKind;
  uint table = r.style >> 8;
  bool toBorder = kind == 3u || kind == 6u;
  if (kind != 0u) {
    float t;
    if (kind == 3u) {
      // Угловой рамки (решение 2 плана 17): от 3 часов по часовой, привязан к форме, а не к дуге (как у SwiftUI).
      // Заливка остаётся color0 (у обводки — прозрачная).
      t = turn_of(p);
    } else if (kind == 4u) {
      // Радиальный (решение 4 плана 19): центр в долях рамки и радиусы в points — в заголовке таблицы; без таблицы
      // (императивный paint) — color0 → color1 от центра до вписанного круга.
      float4 h = table != 0u ? stops[table - 1u].color : float4(0.5, 0.5, 0.0, min(halfSize.x, halfSize.y));
      t = (length(in.local - h.xy * r.size) - h.z) / max(h.w - h.z, 1e-4);
    } else {
      // Линейный: по рамке или по точке в сцене на весь её размер (решение 4 плана 19; точка — как у clip_coverage).
      bool scene = (r.style & kSceneSpace) != 0u;
      float2 q = scene ? in.position.xy / u.scale + u.origin : in.local;
      float2 extent = scene ? u.scene : r.size;
      if (kind >= 5u) {
        // По точкам (Task 9 плана 21): проекция на отрезок начало → конец в points, как у SwiftUI; без таблицы — из
        // левого верхнего угла в правый нижний.
        float4 h = table != 0u ? stops[table - 1u].color : float4(0.0, 0.0, 1.0, 1.0);
        float2 a = h.xy * extent, v = (h.zw - h.xy) * extent;
        t = dot(q - a, v) / max(dot(v, v), 1e-8);
      } else {
        t = kind == 1u ? q.x / extent.x : q.y / extent.y;
      }
    }
    t = saturate(t);
    // Таблица: стопы вместо пары цветов, color1.a — opacity (решение 4 плана 19). Два цвета — к color1.
    float4 c = table != 0u ? gradient_at(stops, table - 1u, t) * r.color1.a
                           : mix(toBorder ? border : fill, premultiplied(r.color1), t);
    if (toBorder) border = c; else fill = c;
  }
  if (kOpaque) {
    return float4(fill.rgb, 1.0);                 // без AA и без blending, см. ponytail в Renderer
  }

  float alpha;
  if (r.blur > 0.0) {
    // v1-тень: без offset и spread, borderWidth игнорируется. Вершинный pad 3*blur,
    // затухание кончается на d == blur — запас есть, обрезания нет.
    alpha = 1.0 - smoothstep(-r.blur, r.blur, d);
  } else {
    alpha = saturate(0.5 - d / px);               // 1px AA
    if (r.borderWidth > 0.0) {
      // Штрих обводки круга (Task 9 плана 21): по длине дуги средней линии кольца (радиус rc) от начала дуги (без trim —
      // от 3 часов) со сдвигом phase; on — покрытие рамки. dd — расстояние вдоль линии до середины ближайшего штриха минус
      // полштриха (< 0 внутри); круглые концы — капсула радиуса w вокруг штриха. Доля оборота rel — в окне вокруг дуги,
      // точки зазора дуги — к ближайшему её концу (диски концов дуги).
      float on = 1.0;
      if (table != 0u && stops[table - 1u].dash + stops[table - 1u].gap > 0.0) {
        constant GradientStop& h = stops[table - 1u];
        float w = r.borderWidth * 0.5, rc = min(halfSize.x, halfSize.y) - w;
        float from = saturate(r.trimFrom), span = saturate(r.trimTo) - from;
        float rel = turn_of(p) - from;
        rel -= floor(rel + 0.5 * (1.0 - span));
        float period = h.dash + h.gap;
        float s = rel * 2.0 * M_PI_F * rc + h.phase + 0.5 * (period - h.dash);
        float dd = abs(s - period * floor(s / period) - 0.5 * period) - 0.5 * h.dash;
        on = saturate(0.5 - dd / px);
        if ((r.style & kRoundCap) != 0u) on = max(on, saturate(0.5 - (length(float2(max(dd, 0.0), length(p) - rc)) - w) / px));
      }
      // Полоса: рамка поверх заливки (как у SwiftUI; в пробелах штриха видна заливка). Заливка — до контура фигуры: у
      // обводки по центру он на середине полосы (paint-frame раздут на полстроки), у `strokeBorder` — внешний край.
      float under = (r.style & kCenteredStroke) != 0u ? saturate(0.5 - (d + 0.5 * r.borderWidth) / px) : 1.0;
      float inner = saturate(0.5 - (d + r.borderWidth) / px);
      fill = mix(border * on + fill * under * (1.0 - border.a * on), fill, inner);
    }
  }
  // Доли вне [0, 1] обрезаются, как у SwiftUI (M1 ревью Task 2): перелёт пружины trimTo за 1 — полное кольцо, а не
  // завёрнутый зазор. «Дуги нет» ⇔ trimFrom ≤ 0 && trimTo ≥ 1 — то же условие у BatchBuilder.isOpaque.
  // Зазор на внешнем радиусе уже полупикселя — полное кольцо (M2 ревью Task 2): иначе две AA-кромки шва дают выемку
  // в 0.5 покрытия на луче шва (последние кадры пружины trimTo к 1).
  float from = saturate(r.trimFrom), to = saturate(r.trimTo);
  float span = to - from;
  if (span < 1.0 - px / (4.0 * M_PI_F * min(halfSize.x, halfSize.y))) {   // дуга: у обводки — дуга кольца, у заливки — сектор (ponytail)
    float arc = span > 0.0 ? saturate(0.5 - sd_arc(p, from, to) / px) : 0.0;
    // Круглые концы (решение 4 плана 19): диски радиуса borderWidth/2 на средней линии кольца в концах дуги; покрытие —
    // максимум клина и дисков. Диски лежат в кольце — форма (alpha выше) их не режет.
    if (span > 0.0 && (r.style & kRoundCap) != 0u && r.borderWidth > 0.0) {
      float w = r.borderWidth * 0.5, rc = min(halfSize.x, halfSize.y) - w;
      float a0 = 2.0 * M_PI_F * from, a1 = 2.0 * M_PI_F * to;
      float cap = min(length(p - rc * float2(cos(a0), sin(a0))), length(p - rc * float2(cos(a1), sin(a1)))) - w;
      arc = max(arc, saturate(0.5 - cap / px));
    }
    alpha *= arc;
  }
  if (r.shape != 0u) alpha *= clip_coverage(shapes, r.shape, in.position.xy / u.scale + u.origin, u.scale);
  return fill * alpha;                            // premultiplied
}

struct QuadVarying { float4 position [[position]]; float2 uv; uint iid [[flat]]; };

// ponytail: у квада нет AA по краю — повёрнутая картинка даёт ступеньки (глифам не мешает: край битмапа прозрачный).
// Апгрейд-путь — SDF-style AA края квада, как у rect'а (локальная точка и пиксель в варьирующих). Растеризация глифов
// и декод картинок в масштабе трансформа — см. ponytail в DisplayListBuilder.
vertex QuadVarying quad_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant QuadInstance* quads [[buffer(0)]],
                               constant Uniforms& u [[buffer(1)]],
                               constant Affine* transforms [[buffer(3)]]) {
  QuadInstance q = quads[iid];
  float2 c = unit_corner(vid);
  QuadVarying o;
  o.position = to_clip(apply(transforms[q.transform], q.origin + c * q.size), u, q.depth);
  o.uv = mix(q.uv0, q.uv1, (q.slot >> 31) != 0u ? c.yx : c);   // бит 31 — транспонировать uv (поворот видео)
  o.iid = iid;
  return o;
}

constexpr sampler quad_sampler(filter::linear, address::clamp_to_edge);

static inline float4 shade_quad(float4 t, QuadInstance q, QuadVarying in,
                                constant Uniforms& u, constant ShapeClip* shapes) {
  float cov = q.shape != 0u ? clip_coverage(shapes, q.shape, in.position.xy / u.scale + u.origin, u.scale) : 1.0;
  return float4(t.rgb * q.tint.rgb * q.tint.a, t.a * q.tint.a) * cov;
}

fragment float4 quad_fragment(QuadVarying in [[stage_in]],
                              constant QuadInstance* quads [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]],
                              constant TextureTable& table [[buffer(2)]],
                              constant ShapeClip* shapes [[buffer(4)]]) {
  QuadInstance q = quads[in.iid];
  float4 t = table.tex[min(q.slot & 0x7FFFFFFFu, kTextureSlots - 1u)].sample(quad_sampler, in.uv);
  return shade_quad(t, q, in, u, shapes);
}

fragment float4 quad_bound_fragment(QuadVarying in [[stage_in]],
                                    constant QuadInstance* quads [[buffer(0)]],
                                    constant Uniforms& u [[buffer(1)]],
                                    constant ShapeClip* shapes [[buffer(4)]],
                                    texture2d<float> tex [[texture(0)]]) {
  return shade_quad(tex.sample(quad_sampler, in.uv), quads[in.iid], in, u, shapes);
}

// Как читать текстуру слоя или источник размытия (решение 4 плана 12): uv = origin + uv·size, зажатый в [lo, hi] —
// занятую часть текстуры без полутекселя у края (пул выдаёт текстуры с запасом). step, sigma, radius, saturation —
// только у размытия; refraction, rim — только у стекла (решение 3 плана 20). Зеркало Swift Sampling, 64 байта.
struct Sampling { float2 origin; float2 size; float2 lo; float2 hi; float2 step; float sigma; int radius; float saturation;
                  float refraction; float rim; float pad; };

static inline float2 sample_uv(constant Sampling& s, float2 uv) { return clamp(s.origin + uv * s.size, s.lo, s.hi); }

// Композит слоя (решение 4 плана 12): квад-композит, uv слоя [0, 1] → занятая часть текстуры; tint.a — opacity группы.
// Текстура привязана напрямую (texture(0)), не через таблицу — композит работает и без bindless.
fragment float4 layer_fragment(QuadVarying in [[stage_in]],
                               constant QuadInstance* quads [[buffer(0)]],
                               constant Uniforms& u [[buffer(1)]],
                               constant ShapeClip* shapes [[buffer(4)]],
                               constant Sampling& s [[buffer(5)]],
                               texture2d<float> tex [[texture(0)]]) {
  QuadInstance q = quads[in.iid];
  float4 t = tex.sample(quad_sampler, sample_uv(s, in.uv));   // premultiplied
  float cov = q.shape != 0u ? clip_coverage(shapes, q.shape, in.position.xy / u.scale + u.origin, u.scale) : 1.0;
  return float4(t.rgb * q.tint.rgb * q.tint.a, t.a * q.tint.a) * cov;
}

// Нормаль sd_rounded_box (единичный градиент, наружу), тот же выбор радиуса: у угла — от центра скругления, у стороны —
// ось ближайшей стороны. Без NaN: в центре — ось, на осях симметрии знак +.
static inline float2 sd_rounded_box_normal(float2 p, float2 halfSize, float4 radii) {
  float rad = (p.y < 0.0) ? ((p.x < 0.0) ? radii.x : radii.y)
                          : ((p.x < 0.0) ? radii.w : radii.z);
  rad = min(rad, min(halfSize.x, halfSize.y));
  float2 q = abs(p) - halfSize + rad;
  float2 n = max(q.x, q.y) > 0.0 ? normalize(max(q, 0.0)) : (q.x > q.y ? float2(1.0, 0.0) : float2(0.0, 1.0));
  return copysign(n, p);
}

// Стекло (решение 3 плана 20): композит подложки (захват под рамкой, малое размытие, насыщенность) по SDF её формы
// (`shapes[q.shape]`, радиусы стекла). d — расстояние до края (< 0 внутри), полоса band = saturate(1 + d / edge),
// edge = min(12 pt, половина меньшей стороны). Преломление: выборка на strength · band² · min(8 pt, edge / 2) внутрь
// вдоль нормали — у края линза увеличивает, в центре сдвига нет; потолок edge / 2 держит глубину выборки монотонной
// (кромка не складывается) и не пускает её за центр. Нормаль — по радиусам не меньше edge: у `.rect` и малых радиусов
// без диагонального шва в углах (d, полоса и покрытие — по настоящим). Кромка: + белый · rim · 0.35 · saturate(1 − |d| /
// 1.5 pt), ярче сверху-слева (0.6 + 0.4 · dot(n, (−1, −1)/√2)). Тон — rect ноды поверх композита (как у материала),
// покрытие — формой.
// ponytail: сдвиг и кромка — в points формы (под масштабом трансформа не масштабируются). Калибровка (8 pt, 0.35,
// 1.5 pt, 12 pt) — на глаз, ручки здесь.
// ponytail: запас захвата — 3σ (у `.clear` 3 pt), сдвиг — до 6 pt (edge / 2): у края clip'а (скролл) выборка
// выходит из захвата и зажимается в его край — `.clear` может повторить строку тонкой полосой. Апгрейд — запас
// захвата max(3σ, сдвиг).
fragment float4 glass_fragment(QuadVarying in [[stage_in]],
                               constant QuadInstance* quads [[buffer(0)]],
                               constant Uniforms& u [[buffer(1)]],
                               constant ShapeClip* shapes [[buffer(4)]],
                               constant Sampling& s [[buffer(5)]],
                               texture2d<float> tex [[texture(0)]]) {
  QuadInstance q = quads[in.iid];
  float2 sp = in.position.xy / u.scale + u.origin;              // точка экрана, points
  constant ShapeClip& c = shapes[q.shape];
  float2 hs = c.size * 0.5;
  float2 lp = apply(c.inv, sp) - hs;                             // от центра формы, points формы
  float edge = min(12.0, min(hs.x, hs.y));
  float d = sd_rounded_box(lp, hs, c.radii);
  float2 n = sd_rounded_box_normal(lp, hs, max(c.radii, float4(edge)));
  n = float2(dot(c.inv.c0, n), dot(c.inv.c1, n));               // градиент в экран: Jᵀ·n (J — линейная часть inv)
  n *= rsqrt(max(dot(n, n), 1e-8));
  float band = saturate(1.0 + d / edge);
  float2 shift = -n * (s.refraction * band * band * min(8.0, 0.5 * edge));   // внутрь, points экрана
  float2 uv = in.uv + shift * (q.uv1 - q.uv0) / q.size;         // квад — box экрана, uv0…uv1 — он же в захвате
  float4 t = tex.sample(quad_sampler, sample_uv(s, uv));        // premultiplied
  float rim = s.rim * 0.35 * saturate(1.0 - abs(d) / 1.5) * (0.6 + 0.4 * dot(n, float2(-M_SQRT1_2_F, -M_SQRT1_2_F)));
  t = min(t + rim, 1.0);                                         // свет: rgb ≤ a сохраняется
  float cov = clip_coverage(shapes, q.shape, sp, u.scale);
  return float4(t.rgb * q.tint.rgb * q.tint.a, t.a * q.tint.a) * cov;
}

// Эффект слоя (решение 2 плана 20): вход фрагментной функции эффекта — layout QuadVarying (имена полей те же: по ним Metal
// связывает её с quad_vertex), параметры — зеркало Swift BlinkLayerEffect, 64 байта, buffer 6: size — рамка слоя, inset —
// от её угла до рамки ноды (points экрана), time — время показа кадра. Функции приложения объявляют свои копии (pad можно
// опустить). uv [0, 1] — по рамке слоя, текстура layer — ровно она; результат — premultiplied.
struct BlinkLayerVarying { float4 position [[position]]; float2 uv; uint iid [[flat]]; };
struct BlinkLayerEffect { float4 parameters; float2 size; float2 inset; float time; float3 pad; };

// Хэш ячейки в [0, 1): целочисленный — у sin-хэша на GPU полосы и потеря точности.
static inline float cell_hash(int2 c, uint seed) {
  uint h = uint(c.x) * 0x8da6b343u ^ uint(c.y) * 0xd8163841u ^ seed * 0xcb1ab31fu;
  h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
  return float(h) * (1.0 / 4294967296.0);
}

// Вне текстуры — прозрачно: частица, чей источник за краем слоя, пуста.
constexpr sampler effect_sampler(filter::linear, address::clamp_to_zero);

// Растворение «Танос» (решение 2 плана 20): parameters.x — progress 0…1, .y — seed. Ячейки 2.5 pt от угла рамки ноды; у
// каждой порог 0.6·h и направление вверх-вправо (20°…70° над горизонталью). Ячейка, чей порог позади progress, — частица:
// жизнь t = (progress − порог) / 0.4, сдвиг растёт как t² до запаса (min inset), яркость гаснет как 1 − t. Сбор по
// выходной ячейке: пиксель берёт содержимое из точки на сдвиг ниже-левее — один сэмпл на пиксель. progress 0 — сэмпл на
// месте (как без эффекта), 1 — у всех ячеек t = 1, прозрачно.
// ponytail: частица — кусок содержимого под выходной ячейкой, а не прослеженная исходная (точное рассеяние — поиск
// источника по конусу направлений, в N раз дороже). Калибровка на глаз: ячейка 2.5 pt, доля порогов 0.6, разброс углов.
fragment float4 blink_dissolve(BlinkLayerVarying in [[stage_in]], texture2d<float> layer [[texture(0)]],
                               constant BlinkLayerEffect& e [[buffer(6)]]) {
  float2 p = in.uv * e.size;                                  // точка слоя, points
  int2 cell = int2(floor((p - e.inset) / 2.5));
  uint seed = as_type<uint>(e.parameters.y);
  float t = saturate((e.parameters.x - cell_hash(cell, seed) * 0.6) / 0.4);
  if (t >= 1.0) return float4(0.0);
  float a = (20.0 + 50.0 * cell_hash(cell + int2(7919, 104729), seed)) * (M_PI_F / 180.0);
  float2 src = p - float2(cos(a), -sin(a)) * (min(e.inset.x, e.inset.y) * t * t);
  return layer.sample(effect_sampler, src / e.size) * (1.0 - t);
}

// Порог альфы (Task 10 плана 21, `LayerEffect.alphaThreshold`, «липкие» капли поверх размытия): parameters.x — порог,
// .y — полуширина сглаживания (не меньше 1e-4: у smoothstep с равными краями результат не определён). Альфа —
// smoothstep порога, цвет — без альфы (un-premultiply); результат — premultiplied.
fragment float4 blink_alpha_threshold(BlinkLayerVarying in [[stage_in]], texture2d<float> layer [[texture(0)]],
                                      constant BlinkLayerEffect& e [[buffer(6)]]) {
  float4 c = layer.sample(effect_sampler, in.uv);
  float w = max(e.parameters.y, 1e-4);
  float a = smoothstep(e.parameters.x - w, e.parameters.x + w, c.a);
  return c.a > 1e-4 ? float4(c.rgb * (a / c.a), a) : float4(0.0);
}

// Тень по альфе (Task 10 плана 21, `.contentShadow`): под содержимым слоя (over) — альфа его размытой копии (texture(1),
// шаг размытия плана 12; карта в buffer 5 — со сдвигом тени), тонированная parameters — цветом тени, premultiplied.
// Копия за своим краем зажата в крайний тексель — он прозрачен: запас слоя — 3σ + |сдвиг|.
fragment float4 blink_content_shadow(BlinkLayerVarying in [[stage_in]], texture2d<float> layer [[texture(0)]],
                                     texture2d<float> blurred [[texture(1)]], constant Sampling& s [[buffer(5)]],
                                     constant BlinkLayerEffect& e [[buffer(6)]]) {
  float4 c = layer.sample(effect_sampler, in.uv);
  float a = blurred.sample(quad_sampler, sample_uv(s, in.uv)).a;
  return c + e.parameters * (a * (1.0 - c.a));
}

// Тестовая функция эффекта (решение 2 плана 20): инверсия rgb при той же альфе (premultiplied: a − rgb). Ищется по имени
// тем же путём, что функции приложения: тест композита через функцию.
fragment float4 blink_test_invert(BlinkLayerVarying in [[stage_in]], texture2d<float> layer [[texture(0)]],
                                  constant BlinkLayerEffect& e [[buffer(6)]]) {
  float4 c = layer.sample(effect_sampler, in.uv);
  return float4(c.a - c.rgb, c.a);
}

struct FSVarying { float4 position [[position]]; float2 uv; };

// Треугольник на весь viewport (решение 4 плана 12): uv (0, 0) — левый верхний угол цели.
vertex FSVarying fs_vertex(uint vid [[vertex_id]]) {
  float2 uv = float2((vid << 1) & 2u, vid & 2u);
  FSVarying o;
  o.position = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
  o.uv = uv;
  return o;
}

// Уменьшение вдвое (или копия рамки источника): одна билинейная выборка в центре 2×2 — среднее четырёх текселей.
fragment float4 downsample_fragment(FSVarying in [[stage_in]], constant Sampling& s [[buffer(0)]],
                                    texture2d<float> tex [[texture(0)]]) {
  return tex.sample(quad_sampler, sample_uv(s, in.uv));
}

// Раздельный Гаусс (решение 4 плана 12): 2·radius + 1 выборок вдоль step, веса exp(−i²/2σ²); насыщенность —
// смесь с яркостью (premultiplied: линейна по альфе), зажатая в [0, a].
fragment float4 blur_fragment(FSVarying in [[stage_in]], constant Sampling& s [[buffer(0)]],
                              texture2d<float> tex [[texture(0)]]) {
  float2 uv = s.origin + in.uv * s.size;
  float k = -0.5 / (s.sigma * s.sigma);
  float4 sum = 0.0;
  float wsum = 0.0;
  for (int i = -s.radius; i <= s.radius; ++i) {
    float w = exp(float(i * i) * k);
    sum += w * tex.sample(quad_sampler, clamp(uv + s.step * float(i), s.lo, s.hi));
    wsum += w;
  }
  float4 c = sum / wsum;
  if (s.saturation != 1.0) {
    float l = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));
    c.rgb = clamp(mix(float3(l), c.rgb, s.saturation), 0.0, c.a);
  }
  return c;
}
