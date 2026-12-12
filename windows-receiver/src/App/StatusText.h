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
    AwaitingAccess,      // authenticated: the Mac's user is asked whether this PC may connect (D6)
    AccessRefused,       // they said no: Enter asks again (D6)
    RemovedByMac,        // the Mac removed this PC: pair again? (D6)
    PairedMacs,          // F8: every Mac this PC paired with, Del forgets one (D6)
    ForgettingMac,       // telling a Mac to remove this PC too (D6)
    ChoosingScreen,      // F6 in a session: the screens of this Mac this PC may show (SCREENS.md S4)
    ConfirmQuit,         // Esc: quit, or stay? (over whatever was shown)
    Password,            // the Mac asks for its password (a dialog above the card)
};

/// Why a Mac would be paired again (D3)
enum class PairAgainWhy { MacForgotUs, KeyRefused, NoKeyHere };

/// Where the display is while this PC waits (D4)
enum class ElsewhereWhy {
    InUse,     // another PC shows it
    MovedTo,   // it moved from here to another PC
    Free,      // the PC that showed it is gone
    Asking,    // this PC asked for it: the Mac's user decides (D6)
    Kept,      // the Mac's user kept it on the other PC (D6)
    Reconnecting,   // kept for the PC that showed it, which lost its connection (D8)
    Full,      // SCREENS.md S2: the Mac shows all the screens it can (otherPc: on which PCs)
};

/// One Mac in "Paired Macs" (D6)
struct PairedMacRow {
    std::string label;      // its name
    std::string detail;     // "last used today  ·  on this network"
};

struct FoundMac {
    std::string name;          // mDNS service name, e.g. "ExternalDisplay-Alif's MacBook Air"
    std::string address;
    uint16_t port = 0;         // announced TCP port; 0: the default (DEVICES.md D2)
    std::string id;            // from its TXT record: 32 hex digits; "" from a 0.1.0 Mac
    std::string displayName;   // the name chosen on the Mac (TXT); "" from a 0.1.0 Mac
    bool paired = false;       // this PC holds a key for it (D3)
    std::vector<std::string> addresses{}; // D7: every address to try, this PC's networks first
    bool remembered = false;   // D7: not found on the network: its last known addresses
    bool password = false;     // a new PC is asked for its password
    bool elsewhere = false;    // on another network, reached through Tailscale (TailnetFinder)
};

/// What this PC can find out about why no Mac answers (DEVICES.md D7)
struct NetworkFacts {
    enum class Firewall { Unknown, Allowed, Blocked, NoRule };
    /// Tailscale on this PC (1.1: Macs on other networks; TailnetFinder)
    enum class Tailscale { Unknown, NotInstalled, Off, SignedOut, On };
    bool checked = false;          // the rest is known
    bool connected = true;         // an IPv4 network is up
    bool publicNetwork = false;    // Windows treats it as Public: devices stay hidden
    std::string networkName;       // of the Public one
    Firewall firewall = Firewall::Unknown;   // this app, inbound, for the current profile
    Tailscale tailscale = Tailscale::Unknown;
};

/// One row of F6's list of screens (SCREENS.md S4)
struct ScreenRow {
    enum class Kind {
        Own,         // this PC's own screen
        Pc,          // another PC's screen (name)
        Mac,         // the Mac's own screen (name: the Mac's)
        OtherMacs,   // the list of Macs (ends this session)
    };
    Kind kind = Kind::Pc;
    std::string name;
    uint32_t width = 0, height = 0;
    bool controls = false;     // its PC has the Mac's mouse and keyboard
    int watchers = 0;          // other PCs that watch it (not this one)
    bool shown = false;        // shown here now
};

/// One Mac in the list (MacChooser)
struct MacListRow {
    FoundMac mac;
    bool lastUsed = false;
    std::string label;         // its name; with a short tag when two Macs share it
    bool unanswered = false;   // D8: tried at its last known address in this run, no answer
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
    NetworkFacts network;                                    // Searching: why nothing answers (D7)
    std::string otherPc;                  // DisplayElsewhere: the PC that shows it
    std::string pcName;                   // this PC's name: another PC may have it too (D8)
    bool macBusy = false;                 // Connecting, Securing: the Mac is pairing with another PC (D4)
    std::vector<PairedMacRow> pairedRows; // PairedMacs (D6)
    int pairedHighlighted = -1;
    std::vector<ScreenRow> screenRows;    // ChoosingScreen (S4)
    int screenHighlighted = 0;
    bool controlsMac = false;             // ChoosingScreen: this PC has the Mac's mouse and keyboard
    bool stoppedByMac = false;            // AccessRefused: the Mac's user stopped this PC's screen (S5)
    bool secondScreen = false;            // S6: the card of the second screen, on this PC's second monitor
    double secondsInPhase = 0;
    std::string note;                     // last message worth showing (may be empty)
    std::string rendererNote;             // e.g. "software rendering" (may be empty)
};

/// A row of the list on the card
struct StatusRowText {
    /// The picture at its start
    enum class Icon { None, Screen, Globe };
    std::string key;                      // "1"–"9", or "" from the tenth row on
    std::string label;                    // the Mac's name
    std::string detail;                   // on the right: "Enter"
    std::string below;                    // under the name: "Paired · used last"
    Icon icon = Icon::None;
    bool locked = false;                  // it asks for a password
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

/// Under a Mac's name in the list: "Paired  ·  used last", "Asks for its password", …
std::string MacRowText(const MacListRow& row);

/// The name to show: the one chosen on the Mac, or (0.1.0) from its service name
std::string MacDisplayName(const FoundMac& mac);

/// D7: the help after searching for a while, from what the PC could check
std::string SearchHelp(const NetworkFacts& facts, double secondsSearching);

/// "today", "yesterday", "3 days ago", … for a paired Mac's last use (D6).
/// Seconds since 1970; 0 = never.
std::string LastUsedText(int64_t lastUsedSeconds, int64_t nowSeconds);

/// The notice a view-only PC shows over the picture (D6)
std::string ViewOnlyNotice(const std::string& macName);
/// SCREENS.md S2: this PC shows its own screen; another PC uses the Mac's mouse and keyboard
std::string WatchingNotice(const std::string& otherPc, const std::string& macName);
/// SCREENS.md S2: the PC that controlled the Mac left; this one has its mouse and keyboard now
std::string ControlNotice(const std::string& macName);

/// SCREENS.md S3: what this PC shows about the Mac's mouse and keyboard
enum class ControlNoticeKind {
    Here,       // control came to this PC
    Lost,       // it went from this PC to otherPc: F9 asks for it back
    Watching,   // otherPc has it: F9 asks for it
    Asking,     // F9 sent: the Mac's user decides
    Refused,    // the Mac's user kept it with otherPc
    Away,       // otherPc has it but lost its connection: F9 takes it
    Nobody,     // no PC has it: F9 takes it
    Already,    // F9 on the PC that has it
    OlderMac,   // F9 on a Mac whose app is from before S3
};
std::string ControlStateNotice(ControlNoticeKind kind, const std::string& otherPc, const std::string& macName);

/// SCREENS.md S4: what this PC shows, as the Mac said (WATCH_STATE)
enum class WatchNoticeKind {
    Watching,      // it shows `screen` (macScreen: the Mac's own)
    Own,           // its own screen again (its user chose it)
    Refused,       // the Mac does not let it watch other screens
    RefusedNow,    // it did, and the Mac's user switched that off: its own again
    Gone,          // the screen it watched went (its PC left): its own again
    TooSlow,       // its connection is too slow for that screen: its own again
    Unavailable,   // no such screen now (or one PC at a time)
};
std::string WatchStateNotice(WatchNoticeKind kind, const std::string& screen, bool macScreen, const std::string& macName,
                             bool controls);
/// Who watches this PC's screen (SCREEN_WATCHERS): count, and the first names
std::string WatchersNotice(int count, const std::vector<std::string>& names);
/// F2's line: what this PC shows, and who watches its screen
std::string WatchOverlayText(bool watching, const std::string& screen, bool macScreen, int watcherCount,
                             const std::vector<std::string>& watcherNames);

/// SCREENS.md S6: F10 and the second screen on this PC's second monitor
enum class SecondScreenNoticeKind {
    On,          // F10: it opens on the other monitor
    Off,         // F10: closed; F10 brings it back
    NoMonitor,   // on, but this PC has one monitor: it opens when another one is connected
    NotYet,      // on, before the Mac shows this PC's screen: it opens then
    MacCannot,   // the Mac does not take a second monitor (one PC at a time, or its app is older)
    Hint,        // a second monitor and a Mac that takes it, and F10 is off: say that F10 is there
};
std::string SecondScreenNotice(SecondScreenNoticeKind kind, const std::string& macName);

/// D8: "‘Office PC’", or "another PC named ‘Office PC’ (3f2a)" when the Mac
/// names a PC as this one is named (it tags it when two share a name)
std::string OtherPcText(const std::string& otherPc, const std::string& thisPcName);

/// UTF-8 → wide string for the renderer (UTF-16 on Windows)
std::wstring WidenUtf8(const std::string& utf8);
