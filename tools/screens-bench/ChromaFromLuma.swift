// =============================================================================
// ChromaFromLuma.swift — Colour from brightness, as the PC's shader does it
// =============================================================================
// Clarity (1.1.3). H.264 carries colour at half the resolution of brightness:
// one colour sample for four pixels. A thin coloured stroke shares its sample
// with the background, so on the PC it came out paler and wider. But where
// text of one colour lies on a background of another, every pixel is a mix of
// the two, and its colour follows its brightness in a straight line. Fitted
// over the 4×4 colour samples around a pixel (against the brightness averaged
// as the colour was), that line gives each pixel the colour of its own
// brightness: sharp and saturated again. Where the fit is poor (several
// colours, or no brightness to go by), the plain bilinear colour stays: the
// two are blended by how well the line fits (r²).
// The bench's copy; the receiver (windows-receiver ChromaFromLuma.h and the
// shaders in VideoShaders.h) does the same, with the same limits.
// =============================================================================

enum ChromaFromLuma {

    /// Per pixel (Cb, Cr) in 0…1 from brightness (w×h, 0…1) and colour (w/2×h/2, 0…1, "left": beside
    /// every second brightness sample, between two rows); predict false: bilinear only
    static func upsample(luma: [Float], width w: Int, height h: Int, cb: [Float], cr: [Float], predict: Bool,
                         window: Int = 2) -> (cb: [Float], cr: [Float]) {
        let cw = w / 2, ch = h / 2
        func y(_ x: Int, _ yy: Int) -> Float { luma[min(max(yy, 0), h - 1) * w + min(max(x, 0), w - 1)] }
        // Brightness where each colour sample is, averaged as the colour was
        var yc = [Float](repeating: 0, count: cw * ch)
        for j in 0..<ch {
            for i in 0..<cw {
                var s: Float = 0
                for row in [2 * j, 2 * j + 1] {
                    s += 0.25 * y(2 * i - 1, row) + 0.5 * y(2 * i, row) + 0.25 * y(2 * i + 1, row)
                }
                yc[j * cw + i] = s / 2
            }
        }
        // The line over each cell's 4×4 neighbourhood: colour = a·brightness + b, and how well it fits
        struct Fit { var aB: Float = 0, bB: Float = 0, fitB: Float = 0, aR: Float = 0, bR: Float = 0, fitR: Float = 0 }
        var fits = [Fit](repeating: Fit(), count: predict ? cw * ch : 0)
        if predict {
            for j0 in 0..<ch {
                for i0 in 0..<cw {
                    var sy: Float = 0, sb: Float = 0, sr: Float = 0, syy: Float = 0, sbb: Float = 0, srr: Float = 0
                    var syb: Float = 0, syr: Float = 0
                    let lo = window == 2 ? 0 : -1, hi = window == 2 ? 1 : 2
                    for j in (j0 + lo)...(j0 + hi) {
                        for i in (i0 + lo)...(i0 + hi) {
                            let k = min(max(j, 0), ch - 1) * cw + min(max(i, 0), cw - 1)
                            let vy = yc[k], vb = cb[k], vr = cr[k]
                            sy += vy; sb += vb; sr += vr
                            syy += vy * vy; sbb += vb * vb; srr += vr * vr
                            syb += vy * vb; syr += vy * vr
                        }
                    }
                    let n = Float(window * window)
                    let my = sy / n, mb = sb / n, mr = sr / n
                    let vy = syy / n - my * my, vb = sbb / n - mb * mb, vr = srr / n - mr * mr
                    let cyb = syb / n - my * mb, cyr = syr / n - my * mr
                    var fit = Fit()
                    // The receiver's limits (ChromaFromLuma.h): no line where brightness hardly varies,
                    // no slope steeper than blue on black
                    fit.bB = mb
                    fit.bR = mr
                    if vy > 1e-4 {
                        fit.aB = min(max(cyb / vy, -8), 8)
                        fit.bB = mb - fit.aB * my
                        fit.fitB = vb > 1e-6 ? min(1, cyb * cyb / (vy * vb)) : 0
                        fit.aR = min(max(cyr / vy, -8), 8)
                        fit.bR = mr - fit.aR * my
                        fit.fitR = vr > 1e-6 ? min(1, cyr * cyr / (vy * vr)) : 0
                    }
                    fits[j0 * cw + i0] = fit
                }
            }
        }
        var outB = [Float](repeating: 0.5, count: w * h), outR = outB
        for py in 0..<h {
            let cy = (Float(py) - 0.5) / 2
            let j0 = Int(cy.rounded(.down)), ty = cy - Float(j0)
            for px in 0..<w {
                let cx = Float(px) / 2
                let i0 = Int(cx.rounded(.down)), tx = cx - Float(i0)
                func at(_ plane: [Float], _ i: Int, _ j: Int) -> Float {
                    plane[min(max(j, 0), ch - 1) * cw + min(max(i, 0), cw - 1)]
                }
                func bilinear(_ plane: [Float]) -> Float {
                    let top = at(plane, i0, j0) * (1 - tx) + at(plane, i0 + 1, j0) * tx
                    let bottom = at(plane, i0, j0 + 1) * (1 - tx) + at(plane, i0 + 1, j0 + 1) * tx
                    return top * (1 - ty) + bottom * ty
                }
                var b = bilinear(cb), r = bilinear(cr)
                if predict {
                    let fit = fits[min(max(j0, 0), ch - 1) * cw + min(max(i0, 0), cw - 1)]
                    let yy = luma[py * w + px]
                    b += (fit.aB * yy + fit.bB - b) * fit.fitB
                    r += (fit.aR * yy + fit.bR - r) * fit.fitR
                }
                outB[py * w + px] = min(max(b, 0), 1)
                outR[py * w + px] = min(max(r, 0), 1)
            }
        }
        return (outB, outR)
    }
}
