#pragma once
// =============================================================================
// EdgePush.h — The mouse pushed against an edge it cannot pass (portable, tested)
// =============================================================================
// At the bottom of the screen Windows keeps the pointer there and sends no
// more moves, however far the mouse goes. macOS brings the Dock to a screen
// whose bottom edge the pointer keeps pushing (and a full-screen app's menu
// bar at the top): so the push is passed on to the Mac. Only where the
// pointer is stuck: at a monitor's edge with no other monitor beyond it.
// =============================================================================

struct EdgePush {
    int x = 0, y = 0;   // how far the mouse went beyond the edge (0: no push that way)
    bool any() const { return x != 0 || y != 0; }
};

/// The pointer at (x, y) in a client area of width × height; the mouse moved by
/// (dx, dy). stuck*: the pointer cannot go further that way.
inline EdgePush FindEdgePush(int x, int y, int width, int height, int dx, int dy,
                             bool stuckLeft, bool stuckRight, bool stuckTop, bool stuckBottom) {
    EdgePush push;
    if (dx < 0 && x <= 0 && stuckLeft) push.x = dx;
    if (dx > 0 && x >= width - 1 && stuckRight) push.x = dx;
    if (dy < 0 && y <= 0 && stuckTop) push.y = dy;
    if (dy > 0 && y >= height - 1 && stuckBottom) push.y = dy;
    return push;
}
