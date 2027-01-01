// The DJ orb: a glass ball with coloured liquid turning inside it.
// BitChord's own shader, under the project's GPLv3. Plain maths: a ray-less
// sphere normal, sine-warped coordinates for the liquid, and analytic lights.
//
// All motion comes from three angles that wrap at 2π, and each is only ever
// used in whole multiples, so the wrap is seamless and precision never drifts.

#include <metal_stdlib>
using namespace metal;

// Matches DJOrbUniforms in DJOrbRenderer.swift.
struct DJOrbUniforms {
    float4 deep, main, accent, light;
    float4 angles;  // flow, turn, swell
    float side;     // drawable width in pixels
};

vertex float4 djOrbVertex(uint id [[vertex_id]]) {
    float2 corner = float2((id << 1) & 2, id & 2);
    return float4(corner * 2 - 1, 0, 1);
}

// Ball radius as a share of the half side; the rest holds the halo.
constant float radius = 0.86;

// Each axis is pushed around by a wave along another one, twice, which folds
// straight stripes into curling ribbons.
static float3 swirl(float3 q, float3 a) {
    q += 0.62 * sin(q.yzx * 1.9 + float3(a.x, 2.1 - a.y, 4.2 + a.z));
    q += 0.34 * sin(q.zxy * 3.2 + float3(1.3 - a.z, a.x + 3.7, a.y));
    return q;
}

// A fixed per-pixel offset of under one 8-bit step, to break up banding.
static float dither(float2 pixel) {
    uint2 p = uint2(pixel);
    uint h = p.x * 73856093u ^ p.y * 19349663u;
    h = (h ^ (h >> 13)) * 0x5bd1e995u;
    return (float(h >> 24) / 255.0 - 0.5) / 255.0;
}

fragment float4 djOrbFragment(float4 position [[position]],
                              constant DJOrbUniforms &u [[buffer(0)]]) {
    float2 p = (position.xy / u.side * 2 - 1) * float2(1, -1) / radius;
    float r2 = dot(p, p), r = sqrt(r2);
    float pixel = 2 / (u.side * radius);
    float3 a = u.angles.xyz;

    // Outside: a soft halo that is gone before the edge of the view.
    float reach = saturate((1 / radius - r) / (1 / radius - 1));
    float halo = 0.42 * reach * reach * reach;
    float3 haloColour = mix(u.main.rgb, u.accent.rgb, 0.5 + 0.5 * sin(atan2(p.y, p.x) + a.y));
    float cover = saturate((1 - r) / (pixel * 1.6) + 0.5);
    if (cover <= 0) {
        float alpha = saturate(halo + dither(position.xy));
        return float4(haloColour * alpha, alpha);
    }

    float z = sqrt(saturate(1 - r2));
    // The liquid sits on a tilted, turning ball seen through the glass.
    float3 n = float3(p, z);
    float c = cos(a.y), s = sin(a.y);
    float3 t = float3(n.x, 0.87 * n.y - 0.49 * n.z, 0.49 * n.y + 0.87 * n.z);
    float3 q = swirl(float3(c * t.x + s * t.z, t.y, c * t.z - s * t.x) * 1.25, a);

    float bandA = 0.5 + 0.5 * sin(q.x * 2.4 + q.y * 1.2 + a.z);
    float bandB = 0.5 + 0.5 * sin(q.y * 2.7 - q.z * 1.6 - a.x);
    float bandC = 0.5 + 0.5 * sin(q.z * 2.9 + q.x * 1.4 + a.x + 1.9);
    float3 colour = mix(u.deep.rgb, u.main.rgb, smoothstep(0.0, 0.9, bandA));
    colour = mix(colour, u.accent.rgb, smoothstep(0.35, 1.05, bandB));
    colour = mix(colour, u.light.rgb, 0.85 * smoothstep(0.55, 1.05, bandC) * (1 - 0.5 * bandB));

    // Silk: soft sheets of light where the liquid folds, and dark water between.
    float wave = q.x * 1.9 - q.z * 2.3 + q.y * 1.4;
    float fold = 1 - abs(sin(wave + a.y));
    fold *= fold * fold;
    colour += fold * (0.05 + 0.30 * bandC) * mix(u.light.rgb, float3(1), 0.2);
    float trough = 1 - abs(sin(wave * 0.8 - a.z + 1.1));
    colour = mix(colour, u.deep.rgb, 0.6 * trough * trough * (1 - bandB));

    // A second, deeper layer that slides against the first, for parallax.
    float2 under = p * (1.6 - 0.7 * z);
    float mist = sin(under.x * 2.6 + q.y + a.x) * sin(under.y * 2.3 - q.x - a.z);
    colour += smoothstep(0.1, 0.9, mist) * 0.2 * u.light.rgb * z;
    colour = mix(colour, u.deep.rgb, smoothstep(0.1, 0.9, -mist) * 0.35);

    // Keep the mixes jewel-bright rather than milky.
    float grey = dot(colour, float3(0.25, 0.65, 0.10));
    colour = saturate(mix(float3(grey), colour, 1.22));

    // Depth: darker towards the limb, lit from within, slowly swelling.
    colour *= 0.52 + 0.56 * z;
    float2 heart = p - 0.22 * float2(cos(a.x), sin(a.z));
    colour += u.main.rgb * (0.20 + 0.06 * sin(2 * a.z)) * exp(-3.5 * dot(heart, heart));

    // Glass: a coloured rim, brightest opposite the lamp, and a soft highlight.
    float edge = 1 - z;
    float rim = edge * edge * edge;
    float facing = dot(p, float2(0.55, -0.83)) / max(r, 0.001);
    float3 rimColour = mix(mix(u.accent.rgb, u.light.rgb, 0.5 + 0.5 * sin(a.x + p.x * 2)), float3(1), 0.25);
    colour = mix(colour, rimColour, saturate(rim * (0.85 + 0.6 * facing)));
    // A crescent of light gathered by the glass, opposite the lamp.
    float crescent = saturate(facing) * r2 * r2 * saturate((1 - r) * 5);
    colour += 0.28 * crescent * mix(u.light.rgb, u.accent.rgb, 0.5);
    float2 lamp = p - float2(-0.38, 0.46);
    float2 tilted = float2(lamp.x + lamp.y, (lamp.x - lamp.y) * 0.62);
    float d = dot(tilted, tilted);
    colour += 0.38 * exp(-9 * d) + 0.45 * exp(-70 * d);

    // Roll bright parts off smoothly instead of clipping them flat.
    colour = colour / (1 + 0.16 * colour * colour * colour);

    colour = saturate(colour + dither(position.xy));
    float alpha = cover + halo * (1 - cover);
    return float4(colour * cover + haloColour * halo * (1 - cover), alpha);
}
