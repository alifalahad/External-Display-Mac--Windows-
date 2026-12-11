// =============================================================================
// MonitorLayout.cpp — Which monitor shows the second screen, and where it is
// =============================================================================

#include "App/MonitorLayout.h"

#include <algorithm>
#include <cmath>

namespace {

constexpr uint8_t kRight = 1, kLeft = 2, kAbove = 3, kBelow = 4;   // exdp::MONITOR_SIDE_*

int Overlap(int a0, int a1, int b0, int b1) {
    return (std::max)(0, (std::min)(a1, b1) - (std::max)(a0, b0));
}

/// The length of the edge two monitors share (0: they do not touch along one)
int SharedEdge(const MonitorRect& a, const MonitorRect& b) {
    if (a.right == b.left || b.right == a.left) return Overlap(a.top, a.bottom, b.top, b.bottom);
    if (a.bottom == b.top || b.bottom == a.top) return Overlap(a.left, a.right, b.left, b.right);
    return 0;
}

/// How far apart two monitors are, squared (0: touching or overlapping)
int64_t GapSquared(const MonitorRect& a, const MonitorRect& b) {
    const int64_t dx = (std::max)({ 0, b.left - a.right, a.left - b.right });
    const int64_t dy = (std::max)({ 0, b.top - a.bottom, a.top - b.bottom });
    return dx * dx + dy * dy;
}

} // namespace

int ChooseSecondMonitor(const std::vector<MonitorRect>& monitors, int first) {
    if (first < 0 || first >= static_cast<int>(monitors.size())) return -1;
    const MonitorRect& one = monitors[static_cast<size_t>(first)];
    int best = -1;
    int bestEdge = 0;
    int64_t bestGap = 0;
    for (int i = 0; i < static_cast<int>(monitors.size()); i++) {
        const MonitorRect& m = monitors[static_cast<size_t>(i)];
        if (i == first || m.width() <= 0 || m.height() <= 0 || m == one) continue;
        const int edge = SharedEdge(one, m);
        const int64_t gap = GapSquared(one, m);
        const bool better = best < 0 || edge > bestEdge || (edge == bestEdge && gap < bestGap);
        if (better) {
            best = i;
            bestEdge = edge;
            bestGap = gap;
        }
    }
    return best;
}

MonitorPlacement PlaceSecondMonitor(const MonitorRect& first, const MonitorRect& second, uint32_t scalePercent) {
    const double scale = scalePercent >= 50 && scalePercent <= 500 ? scalePercent / 100.0 : 1.0;
    auto points = [scale](int pixels) { return static_cast<int32_t>(std::lround(pixels / scale)); };
    // Beside it when apart left to right (also corner to corner), else above or below
    bool beside;
    if (second.left >= first.right || second.right <= first.left) {
        beside = true;
    } else if (second.top >= first.bottom || second.bottom <= first.top) {
        beside = false;
    } else {
        // Overlapping (Windows does not allow it, but a driver might): by their centres
        const double dx = (second.left + second.right - first.left - first.right) / 2.0;
        const double dy = (second.top + second.bottom - first.top - first.bottom) / 2.0;
        beside = std::fabs(dx) * (std::max)(1, first.height()) >= std::fabs(dy) * (std::max)(1, first.width());
    }
    MonitorPlacement p;
    if (beside) {
        p.side = second.left + second.right >= first.left + first.right ? kRight : kLeft;
        p.offset = points(second.top - first.top);
    } else {
        p.side = second.top + second.bottom >= first.top + first.bottom ? kBelow : kAbove;
        p.offset = points(second.left - first.left);
    }
    return p;
}

SecondScreenAction DecideSecondScreen(const SecondScreenFacts& f) {
    if (f.open) {
        const bool macSaysNo = f.verified && !f.macTakes;
        return !f.wanted || !f.monitor || !f.session || macSaysNo ? SecondScreenAction::Close
                                                                  : SecondScreenAction::None;
    }
    const bool ready = f.wanted && f.monitor && f.session && f.verified && f.macTakes && f.shown && f.retryDue;
    return ready ? SecondScreenAction::Open : SecondScreenAction::None;
}

int SecondScreenWaitReason(const SecondScreenFacts& f) {
    if (!f.monitor) return 2;                          // NoMonitor
    if (!f.session || !f.verified) return 3;           // NotYet
    if (!f.macTakes) return 4;                         // MacCannot
    if (!f.shown) return 3;                            // NotYet
    return 0;                                          // On
}
