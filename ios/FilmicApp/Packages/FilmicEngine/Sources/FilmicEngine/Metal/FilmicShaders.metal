#include <metal_stdlib>
using namespace metal;

// MARK: - Shared Uniform Structs

struct GuidedLiftUniforms {
    float exposureGain;     // 2^(ev + manualEV)
    float maxLiftEV;        // Capped guided-filter shadow lift in EV
    float2 tileOriginUV;    // Normalized [0,1] origin of this tile in full image (0,0 for proxy)
    float2 tileScaleUV;     // Normalized [0,1] size of this tile in full image (1,1 for proxy)
    float2 _pad;
};

struct BoxBlurUniforms {
    int radius;
    int _pad;
};

struct GuidedABUniforms {
    float eps;
    float _pad;
};

struct HighlightExtractUniforms {
    float halationThreshold;
    float proMistThreshold;
    float2 _pad;
};

struct GaussianBlurUniforms {
    int radius;
    float sigma;
    float2 _pad;
};

struct ComposeUniforms {
    float4 halationRGBAndMist; // xyz = halationRGB * scale, w = proMistStrength
    float lookIntensity;       // 0 = clean baseline, 1 = full film recipe
    float grainStrength;       // Luminance-dependent clumped grain amplitude
    float grainPitchPx;        // Virtual silver-grain clump pitch in pixels
    float lutSize;             // e.g. 33.0
    uint32_t grainSeed;        // Deterministic per-photo seed
    uint32_t isBW;             // 1 = monochrome silver grain, 0 = dye-cloud color grain
    uint32_t baselineOnly;     // 1 = render clean baseline only (Before view)
    uint32_t _pad0;
    float2 tileOriginUV;       // Normalized [0,1] origin of this tile in full image
    float2 tileScaleUV;        // Normalized [0,1] size of this tile in full image
    float2 fullImageSize;      // Full output resolution (for consistent grain pitch across tiles)
    float2 tileOriginPx;       // Pixel origin of this tile in full output image
};

struct LiveCameraUniforms {
    float4 halationRGBAndMist; // xyz = halationRGB * scale, w = proMistStrength
    float exposureGain;        // Live preview trim (usually 1.0; hardware AE/manual handles real EV)
    float shadowLiftStrength;  // Fast gentle toe lift for live preview
    float grainStrength;
    float grainPitchPx;
    float lutSize;
    uint32_t grainSeed;
    uint32_t isBW;
    uint32_t isP3Input;        // 1 = Display P3 camera frames, 0 = sRGB
    float2 uvOrigin;           // Aspect-fill UV crop origin
    float2 uvScale;            // Aspect-fill UV crop scale
};

// MARK: - Color Space Math (exact colour-science Bradford matrices)

inline float3 displayP3LinearToAP0(float3 p3) {
    float r = dot(float3( 0.51893349f, 0.28625659f, 0.19480993f), p3);
    float g = dot(float3( 0.07385938f, 0.81984516f, 0.10629545f), p3);
    float b = dot(float3(-0.00030701f, 0.04380705f, 0.95649996f), p3);
    return max(float3(r, g, b), float3(0.0f));
}

inline float3 bt2020LinearToAP0(float3 rgb) {
    float r = dot(float3( 0.67908563f, 0.15770091f, 0.16321345f), rgb);
    float g = dot(float3( 0.04600200f, 0.85905467f, 0.09494332f), rgb);
    float b = dot(float3(-0.00057394f, 0.02846777f, 0.97210617f), rgb);
    return max(float3(r, g, b), float3(0.0f));
}

// Official Apple Log Profile OETF inverse (linear reflectance R, 18% grey = 0.18).
inline float appleLogDecodeChannel(float p) {
    if (p < 0.20855532f) {
        float r = sqrt(max(p, 0.0f) / 47.28711236f) - 0.05641088f;
        return max(r, 0.0f);
    }
    float r = exp2((p - 0.69336945f) / 0.08550479f) - 0.00964052f;
    return max(r, 0.0f);
}

inline float3 ap0ToAP1(float3 ap0) {
    float r = dot(float3( 1.45143932f, -0.23651075f, -0.21492857f), ap0);
    float g = dot(float3(-0.07655377f,  1.17622970f, -0.09967593f), ap0);
    float b = dot(float3( 0.00831615f, -0.00603245f,  0.99771630f), ap0);
    return max(float3(r, g, b), float3(0.0f));
}

inline float3 ap0ToSRGBLinear(float3 ap0) {
    float r = dot(float3( 2.52140089f, -1.13399575f, -0.38756186f), ap0);
    float g = dot(float3(-0.27621406f,  1.37259557f, -0.09628236f), ap0);
    float b = dot(float3(-0.01532020f, -0.15299256f,  1.16838720f), ap0);
    return max(float3(r, g, b), float3(0.0f));
}

inline float luminanceAP0(float3 ap0) {
    return max(dot(ap0, float3(0.34396645f, 0.72816610f, -0.07213255f)), 1e-6f);
}

inline float linearToACEScctChannel(float x) {
    if (x <= 0.0078125f) {
        return 10.5402377416545f * x + 0.0729055341958355f;
    }
    return (log2(x) + 9.72f) / 17.52f;
}

inline float3 ap1LinearToACEScct(float3 ap1) {
    return float3(
        linearToACEScctChannel(ap1.r),
        linearToACEScctChannel(ap1.g),
        linearToACEScctChannel(ap1.b)
    );
}

inline float linearToSRGBChannel(float c) {
    c = clamp(c, 0.0f, 1.0f);
    return (c <= 0.0031308f) ? (12.92f * c) : (1.055f * pow(c, 1.0f / 2.4f) - 0.055f);
}

inline float sRGBToLinearChannel(float c) {
    c = clamp(c, 0.0f, 1.0f);
    return (c <= 0.04045f) ? (c / 12.92f) : pow((c + 0.055f) / 1.055f, 2.4f);
}

inline float3 sRGBLinearToAP0(float3 rgb) {
    float r = dot(float3(0.43964300f, 0.38300547f, 0.17739931f), rgb);
    float g = dot(float3(0.08971573f, 0.81347505f, 0.09678225f), rgb);
    float b = dot(float3(0.01751272f, 0.11155144f, 0.87088279f), rgb);
    return max(float3(r, g, b), float3(0.0f));
}

inline float3 renderCleanBaselineSRGB(float3 ap0) {
    float3 lin = ap0ToSRGBLinear(ap0);
    float3 mapped = clamp((lin / (1.0f + 0.45f * lin)) * 1.18f, 0.0f, 1.0f);
    return float3(
        linearToSRGBChannel(mapped.r),
        linearToSRGBChannel(mapped.g),
        linearToSRGBChannel(mapped.b)
    );
}

// MARK: - Hash & Clumped Film Grain Noise

inline uint32_t pcgHash(uint32_t v) {
    uint32_t state = v * 747796405u + 2891336453u;
    uint32_t word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

inline float hashFloat(int2 p, uint32_t seed) {
    uint32_t h = pcgHash(uint32_t(p.x) * 374761393u ^ uint32_t(p.y) * 668265263u ^ seed);
    return float(h) * (1.0f / 4294967295.0f);
}

// Approximate zero-mean unit-variance Gaussian via Irwin-Hall (sum of 3 uniforms)
inline float gaussianCell(int2 cell, uint32_t seed) {
    float u1 = hashFloat(cell, seed);
    float u2 = hashFloat(cell, seed ^ 0x9E3779B9u);
    float u3 = hashFloat(cell, seed ^ 0x85EBCA6Bu);
    return (u1 + u2 + u3 - 1.5f) * 2.0f;
}

// Smoothly clumped silver-halide grain (bilinearly interpolated lattice at virtual film pitch)
inline float clumpedGrain(float2 posPx, float pitchPx, uint32_t seed) {
    float2 gPos = posPx / max(pitchPx, 0.75f);
    int2 c0 = int2(floor(gPos));
    float2 f = fract(gPos);
    // Smooth cubic weight for organic crystal clumping without blocky grid edges
    float2 w = f * f * (3.0f - 2.0f * f);

    float n00 = gaussianCell(c0, seed);
    float n10 = gaussianCell(c0 + int2(1, 0), seed);
    float n01 = gaussianCell(c0 + int2(0, 1), seed);
    float n11 = gaussianCell(c0 + int2(1, 1), seed);

    float nx0 = mix(n00, n10, w.x);
    float nx1 = mix(n01, n11, w.x);
    return mix(nx0, nx1, w.y);
}

// Ultra-fast organic clumped grain for 4K 60fps live viewfinder & video (18x fewer hashes than offline still grain).
inline float fastLiveGrain(float2 posPx, float pitchPx, uint32_t seed) {
    int2 cell = int2(floor(posPx / max(pitchPx, 1.0f)));
    float u1 = hashFloat(cell, seed);
    float u2 = hashFloat(cell, seed ^ 0x9E3779B9u);
    return (u1 + u2 - 1.0f) * 1.414f;
}

// MARK: - Kernel 1: Linear Display P3 -> Linear ACES2065-1 (AP0)

kernel void p3LinearToAP0(
    texture2d<half, access::read> inP3 [[texture(0)]],
    texture2d<half, access::write> outAP0 [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outAP0.get_width() || gid.y >= outAP0.get_height()) return;
    float3 p3 = float3(inP3.read(gid).rgb);
    float3 ap0 = displayP3LinearToAP0(p3);
    outAP0.write(half4(half3(ap0), half(1.0h)), gid);
}

// MARK: - Kernel 2: Compact AP0 Luminance Proxy for CPU Metering

kernel void ap0LuminanceDownsample(
    texture2d<half, access::sample> inAP0 [[texture(0)]],
    texture2d<float, access::write> outLuma [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outLuma.get_width();
    uint h = outLuma.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(w, h);
    float3 ap0 = float3(inAP0.sample(s, uv).rgb);
    float y = luminanceAP0(ap0);
    outLuma.write(float4(y, 0.0f, 0.0f, 1.0f), gid);
}

// MARK: - Kernel 3: Build Guided Filter (I, I*I) in log2 luminance

kernel void ap0ToLogLumaGuide(
    texture2d<half, access::sample> inAP0 [[texture(0)]],
    texture2d<float, access::write> outGuide [[texture(1)]],
    constant float &exposureGain [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outGuide.get_width();
    uint h = outGuide.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(w, h);
    float3 ap0 = float3(inAP0.sample(s, uv).rgb) * exposureGain;
    float y = luminanceAP0(ap0);
    float logY = log2(clamp(y, 1e-5f, 16.0f));
    outGuide.write(float4(logY, logY * logY, 0.0f, 1.0f), gid);
}

// MARK: - Kernel 4a/4b: Separable Box Filter on rg32Float

inline int reflectCoord(int c, int size) {
    if (c < 0) return -c;
    if (c >= size) return max(0, 2 * size - 2 - c);
    return c;
}

kernel void boxFilterHorizontalRG32(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant BoxBlurUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int w = int(src.get_width());
    int h = int(src.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    int r = max(1, u.radius);
    float2 sum = float2(0.0f);
    for (int dx = -r; dx <= r; ++dx) {
        int sx = reflectCoord(int(gid.x) + dx, w);
        sum += src.read(uint2(sx, gid.y)).rg;
    }
    float invCount = 1.0f / float(2 * r + 1);
    dst.write(float4(sum * invCount, 0.0f, 1.0f), gid);
}

kernel void boxFilterVerticalRG32(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant BoxBlurUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int w = int(src.get_width());
    int h = int(src.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    int r = max(1, u.radius);
    float2 sum = float2(0.0f);
    for (int dy = -r; dy <= r; ++dy) {
        int sy = reflectCoord(int(gid.y) + dy, h);
        sum += src.read(uint2(gid.x, sy)).rg;
    }
    float invCount = 1.0f / float(2 * r + 1);
    dst.write(float4(sum * invCount, 0.0f, 1.0f), gid);
}

// MARK: - Kernel 5: Guided Filter Coefficients (a, b)

kernel void guidedFilterComputeAB(
    texture2d<float, access::read> meanGuide [[texture(0)]],
    texture2d<float, access::write> outAB [[texture(1)]],
    constant GuidedABUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outAB.get_width() || gid.y >= outAB.get_height()) return;
    float2 m = meanGuide.read(gid).rg; // m.x = mean_I, m.y = corr_I (mean of I*I)
    float varI = max(m.y - m.x * m.x, 0.0f);
    float a = varI / (varI + u.eps);
    float b = (1.0f - a) * m.x;
    outAB.write(float4(a, b, 0.0f, 1.0f), gid);
}

// MARK: - Kernel 6: Exposure + Halo-Free Guided-Filter Shadow Lift

kernel void applyExposureAndGuidedLift(
    texture2d<half, access::read> inAP0 [[texture(0)]],
    texture2d<float, access::sample> meanAB [[texture(1)]],
    texture2d<half, access::write> outAP0 [[texture(2)]],
    constant GuidedLiftUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outAP0.get_width();
    uint h = outAP0.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float3 rgb = float3(inAP0.read(gid).rgb) * u.exposureGain;
    if (u.maxLiftEV > 1e-4f) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 localUV = (float2(gid) + 0.5f) / float2(w, h);
        float2 globalUV = u.tileOriginUV + localUV * u.tileScaleUV;
        float2 ab = meanAB.sample(s, globalUV).rg;

        float y = luminanceAP0(rgb);
        float logY = log2(clamp(y, 1e-5f, 16.0f));
        float logBase = ab.x * logY + ab.y;

        // Shadow-zone mask anchored strictly below middle grey so sunlit daylight midtones & sky stay crisp
        float relEV = logBase - (-2.47f);
        float tHi = clamp((-0.25f - relEV) / 2.2f, 0.0f, 1.0f);
        float wHi = tHi * tHi * (3.0f - 2.0f * tHi);

        float tLo = clamp((relEV - (-7.5f)) / 2.2f, 0.0f, 1.0f);
        float wLo = 0.30f + 0.70f * (tLo * tLo * (3.0f - 2.0f * tLo));

        float gainEV = u.maxLiftEV * wHi * wLo;
        rgb *= exp2(gainEV);
    }

    outAP0.write(half4(half3(rgb), half(1.0h)), gid);
}

// MARK: - Kernel 7: Extract Linear Highlights for Halation & Black Pro-Mist

kernel void extractLinearHighlights(
    texture2d<half, access::sample> inLiftedAP0 [[texture(0)]],
    texture2d<half, access::write> outHalation [[texture(1)]],
    texture2d<half, access::write> outProMist [[texture(2)]],
    constant HighlightExtractUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outHalation.get_width();
    uint h = outHalation.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(w, h);
    float3 rgb = float3(inLiftedAP0.sample(s, uv).rgb);

    // Smooth knee highlight extraction to avoid harsh stepping on specular edges
    float3 halExcess = max(rgb - float3(u.halationThreshold), float3(0.0f));
    // Softly cap extreme specular spikes so halation glows organically without blowing out
    halExcess = halExcess / (1.0f + 0.18f * halExcess);

    float3 mistExcess = max(rgb - float3(u.proMistThreshold), float3(0.0f));
    mistExcess = mistExcess / (1.0f + 0.25f * mistExcess);

    outHalation.write(half4(half3(halExcess), half(1.0h)), gid);
    outProMist.write(half4(half3(mistExcess), half(1.0h)), gid);
}

// MARK: - Kernel 8a/8b: Separable Linear Gaussian Blur on rgba16Float

kernel void gaussianBlurHorizontalRGBA16(
    texture2d<half, access::read> src [[texture(0)]],
    texture2d<half, access::write> dst [[texture(1)]],
    constant GaussianBlurUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int w = int(src.get_width());
    int h = int(src.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    int r = max(1, u.radius);
    float invTwoSigmaSq = 1.0f / max(2.0f * u.sigma * u.sigma, 1e-4f);
    float3 accum = float3(0.0f);
    float weightSum = 0.0f;

    for (int dx = -r; dx <= r; ++dx) {
        int sx = clamp(int(gid.x) + dx, 0, w - 1);
        float wgt = exp(-float(dx * dx) * invTwoSigmaSq);
        accum += float3(src.read(uint2(sx, gid.y)).rgb) * wgt;
        weightSum += wgt;
    }
    dst.write(half4(half3(accum / max(weightSum, 1e-5f)), half(1.0h)), gid);
}

kernel void gaussianBlurVerticalRGBA16(
    texture2d<half, access::read> src [[texture(0)]],
    texture2d<half, access::write> dst [[texture(1)]],
    constant GaussianBlurUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int w = int(src.get_width());
    int h = int(src.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    int r = max(1, u.radius);
    float invTwoSigmaSq = 1.0f / max(2.0f * u.sigma * u.sigma, 1e-4f);
    float3 accum = float3(0.0f);
    float weightSum = 0.0f;

    for (int dy = -r; dy <= r; ++dy) {
        int sy = clamp(int(gid.y) + dy, 0, h - 1);
        float wgt = exp(-float(dy * dy) * invTwoSigmaSq);
        accum += float3(src.read(uint2(gid.x, sy)).rgb) * wgt;
        weightSum += wgt;
    }
    dst.write(half4(half3(accum / max(weightSum, 1e-5f)), half(1.0h)), gid);
}

// MARK: - Kernel 9: Fused Linear Halation + Pro-Mist + 3D LUT + Luminance-Dependent Grain

kernel void composeFilmLook(
    texture2d<half, access::read> inLiftedAP0 [[texture(0)]],
    texture2d<half, access::sample> halationTight [[texture(1)]],
    texture2d<half, access::sample> halationWide [[texture(2)]],
    texture2d<half, access::sample> proMistBloom [[texture(3)]],
    texture3d<half, access::sample> filmLUT [[texture(4)]],
    texture2d<half, access::write> outSRGB [[texture(5)]],
    constant ComposeUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outSRGB.get_width();
    uint h = outSRGB.get_height();
    if (gid.x >= w || gid.y >= h) return;

    float3 ap0 = float3(inLiftedAP0.read(gid).rgb);

    if (u.baselineOnly != 0u) {
        float3 baseSRGB = renderCleanBaselineSRGB(ap0);
        outSRGB.write(half4(half3(baseSRGB), half(1.0h)), gid);
        return;
    }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 localUV = (float2(gid) + 0.5f) / float2(w, h);
    float2 globalUV = u.tileOriginUV + localUV * u.tileScaleUV;

    // 1. Pre-curve optical physics in linear scene-referred light
    float3 hTight = float3(halationTight.sample(linSampler, globalUV).rgb);
    float3 hWide  = float3(halationWide.sample(linSampler, globalUV).rgb);
    float3 halGlow = (0.62f * hTight + 0.38f * hWide) * u.halationRGBAndMist.xyz * 3.2f;

    float3 mistGlow = float3(proMistBloom.sample(linSampler, globalUV).rgb) * (u.halationRGBAndMist.w * 0.55f);

    float3 opticalAP0 = ap0 + halGlow + mistGlow;

    // 2. Convert linear AP0 -> linear AP1 -> ACEScct [0, 1] and perform hardware trilinear 3D LUT lookup
    float3 ap1 = ap0ToAP1(opticalAP0);
    float3 acescct = clamp(ap1LinearToACEScct(ap1), 0.0f, 1.0f);

    float n = max(u.lutSize, 2.0f);
    float3 lutCoord = acescct * ((n - 1.0f) / n) + (0.5f / n);
    float3 filmSRGB = clamp(float3(filmLUT.sample(linSampler, lutCoord).rgb), 0.0f, 1.0f);

    // 3. Luminance-dependent spatially clumped film grain (peaks in midtones, fades in shadows/highlights)
    if (u.grainStrength > 1e-4f) {
        float2 fullPx = u.tileOriginPx + float2(gid);
        float luma = dot(filmSRGB, float3(0.2126f, 0.7152f, 0.0722f));
        float envelope = 0.25f + 0.75f * (4.0f * luma * (1.0f - luma));
        float amp = u.grainStrength * envelope;

        if (u.isBW != 0u) {
            float g = clumpedGrain(fullPx, u.grainPitchPx, u.grainSeed);
            filmSRGB = clamp(filmSRGB + float3(g * amp), 0.0f, 1.0f);
        } else {
            // Color dye-cloud grain: correlated luminance core + subtle per-dye-layer chroma variation (slightly stronger in blue/yellow)
            float gLuma = clumpedGrain(fullPx, u.grainPitchPx, u.grainSeed);
            float gR = clumpedGrain(fullPx, u.grainPitchPx * 1.05f, u.grainSeed ^ 0x243F6A88u);
            float gB = clumpedGrain(fullPx, u.grainPitchPx * 1.15f, u.grainSeed ^ 0xB7E15162u);
            float3 grainRGB = float3(
                0.78f * gLuma + 0.22f * gR,
                0.86f * gLuma - 0.14f * gR,
                0.72f * gLuma + 0.34f * gB
            );
            filmSRGB = clamp(filmSRGB + grainRGB * amp, 0.0f, 1.0f);
        }
    }

    // 4. Optional look intensity mix with clean baseline
    float3 finalRGB = filmSRGB;
    if (u.lookIntensity < 0.999f) {
        float3 baseSRGB = renderCleanBaselineSRGB(ap0);
        finalRGB = mix(baseSRGB, filmSRGB, clamp(u.lookIntensity, 0.0f, 1.0f));
    }

    outSRGB.write(half4(half3(finalRGB), half(1.0h)), gid);
}

// MARK: - Live Viewfinder (fused: camera BGRA is converted to linear AP0 inline, no full-res AP0 texture)

inline float3 liveCameraToAP0(float3 enc, constant LiveCameraUniforms &u, bool expandHighlightsForHalation) {
    float3 lin = float3(
        sRGBToLinearChannel(enc.r),
        sRGBToLinearChannel(enc.g),
        sRGBToLinearChannel(enc.b)
    );
    float3 ap0 = (u.isP3Input != 0u) ? displayP3LinearToAP0(lin) : sRGBLinearToAP0(lin);

    float y = luminanceAP0(ap0);
    // Match live BGRA8 preview exposure to unboosted linear ProRAW (only re-expand highlights during halation extraction).
    float hiExpand = expandHighlightsForHalation ? (1.0f + 0.85f * smoothstep(0.55f, 1.0f, y)) : 1.0f;
    ap0 *= hiExpand * u.exposureGain;

    // Gentle deep-shadow toe lift matching unboosted ProRAW shadows without brightening midtones.
    if (u.shadowLiftStrength > 0.01f) {
        float shadowW = smoothstep(0.11f, 0.008f, y);
        ap0 *= exp2(0.22f * u.shadowLiftStrength * shadowW);
    }
    return ap0;
}

// Kernel 10: quarter-res highlight extraction straight from the camera texture.
kernel void liveExtractHighlights(
    texture2d<half, access::sample> inCamera [[texture(0)]],
    texture2d<half, access::write> outHalation [[texture(1)]],
    texture2d<half, access::write> outProMist [[texture(2)]],
    constant LiveCameraUniforms &u [[buffer(0)]],
    constant HighlightExtractUniforms &hu [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outHalation.get_width();
    uint h = outHalation.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(w, h);
    float3 rgb = liveCameraToAP0(float3(inCamera.sample(s, uv).rgb), u, true);

    float3 halExcess = max(rgb - float3(hu.halationThreshold), float3(0.0f));
    halExcess = halExcess / (1.0f + 0.18f * halExcess);
    float3 mistExcess = max(rgb - float3(hu.proMistThreshold), float3(0.0f));
    mistExcess = mistExcess / (1.0f + 0.25f * mistExcess);

    outHalation.write(half4(half3(halExcess), half(1.0h)), gid);
    outProMist.write(half4(half3(mistExcess), half(1.0h)), gid);
}

// Kernel 11: composite (camera -> AP0 inline) + halation + Pro-Mist + 3D LUT + grain -> drawable.
kernel void liveCameraComposite(
    texture2d<half, access::sample> inCamera [[texture(0)]],
    texture2d<half, access::sample> halationTight [[texture(1)]],
    texture2d<half, access::sample> halationWide [[texture(2)]],
    texture2d<half, access::sample> proMistBloom [[texture(3)]],
    texture3d<half, access::sample> filmLUT [[texture(4)]],
    texture2d<half, access::write> outDrawable [[texture(5)]],
    constant LiveCameraUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outDrawable.get_width();
    uint h = outDrawable.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 outUV = (float2(gid) + 0.5f) / float2(w, h);
    float2 srcUV = u.uvOrigin + outUV * u.uvScale;

    float3 ap0 = liveCameraToAP0(float3(inCamera.sample(linSampler, srcUV).rgb), u, false);

    float3 halGlow = float3(0.0f);
    if (u.halationRGBAndMist.x + u.halationRGBAndMist.y + u.halationRGBAndMist.z > 1e-5f) {
        float3 hTight = float3(halationTight.sample(linSampler, srcUV).rgb);
        float3 hWide  = float3(halationWide.sample(linSampler, srcUV).rgb);
        halGlow = (0.62f * hTight + 0.38f * hWide) * u.halationRGBAndMist.xyz * 3.2f;
    }
    float3 mistGlow = float3(0.0f);
    if (u.halationRGBAndMist.w > 1e-5f) {
        mistGlow = float3(proMistBloom.sample(linSampler, srcUV).rgb) * (u.halationRGBAndMist.w * 0.55f);
    }

    float3 ap1 = ap0ToAP1(ap0 + halGlow + mistGlow);
    float3 acescct = clamp(ap1LinearToACEScct(ap1), 0.0f, 1.0f);
    float n = max(u.lutSize, 2.0f);
    float3 lutCoord = acescct * ((n - 1.0f) / n) + (0.5f / n);
    float3 filmSRGB = clamp(float3(filmLUT.sample(linSampler, lutCoord).rgb), 0.0f, 1.0f);

    if (u.grainStrength > 1e-4f) {
        float luma = dot(filmSRGB, float3(0.2126f, 0.7152f, 0.0722f));
        float amp = u.grainStrength * (0.25f + 0.75f * (4.0f * luma * (1.0f - luma)));
        float2 px = float2(gid);
        float gL = fastLiveGrain(px, u.grainPitchPx, u.grainSeed);
        if (u.isBW != 0u) {
            filmSRGB = clamp(filmSRGB + float3(gL * amp), 0.0f, 1.0f);
        } else {
            float gC = fastLiveGrain(px, u.grainPitchPx * 1.15f, u.grainSeed ^ 0x243F6A88u);
            float3 gr = float3(0.82f * gL + 0.18f * gC, 0.88f * gL - 0.12f * gC, 0.78f * gL - 0.24f * gC);
            filmSRGB = clamp(filmSRGB + gr * amp, 0.0f, 1.0f);
        }
    }

    outDrawable.write(half4(half3(filmSRGB), half(1.0h)), gid);
}

// MARK: - Live 10-bit Apple Log (Bi-Planar YUV 'x420'/'xf20' -> Linear BT.2020 -> AP0 -> Film Look)

inline float3 appleLogYUVToAP0(float yNorm, float2 cbcrNorm, constant LiveCameraUniforms &u) {
    // 10-bit bi-planar CoreVideo ('x420' video range vs 'xf20' full range), MSB-aligned in 16-bit unorm.
    float y;
    float cb;
    float cr;
    if (u.isP3Input == 3u) {
        y = yNorm;
        cb = cbcrNorm.x - 0.5f;
        cr = cbcrNorm.y - 0.5f;
    } else {
        y = (yNorm - 0.0625f) * (1024.0f / 876.0f);
        cb = (cbcrNorm.x - 0.5f) * (1024.0f / 896.0f);
        cr = (cbcrNorm.y - 0.5f) * (1024.0f / 896.0f);
    }
    float rLog = clamp(y + 1.4746f * cr, 0.0f, 1.0f);
    float gLog = clamp(y - 0.164553f * cb - 0.571353f * cr, 0.0f, 1.0f);
    float bLog = clamp(y + 1.8814f * cb, 0.0f, 1.0f);

    float3 lin2020 = float3(
        appleLogDecodeChannel(rLog),
        appleLogDecodeChannel(gLog),
        appleLogDecodeChannel(bLog)
    );
    float3 ap0 = bt2020LinearToAP0(lin2020) * u.exposureGain;
    if (u.shadowLiftStrength > 0.01f) {
        float lum = luminanceAP0(ap0);
        float shadowW = smoothstep(0.24f, 0.012f, lum);
        ap0 *= exp2(0.30f * u.shadowLiftStrength * shadowW);
    }
    return ap0;
}

kernel void liveAppleLogExtractHighlights(
    texture2d<float, access::sample> inY [[texture(0)]],
    texture2d<float, access::sample> inCbCr [[texture(1)]],
    texture2d<half, access::write> outHalation [[texture(2)]],
    texture2d<half, access::write> outProMist [[texture(3)]],
    constant LiveCameraUniforms &u [[buffer(0)]],
    constant HighlightExtractUniforms &hu [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outHalation.get_width();
    uint h = outHalation.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(w, h);
    float yNorm = inY.sample(s, uv).r;
    float2 cbcrNorm = inCbCr.sample(s, uv).rg;
    float3 rgb = appleLogYUVToAP0(yNorm, cbcrNorm, u);

    float3 halExcess = max(rgb - float3(hu.halationThreshold), float3(0.0f));
    halExcess = halExcess / (1.0f + 0.18f * halExcess);
    float3 mistExcess = max(rgb - float3(hu.proMistThreshold), float3(0.0f));
    mistExcess = mistExcess / (1.0f + 0.25f * mistExcess);

    outHalation.write(half4(half3(halExcess), half(1.0h)), gid);
    outProMist.write(half4(half3(mistExcess), half(1.0h)), gid);
}

kernel void liveAppleLogComposite(
    texture2d<float, access::sample> inY [[texture(0)]],
    texture2d<float, access::sample> inCbCr [[texture(1)]],
    texture2d<half, access::sample> halationTight [[texture(2)]],
    texture2d<half, access::sample> halationWide [[texture(3)]],
    texture2d<half, access::sample> proMistBloom [[texture(4)]],
    texture3d<half, access::sample> filmLUT [[texture(5)]],
    texture2d<half, access::write> outDrawable [[texture(6)]],
    constant LiveCameraUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outDrawable.get_width();
    uint h = outDrawable.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 outUV = (float2(gid) + 0.5f) / float2(w, h);
    float2 srcUV = u.uvOrigin + outUV * u.uvScale;

    float yNorm = inY.sample(linSampler, srcUV).r;
    float2 cbcrNorm = inCbCr.sample(linSampler, srcUV).rg;
    float3 ap0 = appleLogYUVToAP0(yNorm, cbcrNorm, u);

    float3 halGlow = float3(0.0f);
    if (u.halationRGBAndMist.x + u.halationRGBAndMist.y + u.halationRGBAndMist.z > 1e-5f) {
        float3 hTight = float3(halationTight.sample(linSampler, srcUV).rgb);
        float3 hWide  = float3(halationWide.sample(linSampler, srcUV).rgb);
        halGlow = (0.62f * hTight + 0.38f * hWide) * u.halationRGBAndMist.xyz * 3.2f;
    }
    float3 mistGlow = float3(0.0f);
    if (u.halationRGBAndMist.w > 1e-5f) {
        mistGlow = float3(proMistBloom.sample(linSampler, srcUV).rgb) * (u.halationRGBAndMist.w * 0.55f);
    }

    float3 ap1 = ap0ToAP1(ap0 + halGlow + mistGlow);
    float3 acescct = clamp(ap1LinearToACEScct(ap1), 0.0f, 1.0f);
    float n = max(u.lutSize, 2.0f);
    float3 lutCoord = acescct * ((n - 1.0f) / n) + (0.5f / n);
    float3 filmSRGB = clamp(float3(filmLUT.sample(linSampler, lutCoord).rgb), 0.0f, 1.0f);

    if (u.grainStrength > 1e-4f) {
        float luma = dot(filmSRGB, float3(0.2126f, 0.7152f, 0.0722f));
        float amp = u.grainStrength * (0.25f + 0.75f * (4.0f * luma * (1.0f - luma)));
        float2 px = float2(gid);
        float gL = fastLiveGrain(px, u.grainPitchPx, u.grainSeed);
        if (u.isBW != 0u) {
            filmSRGB = clamp(filmSRGB + float3(gL * amp), 0.0f, 1.0f);
        } else {
            float gC = fastLiveGrain(px, u.grainPitchPx * 1.15f, u.grainSeed ^ 0x243F6A88u);
            float3 gr = float3(0.82f * gL + 0.18f * gC, 0.88f * gL - 0.12f * gC, 0.78f * gL - 0.24f * gC);
            filmSRGB = clamp(filmSRGB + gr * amp, 0.0f, 1.0f);
        }
    }

    outDrawable.write(half4(half3(filmSRGB), half(1.0h)), gid);
}
