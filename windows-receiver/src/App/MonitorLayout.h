#pragma once
// =============================================================================
// MonitorLayout.h — The PC's second monitor (SCREENS.md S6; portable, tested)
// =============================================================================
// F10 shows a second screen of the Mac on another monitor of this PC. Which
// monitor that is, and where it is next to the first one, come from the
// monitors' rectangles (Windows' virtual-screen pixels). The Mac puts the
// second screen on the same side of the first (RECEIVER_CAPS bytes 20–27),
// so the pointer and dragged windows go across as they do on this PC.
// =============================================================================

#include <cstdint>
#include <vector>

struct MonitorRect {
    int left = 0, top = 0, right = 0, bottom = 0;
    int width() const { return right - left; }
    int height() const { return bottom - top; }
    bool operator==(const MonitorRect& o) const {
        return left == o.left && top == o.top && right == o.right && bottom == o.bottom;
    }
    bool operator!=(const MonitorRect& o) const { return !(*this == o); }
};

/// The monitor for the second screen, as an index in `monitors`: of those
/// other than `first`, the one that shares the longest edge with it; when
/// none touches it along an edge, the nearest. -1: no other monitor.
int ChooseSecondMonitor(const std::vector<MonitorRect>& monitors, int first);

struct MonitorPlacement {
    uint8_t side = 0;      // exdp::MONITOR_SIDE_*: 1 right of the first, 2 left, 3 above, 4 below
    int32_t offset = 0;    // along the shared edge, in the first monitor's points: from its
                           // top (right, left) or its left (above, below)
    bool operator==(const MonitorPlacement& o) const { return side == o.side && offset == o.offset; }
    bool operator!=(const MonitorPlacement& o) const { return !(*this == o); }
};

/// Where `second` is next to `first`. scalePercent: the first monitor's scale
/// (150 = 150 %): the Mac makes that screen in points, pixels ÷ scale.
MonitorPlacement PlaceSecondMonitor(const MonitorRect& first, const MonitorRect& second, uint32_t scalePercent);

// ── When the second screen opens and closes ──────────────────────────────────

/// What the first screen knows now (ReceiverApp fills it every loop)
struct SecondScreenFacts {
    bool wanted = false;      // F10 is on (receiver-settings.txt)
    bool monitor = false;     // this PC has another monitor
    bool session = false;     // a session with a Mac
    bool verified = false;    // its handshake proved the Mac: what it said counts
    bool macTakes = false;    // ... and it takes a PC's second monitor (KEY_EXCHANGE), and
                              // did not turn this one away in this connection
    bool shown = false;       // the Mac shows this PC's own screen now (not asked, waiting or stopped)
    bool open = false;        // the second screen is open
    bool retryDue = true;     // not in the pause after its connection failed
};

enum class SecondScreenAction { None, Open, Close };

/// Opens only on proven facts; closes on proven ones too, so that the first
/// screen connecting again (its proof not yet repeated) does not close it
SecondScreenAction DecideSecondScreen(const SecondScreenFacts& facts);

/// F10 turned it on: why it does not open yet, as SecondScreenNoticeKind
/// (StatusText.h): 0 On (it opens now), 2 NoMonitor, 3 NotYet, 4 MacCannot
int SecondScreenWaitReason(const SecondScreenFacts& facts);
