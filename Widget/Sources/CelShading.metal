#include <metal_stdlib>
#include <RealityKit/RealityKit.h>

using namespace metal;

// Stylized 3-step toon/cel surface shader for VeraCity.app.
// Uses the smooth world-space geometric normal (ignoring noisy AI-mesh normal
// and roughness maps) with a warm key light, cool shadow tint, soft hemisphere
// fill, subtle rim highlight, and emissive + cutout-alpha preservation.
// Transparent/alpha-blended materials (eyes, irises, lashes, brows, glass) are
// skipped on the Swift side so they keep their original PBR blending intact.
//
// Custom parameter packing (CustomMaterial.custom.value):
//   x: 1.0 if base_color texture is bound, else 0.0
//   y: 1.0 if emissive_color texture is bound, else 0.0
//   z: reserved (0.0)
//   w: emissive intensity multiplier
[[visible]]
void veraCelSurface(realitykit::surface_parameters params) {
    auto surface = params.surface();
    auto geom = params.geometry();
    auto mats = params.material_constants();
    auto tex = params.textures();
    float4 flags = params.uniforms().custom_parameter();

    constexpr sampler linearSampler(
        coord::normalized,
        address::repeat,
        filter::linear,
        mip_filter::linear
    );

    float2 uv = geom.uv0();
    // USD textures have flipped V relative to Metal's top-left origin.
    uv.y = 1.0f - uv.y;

    half3 base = max(half3(0.0h), half3(mats.base_color_tint()));
    half alpha = clamp(half(mats.opacity_scale()), 0.0h, 1.0h);

    if (flags.x > 0.5f) {
        half4 sampled = tex.base_color().sample(linearSampler, uv);
        base *= max(half3(0.0h), sampled.rgb);
        alpha *= clamp(sampled.a, 0.0h, 1.0h);
    }

    // Geometric world-space normal flattens noisy AI-generated normal maps.
    // Guard against zero-length normals on degenerate AI-mesh triangles so
    // normalize() never produces NaN/splotchy artifacts.
    float3 rawN = geom.normal();
    float3 N = (length_squared(rawN) > 1e-6f) ? normalize(rawN) : float3(0.0f, 1.0f, 0.0f);
    float3 rawV = geom.view_direction();
    float3 V = (length_squared(rawV) > 1e-6f) ? normalize(rawV) : float3(0.0f, 0.0f, 1.0f);

    // Warm overhead three-quarter key light.
    float3 L = normalize(float3(0.42f, 0.78f, 0.46f));
    float ndl = dot(N, L);

    // Crisp 3-step cel ramp with subtle anti-aliased transitions.
    half bandMid = half(smoothstep(-0.06f, 0.04f, ndl));
    half bandLit = half(smoothstep(0.42f, 0.52f, ndl));

    half3 shadowTint = half3(0.62h, 0.64h, 0.74h);
    half3 midTint    = half3(0.92h, 0.92h, 0.95h);
    half3 litTint    = half3(1.07h, 1.05h, 1.00h);

    half3 ramp = mix(shadowTint, midTint, bandMid);
    ramp = mix(ramp, litTint, bandLit);

    // Soft sky-to-ground hemisphere ambient so shaded areas stay painterly.
    half hemi = half(clamp(N.y * 0.5f + 0.5f, 0.0f, 1.0f));
    ramp *= mix(half3(0.92h, 0.93h, 0.98h), half3(1.03h, 1.02h, 1.00h), hemi);

    // Subtle view-dependent rim light for crisp character/prop silhouettes.
    float fresnel = pow(clamp(1.0f - max(dot(N, V), 0.0f), 0.0f, 1.0f), 3.0f);
    half rim = half(smoothstep(0.48f, 0.78f, fresnel)) * 0.20h * (0.35h + 0.65h * bandMid);

    // Preserve emissive glow (Cyber-Suit seams, Synthwave neon, lanterns, etc.).
    half3 emissive = max(half3(0.0h), half3(mats.emissive_color())) * half(max(flags.w, 0.0f));
    if (flags.y > 0.5f) {
        half3 emTex = max(half3(0.0h), tex.emissive_color().sample(linearSampler, uv).rgb);
        if (dot(emissive, emissive) < 0.0001h) {
            emissive = emTex * half(max(flags.w, 1.0f));
        } else {
            emissive *= emTex;
        }
    }

    half3 finalColor = max(half3(0.0h), base * ramp + base * rim + emissive);

    // For CustomMaterial with lightingModel == .unlit, output goes to emissive_color.
    surface.set_emissive_color(finalColor);
    surface.set_opacity(alpha);
}
