// =============================================================================
// SingleInstance.cpp — The session-wide mutex, and the first receiver's window
// =============================================================================

#include "App/SingleInstance.h"

SingleInstance::SingleInstance(const wchar_t* mutexName) {
    mutex_ = CreateMutexW(nullptr, FALSE, mutexName);
    // Created before by another receiver (or by this process): that one runs
    first_ = !(mutex_ && GetLastError() == ERROR_ALREADY_EXISTS);
}

SingleInstance::~SingleInstance() {
    if (mutex_) CloseHandle(mutex_);
}

bool ShowRunningReceiver(const wchar_t* windowClass, int timeoutMs) {
    for (int waited = 0;; waited += 100) {
        if (HWND window = FindWindowW(windowClass, nullptr)) {
            DWORD pid = 0;
            GetWindowThreadProcessId(window, &pid);
            AllowSetForegroundWindow(pid);   // this process was started by the user: it may hand that on
            if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
            SetForegroundWindow(window);
            return true;
        }
        if (waited >= timeoutMs) return false;
        Sleep(100);
    }
}
