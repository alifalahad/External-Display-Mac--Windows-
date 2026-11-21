#pragma once
// =============================================================================
// StatusText.h — What the receiver window says when there is no picture
// =============================================================================
// Pure functions (portable, unit-tested): the app fills StatusInputs from its
// state, BuildStatus turns it into the card the renderer draws.
// =============================================================================

#include <cstdint>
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
    PairAgain,           // a Mac does not accept this PC's key: pair again? (D3)
    ConfirmForget,       // Delete on a paired Mac in the list: forget it? (D3)
    DisplayElsewhere,    // connected, the display shows on another PC: Enter moves it here (D4)
    PairingClosed,       // the Mac does not know this PC and pairing is closed there (D5)
};

/// Why a Mac would be paired again (D3)
enum class PairAgainWhy { MacForgotUs, KeyRefused, NoKeyHere };

/// Where the display is while this PC waits (D4)
enum class ElsewhereWhy {
    InUse,     // another PC shows it
    MovedTo,   // it moved from here to another PC
    Free,      // the PC that showed it is gone
};

struct FoundMac {
    std::string name;          // mDNS service name, e.g. "ExternalDisplay-Alif's MacBook Air"
    std::string address;
    uint16_t port = 0;         // announced TCP port; 0: the default (DEVICES.md D2)
    std::string id;            // from its TXT record: 32 hex digits; "" from a 0.1.0 Mac
    std::string displayName;   // the name chosen on the Mac (TXT); "" from a 0.1.0 Mac
    bool paired = false;       // this PC holds a key for it (D3)
};

/// One Mac in the list (MacChooser)
struct MacListRow {
    FoundMac mac;
    bool lastUsed = false;
    std::string label;         // its name; with a short tag when two Macs share it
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
    PairAgainWhy pairAgainWhy = PairAgainWhy::MacForgotUs;   // PairAgain
    ElsewhereWhy elsewhere = ElsewhereWhy::InUse;            // DisplayElsewhere
    std::string otherPc;                  // DisplayElsewhere: the PC that shows it
    bool macBusy = false;                 // Connecting, Securing: the Mac is pairing with another PC (D4)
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

/// The name to show: the one chosen on the Mac, or (0.1.0) from its service name
std::string MacDisplayName(const FoundMac& mac);

/// UTF-8 → wide string for the renderer (UTF-16 on Windows)
std::wstring WidenUtf8(const std::string& utf8);
