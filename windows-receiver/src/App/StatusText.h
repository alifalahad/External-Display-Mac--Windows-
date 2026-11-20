#pragma once
// =============================================================================
// StatusText.h — What the receiver window says when there is no picture
// =============================================================================
// Pure functions (portable, unit-tested): the app fills StatusInputs from its
// state, BuildStatus turns it into the card the renderer draws.
// =============================================================================

#include <string>
#include <vector>

enum class AppPhase {
    Searching,           // looking for Macs on the network
    Choosing,            // the list of Macs (MacChooser, DEVICES.md D1)
    Connecting,          // TCP connect / reconnect
    Pairing,             // type the code shown on the Mac
    WaitingForApproval,  // code verified: click Pair on the Mac
    Securing,            // handshake with a paired Mac
    WaitingForPicture,   // authenticated, no video yet (or the Mac stopped)
    Streaming,           // video on screen: no card
    Disconnected,
};

struct FoundMac {
    std::string name;       // mDNS service name, e.g. "ExternalDisplay-Alif's MacBook Air"
    std::string address;
};

/// One Mac in the list (MacChooser)
struct MacListRow {
    FoundMac mac;
    bool lastUsed = false;
};

struct StatusInputs {
    AppPhase phase = AppPhase::Searching;
    std::string macName;                  // friendly name of the chosen Mac
    std::string address;
    // Choosing (MacChooser)
    std::vector<MacListRow> rows;         // every Mac, in order
    int highlighted = -1;
    int firstVisible = 0;                 // the first row shown
    int visibleRows = 9;                  // rows shown at most
    double countdownLeft = 0;             // > 0: rows[0] is chosen by itself then
    double secondsInPhase = 0;
    std::string note;                     // last message worth showing (may be empty)
    std::string rendererNote;             // e.g. "software rendering" (may be empty)
};

/// A row of the list on the card
struct StatusRowText {
    std::string key;                      // "1"–"9", or "" from the tenth row on
    std::string label;                    // the Mac's name
    std::string detail;                   // "192.168.1.20 · last used"
    bool highlighted = false;
};

struct StatusStrings {
    std::string title;
    std::string body;
    std::string footer;
    std::vector<StatusRowText> rows;      // Choosing: the rows shown
    int firstRow = 0;                     // index in StatusInputs::rows of rows[0]
};

/// Nothing to draw for AppPhase::Streaming (title empty)
StatusStrings BuildStatus(const StatusInputs& in);

/// "ExternalDisplay-Alif's MacBook Air" → "Alif's MacBook Air"
std::string FriendlyMacName(const std::string& serviceName);

/// UTF-8 → wide string for the renderer (UTF-16 on Windows)
std::wstring WidenUtf8(const std::string& utf8);
