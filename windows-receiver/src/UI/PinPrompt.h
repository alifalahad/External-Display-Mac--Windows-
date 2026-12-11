#pragma once
// =============================================================================
// PinPrompt.h — Modal dialogs: the pairing code, the Mac's password, the name of this PC
// =============================================================================
// Shown on the UI thread, owned by the (possibly fullscreen) display window so
// they always appear above it. The network thread never blocks on user input.
// =============================================================================

#include <Windows.h>
#include <functional>
#include <string>

/// Ask for the 6-digit verification code `macName` shows (protocol v2: both
/// sides derive it from the handshake, which also covers the name; D2).
/// `stillValid` is polled while the dialog is open; when it returns false
/// (connection dropped, a newer request arrived) the dialog closes itself.
/// Returns true and fills outPIN when the user confirmed a 6-digit code.
bool PromptForPIN(HWND owner, const std::string& macName, std::string& outPIN,
                  const std::function<bool()>& stillValid);

/// "Connect to <Mac>": the Mac's password, as for a Wi-Fi network. `problem`:
/// why it is asked again (may be empty). `stillValid` as above. True with
/// outPassword (UTF-8) when the user clicked Connect.
bool PromptForPassword(HWND owner, const std::string& macName, const std::string& problem, std::string& outPassword,
                       const std::function<bool()>& stillValid);

/// "Name of this PC" (DEVICES.md D2): what Macs show for this PC. `current`:
/// the name now ("" = the computer's name); `computerName`: used when the box
/// is left empty. Returns true when the user saved; outName is UTF-8 and may
/// be "" (the computer's name again).
bool PromptForPcName(HWND owner, const std::string& current, const std::string& computerName,
                     std::string& outName);

/// "Type the Mac's address" (DEVICES.md D7): `initial` in the box, `problem`
/// (why the last try was not accepted, may be empty) shown first. True with
/// outText (UTF-8, unchecked) when the user clicked Connect.
bool PromptForMacAddress(HWND owner, const std::string& initial, const std::string& problem, std::string& outText);
