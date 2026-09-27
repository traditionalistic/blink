#include <metal_stdlib>
using namespace metal;

struct Uniforms { float2 viewport; float scale; float pad; float2 origin; float2 pad2; };

struct RectInstance {
  float2 origin; float2 size;
  float4 radii;          // tl, tr, br, bl
  float4 color0; float4 color1; float4 borderColor;
  float borderWidth; float blur; float gradientAxis; float depth;
  uint transform; uint shape; float trimFrom; float trimTo;
};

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
// ponytail: скругление концов — апгрейд: полукруги радиуса lineWidth/2 в серединах концов кольца.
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

fragment float4 rect_fragment(RectVarying in [[stage_in]],
                              constant RectInstance* rects [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]],
                              constant ShapeClip* shapes [[buffer(4)]]) {
  RectInstance r = rects[in.iid];
  float2 halfSize = r.size * 0.5;
  float d = sd_rounded_box(in.local - halfSize, halfSize, r.radii);
  float px = in.px;

  float4 fill = r.color0;
  float4 border = r.borderColor;
  if (r.gradientAxis > 2.5) {
    // Угловой градиент рамки (решение 2 плана 17): от 3 часов по часовой, привязан к форме, а не к дуге (как у
    // SwiftUI). Заливка остаётся color0 (у обводки — прозрачная).
    border = mix(r.borderColor, r.color1, turn_of(in.local - halfSize));
  } else if (r.gradientAxis > 0.5) {
    float t = r.gradientAxis < 1.5 ? in.local.x / r.size.x : in.local.y / r.size.y;
    fill = mix(r.color0, r.color1, saturate(t));
  }
  if (kOpaque) {
    return float4(fill.rgb, 1.0);                 // без AA и без blending, см. ponytail в Renderer
  }
  // Premultiplied до смешивания рамки с заливкой (I2 ревью Task 2 плана 17): в straight alpha кромка рамки к прозрачной
  // заливке тянула rgb к чёрному и потом ещё раз умножалась на альфу — тёмная кайма по внутреннему краю обводки.
  // ponytail: цвета градиентов (mix выше) смешиваются в straight alpha — градиент к цвету с другой альфой темнеет в
  // середине. Апгрейд — premultiply color0/color1/borderColor до mix градиента.
  fill.rgb *= fill.a; border.rgb *= border.a;

  float alpha;
  if (r.blur > 0.0) {
    // v1-тень: без offset и spread, borderWidth игнорируется. Вершинный pad 3*blur,
    // затухание кончается на d == blur — запас есть, обрезания нет.
    alpha = 1.0 - smoothstep(-r.blur, r.blur, d);
  } else {
    alpha = saturate(0.5 - d / px);               // 1px AA
    if (r.borderWidth > 0.0) {
      float inner = saturate(0.5 - (d + r.borderWidth) / px);
      fill = mix(border, fill, inner);
    }
  }
  // Доли вне [0, 1] обрезаются, как у SwiftUI (M1 ревью Task 2): перелёт пружины trimTo за 1 — полное кольцо, а не
  // завёрнутый зазор. «Дуги нет» ⇔ trimFrom ≤ 0 && trimTo ≥ 1 — то же условие у BatchBuilder.isOpaque.
  // Зазор на внешнем радиусе уже полупикселя — полное кольцо (M2 ревью Task 2): иначе две AA-кромки шва дают выемку
  // в 0.5 покрытия на луче шва (последние кадры пружины trimTo к 1).
  float from = saturate(r.trimFrom), to = saturate(r.trimTo);
  float span = to - from;
  if (span < 1.0 - px / (4.0 * M_PI_F * min(halfSize.x, halfSize.y))) {   // дуга: у обводки — дуга кольца, у заливки — сектор (ponytail)
    alpha = span > 0.0 ? alpha * saturate(0.5 - sd_arc(in.local - halfSize, from, to) / px) : 0.0;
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

fragment float4 quad_fragment(QuadVarying in [[stage_in]],
                              constant QuadInstance* quads [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]],
                              constant TextureTable& table [[buffer(2)]],
                              constant ShapeClip* shapes [[buffer(4)]]) {
  QuadInstance q = quads[in.iid];
  float4 t = table.tex[min(q.slot & 0x7FFFFFFFu, kTextureSlots - 1u)].sample(quad_sampler, in.uv);   // premultiplied
  float cov = q.shape != 0u ? clip_coverage(shapes, q.shape, in.position.xy / u.scale + u.origin, u.scale) : 1.0;
  return float4(t.rgb * q.tint.rgb * q.tint.a, t.a * q.tint.a) * cov;
}

// Как читать текстуру слоя или источник размытия (решение 4 плана 12): uv = origin + uv·size, зажатый в [lo, hi] —
// занятую часть текстуры без полутекселя у края (пул выдаёт текстуры с запасом). step, sigma, radius, saturation —
// только у размытия. Зеркало Swift Sampling, 64 байта.
struct Sampling { float2 origin; float2 size; float2 lo; float2 hi; float2 step; float sigma; int radius; float saturation;
                  float pad0; float pad1; float pad2; };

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
