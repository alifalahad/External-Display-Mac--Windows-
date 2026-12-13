#pragma once
// =============================================================================
// Window.h — Win32 borderless fullscreen window with toggle support
// =============================================================================
// Creates a borderless popup window covering the entire primary monitor.
// Supports F11 to toggle between fullscreen and windowed mode.
// F2 to toggle stats overlay. F6 the Mac's screens (SCREENS.md S4) or the list of
// Macs. F10 the second screen (S6). ESC asks whether to exit; Alt+F4 exits.
// SCREENS.md S6: the second screen is a window of its own on another monitor
// (Role::SecondScreen): closing it is a request the app handles, and it never
// ends the message loop.
// Aspect ratio locking: when a video aspect ratio is set, window resize
// is constrained to maintain that ratio.
// =============================================================================

#include "App/SingleInstance.h"
#include <Windows.h>
#include <cstdint>
#include <vector>

class InputCapture;  // Forward declaration

class Window {
public:
    enum class Role {
        Main,           // the receiver's window: closing it ends the receiver
        SecondScreen,   // S6: the Mac's second screen on this PC's second monitor
    };
    // Creates the window. If fullscreen=true, covers `monitor` (nullptr: the
    // primary monitor); windowed, it opens in its middle.
    Window(const wchar_t* title, bool fullscreen = true, Role role = Role::Main, const RECT* monitor = nullptr);
    ~Window();

    // Non-copyable, non-movable
    Window(const Window&) = delete;
    Window& operator=(const Window&) = delete;

    // Process Win32 messages. Returns false when the window should close.
    bool ProcessMessages();

    // Toggle between fullscreen and windowed mode
    void ToggleFullscreen();

    // ── Aspect Ratio Lock ───────────────────────────────────────────────────
    // Set to lock resize to video's aspect ratio. Set to 0 to unlock.
    /// The stream's size in pixels (0: none): its shape locks resizing, its size the mapping (R12)
    void SetVideoSize(uint32_t w, uint32_t h) {
        videoW_ = w;
        videoH_ = h;
        videoAspect_ = w > 0 && h > 0 ? static_cast<float>(w) / static_cast<float>(h) : 0.0f;
    }
    float GetVideoAspectRatio() const     { return videoAspect_; }
    float GetVideoWidth() const           { return static_cast<float>(videoW_); }
    float GetVideoHeight() const          { return static_cast<float>(videoH_); }

    // ── Stats Toggle ────────────────────────────────────────────────────────
    bool ShowStats() const { return showStats_; }

    // ── Input Capture ──────────────────────────────────────────────────────────
    void SetInputCapture(InputCapture* ic) { inputCapture_ = ic; }

    // ── Accessors ───────────────────────────────────────────────────────────
    HWND GetHandle() const       { return hwnd_; }
    int  GetWidth() const        { return width_; }
    int  GetHeight() const       { return height_; }
    bool IsFullscreen() const    { return fullscreen_; }
    bool WasResized() const      { return resized_; }
    void ClearResizedFlag()      { resized_ = false; }

    // True once after the system resumes from sleep (Phase 15: reconnect immediately)
    bool TakeResumeEvent()       { bool r = resumed_; resumed_ = false; return r; }

    // ── The list of Macs (DEVICES.md D1) ──────────────────────────────────────
    // Keys, mouse moves, clicks, wheel turns and F6, in the order they came.
    // The app takes them every loop and drops them while no list is shown,
    // so a number typed during a session never chooses a Mac later. Keys
    // still go to the Mac as before.
    struct ListInput {
        enum class Kind { Key, Move, Click, Wheel, ChooseMac };
        Kind kind = Kind::Key;
        UINT key = 0;          // Key: virtual-key code
        int x = 0, y = 0;      // Move, Click: client pixels
        int steps = 0;         // Wheel: > 0 up, < 0 down
    };
    std::vector<ListInput> TakeListInput() {
        std::vector<ListInput> taken;
        taken.swap(listInput_);
        return taken;
    }

    // ── Pointer (docs/SMOOTHNESS.md, step 1) ──────────────────────────────────
    // Over the client area: `cursor`, or Windows' arrow when nullptr; nothing
    // when hide. Applied at once if the pointer is over the window.
    void SetClientCursor(HCURSOR cursor, bool hide);
    // The mouse moved over the client area since the last call (client pixels)
    bool TakeMouseMove(int& x, int& y) {
        if (!mouseMoved_) return false;
        mouseMoved_ = false;
        x = mouseX_;
        y = mouseY_;
        return true;
    }
    // F4 pressed: pointer drawn here ↔ pointer in the video
    bool TakePointerToggle()     { bool t = pointerToggle_; pointerToggle_ = false; return t; }
    // F7 pressed: change the name Macs show for this PC (DEVICES.md D2)
    bool TakeRenameRequest()     { bool r = renameRequested_; renameRequested_ = false; return r; }
    /// F8: the list of paired Macs (DEVICES.md D6)
    bool TakePairedMacsRequest() { bool r = pairedMacsRequested_; pairedMacsRequested_ = false; return r; }
    /// F9: ask the Mac for its mouse and keyboard (SCREENS.md S3); never sent to the Mac as a key
    bool TakeControlRequest()    { bool r = controlRequested_; controlRequested_ = false; return r; }
    /// Esc: the app asks before it quits (its own key: never sent to the Mac)
    bool TakeEscapeRequest()     { bool r = escapeRequested_; escapeRequested_ = false; return r; }
    /// F10: the second screen on or off (SCREENS.md S6); never sent to the Mac as a key
    bool TakeSecondScreenToggle() { bool r = secondScreenToggle_; secondScreenToggle_ = false; return r; }
    /// SecondScreen: Alt+F4 in it (or the taskbar). The window stays: the app decides.
    bool TakeCloseRequest()      { bool r = closeRequested_; closeRequested_ = false; return r; }
    Role GetRole() const         { return role_; }
    /// S6: onto that monitor — full screen over it, or windowed in its middle
    void MoveToMonitor(const RECT& monitor);

    // ── Display path (docs/SMOOTHNESS.md, step 3) ──────────────────────────────
    // DPI of the window's monitor (96 = 100 %): the receiver is per-monitor
    // DPI-aware, so sizes are real pixels and the UI scales itself
    UINT GetDpi() const          { return dpi_; }
    // F5 pressed: present on the next refresh ↔ at once
    bool TakePresentToggle()     { bool t = presentToggle_; presentToggle_ = false; return t; }

    // ── 120 Hz (docs/SMOOTHNESS.md, step 7) ─────────────────────────────────────
    // True once after the window moved to another monitor or a display's mode
    // changed: its refresh rate may be different
    bool TakeScreenChange()      { bool c = screenChange_; screenChange_ = false; return c; }

    // ── The Mac's Dock (1.1.2) ─────────────────────────────────────────────────
    // Every frame: the pointer over Windows' taskbar where that lies on this
    // full-screen window (Windows 11 at times leaves it there) gets its moves,
    // not this window, so they are passed on from here. On the screen's last
    // row the Mac's pointer is then at the bottom edge too, and the Dock comes.
    void FollowPointerUnderTaskbar();

private:
    void RegisterWindowClass();
    void CreateFullscreenWindow(const wchar_t* title, const RECT& monitor);
    void CreateWindowedWindow(const wchar_t* title, const RECT& monitor);
    /// A windowed rectangle (1280×720 at 100 %) in the middle of `monitor`
    RECT WindowedRectOn(const RECT& monitor) const;

    static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
    /// The mouse itself moved (raw input), also when the pointer is stuck at an
    /// edge of the screen: a push there goes to the Mac (the Dock; EdgePush.h)
    void OnRawMouse(int dx, int dy);
    /// The pointer is over this window, or over what lies on top of it at that
    /// point while it fills the screen in front (the taskbar, at times)
    bool CoversPoint(POINT at) const;
    bool underTaskbar_ = false;   // FollowPointerUnderTaskbar: the pointer is over it now

    HWND hwnd_       = nullptr;
    int  width_      = 0;
    int  height_     = 0;
    bool fullscreen_ = true;
    bool resized_    = false;
    bool showStats_  = false;   // F2: the diagnostics
    bool resumed_    = false;

    void AddListInput(const ListInput& input);
    std::vector<ListInput> listInput_;
    int wheelRemainder_ = 0;           // a touchpad turns in small parts

    // Pointer over the client area
    HCURSOR CurrentClientCursor() const;
    HCURSOR clientCursor_ = nullptr;   // not owned
    bool hideCursor_      = false;
    bool mouseMoved_      = false;
    int  mouseX_ = -1, mouseY_ = -1;
    bool pointerToggle_   = false;
    bool renameRequested_ = false;
    bool pairedMacsRequested_ = false;
    bool controlRequested_ = false;
    bool secondScreenToggle_ = false;
    bool closeRequested_ = false;
    bool escapeRequested_ = false;
    Role role_ = Role::Main;
    const wchar_t* className_ = kClassName;

    UINT dpi_             = 96;
    bool presentToggle_   = false;

    HMONITOR monitor_     = nullptr;   // the window's monitor at the last move
    bool screenChange_    = false;

    // Video aspect ratio for resize constraint (0 = unconstrained)
    float videoAspect_ = 0.0f;
    uint32_t videoW_ = 0, videoH_ = 0;

    // Input capture (non-owning)
    InputCapture* inputCapture_ = nullptr;

    // Saved windowed position for toggle
    RECT savedWindowRect_ = {};

    static constexpr const wchar_t* kClassName = kReceiverWindowClass;   // a second start finds it (D8)
    // S6: another class, so a second start finds the main window, not this one
    static constexpr const wchar_t* kSecondScreenClassName = L"ExternalDisplayReceiverSecondScreen";
};
