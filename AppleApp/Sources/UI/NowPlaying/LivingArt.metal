#include <metal_stdlib>
using namespace metal;

// One seamless loop for system artwork. No clock or controls baked into the image.

// Smooth value noise, cheap: a hash on the lattice, cubic blend.
static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float valueNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i), b = hash21(i + float2(1, 0));
    float c = hash21(i + float2(0, 1)), d = hash21(i + float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Two octaves, centred on 0.
static float organic(float2 p) {
    return (valueNoise(p) - 0.5) + 0.5 * (valueNoise(p * 2.03 + 17.1) - 0.5);
}

/// Slow organic warp: each pixel samples from a point displaced by a
/// drifting noise field. `amplitude` is in points of the layer being
/// distorted; `scale` is the noise feature size in points.
static float2 livingWarp(float2 position, float time, float amplitude, float scale) {
    float2 p = position / scale;
    float t = time * 0.11;
    float dx = organic(p + float2(t, t * 0.63));
    float dy = organic(p + float2(31.7 - t * 0.71, 11.3 + t * 0.4));
    return position + amplitude * float2(dx, dy);
}

/// Drifting light plus glints, on the (already blurred) enlarged cover.
///
/// - Light: a very wide soft pool of brightness wandering on a slow
///   Lissajous path, lifting the cover's own colour (never adding white).
/// - Glints: up to 6 four-point stars at precomputed specular points of the
///   cover. `glints` packs x, y, size, intensity per glint (points, 0…1);
///   intensity is 0 for glints that are not flashing this frame. `count` is
///   the number of floats (SwiftUI passes the array's length).
static half4 livingLight(float2 position, half4 color, float time, float2 size,
                                   float light, device const float *glints, int count) {
    float3 c = float3(color.rgb);
    float2 uv = position / max(size, float2(1));

    // Wandering light pool, ~60 % of the frame wide.
    float2 centre = float2(0.5 + 0.32 * sin(time * 0.043), 0.45 + 0.22 * sin(time * 0.031 + 1.7));
    float2 d = (uv - centre) * float2(size.x / max(size.y, 1.0), 1.0);
    float pool = exp(-dot(d, d) / 0.18);
    c *= 1.0 + light * pool;

    // Glints: a soft core and two thin crossing rays in a warm white that
    // leans toward the cover's own hue, screened on so nothing clips.
    float3 hue = c / max(max(c.r, c.g), max(c.b, 0.001));
    float3 tint = mix(float3(1.0), hue, 0.3);
    float g = 0.0;
    for (int i = 0; i < count / 4; i++) {
        float4 gl = float4(glints[i * 4], glints[i * 4 + 1], glints[i * 4 + 2], glints[i * 4 + 3]);
        if (gl.w <= 0.0) continue;
        float2 q = (position - gl.xy) / max(gl.z, 1.0);
        // A slight twist as it flashes, as in a printed star catching light.
        float a = 0.35 * gl.w + float(i) * 0.6;
        float2 r = float2(q.x * cos(a) - q.y * sin(a), q.x * sin(a) + q.y * cos(a));
        float core = exp(-dot(q, q) * 9.0);
        float rays = exp(-abs(r.x) * 28.0 - abs(r.y) * 2.2) + exp(-abs(r.y) * 28.0 - abs(r.x) * 2.2);
        g += gl.w * (core * 0.9 + rays * 0.6);
    }
    c = min(c, float3(1.0));
    c += (1.0 - c) * tint * min(g, 1.0);
    return half4(half3(c), color.a);
}

kernel void livingArtwork(texture2d<half, access::sample> cover [[texture(0)]],
                          texture2d<half, access::write> output [[texture(1)]],
                          constant float2 &animation [[buffer(0)]],
                          device const float *glints [[buffer(1)]],
                          uint2 pixel [[thread_position_in_grid]]) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 size(output.get_width(), output.get_height());
    float2 pos = float2(pixel) + 0.5;
    float phase = animation.x, intensity = animation.y;
    float t = (1 - cos(phase)) * 0.5;
    float2 warped = livingWarp(pos, t * 5, 3 * intensity * t, 160);
    float2 uv = (warped / size - 0.5) / (1 + 0.035 * intensity * t) + 0.5;
    uv.x += 0.005 * sin(phase) * t * intensity;
    half4 color = cover.sample(linearSampler, uv);
    output.write(livingLight(pos, color, t * 36, size, t * 0.1 * intensity, glints, 8), pixel);
}
