#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Coordinates are in points. Quantize across the brush, not along each filament.
[[ stitchable ]] half4 brushed(float2 p, half4 base, float2 size, float2 tilt, float strength) {
    float2 uv = p / max(size, 1.f);
    float2 cell = floor(float2(p.x * .11, (p.y + .08 * p.x) * 2.5));
    float3 seed = fract(cell.xyx * float3(.1031, .1030, .0973));
    seed += dot(seed, seed.yzx + 33.33);
    float grain = fract((seed.x + seed.y) * seed.z) - .5;
    float d = uv.x + uv.y * (.32 + tilt.y * .3) - .43 - tilt.x * .67;
    float light = .19 * exp(-24.f*d*d) + .045 * cos(18.f*d) + grain * .085;
    return half4(clamp(base.rgb + half(light * strength) * base.a, 0.h, base.a), base.a);
}

[[ stitchable ]] half4 edgeGlow(float2 p, half4 ink, float2 touch, float phase) {
    float d = distance(p, touch);
    float wave = (d - phase * 330.f) / 32.f;
    float energy = .85 * exp(-d*d / 7000.f) + .78 * exp(-wave*wave) * (1.f - phase);
    return ink * half(saturate(energy));
}

[[ stitchable ]] float2 refractionWave(float2 p, float2 size, float progress) {
    float d = (p.x + .18*p.y) / max(size.x + .18*size.y, 1.f) - mix(-.32f, 1.32f, progress);
    return p + float2(2.6, 1.35) * sin(42.f*d) * exp(-85.f*d*d);
}

[[ stitchable ]] half4 ditherWave(float2 p, SwiftUI::Layer layer, float2 size, float progress) {
    half4 c = layer.sample(p);
    float d = (p.x + .18*p.y) / max(size.x + .18*size.y, 1.f) - mix(-.32f, 1.32f, progress);
    float2 grid = floor(p * 1.5);
    float screen = fract(52.982 * fract(dot(grid, float2(.06711056, .00583715))));
    float shimmer = exp(-72.f*d*d) * (.12 + .15 * (screen - .5));
    return half4(mix(c.rgb, half3(.58h,.87h,1.h) * c.a, half(shimmer)), c.a);
}
