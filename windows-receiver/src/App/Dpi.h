#pragma once
// =============================================================================
// Dpi.h — Real pixels on scaled laptop screens (docs/SMOOTHNESS.md, step 3)
// =============================================================================
// Without DPI awareness Windows renders the receiver at a lower resolution and
// stretches it: on a 1920×1080 panel at 150 % the picture is drawn at
// 1280×720. That is blurry, the compositor has to scale every frame, and
// frames cannot go straight to the screen ("independent flip"). Per-monitor
// DPI awareness gives the swap chain the panel's real pixels; the status card,
// overlay and pairing dialog are scaled up by the receiver itself.
// =============================================================================

#include <Windows.h>
#include <vector>

/// Call first in WinMain, before any window exists. Returns the mode in effect.
const char* EnablePerMonitorDpi();

/// DPI of the monitor the window is on (96 = 100 %); the system DPI for nullptr
UINT DpiForWindow(HWND hwnd);

/// A length at 96 DPI, in pixels at `dpi`
inline int ScaleForDpi(int value, UINT dpi) { return MulDiv(value, static_cast<int>(dpi), 96); }

/// Windows' message font at `dpi` (dialogs drawn by the receiver itself)
LOGFONTW MessageFontForDpi(UINT dpi);

/// AdjustWindowRectEx with the frame sizes of `dpi`
void AdjustWindowRectForDpi(RECT& rect, DWORD style, DWORD exStyle, UINT dpi);

/// Refresh rate of the monitor the window is on, in Hz (0: unknown). Step 7:
/// the Mac streams at most that many frames per second.
UINT RefreshHzForWindow(HWND hwnd);

/// The monitor the window is on: its size in real pixels and its scale in
/// percent (SCREENS.md S2: the Mac makes this PC's screen the same logical
/// size). Zeros when unknown.
struct ScreenSize {
    UINT pixelsWide = 0;
    UINT pixelsHigh = 0;
    UINT scalePercent = 0;
};
ScreenSize ScreenSizeForWindow(HWND hwnd);

/// SCREENS.md S6: this PC's monitors, in Windows' order — each one's handle
/// and rectangle in virtual-screen pixels
struct MonitorEntry {
    HMONITOR handle = nullptr;
    RECT rect = {};
};
std::vector<MonitorEntry> ListMonitors();
