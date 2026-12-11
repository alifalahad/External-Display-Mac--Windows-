#pragma once
// =============================================================================
// Settings.h — receiver-settings.txt (portable, unit-tested)
// =============================================================================
// One "key=value" per line, next to the .exe (R4 moves it to %LOCALAPPDATA%):
//   last_mac=     service name of the Mac used last (what 0.1.0 wrote)
//   last_mac_id=  its ID (DEVICES.md D2): survives a renamed Mac
//   pc_name=      the name Macs show for this PC ("" = the computer's name)
//   second_screen=1  F10: a second screen of the Mac on this PC's second
//                    monitor (SCREENS.md S6); left out = off
// Lines this version does not know are kept as they were, so an older or a
// newer receiver loses nothing.
// =============================================================================

#include <string>
#include <vector>

struct ReceiverSettings {
    std::string lastMacName;
    std::string lastMacId;
    std::string pcName;
    bool secondScreen = false;   // S6: F10
    std::vector<std::string> otherLines;
};

ReceiverSettings ParseSettings(const std::string& text);
std::string FormatSettings(const ReceiverSettings& settings);

/// Missing or unreadable file: the defaults
ReceiverSettings LoadSettings(const std::string& path);
bool SaveSettings(const std::string& path, const ReceiverSettings& settings);
