// =============================================================================
// PinPrompt.cpp — Modal dialogs (plain Win32, no resource file)
// =============================================================================

#include "UI/PinPrompt.h"
#include "App/AppIcon.h"
#include "App/Dpi.h"
#include "App/Utf8.h"

#include <algorithm>

namespace {

constexpr const wchar_t* kClassName = L"ExternalDisplayPinPrompt";
constexpr int kIdEdit = 100;
constexpr int kIdShow = 101;
constexpr UINT_PTR kValidityTimer = 1;
constexpr size_t kPinLength = 6;
constexpr wchar_t kDot = L'\u25CF';

/// What one dialog shows
struct PromptLayout {
    std::wstring title;
    std::wstring message;      // above the box
    std::wstring initial;      // in the box
    std::wstring hint;         // below the box (may be empty)
    std::wstring okText;
    bool code = false;         // the pairing code: big digits, centred, exactly 6
    bool secret = false;       // a password: dots, and a box that shows it
    int limit = 0;             // characters
    int hintHeight = 40;       // at 100 %; a taller hint makes the dialog taller (D7)
};

struct PromptState {
    HWND edit = nullptr;
    std::function<bool()> stillValid;
    bool code = false;
    bool done = false;
    bool accepted = false;
    std::wstring text;
};

// Closes the dialog. Returns false (and keeps it open) if an accepted code is malformed.
bool Finish(HWND hwnd, PromptState* st, bool accept) {
    if (accept) {
        const int length = GetWindowTextLengthW(st->edit);
        std::wstring text(static_cast<size_t>(length) + 1, L'\0');
        GetWindowTextW(st->edit, &text[0], length + 1);
        text.resize(static_cast<size_t>(length));
        if (st->code) {
            std::wstring digits;
            for (wchar_t c : text) {
                if (c >= L'0' && c <= L'9') digits.push_back(c);
            }
            if (digits.size() != kPinLength) {
                MessageBeep(MB_ICONWARNING);
                SetFocus(st->edit);
                return false;
            }
            text = digits;
        }
        st->text = text;
    }
    st->accepted = accept;
    st->done = true;
    KillTimer(hwnd, kValidityTimer);
    DestroyWindow(hwnd);
    return true;
}

LRESULT CALLBACK PromptProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
        auto cs = reinterpret_cast<CREATESTRUCTW*>(lp);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    }
    auto* st = reinterpret_cast<PromptState*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));

    switch (msg) {
    case WM_COMMAND:
        if (st && LOWORD(wp) == kIdShow && HIWORD(wp) == BN_CLICKED) {
            const bool show = SendMessageW(reinterpret_cast<HWND>(lp), BM_GETCHECK, 0, 0) == BST_CHECKED;
            SendMessageW(st->edit, EM_SETPASSWORDCHAR, show ? 0 : kDot, 0);
            InvalidateRect(st->edit, nullptr, TRUE);
            SetFocus(st->edit);
            return 0;
        }
        if (st && LOWORD(wp) == IDOK)     { Finish(hwnd, st, true);  return 0; }
        if (st && LOWORD(wp) == IDCANCEL) { Finish(hwnd, st, false); return 0; }
        break;
    case WM_TIMER:
        if (st && wp == kValidityTimer && st->stillValid && !st->stillValid()) {
            Finish(hwnd, st, false);
            return 0;
        }
        break;
    case WM_CLOSE:
        if (st) { Finish(hwnd, st, false); return 0; }
        break;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

void RegisterPromptClass(HINSTANCE hInst) {
    WNDCLASSEXW existing = { sizeof(existing) };
    if (GetClassInfoExW(hInst, kClassName, &existing)) return;

    WNDCLASSEXW wc = { sizeof(wc) };
    wc.lpfnWndProc   = PromptProc;
    wc.hInstance     = hInst;
    wc.hCursor       = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(static_cast<INT_PTR>(COLOR_BTNFACE + 1));
    wc.lpszClassName = kClassName;
    wc.hIcon         = LoadAppIcon(false);
    wc.hIconSm       = LoadAppIcon(true);
    RegisterClassExW(&wc);
}

HWND CreateChild(const wchar_t* cls, const wchar_t* text, DWORD style,
                 int x, int y, int w, int h, HWND parent, int id, HFONT font) {
    HWND child = CreateWindowExW(0, cls, text, WS_CHILD | WS_VISIBLE | style,
                                 x, y, w, h, parent,
                                 reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),
                                 GetModuleHandleW(nullptr), nullptr);
    SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    return child;
}

bool RunPrompt(HWND owner, const PromptLayout& layout, const std::function<bool()>& stillValid,
               std::wstring& out) {
    HINSTANCE hInst = GetModuleHandleW(nullptr);
    RegisterPromptClass(hInst);

    // The receiver is per-monitor DPI-aware: lengths below are at 100 % and
    // scaled to the owner's screen (docs/SMOOTHNESS.md, step 3)
    const UINT dpi = DpiForWindow(owner);
    auto S = [dpi](int v) { return ScaleForDpi(v, dpi); };

    LOGFONTW messageLf = MessageFontForDpi(dpi);
    HFONT uiFont = CreateFontIndirectW(&messageLf);
    LOGFONTW bigLf = messageLf;
    bigLf.lfHeight *= 2;
    bigLf.lfWeight = FW_BOLD;
    HFONT boxFont = layout.code ? CreateFontIndirectW(&bigLf) : uiFont;

    // Client area 360×170 (taller for a longer hint), centered on the owner's monitor
    const int extra = (std::max)(0, layout.hintHeight - 40);
    const DWORD style   = WS_POPUP | WS_CAPTION | WS_SYSMENU;
    const DWORD exStyle = WS_EX_DLGMODALFRAME | WS_EX_TOPMOST;
    RECT rc = { 0, 0, S(360), S(170 + extra) };
    AdjustWindowRectForDpi(rc, style, exStyle, dpi);
    int winW = rc.right - rc.left;
    int winH = rc.bottom - rc.top;

    MONITORINFO mi = { sizeof(mi) };
    GetMonitorInfoW(MonitorFromWindow(owner, MONITOR_DEFAULTTOPRIMARY), &mi);
    int x = mi.rcWork.left + ((mi.rcWork.right - mi.rcWork.left) - winW) / 2;
    int y = mi.rcWork.top + ((mi.rcWork.bottom - mi.rcWork.top) - winH) / 2;

    PromptState st;
    st.stillValid = stillValid;
    st.code = layout.code;

    HWND dlg = CreateWindowExW(exStyle, kClassName, layout.title.c_str(), style,
                               x, y, winW, winH, owner, nullptr, hInst, &st);
    if (!dlg) {
        if (boxFont != uiFont) DeleteObject(boxFont);
        DeleteObject(uiFont);
        return false;
    }

    if (layout.code) {
        CreateChild(L"STATIC", layout.message.c_str(), SS_LEFT | SS_NOPREFIX, S(20), S(14), S(320), S(40),
                    dlg, -1, uiFont);
        st.edit = CreateChild(L"EDIT", layout.initial.c_str(), WS_BORDER | WS_TABSTOP | ES_CENTER | ES_NUMBER,
                              S(20), S(62), S(320), S(44), dlg, kIdEdit, boxFont);
    } else {
        CreateChild(L"STATIC", layout.message.c_str(), SS_LEFT | SS_NOPREFIX, S(20), S(14), S(320), S(22),
                    dlg, -1, uiFont);
        st.edit = CreateChild(L"EDIT", layout.initial.c_str(),
                              WS_BORDER | WS_TABSTOP | ES_AUTOHSCROLL | (layout.secret ? ES_PASSWORD : 0),
                              S(20), S(40), S(320), S(28), dlg, kIdEdit, boxFont);
        if (layout.secret) {
            SendMessageW(st.edit, EM_SETPASSWORDCHAR, kDot, 0);
            CreateChild(L"BUTTON", L"Show", WS_TABSTOP | BS_AUTOCHECKBOX, S(20), S(129 + extra), S(120), S(20),
                        dlg, kIdShow, uiFont);
        }
        if (!layout.hint.empty()) {
            CreateChild(L"STATIC", layout.hint.c_str(), SS_LEFT | SS_NOPREFIX, S(20), S(76), S(320),
                        S(40 + extra), dlg, -1, uiFont);
        }
    }
    SendMessageW(st.edit, EM_LIMITTEXT, static_cast<WPARAM>(layout.limit), 0);
    SendMessageW(st.edit, EM_SETSEL, 0, -1);
    CreateChild(L"BUTTON", layout.okText.c_str(), WS_TABSTOP | BS_DEFPUSHBUTTON,
                S(150), S(124 + extra), S(90), S(30), dlg, IDOK, uiFont);
    CreateChild(L"BUTTON", L"Cancel", WS_TABSTOP | BS_PUSHBUTTON,
                S(250), S(124 + extra), S(90), S(30), dlg, IDCANCEL, uiFont);

    if (stillValid) SetTimer(dlg, kValidityTimer, 250, nullptr);
    ShowWindow(dlg, SW_SHOW);
    SetForegroundWindow(dlg);
    SetFocus(st.edit);

    // Local modal loop (owner disabled, like DialogBox)
    EnableWindow(owner, FALSE);
    MSG msg;
    while (!st.done) {
        BOOL r = GetMessageW(&msg, nullptr, 0, 0);
        if (r <= 0) {
            if (r == 0) PostQuitMessage(static_cast<int>(msg.wParam));  // let the app loop see it
            break;
        }
        bool forDialog = (msg.hwnd == dlg || IsChild(dlg, msg.hwnd));
        if (forDialog && msg.message == WM_KEYDOWN &&
            (msg.wParam == VK_RETURN || msg.wParam == VK_ESCAPE)) {
            Finish(dlg, &st, msg.wParam == VK_RETURN);
            continue;
        }
        if (!IsDialogMessageW(dlg, &msg)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    EnableWindow(owner, TRUE);
    SetForegroundWindow(owner);
    if (!st.done && IsWindow(dlg)) DestroyWindow(dlg);

    if (boxFont != uiFont) DeleteObject(boxFont);
    DeleteObject(uiFont);

    if (st.accepted) out = st.text;
    return st.accepted;
}

} // namespace

bool PromptForPIN(HWND owner, const std::string& macName, std::string& outPIN,
                  const std::function<bool()>& stillValid) {
    const std::wstring mac = Utf8ToWide(macName.empty() ? std::string("the Mac") : macName);
    PromptLayout layout;
    layout.title = L"Pair with " + mac;
    layout.message = L"Type the 6-digit code shown on " + mac + L".\nIt proves no one is in between.";
    layout.okText = L"Verify";
    layout.code = true;
    layout.limit = static_cast<int>(kPinLength);
    std::wstring pin;
    if (!RunPrompt(owner, layout, stillValid, pin)) return false;
    outPIN = WideToUtf8(pin);
    return true;
}

bool PromptForPassword(HWND owner, const std::string& macName, const std::string& problem, std::string& outPassword,
                       const std::function<bool()>& stillValid) {
    const std::wstring mac = Utf8ToWide(macName.empty() ? std::string("the Mac") : macName);
    PromptLayout layout;
    layout.title = L"Connect to " + mac;
    layout.message = L"Enter this Mac's password:";
    layout.hint = problem.empty()
        ? std::wstring(L"It was set on the Mac, in External Display's Settings. This PC remembers the Mac afterwards.")
        : Utf8ToWide(problem);
    layout.okText = L"Connect";
    layout.secret = true;
    layout.limit = 128;
    std::wstring text;
    if (!RunPrompt(owner, layout, stillValid, text)) return false;
    outPassword = WideToUtf8(text);
    if (!text.empty()) SecureZeroMemory(&text[0], text.size() * sizeof(wchar_t));
    return true;
}

bool PromptForMacAddress(HWND owner, const std::string& initial, const std::string& problem, std::string& outText) {
    PromptLayout layout;
    layout.title = L"Type the Mac's address";
    layout.message = L"The Mac's address (the Mac app shows it):";
    layout.initial = Utf8ToWide(initial);
    layout.hint = (problem.empty() ? std::wstring() : Utf8ToWide(problem) + L"\n\n") +
                  L"The Mac's window shows it while it waits for PCs, e.g. 192.168.1.20 or Alifs-MacBook-Air.local. "
                  L"Through Tailscale: the Mac's name there, e.g. alifs-macbook-air.";
    layout.okText = L"Connect";
    layout.limit = 80;
    layout.hintHeight = problem.empty() ? 64 : 120;
    std::wstring text;
    if (!RunPrompt(owner, layout, {}, text)) return false;
    outText = WideToUtf8(text);
    return true;
}

bool PromptForPcName(HWND owner, const std::string& current, const std::string& computerName,
                     std::string& outName) {
    PromptLayout layout;
    layout.title = L"Name of this PC";
    layout.message = L"Macs show this PC as:";
    layout.initial = Utf8ToWide(current.empty() ? computerName : current);
    layout.hint = L"Leave it empty for the computer's name, " + Utf8ToWide(computerName) +
                  L". Macs see a new name when this PC connects again.";
    layout.okText = L"Save";
    layout.limit = 63;
    std::wstring name;
    if (!RunPrompt(owner, layout, {}, name)) return false;
    outName = WideToUtf8(name);
    return true;
}
