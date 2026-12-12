// =============================================================================
// StatusText.cpp — Status card wording
// =============================================================================

#include "App/StatusText.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>

namespace {

const char* kKeys = "A type the Mac's address  ·  F7 name of this PC  ·  F11 full screen  ·  Esc quit";
// DEVICES.md D1: back to the list from every phase of a session
const char* kSessionKeys = "F6 choose a Mac  ·  F11 full screen  ·  F2 diagnostics  ·  F3 mouse & keyboard  ·  Esc quit";
const char* kListKeys = "↑ ↓ choose  ·  Enter connect  ·  A type an address  ·  Del forget  ·  F8 paired Macs  ·  F7 PC name  ·  Esc quit";
// SCREENS.md S6: on the second monitor (F6, F7 and F8 belong to the first screen)
const char* kSecondScreenKeys = "F10 second screen off  ·  F11 full screen  ·  F2 diagnostics  ·  F3 mouse & keyboard  ·  Esc quit";

std::string Seconds(double s) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%d", static_cast<int>(s));
    return buf;
}

std::string WithNote(std::string body, const std::string& note) {
    if (!note.empty()) body += "\n\n" + note;
    return body;
}

const char* kMacBusy = "The Mac is busy pairing with another PC. Trying again…";   // D4

} // namespace

std::string FriendlyMacName(const std::string& serviceName) {
    static const std::string prefix = "ExternalDisplay-";
    if (serviceName.rfind(prefix, 0) == 0 && serviceName.size() > prefix.size()) {
        return serviceName.substr(prefix.size());
    }
    return serviceName.empty() ? "the Mac" : serviceName;
}

std::string MacRowText(const MacListRow& row) {
    const FoundMac& mac = row.mac;
    std::string text;
    if (row.unanswered) {   // D8
        text = "Paired  ·  did not answer at " + mac.address;
    } else if (mac.remembered) {   // D7
        text = "Paired  ·  not seen here now, trying " + mac.address;
    } else {
        text = mac.paired ? "Paired" : mac.password ? "Asks for its password" : "New  ·  pair it with a code";
        if (row.lastUsed) text += "  ·  used last";
    }
    if (mac.elsewhere) text += "  ·  another network (Tailscale)";
    return text;
}

std::string MacDisplayName(const FoundMac& mac) {
    return mac.displayName.empty() ? FriendlyMacName(mac.name) : mac.displayName;
}

StatusStrings BuildStatus(const StatusInputs& in) {
    StatusStrings s;
    s.footer = kSessionKeys;
    const std::string mac = in.macName.empty() ? "the Mac" : in.macName;

    switch (in.phase) {
        case AppPhase::Searching:
            s.footer = kKeys;
            s.title = "Looking for your Mac…";
            s.body = "Open External Display on the Mac and click Start.\n"
                     "Press A to type the Mac's address (the Mac app shows it).";
            if (in.secondsInPhase >= 10) s.body += "\n\n" + SearchHelp(in.network, in.secondsInPhase);   // D7
            s.body = WithNote(s.body, in.note);   // why the last session ended
            break;

        case AppPhase::Choosing: {
            s.footer = kListKeys;
            const int count = static_cast<int>(in.rows.size());
            if (in.countdownLeft > 0 && count > 0) {
                const MacListRow& first = in.rows[0];
                s.title = "Connecting to " + (first.label.empty() ? MacDisplayName(first.mac) : first.label) + " in " +
                          Seconds(std::ceil(in.countdownLeft)) + " s";
                s.body = "Press any key to choose another Mac.";
            } else {
                s.title = "Macs sharing their screen";
                s.body = "Choose one to connect.";
            }
            const int visible = (std::max)(1, in.visibleRows);
            const int first = (std::min)((std::max)(0, in.firstVisible), (std::max)(0, count - visible));
            const int last = (std::min)(count, first + visible);   // one past
            if (count > visible) {
                s.body += "\nShowing " + std::to_string(first + 1) + "–" + std::to_string(last) + " of " +
                          std::to_string(count) + ".";
            }
            s.body = WithNote(s.body, in.note);
            s.firstRow = first;
            for (int i = first; i < last; i++) {
                const MacListRow& row = in.rows[static_cast<size_t>(i)];
                StatusRowText text;
                text.key = i < 9 ? std::to_string(i + 1) : std::string();
                text.label = row.label.empty() ? MacDisplayName(row.mac) : row.label;
                text.below = MacRowText(row);
                text.icon = row.mac.elsewhere ? StatusRowText::Icon::Globe : StatusRowText::Icon::Screen;
                text.locked = row.mac.password && !row.mac.paired;
                text.highlighted = i == in.highlighted;
                s.rows.push_back(text);
            }
            break;
        }

        case AppPhase::Connecting:
            s.title = "Connecting to " + mac + "…";
            s.body = in.address.empty() ? std::string() : in.address;
            if (in.secondsInPhase >= 6) {
                s.body += (s.body.empty() ? "" : "\n\n");
                s.body += "Make sure External Display is open on the Mac and Start was clicked.";
            }
            if (in.macBusy) s.body += std::string(s.body.empty() ? "" : "\n\n") + kMacBusy;
            if (in.secondsInPhase >= 10) s.body += "\n\nOr press F6 to choose another Mac.";
            s.body = WithNote(s.body, in.note);
            break;

        case AppPhase::Pairing:
            s.title = "Pair with " + mac;
            s.body = WithNote("Type the 6-digit code shown in the Mac app.", in.note);
            break;

        case AppPhase::Password:
            s.title = "Connect to " + mac;
            s.body = WithNote("Enter this Mac's password.", in.note);
            break;

        case AppPhase::WaitingForApproval:
            s.title = "Approve on the Mac";
            s.body = WithNote("The code matched. Click Pair in the Mac app to finish.", in.note);
            break;

        case AppPhase::Securing:
            s.title = "Securing the connection…";
            s.body = "Authenticating with " + mac + ".";
            if (in.macBusy) s.body += std::string("\n\n") + kMacBusy;
            s.body = WithNote(s.body, in.note);
            break;

        case AppPhase::WaitingForPicture:
            s.title = "Connected to " + mac;
            s.body = WithNote("Waiting for the picture. If nothing appears, click Start in the Mac app.",
                              in.note);
            break;

        case AppPhase::Streaming:
            s.footer.clear();
            return s;   // the video is the UI

        case AppPhase::Disconnected:
            s.title = "Disconnected";
            s.body = WithNote("Press F6 to choose a Mac, or Esc to quit.", in.note);
            break;

        case AppPhase::PairAgain:   // D3: never decided by the Mac's word alone
            if (in.pairAgainWhy == PairAgainWhy::NoKeyHere) {
                s.title = "This PC has no pairing with " + mac;
                s.body = mac + " still knows this PC, but this PC's key for it is gone (it was forgotten here).\n\n"
                         "Pair again?   Enter = yes   ·   F6 = choose another Mac";
            } else {
                s.title = mac + " no longer recognises this PC";
                s.body = "Pair again?   Enter = yes   ·   F6 = choose another Mac\n\n"
                         "This PC keeps its pairing with " + mac + " until the new one works. If you did not "
                         "expect this, press F6: another device may be pretending to be " + mac + ".";
            }
            s.body = WithNote(s.body, in.note);
            break;

        case AppPhase::DisplayElsewhere: {   // D4: moving it is this PC's user's choice
            const std::string other = in.otherPc.empty() ? std::string("another PC") : OtherPcText(in.otherPc, in.pcName);
            const std::string who = in.macName.empty() ? std::string("The Mac") : in.macName;   // starts the title
            switch (in.elsewhere) {
                case ElsewhereWhy::Asking:   // D6
                    s.title = "Asking " + mac + "…";
                    s.body = "Someone at the Mac decides whether the display moves here.";
                    break;
                case ElsewhereWhy::Kept:
                    s.title = who + " kept the display" + (in.otherPc.empty() ? std::string() : " on " + other);
                    s.body = "Press Enter to ask again.";
                    s.footer = "Enter ask again  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
                    break;
                case ElsewhereWhy::InUse:
                    s.title = who + " is showing on " + other;
                    s.body = "Press Enter to move the display here.";
                    s.footer = "Enter move the display here  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
                    break;
                case ElsewhereWhy::MovedTo:
                    s.title = "The display moved to " + other;
                    s.body = "Enter = bring it back.";
                    s.footer = "Enter bring it back  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
                    break;
                case ElsewhereWhy::Free:
                    s.title = who + " is not showing on any PC";
                    s.body = "Press Enter to show it here.";
                    s.footer = "Enter show it here  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
                    break;
                case ElsewhereWhy::Full:   // SCREENS.md S2: a screen comes by itself
                    s.title = who + " is showing all the screens it can";
                    s.body = (in.otherPc.empty() ? std::string() : "Its screens are on ‘" + in.otherPc + "’. ") +
                             std::string("This PC gets one as soon as one is free.");
                    s.footer = "F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
                    break;
                case ElsewhereWhy::Reconnecting: {   // D8
                    std::string title = other + " lost its connection";
                    if (!title.empty() && title[0] == 'a') title[0] = 'A';   // "another PC …" starts the title
                    s.title = title;
                    s.body = "The display is kept for it for up to 30 seconds, so that it comes back there.\n"
                             "Press Enter to show it here instead.";
                    s.footer = "Enter show it here  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
                    break;
                }
            }
            s.body = WithNote(s.body, in.note);
            break;
        }

        case AppPhase::PairingClosed:   // D5: the Mac's user decides when a new PC may pair
            s.title = "Pairing is closed on " + mac;
            s.body = WithNote("Click Pair a new PC in the Mac app, then press Enter.\n\n"
                              "The Mac lets a new PC pair only for two minutes after that click.", in.note);
            s.footer = "Enter try again  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
            break;

        case AppPhase::AwaitingAccess:   // D6: "ask me each time" on the Mac
            s.title = "Waiting for " + mac;
            s.body = WithNote("Someone at the Mac must click Allow before this PC can connect.", in.note);
            break;

        case AppPhase::AccessRefused:
            if (in.stoppedByMac) {   // SCREENS.md S5
                s.title = (in.macName.empty() ? std::string("The Mac") : in.macName) + " stopped this PC's screen";
                s.body = WithNote("Its windows are on " + mac + "'s own screen now.\n\n"
                                  "Press Enter to connect again, or F6 to choose another Mac.", in.note);
                s.footer = "Enter connect again  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
                break;
            }
            s.title = (in.macName.empty() ? std::string("The Mac") : in.macName) + " did not allow this PC";
            s.body = WithNote("Press Enter to ask again, or F6 to choose another Mac.", in.note);
            s.footer = "Enter ask again  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
            break;

        case AppPhase::RemovedByMac:
            s.title = (in.macName.empty() ? std::string("The Mac") : in.macName) + " removed this PC";
            s.body = WithNote("This PC forgot that pairing too.\n\n"
                              "Pair again?   Enter = yes   ·   F6 = choose another Mac", in.note);
            s.footer = "Enter pair again  ·  F6 choose a Mac  ·  F11 full screen  ·  Esc quit";
            break;

        case AppPhase::PairedMacs: {
            s.title = "Paired Macs";
            s.body = in.pairedRows.empty()
                ? std::string("This PC has not paired with any Mac yet.")
                : std::string("Every Mac this PC paired with. Del forgets one: a Mac on this network is told "
                              "to remove this PC too.");
            s.body += "\nSecurity events (paired, forgotten, refused): security.log, next to this program.";
            s.body = WithNote(s.body, in.note);
            s.footer = "↑ ↓ choose  ·  Del forget  ·  F8 back  ·  Esc quit";
            for (size_t i = 0; i < in.pairedRows.size(); i++) {
                StatusRowText row;
                row.label = in.pairedRows[i].label;
                row.detail = in.pairedRows[i].detail;
                row.highlighted = static_cast<int>(i) == in.pairedHighlighted;
                s.rows.push_back(row);
            }
            break;
        }

        case AppPhase::ChoosingScreen: {   // SCREENS.md S4
            s.title = "Screens on " + mac;
            s.body = "Show another screen here, or this PC's own. Your own screen stays on " + mac +
                     " meanwhile, with its windows.";
            if (in.controlsMac) s.body += "\nThis PC has the mouse and keyboard: they work on the screen it shows.";
            s.body = WithNote(s.body, in.note);
            s.footer = "↑ ↓ choose  ·  Enter show  ·  F6 other Macs  ·  F11 full screen  ·  Esc quit";
            for (size_t i = 0; i < in.screenRows.size(); i++) {
                const ScreenRow& r = in.screenRows[i];
                StatusRowText row;
                row.key = i < 9 ? std::to_string(i + 1) : std::string();
                std::string detail;
                auto add = [&detail](const std::string& part) { detail += (detail.empty() ? "" : "  ·  ") + part; };
                switch (r.kind) {
                    case ScreenRow::Kind::Own:
                        row.label = "This PC's own screen";
                        add("yours on " + mac);
                        break;
                    case ScreenRow::Kind::Pc:
                        row.label = "‘" + r.name + "’";
                        break;
                    case ScreenRow::Kind::Mac:
                        row.label = (r.name.empty() ? std::string("The Mac") : r.name) + " (the Mac's own screen)";
                        break;
                    case ScreenRow::Kind::OtherMacs:
                        row.label = "Other Macs…";
                        add("ends the session with " + mac);
                        break;
                }
                if (r.kind == ScreenRow::Kind::Pc || r.kind == ScreenRow::Kind::Mac) {
                    if (r.width && r.height) add(std::to_string(r.width) + " × " + std::to_string(r.height));
                    if (r.controls) add("has the mouse and keyboard");
                }
                if (r.watchers > 0) {
                    add("watched by " + std::to_string(r.watchers) + (r.watchers == 1 ? " PC" : " PCs"));
                }
                if (r.shown) add("shown now");
                row.detail = detail;
                row.highlighted = static_cast<int>(i) == in.screenHighlighted;
                s.rows.push_back(row);
            }
            break;
        }

        case AppPhase::ConfirmQuit: {   // Esc: never by accident
            s.title = "Quit External Display?";
            s.body = in.secondScreen ? "Both of the Mac's screens on this PC close. Your windows stay open on the Mac."
                                     : "The Mac's screen on this PC closes. Your windows stay open on the Mac.";
            StatusRowText quit, stay;
            quit.label = "Quit";
            quit.detail = "Enter";
            quit.highlighted = true;
            stay.label = "Stay";
            stay.detail = "Esc";
            s.rows = { quit, stay };
            s.footer.clear();
            break;
        }

        case AppPhase::ForgettingMac:
            s.title = "Forgetting " + mac + "…";
            s.body = "Telling " + mac + " to remove this PC too.";
            s.footer.clear();
            break;

        case AppPhase::ConfirmForget:
            s.title = "Forget " + mac + "?";
            s.body = "This PC will need " + mac + "'s code to connect to it again. Other Macs stay paired.\n\n"
                     "Enter = forget   ·   any other key = keep";
            s.footer = "Enter forget  ·  any other key keep";
            break;
    }
    if (in.secondScreen && !s.title.empty() && in.phase != AppPhase::ConfirmQuit) {   // S6: the card on this PC's second monitor
        s.title = "Second screen · " + s.title;
        s.footer = in.phase == AppPhase::ChoosingScreen
                       ? "↑ ↓ choose  ·  Enter show  ·  F6 close the list  ·  F10 second screen off  ·  Esc quit"
                       : kSecondScreenKeys;
    }
    if (!in.rendererNote.empty()) s.body += "\n\n" + in.rendererNote;
    return s;
}

std::string SecondScreenNotice(SecondScreenNoticeKind kind, const std::string& macName) {
    const std::string mac = macName.empty() ? std::string("the Mac") : macName;
    const std::string Mac = macName.empty() ? std::string("The Mac") : macName;   // at the start of a sentence
    switch (kind) {
        case SecondScreenNoticeKind::On:
            return "Second screen on: the other monitor shows a second screen of " + mac + ". F10 turns it off.";
        case SecondScreenNoticeKind::Off:
            return "Second screen off. F10 turns it on again.";
        case SecondScreenNoticeKind::NoMonitor:
            return "Second screen on: it opens when this PC has a second monitor. F10 turns it off.";
        case SecondScreenNoticeKind::NotYet:
            return "Second screen on: it opens once " + mac + " shows this PC's screen. F10 turns it off.";
        case SecondScreenNoticeKind::MacCannot:
            return Mac + " does not show a second screen for this PC: it needs “A screen for each PC” on, "
                         "and its app up to date. F10 turns this off.";
        case SecondScreenNoticeKind::Hint:
            return "This PC has a second monitor: F10 shows a second screen of " + mac + " on it.";
    }
    return std::string();
}

/// 1.1: a Mac on another network, through Tailscale: what to do on this PC
std::string TailscaleHelp(NetworkFacts::Tailscale tailscale) {
    switch (tailscale) {
        case NetworkFacts::Tailscale::NotInstalled:
            return "The Mac on another network? Install Tailscale (free, tailscale.com/download) on this PC and on "
                   "the Mac, and sign in to both with the same account: the Mac then shows up here by its name, "
                   "wherever it is, and its password connects.";
        case NetworkFacts::Tailscale::SignedOut:
            return "The Mac on another network? Tailscale is on this PC but signed out: open it and sign in with the "
                   "same account as on the Mac.";
        case NetworkFacts::Tailscale::Off:
            return "The Mac on another network? Tailscale is on this PC but not connected: open it and connect.";
        case NetworkFacts::Tailscale::On:
            return "Tailscale is connected, but no Mac there shares its screen: on the Mac, sign in to Tailscale with "
                   "the same account and click Start in External Display.";
        case NetworkFacts::Tailscale::Unknown:
            break;
    }
    return {};
}

std::string SearchHelp(const NetworkFacts& facts, double secondsSearching) {
    const std::string still = "Still nothing after " + Seconds(secondsSearching) + " s. ";
    if (facts.checked && !facts.connected) {
        return still + "This PC is not connected to a network. Connect it to the same Wi-Fi or network as the "
                       "Mac (Settings → Network & Internet).";
    }
    const std::string elsewhere = TailscaleHelp(facts.tailscale);
    const std::string more = elsewhere.empty() ? std::string() : "\n\n" + elsewhere;
    if (facts.checked && facts.publicNetwork) {
        const std::string name = facts.networkName.empty() ? std::string("this network") : "‘" + facts.networkName + "’";
        return still + "Windows treats " + name + " as a Public network, which hides other devices. Make it "
                       "Private: Settings → Network & Internet → Wi-Fi (or Ethernet) → " + name +
                       " → Network profile type: Private. Or press A and type the Mac's address." + more;
    }
    if (facts.checked && (facts.firewall == NetworkFacts::Firewall::Blocked ||
                          facts.firewall == NetworkFacts::Firewall::NoRule)) {
        return still + "Windows Firewall does not let this app hear the Mac. Windows Security → Firewall & "
                       "network protection → Allow an app through firewall → ExternalDisplayReceiver: tick "
                       "Private. Or press A and type the Mac's address." + more;
    }
    return still + "Check that both are on the same network. Some networks (guest Wi-Fi, many offices) hide "
                   "devices from each other: press A and type the Mac's address, which the Mac app shows while it "
                   "waits (\"Not in the PC's list?\")." + more;
}

std::string LastUsedText(int64_t lastUsedSeconds, int64_t nowSeconds) {
    if (lastUsedSeconds <= 0) return "never used";
    const int64_t days = (nowSeconds - lastUsedSeconds) / 86400;
    if (days <= 0) return "last used today";
    if (days == 1) return "last used yesterday";
    if (days < 60) return "last used " + std::to_string(days) + " days ago";
    if (days < 730) return "last used " + std::to_string(days / 30) + " months ago";
    return "last used " + std::to_string(days / 365) + " years ago";
}

std::string OtherPcText(const std::string& otherPc, const std::string& thisPcName) {
    // The Mac adds " · 3f2a" to a name two PCs share
    const std::string separator = " \xC2\xB7 ";
    const size_t cut = otherPc.rfind(separator);
    const std::string name = cut == std::string::npos ? otherPc : otherPc.substr(0, cut);
    const std::string tag = cut == std::string::npos ? std::string() : otherPc.substr(cut + separator.size());
    auto lower = [](std::string text) {
        for (char& c : text) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        return text;
    };
    if (thisPcName.empty() || lower(name) != lower(thisPcName)) return "‘" + otherPc + "’";
    return "another PC named ‘" + name + "’" + (tag.empty() ? std::string() : " (" + tag + ")");
}

std::string ViewOnlyNotice(const std::string& macName) {
    return "View only: " + (macName.empty() ? std::string("the Mac") : macName) +
           " does not take this PC's mouse and keyboard.";
}

std::string ControlNotice(const std::string& macName) {
    return "This PC uses the mouse and keyboard on " + (macName.empty() ? std::string("the Mac") : macName) + " now.";
}

std::string WatchingNotice(const std::string& otherPc, const std::string& macName) {
    return "Watching: ‘" + otherPc + "’ uses the mouse and keyboard on " +
           (macName.empty() ? std::string("the Mac") : macName) + ".";
}

std::string ControlStateNotice(ControlNoticeKind kind, const std::string& otherPc, const std::string& macName) {
    const std::string mac = macName.empty() ? std::string("the Mac") : macName;
    const std::string Mac = macName.empty() ? std::string("The Mac") : macName;   // at the start of a sentence
    const std::string other = "‘" + otherPc + "’";
    switch (kind) {
        case ControlNoticeKind::Here:
            return ControlNotice(macName);
        case ControlNoticeKind::Lost:
            return other + " has the mouse and keyboard on " + mac + " now. F9 = ask for them back.";
        case ControlNoticeKind::Watching:
            return "Watching: " + other + " uses the mouse and keyboard on " + mac + ". F9 = ask for them.";
        case ControlNoticeKind::Asking:
            return "Asking " + mac + "'s user for the mouse and keyboard" +
                   (otherPc.empty() ? std::string() : " (" + other + " has them)") + "…";
        case ControlNoticeKind::Refused:
            return Mac + "'s user kept the mouse and keyboard" + (otherPc.empty() ? std::string() : " with " + other) +
                   ". F9 = ask again.";
        case ControlNoticeKind::Away:
            return other + " lost its connection to " + mac + ". F9 = take the mouse and keyboard.";
        case ControlNoticeKind::Nobody:
            return "Nobody uses the mouse and keyboard on " + mac + ". F9 = take them.";
        case ControlNoticeKind::Already:
            return "This PC already uses the mouse and keyboard on " + mac + ".";
        case ControlNoticeKind::OlderMac:
            return Mac + "'s app is older: update it to move the mouse and keyboard with F9.";
    }
    return std::string();
}

std::string WatchStateNotice(WatchNoticeKind kind, const std::string& screen, bool macScreen, const std::string& macName,
                             bool controls) {
    const std::string mac = macName.empty() ? std::string("the Mac") : macName;
    const std::string Mac = macName.empty() ? std::string("The Mac") : macName;   // at the start of a sentence
    const std::string what = macScreen ? mac + "'s own screen" : "‘" + screen + "’'s screen";
    switch (kind) {
        case WatchNoticeKind::Watching:
            return "Showing " + what + ". F6 = another screen or this PC's own." +
                   (controls ? " This PC's mouse and keyboard work on it." : "");
        case WatchNoticeKind::Own:
            return "This PC's own screen again.";
        case WatchNoticeKind::Refused:
            return Mac + "'s user does not let this PC watch other screens.";
        case WatchNoticeKind::RefusedNow:
            return Mac + "'s user switched off watching for this PC: its own screen again.";
        case WatchNoticeKind::Gone:
            return (macScreen ? Mac + "'s own screen" : "‘" + screen + "’'s screen") +
                   " is gone: this PC's own screen again.";
        case WatchNoticeKind::TooSlow:
            return "This PC's connection is too slow for " + what + ": its own screen again.";
        case WatchNoticeKind::Unavailable:
            return "That screen is not on " + mac + " now.";
    }
    return std::string();
}

std::string WatchersNotice(int count, const std::vector<std::string>& names) {
    if (count <= 0 || names.empty()) return "Nobody watches this screen now.";
    std::vector<std::string> quoted;
    for (const std::string& name : names) quoted.push_back("‘" + name + "’");
    const int more = count - static_cast<int>(quoted.size());
    std::string list;
    for (size_t i = 0; i < quoted.size(); i++) {
        const bool last = i + 1 == quoted.size() && more <= 0;
        list += (i == 0 ? "" : last ? " and " : ", ") + quoted[i];
    }
    if (more > 0) list += " and " + std::to_string(more) + " more";
    return list + (count == 1 ? " is" : " are") + " watching this screen.";
}

std::string WatchOverlayText(bool watching, const std::string& screen, bool macScreen, int watcherCount,
                             const std::vector<std::string>& watcherNames) {
    std::string text = "Showing: " + (!watching ? std::string("this PC's own screen")
                                      : macScreen ? "the Mac's own screen" : "‘" + screen + "’'s screen");
    if (watcherCount > 0) {
        text += "\nWatched by: ";
        for (size_t i = 0; i < watcherNames.size(); i++) text += (i ? ", ‘" : "‘") + watcherNames[i] + "’";
        const int more = watcherCount - static_cast<int>(watcherNames.size());
        if (more > 0) text += " and " + std::to_string(more) + " more";
    }
    return text;
}

std::wstring WidenUtf8(const std::string& utf8) {
    std::wstring out;
    out.reserve(utf8.size());
    for (size_t i = 0; i < utf8.size();) {
        unsigned char c = static_cast<unsigned char>(utf8[i]);
        uint32_t cp;
        size_t extra;
        if (c < 0x80)              { cp = c; extra = 0; }
        else if ((c & 0xE0) == 0xC0) { cp = c & 0x1F; extra = 1; }
        else if ((c & 0xF0) == 0xE0) { cp = c & 0x0F; extra = 2; }
        else if ((c & 0xF8) == 0xF0) { cp = c & 0x07; extra = 3; }
        else { out.push_back(L'?'); i++; continue; }
        if (extra && i + extra >= utf8.size()) { out.push_back(L'?'); break; }   // truncated
        bool ok = true;
        for (size_t k = 1; k <= extra; k++) {
            unsigned char cc = static_cast<unsigned char>(utf8[i + k]);
            if ((cc & 0xC0) != 0x80) { ok = false; break; }
            cp = (cp << 6) | (cc & 0x3F);
        }
        if (!ok) { out.push_back(L'?'); i++; continue; }
        i += extra + 1;
        if (sizeof(wchar_t) == 2 && cp > 0xFFFF) {
            cp -= 0x10000;
            out.push_back(static_cast<wchar_t>(0xD800 + (cp >> 10)));
            out.push_back(static_cast<wchar_t>(0xDC00 + (cp & 0x3FF)));
        } else {
            out.push_back(static_cast<wchar_t>(cp));
        }
    }
    return out;
}
