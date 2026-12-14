#include <CoreImage/CoreImage.h>

extern "C" float4 folioInvertLightness(coreimage::sample_t s, float lo, float hi) {
    float3 c = s.a > 0.0 ? s.rgb / s.a : s.rgb;
    float k = 1.0 - (max(c.r, max(c.g, c.b)) + min(c.r, min(c.g, c.b)));
    float3 inv = clamp(c + k, 0.0, 1.0);
    float3 outc = lo + inv * (hi - lo);
    return float4(outc * s.a, s.a);
}
