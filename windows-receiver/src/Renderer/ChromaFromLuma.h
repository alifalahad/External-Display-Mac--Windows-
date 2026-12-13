#pragma once
// =============================================================================
// ChromaFromLuma.h — Colour from brightness: the shaders' arithmetic on the CPU
// =============================================================================
// 1.1.3. H.264 carries colour at half the resolution of brightness: one colour
// sample for four pixels. A thin coloured stroke shares its sample with the
// background, so it came out paler and wider on the PC. Where text of one
// colour lies on a background of another, every pixel is a mix of the two and
// its colour follows its brightness in a straight line. Fitted over a colour
// sample's 4×4 neighbourhood (against the brightness averaged as the colour
// was), the line gives each pixel the colour of its own brightness; the plain
// bilinear colour is moved toward it by how well the line fits (r²), so where
// several colours meet, or brightness says nothing, the colour stays as it was.
// VideoShaders.h (FitLines, ...FromBrightness) does exactly this on the GPU;
// DisplayTests checks this copy, and tools/screens-bench (ChromaFromLuma.swift)
// measured it: coloured text 30 → 42 dB, dark code 39 → 46 dB.
// =============================================================================

#include <algorithm>

namespace ChromaFromLuma {

/// Below this brightness variance over the 16 samples there is no line to go by
/// (two colours of the same brightness): the colour stays bilinear
constexpr float kMinBrightnessVariance = 1e-4f;
constexpr float kMinColourVariance = 1e-6f;
/// The steepest real line: saturated blue on black is about 6.9
constexpr float kMaxSlope = 8.0f;

struct Fit {
    float aB = 0.0f, bB = 0.5f;   // Cb = aB·Y + bB
    float aR = 0.0f, bR = 0.5f;   // Cr = aR·Y + bR
    float howB = 0.0f, howR = 0.0f;   // r² of each: 0 the bilinear colour, 1 the line's
};

/// The lines over a colour sample's 4×4 neighbourhood: at each sample its brightness
/// (averaged as the colour was), its Cb and its Cr, all 0…1
inline Fit FitLines(const float y[16], const float cb[16], const float cr[16]) {
    float sy = 0, syy = 0, sb = 0, sbb = 0, sr = 0, srr = 0, syb = 0, syr = 0;
    for (int k = 0; k < 16; ++k) {
        sy += y[k]; syy += y[k] * y[k];
        sb += cb[k]; sbb += cb[k] * cb[k]; syb += y[k] * cb[k];
        sr += cr[k]; srr += cr[k] * cr[k]; syr += y[k] * cr[k];
    }
    const float my = sy / 16, mb = sb / 16, mr = sr / 16;
    const float vy = syy / 16 - my * my, vb = sbb / 16 - mb * mb, vr = srr / 16 - mr * mr;
    const float cyb = syb / 16 - my * mb, cyr = syr / 16 - my * mr;
    Fit f;
    f.bB = mb;
    f.bR = mr;
    if (vy > kMinBrightnessVariance) {
        f.aB = std::clamp(cyb / vy, -kMaxSlope, kMaxSlope);
        f.bB = mb - f.aB * my;
        f.aR = std::clamp(cyr / vy, -kMaxSlope, kMaxSlope);
        f.bR = mr - f.aR * my;
        f.howB = vb > kMinColourVariance ? std::clamp(cyb * cyb / (vy * vb), 0.0f, 1.0f) : 0.0f;
        f.howR = vr > kMinColourVariance ? std::clamp(cyr * cyr / (vy * vr), 0.0f, 1.0f) : 0.0f;
    }
    return f;
}

/// A pixel's colour from its brightness `y` (0…1): the bilinear colour (cb, cr) moved
/// toward the line's by how well the line fits, kept within 0…1
inline void Predict(const Fit& f, float y, float& cb, float& cr) {
    cb = std::clamp(cb + (f.aB * y + f.bB - cb) * f.howB, 0.0f, 1.0f);
    cr = std::clamp(cr + (f.aR * y + f.bR - cr) * f.howR, 0.0f, 1.0f);
}

} // namespace ChromaFromLuma
