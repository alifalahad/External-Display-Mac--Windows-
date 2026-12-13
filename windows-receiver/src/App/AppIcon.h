#pragma once
// =============================================================================
// AppIcon.h — The app's icon, for its windows
// =============================================================================
// Resource 1 (res/ExternalDisplay.rc.in, drawn by packaging/icon/make-icons.sh)
// at the size Windows shows: large for Alt+Tab and the taskbar, small for the
// title bar. The .ico holds 20 and 40 pixels too, the sizes at 125 %. Null
// without the resource (a build without it): Windows' own icon then.
// =============================================================================

#include <windows.h>

inline HICON LoadAppIcon(bool small) {
    return static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(1), IMAGE_ICON,
                                         GetSystemMetrics(small ? SM_CXSMICON : SM_CXICON),
                                         GetSystemMetrics(small ? SM_CYSMICON : SM_CYICON), LR_DEFAULTCOLOR));
}
