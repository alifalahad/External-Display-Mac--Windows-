#pragma once
// =============================================================================
// VideoViewport.h — Where the video sits in the window (portable, tested)
// =============================================================================
// The renderer letterboxes (bars top/bottom) or pillarboxes (bars left/right)
// when the window's shape differs from the stream's — a 16:9 stream on a
// 16:10 laptop panel, for example. Mouse positions must be mapped through the
// same rectangle, or clicks land beside their target on the Mac.
//
// Sharp text (ROADMAP R12): the Mac sends this screen's own pixels, so a
// picture that fits as it is is drawn 1:1 on whole pixels. Fitting it by
// aspect alone gave sizes like 1919.99 and offsets like 125.5, which
// resampled every pixel: each letter a little soft. A picture that really is
// scaled gets whole-pixel edges too.
// =============================================================================

#include <cmath>

struct VideoViewport {
    float x = 0, y = 0, width = 0, height = 0;
};

/// The stream's videoW × videoH pixels in a windowW × windowH window: as large
/// as fits, its shape kept; 1:1 when that is (within a pixel) its own size.
/// No stream size (0): the whole window.
inline VideoViewport ComputeVideoViewport(float windowW, float windowH, float videoW, float videoH) {
    VideoViewport v{ 0, 0, windowW, windowH };
    if (videoW <= 0 || videoH <= 0 || windowW <= 0 || windowH <= 0) return v;
    const float videoAspect = videoW / videoH;
    if (windowW / windowH > videoAspect) {          // wider window: pillarbox
        v.width = windowH * videoAspect;
        v.x = (windowW - v.width) / 2.0f;
    } else {                                        // taller window: letterbox
        v.height = windowW / videoAspect;
        v.y = (windowH - v.height) / 2.0f;
    }
    if (std::fabs(v.width - videoW) < 2.0f && std::fabs(v.height - videoH) < 2.0f &&
        videoW <= windowW && videoH <= windowH) {
        v.width = videoW;                           // 1:1, on whole pixels
        v.height = videoH;
        v.x = std::floor((windowW - videoW) / 2.0f);
        v.y = std::floor((windowH - videoH) / 2.0f);
        return v;
    }
    const float left = std::round(v.x), top = std::round(v.y);
    v.width = std::round(v.x + v.width) - left;    // scaled: whole-pixel edges
    v.height = std::round(v.y + v.height) - top;
    v.x = left;
    v.y = top;
    return v;
}

/// Whether the picture is drawn at its own size (no scaling)
inline bool IsOneToOne(const VideoViewport& v, float videoW, float videoH) {
    return videoW > 0 && videoH > 0 && v.width == videoW && v.height == videoH;
}

/// Window pixel → 0…1 across the video (clamped: the bars map to the edge)
inline void WindowToVideo(int wx, int wy, int windowW, int windowH, float videoW, float videoH,
                          float& outX, float& outY) {
    VideoViewport v = ComputeVideoViewport((float)windowW, (float)windowH, videoW, videoH);
    if (v.width <= 1 || v.height <= 1) { outX = outY = 0; return; }
    float nx = ((float)wx - v.x) / (v.width - 1);
    float ny = ((float)wy - v.y) / (v.height - 1);
    outX = nx < 0 ? 0 : nx > 1 ? 1 : nx;
    outY = ny < 0 ? 0 : ny > 1 ? 1 : ny;
}
