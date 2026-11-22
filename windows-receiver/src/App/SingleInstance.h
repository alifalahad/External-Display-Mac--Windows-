#pragma once
// =============================================================================
// SingleInstance.h — One receiver per Windows session (DEVICES.md D8)
// =============================================================================
// Started twice (a second double click, the built copy and the downloaded
// one), two receivers would fight over the Mac, the UDP port and the files
// next to the .exe. The first one holds a named mutex for the Windows
// session; a second start brings the first one's window to the front and
// ends before it writes anything (not even the log). Tests (ReceiverClient,
// the unit tests) take no mutex: several receivers in one process are how
// the loopback test plays several PCs.
// =============================================================================

#include <windows.h>

/// The receiver window's class (Window.cpp registers it; a second start finds it)
constexpr const wchar_t* kReceiverWindowClass = L"ExternalDisplayReceiverClass";
constexpr const wchar_t* kReceiverMutexName = L"Local\\ExternalDisplayReceiver.Running";

class SingleInstance {
public:
    explicit SingleInstance(const wchar_t* mutexName = kReceiverMutexName);
    ~SingleInstance();
    SingleInstance(const SingleInstance&) = delete;
    SingleInstance& operator=(const SingleInstance&) = delete;

    /// No other receiver held the mutex (also true when Windows gave none: run anyway)
    bool first() const { return first_; }

private:
    HANDLE mutex_ = nullptr;
    bool first_ = true;
};

/// A second start: the running receiver's window to the front, restored if
/// minimized. It may still be opening: tried for up to timeoutMs. False when
/// no window was found.
bool ShowRunningReceiver(const wchar_t* windowClass = kReceiverWindowClass, int timeoutMs = 2000);
