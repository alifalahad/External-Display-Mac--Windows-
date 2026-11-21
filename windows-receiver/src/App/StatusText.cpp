// =============================================================================
// StatusText.cpp — Status card wording
// =============================================================================

#include "App/StatusText.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>

namespace {

const char* kKeys = "F7 name of this PC  ·  F11 full screen  ·  F2 diagnostics  ·  F3 mouse & keyboard  ·  Esc quit";
// DEVICES.md D1: back to the list from every phase of a session
const char* kSessionKeys = "F6 choose a Mac  ·  F11 full screen  ·  F2 diagnostics  ·  F3 mouse & keyboard  ·  Esc quit";
const char* kListKeys = "↑ ↓ choose  ·  Enter connect  ·  Del forget  ·  F7 name of this PC  ·  F11 full screen  ·  Esc quit";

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
            s.body = "Open External Display on the Mac and click Start Capture.";
            if (in.secondsInPhase >= 10) {
                s.body += "\n\nStill nothing after " + Seconds(in.secondsInPhase) + " s? Check that both are on "
                          "the same network and that the firewall allows this app (mDNS, port 5353). "
                          "You can also start the receiver with the Mac's IP address.";
            }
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
                s.title = "Choose a Mac";
                s.body = "Click a Mac, or use ↑ ↓ and Enter. Its number chooses it at once.";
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
                text.detail = row.mac.address + (row.mac.paired ? "  ·  paired" : "  ·  new") +
                              (row.lastUsed ? "  ·  last used" : "");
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
                s.body += "Make sure External Display is running on the Mac with Start Capture on.";
            }
            if (in.macBusy) s.body += std::string(s.body.empty() ? "" : "\n\n") + kMacBusy;
            if (in.secondsInPhase >= 10) s.body += "\n\nOr press F6 to choose another Mac.";
            s.body = WithNote(s.body, in.note);
            break;

        case AppPhase::Pairing:
            s.title = "Pair with " + mac;
            s.body = WithNote("Type the 6-digit code shown in the Mac app.", in.note);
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
            s.body = WithNote("Waiting for the picture. If nothing appears, click Start Capture in the Mac app.",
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
            const std::string other = in.otherPc.empty() ? std::string("another PC") : "‘" + in.otherPc + "’";
            const std::string who = in.macName.empty() ? std::string("The Mac") : in.macName;   // starts the title
            switch (in.elsewhere) {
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

        case AppPhase::ConfirmForget:
            s.title = "Forget " + mac + "?";
            s.body = "This PC will need " + mac + "'s code to connect to it again. Other Macs stay paired.\n\n"
                     "Enter = forget   ·   any other key = keep";
            s.footer = "Enter forget  ·  any other key keep";
            break;
    }
    if (!in.rendererNote.empty()) s.body += "\n\n" + in.rendererNote;
    return s;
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
