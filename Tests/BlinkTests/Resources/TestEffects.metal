#include <metal_stdlib>
using namespace metal;

// Функция эффекта слоя из бандла тестов (Task 10 плана 21): `LayerEffect(function: "test_bundle_green", bundle: .module)`
// находит её в default.metallib бандла ресурсов тестов, без бандла — не находит. Объявления — копии из doc-комментария
// `LayerEffect`, как в функциях приложения.
struct BlinkLayerVarying { float4 position [[position]]; float2 uv; uint iid [[flat]]; };
struct BlinkLayerEffect { float4 parameters; float2 size; float2 inset; float time; };

// Зелёный по альфе содержимого.
fragment float4 test_bundle_green(BlinkLayerVarying in [[stage_in]], texture2d<float> layer [[texture(0)]],
                                  constant BlinkLayerEffect& e [[buffer(6)]]) {
  constexpr sampler s(filter::linear, address::clamp_to_zero);
  float a = layer.sample(s, in.uv).a;
  return float4(0.0, a, 0.0, a);
}
