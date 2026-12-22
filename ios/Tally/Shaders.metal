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
    return p + float2(7.6, 3.8) * sin(39.f*d) * exp(-88.f*d*d);
}

[[ stitchable ]] half4 ditherWave(float2 p, SwiftUI::Layer layer, float2 size, float progress) {
    half4 c = layer.sample(p);
    float d = (p.x + .18*p.y) / max(size.x + .18*size.y, 1.f) - mix(-.32f, 1.32f, progress);
    float2 grid = floor(p / 2.2f);
    float screen = fract(52.982 * fract(dot(grid, float2(.06711056, .00583715))));
    float band = exp(-99.f*d*d);
    float sparkle = smoothstep(.60f, .88f, screen + .46f * band);
    half3 prism = half3(.62f + .38f * cos(float3(0.f, 2.1f, 4.2f) + d*31.f + screen*2.f));
    half3 refracted = half3(layer.sample(p + float2(3.f*band,0)).r, c.g,
                            layer.sample(p - float2(3.f*band,0)).b);
    return half4(mix(min(refracted,half3(c.a)), prism*c.a, half(band*(.13f+.76f*sparkle))), c.a);
}

// Break a transient row image into drifting grains. The deletion never waits for the shader.
[[ stitchable ]] half4 scatterRow(float2 p, SwiftUI::Layer layer, float2 size, float phase) {
    float2 cell = floor(p / 2.4f);
    float2 seed = fract(sin(float2(dot(cell,float2(13.1f,71.7f)),dot(cell,float2(43.9f,17.3f))))*43758.5f);
    float age = saturate((phase - .47f*(1.f-p.x/size.x) + .11f*(seed.x-.5f)) / .51f);
    float2 wind = float2(12.f+54.f*seed.x, 10.f+60.f*seed.y);
    half4 ink = layer.sample(p + wind*age*age);
    float glint = smoothstep(0.f,.13f,age)*(1.f-smoothstep(.13f,.34f,age));
    ink.rgb = mix(ink.rgb,half3(.66h,1.h,.97h)*ink.a,half(glint));
    return ink * half(1.f-smoothstep(.12f+.47f*seed.y,.99f,age));
}
