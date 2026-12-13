// =============================================================================
// Window.cpp — Win32 borderless fullscreen window implementation
// =============================================================================

#include "App/Window.h"
#include "App/AppIcon.h"
#include "App/Dpi.h"
#include "App/Log.h"
#include "Input/EdgePush.h"
#include "Input/InputCapture.h"
#include <algorithm>
#include <stdexcept>

#ifndef WM_DPICHANGED
#define WM_DPICHANGED 0x02E0   // Windows 8.1+, missing from older headers
#endif

Window::Window(const wchar_t* title, bool fullscreen, Role role, const RECT* monitor)
    : fullscreen_(fullscreen), role_(role),
      className_(role == Role::SecondScreen ? kSecondScreenClassName : kClassName)
{
    RegisterWindowClass();

    RECT area = {};
    if (monitor) {
        area = *monitor;
    } else {
        HMONITOR primary = MonitorFromPoint({ 0, 0 }, MONITOR_DEFAULTTOPRIMARY);
        MONITORINFO mi = { sizeof(mi) };
        GetMonitorInfoW(primary, &mi);
        area = mi.rcMonitor;
    }
    if (fullscreen) {
        CreateFullscreenWindow(title, area);
    } else {
        CreateWindowedWindow(title, area);
    }

    dpi_ = DpiForWindow(hwnd_);
    // The mouse itself (WM_INPUT, for the window in front): moves at the screen's
    // edge that the pointer does not make (OnRawMouse). The pointer stays Windows'.
    RAWINPUTDEVICE mouse = {};
    mouse.usUsagePage = 0x01;   // generic desktop
    mouse.usUsage = 0x02;       // mouse
    RegisterRawInputDevices(&mouse, 1, sizeof(mouse));
    // S6: the second screen appears without taking the keyboard from the first
    ShowWindow(hwnd_, role_ == Role::SecondScreen ? SW_SHOWNOACTIVATE : SW_SHOW);
    UpdateWindow(hwnd_);
}

Window::~Window() {
    if (hwnd_) {
        DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
    UnregisterClassW(className_, GetModuleHandleW(nullptr));
}

void Window::RegisterWindowClass() {
    WNDCLASSEXW wc = {};
    wc.cbSize        = sizeof(WNDCLASSEXW);
    wc.style         = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc   = WndProc;
    wc.hInstance     = GetModuleHandleW(nullptr);
    wc.hCursor       = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    wc.lpszClassName = className_;
    wc.hIcon         = LoadAppIcon(false);   // the taskbar, Alt+Tab
    wc.hIconSm       = LoadAppIcon(true);    // the title bar

    if (!RegisterClassExW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        throw std::runtime_error("Failed to register window class");
    }
}

RECT Window::WindowedRectOn(const RECT& monitor) const {
    // 1280×720 at 100 %, as large on a scaled screen; in the monitor's middle
    POINT middle = { (monitor.left + monitor.right) / 2, (monitor.top + monitor.bottom) / 2 };
    HMONITOR handle = MonitorFromPoint(middle, MONITOR_DEFAULTTOPRIMARY);
    UINT dpi = DpiForWindow(nullptr);
    if (hwnd_ && MonitorFromWindow(hwnd_, MONITOR_DEFAULTTONULL) == handle) dpi = DpiForWindow(hwnd_);
    const int w = (std::min)(ScaleForDpi(1280, dpi), static_cast<int>(monitor.right - monitor.left));
    const int h = (std::min)(ScaleForDpi(720, dpi), static_cast<int>(monitor.bottom - monitor.top));
    RECT rect = { middle.x - w / 2, middle.y - h / 2, middle.x - w / 2 + w, middle.y - h / 2 + h };
    return rect;
}

void Window::CreateFullscreenWindow(const wchar_t* title, const RECT& monitor) {
    width_  = monitor.right  - monitor.left;
    height_ = monitor.bottom - monitor.top;

    // Save a reasonable windowed rect for toggle (1280×720 at 100 %, scaled)
    if (role_ == Role::Main) {
        const UINT dpi = DpiForWindow(nullptr);
        savedWindowRect_ = {
            monitor.left + ScaleForDpi(100, dpi),
            monitor.top + ScaleForDpi(100, dpi),
            monitor.left + ScaleForDpi(100 + 1280, dpi),
            monitor.top + ScaleForDpi(100 + 720, dpi)
        };
    } else {
        savedWindowRect_ = WindowedRectOn(monitor);
    }

    // WS_POPUP = borderless, no title bar. S6: the second screen is shown by
    // the constructor, without taking the keyboard.
    hwnd_ = CreateWindowExW(
        WS_EX_APPWINDOW,
        className_,
        title,
        WS_POPUP | (role_ == Role::Main ? WS_VISIBLE : 0),
        monitor.left,
        monitor.top,
        width_,
        height_,
        nullptr,
        nullptr,
        GetModuleHandleW(nullptr),
        this  // Pass 'this' for GWLP_USERDATA setup in WM_NCCREATE
    );

    if (!hwnd_) {
        throw std::runtime_error("Failed to create fullscreen window");
    }
}

void Window::CreateWindowedWindow(const wchar_t* title, const RECT& monitor) {
    // 1280×720 at 100 %, as large on a scaled screen
    const UINT dpi = DpiForWindow(nullptr);
    width_  = ScaleForDpi(1280, dpi);
    height_ = ScaleForDpi(720, dpi);

    RECT rc = { 0, 0, width_, height_ };
    AdjustWindowRectEx(&rc, WS_OVERLAPPEDWINDOW, FALSE, 0);

    int adjustedWidth  = rc.right - rc.left;
    int adjustedHeight = rc.bottom - rc.top;
    // The main window where Windows likes; the second screen on its monitor (S6)
    const bool placed = role_ == Role::SecondScreen;
    const RECT where = WindowedRectOn(monitor);

    hwnd_ = CreateWindowExW(
        0,
        className_,
        title,
        WS_OVERLAPPEDWINDOW | (role_ == Role::Main ? WS_VISIBLE : 0),
        placed ? where.left : CW_USEDEFAULT, placed ? where.top : CW_USEDEFAULT,
        adjustedWidth,
        adjustedHeight,
        nullptr,
        nullptr,
        GetModuleHandleW(nullptr),
        this
    );

    if (!hwnd_) {
        throw std::runtime_error("Failed to create windowed window");
    }

    // Save windowed rect for toggle
    GetWindowRect(hwnd_, &savedWindowRect_);
}

void Window::MoveToMonitor(const RECT& monitor) {
    if (fullscreen_) {
        savedWindowRect_ = WindowedRectOn(monitor);   // F11 opens the window on this monitor
        SetWindowPos(hwnd_, nullptr, monitor.left, monitor.top, monitor.right - monitor.left,
                     monitor.bottom - monitor.top, SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    } else {
        const RECT where = WindowedRectOn(monitor);
        SetWindowPos(hwnd_, nullptr, where.left, where.top, 0, 0, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSIZE);
    }
}

bool Window::ProcessMessages() {
    MSG msg = {};
    while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
        if (msg.message == WM_QUIT) {
            return false;
        }
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    return true;
}

void Window::ToggleFullscreen() {
    if (fullscreen_) {
        // Switch to windowed
        SetWindowLongPtrW(hwnd_, GWL_STYLE, WS_OVERLAPPEDWINDOW | WS_VISIBLE);
        SetWindowPos(hwnd_, HWND_NOTOPMOST,
            savedWindowRect_.left,
            savedWindowRect_.top,
            savedWindowRect_.right  - savedWindowRect_.left,
            savedWindowRect_.bottom - savedWindowRect_.top,
            SWP_FRAMECHANGED | SWP_SHOWWINDOW);
        fullscreen_ = false;
    } else {
        // Save current windowed position
        GetWindowRect(hwnd_, &savedWindowRect_);

        // Switch to fullscreen
        HMONITOR hMonitor = MonitorFromWindow(hwnd_, MONITOR_DEFAULTTOPRIMARY);
        MONITORINFO mi = { sizeof(mi) };
        GetMonitorInfoW(hMonitor, &mi);

        SetWindowLongPtrW(hwnd_, GWL_STYLE, WS_POPUP | WS_VISIBLE);
        // In front: above the taskbar (WM_ACTIVATE)
        SetWindowPos(hwnd_, GetForegroundWindow() == hwnd_ ? HWND_TOPMOST : HWND_TOP,
            mi.rcMonitor.left,
            mi.rcMonitor.top,
            mi.rcMonitor.right  - mi.rcMonitor.left,
            mi.rcMonitor.bottom - mi.rcMonitor.top,
            SWP_FRAMECHANGED | SWP_SHOWWINDOW);
        fullscreen_ = true;
    }
}

void Window::SetClientCursor(HCURSOR cursor, bool hide) {
    if (cursor == clientCursor_ && hide == hideCursor_) return;
    clientCursor_ = cursor;
    hideCursor_ = hide;

    // WM_SETCURSOR only comes with the next mouse move: apply now if the
    // pointer is over our client area
    POINT p;
    if (!GetCursorPos(&p) || WindowFromPoint(p) != hwnd_) return;
    ScreenToClient(hwnd_, &p);
    RECT client;
    GetClientRect(hwnd_, &client);
    if (PtInRect(&client, p)) SetCursor(CurrentClientCursor());
}

void Window::AddListInput(const ListInput& input) {
    // Only the newest position of a mouse move matters
    if (input.kind == ListInput::Kind::Move && !listInput_.empty() &&
        listInput_.back().kind == ListInput::Kind::Move) {
        listInput_.back() = input;
        return;
    }
    if (listInput_.size() >= 64) listInput_.erase(listInput_.begin());   // nobody reads them
    listInput_.push_back(input);
}

// Windows' taskbar (or a part of it)
static bool IsTaskbar(HWND window) {
    const HWND root = window ? GetAncestor(window, GA_ROOT) : nullptr;
    wchar_t name[64] = {};
    if (!root || !GetClassNameW(root, name, 64)) return false;
    return wcscmp(name, L"Shell_TrayWnd") == 0 || wcscmp(name, L"Shell_SecondaryTrayWnd") == 0;
}

void Window::FollowPointerUnderTaskbar() {
    if (!fullscreen_ || !inputCapture_ || !inputCapture_->isEnabled()) {
        underTaskbar_ = false;
        return;
    }
    POINT at;
    RECT rect;
    if (!GetCursorPos(&at) || !GetWindowRect(hwnd_, &rect) || !PtInRect(&rect, at) || !IsTaskbar(WindowFromPoint(at))) {
        underTaskbar_ = false;
        return;
    }
    POINT p = at;
    ScreenToClient(hwnd_, &p);
    if (underTaskbar_ && p.x == mouseX_ && p.y == mouseY_) return;
    if (!underTaskbar_) {
        LOG_EVERY_MS(10000, LogLevel::Info, "Input")
            << "The taskbar lies over the picture: the pointer under it goes on to the Mac (its Dock comes at the bottom)";
    }
    underTaskbar_ = true;
    mouseX_ = p.x;
    mouseY_ = p.y;
    inputCapture_->onMouseMove(p.x, p.y, width_, height_);
}

// Windows 11 at times leaves its taskbar over a window that fills the screen (until that window
// is clicked): the pointer pushed down then rests on the taskbar, and a check for this window
// under the pointer alone never let a push at the bottom through (1.1: the Mac's log showed none)
bool Window::CoversPoint(POINT at) const {
    if (WindowFromPoint(at) == hwnd_) return true;
    RECT rect;
    return fullscreen_ && GetForegroundWindow() == hwnd_ && GetWindowRect(hwnd_, &rect) && PtInRect(&rect, at);
}

void Window::OnRawMouse(int dx, int dy) {
    if (dx == 0 && dy == 0) return;
    POINT at;
    if (!GetCursorPos(&at) || !CoversPoint(at)) return;
    POINT p = at;
    ScreenToClient(hwnd_, &p);
    // Stuck where no monitor goes on beyond the pixel next to it
    auto stuck = [at](int ox, int oy) {
        return MonitorFromPoint({ at.x + ox, at.y + oy }, MONITOR_DEFAULTTONULL) == nullptr;
    };
    const EdgePush push = FindEdgePush(p.x, p.y, width_, height_, dx, dy, stuck(-1, 0), stuck(1, 0), stuck(0, -1),
                                       stuck(0, 1));
    if (push.any()) {
        if (push.y > 0) {
            LOG_EVERY_MS(10000, LogLevel::Info, "Input") << "Pushing at the bottom of the screen: passed on to the Mac (its Dock)";
        }
        inputCapture_->onMousePush(push.x, push.y, p.x, p.y, width_, height_);
    }
}

HCURSOR Window::CurrentClientCursor() const {
    if (hideCursor_) return nullptr;
    return clientCursor_ ? clientCursor_ : LoadCursorW(nullptr, IDC_ARROW);
}

LRESULT CALLBACK Window::WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    Window* self = nullptr;

    if (msg == WM_NCCREATE) {
        auto cs = reinterpret_cast<CREATESTRUCTW*>(lp);
        self = static_cast<Window*>(cs->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    } else {
        self = reinterpret_cast<Window*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }

    switch (msg) {
    case WM_POWERBROADCAST:
        if (self && (wp == PBT_APMRESUMEAUTOMATIC || wp == PBT_APMRESUMESUSPEND)) {
            self->resumed_ = true;
        }
        return TRUE;

    // The window moved to a monitor with another scale, or the scale changed:
    // windowed, take the size Windows suggests; full screen keeps the monitor
    case WM_DPICHANGED:
        if (self) {
            self->dpi_ = HIWORD(wp);
            if (!self->fullscreen_) {
                const RECT* suggested = reinterpret_cast<const RECT*>(lp);
                SetWindowPos(hwnd, nullptr, suggested->left, suggested->top,
                             suggested->right - suggested->left, suggested->bottom - suggested->top,
                             SWP_NOZORDER | SWP_NOACTIVATE);
            }
            LOGF_INFO("Main", "Screen scale now %d %%", ScaleForDpi(100, self->dpi_));
        }
        return 0;

    // Step 7: another monitor, or a new display mode, may have another refresh rate
    case WM_DISPLAYCHANGE:
        if (self) self->screenChange_ = true;
        break;
    case WM_MOVE:
        if (self) {
            HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            if (monitor != self->monitor_) {
                self->monitor_ = monitor;
                self->screenChange_ = true;
            }
        }
        break;

    case WM_SIZE:
        if (self && wp != SIZE_MINIMIZED) {
            int newWidth  = LOWORD(lp);
            int newHeight = HIWORD(lp);
            if (newWidth > 0 && newHeight > 0 &&
                (newWidth != self->width_ || newHeight != self->height_)) {
                self->width_   = newWidth;
                self->height_  = newHeight;
                self->resized_ = true;
            }
        }
        return 0;

    // ── Aspect ratio lock during resize ─────────────────────────────────
    case WM_SIZING:
        if (self && self->videoAspect_ > 0.0f && !self->fullscreen_) {
            auto* rect = reinterpret_cast<RECT*>(lp);

            // Get window frame size (difference between window and client area)
            RECT clientRect;
            GetClientRect(hwnd, &clientRect);
            RECT windowRect;
            GetWindowRect(hwnd, &windowRect);
            int frameW = (windowRect.right - windowRect.left) - (clientRect.right - clientRect.left);
            int frameH = (windowRect.bottom - windowRect.top) - (clientRect.bottom - clientRect.top);

            // Current client size from the proposed rect
            int clientW = (rect->right - rect->left) - frameW;
            int clientH = (rect->bottom - rect->top) - frameH;
            if (clientW < 1) clientW = 1;
            if (clientH < 1) clientH = 1;

            float aspect = self->videoAspect_;

            // Adjust based on which edge is being dragged
            switch (wp) {
            case WMSZ_LEFT:
            case WMSZ_RIGHT:
                // Horizontal drag → adjust height to match
                clientH = (int)(clientW / aspect + 0.5f);
                rect->bottom = rect->top + clientH + frameH;
                break;
            case WMSZ_TOP:
            case WMSZ_BOTTOM:
                // Vertical drag → adjust width to match
                clientW = (int)(clientH * aspect + 0.5f);
                rect->right = rect->left + clientW + frameW;
                break;
            case WMSZ_TOPLEFT:
            case WMSZ_TOPRIGHT:
            case WMSZ_BOTTOMLEFT:
            case WMSZ_BOTTOMRIGHT:
            default:
                // Corner drag → use the larger dimension as anchor
                if ((float)clientW / (float)clientH > aspect) {
                    clientH = (int)(clientW / aspect + 0.5f);
                } else {
                    clientW = (int)(clientH * aspect + 0.5f);
                }
                // Adjust the appropriate edges
                if (wp == WMSZ_TOPLEFT || wp == WMSZ_BOTTOMLEFT) {
                    rect->left = rect->right - clientW - frameW;
                } else {
                    rect->right = rect->left + clientW + frameW;
                }
                if (wp == WMSZ_TOPLEFT || wp == WMSZ_TOPRIGHT) {
                    rect->top = rect->bottom - clientH - frameH;
                } else {
                    rect->bottom = rect->top + clientH + frameH;
                }
                break;
            }
            return TRUE;
        }
        break;

    // S6: closing the second screen's window is the app's to decide (Alt+F4
    // there ends the receiver, as on the first screen)
    case WM_CLOSE:
        if (self && self->role_ == Role::SecondScreen) {
            self->closeRequested_ = true;
            return 0;
        }
        break;

    // F10 is a system key (it opens a menu bar): it comes as WM_SYSKEYDOWN
    case WM_SYSKEYDOWN:
        if (wp == VK_F10 && self) {   // SCREENS.md S6: the second screen on or off
            if ((lp & (1 << 30)) == 0) self->secondScreenToggle_ = true;
            return 0;
        }
        break;

    case WM_KEYDOWN:
        if (wp == VK_ESCAPE) {   // the app asks first (ReceiverApp); the Mac never gets it
            if (self && (lp & (1 << 30)) == 0) self->escapeRequested_ = true;
            return 0;
        }
        if (wp == VK_F10 && self) {   // S6 (as WM_KEYDOWN with some keyboards and remappers)
            if ((lp & (1 << 30)) == 0) self->secondScreenToggle_ = true;
            return 0;
        }
        if (wp == VK_F6 && self) {   // DEVICES.md D1: back to the list of Macs
            const bool repeat = (lp & (1 << 30)) != 0;   // held down
            if (!repeat) {
                ListInput input;
                input.kind = ListInput::Kind::ChooseMac;
                self->AddListInput(input);
            }
            return 0;
        }
        if (wp == VK_F11 && self) {
            self->ToggleFullscreen();
            return 0;
        }
        if (wp == VK_F2 && self) {
            self->showStats_ = !self->showStats_;
            return 0;
        }
        if (wp == VK_F3 && self && self->inputCapture_) {
            // Which pointer shows over the window follows from this (ReceiverApp)
            bool newState = !self->inputCapture_->isEnabled();
            self->inputCapture_->setEnabled(newState);
            LOGF_INFO("Input", "Input forwarding %s (F3)", newState ? "enabled" : "disabled");
            return 0;
        }
        if (wp == VK_F4 && self) {
            self->pointerToggle_ = true;
            return 0;
        }
        if (wp == VK_F5 && self) {
            self->presentToggle_ = true;
            return 0;
        }
        if (wp == VK_F7 && self) {   // DEVICES.md D2: the name Macs show for this PC
            if ((lp & (1 << 30)) == 0) self->renameRequested_ = true;
            return 0;
        }
        if (wp == VK_F8 && self) {   // DEVICES.md D6: the paired Macs
            if ((lp & (1 << 30)) == 0) self->pairedMacsRequested_ = true;
            return 0;
        }
        if (wp == VK_F9 && self) {   // SCREENS.md S3: ask for the Mac's mouse and keyboard
            if ((lp & (1 << 30)) == 0) self->controlRequested_ = true;
            return 0;
        }
        // For the list of Macs: every key but the modifiers on their own
        // ("press any key" must not mean Shift or the Windows key)
        if (self && wp != VK_SHIFT && wp != VK_CONTROL && wp != VK_MENU && wp != VK_LWIN && wp != VK_RWIN &&
            wp != VK_CAPITAL && wp != VK_NUMLOCK && wp != VK_SCROLL) {
            ListInput input;
            input.kind = ListInput::Kind::Key;
            input.key = static_cast<UINT>(wp);
            self->AddListInput(input);
        }
        // Forward to input capture
        if (self && self->inputCapture_) {
            self->inputCapture_->onKeyDown((uint16_t)wp);
        }
        break;

    case WM_KEYUP:
    case WM_SYSKEYUP:
        if (wp == VK_F10 || wp == VK_ESCAPE) return 0;   // their presses were never sent to the Mac (F10: no menu either)
        if (self && self->inputCapture_) {
            self->inputCapture_->onKeyUp((uint16_t)wp);
        }
        break;

    // ── Pointer over the client area (docs/SMOOTHNESS.md, step 1) ─────────
    case WM_SETCURSOR:
        if (self && LOWORD(lp) == HTCLIENT) {
            SetCursor(self->CurrentClientCursor());
            return TRUE;
        }
        break;

    // ── Full screen and in front: above Windows' taskbar ─────────────────────
    // Windows 11 at times leaves its taskbar over a window that fills the
    // screen, and the pointer then never reaches the picture's last rows (the
    // Mac's Dock comes at the bottom edge). Behind other windows again as soon
    // as another one is in front (Alt+Tab, the Start menu).
    case WM_ACTIVATE:
        if (self && self->fullscreen_) {
            SetWindowPos(hwnd, LOWORD(wp) != WA_INACTIVE ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
                         SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
        break;   // DefWindowProc too: it sets the keyboard focus

    // ── The mouse itself, at the screen's edges (the Mac's Dock) ─────────────
    case WM_INPUT:
        if (self && self->inputCapture_) {
            RAWINPUT raw = {};
            UINT size = sizeof(raw);
            if (GetRawInputData(reinterpret_cast<HRAWINPUT>(lp), RID_INPUT, &raw, &size, sizeof(RAWINPUTHEADER)) !=
                    static_cast<UINT>(-1) &&
                raw.header.dwType == RIM_TYPEMOUSE && (raw.data.mouse.usFlags & MOUSE_MOVE_ABSOLUTE) == 0) {
                self->OnRawMouse(raw.data.mouse.lLastX, raw.data.mouse.lLastY);
            }
        }
        break;   // DefWindowProc: Windows cleans up after raw input

    // ── Mouse input forwarding ────────────────────────────────────────────
    case WM_MOUSEMOVE:
        if (self) {
            // Windows also sends WM_MOUSEMOVE without movement (a window
            // appearing under the pointer): only real moves count
            const int x = static_cast<short>(LOWORD(lp)), y = static_cast<short>(HIWORD(lp));
            if (x != self->mouseX_ || y != self->mouseY_) {
                self->mouseX_ = x;
                self->mouseY_ = y;
                self->mouseMoved_ = true;
                ListInput input;
                input.kind = ListInput::Kind::Move;
                input.x = x;
                input.y = y;
                self->AddListInput(input);
            }
        }
        if (self && self->inputCapture_) {
            self->inputCapture_->onMouseMove(
                LOWORD(lp), HIWORD(lp), self->width_, self->height_);
        }
        break;

    case WM_LBUTTONDOWN:
        if (self) {
            ListInput input;
            input.kind = ListInput::Kind::Click;
            input.x = static_cast<short>(LOWORD(lp));
            input.y = static_cast<short>(HIWORD(lp));
            self->AddListInput(input);
        }
        if (self && self->inputCapture_) {
            self->inputCapture_->onMouseDown(
                0, LOWORD(lp), HIWORD(lp), self->width_, self->height_);
        }
        break;
    case WM_LBUTTONUP:
        if (self && self->inputCapture_) {
            self->inputCapture_->onMouseUp(
                0, LOWORD(lp), HIWORD(lp), self->width_, self->height_);
        }
        break;
    case WM_RBUTTONDOWN:
        if (self && self->inputCapture_) {
            self->inputCapture_->onMouseDown(
                1, LOWORD(lp), HIWORD(lp), self->width_, self->height_);
        }
        break;
    case WM_RBUTTONUP:
        if (self && self->inputCapture_) {
            self->inputCapture_->onMouseUp(
                1, LOWORD(lp), HIWORD(lp), self->width_, self->height_);
        }
        break;
    case WM_MBUTTONDOWN:
        if (self && self->inputCapture_) {
            self->inputCapture_->onMouseDown(
                2, LOWORD(lp), HIWORD(lp), self->width_, self->height_);
        }
        break;
    case WM_MBUTTONUP:
        if (self && self->inputCapture_) {
            self->inputCapture_->onMouseUp(
                2, LOWORD(lp), HIWORD(lp), self->width_, self->height_);
        }
        break;
    case WM_MOUSEWHEEL:
        if (self) {
            self->wheelRemainder_ += GET_WHEEL_DELTA_WPARAM(wp);
            const int steps = self->wheelRemainder_ / WHEEL_DELTA;
            if (steps != 0) {
                self->wheelRemainder_ -= steps * WHEEL_DELTA;
                ListInput input;
                input.kind = ListInput::Kind::Wheel;
                input.steps = steps;
                self->AddListInput(input);
            }
        }
        if (self && self->inputCapture_) {
            float delta = (float)GET_WHEEL_DELTA_WPARAM(wp) / (float)WHEEL_DELTA;
            POINT pt = { LOWORD(lp), HIWORD(lp) };
            ScreenToClient(hwnd, &pt);
            self->inputCapture_->onMouseWheel(
                0, delta, pt.x, pt.y, self->width_, self->height_);
        }
        break;
    case WM_MOUSEHWHEEL:
        if (self && self->inputCapture_) {
            float delta = (float)GET_WHEEL_DELTA_WPARAM(wp) / (float)WHEEL_DELTA;
            POINT pt = { LOWORD(lp), HIWORD(lp) };
            ScreenToClient(hwnd, &pt);
            self->inputCapture_->onMouseWheel(
                delta, 0, pt.x, pt.y, self->width_, self->height_);
        }
        break;

    case WM_DESTROY:
        if (!self || self->role_ == Role::Main) PostQuitMessage(0);   // S6: not the second screen
        return 0;
    }

    return DefWindowProcW(hwnd, msg, wp, lp);
}
