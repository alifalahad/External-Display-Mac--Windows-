#pragma once
// =============================================================================
// VideoShaders.h — The NV12 → RGB pixel shaders (HLSL source)
// =============================================================================
// docs/SMOOTHNESS.md step 4 and ROADMAP R12. Range and matrix come from the
// stream's SPS (VideoColor.h); the Mac app sends full-range BT.709.
//   Direct  1:1 — the Mac sends this screen's own pixels: every texel exactly
//           as it came.
//   Scaled  a window, an older Mac app, a PC beyond what the encoder carries:
//           brightness through a Catmull-Rom filter (sharper edges than
//           bilinear, which blurred text), in nine bilinear reads.
// Both read the colour (half resolution) where the stream put its samples:
// H.264's usual place is beside every second brightness sample ("left", what
// ScreenCaptureKit makes), half a pixel from where plain texture coordinates
// read it (coloured text got a faint fringe), and never from the decoder's
// padding beyond the picture.
//
// Colour from brightness (1.1.3, ChromaFromLuma.h). The colour has one sample
// for four pixels, so a thin coloured stroke shared its sample with the
// background and came out pale and wide. Where text of one colour lies on
// another, colour follows brightness in a straight line: FitLines finds that
// line over each colour sample's 4×4 neighbourhood (a pass at the colour's
// resolution, into two small textures), and DirectFromBrightness /
// ScaledFromBrightness give every pixel the colour of its own brightness,
// blended with the bilinear colour by how well the line fits. Coloured text
// on the PC: 30 → 42 dB (`screens-bench clarity codec`, docs/PERFORMANCE.md).
// DisplayTests compiles every one of them.
// =============================================================================

#include <string>

namespace VideoShaders {

inline const char* Constants() {
    return R"(
    Texture2D    yTex  : register(t0);
    Texture2D    uvTex : register(t1);
    SamplerState samp  : register(s0);

    cbuffer VideoConstants : register(b1) {
        float2 uvScale;            // part of the texture holding the picture (decoder
                                   // surfaces are padded, e.g. 1088 rows for 1080p)
        float  yOffset, yScale;    // Y' = (Y - yOffset) * yScale
        float  cOffset, cScale;    // C' = (C - cOffset) * cScale
        float  crR, cbG, crG, cbB; // matrix (BT.709 or BT.601)
        float2 chromaShift;        // where the colour samples sit (texture coordinates)
        float2 texSize;            // the brightness texture in texels
        float2 chromaCells;        // the picture's colour samples, across and down
    };

    struct PSInput {
        float4 pos : SV_Position;
        float2 uv  : TEXCOORD0;
    };
)";
}

inline const char* Common() {
    return R"(
    float3 Convert(float y8, float2 c8) {
        float y = (y8 - yOffset) * yScale;
        float2 c = (c8 - cOffset) * cScale;   // (Cb, Cr)
        return saturate(float3(y + crR * c.y, y - cbG * c.x - crG * c.y, y + cbB * c.x));
    }

    float2 ColourAt(float2 texCoord) {
        float2 margin = 1.0 / texSize;   // half a colour texel
        return uvTex.Sample(samp, clamp(texCoord + chromaShift, margin, uvScale - margin)).rg;
    }

    float3 ToRgb(float y8, float2 texCoord) {
        return Convert(y8, ColourAt(texCoord));
    }
)";
}

// Colour from brightness: the line fitted for this place's colour cell (FitLines), the
// bilinear colour moved toward it by how well it fits
inline const char* FromBrightnessCommon() {
    return R"(
    Texture2D fitLine : register(t2);   // per colour cell: Cb = a·Y + b, Cr = a·Y + b
    Texture2D fitHow  : register(t3);   // per colour cell: how well each fits (r²)

    float3 Convert(float y8, float2 c8) {
        float y = (y8 - yOffset) * yScale;
        float2 c = (c8 - cOffset) * cScale;   // (Cb, Cr)
        return saturate(float3(y + crR * c.y, y - cbG * c.x - crG * c.y, y + cbB * c.x));
    }

    float3 ToRgb(float y8, float2 texCoord) {
        float2 margin = 1.0 / texSize;
        float2 at = texCoord + chromaShift;
        float2 c8 = uvTex.Sample(samp, clamp(at, margin, uvScale - margin)).rg;
        int2 cell = int2(clamp(floor(at * texSize * 0.5 - 0.5), float2(0.0, 0.0), chromaCells - 1.0));
        float4 lines = fitLine.Load(int3(cell, 0));
        float2 how = fitHow.Load(int3(cell, 0)).rg;
        float2 predicted = float2(lines.x * y8 + lines.y, lines.z * y8 + lines.w);
        return Convert(y8, saturate(c8 + (predicted - c8) * how));
    }
)";
}

inline const char* DirectMain() {
    return R"(
    float4 main(PSInput input) : SV_Target {
        float2 texCoord = input.uv * uvScale;
        return float4(ToRgb(yTex.Sample(samp, texCoord).r, texCoord), 1.0);
    }
)";
}

inline const char* ScaledMain() {
    return R"(
    float CatmullRom(float2 texCoord) {
        float2 last = texSize * uvScale - 0.5;   // the picture's last texel centre
        float2 pos = texCoord * texSize;
        float2 t1 = floor(pos - 0.5) + 0.5;
        float2 f = pos - t1;
        float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
        float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
        float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
        float2 w3 = f * f * (-0.5 + 0.5 * f);
        float2 w12 = w1 + w2;
        float2 p0 = clamp(t1 - 1.0, 0.5, last) / texSize;
        float2 p12 = clamp(t1 + w2 / w12, 0.5, last) / texSize;
        float2 p3 = clamp(t1 + 2.0, 0.5, last) / texSize;
        float r = yTex.Sample(samp, float2(p0.x,  p0.y)).r  * w0.x  * w0.y
                + yTex.Sample(samp, float2(p12.x, p0.y)).r  * w12.x * w0.y
                + yTex.Sample(samp, float2(p3.x,  p0.y)).r  * w3.x  * w0.y
                + yTex.Sample(samp, float2(p0.x,  p12.y)).r * w0.x  * w12.y
                + yTex.Sample(samp, float2(p12.x, p12.y)).r * w12.x * w12.y
                + yTex.Sample(samp, float2(p3.x,  p12.y)).r * w3.x  * w12.y
                + yTex.Sample(samp, float2(p0.x,  p3.y)).r  * w0.x  * w3.y
                + yTex.Sample(samp, float2(p12.x, p3.y)).r  * w12.x * w3.y
                + yTex.Sample(samp, float2(p3.x,  p3.y)).r  * w3.x  * w3.y;
        return r;
    }

    float4 main(PSInput input) : SV_Target {
        float2 texCoord = input.uv * uvScale;
        return float4(ToRgb(CatmullRom(texCoord), texCoord), 1.0);
    }
)";
}

inline std::string Direct() { return std::string(Constants()) + Common() + DirectMain(); }
inline std::string Scaled() { return std::string(Constants()) + Common() + ScaledMain(); }
inline std::string DirectFromBrightness() { return std::string(Constants()) + FromBrightnessCommon() + DirectMain(); }
inline std::string ScaledFromBrightness() { return std::string(Constants()) + FromBrightnessCommon() + ScaledMain(); }

// The pass at the colour's resolution: one pixel a colour sample (SV_Position), into two
// targets. Brightness where each sample is, averaged as the colour was (two bilinear reads:
// ¼ ½ ¼ across for "left", both rows); then over the 4×4 samples around, the line from
// brightness to Cb and to Cr and how well each fits. ChromaFromLuma.h does the same on the
// CPU (DisplayTests), with the same limits.
inline std::string FitLines() {
    return std::string(Constants()) + R"(
    struct Fits {
        float4 lines : SV_Target0;   // Cb: a, b; Cr: a, b
        float4 how   : SV_Target1;   // r² of each
    };

    float BrightnessAt(int2 c) {
        float2 p = (float2(c) * 2.0 + 1.0) / texSize - chromaShift;   // the sample's place
        float2 margin = 0.5 / texSize;
        float2 d = float2(0.5 / texSize.x, 0.0);
        return 0.5 * (yTex.Sample(samp, clamp(p - d, margin, uvScale - margin)).r
                    + yTex.Sample(samp, clamp(p + d, margin, uvScale - margin)).r);
    }

    Fits main(PSInput input) {
        int2 cell = int2(input.pos.xy);
        int2 last = int2(chromaCells) - 1;
        float sy = 0.0, syy = 0.0;
        float2 sc = float2(0.0, 0.0), scc = float2(0.0, 0.0), syc = float2(0.0, 0.0);
        [unroll] for (int j = -1; j <= 2; j++) {
            [unroll] for (int i = -1; i <= 2; i++) {
                int2 c = clamp(cell + int2(i, j), int2(0, 0), last);
                float y = BrightnessAt(c);
                float2 v = uvTex.Load(int3(c, 0)).rg;
                sy += y; syy += y * y;
                sc += v; scc += v * v; syc += y * v;
            }
        }
        float my = sy / 16.0;
        float2 mc = sc / 16.0;
        float vy = syy / 16.0 - my * my;
        float2 vc = scc / 16.0 - mc * mc;
        float2 cov = syc / 16.0 - my * mc;
        Fits f;
        f.lines = float4(0.0, mc.x, 0.0, mc.y);
        f.how = float4(0.0, 0.0, 0.0, 0.0);
        if (vy > 1e-4) {
            float2 a = clamp(cov / vy, -8.0, 8.0);
            float2 b = mc - a * my;
            f.lines = float4(a.x, b.x, a.y, b.y);
            float2 r2 = saturate(cov * cov / (vy * max(vc, 1e-6)));
            r2.x = vc.x > 1e-6 ? r2.x : 0.0;
            r2.y = vc.y > 1e-6 ? r2.y : 0.0;
            f.how = float4(r2, 0.0, 0.0);
        }
        return f;
    }
)";
}

} // namespace VideoShaders
