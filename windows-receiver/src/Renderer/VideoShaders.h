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
// padding beyond the picture. DisplayTests compiles both.
// =============================================================================

#include <string>

namespace VideoShaders {

inline const char* Common() {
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
        float2 unused;
    };

    struct PSInput {
        float4 pos : SV_Position;
        float2 uv  : TEXCOORD0;
    };

    float3 ToRgb(float y8, float2 texCoord) {
        float2 margin = 1.0 / texSize;   // half a colour texel
        float2 c8 = uvTex.Sample(samp, clamp(texCoord + chromaShift, margin, uvScale - margin)).rg;
        float y = (y8 - yOffset) * yScale;
        float2 c = (c8 - cOffset) * cScale;   // (Cb, Cr)
        return saturate(float3(y + crR * c.y, y - cbG * c.x - crG * c.y, y + cbB * c.x));
    }
)";
}

inline std::string Direct() {
    return std::string(Common()) + R"(
    float4 main(PSInput input) : SV_Target {
        float2 texCoord = input.uv * uvScale;
        return float4(ToRgb(yTex.Sample(samp, texCoord).r, texCoord), 1.0);
    }
)";
}

inline std::string Scaled() {
    return std::string(Common()) + R"(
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

} // namespace VideoShaders
