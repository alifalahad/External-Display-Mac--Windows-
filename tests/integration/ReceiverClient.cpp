// =============================================================================
// ReceiverClient.cpp — The real Windows StreamReceiver against the Mac sender
// =============================================================================
// Integration test (run-loopback.sh, runs under Wine on the Mac or natively on
// Windows). Expectation per run:
//   pair      — new pairing: types the code from <code-file>, gets approved
//   paired    — must authenticate with the stored key, no code asked
//   impostor  — holds a wrong key for a known device ID: must be refused,
//               then pair again with a new identity
//   wrongcode — types a wrong code first: refused, new code, then pairs
//   rejected  — the Mac user rejects: no session, user told, no retries
// Streaming runs then check the encrypted stream: frames, timing prefix,
// H.264 start codes, clock sync, SENDER_STATS, nothing lost — and the pointer
// drawn here (docs/SMOOTHNESS.md, step 1): RECEIVER_CAPS asks for it, the Mac
// sends CURSOR_SHAPE / CURSOR_POSITION, ending with a scripted path. The
// paired run switches it off and on again (F4); wrongcode never asks.
// Keyframes (docs/SMOOTHNESS.md, step 2): the receiver's KeyframeGate runs on
// the real stream; 12 s in one frame is "lost" on purpose. The gate must
// notice the gap, ask at once, and the Mac's keyframe must come within
// 300 ms. No keyframes except the ones asked for.
// Colours (step 4): the keyframes' SPS must say full-range BT.709, which is
// what the receiver's shader then uses.
// Loss repair (step 5): parity and pacing are asked for (except lossy-nofec).
//   lossy        1 % of the packets dropped on purpose: parity must rebuild
//                nearly all of them, ≥ 97 % of the frames arrive
//   lossy-nofec  the same loss without parity or pacing, for comparison
// Paced runs: a frame's packets must arrive spread out, not in one burst.
// Bitrate that follows the delay (step 6): an 8 Mbps link with a 200 ms queue
// in front of the receiver, the Mac starting at 20 Mbps.
//   narrow        delay feedback: the Mac must go below the link within 3 s
//                 and keep the queue short
//   narrow-tiers  the old loss/RTT tiers, for comparison
//   pauses        a nearly idle desktop (20 small frames a second) over a fast
//                 link (100 Mbps) that stops for 100 ms every second, as AWDL
//                 does on a Mac: the bitrate must not collapse
// 120 Hz (step 7): every run tells the Mac its screen runs at 60 Hz, and the
// stream must stay at ~60 FPS; except
//   fps120        a 120 Hz screen: ~120 FPS, captured ~8.3 ms apart
// Identity (DEVICES.md D2): after every session the Mac's ID and name must be
// verified and stored with the pairing (EXDP_EXPECT_MAC_ID=0: a Mac app from
// before D2, which has none). Through mitm-proxy.py nothing may work:
//   tampered-id     one bit of the Mac's ID changed in KEY_EXCHANGE
//   stripped        the Mac's ID and name removed, and its "I read extensions"
//                   flag cleared: it looks like a 0.1.0 Mac
//   stripped-hello  the receiver's HELLO extension removed: the Mac does not
//                   send its ID, and the receiver notices
// Every paired Mac (DEVICES.md D3), with run-loopback.sh starting the right
// harness; EXDP_EXPECT_RECORDS checks how many Macs are paired afterwards:
//   pretend-new     a Mac with A's ID and none of its keys asks for a new
//                   pairing: the receiver asks the user (who says nothing);
//                   no code, no session, A's key untouched
//   pretend-key     the same Mac holding the wrong key refuses this PC's key:
//                   asked again, nothing deleted
//   forget-paired   the user forgets the Mac named EXDP_FORGET_NAME first,
//                   then connects as in "paired"
//   mac-forgot      the Mac forgot this PC: asked, the user says yes, the code,
//                   a new key replaces the old one
//   impostor        (above) now: the user is asked and says yes
// More than one PC (DEVICES.md D4). EXDP_PC_DIR, EXDP_PC_NAME and
// EXDP_UDP_PORT make this client another PC (its own pairings, name and UDP
// port), e.g. "PC B" in d4-pair-b. Two modes run several PCs in one process:
//   d4-handoff  PC A (EXDP_PC_DIR) shows the display; then an empty
//               connection, random bytes, a HELLO of random bytes, an unknown
//               PC (EXDP_PC_C_DIR, never types the code) and meanwhile a second
//               one (EXDP_PC_D_DIR: told "busy" before any code, then its
//               turn once the first has gone), 100 half-open
//               connections and the paired PC B (EXDP_PC_B_DIR): none may
//               leave a gap over 100 ms in A's frames, and B must connect
//               despite the 100 and wait ("in use by PC A"). Then B takes the
//               display (Enter): A is told "moved to PC B"; the Mac's Move back
//               (EXDP_MOVE_BACK=1 in the harness) returns it to A; B takes it
//               again and A's Enter brings it back. Last, A's connection drops
//               twice, once seen by the Mac (FIN) and once not (a new
//               connection while the old one looks alive): A must show again
//               within a second, without anyone pressing Enter.
//   d4-steady   PC A streams the whole run without a gap over 100 ms
//               (run-loopback.sh starts an old receiver meanwhile, which the
//               busy Mac must turn away)
//   d4-reconnect A's two kinds of drop alone, five times each, timed: also
//               against a Mac from before D4 ("as fast as today")
// Pairing only when you ask for it (DEVICES.md D5), one process again, a fresh
// Mac whose harness opens pairing when the file EXDP_OPEN_PAIRING_FILE_WIN
// appears ("Pair a new PC…", 15 s here) and says "Not my PC" to "PC X":
//   d5-pairing  the first start: PC A pairs without a click. Then pairing is
//               closed: the unknown PC B gets no request (no code written by
//               the Mac), waits for Enter without trying again, and is closed
//               out again on an early Enter; after "Pair a new PC…" its Enter
//               pairs it. Two unknown PCs at once (X, then Y): one request at
//               a time, in order, Y told "busy" meanwhile; "Not my PC" for X;
//               Y's request next, X's code refused for Y, Y pairs with its own.
//               Five wrong codes (Z) close pairing: the sixth attempt is told
//               so. After its time (W) pairing is closed. A keeps showing the
//               display all along.
// What each PC may do (DEVICES.md D6). The test acts as the Mac's user through
// the harness's command file (EXDP_MAC_COMMAND_FILE_WIN) and reads its counts
// (EXDP_MAC_REPORT_FILE_WIN):
//   d6-rights   PC A, B, C pair with a fresh Mac. A's input and clipboard
//               arrive; view only: A sends them anyway (as an older or hostile
//               PC would) and the Mac drops and counts every one; allowed again.
//               "Ask each time" for B: it waits, "Not now", it waits for Enter,
//               "Allow". "Ask before it takes the display": kept, then moved.
//               Forget B on the Mac: B is told and disconnected within a
//               second, and forgets the Mac too. A forgets the Mac: a goodbye
//               removes A there. C renamed "Office", view only, for:
//   d6-restart  a new harness on the same folder: both lists as left (A and
//               B gone on both sides, C kept with its name and permissions; C
//               is view only at once), A gets no pairing
// When the PC cannot find the Mac (DEVICES.md D7; discovery is off in every run):
//   d7-address  a typed address pairs and streams, and the Mac's address is
//               remembered once it proved who it is; the next start connects
//               on the remembered address without typing or a code; a Mac with
//               an address that does not answer listed first is reached on the
//               other within 3 s; a name is resolved
// Several devices (DEVICES.md D8):
//   d8-ports    another program holds the Mac's TCP port (run-loopback.sh) and
//               this PC's UDP port (here): the Mac listens on the next port, the
//               video comes in on another UDP port (HELLO says which), pairing
//               and the picture work; a second receiver here gets its own port
//   d8-two-by-two  two Macs (the second on EXDP_MAC2_PORT), PC A and PC B, the
//               whole sequence: both pair with both; two pictures at once; each
//               to the other Mac without a code; both PCs vanish at once (as when
//               they sleep) and the one that did not show the display is back
//               first: told the display is kept for the other, which shows it
//               again; a PC whose user quits keeps nothing; kept only for its
//               time (EXDP_KEEP_SECONDS); the Mac sleeps with two PCs waiting;
//               two PCs with one name are told apart (a tag); a PC looking for
//               Mac 1 at an address that is Mac 2's now uses nothing there, and
//               Mac 2 shows nothing; waiting for a closed, a busy and a missing
//               Mac stays quiet (attempts counted)
// Attacks (DEVICES.md D9, the threat table in docs/SECURITY.md), one process
// with someone in the middle (Relay) and a pretend Mac (FakeMac):
//   d9-attacks  PC A pairs; through a relay that records it, A's clicks and
//               clipboard text pass, but the recording holds no clipboard text
//               and no key, and only the handshake crosses unencrypted. The
//               recording played again gets no session and moves nothing.
//               Strangers' messages out of turn before the proof end their
//               connection (a click, clipboard, "move the display here", an
//               unknown type, a fake encrypted one, 2 GB announced, another
//               protocol, a click after HELLO with A's device ID, HELLO twice);
//               five failures make the address wait (EXDP_FAILURE_PAUSE); 2,000
//               of them in one connection add a line or two to the Mac's log.
//               A goodbye in A's name without A's key removes nothing. PC C
//               pairs; through the relay: HELLO's feature bits changed (no
//               session, nothing deleted), PAIR_ACCEPT's flag flipped (C keeps
//               the key it proved), one bit of an encrypted message (dropped,
//               back), a plaintext click after the proof (dropped, nothing
//               moved). C forgotten on the Mac (told), then its old key: "pairing
//               closed", no request; pairing open: asked first, no session. A
//               pretend Mac (FORGOTTEN in plaintext, a key that is no key,
//               PAIR_REJECT 0–7) deletes nothing. Made-up video packets at A's
//               port are rejected. A shows the display throughout without a gap
//               over 100 ms, and both security records name what happened. The
//               clipboard text, the codes and the keys go to EXDP_SECRETS_FILE_WIN
//               for run-loopback.sh, which looks for them in every log.
//
//   ReceiverClient <host[:port]> <seconds> <code-file> <mode>
// =============================================================================

#include "Network/StreamReceiver.h"
#include "Network/WhoProbe.h"
#include "Input/Pointer.h"
#include "Decoder/KeyframeGate.h"
#include "Decoder/H264Sps.h"
#include "Security/PairingManager.h"
#include "Performance/PipelineMetrics.h"
#include "Performance/PipelineClock.h"
#include "App/Log.h"
#include "App/SecurityLog.h"
#include "Network/HandshakeExtension.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <functional>
#include <iterator>
#include <map>
#include <psapi.h>
#include <memory>
#include <mutex>
#include <random>
#include <thread>
#include <vector>

namespace {

std::string Env(const char* name, const char* fallback = "") {
    const char* value = std::getenv(name);
    return value ? std::string(value) : std::string(fallback);
}

// ── More than one PC (DEVICES.md D4) ────────────────────────────────────────

/// One PC: a real StreamReceiver with its own pairing folder, name and UDP port
struct TestPc {
    std::string name;
    PairingManager pm;
    StreamReceiver rx;
    std::mutex m;
    std::vector<int64_t> frameUs;     // when each frame completed
    std::vector<uint64_t> sentUs;     // S7: when the Mac sent it (its clock)
    std::vector<uint64_t> encodedUs;  // S7: when the Mac's encoder finished it (its clock)
    std::vector<int64_t> startUs;     // when each START_STREAM came
    uint32_t width = 0, height = 0;   // the last START_STREAM's size (SCREENS.md S2)
    size_t keyframesAsked = 0;

    /// shared: another TestPc's pairing records (S6: the same PC's second
    /// monitor, as the app shares them between its two screens)
    TestPc(const std::string& pcName, const std::string& dir, uint16_t udpPort, PairingManager* shared = nullptr)
        : name(pcName), pm(dir) {
        if (!shared) pm.initialize();
        rx.setPairingManager(shared ? shared : &pm);
        rx.setReceiverName(pcName);
        rx.setUdpPort(udpPort);
        rx.setReceiverCaps(exdp::CAP_PARITY | exdp::CAP_PACING, 60);
        rx.setFrameCallback([this](const uint8_t*, size_t, const FrameTimeline& t) {
            std::lock_guard<std::mutex> lock(m);
            frameUs.push_back(t.completeUs);
            sentUs.push_back(t.sendUs);
            encodedUs.push_back(t.encodeEndUs);
        });
        rx.setStreamInfoCallback([this](uint32_t w, uint32_t h, uint32_t) {
            std::lock_guard<std::mutex> lock(m);
            startUs.push_back(PipelineClock::NowUs());
            width = w;
            height = h;
        });
    }
    /// As the app does: a keyframe for every new stream
    void poll() {
        size_t starts;
        {
            std::lock_guard<std::mutex> lock(m);
            starts = startUs.size();
        }
        if (starts > keyframesAsked) {
            keyframesAsked = starts;
            rx.requestKeyframe();
        }
    }
    size_t frames() {
        std::lock_guard<std::mutex> lock(m);
        return frameUs.size();
    }
    /// The first frame completed at or after `us` (0: none yet)
    int64_t firstFrameAfter(int64_t us) {
        std::lock_guard<std::mutex> lock(m);
        for (int64_t t : frameUs) if (t >= us) return t;
        return 0;
    }
    size_t framesBetween(int64_t fromUs, int64_t toUs) {
        std::lock_guard<std::mutex> lock(m);
        return static_cast<size_t>(std::count_if(frameUs.begin(), frameUs.end(),
                                                 [&](int64_t t) { return t >= fromUs && t < toUs; }));
    }
    /// The longest time without a frame within [fromUs, toUs] (endUs: when it ended)
    int64_t longestGapUs(int64_t fromUs, int64_t toUs, int64_t* endUs = nullptr) {
        std::lock_guard<std::mutex> lock(m);
        int64_t previous = fromUs, longest = 0, end = fromUs;
        for (int64_t t : frameUs) {
            if (t < fromUs || t > toUs) continue;
            if (t - previous > longest) { longest = t - previous; end = t; }
            previous = t;
        }
        if (toUs - previous > longest) { longest = toUs - previous; end = toUs; }
        if (endUs) *endUs = end;
        return longest;
    }
    int64_t startAfter(int64_t us) {
        std::lock_guard<std::mutex> lock(m);
        for (int64_t t : startUs) if (t >= us) return t;
        return 0;
    }
    bool sized(uint32_t w, uint32_t h) {
        std::lock_guard<std::mutex> lock(m);
        return width == w && height == h;
    }
    std::string sizeText() {
        std::lock_guard<std::mutex> lock(m);
        return std::to_string(width) + "x" + std::to_string(height);
    }
    bool told(StreamReceiver::DisplayWhere where, const std::string& other) {
        const StreamReceiver::DisplayElsewhere now = rx.displayElsewhere();
        return now.where == where && now.otherPc == other;
    }
};

/// Polls every PC until `done` or the time is up
bool WaitFor(std::vector<TestPc*> pcs, int timeoutMs, const std::function<bool()>& done) {
    const int64_t until = PipelineClock::NowUs() + int64_t(timeoutMs) * 1000;
    while (PipelineClock::NowUs() < until) {
        for (TestPc* pc : pcs) pc->poll();
        if (done()) return true;
        Sleep(10);
    }
    return done();
}

void Pause(std::vector<TestPc*> pcs, int ms) { WaitFor(std::move(pcs), ms, [] { return false; }); }

/// A plain TCP connection to the Mac: nothing of our protocol unless sent
SOCKET RawConnect(const std::string& host, uint16_t port) {
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) return s;
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    inet_pton(AF_INET, host.c_str(), &addr.sin_addr);
    if (connect(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == SOCKET_ERROR) {
        closesocket(s);
        return INVALID_SOCKET;
    }
    return s;
}

void SendAll(SOCKET s, const std::vector<uint8_t>& bytes) {
    size_t sent = 0;
    while (sent < bytes.size()) {
        const int n = send(s, reinterpret_cast<const char*>(bytes.data() + sent), static_cast<int>(bytes.size() - sent), 0);
        if (n <= 0) return;
        sent += static_cast<size_t>(n);
    }
}

double Ms(int64_t us) { return us / 1000.0; }

/// A PipelineClock time as the time of day the logs print (local time)
std::string WallTime(int64_t pipelineUs) {
    FILETIME ft;
    GetSystemTimeAsFileTime(&ft);
    ULARGE_INTEGER now;
    now.LowPart = ft.dwLowDateTime;
    now.HighPart = ft.dwHighDateTime;
    now.QuadPart -= static_cast<ULONGLONG>((PipelineClock::NowUs() - pipelineUs) * 10);   // 100 ns units
    FILETIME then{ now.LowPart, now.HighPart }, local;
    SYSTEMTIME st;
    FileTimeToLocalFileTime(&then, &local);
    FileTimeToSystemTime(&local, &st);
    char text[32];
    std::snprintf(text, sizeof(text), "%02d:%02d:%02d.%03d", st.wHour, st.wMinute, st.wSecond, st.wMilliseconds);
    return text;
}

int RunHandoff(const std::string& host, uint16_t port) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    WSADATA wsa;
    WSAStartup(MAKEWORD(2, 2), &wsa);
    std::mt19937 random(4);   // the same "random" bytes every run

    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    const std::vector<PairedMac> bBefore = b.pm.pairedMacs();
    expect(!a.pm.pairedMacs().empty() && !bBefore.empty(), "PC A and PC B are paired with the Mac (d4-pair-a, d4-pair-b)");

    // 1. A shows the display
    a.rx.connect(host, port);
    expect(WaitFor({ &a }, 20000, [&] { return a.frames() >= 120; }), "PC A shows the display (2 s of frames)");
    std::printf("[Client] PC A streams (%zu frames)\n", a.frames());

    // 2. Nothing of this may interrupt A
    const int64_t quietFromUs = PipelineClock::NowUs();
    std::vector<SOCKET> raw;
    raw.push_back(RawConnect(host, port));                       // an empty connection
    std::printf("[Client] an empty connection: %s\n", raw.back() != INVALID_SOCKET ? "open" : "refused");
    Pause({ &a }, 300);
    {
        std::vector<uint8_t> junk(2048);
        for (uint8_t& byte : junk) byte = static_cast<uint8_t>(random());
        junk[0] = 'X';                                           // never our magic number
        SOCKET s = RawConnect(host, port);
        SendAll(s, junk);
        raw.push_back(s);
        std::printf("[Client] 2048 random bytes sent\n");
    }
    Pause({ &a }, 300);
    {
        exdp::ProtocolHeader header;
        header.type = static_cast<uint8_t>(exdp::MessageType::Hello);
        header.payloadLength = 200;
        std::vector<uint8_t> hello(sizeof(header) + 200);
        std::memcpy(hello.data(), &header, sizeof(header));
        for (size_t i = sizeof(header); i < hello.size(); i++) hello[i] = static_cast<uint8_t>(random());
        SOCKET s = RawConnect(host, port);
        SendAll(s, hello);
        raw.push_back(s);
        std::printf("[Client] a HELLO of random bytes sent\n");
    }
    Pause({ &a }, 300);
    {
        // An unknown PC: the Mac asks for a code, which nobody types here
        TestPc c("Unknown PC", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
        c.rx.connect(host, port);
        uint32_t request = 0;
        const bool asked = WaitFor({ &a, &c }, 10000, [&] { return c.rx.takeCodeRequest(request); });
        std::printf("[Client] an unknown PC connected: %s\n", asked ? "the Mac shows a code, nobody types it" : "no code asked");
        expect(asked, "the unknown PC gets as far as a pairing request");
        // A second new PC meanwhile: one pairing at a time. It is told "busy"
        // before any code exists, and gets its turn once the first one goes.
        TestPc d("New PC", Env("EXDP_PC_D_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 5));
        d.rx.connect(host, port);
        bool dAskedEarly = false;
        const bool dBusy = WaitFor({ &a, &c, &d }, 5000, [&] {
            dAskedEarly = dAskedEarly || d.rx.isAwaitingCode();
            return d.rx.macBusy();
        });
        Pause({ &a, &c, &d }, 1000);
        dAskedEarly = dAskedEarly || d.rx.isAwaitingCode();
        expect(!c.rx.isSecure() && c.frames() == 0, "the unknown PC gets no session and no video");
        c.rx.disconnect();
        const int64_t freedUs = PipelineClock::NowUs();
        const bool dTurn = WaitFor({ &a, &d }, 10000, [&] { return d.rx.takeCodeRequest(request); });
        std::printf("[Client] a second new PC meanwhile: %s; after the first left: %s\n",
                    dBusy ? (dAskedEarly ? "busy, but a code was asked" : "told busy, no code asked") : "NOT told busy",
                    dTurn ? ("its code after " + std::to_string(static_cast<int>(Ms(PipelineClock::NowUs() - freedUs))) +
                             " ms").c_str() : "no code");
        expect(dBusy && !dAskedEarly, "a second new PC is told busy, before any code (one pairing at a time)");
        expect(dTurn && !d.rx.macBusy(), "it gets its code once the first new PC has gone");
        d.rx.disconnect();
    }
    for (int i = 0; i < 100; i++) raw.push_back(RawConnect(host, port));   // 100 half-open connections
    const size_t opened = static_cast<size_t>(std::count_if(raw.end() - 100, raw.end(),
                                                            [](SOCKET s) { return s != INVALID_SOCKET; }));
    std::printf("[Client] 100 half-open connections: %zu connected\n", opened);
    // The paired PC B, through them: it waits, told where the display is
    const int64_t bConnectUs = PipelineClock::NowUs();
    b.rx.connect(host, port);
    const bool bWaits = WaitFor({ &a, &b }, 8000, [&] { return b.told(StreamReceiver::DisplayWhere::InUse, "PC A"); });
    std::printf("[Client] PC B connected despite the half-open ones: %s after %.0f ms\n",
                bWaits ? "waits, told 'in use by PC A'" : "NOT waiting", Ms(PipelineClock::NowUs() - bConnectUs));
    expect(bWaits, "PC B connects despite 100 half-open connections and waits: 'in use by PC A'");
    Pause({ &a, &b }, 4000);   // the half-open ones run out of time on the Mac meanwhile
    expect(b.frames() == 0 && b.startAfter(0) == 0, "PC B gets no video before its user presses Enter");
    expect(a.rx.displayElsewhere().where == StreamReceiver::DisplayWhere::Here, "PC A was never told to stop");
    for (SOCKET s : raw) if (s != INVALID_SOCKET) closesocket(s);
    const int64_t quietToUs = PipelineClock::NowUs();
    const int64_t gapUs = a.longestGapUs(quietFromUs, quietToUs);
    std::printf("[Client] PC A during all of that: %zu frames in %.1f s, longest gap %.1f ms\n",
                a.framesBetween(quietFromUs, quietToUs), Ms(quietToUs - quietFromUs) / 1000, Ms(gapUs));
    expect(gapUs <= 100'000, "no gap over 100 ms in PC A's frames");

    // 3. B's user presses Enter: the display moves, A is told where it went
    const int64_t takeUs = PipelineClock::NowUs();
    expect(b.rx.takeDisplay(), "PC B can ask for the display");
    const bool aMoved = WaitFor({ &a, &b }, 3000, [&] { return a.told(StreamReceiver::DisplayWhere::MovedTo, "PC B"); });
    const int64_t movedUs = PipelineClock::NowUs();   // the Mac's notice appeared about now
    const bool bShows = WaitFor({ &a, &b }, 5000, [&] { return b.firstFrameAfter(takeUs) != 0; });
    std::printf("[Client] Enter on PC B: B's first frame after %.0f ms; PC A told 'moved to PC B': %s\n",
                bShows ? Ms(b.firstFrameAfter(takeUs) - takeUs) : -1.0, aMoved ? "yes" : "no");
    expect(bShows, "PC B shows the display after Enter");
    expect(aMoved, "PC A is told: the display moved to 'PC B'");
    // Well before the Mac's Move back (two seconds after its notice)
    WaitFor({ &a, &b }, 1000, [&] { return PipelineClock::NowUs() >= movedUs + 1'000'000; });
    expect(a.framesBetween(movedUs + 100'000, movedUs + 1'000'000) == 0, "PC A gets no more video");
    const int64_t settledUs = movedUs + 1'000'000;

    // 4. The Mac's "Move back" (the harness clicks it two seconds after its notice)
    const bool movedBack = WaitFor({ &a, &b }, 6000, [&] {
        return a.firstFrameAfter(settledUs) != 0 && b.told(StreamReceiver::DisplayWhere::MovedTo, "PC A");
    });
    std::printf("[Client] Move back on the Mac: %s\n", movedBack ? "PC A shows again, PC B told 'moved to PC A'" : "nothing");
    expect(movedBack, "the Mac's Move back returns the display to PC A");

    // 5. B again, then A's Enter brings it back
    Pause({ &a, &b }, 1000);
    const int64_t againUs = PipelineClock::NowUs();
    b.rx.takeDisplay();
    expect(WaitFor({ &a, &b }, 5000, [&] {
               return b.firstFrameAfter(againUs) != 0 && a.told(StreamReceiver::DisplayWhere::MovedTo, "PC B");
           }), "PC B takes the display a second time");
    Pause({ &a, &b }, 1000);
    const int64_t backUs = PipelineClock::NowUs();
    expect(a.rx.takeDisplay(), "PC A can ask for it back (Enter = bring it back)");
    const bool aBack = WaitFor({ &a, &b }, 5000, [&] {
        return a.firstFrameAfter(backUs) != 0 && b.told(StreamReceiver::DisplayWhere::MovedTo, "PC A");
    });
    std::printf("[Client] Enter on PC A: %s after %.0f ms\n", aBack ? "shows again" : "NOTHING",
                aBack ? Ms(a.firstFrameAfter(backUs) - backUs) : -1.0);
    expect(aBack, "Enter on PC A brings the display back");

    // 6. A's connection drops and the Mac sees it (FIN): A shows again at once
    Pause({ &a, &b }, 1000);
    const int64_t dropUs = PipelineClock::NowUs();
    a.rx.forceReconnect();
    const bool again = WaitFor({ &a, &b }, 5000, [&] {
        const int64_t start = a.startAfter(dropUs);
        return start != 0 && a.firstFrameAfter(start) != 0;
    });
    const int64_t reconnectUs = again ? a.firstFrameAfter(a.startAfter(dropUs)) - dropUs : -1;
    std::printf("[Client] PC A reconnects (the Mac saw the drop): frames again after %.0f ms\n", Ms(reconnectUs));
    expect(again && reconnectUs < 1'000'000, "PC A shows again within a second after a drop");
    expect(WaitFor({ &a, &b }, 3000, [&] { return b.told(StreamReceiver::DisplayWhere::InUse, "PC A"); }),
           "PC B is told PC A shows it again");

    // 7. A again on a new connection while the old one still looks alive (the
    // Mac has not noticed the drop): the new one replaces it at once
    Pause({ &a, &b }, 1000);
    a.rx.enableAutoReconnect(false);   // the old connection must not come back by itself
    TestPc a2("PC A", Env("EXDP_PC_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 4));
    const int64_t replaceUs = PipelineClock::NowUs();
    a2.rx.connect(host, port);
    const bool replaced = WaitFor({ &a, &a2, &b }, 5000, [&] { return a2.firstFrameAfter(replaceUs) != 0; });
    const int64_t replacedUs = replaced ? a2.firstFrameAfter(replaceUs) - replaceUs : -1;
    std::printf("[Client] PC A on a new connection: frames after %.0f ms; the old connection %s\n", Ms(replacedUs),
                WaitFor({ &a, &a2, &b }, 3000, [&] { return a.rx.getState() == StreamReceiver::State::Disconnected; })
                    ? "was closed by the Mac" : "is STILL OPEN");
    expect(replaced && replacedUs < 1'000'000, "the same PC on a new connection shows again within a second");
    expect(a.rx.getState() == StreamReceiver::State::Disconnected, "the Mac closed the old connection");
    Pause({ &a2, &b }, 1000);
    expect(b.told(StreamReceiver::DisplayWhere::InUse, "PC A"), "PC B still waits");
    const int64_t lastMoveUs = backUs;
    expect(b.framesBetween(lastMoveUs + 500'000, PipelineClock::NowUs()) == 0, "PC B gets no video while it waits");

    a2.rx.disconnect();
    b.rx.disconnect();
    a.rx.disconnect();
    expect(b.pm.pairedMacs().size() == bBefore.size(), "nothing changed in PC B's pairings");
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

/// The two drops of d4-handoff alone, also against a Mac from before D4: is
/// reconnecting as fast as it was? (EXDP_MAC_REF=9aedec7, run-loopback.sh)
int RunReconnect(const std::string& host, uint16_t port) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    constexpr int kRounds = 5;
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    a.rx.connect(host, port);
    expect(WaitFor({ &a }, 20000, [&] { return a.frames() >= 120; }), "PC A shows the display (2 s of frames)");
    std::vector<double> seenMs, unseenMs;
    for (int round = 0; round < kRounds; round++) {   // the Mac sees the drop (FIN)
        Pause({ &a }, 1000);
        const int64_t dropUs = PipelineClock::NowUs();
        a.rx.forceReconnect();
        const bool again = WaitFor({ &a }, 5000, [&] {
            const int64_t start = a.startAfter(dropUs);
            return start != 0 && a.firstFrameAfter(start) != 0;
        });
        expect(again, "PC A shows again after a drop the Mac saw");
        if (again) seenMs.push_back(Ms(a.firstFrameAfter(a.startAfter(dropUs)) - dropUs));
    }
    a.rx.enableAutoReconnect(false);
    std::vector<std::unique_ptr<TestPc>> later;
    StreamReceiver* old = &a.rx;
    for (int round = 0; round < kRounds; round++) {   // it does not: a new connection while the old one looks alive
        Pause({ &a }, 1000);
        later.push_back(std::make_unique<TestPc>("PC A", Env("EXDP_PC_DIR"),
                                                 static_cast<uint16_t>(exdp::UDP_PORT + 10 + round)));
        TestPc& next = *later.back();
        next.rx.enableAutoReconnect(false);
        const int64_t connectUs = PipelineClock::NowUs();
        next.rx.connect(host, port);
        const bool shown = WaitFor({ &next }, 5000, [&] { return next.firstFrameAfter(connectUs) != 0; });
        expect(shown, "PC A shows again on a new connection");
        if (shown) unseenMs.push_back(Ms(next.firstFrameAfter(connectUs) - connectUs));
        expect(WaitFor({ &next }, 3000, [&] { return old->getState() == StreamReceiver::State::Disconnected; }),
               "the Mac closed the old connection");
        old = &next.rx;
    }
    auto list = [](std::vector<double> v) {
        std::string text;
        for (double ms : v) text += (text.empty() ? "" : ", ") + std::to_string(static_cast<int>(ms));
        if (v.empty()) return text;
        std::sort(v.begin(), v.end());
        return text + " (median " + std::to_string(static_cast<int>(v[v.size() / 2])) + ")";
    };
    std::printf("[Client] reconnect after a drop the Mac saw: %s ms; on a new connection while the old one looked "
                "alive: %s ms\n", list(seenMs).c_str(), list(unseenMs).c_str());
    for (auto& pc : later) pc->rx.disconnect();
    a.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

/// DEVICES.md D5: when unknown PCs may pair (run-loopback.sh, d5-pairing)
int RunPairingTimes(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    // "Pair a new PC…" on the Mac: the harness opens pairing, then removes the file
    auto pairANewPc = [&]() {
        { std::ofstream file(openFile); file << "open"; }
        for (int i = 0; i < 50; i++) {
            if (!std::ifstream(openFile)) return true;
            Sleep(100);
        }
        return false;
    };
    // The code the Mac shows: the harness writes it exactly when a request appears
    auto takeCode = [&](int timeoutMs) {
        for (int waited = 0; waited < timeoutMs; waited += 50) {
            std::string code;
            {
                std::ifstream file(codeFile);
                std::getline(file, code);
            }
            if (code.size() == 6) {
                std::remove(codeFile.c_str());
                return code;
            }
            Sleep(50);
        }
        return std::string();
    };
    auto requestShown = [&]() { return bool(std::ifstream(codeFile)); };
    auto oneOff = [](std::string code) {   // a typo in the last digit
        if (!code.empty()) code.back() = code.back() == '9' ? '0' : static_cast<char>(code.back() + 1);
        return code;
    };
    auto pairWith = [&](TestPc& pc, std::vector<TestPc*> all, const char* what) {
        uint32_t request = 0;
        const bool asked = WaitFor(all, 10000, [&] { return pc.rx.takeCodeRequest(request); });
        const std::string code = asked ? takeCode(5000) : std::string();
        const bool sent = !code.empty() &&
                          pc.rx.submitVerificationCode(request, code) == StreamReceiver::CodeResult::Sent;
        const bool secure = sent && WaitFor(all, 10000, [&] { return pc.rx.isSecure(); });
        std::printf("[Client] %s: %s\n", what, secure ? "asked for the code, typed it, paired"
                                                     : asked ? "asked for the code, NOT paired" : "NO code asked");
        return secure;
    };
    std::remove(codeFile.c_str());

    // 1. The first start: no PC paired, pairing is open by itself
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    a.rx.connect(host, port);
    expect(pairWith(a, { &a }, "PC A on a fresh Mac (no click)"),
           "the first start: pairing is open by itself and the first PC pairs as before");
    expect(WaitFor({ &a }, 10000, [&] { return a.frames() >= 60; }), "PC A shows the display");
    const int64_t watchFromUs = PipelineClock::NowUs();

    // 2. One PC paired: pairing closed. An unknown PC gets no request.
    std::remove(codeFile.c_str());
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    b.rx.connect(host, port);
    const bool bClosed = WaitFor({ &a, &b }, 8000, [&] { return b.rx.pairingClosed(); });
    const uint32_t bConnections = b.rx.connectionCount();
    Pause({ &a, &b }, 3000);
    std::printf("[Client] PC B while pairing is closed: %s; %u connection(s) in 3 s\n",
                bClosed ? "told 'pairing closed'" : "NOT told", b.rx.connectionCount());
    expect(bClosed, "outside pairing time an unknown PC is told pairing is closed");
    expect(!requestShown() && !b.rx.isAwaitingCode(), "no request on the Mac, no code prompt on the PC");
    expect(b.rx.connectionCount() == bConnections && b.rx.pairingClosed(), "it waits for Enter: no attempt on its own");
    b.rx.retryPairing();   // Enter before anyone clicked "Pair a new PC…"
    expect(WaitFor({ &a, &b }, 8000, [&] { return b.rx.connectionCount() > bConnections && b.rx.pairingClosed(); }),
           "Enter too early: told 'pairing closed' again");
    expect(!requestShown(), "still no request on the Mac");

    // 3. "Pair a new PC…", then Enter on B: it pairs, and pairing closes again
    expect(pairANewPc(), "the Mac's Pair a new PC… opened pairing");
    b.rx.retryPairing();
    expect(pairWith(b, { &a, &b }, "PC B after Pair a new PC… and Enter"), "inside pairing time an unknown PC pairs");

    // 4. Two unknown PCs at once: one request at a time, in order
    expect(pairANewPc(), "pairing opened again");
    std::remove(codeFile.c_str());
    TestPc x("PC X", Env("EXDP_PC_X_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    TestPc y("PC Y", Env("EXDP_PC_Y_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 4));
    x.rx.connect(host, port);
    Pause({ &a, &x }, 300);
    y.rx.connect(host, port);
    uint32_t xRequest = 0, yRequest = 0;
    const bool xAsked = WaitFor({ &a, &x, &y }, 8000, [&] { return x.rx.takeCodeRequest(xRequest); });
    const int64_t xAskedUs = PipelineClock::NowUs();
    const std::string xCode = xAsked ? takeCode(5000) : std::string();
    bool yAskedEarly = false;
    const bool yWaits = WaitFor({ &a, &x, &y }, 5000, [&] {
        yAskedEarly = yAskedEarly || y.rx.isAwaitingCode();
        return y.rx.macBusy();
    });
    // The harness clicks "Not my PC" for X 1.5 s after its request appeared
    const bool xTurnedDown = WaitFor({ &a, &x, &y }, 8000, [&] {
        yAskedEarly = yAskedEarly || y.rx.isAwaitingCode();
        return x.rx.getState() == StreamReceiver::State::Disconnected;
    });
    const std::string xMessage = x.rx.takeUserMessage();
    const bool yAsked = WaitFor({ &a, &x, &y }, 10000, [&] { return y.rx.takeCodeRequest(yRequest); });
    const int64_t yAskedUs = PipelineClock::NowUs();
    const std::string yCode = yAsked ? takeCode(5000) : std::string();
    std::printf("[Client] PC X and PC Y at once: X asked for a code first%s; Y %s meanwhile; X %s; then Y asked "
                "%.1f s after X\n", xAsked ? "" : " (NOT)", yWaits ? (yAskedEarly ? "asked TOO EARLY" : "told busy") : "NOT told busy",
                xTurnedDown ? "turned down (Not my PC)" : "NOT turned down", (yAskedUs - xAskedUs) / 1e6);
    expect(xAsked && yWaits && !yAskedEarly, "two unknown PCs: one request at a time, the second told busy");
    expect(xTurnedDown && !x.rx.isSecure() && xMessage.find("rejected") != std::string::npos,
           "Not my PC: X gets nothing and is told so");
    expect(yAsked && yAskedUs > xAskedUs, "then Y's request, in order of arrival");
    const StreamReceiver::CodeResult wrong = yAsked ? y.rx.submitVerificationCode(yRequest, xCode)
                                                    : StreamReceiver::CodeResult::Expired;
    expect(!xCode.empty() && xCode != yCode && wrong == StreamReceiver::CodeResult::Mismatch,
           "Y cannot confirm with X's code (each request has its own)");
    expect(pairWith(y, { &a, &y }, "PC Y with its own code"), "Y pairs with its own code");
    x.rx.disconnect();

    // 5. Five failed attempts close pairing
    expect(pairANewPc(), "pairing opened again");
    TestPc z("PC Z", Env("EXDP_PC_Z_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 5));
    z.rx.connect(host, port);
    int zCodes = 0;
    for (int i = 0; i < 5; i++) {
        uint32_t request = 0;
        if (!WaitFor({ &a, &z }, 10000, [&] { return z.rx.takeCodeRequest(request); })) break;
        zCodes++;
        z.rx.submitVerificationCode(request, oneOff(takeCode(5000)));   // refused here: it starts over
    }
    const bool zClosed = WaitFor({ &a, &z }, 10000, [&] { return z.rx.pairingClosed(); });
    std::printf("[Client] PC Z typed a wrong code %d times; then %s\n", zCodes,
                zClosed ? "told 'pairing closed'" : "NOT closed");
    expect(zCodes == 5 && zClosed && !z.rx.isAwaitingCode(), "five failed attempts close pairing; the sixth is told so");
    z.rx.disconnect();

    // 6. Pairing closes after its time (15 s in this run, 2 minutes in the app)
    expect(pairANewPc(), "pairing opened again");
    Pause({ &a }, 16000);
    std::remove(codeFile.c_str());
    TestPc w("PC W", Env("EXDP_PC_W_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 6));
    w.rx.connect(host, port);
    const bool wClosed = WaitFor({ &a, &w }, 8000, [&] { return w.rx.pairingClosed(); });
    std::printf("[Client] PC W after the window's time: %s\n", wClosed ? "told 'pairing closed'" : "NOT closed");
    expect(wClosed && !requestShown(), "after its time pairing is closed: no request");
    w.rx.disconnect();

    // All along, PC A kept showing the display
    const int64_t gapUs = a.longestGapUs(watchFromUs, PipelineClock::NowUs());
    std::printf("[Client] PC A meanwhile: longest gap %.1f ms\n", Ms(gapUs));
    expect(gapUs <= 100'000, "no pairing attempt interrupted PC A");
    y.rx.disconnect();
    b.rx.disconnect();
    a.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

/// The Mac's user, through the harness (D6): one command, then its answer
struct MacUser {
    std::string commandFile, reportFile;
    bool command(std::vector<TestPc*> pcs, const std::string& line) {
        const std::string done = commandFile + ".done";
        std::remove(done.c_str());
        {
            std::ofstream file(commandFile);
            file << line;
        }
        return WaitFor(std::move(pcs), 5000, [&] {
            if (!std::ifstream(done)) return false;
            std::remove(done.c_str());
            return true;
        });
    }
    std::map<std::string, std::string> report(std::vector<TestPc*> pcs) {
        std::map<std::string, std::string> values;
        std::remove(reportFile.c_str());
        if (!command(std::move(pcs), "report")) return values;
        std::ifstream file(reportFile);
        std::string line;
        while (std::getline(file, line)) {
            const size_t eq = line.find('=');
            if (eq != std::string::npos) values[line.substr(0, eq)] = line.substr(eq + 1);
        }
        return values;
    }
};

int Count(const std::map<std::string, std::string>& values, const char* key) {
    auto it = values.find(key);
    return it == values.end() ? -1 : atoi(it->second.c_str());
}

/// D6 (run-loopback.sh, d6-rights)
int RunDeviceRights(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    auto pairANewPc = [&]() {
        { std::ofstream file(openFile); file << "open"; }
        for (int i = 0; i < 50; i++) {
            if (!std::ifstream(openFile)) return true;
            Sleep(100);
        }
        return false;
    };
    auto pair = [&](TestPc& pc, std::vector<TestPc*> all) {
        uint32_t request = 0;
        if (!WaitFor(all, 10000, [&] { return pc.rx.takeCodeRequest(request); })) return false;
        std::string code;
        for (int i = 0; i < 100 && code.size() != 6; i++) {
            std::ifstream file(codeFile);
            std::getline(file, code);
            if (code.size() != 6) Sleep(50);
        }
        std::remove(codeFile.c_str());
        return pc.rx.submitVerificationCode(request, code) == StreamReceiver::CodeResult::Sent &&
               WaitFor(all, 10000, [&] { return pc.rx.isSecure(); });
    };
    auto sendInput = [](TestPc& pc, int count) {
        for (int i = 0; i < count; i++) {
            exdp::InputEventPayload event{};
            event.eventType = static_cast<uint8_t>(exdp::InputEventType::MouseMove);
            event.x = event.y = 0.5f;
            pc.rx.sendInputEvent(event);
        }
    };
    std::remove(codeFile.c_str());

    // Three PCs pair: A on the fresh Mac by itself, B and C after "Pair a new PC…"
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    a.rx.connect(host, port);
    expect(pair(a, { &a }), "PC A pairs");
    expect(pairANewPc(), "pairing opened");
    b.rx.connect(host, port);
    expect(pair(b, { &a, &b }), "PC B pairs");
    expect(pairANewPc(), "pairing opened");
    c.rx.connect(host, port);
    expect(pair(c, { &a, &b, &c }), "PC C pairs");
    std::vector<TestPc*> all = { &a, &b, &c };
    const bool aShows = WaitFor(all, 10000, [&] {
        return a.frames() >= 60 && a.rx.getState() == StreamReceiver::State::Streaming;
    });
    if (!aShows) {   // what PC A got, to tell a slow start from a stream that does not arrive
        const StreamReceiver::Stats st = a.rx.getStats();
        std::printf("[Client] PC A so far: %zu frames, state %d; %llu packets, %llu lost, %llu frames dropped\n",
                    a.frames(), static_cast<int>(a.rx.getState()), (unsigned long long)st.packetsReceived,
                    (unsigned long long)st.packetsLost, (unsigned long long)st.framesDropped);
    }
    expect(aShows, "PC A shows the display");
    expect(WaitFor(all, 3000, [&] { return a.rx.rights().known && a.rx.rights().control; }),
           "PC A is told: mouse, keyboard and clipboard (a pairing gets today's behaviour)");
    auto first = mac.report(all);
    std::printf("[Client] the Mac's notice: %s\n", first["notice"].c_str());
    expect(first["notice"] == "‘PC C’ connected: mouse and keyboard, clipboard.",
           "the Mac says which PC connected and what it may do");

    // 1. Allowed: A's input and clipboard reach the Mac
    sendInput(a, 5);
    a.rx.sendClipboardData("from PC A");
    Pause(all, 500);
    auto counts = mac.report(all);
    std::printf("[Client] allowed: input %d delivered, clipboard %d delivered\n", Count(counts, "inputDelivered"),
                Count(counts, "clipboardDelivered"));
    expect(Count(counts, "inputDelivered") == 5 && Count(counts, "clipboardDelivered") == 1,
           "an allowed PC's input and clipboard reach the Mac");

    // 2. View only: A sends anyway; nothing reaches the Mac, every message is counted
    expect(mac.command(all, "rights PC A|control=0|clipboard=0"), "the Mac's user makes PC A view only");
    expect(WaitFor(all, 3000, [&] { return !a.rx.rights().control && !a.rx.rights().clipboard; }),
           "PC A is told at once: view only, no clipboard");
    sendInput(a, 10);
    for (int i = 0; i < 3; i++) a.rx.sendClipboardData("from a view-only PC");
    Pause(all, 500);
    counts = mac.report(all);
    std::printf("[Client] view only: input %d delivered, %d dropped; clipboard %d delivered, %d dropped\n",
                Count(counts, "inputDelivered"), Count(counts, "inputDropped"), Count(counts, "clipboardDelivered"),
                Count(counts, "clipboardDropped"));
    expect(Count(counts, "inputDelivered") == 5 && Count(counts, "inputDropped") >= 10,
           "a view-only PC's clicks and keys have no effect on the Mac: dropped and counted");
    expect(Count(counts, "clipboardDelivered") == 1 && Count(counts, "clipboardDropped") >= 3,
           "its clipboard has no effect either: dropped and counted");
    expect(a.frames() > 0 && a.rx.getState() == StreamReceiver::State::Streaming, "it still sees the display");

    // 3. Allowed again
    expect(mac.command(all, "rights PC A|control=1|clipboard=1"), "the Mac's user allows PC A again");
    expect(WaitFor(all, 3000, [&] { return a.rx.rights().control; }), "PC A is told");
    sendInput(a, 2);
    Pause(all, 500);
    counts = mac.report(all);
    expect(Count(counts, "inputDelivered") == 7, "its input arrives again");

    // 4. "Ask me each time" for B: it waits; "Not now"; it waits for Enter; "Allow"
    expect(mac.command(all, "rights PC B|own=0"), "the Mac's user asks to be asked for PC B");
    b.rx.disconnect();
    b.rx.connect(host, port);
    const bool bWaits = WaitFor(all, 8000, [&] { return b.rx.accessWaiting(); });
    counts = mac.report(all);
    std::printf("[Client] PC B connects: %s; the Mac asks about '%s'\n", bWaits ? "waits for the Mac's user" : "NOT waiting",
                counts["question"].c_str());
    expect(bWaits && counts["question"] == "PC B", "it waits, authenticated, and the Mac asks about it");
    expect(b.rx.getState() != StreamReceiver::State::Streaming && !b.rx.rights().known, "no display, nothing allowed yet");
    // Meanwhile the display changes hands: a PC still asked about hears nothing of it
    const int64_t dropUs = PipelineClock::NowUs();
    a.rx.forceReconnect();
    expect(WaitFor(all, 5000, [&] {
               const int64_t start = a.startAfter(dropUs);
               return start != 0 && a.firstFrameAfter(start) != 0;
           }), "A drops and shows the display again");
    expect(b.rx.accessWaiting() && b.rx.displayElsewhere().where == StreamReceiver::DisplayWhere::Here,
           "B, still waiting for the Mac's user, is told nothing about the display");
    expect(mac.command(all, "notnow"), "the Mac's user says Not now");
    const bool bRefused = WaitFor(all, 3000, [&] { return b.rx.accessRefused(); });
    const uint32_t bConnections = b.rx.connectionCount();
    Pause(all, 2000);
    expect(bRefused && b.rx.connectionCount() == bConnections, "it is told, and waits for Enter: no attempt on its own");
    b.rx.retryPairing();
    expect(WaitFor(all, 8000, [&] { return b.rx.accessWaiting(); }), "Enter asks again");
    expect(mac.command(all, "allow"), "the Mac's user allows it");
    expect(WaitFor(all, 5000, [&] { return !b.rx.accessWaiting() && b.rx.rights().known &&
                                           b.told(StreamReceiver::DisplayWhere::InUse, "PC A"); }),
           "allowed: it is told what it may do, and waits for the display");
    expect(mac.report(all)["notice"] == "‘PC B’ connected: mouse and keyboard, clipboard.", "and the Mac says so");

    // 5. "Ask before it takes the display": kept on A, then moved
    expect(mac.command(all, "rights PC B|askDisplay=1"), "the Mac's user wants to be asked before B takes the display");
    b.rx.takeDisplay();
    expect(WaitFor(all, 3000, [&] { return b.rx.displayElsewhere().where == StreamReceiver::DisplayWhere::Asking; }),
           "B asks: the Mac's user is asked");
    expect(mac.command(all, "keepdisplay"), "the Mac's user keeps it on A");
    expect(WaitFor(all, 3000, [&] { return b.told(StreamReceiver::DisplayWhere::Kept, "PC A"); }), "B is told: kept on PC A");
    const int64_t keptUs = PipelineClock::NowUs();
    Pause(all, 500);
    expect(a.framesBetween(keptUs, PipelineClock::NowUs()) > 0 && b.frames() == 0, "A kept the display");
    b.rx.takeDisplay();
    expect(WaitFor(all, 3000, [&] { return b.rx.displayElsewhere().where == StreamReceiver::DisplayWhere::Asking; }),
           "B asks again");
    expect(mac.command(all, "movedisplay"), "the Mac's user moves it");
    expect(WaitFor(all, 5000, [&] { return b.frames() > 0 && a.told(StreamReceiver::DisplayWhere::MovedTo, "PC B"); }),
           "the display moves to B");

    // 6. Forget B on the Mac: told and disconnected within a second; it forgets the Mac too
    const int64_t forgetUs = PipelineClock::NowUs();
    mac.command({}, "forget PC B");
    const bool removed = WaitFor(all, 3000, [&] { return b.rx.removedByMac(); });
    const double removedMs = removed ? (PipelineClock::NowUs() - forgetUs) / 1000.0 : -1;
    std::printf("[Client] forgotten on the Mac: PC B told and disconnected after %.0f ms; its own list: %zu Mac(s)\n",
                removedMs, b.pm.pairedMacs().size());
    expect(removed && removedMs < 1000, "Forget disconnects within a second");
    expect(b.pm.pairedMacs().empty(), "the PC forgot that Mac too (its word came inside the proven session)");
    expect(WaitFor(all, 3000, [&] { return a.told(StreamReceiver::DisplayWhere::Free, ""); }), "A hears the display is free");

    // 7. A forgets the Mac: a goodbye asks the Mac to remove A
    a.rx.disconnect();
    const std::vector<PairedMac> aRecords = a.pm.pairedMacs();
    expect(aRecords.size() == 1, "A has one paired Mac");
    StreamReceiver goodbye;
    goodbye.setPairingManager(&a.pm);
    if (!aRecords.empty()) goodbye.setTargetMac(aRecords[0].macId, aRecords[0].serviceName);
    goodbye.setReceiverName("PC A");
    goodbye.setGoodbyeOnly(true);
    goodbye.connect(host, port);
    const bool told = WaitFor(all, 8000, [&] { return goodbye.goodbyeResult() != StreamReceiver::Goodbye::Pending; });
    const bool goodbyeRemoved = goodbye.goodbyeResult() == StreamReceiver::Goodbye::Removed;
    goodbye.disconnect();
    counts = mac.report(all);
    std::printf("[Client] PC A forgets the Mac: %s; the Mac's list: %s\n",
                goodbyeRemoved ? "the Mac removed it too" : told ? "NOT removed" : "no answer", counts["paired"].c_str());
    expect(goodbyeRemoved && a.pm.pairedMacs().empty(), "a PC that forgets a Mac on its network tells it");
    expect(counts["paired"].find("PC A") == std::string::npos && counts["paired"].find("PC B") == std::string::npos,
           "the Mac's list no longer has A or B");

    // 8. C renamed and restricted, for the restart (d6-restart)
    expect(mac.command(all, "rename PC C|Office"), "renamed on the Mac");
    expect(mac.command(all, "rights Office|control=0|askDisplay=1"), "C made view only, asked before the display");
    counts = mac.report(all);
    expect(counts["paired"] == "Office|pc=PC C|control=0|clipboard=1|own=1|askDisplay=1|lastConnected=yes",
           "the Mac's list: Office (PC C), view only, last connected");
    expect(WaitFor(all, 3000, [&] { return c.rx.rights().known && !c.rx.rights().control; }), "C is told at once");
    c.rx.disconnect();
    b.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

/// D6: both lists after a restart of both apps (run-loopback.sh, d6-restart)
int RunAfterRestart(const std::string& host, uint16_t port) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    std::vector<TestPc*> all = { &a, &b, &c };
    std::printf("[Client] after a restart: the PCs' lists hold %zu, %zu and %zu Mac(s)\n", a.pm.pairedMacs().size(),
                b.pm.pairedMacs().size(), c.pm.pairedMacs().size());
    expect(a.pm.pairedMacs().empty() && b.pm.pairedMacs().empty() && c.pm.pairedMacs().size() == 1,
           "the PCs' lists after a restart: A and B forgot the Mac, C still has it");
    const auto counts = mac.report(all);
    std::printf("[Client] the Mac's list after a restart: %s\n", counts.count("paired") ? counts.at("paired").c_str() : "?");
    expect(counts.count("paired") && counts.at("paired") == "Office|pc=PC C|control=0|clipboard=1|own=1|askDisplay=1|lastConnected=yes",
           "the Mac's list after a restart: only Office (PC C), with its name and permissions");
    c.rx.connect(host, port);
    expect(WaitFor(all, 10000, [&] { return c.rx.rights().known && !c.rx.rights().control; }),
           "C connects without a code and is view only at once");
    a.rx.connect(host, port);
    expect(WaitFor(all, 8000, [&] { return a.rx.pairingClosed(); }), "A is unknown to the Mac now: no pairing, no code");
    a.rx.disconnect();
    c.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

/// D7 (run-loopback.sh, d7-address)
int RunAddresses(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    const std::string dir = Env("EXDP_PC_DIR");
    std::remove(codeFile.c_str());

    // 1. The address the user typed: pairing and the picture, as with a found Mac
    {
        TestPc a("PC A", dir, exdp::UDP_PORT);
        a.rx.connect(std::vector<std::string>{ host }, port);
        uint32_t request = 0;
        const bool asked = WaitFor({ &a }, 10000, [&] { return a.rx.takeCodeRequest(request); });
        std::string code;
        for (int i = 0; asked && i < 100 && code.size() != 6; i++) {
            std::ifstream file(codeFile);
            std::getline(file, code);
            if (code.size() != 6) Sleep(50);
        }
        const bool paired = asked && a.rx.submitVerificationCode(request, code) == StreamReceiver::CodeResult::Sent &&
                            WaitFor({ &a }, 10000, [&] { return a.rx.isSecure() && a.frames() >= 30; });
        std::printf("[Client] typed address %s:%u: %s\n", host.c_str(), port, paired ? "paired, the picture shows" : "NOT paired");
        expect(paired, "pairing and streaming work through a typed address");
        a.rx.disconnect();
    }
    PairingManager reread(dir);
    reread.initialize();
    const std::vector<PairedMac> records = reread.pairedMacs();
    const bool kept = records.size() == 1 && records[0].addresses == std::vector<std::string>{ host } &&
                      records[0].port == port;
    std::printf("[Client] remembered with the pairing: %s port %u\n",
                records.empty() || records[0].addresses.empty() ? "nothing" : records[0].addresses[0].c_str(),
                records.empty() ? 0u : static_cast<unsigned>(records[0].port));
    expect(kept, "the Mac's address and port are remembered with the pairing");

    // 2. The next start: nothing typed, the remembered address, no code
    if (kept) {
        TestPc again("PC A", dir, exdp::UDP_PORT);
        again.rx.connect(records[0].addresses, records[0].port);
        uint32_t request = 0;
        bool asked = false;
        const bool back = WaitFor({ &again }, 10000, [&] {
            asked = asked || again.rx.takeCodeRequest(request);
            return again.rx.isSecure() && again.frames() > 0;
        });
        std::printf("[Client] next start on the remembered address: %s\n", back ? "connected, no code" : "NOT connected");
        expect(back && !asked, "the next start reconnects without typing (and without a code)");
        again.rx.disconnect();
    }

    // 3. A Mac with two addresses, one that does not answer listed first
    {
        TestPc two("PC A", dir, exdp::UDP_PORT);
        const int64_t startUs = PipelineClock::NowUs();
        two.rx.connect(std::vector<std::string>{ "192.0.2.1", host }, port);   // TEST-NET-1: never answers
        const bool reached = WaitFor({ &two }, 6000, [&] { return two.rx.isSecure(); });
        const double ms = (PipelineClock::NowUs() - startUs) / 1000.0;
        std::printf("[Client] two addresses (192.0.2.1 first): authenticated on %s after %.0f ms\n",
                    two.rx.connectedAddress().c_str(), ms);
        expect(reached && ms < 3000 && two.rx.connectedAddress() == host,
               "a Mac with two addresses connects on the reachable one within 3 s");
        two.rx.disconnect();
    }

    // 4. A name instead of an address (studio.local works the same way)
    {
        TestPc named("PC A", dir, exdp::UDP_PORT);
        named.rx.connect(std::vector<std::string>{ "localhost" }, port);
        const bool reached = WaitFor({ &named }, 6000, [&] { return named.rx.isSecure(); });
        std::printf("[Client] by name (localhost): %s %s\n", reached ? "reached" : "NOT reached",
                    named.rx.connectedAddress().c_str());
        expect(reached, "a name is resolved to the Mac's address");
        named.rx.disconnect();
    }
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

// ── Several devices (DEVICES.md D8) ─────────────────────────────────────────

bool Contains(const std::string& text, const std::string& part) { return text.find(part) != std::string::npos; }

// Where the test is, for the watchdog: a step that takes over a minute is a hang,
// reported as such instead of a run that never ends
std::atomic<const char*> gStep{"start"};
std::atomic<int64_t> gStepSinceUs{0};
void Step(const char* what) {
    gStep.store(what);
    gStepSinceUs.store(PipelineClock::NowUs());
}
void StartWatchdog() {
    gStepSinceUs.store(PipelineClock::NowUs());
    std::thread([] {
        for (;;) {
            Sleep(1000);
            if (PipelineClock::NowUs() - gStepSinceUs.load() > 60'000'000) {
                std::printf("  FAIL: stuck for a minute at: %s\n[Client] FAILED (stuck)\n", gStep.load());
                std::fflush(stdout);
                ExitProcess(3);
            }
        }
    }).detach();
}

/// The code request on this PC, the code from the Mac's file typed: true once secure
bool PairWithCode(TestPc& pc, const std::string& codeFile, std::vector<TestPc*> all) {
    uint32_t request = 0;
    Step("pairing: waiting for the code request");
    if (!WaitFor(all, 10000, [&] { return pc.rx.takeCodeRequest(request); })) return false;
    Step("pairing: reading the code");
    std::string code;
    for (int i = 0; i < 100 && code.size() != 6; i++) {
        std::ifstream file(codeFile);
        std::getline(file, code);
        if (code.size() != 6) Sleep(50);
    }
    std::remove(codeFile.c_str());
    Step("pairing: typing the code");
    const bool sent = pc.rx.submitVerificationCode(request, code) == StreamReceiver::CodeResult::Sent;
    Step("pairing: waiting for the session");
    const bool secure = sent && WaitFor(all, 10000, [&] { return pc.rx.isSecure(); });
    Step("pairing: done");
    return secure;
}

/// "Pair a new PC…" on a harness: it opens pairing and removes the file
bool OpenPairing(const std::string& file) {
    { std::ofstream out(file); out << "open"; }
    for (int i = 0; i < 50; i++) {
        if (!std::ifstream(file)) return true;
        Sleep(100);
    }
    return false;
}

/// Another program on a UDP port, holding it the way the receiver does now
SOCKET HoldUdpExclusive(uint16_t port) {
    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    BOOL on = TRUE;
    setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&on), sizeof(on));
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = INADDR_ANY;
    if (bind(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == SOCKET_ERROR) {
        closesocket(s);
        return INVALID_SOCKET;
    }
    return s;
}

/// D8 (run-loopback.sh, d8-ports): another program holds the Mac's TCP port
/// (the script) and this PC's UDP port (here)
int RunPorts(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    std::remove(codeFile.c_str());
    expect(port != exdp::TCP_PORT, "the Mac listens on another port than the usual one (held by another program)");
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);   // first: its receiver starts Winsock
    SOCKET squatter = HoldUdpExclusive(exdp::UDP_PORT);
    expect(squatter != INVALID_SOCKET, "this test holds the usual UDP port");
    a.rx.connect(host, port);
    const bool paired = PairWithCode(a, codeFile, { &a });
    const bool picture = paired && WaitFor({ &a }, 10000, [&] { return a.frames() >= 60; });
    std::printf("[Client] the Mac on TCP %u (%u taken), the video on UDP %u (%u taken): %s, %zu frames\n", port,
                exdp::TCP_PORT, a.rx.boundUdpPort(), exdp::UDP_PORT, paired ? "paired" : "NOT paired", a.frames());
    expect(paired && picture, "pairing and the picture work on the other ports");
    expect(a.rx.boundUdpPort() != 0 && a.rx.boundUdpPort() != exdp::UDP_PORT, "the video comes in on another UDP port");
    // A second receiver on this computer: never a share of the first one's port
    TestPc second("PC A2", Env("EXDP_PC_B_DIR"), exdp::UDP_PORT);
    second.rx.setUdpPort(a.rx.boundUdpPort());
    second.rx.connect(host, port);
    WaitFor({ &a, &second }, 6000, [&] { return second.rx.boundUdpPort() != 0; });
    std::printf("[Client] a second receiver here: UDP %u (the first has %u)\n", second.rx.boundUdpPort(),
                a.rx.boundUdpPort());
    expect(second.rx.boundUdpPort() != 0 && second.rx.boundUdpPort() != a.rx.boundUdpPort(),
           "a second receiver on this computer gets its own UDP port");
    second.rx.disconnect();
    a.rx.disconnect();
    if (squatter != INVALID_SOCKET) closesocket(squatter);
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

/// D8 (run-loopback.sh, d8-two-by-two): two Macs, two PCs, the whole sequence
int RunTwoByTwo(const std::string& host, uint16_t port1, const std::string& codeFile1) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    const uint16_t port2 = static_cast<uint16_t>(atoi(Env("EXDP_MAC2_PORT", "19886").c_str()));
    const std::string codeFile2 = Env("EXDP_CODE_FILE_2_WIN");
    const std::string open1 = Env("EXDP_OPEN_PAIRING_FILE_WIN"), open2 = Env("EXDP_OPEN_PAIRING_FILE_2_WIN");
    MacUser mac1{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    MacUser mac2{ Env("EXDP_MAC2_COMMAND_FILE_WIN"), Env("EXDP_MAC2_REPORT_FILE_WIN") };
    std::remove(codeFile1.c_str());
    std::remove(codeFile2.c_str());
    using Where = StreamReceiver::DisplayWhere;
    StartWatchdog();

    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    std::vector<TestPc*> both = { &a, &b };
    auto shows = [&](TestPc& pc, int64_t sinceUs, int timeoutMs) {
        return WaitFor(both, timeoutMs, [&] { return pc.firstFrameAfter(sinceUs) != 0 && pc.framesBetween(sinceUs, PipelineClock::NowUs()) >= 30; });
    };
    auto go = [&](TestPc& pc, uint16_t port) {   // to another Mac, as F6 and a choice do
        pc.rx.disconnect();
        pc.rx.setTargetMac("", "");
        pc.rx.connect(host, port);
    };

    // 1. Both PCs pair with both Macs (each Mac: the first PC by itself, the second after "Pair a new PC…")
    Step("1: A pairs with Mac 1");
    a.rx.connect(host, port1);
    expect(PairWithCode(a, codeFile1, both), "PC A pairs with Mac 1");
    Step("1: A leaves Mac 1");
    a.rx.disconnect();
    Step("1: Mac 1 opens pairing");
    expect(OpenPairing(open1), "Mac 1: Pair a new PC…");
    Step("1: B pairs with Mac 1");
    b.rx.connect(host, port1);
    expect(PairWithCode(b, codeFile1, both), "PC B pairs with Mac 1");
    Step("1: B leaves Mac 1");
    b.rx.disconnect();
    Step("1: A pairs with Mac 2");
    a.rx.connect(host, port2);
    expect(PairWithCode(a, codeFile2, both), "PC A pairs with Mac 2");
    Step("1: A leaves Mac 2");
    a.rx.disconnect();
    Step("1: Mac 2 opens pairing");
    expect(OpenPairing(open2), "Mac 2: Pair a new PC…");
    Step("1: B pairs with Mac 2");
    b.rx.connect(host, port2);
    expect(PairWithCode(b, codeFile2, both), "PC B pairs with Mac 2");
    Step("1: B leaves Mac 2");
    b.rx.disconnect();
    std::string mac1Id;
    for (const PairedMac& record : a.pm.pairedMacs()) {
        if (record.name == Env("EXDP_MAC_NAME_1", "Loopback Mac 1")) mac1Id = record.macId;
    }
    std::printf("[Client] PC A holds %zu pairings, PC B %zu\n", a.pm.pairedMacs().size(), b.pm.pairedMacs().size());
    expect(a.pm.pairedMacs().size() == 2 && b.pm.pairedMacs().size() == 2 && !mac1Id.empty(),
           "each PC is paired with both Macs");

    // 2. Two Macs, two PCs at once, then each PC to the other Mac: no code, both pictures
    Step("2: two pictures at once");
    int64_t t = PipelineClock::NowUs();
    a.rx.connect(host, port1);
    b.rx.connect(host, port2);
    bool ok = shows(a, t, 10000) && shows(b, t, 10000);
    std::printf("[Client] A on Mac 1 and B on Mac 2 at once: %s\n", ok ? "both pictures" : "NOT both");
    expect(ok, "two Macs stream to two PCs at the same time");
    t = PipelineClock::NowUs();
    go(a, port2);
    go(b, port1);
    uint32_t request = 0;
    ok = shows(a, t, 10000) && shows(b, t, 10000) && !a.rx.takeCodeRequest(request) && !b.rx.takeCodeRequest(request);
    std::printf("[Client] then A on Mac 2 and B on Mac 1: %s\n", ok ? "both pictures, no code" : "NOT both");
    expect(ok, "each PC switches to the other Mac without a code");

    // 3. Both PCs wake together (Mac 1): B showed it, A waited. They vanish at
    //    once (no DISCONNECT, as when they sleep); A is back first, B 2 s later
    Step("3: both PCs wake together");
    go(a, port1);
    expect(WaitFor(both, 6000, [&] { return a.told(Where::InUse, "PC B"); }), "A waits on Mac 1 (in use by PC B)");
    a.rx.disconnect(false);
    b.rx.disconnect(false);
    const int64_t dropUs = PipelineClock::NowUs();
    a.rx.connect(host, port1);
    ok = WaitFor(both, 6000, [&] { return a.told(Where::Reconnecting, "PC B"); });
    std::printf("[Client] both PCs vanished; A back first: %s, %zu frames for A\n",
                ok ? "told the display is kept for PC B" : "NOT told", a.framesBetween(dropUs, PipelineClock::NowUs()));
    expect(ok, "A, back first, is told the display is kept for PC B");
    Pause(both, 2000);
    const int64_t bBackUs = PipelineClock::NowUs();
    b.rx.connect(host, port1);
    ok = shows(b, bBackUs, 6000);
    const double backMs = b.firstFrameAfter(bBackUs) ? Ms(b.firstFrameAfter(bBackUs) - bBackUs) : -1;
    std::printf("[Client] B back 2 s later: %s (first frame after %.0f ms)\n", ok ? "it shows again" : "NOT shown", backMs);
    expect(ok, "B, which showed the display, shows it again although A came back first");
    expect(a.framesBetween(dropUs, PipelineClock::NowUs()) == 0, "A got no picture meanwhile");
    expect(WaitFor(both, 3000, [&] { return a.told(Where::InUse, "PC B"); }), "A waits again (in use by PC B)");
    const uint32_t attempts = a.rx.connectAttempts();
    Pause(both, 4000);
    std::printf("[Client] A waiting: %u new connection attempts in 4 s\n", a.rx.connectAttempts() - attempts);
    expect(a.rx.connectAttempts() == attempts, "a PC that waits for the display makes no new connections");

    // 4. B's user quits (DISCONNECT): nothing is kept, A may show it at once
    Step("4: B quits");
    b.rx.disconnect();
    ok = WaitFor(both, 2000, [&] { return a.told(Where::Free, ""); });
    std::printf("[Client] B quits: %s\n", ok ? "A told the display is free at once" : "NOT free");
    expect(ok, "a PC whose user quits does not keep the display");

    // 5. Kept for a while only (Mac 1: EXDP_KEEP_SECONDS=6): A shows it, B
    //    waits, A vanishes for good: B is told it is free after 6 s
    Step("5: the kept display runs out");
    t = PipelineClock::NowUs();
    expect(a.rx.takeDisplay() && shows(a, t, 6000), "A takes the display (Enter)");
    b.rx.connect(host, port1);
    expect(WaitFor(both, 6000, [&] { return b.told(Where::InUse, "PC A"); }), "B waits (in use by PC A)");
    a.rx.disconnect(false);
    const int64_t goneUs = PipelineClock::NowUs();
    expect(WaitFor(both, 3000, [&] { return b.told(Where::Reconnecting, "PC A"); }), "B is told it is kept for PC A");
    ok = WaitFor(both, 12000, [&] { return b.told(Where::Free, ""); });
    const double freeS = (PipelineClock::NowUs() - goneUs) / 1e6;
    std::printf("[Client] A vanished for good: the display free for B after %.1f s\n", freeS);
    expect(ok && freeS >= 5.0 && freeS <= 9.0, "the display is kept only for its time (6 s here), then free");
    b.rx.disconnect();

    // 6. Mac 2 sleeps with two PCs waiting on it (A shows, B waits). On waking,
    //    B is back first (A later): the display is kept for A, A shows again
    Step("6: Mac 2 sleeps");
    t = PipelineClock::NowUs();
    go(a, port2);
    expect(shows(a, t, 8000), "A shows Mac 2");
    go(b, port2);
    expect(WaitFor(both, 6000, [&] { return b.told(Where::InUse, "PC A"); }), "B waits on Mac 2 (in use by PC A)");
    expect(mac2.command(both, "sleep 3"), "Mac 2 goes to sleep");
    a.rx.disconnect(false);   // A comes back later than B
    const int64_t sleepUs = PipelineClock::NowUs();
    ok = WaitFor(both, 15000, [&] { return b.rx.isSecure() && b.told(Where::Reconnecting, "PC A"); });
    std::printf("[Client] Mac 2 slept 3 s; B back first after %.1f s: %s\n", (PipelineClock::NowUs() - sleepUs) / 1e6,
                ok ? "told the display is kept for PC A" : "NOT told");
    expect(ok, "after the Mac's sleep, B (back first) is told the display is kept for PC A");
    const int64_t aBackUs = PipelineClock::NowUs();
    a.rx.connect(host, port2);
    ok = shows(a, aBackUs, 6000);
    std::printf("[Client] A back: %s\n", ok ? "it shows Mac 2 again" : "NOT shown");
    expect(ok, "A, which showed the display before the Mac slept, shows it again");
    expect(b.framesBetween(sleepUs, PipelineClock::NowUs()) == 0, "B got no picture meanwhile");

    // 7. Two PCs with one name: B calls itself "PC A" too. Every list and
    //    message tells them apart (a tag from the device ID)
    Step("7: two PCs with one name");
    b.rx.disconnect();
    b.rx.setReceiverName("PC A");
    b.rx.connect(host, port2);
    std::string seen;
    ok = WaitFor(both, 6000, [&] {
        const StreamReceiver::DisplayElsewhere where = b.rx.displayElsewhere();
        seen = where.otherPc;
        return where.where == Where::InUse && seen.rfind("PC A \xC2\xB7 ", 0) == 0;
    });
    std::map<std::string, std::string> report = mac2.report(both);
    std::printf("[Client] two PCs named 'PC A': B is told the display is on '%s'; Mac 2 lists %s\n", seen.c_str(),
                report["labels"].c_str());
    expect(ok, "the other PC with this PC's name is named with a tag");
    expect(Contains(report["labels"], "PC A \xC2\xB7 ") && report["labels"].find("PC A;") == std::string::npos &&
           report["labels"].find(';') != std::string::npos, "the Mac lists both PCs, each with a tag");
    b.rx.disconnect();
    b.rx.setReceiverName("PC B");
    a.rx.disconnect();

    // 8. Moving around: PC A looks for Mac 1 at an old address that is Mac 2's
    //    now. Mac 2 says "not this Mac" and shows nothing, not even with pairing open
    Step("8: an address that is the other Mac's");
    std::map<std::string, std::string> before = mac2.report(both);
    a.rx.setTargetMac(mac1Id, "");
    a.rx.connect(host, port2);
    ok = WaitFor(both, 6000, [&] { return !a.rx.wrongAddresses().empty(); });
    const bool securedWrong = a.rx.isSecure();
    a.rx.disconnect();
    a.rx.setTargetMac("", "");
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));   // paired with neither
    expect(OpenPairing(open2), "Mac 2: Pair a new PC…");
    c.rx.setTargetMac(mac1Id, "");
    c.rx.connect(host, port2);
    const bool cTold = WaitFor({ &c }, 6000, [&] { return !c.rx.wrongAddresses().empty(); });
    const bool cAsked = c.rx.takeCodeRequest(request);
    c.rx.disconnect();
    std::map<std::string, std::string> after = mac2.report(both);
    std::printf("[Client] looking for Mac 1 at Mac 2's address: PC A %s, PC C %s; Mac 2 answered %d time(s) quietly, "
                "requests %d → %d, unknown-PC lines %d → %d\n", ok ? "skipped it" : "did NOT skip it",
                cTold ? "skipped it" : "did NOT skip it", Count(after, "otherMacLookups") - Count(before, "otherMacLookups"),
                Count(before, "requests"), Count(after, "requests"), Count(before, "unknownAttempts"),
                Count(after, "unknownAttempts"));
    expect(ok && cTold && !securedWrong && !cAsked, "a PC never uses or pairs with the Mac it did not look for");
    expect(Count(after, "otherMacLookups") - Count(before, "otherMacLookups") >= 2, "Mac 2 told both PCs 'not this Mac'");
    expect(Count(after, "requests") == Count(before, "requests") &&
           Count(after, "unknownAttempts") == Count(before, "unknownAttempts"),
           "Mac 2 showed nothing: no pairing request, no unknown-PC line");

    // 9. Waiting quietly. Mac 1: pairing closed for D; a pairing in progress
    //    (D, after "Pair a new PC…") makes E wait as "busy"; F waits for a Mac
    //    that is not there at all. Counted over 16 s.
    Step("9: waiting quietly");
    TestPc d("PC D", Env("EXDP_PC_D_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 4));
    TestPc e("PC E", Env("EXDP_PC_E_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 5));
    TestPc f("PC F", Env("EXDP_PC_F_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 6));
    std::vector<TestPc*> waiting = { &d, &e, &f };
    d.rx.connect(host, port1);
    ok = WaitFor(waiting, 6000, [&] { return d.rx.pairingClosed(); });
    const int64_t quietUs = PipelineClock::NowUs();
    f.rx.connect(host, 19899);   // nobody listens there
    Pause(waiting, 6000);
    const uint32_t closedAttempts = d.rx.connectAttempts();
    expect(ok && closedAttempts == 1, "a PC that waits for a closed Mac does not try again until Enter");
    expect(OpenPairing(open1), "Mac 1: Pair a new PC…");
    d.rx.retryPairing();   // Enter: D asks, and holds the pairing slot (it never types the code)
    expect(WaitFor(waiting, 6000, [&] { return d.rx.isAwaitingCode(); }), "D's code request (the Mac pairs with D)");
    e.rx.connect(host, port1);
    expect(WaitFor(waiting, 6000, [&] { return e.rx.macBusy(); }), "E is told the Mac is busy pairing");
    const uint32_t busyFrom = e.rx.connectAttempts();
    Pause(waiting, 10000);
    const uint32_t busyAttempts = e.rx.connectAttempts() - busyFrom;
    const uint32_t goneAttempts = f.rx.connectAttempts();
    const double quietS = (PipelineClock::NowUs() - quietUs) / 1e6;
    std::printf("[Client] waiting quietly: closed %u attempt(s) in %.0f s; busy %u in 10 s; no Mac %u in %.0f s\n",
                closedAttempts, quietS, busyAttempts, goneAttempts, quietS);
    expect(busyAttempts >= 3 && busyAttempts <= 7, "a PC that waits for a busy Mac comes back about every 2 s, no more");
    expect(goneAttempts >= 3 && goneAttempts <= 7, "a PC that waits for a Mac that is gone backs off (1, 2, 4, 8 s)");
    Step("9: leaving");
    d.rx.disconnect();
    e.rx.disconnect();
    f.rx.disconnect();
    Step("end");

    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

/// PC A streams for the whole run; an old receiver tries meanwhile (run-loopback.sh)
// ── Attacks (DEVICES.md D9, docs/SECURITY.md) ───────────────────────────────

/// Whole messages from a byte stream of this protocol (a relay's recording)
struct SeenMessage {
    uint8_t type = 0;
    uint16_t flags = 0;
    std::vector<uint8_t> bytes;   // header and payload, as they crossed
};
std::vector<SeenMessage> SplitMessages(const std::vector<uint8_t>& stream) {
    std::vector<SeenMessage> out;
    size_t at = 0;
    while (at + exdp::HEADER_SIZE <= stream.size()) {
        exdp::ProtocolHeader h;
        if (!exdp::parseHeader(stream.data() + at, exdp::HEADER_SIZE, h)) break;
        const size_t end = at + exdp::HEADER_SIZE + h.payloadLength;
        if (end > stream.size()) break;
        SeenMessage m;
        m.type = h.type;
        m.flags = h.flags;
        m.bytes.assign(stream.begin() + static_cast<long>(at), stream.begin() + static_cast<long>(end));
        out.push_back(std::move(m));
        at = end;
    }
    return out;
}

bool HasBytes(const std::vector<uint8_t>& stream, const std::vector<uint8_t>& part) {
    return !part.empty() && std::search(stream.begin(), stream.end(), part.begin(), part.end()) != stream.end();
}

/// recv until `n` bytes, the end of the stream, the deadline, or `stop`. It
/// waits in short steps: no thread here is ever woken by another thread
/// closing its socket (fragile under Wine's 32-bit layer)
bool RecvExact(SOCKET s, uint8_t* out, size_t n, int timeoutMs, const std::atomic<bool>* stop = nullptr) {
    size_t got = 0;
    const int64_t until = PipelineClock::NowUs() + int64_t(timeoutMs) * 1000;
    while (got < n) {
        if (stop && stop->load()) return false;
        const int64_t left = (until - PipelineClock::NowUs()) / 1000;
        if (left <= 0) return false;
        fd_set set;
        FD_ZERO(&set);
        FD_SET(s, &set);
        timeval tv{ 0, static_cast<long>(std::min<int64_t>(left, 100) * 1000) };
        const int ready = select(0, &set, nullptr, nullptr, &tv);
        if (ready < 0) return false;
        if (ready == 0) continue;
        const int r = recv(s, reinterpret_cast<char*>(out + got), static_cast<int>(n - got), 0);
        if (r <= 0) return false;
        got += static_cast<size_t>(r);
    }
    return true;
}

/// One whole message, or false (closed, timed out, stopped, not our protocol)
bool RecvMessage(SOCKET s, SeenMessage& m, int timeoutMs, const std::atomic<bool>* stop = nullptr) {
    uint8_t header[exdp::HEADER_SIZE];
    if (!RecvExact(s, header, sizeof(header), timeoutMs, stop)) return false;
    exdp::ProtocolHeader h;
    if (!exdp::parseHeader(header, sizeof(header), h) || h.payloadLength > 8 * 1024 * 1024) return false;
    m.type = h.type;
    m.flags = h.flags;
    m.bytes.assign(header, header + sizeof(header));
    m.bytes.resize(sizeof(header) + h.payloadLength);
    return h.payloadLength == 0 || RecvExact(s, m.bytes.data() + sizeof(header), h.payloadLength, timeoutMs, stop);
}

/// The other side closed the connection (or reset it) within `ms`; whatever
/// it sent meanwhile is read and dropped
bool ClosedWithin(SOCKET s, int ms) {
    const int64_t until = PipelineClock::NowUs() + int64_t(ms) * 1000;
    char buffer[4096];
    while (PipelineClock::NowUs() < until) {
        fd_set set;
        FD_ZERO(&set);
        FD_SET(s, &set);
        timeval tv{ 0, 50'000 };
        if (select(0, &set, nullptr, nullptr, &tv) > 0) {
            if (recv(s, buffer, sizeof(buffer), 0) <= 0) return true;
        }
    }
    return false;
}

/// A message with a correct CRC, as an attacker can build any plaintext one
std::vector<uint8_t> Plain(exdp::MessageType type, const std::vector<uint8_t>& payload, uint16_t flags = 0) {
    return exdp::buildMessage(type, flags, 1, 0, payload.empty() ? nullptr : payload.data(),
                              static_cast<uint32_t>(payload.size()));
}

/// After a change on the way: the CRC of a plaintext message made right again
void FixCrc(std::vector<uint8_t>& message) {
    std::memset(message.data() + 24, 0, 4);
    const uint32_t crc = exdp::computeCRC32(message.data(), message.size());
    std::memcpy(message.data() + 24, &crc, 4);
}

/// A listening socket on 127.0.0.1 (INVALID_SOCKET: the port is taken)
SOCKET ListenLocal(uint16_t port) {
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
    if (bind(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == SOCKET_ERROR || listen(s, 8) == SOCKET_ERROR) {
        closesocket(s);
        return INVALID_SOCKET;
    }
    return s;
}

/// A connection waiting on `listener`, within 100 ms (INVALID_SOCKET: none yet)
SOCKET AcceptSoon(SOCKET listener) {
    fd_set set;
    FD_ZERO(&set);
    FD_SET(listener, &set);
    timeval tv{ 0, 100'000 };
    if (select(0, &set, nullptr, nullptr, &tv) <= 0) return INVALID_SOCKET;
    return accept(listener, nullptr, nullptr);
}

/// Someone in the middle: relays a PC's connections to the Mac, records what
/// crosses, and changes it on the way when told to (once per instruction).
/// Every thread stops by itself (a flag, short waits); a socket is closed only
/// once no thread uses it any more.
struct Relay {
    enum class Tamper { None, HelloFeature, AcceptFlag, SealedBit, InjectPlain };
    struct Link {   // one PC's connection: its two sockets and two pumps
        SOCKET pc = INVALID_SOCKET, mac = INVALID_SOCKET;
        std::mutex macSend;                 // the pumps and an injection both write to the Mac
        std::atomic<bool> ended{ false };   // one side closed: the other pump stops too
        std::atomic<int> pumps{ 2 };        // the last one out closes both sockets
    };
    uint16_t port = 0;
    std::string macHost;
    uint16_t macPort = 0;
    std::atomic<Tamper> tamper{ Tamper::None };
    std::atomic<bool> done{ false };          // the change was made
    std::atomic<bool> recording{ true };
    std::mutex m;
    std::vector<uint8_t> pcToMac, macToPc;    // recorded, message by message
    SOCKET listener = INVALID_SOCKET;
    std::atomic<bool> stop{ false };
    std::thread acceptor;
    std::vector<std::thread> pumps;           // the acceptor's until it is joined
    std::vector<std::shared_ptr<Link>> links;

    bool start() {
        listener = ListenLocal(port);
        if (listener == INVALID_SOCKET) return false;
        acceptor = std::thread([this] {
            while (!stop.load()) {
                SOCKET pc = AcceptSoon(listener);
                if (pc == INVALID_SOCKET) continue;
                SOCKET mac = RawConnect(macHost, macPort);
                if (mac == INVALID_SOCKET) {
                    closesocket(pc);
                    continue;
                }
                auto link = std::make_shared<Link>();
                link->pc = pc;
                link->mac = mac;
                links.push_back(link);
                pumps.emplace_back([this, link] { pump(link, true); });
                pumps.emplace_back([this, link] { pump(link, false); });
            }
        });
        return true;
    }

    void pump(std::shared_ptr<Link> link, bool toMac) {
        const SOCKET from = toMac ? link->pc : link->mac;
        const SOCKET to = toMac ? link->mac : link->pc;
        while (!stop.load() && !link->ended.load()) {
            SeenMessage msg;
            if (!RecvMessage(from, msg, 600'000, &link->ended)) break;
            const Tamper t = tamper.load();
            const bool once = !done.load();
            if (once && t == Tamper::HelloFeature && toMac && msg.type == uint8_t(exdp::MessageType::Hello)) {
                // The features record (0x02, 4 bytes) after the 162 bytes: "can wait" cleared
                for (size_t at = exdp::HEADER_SIZE + sizeof(exdp::HelloPayload); at + 2 <= msg.bytes.size();) {
                    const uint8_t type = msg.bytes[at], length = msg.bytes[at + 1];
                    if (type == 0x02 && length == 4 && at + 6 <= msg.bytes.size()) {
                        msg.bytes[at + 2] ^= 0x02;
                        FixCrc(msg.bytes);
                        done.store(true);
                        break;
                    }
                    at += 2 + length;
                }
            } else if (once && t == Tamper::AcceptFlag && !toMac && msg.type == uint8_t(exdp::MessageType::PairAccept)) {
                msg.bytes[exdp::HEADER_SIZE] ^= 0x01;   // "newly paired", outside the Mac's proof
                FixCrc(msg.bytes);
                done.store(true);
            } else if (once && t == Tamper::SealedBit && toMac && (msg.flags & exdp::FLAG_ENCRYPTED) &&
                       msg.bytes.size() > exdp::HEADER_SIZE) {
                msg.bytes[exdp::HEADER_SIZE] ^= 0x01;   // one bit of the first encrypted message
                done.store(true);
            }
            if (recording.load()) {
                std::lock_guard<std::mutex> lock(m);
                std::vector<uint8_t>& log = toMac ? pcToMac : macToPc;
                log.insert(log.end(), msg.bytes.begin(), msg.bytes.end());
            }
            if (toMac) {
                std::lock_guard<std::mutex> lock(link->macSend);
                SendAll(to, msg.bytes);
            } else {
                SendAll(to, msg.bytes);
                if (once && t == Tamper::InjectPlain && msg.type == uint8_t(exdp::MessageType::PairAccept)) {
                    // A click, in plaintext, after the session was proven
                    exdp::InputEventPayload event{};
                    event.eventType = static_cast<uint8_t>(exdp::InputEventType::MouseMove);
                    event.x = event.y = 0.25f;
                    std::vector<uint8_t> payload(reinterpret_cast<uint8_t*>(&event),
                                                 reinterpret_cast<uint8_t*>(&event) + sizeof(event));
                    std::lock_guard<std::mutex> lock(link->macSend);
                    SendAll(link->mac, Plain(exdp::MessageType::InputEvent, payload));
                    done.store(true);
                }
            }
        }
        link->ended.store(true);
        if (link->pumps.fetch_sub(1) == 1) {   // the other pump has stopped too: nobody uses them now
            closesocket(link->pc);
            closesocket(link->mac);
        }
    }

    void close() {
        stop.store(true);
        if (acceptor.joinable()) acceptor.join();   // it stops within 100 ms; no new pumps after
        for (std::thread& t : pumps) if (t.joinable()) t.join();   // each within 100 ms
        closesocket(listener);
    }
};

/// A pretend Mac: answers every HELLO with the messages it is told to, before
/// any proof (a device on the network that announces itself, or answers at a
/// remembered address). One connection at a time, on its own thread.
struct FakeMac {
    uint16_t port = 0;
    std::mutex m;
    std::vector<std::vector<uint8_t>> answer;   // sent after HELLO
    std::atomic<int> served{ 0 };
    SOCKET listener = INVALID_SOCKET;
    std::atomic<bool> stop{ false };
    std::thread thread;

    bool start() {
        listener = ListenLocal(port);
        if (listener == INVALID_SOCKET) return false;
        thread = std::thread([this] {
            while (!stop.load()) {
                SOCKET pc = AcceptSoon(listener);
                if (pc == INVALID_SOCKET) continue;
                SeenMessage hello;
                if (RecvMessage(pc, hello, 3000, &stop) && hello.type == uint8_t(exdp::MessageType::Hello)) {
                    std::vector<std::vector<uint8_t>> now;
                    {
                        std::lock_guard<std::mutex> lock(m);
                        now = answer;
                    }
                    for (const auto& message : now) SendAll(pc, message);
                    ClosedWithin(pc, 1500);   // the PC hangs up, or we do
                }
                closesocket(pc);
                served++;
            }
        });
        return true;
    }
    void say(std::vector<std::vector<uint8_t>> messages) {
        std::lock_guard<std::mutex> lock(m);
        answer = std::move(messages);
    }
    void close() {
        stop.store(true);
        if (thread.joinable()) thread.join();
        closesocket(listener);
    }
};

std::string Hex(const std::vector<uint8_t>& bytes) {
    static const char* digits = "0123456789abcdef";
    std::string out;
    for (uint8_t b : bytes) {
        out += digits[b >> 4];
        out += digits[b & 15];
    }
    return out;
}

std::string Base64(const std::vector<uint8_t>& bytes) {
    static const char* table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    for (size_t i = 0; i < bytes.size(); i += 3) {
        uint32_t v = uint32_t(bytes[i]) << 16;
        if (i + 1 < bytes.size()) v |= uint32_t(bytes[i + 1]) << 8;
        if (i + 2 < bytes.size()) v |= bytes[i + 2];
        out += table[(v >> 18) & 63];
        out += table[(v >> 12) & 63];
        out += i + 1 < bytes.size() ? table[(v >> 6) & 63] : '=';
        out += i + 2 < bytes.size() ? table[v & 63] : '=';
    }
    return out;
}

/// D9 (run-loopback.sh, d9-attacks): every attack of the threat table that two
/// apps on one computer can play, against the real Mac sender
int RunAttacks(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    StartWatchdog();
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    const std::string pcSecurityLog = Env("EXDP_PC_SECURITY_LOG_WIN");
    SecurityLog::Init(pcSecurityLog);
    std::remove(codeFile.c_str());
    std::vector<std::string> codes;   // the codes typed: they must never be in a log
    auto pairWithCode = [&](TestPc& pc, std::vector<TestPc*> all) {
        uint32_t request = 0;
        if (!WaitFor(all, 10000, [&] { return pc.rx.takeCodeRequest(request); })) return false;
        std::string code;
        for (int i = 0; i < 100 && code.size() != 6; i++) {
            std::ifstream file(codeFile);
            std::getline(file, code);
            if (code.size() != 6) Sleep(50);
        }
        std::remove(codeFile.c_str());
        codes.push_back(code);
        return pc.rx.submitVerificationCode(request, code) == StreamReceiver::CodeResult::Sent &&
               WaitFor(all, 10000, [&] { return pc.rx.isSecure(); });
    };
    auto report = [&](std::vector<TestPc*> pcs) { return mac.report(std::move(pcs)); };
    // A connection that sends nothing costs nothing: closed at once only while
    // this address waits after five failures
    auto waitUntilAdmitted = [&](std::vector<TestPc*> pcs) {
        for (int i = 0; i < 100; i++) {
            SOCKET probe = RawConnect(host, port);
            const bool refused = probe == INVALID_SOCKET || ClosedWithin(probe, 300);
            if (probe != INVALID_SOCKET) closesocket(probe);
            if (!refused) return true;
            Pause(pcs, 300);
        }
        return false;
    };

    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc c("PC C", Env("EXDP_PC_B_DIR"), 19879);
    std::vector<TestPc*> all{ &a, &c };

    // 1. A pairs on the fresh Mac and shows the display
    Step("A pairs");
    a.rx.connect(host, port);
    const bool aPaired = pairWithCode(a, all) && WaitFor(all, 10000, [&] { return a.frames() >= 30; });
    expect(aPaired, "PC A pairs and shows the display");
    if (!aPaired) {
        std::printf("[Client] FAILED (%d failures)\n", failures);
        return 1;
    }
    const PairedMac aRecord = a.pm.pairedMacs().front();

    // 2. A again through someone in the middle who records everything:
    //    clicks and clipboard text pass, encrypted; nothing readable crosses
    Step("A through the recording relay");
    Relay recorder;
    recorder.port = 19897;
    recorder.macHost = host;
    recorder.macPort = port;
    expect(recorder.start(), "the relay listens");
    a.rx.disconnect();
    a.rx.connect("127.0.0.1", recorder.port);
    const bool viaRelay = WaitFor(all, 10000, [&] { return a.rx.isSecure() && a.frames() >= 60; });
    std::mt19937 random(static_cast<uint32_t>(PipelineClock::NowUs()));
    const std::string canary = "EXDP-CANARY-" + std::to_string(random() % 1000000000u);
    for (int i = 0; i < 10; i++) {
        exdp::InputEventPayload event{};
        event.eventType = static_cast<uint8_t>(exdp::InputEventType::MouseMove);
        event.x = event.y = 0.5f;
        a.rx.sendInputEvent(event);
    }
    a.rx.sendClipboardData(canary);
    Pause(all, 800);
    auto counts = report(all);
    const int inputAfterRelay = Count(counts, "inputDelivered"), clipboardAfterRelay = Count(counts, "clipboardDelivered");
    expect(viaRelay && inputAfterRelay >= 10 && clipboardAfterRelay >= 1, "A's clicks and clipboard pass through the relay");
    a.rx.disconnect();
    recorder.recording.store(false);
    std::vector<uint8_t> pcToMac, macToPc;
    {
        std::lock_guard<std::mutex> lock(recorder.m);
        pcToMac = recorder.pcToMac;
        macToPc = recorder.macToPc;
    }
    recorder.close();
    const std::vector<uint8_t> canaryBytes(canary.begin(), canary.end());
    expect(!HasBytes(pcToMac, canaryBytes) && !HasBytes(macToPc, canaryBytes),
           "clipboard text never crosses the network readable");
    expect(!HasBytes(pcToMac, aRecord.key) && !HasBytes(macToPc, aRecord.key), "the pairing key never crosses the network");
    // Before PAIR_ACCEPT only the handshake in plaintext; after it, everything encrypted
    bool macPlainOk = true, pcPlainOk = true, sawAccept = false, pcSealed = false;
    for (const SeenMessage& msg : SplitMessages(macToPc)) {
        const bool sealed = (msg.flags & exdp::FLAG_ENCRYPTED) != 0;
        if (!sawAccept && (sealed || !exdp::AllowedBeforeProof(msg.type))) macPlainOk = false;
        if (sawAccept && !sealed) macPlainOk = false;
        if (msg.type == uint8_t(exdp::MessageType::PairAccept)) sawAccept = true;
    }
    for (const SeenMessage& msg : SplitMessages(pcToMac)) {
        const bool sealed = (msg.flags & exdp::FLAG_ENCRYPTED) != 0;
        if (!sealed && !exdp::PlaintextAllowed(static_cast<exdp::MessageType>(msg.type))) pcPlainOk = false;
        if (sealed) pcSealed = true;
        if (pcSealed && !sealed && msg.type != uint8_t(exdp::MessageType::Pong)) pcPlainOk = false;
    }
    std::printf("[Client] recorded %zu bytes PC→Mac and %zu Mac→PC: %s, %s\n", pcToMac.size(), macToPc.size(),
                macPlainOk && sawAccept ? "the Mac sent only the handshake in plaintext" : "the Mac sent other plaintext",
                pcPlainOk && pcSealed ? "the PC too" : "the PC NOT");
    expect(sawAccept && macPlainOk && pcPlainOk && pcSealed, "only the handshake crosses unencrypted, both ways");

    // 3. A shows the display again; from here on nothing may interrupt it
    Step("A back");
    a.rx.connect(host, port);
    const bool aBack = WaitFor(all, 10000, [&] { return a.rx.isSecure() && a.frames() >= 120; });
    expect(aBack, "A shows the display again");
    const int64_t watchFromUs = PipelineClock::NowUs();

    // 4. The recorded session played again: a new handshake, nothing gets through
    Step("replay");
    {
        const std::vector<SeenMessage> recorded = SplitMessages(pcToMac);
        SOCKET s = RawConnect(host, port);
        bool accepted = false, closed = false;
        if (s != INVALID_SOCKET && !recorded.empty()) {
            SendAll(s, recorded[0].bytes);   // HELLO
            SeenMessage reply;
            if (RecvMessage(s, reply, 3000) && reply.type == uint8_t(exdp::MessageType::KeyExchange)) {
                for (size_t i = 1; i < recorded.size(); i++) SendAll(s, recorded[i].bytes);
            }
            for (int i = 0; i < 50 && RecvMessage(s, reply, 3000); i++) {
                if (reply.type == uint8_t(exdp::MessageType::PairAccept)) accepted = true;
            }
            closed = ClosedWithin(s, 2000);
            closesocket(s);
        }
        Pause(all, 500);
        counts = report(all);
        std::printf("[Client] the recorded session played again: %s, %s; input %d, clipboard %d (as before: %d, %d)\n",
                    accepted ? "ACCEPTED" : "not accepted", closed ? "closed" : "left open",
                    Count(counts, "inputDelivered"), Count(counts, "clipboardDelivered"), inputAfterRelay,
                    clipboardAfterRelay);
        expect(!accepted && closed, "a recorded session played again gets no session");
        expect(Count(counts, "inputDelivered") == inputAfterRelay && Count(counts, "clipboardDelivered") == clipboardAfterRelay,
               "nothing of a recorded session reaches the Mac's mouse or clipboard");
    }

    // 5. Strangers: anything but the handshake before the proof ends the
    //    connection; five failures make the address wait
    Step("strangers");
    {
        exdp::InputEventPayload click{};
        click.eventType = static_cast<uint8_t>(exdp::InputEventType::MouseDown);
        const std::vector<uint8_t> clickBytes(reinterpret_cast<uint8_t*>(&click), reinterpret_cast<uint8_t*>(&click) + sizeof(click));
        exdp::HelloPayload hello{};
        std::memcpy(hello.receiverName, "PC A", 4);
        hello.udpPort = 19881;
        std::memcpy(hello.deviceId, aRecord.deviceId.data(), std::min(aRecord.deviceId.size(), sizeof(hello.deviceId) - 1));
        for (uint8_t& b : hello.commitment) b = static_cast<uint8_t>(random());
        const std::vector<uint8_t> helloBytes(reinterpret_cast<uint8_t*>(&hello), reinterpret_cast<uint8_t*>(&hello) + sizeof(hello));
        struct Junk {
            const char* what;
            std::vector<uint8_t> bytes;
            bool afterHello;   // A's device ID first (seen on the network): then the junk
        };
        std::vector<uint8_t> oversized = Plain(exdp::MessageType::Hello, {});
        const uint32_t huge = 0x7FFFFFF0;
        std::memcpy(oversized.data() + 20, &huge, 4);
        std::vector<uint8_t> garbage(64);
        for (uint8_t& b : garbage) b = static_cast<uint8_t>(random());
        const std::vector<Junk> junk = {
            { "a click", Plain(exdp::MessageType::InputEvent, clickBytes), false },
            { "clipboard text", Plain(exdp::MessageType::ClipboardData, { 'h', 'i' }), false },
            { "move the display here", Plain(exdp::MessageType::TakeDisplay, {}), false },
            { "an unknown message type", Plain(static_cast<exdp::MessageType>(0x77), { 1, 2, 3 }), false },
            { "an 'encrypted' message", Plain(exdp::MessageType::InputEvent, garbage, exdp::FLAG_ENCRYPTED), false },
            { "a message of 2 GB", oversized, false },
            { "another protocol", garbage, false },
            { "a click after HELLO with A's device ID", Plain(exdp::MessageType::InputEvent, clickBytes), true },
            { "HELLO twice", Plain(exdp::MessageType::Hello, helloBytes), true },
        };
        int closedAtOnce = 0, pauses = 0;
        for (const Junk& j : junk) {
            if (!waitUntilAdmitted(all)) {
                expect(false, "this address is let in again after its pause");
                break;
            }
            SOCKET s = RawConnect(host, port);
            if (j.afterHello) {
                SendAll(s, Plain(exdp::MessageType::Hello, helloBytes));
                SeenMessage kx;
                RecvMessage(s, kx, 3000);
            }
            SendAll(s, j.bytes);
            const bool closed = ClosedWithin(s, 1500);
            closesocket(s);
            if (closed) closedAtOnce++;
            else std::printf("  FAIL: the Mac kept a connection that sent %s before proving who it is\n", j.what);
            // Paused now? (a silent connection closed at once)
            SOCKET probe = RawConnect(host, port);
            if (probe == INVALID_SOCKET || ClosedWithin(probe, 300)) pauses++;
            if (probe != INVALID_SOCKET) closesocket(probe);
        }
        std::printf("[Client] strangers: %d of %zu connections closed at their first message out of turn; "
                    "the address waited %d time(s)\n", closedAtOnce, junk.size(), pauses);
        expect(closedAtOnce == static_cast<int>(junk.size()), "a message out of turn before the proof ends the connection");
        expect(pauses >= 1, "an address with five failed handshakes waits");
        // A flood in one connection: one line in the log, not one per message
        expect(waitUntilAdmitted(all), "let in again after the pause");
        counts = report(all);
        const long before = atol(counts["logBytes"].c_str());
        SOCKET s = RawConnect(host, port);
        std::vector<uint8_t> flood;
        for (int i = 0; i < 2000; i++) {
            const auto one = Plain(static_cast<exdp::MessageType>(0x77), { 9 });
            flood.insert(flood.end(), one.begin(), one.end());
        }
        SendAll(s, flood);
        ClosedWithin(s, 1500);
        closesocket(s);
        Pause(all, 800);
        counts = report(all);
        const long grew = atol(counts["logBytes"].c_str()) - before;
        std::printf("[Client] 2,000 messages out of turn in one connection: the Mac's log grew by %ld bytes\n", grew);
        expect(grew < 4096, "a flood of messages out of turn does not flood the Mac's log");
    }

    // 6. A goodbye in A's name, without A's key: nothing is removed
    Step("forged goodbye");
    {
        expect(waitUntilAdmitted(all), "let in for the forged goodbye");
        PairingManager pmForger(Env("EXDP_PC_D_DIR"));
        pmForger.initialize();
        PairedMac forged = aRecord;
        forged.key.assign(32, 0x42);
        pmForger.savePairing(forged);
        StreamReceiver goodbye;
        goodbye.setPairingManager(&pmForger);
        goodbye.setTargetMac(aRecord.macId, aRecord.serviceName);
        goodbye.setReceiverName("PC A");
        goodbye.setUdpPort(19882);
        goodbye.setGoodbyeOnly(true);
        goodbye.connect(host, port);
        WaitFor(all, 8000, [&] { return goodbye.goodbyeResult() != StreamReceiver::Goodbye::Pending; });
        goodbye.disconnect();
        counts = report(all);
        std::printf("[Client] a goodbye in A's name with the wrong key: %s; the Mac's list: %s\n",
                    goodbye.goodbyeResult() == StreamReceiver::Goodbye::Removed ? "REMOVED" : "nothing removed",
                    counts["paired"].c_str());
        expect(goodbye.goodbyeResult() != StreamReceiver::Goodbye::Removed && Contains(counts["paired"], "PC A"),
               "a goodbye without the key removes nothing");
    }

    // 7. PC C pairs; then someone in the middle changes its connections
    Step("C pairs");
    expect(waitUntilAdmitted(all), "let in for C");
    expect(OpenPairing(openFile), "pairing opens");
    c.rx.connect(host, port);
    const bool cPaired = pairWithCode(c, all);
    expect(cPaired, "PC C pairs (and waits: A shows the display)");
    const PairedMac cRecord = cPaired ? c.pm.pairedMacs().front() : PairedMac{};
    c.rx.disconnect();
    {
        Relay mitm;
        mitm.port = 19897;
        mitm.macHost = host;
        mitm.macPort = port;
        expect(mitm.start(), "the relay listens again");

        // a) "can wait" cleared in HELLO: the proof fails, no session
        Step("relay: HELLO changed");
        expect(waitUntilAdmitted(all), "let in for C (a)");
        mitm.tamper.store(Relay::Tamper::HelloFeature);
        mitm.done.store(false);
        c.rx.connect("127.0.0.1", mitm.port);
        const bool sessionA = WaitFor(all, 5000, [&] { return c.rx.isSecure(); });
        c.rx.disconnect();
        const bool keptA = !c.pm.pairedMacs().empty() && c.pm.pairedMacs().front().key == cRecord.key;
        std::printf("[Client] HELLO's feature bits changed on the way: %s; C's pairing %s\n",
                    sessionA ? "SESSION" : "no session", keptA ? "kept" : "CHANGED");
        expect(mitm.done.load() && !sessionA && keptA, "a changed HELLO gives no session and deletes nothing");

        // b) PAIR_ACCEPT's "newly paired" flipped: C keeps the key it proved
        Step("relay: PAIR_ACCEPT changed");
        expect(waitUntilAdmitted(all), "let in for C (b)");
        mitm.tamper.store(Relay::Tamper::AcceptFlag);
        mitm.done.store(false);
        c.rx.connect("127.0.0.1", mitm.port);
        const bool sessionB = WaitFor(all, 8000, [&] { return c.rx.isSecure(); });
        c.rx.disconnect();
        const bool keptB = !c.pm.pairedMacs().empty() && c.pm.pairedMacs().front().key == cRecord.key;
        c.rx.connect(host, port);
        uint32_t request = 0;
        const bool direct = WaitFor(all, 8000, [&] { return c.rx.isSecure() || c.rx.takeCodeRequest(request); }) &&
                            c.rx.isSecure();
        c.rx.disconnect();
        std::printf("[Client] PAIR_ACCEPT's flag flipped on the way: %s, C's key %s; then directly: %s\n",
                    sessionB ? "session" : "NO session", keptB ? "kept" : "REPLACED",
                    direct ? "connected without a code" : "NOT connected");
        expect(mitm.done.load() && keptB && direct, "PAIR_ACCEPT's unproven flag cannot replace a working key");

        // c) one bit of an encrypted message: the Mac drops the connection
        Step("relay: an encrypted message changed");
        expect(waitUntilAdmitted(all), "let in for C (c)");
        mitm.tamper.store(Relay::Tamper::SealedBit);
        mitm.done.store(false);
        const uint32_t baseC = c.rx.connectionCount();   // counts every connection, never reset
        c.rx.connect("127.0.0.1", mitm.port);
        WaitFor(all, 8000, [&] { return mitm.done.load(); });
        const bool backC = WaitFor(all, 10000, [&] {
            return mitm.done.load() && c.rx.isSecure() && c.rx.connectionCount() >= baseC + 2;
        });
        c.rx.disconnect();

        // d) a plaintext click after the proof: the Mac drops the connection
        Step("relay: plaintext after the proof");
        expect(waitUntilAdmitted(all), "let in for C (d)");
        const int inputBefore = Count(report(all), "inputDelivered");
        mitm.tamper.store(Relay::Tamper::InjectPlain);
        mitm.done.store(false);
        const uint32_t baseD = c.rx.connectionCount();
        c.rx.connect("127.0.0.1", mitm.port);
        WaitFor(all, 8000, [&] { return mitm.done.load(); });
        const bool backD = WaitFor(all, 10000, [&] {
            return mitm.done.load() && c.rx.isSecure() && c.rx.connectionCount() >= baseD + 2;
        });
        Pause(all, 500);
        counts = report(all);
        std::printf("[Client] an encrypted message changed: C %s; a plaintext click after the proof: C %s, "
                    "input %d (before %d)\n", backC ? "dropped, then back" : "NOT dropped and back",
                    backD ? "dropped, then back" : "NOT dropped and back", Count(counts, "inputDelivered"), inputBefore);
        expect(backC, "a changed encrypted message ends the connection (the PC comes back)");
        expect(backD && Count(counts, "inputDelivered") == inputBefore, "a plaintext click after the proof ends the connection");
        expect(Contains(counts["security"], "failed authentication") &&
               Contains(counts["security"], "unencrypted message after its proof"),
               "the Mac's security record has both");

        // 8. Forgotten on the Mac while C is connected; then its old key
        Step("forget C");
        expect(mac.command(all, "forget PC C"), "the Mac's user forgets C");
        const bool cTold = WaitFor(all, 3000, [&] { return c.rx.removedByMac(); });
        c.rx.disconnect();
        mitm.close();
        expect(cTold, "C is told it was forgotten");
    }
    Step("C's old key");
    {
        expect(waitUntilAdmitted(all), "let in for C's old key");
        TestPc stale("PC C", Env("EXDP_PC_C_DIR"), 19880);
        stale.pm.savePairing(cRecord);   // the key C had (a copy, or C was off when it was forgotten)
        const int requestsBefore = Count(report(all), "requests");
        stale.rx.setTargetMac(cRecord.macId, cRecord.serviceName);
        stale.rx.connect(host, port);
        const bool closedOut = WaitFor({ &a, &stale }, 6000, [&] { return stale.rx.pairingClosed(); });
        counts = report({ &a, &stale });
        StreamReceiver::PairAgainRequest question;
        std::printf("[Client] C with its old key: %s, %s; requests on the Mac %d (before %d); its record %s\n",
                    stale.rx.isSecure() ? "SESSION" : "no session", closedOut ? "told 'pairing closed'" : "not told",
                    Count(counts, "requests"), requestsBefore, stale.pm.pairedMacs().empty() ? "GONE" : "kept");
        expect(!stale.rx.isSecure() && closedOut && Count(counts, "requests") == requestsBefore,
               "a forgotten PC's old key gets nothing, and no request appears");
        expect(!stale.pm.pairedMacs().empty(), "the Mac's 'pairing closed' deletes nothing on the PC");
        // Pairing opened: its old key is worth nothing; it is a new PC (asked first, then a code)
        expect(OpenPairing(openFile), "pairing opens again");
        stale.rx.retryPairing();
        const bool asked = WaitFor({ &a, &stale }, 8000, [&] { return stale.rx.pairAgainPending(question); });
        std::printf("[Client] then, pairing open: %s\n", asked ? "asked first (the Mac does not know this key)" : "NOT asked");
        expect(asked && !stale.rx.isSecure(), "with pairing open, the old key still gets no session");
        stale.rx.disconnect();
    }

    // 9. A pretend Mac says things before any proof: nothing is deleted
    Step("pretend Mac");
    {
        FakeMac fake;
        fake.port = 19899;
        expect(fake.start(), "the pretend Mac listens");
        TestPc e("PC E", Env("EXDP_PC_E_DIR"), 19883);
        e.pm.savePairing(aRecord);
        const std::vector<PairedMac> before = e.pm.pairedMacs();
        exdp::MacId macId{};
        exdp::MacIdFromHex(aRecord.macId, macId);
        exdp::KeyExchangePayload kx{};
        kx.mode = 1;
        kx.reserved[0] = exdp::KX_FLAG_EXTENSIONS;
        kx.publicKey[0] = 0x04;
        for (size_t i = 1; i < sizeof(kx.publicKey); i++) kx.publicKey[i] = static_cast<uint8_t>(random());
        exdp::MacIdentity claimed;
        claimed.hasId = true;
        claimed.id = macId;
        claimed.name = aRecord.name;
        std::vector<uint8_t> kxBytes(reinterpret_cast<uint8_t*>(&kx), reinterpret_cast<uint8_t*>(&kx) + sizeof(kx));
        const auto ext = exdp::EncodeKeyExchangeExtension(claimed);
        kxBytes.insert(kxBytes.end(), ext.begin(), ext.end());
        std::vector<uint8_t> display(sizeof(exdp::DisplayStatePayload), 0);
        display[0] = 2;
        struct Say {
            const char* what;
            std::vector<std::vector<uint8_t>> messages;
        };
        std::vector<Say> says = {
            { "FORGOTTEN, PERMISSIONS, DISPLAY_STATE, ACCESS in plaintext",
              { Plain(exdp::MessageType::Forgotten, {}), Plain(exdp::MessageType::Permissions, std::vector<uint8_t>(8, 0)),
                Plain(exdp::MessageType::DisplayState, display), Plain(exdp::MessageType::Access, { 2, 0, 0, 0 }) } },
            { "KEY_EXCHANGE as that Mac, with a key that is no key", { Plain(exdp::MessageType::KeyExchange, kxBytes) } },
        };
        for (uint8_t reason = 0; reason <= 7; reason++) {
            says.push_back({ "PAIR_REJECT", { Plain(exdp::MessageType::PairReject, { reason, 0, 0, 0 }) } });
        }
        int intact = 0;
        for (size_t i = 0; i < says.size(); i++) {
            fake.say(says[i].messages);
            const int servedBefore = fake.served.load();
            e.rx.setTargetMac(aRecord.macId, aRecord.serviceName);
            e.rx.connect("127.0.0.1", fake.port);
            WaitFor({ &a, &e }, 5000, [&] { return fake.served.load() > servedBefore; });
            e.rx.disconnect();
            const std::vector<PairedMac> now = e.pm.pairedMacs();
            const bool same = now.size() == before.size() && !now.empty() && now.front().key == before.front().key &&
                              now.front().macId == before.front().macId;
            if (same) intact++;
            else std::printf("  FAIL: after %s%s the record changed\n", says[i].what,
                             i >= 2 ? (" " + std::to_string(i - 2)).c_str() : "");
            expect(!e.rx.isSecure(), "no session with a pretend Mac");
        }
        fake.close();
        std::printf("[Client] a pretend Mac said %zu things before any proof (FORGOTTEN in plaintext, every "
                    "refusal, a key that is no key): the PC's record intact after %d\n", says.size(), intact);
        expect(intact == static_cast<int>(says.size()), "nothing an unproven Mac says deletes anything");
    }

    // 10. Made-up video packets at A's port: dropped, the picture goes on
    Step("forged video");
    {
        const uint64_t rejectedBefore = a.rx.getStats().packetsRejected;
        const size_t framesBefore = a.frames();
        SOCKET u = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        sockaddr_in to{};
        to.sin_family = AF_INET;
        to.sin_port = htons(a.rx.boundUdpPort());
        inet_pton(AF_INET, "127.0.0.1", &to.sin_addr);
        int sent = 0;
        for (int i = 0; i < 600; i++) {
            std::vector<uint8_t> packet(exdp::HEADER_SIZE + 8 + 120);
            for (uint8_t& b : packet) b = static_cast<uint8_t>(random());
            if (i % 2 == 0) {
                // Looks like the Mac's: magic, version, VIDEO_FRAGMENT, encrypted, a counter
                exdp::ProtocolHeader h;
                h.type = static_cast<uint8_t>(exdp::MessageType::VideoFragment);
                h.flags = exdp::FLAG_ENCRYPTED;
                h.sequence = static_cast<uint32_t>(i);
                h.payloadLength = static_cast<uint32_t>(packet.size() - exdp::HEADER_SIZE);
                std::memcpy(packet.data(), &h, exdp::HEADER_SIZE);
            }
            if (sendto(u, reinterpret_cast<const char*>(packet.data()), static_cast<int>(packet.size()), 0,
                       reinterpret_cast<sockaddr*>(&to), sizeof(to)) > 0) {
                sent++;
            }
            if (i % 50 == 49) Pause(all, 20);
        }
        closesocket(u);
        Pause(all, 1000);
        const uint64_t rejected = a.rx.getStats().packetsRejected - rejectedBefore;
        std::printf("[Client] %d made-up video packets sent to A: %llu rejected, %zu frames meanwhile\n", sent,
                    static_cast<unsigned long long>(rejected), a.frames() - framesBefore);
        expect(rejected >= static_cast<uint64_t>(sent) * 9 / 10, "made-up video packets are rejected");
        expect(a.frames() > framesBefore + 30, "the picture goes on");
    }

    // A was never interrupted
    const int64_t endUs = PipelineClock::NowUs();
    int64_t gapEndUs = 0;
    const int64_t gapUs = a.longestGapUs(watchFromUs, endUs, &gapEndUs);
    std::printf("[Client] A's longest gap from the replay to the end: %.0f ms (at %s)\n", Ms(gapUs), WallTime(gapEndUs).c_str());
    expect(gapUs <= 100'000, "no attack interrupted the PC that shows the display");

    // 11. The security records
    Step("security records");
    counts = report(all);
    const std::string& macEvents = counts["security"];
    const char* macWanted[] = { "Pairing open until the first PC pairs", "Paired: ‘PC A’", "Pairing closed: ‘PC A’ is paired",
                                "Pairing opened for", "Paired: ‘PC C’", "Refused: a connection from 127.0.0.1",
                                "failed 5 times in a minute and waits", "did not prove its key",
                                "Forgotten on the Mac: ‘PC C’", "Refused: an unknown PC (‘PC C’",
                                "Connected: ‘PC A’" };
    int macHas = 0;
    for (const char* w : macWanted) {
        if (Contains(macEvents, w)) macHas++;
        else std::printf("  FAIL: the Mac's security record has no '%s'\n", w);
    }
    std::string pcEvents;
    {
        std::ifstream file(pcSecurityLog);
        pcEvents.assign(std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>());
    }
    const char* pcWanted[] = { "Paired with ‘Loopback Mac’", "Connected to ‘Loopback Mac’",
                               "sent PAIR_ACCEPT with a changed flag", "Forgotten: the Mac",
                               "Refused: the Mac at 127.0.0.1 sent message type 151 before proving who it is",
                               "says it does not know this PC's key", "Not used: the Mac at 127.0.0.1",
                               "Pairing turned down: the Mac at 127.0.0.1 says" };
    int pcHas = 0;
    for (const char* w : pcWanted) {
        if (Contains(pcEvents, w)) pcHas++;
        else std::printf("  FAIL: the PC's security record has no '%s'\n", w);
    }
    std::printf("[Client] security records: the Mac %d of %zu events, the PC %d of %zu\n", macHas,
                sizeof(macWanted) / sizeof(macWanted[0]), pcHas, sizeof(pcWanted) / sizeof(pcWanted[0]));
    expect(macHas == static_cast<int>(sizeof(macWanted) / sizeof(macWanted[0])) &&
               pcHas == static_cast<int>(sizeof(pcWanted) / sizeof(pcWanted[0])),
           "both security records name what happened");

    // What must never be in a log: run-loopback.sh looks for these in every log
    {
        std::ofstream secrets(Env("EXDP_SECRETS_FILE_WIN"));
        secrets << canary << "\n";
        for (const std::string& code : codes) if (code.size() == 6) secrets << code << "\n";
        secrets << Hex(aRecord.key) << "\n" << Base64(aRecord.key) << "\n";
        if (!cRecord.key.empty()) secrets << Hex(cRecord.key) << "\n" << Base64(cRecord.key) << "\n";
    }
    a.rx.disconnect();
    c.rx.disconnect();
    SecurityLog::Shutdown();
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

// ── A screen for each PC (SCREENS.md S2) ───────────────────────────────────

void Move(TestPc& pc, int count) {
    for (int i = 0; i < count; i++) {
        exdp::InputEventPayload event{};
        event.eventType = static_cast<uint8_t>(exdp::InputEventType::MouseMove);
        event.x = event.y = 0.5f;
        pc.rx.sendInputEvent(event);
    }
}

/// S2 (run-loopback.sh, s2-screens, a Mac with up to 4 screens): three PCs,
/// each a screen of its own at its size; only A's input counts; C, a PC
/// before S2 behind a bad link, disturbs nobody; A drops and comes back to its
/// kept screen, the mouse and keyboard kept for it (S3); A leaves for good:
/// they go to B
int RunScreens(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    StartWatchdog();
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    a.rx.setScreenSize(1280, 720, 100);
    b.rx.setScreenSize(1920, 1200, 125);   // its logical size: 1536 × 960, Retina, streamed at 1920 × 1200 (R12)
    c.rx.setOwnScreen(false);              // as a PC before S2: no feature bit, no size
    c.rx.simulateLoss(20, 1);              // and a bad link: a fifth of its packets lost
    std::vector<TestPc*> all = { &a, &b, &c };

    Step("pairing three PCs");
    a.rx.connect(host, port);   // a fresh Mac: pairing is open until the first PC pairs
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    expect(OpenPairing(openFile), "pairing opened for B");
    b.rx.connect(host, port);
    expect(PairWithCode(b, codeFile, { &a, &b }), "PC B pairs");
    expect(OpenPairing(openFile), "pairing opened for C");
    c.rx.connect(host, port);
    expect(PairWithCode(c, codeFile, all), "PC C pairs");

    Step("three screens");
    expect(WaitFor(all, 15000, [&] { return a.frames() > 60 && b.frames() > 60 && c.frames() > 10; }),
           "all three PCs show their screens (frames " + std::to_string(a.frames()) + " / " + std::to_string(b.frames()) +
           " / " + std::to_string(c.frames()) + ")");
    expect(a.sized(1280, 720), "PC A's screen has its size, 1280x720 (got " + a.sizeText() + ")");
    expect(b.sized(1920, 1200), "PC B's screen (its logical size, 1536x960, as Retina) streams at its pixels, 1920x1200 (got "
                                + b.sizeText() + ")");
    expect(c.sized(1280, 720), "PC C (no size said) gets the Mac's size, 1280x720 (got " + c.sizeText() + ")");
    expect(WaitFor(all, 3000, [&] { return a.rx.controllingPc().empty() && b.rx.controllingPc() == "PC A"; }),
           "A has the mouse and keyboard; B is told it watches 'PC A' (B hears '" + b.rx.controllingPc() + "')");
    expect(WaitFor(all, 3000, [&] { const auto r = c.rx.rights(); return r.known && !r.control; }),
           "C, before S2, hears 'view only' while A controls the Mac");
    std::printf("[Client] three screens: A %s, B %s, C %s; B watches '%s'\n", a.sizeText().c_str(), b.sizeText().c_str(),
                c.sizeText().c_str(), b.rx.controllingPc().c_str());

    Step("input");
    Move(a, 5);
    Move(b, 7);
    Move(c, 3);
    Pause(all, 1000);
    auto report = mac.report(all);
    expect(report["inputBy"] == "PC A:5", "only A's input reaches the Mac (inputBy '" + report["inputBy"] + "')");
    expect(Count(report, "inputDropped") == 10, "B's 7 and C's 3 are dropped and counted (" + report["inputDropped"] + ")");

    Step("C's bad link");
    int64_t from = PipelineClock::NowUs();
    Pause(all, 4000);
    int64_t to = PipelineClock::NowUs();
    const int64_t gapA = a.longestGapUs(from, to), gapB = b.longestGapUs(from, to);
    std::printf("[Client] 4 s with C losing a fifth of its packets: longest gap A %.0f ms, B %.0f ms; C got %zu frames\n",
                Ms(gapA), Ms(gapB), c.framesBetween(from, to));
    expect(gapA < 100'000 && gapB < 100'000, "C's bad link causes no gap over 100 ms for A or B");
    expect(c.framesBetween(from, to) > 0, "C still gets frames");

    Step("A drops");
    from = PipelineClock::NowUs();
    a.rx.disconnect(false);   // no goodbye: its PC slept, the network dropped
    expect(WaitFor({ &b, &c }, 3000, [&] {
               return b.rx.control().state == StreamReceiver::Control::Away && b.rx.controllingPc() == "PC A"; }),
           "S3: the mouse and keyboard are kept for A while it reconnects (B hears 'PC A' away)");
    Pause({ &b, &c }, 1000);
    report = mac.report({ &b, &c });
    expect(report["kept"] == "PC A", "A's screen is kept for it (kept '" + report["kept"] + "')");
    expect(Contains(report["screens"], "PC A@1280x720"), "A's screen stays while it is kept (" + report["screens"] + ")");

    Step("A is back");
    const size_t framesBefore = a.frames();
    a.rx.connect(host, port);
    expect(WaitFor(all, 8000, [&] { return a.frames() > framesBefore + 30; }), "A shows its screen again, no code");
    expect(WaitFor(all, 3000, [&] {
               return a.rx.control().state == StreamReceiver::Control::Here && a.rx.controllingPc().empty() &&
                      b.rx.controllingPc() == "PC A"; }),
           "A has the mouse and keyboard again; B watches 'PC A' (B hears '" + b.rx.controllingPc() + "')");
    to = PipelineClock::NowUs();
    expect(b.longestGapUs(from, to) < 100'000, "no gap over 100 ms for B while A dropped and came back ("
           + std::to_string(int(Ms(b.longestGapUs(from, to)))) + " ms)");
    report = mac.report(all);
    expect(report["kept"].empty() && report["showing"] == "PC A;PC B;PC C",
           "all three show again (showing '" + report["showing"] + "', kept '" + report["kept"] + "')");

    Step("A leaves");
    from = PipelineClock::NowUs();
    a.rx.disconnect();   // goodbye: its user ended the session
    Pause({ &b, &c }, 2000);
    to = PipelineClock::NowUs();
    report = mac.report({ &b, &c });
    expect(report["showing"] == "PC B;PC C" && !Contains(report["screens"], "PC A"),
           "A's screen is gone at once (showing '" + report["showing"] + "', screens '" + report["screens"] + "')");
    const int64_t bGapUs = b.longestGapUs(from, to);
    std::printf("[Client] A left: B's longest gap %.0f ms\n", Ms(bGapUs));
    expect(bGapUs < 100'000, "no gap over 100 ms for B when A left");
    expect(WaitFor({ &b, &c }, 3000, [&] { return b.rx.control().state == StreamReceiver::Control::Here; }),
           "A left for good: B has the mouse and keyboard");
    Move(b, 3);
    Pause({ &b, &c }, 500);
    report = mac.report({ &b, &c });
    expect(report["inputBy"] == "PC A:5;PC B:3", "B's input reaches the Mac now (inputBy '" + report["inputBy"] + "')");

    b.rx.disconnect();
    c.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

/// S2 (run-loopback.sh, s2-full, a Mac with up to 2 screens): A and B show;
/// C waits ("full"), D before S2 waits ("in use by A, B") and its Enter does
/// nothing; A leaves: the first one waiting, C, gets a screen
int RunScreensFull(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    StartWatchdog();
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    TestPc d("PC D", Env("EXDP_PC_D_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 4));
    for (TestPc* pc : { &a, &b, &c }) pc->rx.setScreenSize(1280, 720, 100);
    d.rx.setOwnScreen(false);   // as a PC before S2
    std::vector<TestPc*> all = { &a, &b, &c, &d };

    Step("pairing four PCs");
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    expect(OpenPairing(openFile), "pairing opened for B");
    b.rx.connect(host, port);
    expect(PairWithCode(b, codeFile, { &a, &b }), "PC B pairs");
    expect(WaitFor(all, 10000, [&] { return a.frames() > 30 && b.frames() > 30; }), "A and B show their screens");
    expect(OpenPairing(openFile), "pairing opened for C");
    c.rx.connect(host, port);
    expect(PairWithCode(c, codeFile, { &a, &b, &c }), "PC C pairs while the Mac is full");
    expect(OpenPairing(openFile), "pairing opened for D");
    d.rx.connect(host, port);
    expect(PairWithCode(d, codeFile, all), "PC D (before S2) pairs while the Mac is full");

    Step("full");
    expect(WaitFor(all, 3000, [&] { return c.told(StreamReceiver::DisplayWhere::Full, "PC A, PC B"); }),
           "C is told the Mac is full, its screens on 'PC A, PC B' ('" + c.rx.displayElsewhere().otherPc + "')");
    expect(WaitFor(all, 3000, [&] { return d.told(StreamReceiver::DisplayWhere::InUse, "PC A, PC B"); }),
           "D, before S2, is told 'in use by PC A, PC B' ('" + d.rx.displayElsewhere().otherPc + "')");
    expect(!c.rx.takeDisplay(), "Enter does nothing on C: a screen comes by itself");
    expect(d.rx.takeDisplay(), "D sends TAKE_DISPLAY (its user pressed Enter)");
    const int64_t from = PipelineClock::NowUs();
    Pause(all, 1500);
    expect(c.frames() == 0 && d.frames() == 0, "neither C nor D shows anything while the Mac is full");
    expect(d.told(StreamReceiver::DisplayWhere::InUse, "PC A, PC B"), "D still waits: Enter moves nobody's screen");
    expect(a.longestGapUs(from, PipelineClock::NowUs()) < 100'000, "A is not interrupted by D's Enter");

    Step("A leaves: C gets a screen");
    a.rx.disconnect();
    expect(WaitFor({ &b, &c, &d }, 6000, [&] { return c.frames() > 30; }), "C shows a screen of its own once A left");
    expect(WaitFor({ &b, &c, &d }, 3000, [&] { return c.rx.controllingPc() == "PC B" && b.rx.controllingPc().empty(); }),
           "B has the mouse and keyboard, C watches 'PC B' ('" + c.rx.controllingPc() + "')");
    expect(WaitFor({ &b, &c, &d }, 3000, [&] { return d.told(StreamReceiver::DisplayWhere::InUse, "PC B, PC C"); }),
           "D still waits: in use by 'PC B, PC C' ('" + d.rx.displayElsewhere().otherPc + "')");
    expect(d.frames() == 0, "D shows nothing");
    auto report = mac.report({ &b, &c, &d });
    expect(report["showing"] == "PC B;PC C", "the Mac shows B's and C's screens ('" + report["showing"] + "')");
    std::printf("[Client] full: C waited and got A's place; D, before S2, waits; showing %s\n", report["showing"].c_str());

    b.rx.disconnect();
    c.rx.disconnect();
    d.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

// ── One PC controls, the others watch (SCREENS.md S3) ──────────────────────

bool Controls(TestPc& pc, StreamReceiver::Control state, const std::string& other = {}) {
    const StreamReceiver::ControlInfo info = pc.rx.control();
    return info.state == state && info.otherPc == other;
}

std::string ControlText(TestPc& pc) {
    static const char* names[] = { "unknown", "here", "other", "asking", "refused", "away", "nobody" };
    const StreamReceiver::ControlInfo info = pc.rx.control();
    return std::string(names[static_cast<int>(info.state)]) + (info.otherPc.empty() ? "" : " '" + info.otherPc + "'");
}

/// S3 (run-loopback.sh, s3-control, a Mac with up to 4 screens, control free
/// after 3 s without input, screens kept 20 s): A and B take control at once
/// with F9, C asks the Mac's user first. Only the PC in control has its input
/// and clipboard taken; F9 moves control within 50 ms; Give back; the Mac's
/// user keeps it, then gives it; free after a pause; kept for a PC that drops
/// (away) and taken at once then; a PC that leaves passes it on; view only
/// refused. No PC's frames show a gap over 100 ms while control moves.
int RunControl(const std::string& host, uint16_t port, const std::string& codeFile) {
    using Control = StreamReceiver::Control;
    int failures = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    StartWatchdog();
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    for (TestPc* pc : { &a, &b, &c }) pc->rx.setScreenSize(1280, 720, 100);
    std::vector<TestPc*> all = { &a, &b, &c };

    Step("pairing three PCs");
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    expect(OpenPairing(openFile), "pairing opened for B");
    b.rx.connect(host, port);
    expect(PairWithCode(b, codeFile, { &a, &b }), "PC B pairs");
    expect(OpenPairing(openFile), "pairing opened for C");
    c.rx.connect(host, port);
    expect(PairWithCode(c, codeFile, all), "PC C pairs");
    expect(WaitFor(all, 15000, [&] { return a.frames() > 60 && b.frames() > 60 && c.frames() > 60; }),
           "all three show their screens");
    expect(mac.command(all, "rights PC C|askControl=1"), "C set to 'F9 asks me first'");

    Step("A controls, B and C watch");
    expect(WaitFor(all, 3000, [&] {
               return Controls(a, Control::Here) && Controls(b, Control::Other, "PC A") && Controls(c, Control::Other, "PC A"); }),
           "A has the mouse and keyboard; B and C watch 'PC A' (A " + ControlText(a) + ", B " + ControlText(b) +
           ", C " + ControlText(c) + ")");
    Move(a, 5);
    Move(b, 7);
    Move(c, 3);
    a.rx.sendClipboardData("from A");
    b.rx.sendClipboardData("from B");
    Pause(all, 1000);
    auto report = mac.report(all);
    expect(report["inputBy"] == "PC A:5", "only A's input is taken (inputBy '" + report["inputBy"] + "')");
    expect(Count(report, "inputDropped") == 10, "B's 7 and C's 3 are dropped and counted (" + report["inputDropped"] + ")");
    expect(Count(report, "clipboardDelivered") == 1 && Count(report, "clipboardDropped") == 1,
           "only A's clipboard is taken, B's is dropped (" + report["clipboardDelivered"] + " / " + report["clipboardDropped"] + ")");
    expect(report["controller"] == "PC A", "the Mac: 'PC A' has control ('" + report["controller"] + "')");

    const int64_t sectionUs = PipelineClock::NowUs();
    Step("F9 on B: at once");
    int64_t t0 = PipelineClock::NowUs();
    expect(b.rx.requestControl(), "B sends CONTROL_REQUEST");
    expect(WaitFor(all, 2000, [&] {
               return Controls(b, Control::Here) && Controls(a, Control::Other, "PC B") && Controls(c, Control::Other, "PC B"); }),
           "B has them; A and C watch 'PC B' (A " + ControlText(a) + ", C " + ControlText(c) + ")");
    const int64_t moveUs = PipelineClock::NowUs() - t0;
    std::printf("[Client] F9 on B: control moved in %.0f ms\n", Ms(moveUs));
    expect(moveUs < 50'000, "control moved within 50 ms (" + std::to_string(int(Ms(moveUs))) + " ms)");
    Move(a, 2);
    Move(b, 4);
    Pause(all, 500);
    report = mac.report(all);
    expect(report["inputBy"] == "PC A:5;PC B:4", "B's input is taken now, A's dropped (inputBy '" + report["inputBy"] + "')");
    expect(report["controlMoves"] == "PC A;PC B", "the engine was told: A, then B (" + report["controlMoves"] + ")");
    expect(report["controlNotice"] == "PC A>PC B giveback", "the Mac's notice offers Give back to A ('" + report["controlNotice"] + "')");
    expect(Contains(report["security"], "Mouse and keyboard moved to ‘PC B’ from ‘PC A’ (F9 on that PC)"),
           "the Mac's security record has the move");

    Step("Give back on the Mac");
    expect(mac.command(all, "giveback"), "Give back clicked");
    expect(WaitFor(all, 2000, [&] { return Controls(a, Control::Here) && Controls(b, Control::Other, "PC A"); }),
           "A has them again (A " + ControlText(a) + ", B " + ControlText(b) + ")");

    Step("F9 on C, which asks first: the Mac's user keeps them with A");
    Move(a, 1);   // A uses them: control is not free
    expect(c.rx.requestControl(), "C sends CONTROL_REQUEST");
    expect(WaitFor(all, 2000, [&] { return Controls(c, Control::Asking, "PC A"); }),
           "C is told the Mac's user decides (C " + ControlText(c) + ")");
    report = mac.report(all);
    expect(report["question"] == "PC C" && report["questionKind"] == "control",
           "the Mac asks: may 'PC C' have the mouse and keyboard ('" + report["question"] + "', " + report["questionKind"] + ")");
    expect(mac.command(all, "keepcontrol"), "Keep them clicked");
    expect(WaitFor(all, 2000, [&] { return Controls(c, Control::Refused, "PC A"); }),
           "C hears they stay with 'PC A' (C " + ControlText(c) + ")");
    expect(Controls(a, Control::Here), "A still has them");

    Step("F9 on C again: the Mac's user gives them");
    Move(a, 1);
    expect(c.rx.requestControl(), "C asks again");
    expect(WaitFor(all, 2000, [&] { return Controls(c, Control::Asking, "PC A"); }), "C is asked about again");
    expect(mac.command(all, "givecontrol"), "Give them clicked");
    expect(WaitFor(all, 2000, [&] {
               return Controls(c, Control::Here) && Controls(a, Control::Other, "PC C") && Controls(b, Control::Other, "PC C"); }),
           "C has them; A and B watch 'PC C' (C " + ControlText(c) + ")");

    Step("free after a pause: F9 on A, which asks first now, takes them without a question");
    expect(mac.command(all, "rights PC A|askControl=1"), "A set to 'F9 asks me first'");
    Pause(all, 3500);   // C sends nothing for 3.5 s: free after 3 s
    expect(a.rx.requestControl(), "A sends CONTROL_REQUEST");
    expect(WaitFor(all, 2000, [&] { return Controls(a, Control::Here); }),
           "A takes them without a question: C had not used them for 3 s (A " + ControlText(a) + ")");
    report = mac.report(all);
    expect(report["question"].empty(), "no question on the Mac ('" + report["question"] + "')");

    Step("A drops: control is kept for it");
    const int64_t aDropUs = PipelineClock::NowUs();
    a.rx.disconnect(false);   // no goodbye: its PC slept
    expect(WaitFor({ &b, &c }, 3000, [&] { return Controls(b, Control::Away, "PC A") && Controls(c, Control::Away, "PC A"); }),
           "B and C hear 'PC A' lost its connection (B " + ControlText(b) + ")");
    Move(b, 2);
    Pause({ &b, &c }, 300);
    report = mac.report({ &b, &c });
    expect(report["controller"] == "PC A (away)", "the Mac keeps them for A ('" + report["controller"] + "')");
    expect(report["inputBy"] == "PC A:7;PC B:4", "nobody's input is taken while A is away (inputBy '" + report["inputBy"] + "')");

    Step("A is back: it has them again");
    size_t framesBefore = a.frames();
    a.rx.connect(host, port);
    expect(WaitFor(all, 8000, [&] { return a.frames() > framesBefore + 30 && Controls(a, Control::Here) &&
                                           Controls(b, Control::Other, "PC A"); }),
           "A shows its screen and has the mouse and keyboard again (A " + ControlText(a) + ")");

    Step("A drops again: F9 on C, which asks first, takes them at once");
    a.rx.disconnect(false);
    expect(WaitFor({ &b, &c }, 3000, [&] { return Controls(c, Control::Away, "PC A"); }), "C hears A is away");
    t0 = PipelineClock::NowUs();
    expect(c.rx.requestControl(), "C sends CONTROL_REQUEST");
    expect(WaitFor({ &b, &c }, 2000, [&] { return Controls(c, Control::Here) && Controls(b, Control::Other, "PC C"); }),
           "C has them at once: A had lost its connection (C " + ControlText(c) + ")");
    std::printf("[Client] F9 on C while A was away: control moved in %.0f ms\n", Ms(PipelineClock::NowUs() - t0));
    report = mac.report({ &b, &c });
    expect(report["question"].empty(), "no question on the Mac");

    Step("A is back: it watches C");
    framesBefore = a.frames();
    a.rx.connect(host, port);
    expect(WaitFor(all, 8000, [&] { return a.frames() > framesBefore + 30 && Controls(a, Control::Other, "PC C"); }),
           "A shows its screen and watches 'PC C' (A " + ControlText(a) + ")");

    Step("C leaves: the PC that has shown its screen longest, B, gets them");
    const int64_t cLeaveUs = PipelineClock::NowUs();
    c.rx.disconnect();   // goodbye
    expect(WaitFor({ &a, &b }, 3000, [&] { return Controls(b, Control::Here) && Controls(a, Control::Other, "PC B"); }),
           "B has them, A watches 'PC B' (A " + ControlText(a) + ", B " + ControlText(b) + ")");

    Step("view only: B loses them to A, and its F9 changes nothing");
    expect(mac.command({ &a, &b }, "rights PC B|control=0"), "B set to view only");
    expect(WaitFor({ &a, &b }, 2000, [&] { const auto r = b.rx.rights(); return r.known && !r.control; }), "B hears 'view only'");
    expect(WaitFor({ &a, &b }, 2000, [&] { return Controls(a, Control::Here); }),
           "A has them: B may not (A " + ControlText(a) + ")");
    b.rx.requestControl();
    Pause({ &a, &b }, 500);
    expect(Controls(a, Control::Here) && !Controls(b, Control::Here), "A keeps them");
    report = mac.report({ &a, &b });
    expect(Contains(report["security"], "Refused: ‘PC B’ asked for the mouse and keyboard (view only)"),
           "the refusal is in the Mac's security record");

    Step("no gaps while control moved");
    const int64_t endUs = PipelineClock::NowUs();
    const int64_t gapA = a.longestGapUs(sectionUs, aDropUs), gapB = b.longestGapUs(sectionUs, endUs),
                  gapC = c.longestGapUs(sectionUs, cLeaveUs);
    std::printf("[Client] longest gaps while control moved: A %.0f ms, B %.0f ms (also while A dropped twice), C %.0f ms\n",
                Ms(gapA), Ms(gapB), Ms(gapC));
    expect(gapA < 100'000 && gapB < 100'000 && gapC < 100'000, "no PC's frames show a gap over 100 ms");

    a.rx.disconnect();
    b.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

// ── Watching another screen (SCREENS.md S4) ──────────────────────────────────

/// The Mac's number for a screen in this PC's list: a PC's by name, or the Mac's own (0: not listed)
uint32_t ScreenId(TestPc& pc, const std::string& name, bool macScreen = false) {
    for (const StreamReceiver::ScreenChoice& s : pc.rx.screens().screens) {
        if (s.macScreen == macScreen && (macScreen || s.name == name)) return s.id;
    }
    return 0;
}

bool Shows(TestPc& pc, StreamReceiver::Watch state, const std::string& name = {}) {
    const StreamReceiver::WatchInfo w = pc.rx.watch();
    return w.state == state && (name.empty() || w.name == name);
}

std::string WatchText(TestPc& pc) {
    static const char* names[] = { "own", "watching", "refused", "gone", "too slow", "unavailable" };
    const StreamReceiver::WatchInfo w = pc.rx.watch();
    return std::string(names[static_cast<int>(w.state)]) + (w.name.empty() ? "" : " '" + w.name + "'") +
           (w.macScreen ? " (the Mac's)" : "");
}

std::string ListText(TestPc& pc) {
    const StreamReceiver::ScreensInfo list = pc.rx.screens();
    if (!list.known) return "no list";
    std::string text = list.mayWatch ? "may watch" : "may not watch";
    for (const StreamReceiver::ScreenChoice& s : list.screens) {
        text += " #" + std::to_string(s.id) + (s.macScreen ? " Mac " : " ") + s.name + " " + std::to_string(s.width) + "x" +
                std::to_string(s.height) + (s.controls ? " (controls)" : "") +
                (s.watchers ? " (" + std::to_string(s.watchers) + " watch)" : "");
    }
    return text;
}

/// The first frame of the stream that started after `sinceUs` (0: none yet)
int64_t FirstFrameOfNewStream(TestPc& pc, int64_t sinceUs) {
    const int64_t start = pc.startAfter(sinceUs);
    return start ? pc.firstFrameAfter(start) : 0;
}

/// S4 (run-loopback.sh, s4-watch, a Mac with up to 4 screens): four PCs.
/// Without the right a request is refused and recorded; with it, B, C and D
/// watch A's screen (its size, then its frames, A told who watches). For 8 s
/// B and C get every frame A gets, without gaps; D, at 20 % loss, lowers the
/// screen's bitrate at most to half of A's, is told it is too slow and shows
/// its own screen again. B takes control while it watches: its input lands on
/// A's screen; back on its own screen, on its own. C watches the Mac's own
/// screen (made while watched, gone after). A leaves: C's watching ends.
int RunWatch(const std::string& host, uint16_t port, const std::string& codeFile) {
    using Watch = StreamReceiver::Watch;
    using Control = StreamReceiver::Control;
    int failures = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    StartWatchdog();
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    TestPc d("PC D", Env("EXDP_PC_D_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 4));
    a.rx.setScreenSize(1280, 720, 100);
    for (TestPc* pc : { &b, &c, &d }) pc->rx.setScreenSize(960, 540, 100);   // smaller: a switch shows in the size
    d.rx.simulateLoss(20, 1);   // a fifth of D's packets lost
    std::vector<TestPc*> all = { &a, &b, &c, &d };

    Step("pairing four PCs");
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    for (TestPc* pc : { &b, &c, &d }) {
        expect(OpenPairing(openFile), "pairing opened for " + pc->name);
        pc->rx.connect(host, port);
        expect(PairWithCode(*pc, codeFile, all), pc->name + " pairs");
    }
    expect(WaitFor(all, 15000, [&] { return a.frames() > 60 && b.frames() > 60 && c.frames() > 60 && d.frames() > 10; }),
           "all four show their screens");
    expect(a.sized(1280, 720) && b.sized(960, 540), "A 1280x720, B 960x540 (" + a.sizeText() + ", " + b.sizeText() + ")");
    expect(WaitFor(all, 3000, [&] { return Controls(a, Control::Here); }), "A has the mouse and keyboard");

    Step("without the right: B's list says so, and its request is refused");
    expect(WaitFor(all, 3000, [&] { const auto l = b.rx.screens(); return l.known && !l.mayWatch && l.screens.empty(); }),
           "B hears it may not watch other screens (" + ListText(b) + ")");
    expect(b.rx.requestWatch(1), "B asks for the Mac's own screen anyway (#1, as a hostile PC would)");
    expect(WaitFor(all, 2000, [&] { return Shows(b, Watch::Refused); }), "B is refused (" + WatchText(b) + ")");
    Pause(all, 300);
    expect(b.sized(960, 540), "B still shows its own screen (" + b.sizeText() + ")");
    auto report = mac.report(all);
    expect(Contains(report["security"],
                    "Refused: ‘PC B’ asked to watch this Mac's screen (not allowed to watch other screens)"),
           "the refusal is in the Mac's security record");
    expect(report["macScreen"] == "0", "the Mac's own screen is not made (" + report["macScreen"] + ")");

    Step("B, C and D may watch other screens: their lists");
    for (const char* name : { "PC B", "PC C", "PC D" }) {
        expect(mac.command(all, std::string("rights ") + name + "|watch=1"), std::string(name) + " may watch");
    }
    expect(WaitFor(all, 3000, [&] {
               return ScreenId(b, "PC A") && ScreenId(c, "PC A") && ScreenId(d, "PC A") && ScreenId(b, "", true); }),
           "each lists A's screen and the Mac's own (B: " + ListText(b) + ")");
    const StreamReceiver::ScreensInfo bList = b.rx.screens();
    bool aControls = false, listsItself = false, listsMac = false;
    for (const StreamReceiver::ScreenChoice& s : bList.screens) {
        if (s.name == "PC A" && !s.macScreen) aControls = s.controls && s.width == 1280 && s.height == 720;
        if (s.name == "PC B" && !s.macScreen) listsItself = true;
        if (s.macScreen) listsMac = s.id == 1 && s.name == "Loopback Mac";
    }
    expect(bList.screens.size() == 4 && aControls && !listsItself && listsMac,
           "B's list: A (1280x720, has the mouse and keyboard), C, D and the Mac's own, not itself (" + ListText(b) + ")");
    expect(WaitFor(all, 1000, [&] { const auto l = a.rx.screens(); return l.known && !l.mayWatch; }),
           "A, without the right, still lists nothing (" + ListText(a) + ")");

    Step("B, C and D watch A's screen");
    const int64_t watchUs = PipelineClock::NowUs();
    for (TestPc* pc : { &b, &c, &d }) expect(pc->rx.requestWatch(ScreenId(*pc, "PC A")), pc->name + " asks for A's screen");
    expect(WaitFor(all, 3000, [&] {
               return Shows(b, Watch::Watching, "PC A") && Shows(c, Watch::Watching, "PC A") && Shows(d, Watch::Watching, "PC A") &&
                      b.sized(1280, 720) && c.sized(1280, 720) && FirstFrameOfNewStream(b, watchUs) &&
                      FirstFrameOfNewStream(c, watchUs); }),
           "B, C and D show A's screen: its size, then its frames (B " + WatchText(b) + ", " + b.sizeText() + ")");
    std::printf("[Client] B shows A's screen %.0f ms after asking, C %.0f ms\n",
                Ms(FirstFrameOfNewStream(b, watchUs) - watchUs), Ms(FirstFrameOfNewStream(c, watchUs) - watchUs));
    expect(FirstFrameOfNewStream(b, watchUs) - watchUs < 500'000, "B's picture within 500 ms");
    expect(WaitFor(all, 2000, [&] {
               const auto w = a.rx.watchers();
               return w.count == 3 && w.names == std::vector<std::string>{ "PC B", "PC C", "PC D" }; }),
           "A is told: B, C and D watch its screen (" + std::to_string(a.rx.watchers().count) + ")");
    report = mac.report(all);
    expect(report["watchers"] == "PC A<PC B,PC C,PC D", "the Mac's window: A's screen watched by B, C, D ('" + report["watchers"] + "')");
    expect(Contains(report["security"], "‘PC B’ watches ‘PC A’'s screen"), "the Mac's security record has it");

    Step("three watchers: B and C get every frame A gets; D's loss spoils nobody's picture");
    Pause(all, 1000);
    const int64_t steadyFrom = PipelineClock::NowUs();
    const size_t a0 = a.frames(), b0 = b.frames(), c0 = c.frames(), d0 = d.frames();
    Pause(all, 8000);
    const int64_t steadyTo = PipelineClock::NowUs();
    const size_t aN = a.frames() - a0, bN = b.frames() - b0, cN = c.frames() - c0, dN = d.frames() - d0;
    std::printf("[Client] in 8 s: A %zu frames, B %zu, C %zu, D %zu (20 %% loss)\n", aN, bN, cN, dN);
    expect(aN > 300 && bN + 2 >= aN && cN + 2 >= aN, "B and C got every frame A got (A " + std::to_string(aN) + ", B " +
           std::to_string(bN) + ", C " + std::to_string(cN) + ")");
    const int64_t gA = a.longestGapUs(steadyFrom, steadyTo), gB = b.longestGapUs(steadyFrom, steadyTo),
                  gC = c.longestGapUs(steadyFrom, steadyTo);
    std::printf("[Client] longest gaps meanwhile: A %.0f ms, B %.0f ms, C %.0f ms\n", Ms(gA), Ms(gB), Ms(gC));
    expect(gA < 100'000 && gB < 100'000 && gC < 100'000, "no gap over 100 ms in A's, B's or C's frames");
    report = mac.report(all);
    std::printf("[Client] bitrates (screen/its PC's, kbps): %s\n", report["rates"].c_str());
    const std::string rates = report["rates"];
    const size_t at = rates.find("PC A:");
    int applied = 0, owner = 0;
    if (at != std::string::npos) std::sscanf(rates.c_str() + at, "PC A:%d/%d", &applied, &owner);
    expect(applied > 0 && owner > 0 && (applied + 1) * 2 >= owner,   // both reported in whole kbps, rounded down
           "A's screen streams at no less than half of A's own bitrate (" + std::to_string(applied) + " of " +
           std::to_string(owner) + " kbps)");

    Step("D, at 20 % loss, is too slow: it shows its own screen again");
    expect(WaitFor(all, 30000, [&] { return Shows(d, Watch::TooSlow, "PC A"); }),
           "D is told its connection is too slow for A's screen (" + WatchText(d) + ")");
    expect(WaitFor(all, 3000, [&] { return d.sized(960, 540); }), "D shows its own screen (" + d.sizeText() + ")");
    expect(WaitFor(all, 2000, [&] { return a.rx.watchers().count == 2; }), "A hears: B and C watch now");
    const int64_t dGoneUs = PipelineClock::NowUs();
    report = mac.report(all);
    expect(Contains(report["security"], "‘PC D’ stopped watching ‘PC A’'s screen (its connection is too slow for that screen)"),
           "the Mac's security record has it");
    std::printf("[Client] bitrates after D: %s\n", report["rates"].c_str());

    Step("control while watching: B takes the mouse and keyboard, its input lands on A's screen");
    expect(b.rx.requestControl(), "F9 on B");
    expect(WaitFor(all, 2000, [&] { return Controls(b, Control::Here) && Controls(a, Control::Other, "PC B"); }),
           "B has them (B " + ControlText(b) + ")");
    Move(b, 6);
    Pause(all, 500);
    report = mac.report(all);
    expect(report["inputBy"] == "PC A:6", "B's input lands on the screen it shows: A's (inputBy '" + report["inputBy"] + "')");
    const int64_t bBackUs = PipelineClock::NowUs();
    expect(b.rx.requestWatch(0), "B asks for its own screen");
    expect(WaitFor(all, 3000, [&] {
               return Shows(b, Watch::Own) && b.sized(960, 540) && FirstFrameOfNewStream(b, bBackUs); }),
           "B shows its own screen again (" + WatchText(b) + ", " + b.sizeText() + ")");
    Move(b, 4);
    Pause(all, 500);
    report = mac.report(all);
    expect(report["inputBy"] == "PC A:6;PC B:4", "now on its own screen (inputBy '" + report["inputBy"] + "')");

    Step("C watches the Mac's own screen, made while it is watched");
    const int64_t cMacUs = PipelineClock::NowUs();
    expect(c.rx.requestWatch(ScreenId(c, "", true)), "C asks for the Mac's own screen");
    expect(WaitFor(all, 4000, [&] {
               return Shows(c, Watch::Watching) && c.rx.watch().macScreen && FirstFrameOfNewStream(c, cMacUs); }),
           "C shows the Mac's own screen (" + WatchText(c) + ", " + c.sizeText() + ")");
    report = mac.report(all);
    expect(report["macScreen"] == "1" && Contains(report["watchers"], "mac<PC C"),
           "the Mac streams its own screen to C (" + report["macScreen"] + ", '" + report["watchers"] + "')");
    expect(WaitFor(all, 2000, [&] { return a.rx.watchers().count == 0; }), "A hears nobody watches its screen now");
    expect(c.rx.requestWatch(0), "C back to its own screen");
    expect(WaitFor(all, 3000, [&] { return Shows(c, Watch::Own) && c.sized(960, 540); }), "C shows its own screen");
    bool macStopped = false;
    for (int i = 0; i < 10 && !macStopped; i++) {
        macStopped = mac.report(all)["macScreen"] == "0";
        if (!macStopped) Pause(all, 200);
    }
    expect(macStopped, "nobody watches the Mac's screen: it stops");

    Step("C watches A; A leaves for good: C shows its own screen again");
    expect(c.rx.requestWatch(ScreenId(c, "PC A")), "C asks for A's screen");
    expect(WaitFor(all, 3000, [&] { return Shows(c, Watch::Watching, "PC A") && c.sized(1280, 720); }), "C shows A's screen");
    Pause(all, 500);
    const int64_t aLeaveUs = PipelineClock::NowUs();
    a.rx.disconnect();   // goodbye: its screen goes
    std::vector<TestPc*> rest = { &b, &c, &d };
    expect(WaitFor(rest, 3000, [&] { return Shows(c, Watch::Gone, "PC A") && c.sized(960, 540); }),
           "C hears A's screen went and shows its own (" + WatchText(c) + ", " + c.sizeText() + ")");
    expect(WaitFor(rest, 2000, [&] { return FirstFrameOfNewStream(c, aLeaveUs) != 0; }), "C's own frames again");
    report = mac.report(rest);
    expect(Contains(report["security"], "‘PC C’ stopped watching ‘PC A’'s screen (that screen went: its PC left)"),
           "the Mac's security record has it");

    Step("rule 2: the owner's picture never suffered");
    const int64_t gapA = a.longestGapUs(watchUs + 500'000, aLeaveUs), gapB = b.longestGapUs(steadyFrom, bBackUs),
                  gapC = c.longestGapUs(steadyFrom, cMacUs);
    std::printf("[Client] longest gaps while others watched (D at 20 %% loss, too slow at %.0f s): A %.0f ms, B %.0f ms, "
                "C %.0f ms\n", Ms(dGoneUs - steadyFrom) / 1000, Ms(gapA), Ms(gapB), Ms(gapC));
    expect(gapA < 100'000 && gapB < 100'000 && gapC < 100'000, "no gap over 100 ms in A's, B's or C's frames");

    b.rx.disconnect();
    c.rx.disconnect();
    d.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

// ── The Mac as a hub (SCREENS.md S5) ────────────────────────────────────────

/// S5 (run-loopback.sh, s5-hub, a Mac with up to 4 screens): three PCs, C as
/// a PC before S5 (no feature bit 8). The Mac stays awake while they are
/// connected (its power assertion, by name) and lists each PC's numbers. The
/// Mac's user gives the mouse and keyboard to C, then stops B's screen: B is
/// told, disconnected, does not come back by itself, comes back on Enter; C's
/// screen stopped: C hears "not allowed" (all it can understand), control
/// passes on, Enter brings it back. Nobody else's frames show a gap over 100 ms.
/// Everyone leaves: the Mac may sleep again.
int RunHub(const std::string& host, uint16_t port, const std::string& codeFile) {
    using Control = StreamReceiver::Control;
    int failures = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    StartWatchdog();
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    for (TestPc* pc : { &a, &b, &c }) pc->rx.setScreenSize(1280, 720, 100);
    c.rx.setHubAware(false);   // a PC before S5
    std::vector<TestPc*> all = { &a, &b, &c };

    auto report = mac.report(all);
    expect(!Contains(report["awake"], "External Display"), "no PC yet: the Mac may sleep ('" + report["awake"] + "')");

    Step("pairing three PCs");
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    expect(OpenPairing(openFile), "pairing opened for B");
    b.rx.connect(host, port);
    expect(PairWithCode(b, codeFile, { &a, &b }), "PC B pairs");
    expect(OpenPairing(openFile), "pairing opened for C");
    c.rx.connect(host, port);
    expect(PairWithCode(c, codeFile, all), "PC C pairs");
    expect(WaitFor(all, 15000, [&] { return a.frames() > 60 && b.frames() > 60 && c.frames() > 60; }), "all three show their screens");

    Step("the Mac stays awake for its PCs, and lists each PC's numbers");
    report = mac.report(all);
    expect(Contains(report["awake"], "PreventUserIdleSystemSleep: External Display: PCs connected"),
           "the Mac holds its power assertion, by name ('" + report["awake"] + "')");
    bool numbers = false;
    for (int i = 0; i < 30 && !numbers; i++) {   // QUALITY_REPORT every 2 s
        report = mac.report(all);
        numbers = Contains(report["pcNumbers"], "PC A:rtt=") && Contains(report["pcNumbers"], "PC B:rtt=") &&
                  Contains(report["pcNumbers"], "PC C:rtt=");
        if (!numbers) Pause(all, 200);
    }
    std::printf("[Client] the Mac's numbers: %s\n", report["pcNumbers"].c_str());
    expect(numbers, "the Mac lists every PC's round trip and loss ('" + report["pcNumbers"] + "')");
    expect(Contains(report["screens"], "PC A@1280x720") && Contains(report["screens"], "PC B@1280x720") &&
           Contains(report["screens"], "PC C@1280x720"), "its list matches the PCs' screens ('" + report["screens"] + "')");

    Step("Give the mouse and keyboard to C, on the Mac");
    expect(WaitFor(all, 3000, [&] { return Controls(a, Control::Here); }), "A has them first");
    expect(mac.command(all, "givecontrolto PC C"), "Give … to ‘PC C’ clicked");
    expect(WaitFor(all, 2000, [&] { return Controls(c, Control::Here) && Controls(a, Control::Other, "PC C"); }),
           "C has them, A watches 'PC C' (C " + ControlText(c) + ", A " + ControlText(a) + ")");
    report = mac.report(all);
    expect(Contains(report["security"], "Mouse and keyboard moved to ‘PC C’ from ‘PC A’ (given on this Mac)"),
           "the Mac's security record has it");

    Step("Stop B's screen, on the Mac");
    const int64_t stopUs = PipelineClock::NowUs();
    const uint32_t bConnections = b.rx.connectionCount();
    expect(mac.command(all, "stopscreen PC B"), "Stop this screen (B) clicked");
    expect(WaitFor(all, 2000, [&] { return b.rx.accessRefused() && b.rx.stoppedByMac(); }),
           "B is told its screen was stopped on the Mac");
    Pause(all, 5000);
    expect(b.rx.connectionCount() == bConnections, "B does not connect again by itself (connections " +
           std::to_string(bConnections) + " → " + std::to_string(b.rx.connectionCount()) + ")");
    report = mac.report(all);
    expect(!Contains(report["screens"], "PC B@"), "B's screen is gone from the Mac ('" + report["screens"] + "')");
    expect(Contains(report["security"], "Screen of ‘PC B’ stopped on this Mac"), "the Mac's security record has it");
    const int64_t gA = a.longestGapUs(stopUs, PipelineClock::NowUs()), gC = c.longestGapUs(stopUs, PipelineClock::NowUs());
    std::printf("[Client] longest gaps while B's screen stopped: A %.0f ms, C %.0f ms\n", Ms(gA), Ms(gC));
    expect(gA < 100'000 && gC < 100'000, "nobody else's frames show a gap over 100 ms");

    Step("Enter on B: it connects again and gets its screen");
    size_t framesBefore = b.frames();
    b.rx.retryPairing();
    expect(WaitFor(all, 8000, [&] { return b.frames() > framesBefore + 30 && !b.rx.accessRefused(); }),
           "B shows its screen again (" + std::to_string(b.frames() - framesBefore) + " frames)");
    expect(!b.rx.stoppedByMac(), "and is no longer 'stopped'");

    Step("Stop C's screen (a PC before S5): it hears 'not allowed', control passes on");
    const uint32_t cConnections = c.rx.connectionCount();
    expect(mac.command(all, "stopscreen PC C"), "Stop this screen (C) clicked");
    expect(WaitFor(all, 2000, [&] { return c.rx.accessRefused() && !c.rx.stoppedByMac(); }),
           "C hears it is not allowed (all a PC before S5 understands)");
    expect(WaitFor({ &a, &b }, 2000, [&] { return Controls(a, Control::Here) || Controls(b, Control::Here); }),
           "the mouse and keyboard pass to a PC that shows its screen (A " + ControlText(a) + ", B " + ControlText(b) + ")");
    Pause(all, 3000);
    expect(c.rx.connectionCount() == cConnections, "C does not connect again by itself");
    framesBefore = c.frames();
    c.rx.retryPairing();
    expect(WaitFor(all, 8000, [&] { return c.frames() > framesBefore + 30; }), "Enter on C: its screen again");

    Step("everyone leaves: the Mac may sleep again");
    for (TestPc* pc : all) pc->rx.disconnect();
    bool released = false;
    for (int i = 0; i < 10 && !released; i++) {
        Sleep(300);
        released = !Contains(mac.report({})["awake"], "External Display");
    }
    expect(released, "the Mac lets go of its power assertion");
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

/// S5 (run-loopback.sh, s5-awake, EXDP_AWAKE_MINUTES, default 2): two PCs that
/// only watch — no input at all — for that long. The Mac must hold its power
/// assertion the whole time, never sleep, and keep sending both their frames.
/// S6, real mode: a screen's display as macOS arranged it, from the report's
/// "displays" ("PC A@1512,0,1280x720;PC A · 2@…")
struct DisplayRect { int x = 0, y = 0, w = 0, h = 0; };
bool DisplayOf(const std::string& displays, const std::string& name, DisplayRect& out) {
    size_t start = 0;
    while (start <= displays.size()) {
        const size_t end = displays.find(';', start);
        const std::string entry = displays.substr(start, end == std::string::npos ? std::string::npos : end - start);
        if (entry.rfind(name + "@", 0) == 0 &&
            std::sscanf(entry.c_str() + name.size() + 1, "%d,%d,%dx%d", &out.x, &out.y, &out.w, &out.h) == 4) {
            return true;
        }
        if (end == std::string::npos) break;
        start = end + 1;
    }
    return false;
}

/// S6, real mode: A's second screen where its monitor is (side, offset), touching A's first
bool PlacedBeside(const std::string& displays, int side, int offset, std::string& seen) {
    DisplayRect a, a2;
    if (!DisplayOf(displays, "PC A", a) || !DisplayOf(displays, "PC A · 2", a2)) {
        seen = "not both: " + displays;
        return false;
    }
    seen = "A " + std::to_string(a.x) + "," + std::to_string(a.y) + " " + std::to_string(a.w) + "x" + std::to_string(a.h) +
           ", A·2 " + std::to_string(a2.x) + "," + std::to_string(a2.y) + " " + std::to_string(a2.w) + "x" + std::to_string(a2.h);
    switch (side) {
        case 1: return a2.x == a.x + a.w && a2.y - a.y == offset;
        case 2: return a2.x + a2.w == a.x && a2.y - a.y == offset;
        case 3: return a2.y + a2.h == a.y && a2.x - a.x == offset;
        case 4: return a2.y == a.y + a.h && a2.x - a.x == offset;
        default: return false;
    }
}

/// S6 (run-loopback.sh, s6-two-monitors, a Mac with up to 4 screens): PC A
/// shows its first monitor and, because the Mac said in its proven
/// KEY_EXCHANGE that it takes one, its second (HELLO monitor = 1, A's pairing,
/// no code), left of the first; PC B shows its screen. A's second monitor is a
/// screen more (not a reconnect of its first: no flapping, no gap); the mouse
/// and keyboard are A's on both of its screens, B's input is dropped; F9 on B,
/// then F9 on A's second monitor; B may watch both of A's screens, A neither
/// of its own; the second monitor moves; it drops and comes back; it closes
/// and its screen goes at once. The Mac goes to one PC at a time: A's second
/// monitor hears DISCONNECT and stays away, A's first keeps its screen; a
/// second monitor that tries anyway is turned away after its proof without
/// touching A's first; A's next connection hears that the Mac takes no second
/// monitor; back to several, it does again.
int RunTwoMonitors(const std::string& host, uint16_t port, const std::string& codeFile) {
    using Control = StreamReceiver::Control;
    int failures = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    StartWatchdog();
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    a.rx.setScreenSize(1280, 720, 100);
    b.rx.setScreenSize(1280, 720, 100);
    std::vector<TestPc*> all = { &a, &b };

    Step("pairing two PCs");
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    expect(OpenPairing(openFile), "pairing opened for B");
    b.rx.connect(host, port);
    expect(PairWithCode(b, codeFile, all), "PC B pairs");
    expect(WaitFor(all, 15000, [&] { return a.frames() > 60 && b.frames() > 60; }), "both show their screens");
    expect(a.rx.macTakesSecondMonitor(), "the Mac says in its proven KEY_EXCHANGE that it takes a second monitor");
    expect(mac.command(all, "rights PC A|watch=1") && mac.command(all, "rights PC B|watch=1"), "both may watch");

    Step("A's second monitor");
    TestPc a2("PC A", Env("EXDP_PC_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 1), &a.pm);   // A's records
    a2.rx.setMonitor(1);
    a2.rx.setScreenSize(1920, 1080, 100);
    a2.rx.setPlacement(exdp::MONITOR_SIDE_LEFT, -120);
    all = { &a, &a2, &b };
    const uint32_t aConnections = a.rx.connectionCount();
    int64_t from = PipelineClock::NowUs();
    a2.rx.connect(host, port);
    uint32_t request = 0;
    bool askedCode = false;
    expect(WaitFor(all, 10000, [&] {
               if (a2.rx.takeCodeRequest(request)) askedCode = true;
               return a2.frames() > 30;
           }), "A's second monitor shows a screen of its own");
    expect(!askedCode, "with A's pairing: no code asked");
    Pause(all, 1500);
    int64_t to = PipelineClock::NowUs();
    expect(a.rx.connectionCount() == aConnections && a.rx.getState() == StreamReceiver::State::Streaming,
           "A's first monitor keeps its connection (the second is not a reconnect of it)");
    expect(a.longestGapUs(from, to) < 100'000 && b.longestGapUs(from, to) < 100'000,
           "no gap over 100 ms for A's first monitor or B while A's second arrives (A " +
           std::to_string(int(Ms(a.longestGapUs(from, to)))) + " ms, B " + std::to_string(int(Ms(b.longestGapUs(from, to)))) + " ms)");
    expect(a2.sized(1920, 1080), "A's second screen has its monitor's size, 1920x1080 (got " + a2.sizeText() + ")");
    expect(a.sized(1280, 720), "A's first screen keeps its size (got " + a.sizeText() + ")");
    auto report = mac.report(all);
    expect(Contains(report["screens"], "PC A@1280x720") && Contains(report["screens"], "PC A · 2@1920x1080") &&
           Contains(report["screens"], "PC B@1280x720"), "three screens on the Mac (" + report["screens"] + ")");
    expect(report["placements"] == "PC A · 2:2/-120",
           "the Mac knows where A's second monitor is: left, 120 up ('" + report["placements"] + "')");
    const bool real = !report["displays"].empty();   // the app's engine: real virtual displays
    if (real) {
        std::string seen;
        expect(WaitFor(all, 5000, [&] { return PlacedBeside(mac.report(all)["displays"], 2, -120, seen); }),
               "macOS has A's second screen left of its first, 120 points up (" + seen + ")");
        std::printf("[Client] displays: %s\n", seen.c_str());
    }
    std::printf("[Client] A's two screens: %s and %s; placement %s\n", a.sizeText().c_str(), a2.sizeText().c_str(),
                report["placements"].c_str());

    Step("control and input on both of A's screens");
    expect(WaitFor(all, 3000, [&] { return Controls(a, Control::Here) && Controls(a2, Control::Here) &&
                                           Controls(b, Control::Other, "PC A"); }),
           "A has the mouse and keyboard, told on both of its screens (A " + ControlText(a) + ", A·2 " + ControlText(a2) +
           ", B " + ControlText(b) + ")");
    Move(a, 4);
    Move(a2, 6);
    Move(b, 3);
    Pause(all, 1000);
    report = mac.report(all);
    expect(report["inputBy"] == "PC A · 2:6;PC A:4", "A's input lands on the screen it came from (inputBy '" + report["inputBy"] + "')");
    expect(Count(report, "inputDropped") == 3, "B's 3 are dropped (" + report["inputDropped"] + ")");

    Step("F9 on B, then on A's second monitor");
    expect(b.rx.requestControl(), "F9 on B sent");
    expect(WaitFor(all, 3000, [&] { return Controls(b, Control::Here) && Controls(a, Control::Other, "PC B") &&
                                           Controls(a2, Control::Other, "PC B"); }),
           "B has them; both of A's screens are told (A " + ControlText(a) + ", A·2 " + ControlText(a2) + ")");
    Move(a2, 2);
    Pause(all, 500);
    report = mac.report(all);
    expect(Count(report, "inputDropped") == 5, "A's second monitor's input is dropped now (" + report["inputDropped"] + ")");
    expect(a2.rx.requestControl(), "F9 on A's second monitor sent");
    expect(WaitFor(all, 3000, [&] { return Controls(a, Control::Here) && Controls(a2, Control::Here) &&
                                           Controls(b, Control::Other, "PC A"); }),
           "F9 on A's second monitor gives A the mouse and keyboard (A " + ControlText(a) + ", B " + ControlText(b) + ")");
    Move(a2, 1);
    Pause(all, 500);
    report = mac.report(all);
    expect(report["inputBy"] == "PC A · 2:7;PC A:4", "A's second monitor's input counts again (inputBy '" +
           report["inputBy"] + "')");

    Step("who may watch what");
    expect(WaitFor(all, 3000, [&] {
               const std::string bList = ListText(b), aList = ListText(a), a2List = ListText(a2);
               return Contains(bList, " PC A ") && Contains(bList, " PC A · 2 ") && !Contains(aList, "PC A") &&
                      !Contains(a2List, "PC A") && Contains(aList, "PC B") && Contains(a2List, "PC B");
           }),
           "B may watch both of A's screens; neither of A's lists its own (B: " + ListText(b) + " | A: " + ListText(a) +
           " | A·2: " + ListText(a2) + ")");

    Step("the second monitor moves");
    a2.rx.setPlacement(exdp::MONITOR_SIDE_ABOVE, 40);
    expect(WaitFor(all, 3000, [&] { return mac.report(all)["placements"] == "PC A · 2:3/40"; }),
           "the Mac hears where it is now: above, 40 along");
    if (real) {
        std::string seen;
        expect(WaitFor(all, 5000, [&] { return PlacedBeside(mac.report(all)["displays"], 3, 40, seen); }),
               "macOS moved A's second screen above its first, 40 points along (" + seen + ")");
    }

    Step("the second monitor drops and comes back");
    from = PipelineClock::NowUs();
    a2.rx.disconnect(false);   // no goodbye: the network dropped
    Pause({ &a, &b }, 1000);
    report = mac.report({ &a, &b });
    expect(Contains(report["screens"], "PC A · 2@1920x1080"), "its screen is kept while it is away (" + report["screens"] + ")");
    expect(Controls(a, Control::Here), "A keeps the mouse and keyboard (" + ControlText(a) + ")");
    const size_t a2Before = a2.frames();
    a2.rx.connect(host, port);
    expect(WaitFor(all, 8000, [&] { return a2.frames() > a2Before + 30; }), "A's second monitor shows its screen again");
    to = PipelineClock::NowUs();
    expect(a.longestGapUs(from, to) < 100'000, "no gap over 100 ms for A's first monitor meanwhile (" +
           std::to_string(int(Ms(a.longestGapUs(from, to)))) + " ms)");
    expect(a.rx.connectionCount() == aConnections, "A's first monitor kept its connection all along");

    Step("the second monitor closes");
    from = PipelineClock::NowUs();
    a2.rx.disconnect();   // goodbye: F10 off
    Pause({ &a, &b }, 1500);
    to = PipelineClock::NowUs();
    report = mac.report({ &a, &b });
    expect(!Contains(report["screens"], "PC A · 2") && Contains(report["screens"], "PC A@1280x720"),
           "its screen goes at once, A's first stays (" + report["screens"] + ")");
    expect(a.longestGapUs(from, to) < 100'000, "no gap over 100 ms for A's first monitor when its second closed");
    expect(Controls(a, Control::Here), "A keeps the mouse and keyboard (" + ControlText(a) + ")");

    Step("again, then the Mac goes to one PC at a time");
    a2.rx.connect(host, port);
    const size_t a2Again = a2.frames();
    expect(WaitFor({ &a, &a2, &b }, 8000, [&] { return a2.frames() > a2Again + 30; }), "A's second monitor is back");
    from = PipelineClock::NowUs();
    expect(mac.command({ &a, &a2, &b }, "screens 1"), "the Mac's user chooses one PC at a time");
    expect(WaitFor({ &a, &a2, &b }, 5000, [&] {
               return a2.rx.macSaidDisconnect() && a2.rx.getState() == StreamReceiver::State::Disconnected; }),
           "A's second monitor hears DISCONNECT and stays away (state " + std::to_string(int(a2.rx.getState())) + ")");
    Pause({ &a, &b }, 1500);
    to = PipelineClock::NowUs();
    report = mac.report({ &a, &b });
    expect(report["showing"] == "PC A", "A's first monitor keeps the display (showing '" + report["showing"] + "')");
    expect(a.longestGapUs(from, to) < 150'000, "A's frames go on (longest gap " +
           std::to_string(int(Ms(a.longestGapUs(from, to)))) + " ms)");
    expect(a.rx.connectionCount() == aConnections, "A's first monitor kept its connection");

    Step("a second monitor that tries anyway");
    TestPc a3("PC A", Env("EXDP_PC_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 4), &a.pm);
    a3.rx.setMonitor(1);
    a3.rx.setScreenSize(1920, 1080, 100);
    from = PipelineClock::NowUs();
    a3.rx.connect(host, port);
    expect(WaitFor({ &a, &b, &a3 }, 8000, [&] {
               return a3.rx.macSaidDisconnect() && a3.rx.getState() == StreamReceiver::State::Disconnected; }),
           "turned away after its proof, with DISCONNECT");
    Pause({ &a, &b, &a3 }, 2500);   // it does not come back by itself
    to = PipelineClock::NowUs();
    expect(a3.frames() == 0 && a3.rx.connectionCount() == 1, "no picture, no second attempt (" +
           std::to_string(a3.rx.connectionCount()) + " connections)");
    expect(a.rx.connectionCount() == aConnections && a.longestGapUs(from, to) < 100'000,
           "A's first monitor is not touched (no flapping, longest gap " + std::to_string(int(Ms(a.longestGapUs(from, to)))) + " ms)");
    a3.rx.disconnect();

    Step("A's next connection hears what the Mac takes now");
    a.rx.forceReconnect();
    expect(WaitFor({ &a, &b }, 8000, [&] { return a.rx.connectionCount() > aConnections && a.rx.isSecure() &&
                                                  a.rx.macIdentityVerified(); }), "A connected again");
    expect(!a.rx.macTakesSecondMonitor(), "one PC at a time: no second monitor said in KEY_EXCHANGE");
    expect(mac.command({ &a, &b }, "screens 4"), "the Mac's user chooses a screen for each PC again");
    const uint32_t aNow = a.rx.connectionCount();
    a.rx.forceReconnect();
    expect(WaitFor({ &a, &b }, 8000, [&] { return a.rx.connectionCount() > aNow && a.rx.macTakesSecondMonitor(); }),
           "a screen for each PC: A's next connection hears it again");

    a.rx.disconnect();
    b.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

int RunAwake(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    const int minutes = std::max(1, atoi(Env("EXDP_AWAKE_MINUTES", "2").c_str()));
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    for (TestPc* pc : { &a, &b }) pc->rx.setScreenSize(1280, 720, 100);
    std::vector<TestPc*> all = { &a, &b };

    Step("pairing two PCs");
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    expect(OpenPairing(openFile), "pairing opened for B");
    b.rx.connect(host, port);
    expect(PairWithCode(b, codeFile, all), "PC B pairs");
    expect(WaitFor(all, 15000, [&] { return a.frames() > 60 && b.frames() > 60; }), "both show their screens");

    Step(("both only watch for " + std::to_string(minutes) + " min").c_str());
    const int64_t fromUs = PipelineClock::NowUs();
    for (int m = 1; m <= minutes; m++) {
        const size_t a0 = a.frames(), b0 = b.frames();
        Pause(all, 60'000);
        const size_t aN = a.frames() - a0, bN = b.frames() - b0;
        const auto report = mac.report(all);
        std::printf("[Client] minute %d: frames A %zu, B %zu; the Mac: awake samples %s, misses %s, slept %s s\n", m,
                    aN, bN, report.at("awakeSamples").c_str(), report.at("awakeMisses").c_str(), report.at("slept").c_str());
        expect(aN > 1800 && bN > 1800, "minute " + std::to_string(m) + ": both keep getting their frames (" +
               std::to_string(aN) + " / " + std::to_string(bN) + ")");
    }
    const int64_t toUs = PipelineClock::NowUs();
    const auto report = mac.report(all);
    expect(Count(report, "awakeSamples") >= minutes * 11 && Count(report, "awakeMisses") == 0,
           "the Mac held its power assertion all the time (" + report.at("awakeSamples") + " samples, " +
           report.at("awakeMisses") + " without)");
    expect(Count(report, "slept") == 0, "the Mac never slept (" + report.at("slept") + " s)");
    const int64_t gapA = a.longestGapUs(fromUs, toUs), gapB = b.longestGapUs(fromUs, toUs);
    std::printf("[Client] longest gaps in %d min: A %.0f ms, B %.0f ms\n", minutes, Ms(gapA), Ms(gapB));
    expect(gapA < 1'000'000 && gapB < 1'000'000, "no pause of a second or more in either PC's frames");
    for (TestPc* pc : all) pc->rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

/// S5 (run-loopback.sh's real mode only, s5-display-sleep): two PCs show
/// screens made by the app's engine; this Mac's displays sleep for 8 s
/// (ScreenCaptureKit then stops every capture) and wake: both pictures come
/// back within 3 s, on the same screens. While PCs show screens the Mac holds
/// both of its assertions (its own display stays on: the PCs' screens need it).
int RunDisplaySleep(const std::string& host, uint16_t port, const std::string& codeFile) {
    int failures = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    StartWatchdog();
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    for (TestPc* pc : { &a, &b }) pc->rx.setScreenSize(1280, 720, 100);
    std::vector<TestPc*> all = { &a, &b };

    Step("pairing two PCs");
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    expect(OpenPairing(openFile), "pairing opened for B");
    b.rx.connect(host, port);
    expect(PairWithCode(b, codeFile, all), "PC B pairs");
    expect(WaitFor(all, 20000, [&] { return a.frames() > 60 && b.frames() > 60; }), "both show their screens");
    auto report = mac.report(all);
    const std::string screensBefore = report["screens"];
    expect(Contains(report["awake"], "PreventUserIdleSystemSleep: External Display: PCs connected") &&
           Contains(report["awake"], "PreventUserIdleDisplaySleep: External Display: PCs show screens"),
           "the Mac keeps itself and its display awake for them ('" + report["awake"] + "')");

    Step("this Mac's displays sleep for 8 s");
    const int64_t sleepUs = PipelineClock::NowUs();
    expect(mac.command(all, "displaysleep 8"), "the displays sleep");
    Pause(all, 8000);
    const int64_t wakeUs = PipelineClock::NowUs();
    Step("the displays wake: both pictures come back");
    expect(WaitFor(all, 10000, [&] { return a.framesBetween(wakeUs, PipelineClock::NowUs()) > 30 &&
                                            b.framesBetween(wakeUs, PipelineClock::NowUs()) > 30; }),
           "both PCs get frames again (A " + std::to_string(a.framesBetween(wakeUs, PipelineClock::NowUs())) + ", B " +
           std::to_string(b.framesBetween(wakeUs, PipelineClock::NowUs())) + " since the wake)");
    const int64_t backA = a.firstFrameAfter(wakeUs + 300'000), backB = b.firstFrameAfter(wakeUs + 300'000);
    std::printf("[Client] frames while the displays slept: A %zu, B %zu; back after the wake: A %.0f ms, B %.0f ms\n",
                a.framesBetween(sleepUs + 1'000'000, wakeUs), b.framesBetween(sleepUs + 1'000'000, wakeUs),
                backA ? Ms(backA - wakeUs) : -1.0, backB ? Ms(backB - wakeUs) : -1.0);
    expect(backA && backB && backA - wakeUs < 3'300'000 && backB - wakeUs < 3'300'000, "within 3 s of the wake");
    report = mac.report(all);
    expect(report["screens"] == screensBefore, "the same screens as before ('" + report["screens"] + "', before '" +
           screensBefore + "')");
    for (TestPc* pc : all) pc->rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

// ── Reliability (SCREENS.md S7) ─────────────────────────────────────────────

/// This process's memory (all its receivers), MB: its private bytes on
/// Windows; under Wine, which leaves those 0 (and reports the address space
/// as page file use), its working set
double PrivateMB() {
    PROCESS_MEMORY_COUNTERS_EX counters{};
    counters.cb = sizeof(counters);
    if (!GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&counters),
                              sizeof(counters))) return 0;
    return (counters.PrivateUsage ? counters.PrivateUsage : counters.WorkingSetSize) / (1024.0 * 1024.0);
}

/// The longest pause in a PC's frames within [fromUs, toUs], leaving out the
/// times of its own events (`mine`: its frames may pause then)
struct GapFound {
    int64_t gapUs = 0;
    int64_t atUs = 0;          // when the frame after it arrived
    int64_t sentGapUs = -1;    // the same two frames as the Mac sent them
    int64_t encodedGapUs = -1; // and as its encoder finished them
};

/// Every pause over `overUs` in a PC's frames within [fromUs, toUs] that is not of its own making
std::vector<GapFound> GapsBesides(TestPc& pc, int64_t fromUs, int64_t toUs, const std::vector<std::pair<int64_t, int64_t>>& mine,
                                  int64_t overUs) {
    struct Times { int64_t arrived; uint64_t sent, encoded; };
    std::vector<Times> times;
    {
        std::lock_guard<std::mutex> lock(pc.m);
        for (size_t i = 0; i < pc.frameUs.size(); i++) {
            if (pc.frameUs[i] >= fromUs && pc.frameUs[i] <= toUs) times.push_back({ pc.frameUs[i], pc.sentUs[i], pc.encodedUs[i] });
        }
    }
    auto apart = [](uint64_t a, uint64_t b) { return a && b ? static_cast<int64_t>(b) - static_cast<int64_t>(a) : -1; };
    std::vector<GapFound> found;
    for (size_t i = 1; i < times.size(); i++) {
        const int64_t a = times[i - 1].arrived, b = times[i].arrived;
        if (b - a <= overUs) continue;
        bool own = false;
        for (const auto& w : mine) if (a < w.second && b > w.first) { own = true; break; }
        if (!own) found.push_back({ b - a, b, apart(times[i - 1].sent, times[i].sent), apart(times[i - 1].encoded, times[i].encoded) });
    }
    return found;
}

GapFound LongestGapBesides(TestPc& pc, int64_t fromUs, int64_t toUs, const std::vector<std::pair<int64_t, int64_t>>& mine) {
    struct Times { int64_t arrived; uint64_t sent, encoded; };
    std::vector<Times> times;
    {
        std::lock_guard<std::mutex> lock(pc.m);
        for (size_t i = 0; i < pc.frameUs.size(); i++) {
            if (pc.frameUs[i] >= fromUs && pc.frameUs[i] <= toUs) {
                times.push_back({ pc.frameUs[i], pc.sentUs[i], pc.encodedUs[i] });
            }
        }
    }
    GapFound found;
    auto apart = [](uint64_t a, uint64_t b) { return a && b ? static_cast<int64_t>(b) - static_cast<int64_t>(a) : -1; };
    for (size_t i = 1; i < times.size(); i++) {
        const int64_t a = times[i - 1].arrived, b = times[i].arrived;
        bool own = false;
        for (const auto& w : mine) if (a < w.second && b > w.first) { own = true; break; }
        if (!own && b - a > found.gapUs) {
            // A pause the Mac sent already is the Mac's (its encoder's, or its network queue's); else on the way or here
            found = { b - a, b, apart(times[i - 1].sent, times[i].sent), apart(times[i - 1].encoded, times[i].encoded) };
        }
    }
    return found;
}

/// S7 (run-loopback.sh, s7-soak, a Mac with up to 4 screens, screens kept 20 s):
/// three PCs that may all watch go round for EXDP_SOAK_MINUTES (default 3;
/// SCREENS.md asks for 30 on mains power): F9, input, watching another PC's
/// screen and the Mac's own, a drop and its return, Give on the Mac, Stop this
/// screen and Enter, leaving and coming back. First, a PC that connects twice at
/// once still gets one screen. Each event belongs to one PC, whose own frames
/// may pause meanwhile; nobody else's may pause over 100 ms. Memory (the Mac's,
/// and these receivers') must not grow after the first rounds.
int RunSoak(const std::string& host, uint16_t port, const std::string& codeFile) {
    using Watch = StreamReceiver::Watch;
    using Control = StreamReceiver::Control;
    int failures = 0, events = 0;
    auto expect = [&](bool c, const std::string& what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what.c_str()); } };
    StartWatchdog();
    const int minutes = std::max(1, atoi(Env("EXDP_SOAK_MINUTES", "3").c_str()));
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const std::string openFile = Env("EXDP_OPEN_PAIRING_FILE_WIN");
    std::remove(codeFile.c_str());
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    a.rx.setScreenSize(1280, 720, 100);
    b.rx.setScreenSize(1280, 720, 100);
    c.rx.setScreenSize(960, 540, 100);
    std::vector<TestPc*> all = { &a, &b, &c };
    std::map<TestPc*, std::vector<std::pair<int64_t, int64_t>>> mine;   // each PC's own events
    struct Done { std::string what; int64_t from, to; };
    std::vector<Done> log;   // every event, for the report
    auto now = [] { return PipelineClock::NowUs(); };
    /// An event of one PC: its frames may pause from now until 1.5 s after it is done
    auto event = [&](TestPc& pc, const std::string& what, const std::function<bool()>& action) {
        Step(what.c_str());
        const int64_t from = now();
        const bool ok = action();
        mine[&pc].push_back({ from, now() + 1'500'000 });
        log.push_back({ what, from, now() });
        events++;
        expect(ok, what);
    };
    auto showsOwn = [&](TestPc& pc, int64_t sinceUs, uint32_t w, uint32_t h) {
        return WaitFor(all, 8000, [&] { return Shows(pc, Watch::Own) && pc.sized(w, h) && FirstFrameOfNewStream(pc, sinceUs); });
    };
    auto framesAgain = [&](TestPc& pc, int64_t sinceUs) {
        return WaitFor(all, 10000, [&] { return pc.framesBetween(sinceUs, now()) > 30; });
    };

    Step("pairing three PCs");
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    expect(OpenPairing(openFile), "pairing opened for B");
    b.rx.connect(host, port);
    expect(PairWithCode(b, codeFile, { &a, &b }), "PC B pairs");
    expect(OpenPairing(openFile), "pairing opened for C");
    c.rx.connect(host, port);
    expect(PairWithCode(c, codeFile, all), "PC C pairs");
    expect(WaitFor(all, 15000, [&] { return a.frames() > 60 && b.frames() > 60 && c.frames() > 60; }), "all three show their screens");
    for (const char* name : { "PC A", "PC B", "PC C" }) {
        expect(mac.command(all, std::string("rights ") + name + "|watch=1"), std::string(name) + " may watch");
    }
    expect(WaitFor(all, 3000, [&] { return ScreenId(a, "", true) && ScreenId(c, "PC A"); }), "the lists are there");
    const int64_t fromUs = now();

    // A paired PC that fills the Mac's screens: one PC connecting twice at once
    event(a, "A connects a second time at once: still one screen for A", [&] {
        TestPc again("PC A", Env("EXDP_PC_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 5));
        again.rx.setScreenSize(1280, 720, 100);
        again.rx.connect(host, port);
        int most = 0;
        const int64_t until = now() + 8'000'000;
        while (now() < until) {
            const std::string screens = mac.report({ &a, &b, &c, &again })["screens"];
            int count = 0;
            for (size_t at = screens.find("PC A@"); at != std::string::npos; at = screens.find("PC A@", at + 1)) count++;
            most = std::max(most, count);
            Pause({ &a, &b, &c, &again }, 500);
        }
        again.rx.disconnect(false);   // as if it vanished: A keeps its screen
        std::printf("[Client] A twice at once for 8 s: at most %d screen(s) for A on the Mac\n", most);
        return most == 1 && framesAgain(a, now());
    });

    int round = 0;
    double macMemory0 = 0, pcMemory0 = 0;
    const int64_t endUs = fromUs + int64_t(minutes) * 60'000'000;
    while (now() < endUs && failures < 10) {
        round++;
        std::printf("[Client] round %d (%.0f s in)\n", round, Ms(now() - fromUs) / 1000);
        Step("F9 on B");
        b.rx.requestControl();
        expect(WaitFor(all, 3000, [&] { return Controls(b, Control::Here); }), "B has the mouse and keyboard (round " +
               std::to_string(round) + ")");
        Move(b, 5);
        event(c, "C watches A's screen, then its own", [&] {
            const int64_t t0 = now();
            if (!c.rx.requestWatch(ScreenId(c, "PC A"))) return false;
            if (!WaitFor(all, 5000, [&] { return Shows(c, Watch::Watching, "PC A") && FirstFrameOfNewStream(c, t0); })) return false;
            Pause(all, 2000);
            const int64_t t1 = now();
            c.rx.requestWatch(0);
            return showsOwn(c, t1, 960, 540);
        });
        event(a, "A watches this Mac's own screen, then its own", [&] {
            const int64_t t0 = now();
            if (!a.rx.requestWatch(ScreenId(a, "", true))) return false;
            if (!WaitFor(all, 5000, [&] { return Shows(a, Watch::Watching) && FirstFrameOfNewStream(a, t0); })) return false;
            Pause(all, 2000);
            const int64_t t1 = now();
            a.rx.requestWatch(0);
            return showsOwn(a, t1, 1280, 720);
        });
        event(a, "A drops and comes back", [&] {
            a.rx.disconnect(false);
            Pause({ &b, &c }, 2000);
            const int64_t t0 = now();
            a.rx.connect(host, port);
            return framesAgain(a, t0);
        });
        Step("Give the mouse and keyboard to C, on the Mac");
        expect(mac.command(all, "givecontrolto PC C") &&
               WaitFor(all, 3000, [&] { return Controls(c, Control::Here); }), "C has them (round " + std::to_string(round) + ")");
        Move(c, 5);
        event(b, "Stop B's screen on the Mac; Enter on B", [&] {
            if (!mac.command(all, "stopscreen PC B")) return false;
            if (!WaitFor(all, 3000, [&] { return b.rx.stoppedByMac(); })) return false;
            Pause(all, 1000);
            const int64_t t0 = now();
            b.rx.retryPairing();
            return framesAgain(b, t0);
        });
        event(c, "C leaves and comes back", [&] {
            c.rx.disconnect();
            Pause({ &a, &b }, 1000);
            const int64_t t0 = now();
            c.rx.connect(host, port);
            return framesAgain(c, t0) && WaitFor(all, 3000, [&] { return ScreenId(c, "PC A") != 0; });
        });
        if (round == 2) {   // after the first rounds: what all of it holds
            macMemory0 = Count(mac.report(all), "memoryMB");
            pcMemory0 = PrivateMB();
            std::printf("[Client] memory after round 2: the Mac %.0f MB, these receivers %.0f MB\n", macMemory0, pcMemory0);
        }
    }
    const int64_t toUs = now();
    Pause(all, 2000);
    const auto report = mac.report(all);
    const double macMemory1 = Count(report, "memoryMB"), pcMemory1 = PrivateMB();
    std::printf("[Client] %d rounds, %d events in %.0f min; memory: the Mac %.0f → %.0f MB, these receivers %.0f → %.0f MB\n",
                round, events, Ms(toUs - fromUs) / 60000, macMemory0, macMemory1, pcMemory0, pcMemory1);
    expect(round >= 2, "at least two rounds");
    if (round > 2) {
        expect(macMemory1 <= macMemory0 + std::max(10.0, macMemory0 * 0.1),
               "the Mac's memory does not grow (" + std::to_string(int(macMemory0)) + " → " + std::to_string(int(macMemory1)) + " MB)");
        expect(pcMemory1 <= pcMemory0 + std::max(10.0, pcMemory0 * 0.1),
               "the receivers' memory does not grow (" + std::to_string(int(pcMemory0)) + " → " + std::to_string(int(pcMemory1)) + " MB)");
    }
    // Every pause over 100 ms that is not a PC's own making, judged by what the Mac did and what the
    // other PCs saw at that moment (rule 2: one PC's trouble stays its own):
    //   the Mac sent those frames 100 ms apart or more   it held them up: counts
    //   only this PC paused, the Mac sent on time         something of this PC's: counts
    //   every PC paused at once, the Mac sent on time     the receiving process stalled: in this test all
    //                                                     PCs share one Wine process (on real PCs they are
    //                                                     separate computers): reported, not counted
    int counted = 0, benchWide = 0;
    for (TestPc* pc : all) {
        for (const GapFound& g : GapsBesides(*pc, fromUs, toUs, mine[pc], 100'000)) {
            std::string others;
            bool everyone = true;
            for (TestPc* other : all) {
                if (other == pc) continue;
                const int64_t otherGap = other->longestGapUs(g.atUs - g.gapUs - 50'000, g.atUs + 50'000);
                others += " " + other->name + " " + std::to_string(int(Ms(otherGap))) + " ms";
                if (otherGap < 50'000) everyone = false;
            }
            const bool macHeldIt = g.sentGapUs >= 100'000;
            const bool counts = macHeldIt || !everyone;
            if (counts) counted++; else benchWide++;
            std::string during = "no event";
            for (const Done& d : log) {
                if (g.atUs - g.gapUs < d.to + 1'500'000 && g.atUs > d.from) { during = d.what; break; }
            }
            std::printf("[Client]   %s paused %.0f ms at %.0f s during \"%s\" (the Mac encoded %.0f ms apart, sent %.0f ms "
                        "apart; meanwhile%s): %s\n", pc->name.c_str(), Ms(g.gapUs), Ms(g.atUs - fromUs) / 1000,
                        during.c_str(), Ms(g.encodedGapUs), Ms(g.sentGapUs), others.c_str(),
                        macHeldIt ? "THE MAC HELD THEM UP" : counts ? "THIS PC ONLY"
                                  : "every PC at once, sent on time: the test process");
        }
    }
    for (TestPc* pc : all) {
        const GapFound found = LongestGapBesides(*pc, fromUs, toUs, mine[pc]);
        std::printf("[Client] %s: longest pause not of its own making %.0f ms (the Mac sent those frames %.0f ms apart), "
                    "frames %zu\n", pc->name.c_str(), Ms(found.gapUs), Ms(found.sentGapUs), pc->framesBetween(fromUs, toUs));
    }
    std::printf("[Client] pauses over 100 ms of another PC's making: %d; of the test process (every PC at once, the Mac "
                "on time): %d\n", counted, benchWide);
    expect(counted == 0, "no PC's events paused another PC's frames over 100 ms, and the Mac held up none (" +
           std::to_string(counted) + ")");
    for (TestPc* pc : all) pc->rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures == 0 ? "PASSED" : "FAILED", failures);
    return failures == 0 ? 0 : 1;
}

int RunSteady(const std::string& host, uint16_t port, int seconds) {
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    TestPc a(Env("EXDP_PC_NAME", "PC A"), Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    a.rx.connect(host, port);
    expect(WaitFor({ &a }, 20000, [&] { return a.frames() >= 120; }), "PC A shows the display (2 s of frames)");
    const int64_t fromUs = PipelineClock::NowUs();
    std::printf("[Client] PC A streams; measuring for %d s\n", seconds);
    Pause({ &a }, seconds * 1000);
    const int64_t toUs = PipelineClock::NowUs();
    int64_t gapEndUs = 0;
    const int64_t gapUs = a.longestGapUs(fromUs, toUs, &gapEndUs);
    std::printf("[Client] PC A: %zu frames in %.1f s, longest gap %.1f ms (ending %s; measured %s to %s)\n",
                a.framesBetween(fromUs, toUs), Ms(toUs - fromUs) / 1000, Ms(gapUs), WallTime(gapEndUs).c_str(),
                WallTime(fromUs).c_str(), WallTime(toUs).c_str());
    expect(gapUs <= 100'000, "no gap over 100 ms in PC A's frames");
    expect(a.rx.displayElsewhere().where == StreamReceiver::DisplayWhere::Here, "PC A kept the display");
    a.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

} // namespace

/// 1.1, the app's own engine (run-loopback.sh real mode, f1-follow): what the PC
/// gets when its screen's resolution changes, when it is mirrored, and the Dock
int RunFollow(const std::string& host, uint16_t port, const std::string& codeFile) {
    StartWatchdog();
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    a.rx.setScreenSize(1920, 1080, 125);   // its own size on the Mac: 1536 × 864, drawn as Retina (R12)
    a.rx.connect(host, port);
    expect(PairWithCode(a, codeFile, { &a }), "PC A pairs");
    // R12: streamed at the PC's own 1920 × 1080 pixels, which it shows 1:1
    expect(WaitFor({ &a }, 15000, [&] { return a.sized(1920, 1080) && a.frames() >= 30; }),
           "PC A's screen streamed at its pixels, 1920 × 1080");
    auto captured = [&] { return mac.report({ &a })["captured"]; };
    auto modes = [&] { return mac.report({ &a })["modes"]; };
    const std::string first = captured();
    std::printf("[Client] PC A's display: %s, %s\n", first.c_str(), modes().c_str());
    expect(modes().find("1536×864 Retina") != std::string::npos, "PC A's screen: 1536 × 864, Retina");
    // The new size (or the same stream size, its screen another mode), and frames after it, on the same display.
    // minFrames: 20 where screen-content scrolls (a PC's screen); this Mac's own display only changes when
    // something happens to move on it, so there the first frame of the new capture is enough
    auto follows = [&](const char* command, uint32_t w, uint32_t h, const char* mode, const char* what, size_t minFrames = 20) {
        Step(what);
        const int64_t from = PipelineClock::NowUs();
        expect(mac.command({ &a }, command), what);
        const bool sized = WaitFor({ &a }, 8000, [&] {
            const int64_t start = a.startAfter(from);
            return start && a.sized(w, h) && a.firstFrameAfter(start)
                && a.framesBetween(start, PipelineClock::NowUs()) >= minFrames
                && (!mode || modes().find(mode) != std::string::npos);
        });
        std::printf("[Client] %s: %s after %.0f ms (%s; %s)\n", what, sized ? "followed" : "NOT followed",
                    Ms(PipelineClock::NowUs() - from), a.sizeText().c_str(), modes().c_str());
        expect(sized, what);
    };
    // This Mac's own display shown on the 1920 × 1080 PC: as large as fits, its shape kept, 1:1 (R12; it is Retina)
    auto fitted = [](uint32_t w, uint32_t h, uint32_t& fw, uint32_t& fh) {
        const double k = std::min(1920.0 / w, 1080.0 / h);
        fw = static_cast<uint32_t>(std::lround(w * k)) & ~1u;
        fh = static_cast<uint32_t>(std::lround(h * k)) & ~1u;
    };
    follows("resolution PC A|1920x1080", 1920, 1080, "1920×1080 Retina", "1920 × 1080 chosen in the Mac's window (Retina, 2 : 1)");
    expect(captured() == first, "the same display: its windows stay");
    follows("systemsize PC A|1280x720", 1920, 1080, "1280×720 Retina", "1280 × 720 chosen in System Settings (made Retina)");
    follows("resolution PC A|same", 1920, 1080, "1536×864 Retina", "the PC's own size again");
    // Mirrored in System Settings: the Mac's own screen is captured, then its own again
    const std::string own = first.substr(first.find(':') + 1, first.find('>') - first.find(':') - 1);
    Step("System Settings mirrors it");
    int64_t from = PipelineClock::NowUs();
    expect(mac.command({ &a }, "systemmirror PC A|on"), "System Settings mirrors PC A's screen");
    const bool mirrored = WaitFor({ &a }, 8000, [&] {
        const int64_t start = a.startAfter(from);
        return start && a.framesBetween(start, PipelineClock::NowUs()) >= 20
            && captured().find(own + ">" + own) == std::string::npos;
    });
    const std::string whileMirrored = captured();
    std::printf("[Client] mirrored by System Settings: %s, %s\n", a.sizeText().c_str(), whileMirrored.c_str());
    expect(mirrored, "the screen it mirrors is captured, fitted to the PC, with frames");
    follows("systemmirror PC A|off", 1920, 1080, "1536×864 Retina", "mirroring off: its own screen again");
    // Mirror and Extend in the Mac's window
    Step("Mirror");
    from = PipelineClock::NowUs();
    expect(mac.command({ &a }, "mirror on"), "Mirror");
    expect(WaitFor({ &a }, 8000, [&] {
        const int64_t start = a.startAfter(from);
        return start && a.framesBetween(start, PipelineClock::NowUs()) >= 20
            && captured().find(own + ">" + own) == std::string::npos;
    }), "Mirror: PC A shows this Mac's screen");
    std::printf("[Client] Mirror: %s\n", a.sizeText().c_str());
    // Mirror as macOS mirrors: PC A's own screen stays, in this Mac's mirror set (System Settings
    // lists it, with Optimize for); optimized for this Mac, this Mac's display is captured for it
    auto report = mac.report({ &a });
    const std::string macStart = report["macsize"];
    std::printf("[Client] Mirror: %s, %s, this Mac at %s\n", report["mirror"].c_str(), captured().c_str(), macStart.c_str());
    expect(report["mirror"] == "mac<PC A", "Mirror: PC A's own screen mirrors this Mac's display");
    expect(captured().find(own + ">" + own) == std::string::npos, "this Mac's display captured for it");
    auto evenSize = [](const std::string& text, uint32_t& w, uint32_t& h) {
        const auto x = text.find('x');
        if (x == std::string::npos) return false;
        w = static_cast<uint32_t>(std::atoi(text.substr(0, x).c_str())) & ~1u;
        h = static_cast<uint32_t>(std::atoi(text.substr(x + 1).c_str())) & ~1u;
        return w > 0 && h > 0;
    };
    uint32_t macW = 0, macH = 0, fitW = 0, fitH = 0;
    expect(evenSize(macStart, macW, macH), "this Mac's resolution reported");
    fitted(macW, macH, fitW, fitH);
    expect(a.sized(fitW, fitH), "Mirror: this Mac's screen fitted to the PC's pixels, 1:1 between bars");
    // Optimized for the PC: this Mac's display mirrors PC A's screen, which streams at its own size
    follows("optimize PC A", 1920, 1080, "1536×864 Retina", "optimized for PC A: its own size");
    report = mac.report({ &a });
    std::printf("[Client] optimized for PC A: %s, %s, this Mac at %s\n", report["mirror"].c_str(), captured().c_str(),
                report["macsize"].c_str());
    expect(report["mirror"] == "PC A<PC A", "optimized for PC A: its screen leads the mirror set");
    expect(captured().find(own + ">" + own) != std::string::npos, "its own display captured");
    follows("resolution PC A|1920x1080", 1920, 1080, "1920×1080 Retina", "mirrored, optimized for PC A: 1920 × 1080 chosen");
    follows("resolution PC A|same", 1920, 1080, "1536×864 Retina", "and its own size again");
    // Optimized for this Mac again: this Mac's picture, at this Mac's own resolution
    follows("optimize mac", fitW, fitH, nullptr, "optimized for this Mac: this Mac's screen at its resolution", 1);
    report = mac.report({ &a });
    expect(report["mirror"] == "mac<PC A", "this Mac leads the mirror set again");
    expect(report["macsize"] == macStart, "this Mac's display at its own resolution again");
    // This Mac's resolution from the screen's menu (optimized for this Mac): the PC follows
    std::string other;
    std::string sizes = report["macsizes"] + ";";
    for (size_t at = 0, end; (end = sizes.find(';', at)) != std::string::npos; at = end + 1) {
        const std::string size = sizes.substr(at, end - at);
        if (!size.empty() && size != macStart) other = size;   // the largest other one
    }
    std::printf("[Client] this Mac's resolutions: %s\n", report["macsizes"].c_str());
    uint32_t otherW = 0, otherH = 0;
    if (evenSize(other, otherW, otherH)) {
        uint32_t otherFitW = 0, otherFitH = 0;
        fitted(otherW, otherH, otherFitW, otherFitH);   // the same shape: the same size, captured afresh all the same
        follows(("macresolution " + other).c_str(), otherFitW, otherFitH, nullptr, "this Mac's resolution chosen in the screen's menu", 1);
        follows("macresolution own", fitW, fitH, nullptr, "this Mac's own resolution again", 1);
        expect(mac.report({ &a })["macsize"] == macStart, "this Mac's display at its own resolution");
    } else {
        expect(false, "this Mac offers another resolution");
    }
    follows("mirror off", 1920, 1080, "1536×864 Retina", "Extend: its own screen again");
    expect(mac.report({ &a })["mirror"].empty(), "Extend: no PC's screen in this Mac's mirror set");
    // The Dock: the pointer to the bottom of A's screen, then nothing more from the PC
    Step("the Dock");
    const std::string before = mac.report({ &a })["dock"];
    const int64_t dockFromUs = PipelineClock::NowUs();
    for (int i = 0; i <= 12; i++) {
        exdp::InputEventPayload move{};
        move.eventType = static_cast<uint8_t>(exdp::InputEventType::MouseMove);
        move.x = 0.5f;
        move.y = 0.5f + 0.5f * static_cast<float>(i) / 12.0f;
        a.rx.sendInputEvent(move);
        Pause({ &a }, 16);
    }
    std::string dock, where;
    const bool came = WaitFor({ &a }, 5000, [&] {
        auto r = mac.report({ &a });
        dock = r["dock"];
        where = r["pointer"];
        return dock == "PC A";
    });
    std::printf("[Client] the pointer and the Dock's windows: %s\n", where.c_str());
    // Up to 1.1.1 the Dock stayed on this Mac's screen in every run: macOS brings it to no screen
    // that is being captured (`tools/screens-bench.sh dockfull`). 1.1.2 pauses A's capture while
    // it comes (DockPause). While an app is full screen on this Mac's screen nothing brings it
    // (`dockfull`, `dockhid`): then only noted.
    const std::string space = mac.report({ &a })["macspace"];
    std::printf("[Client] the Dock: on %s before, on %s after the pointer rested at the bottom (this Mac's screen: %s)\n",
                before.c_str(), dock.c_str(), space.c_str());
    if (space == "desktop") {
        expect(came, "the Dock comes to A's screen when its pointer rests at the bottom (its capture paused meanwhile)");
    } else if (!came) {
        std::printf("[Client] noted, not counted: an app is full screen on this Mac's screen, macOS keeps the Dock there\n");
    }
    // Its picture goes on after the pause (screen-content keeps scrolling A's screen), and stood still only a moment
    const int64_t afterDockUs = PipelineClock::NowUs();
    const bool goesOn = WaitFor({ &a }, 3000, [&] { return a.framesBetween(afterDockUs, PipelineClock::NowUs()) >= 20; });
    const int64_t stillUs = a.longestGapUs(dockFromUs, PipelineClock::NowUs());
    std::printf("[Client] the picture after the Dock: %s; it stood still at most %.0f ms meanwhile\n",
                goesOn ? "goes on" : "STOPPED", Ms(stillUs));
    expect(goesOn, "PC A's picture goes on after the Dock's pause");
    if (came) expect(stillUs < 1'000'000, "PC A's picture stood still less than a second for the Dock");
    exdp::InputEventPayload middle{};
    middle.eventType = static_cast<uint8_t>(exdp::InputEventType::MouseMove);
    middle.x = middle.y = 0.5f;
    a.rx.sendInputEvent(middle);
    Pause({ &a }, 300);
    a.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

/// Pairing with the Mac's password (run-loopback.sh, p1-password)
int RunPassword(const std::string& host, uint16_t port, const std::string& codeFile) {
    StartWatchdog();
    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    using Ask = StreamReceiver::PasswordAsk;
    MacUser mac{ Env("EXDP_MAC_COMMAND_FILE_WIN"), Env("EXDP_MAC_REPORT_FILE_WIN") };
    const char* const kPassword = "sesame street";
    std::remove(codeFile.c_str());

    // 1. No password on the Mac, pairing closed: as before
    TestPc a("PC A", Env("EXDP_PC_DIR"), exdp::UDP_PORT);
    a.rx.connect(host, port);
    expect(WaitFor({ &a }, 8000, [&] { return a.rx.pairingClosed(); }), "without a password the Mac says: pairing is closed");
    expect(a.rx.passwordAsked() == Ask::None, "and asks for none");

    // 2. A password: the new PC is asked for it; nothing shows on the Mac
    Step("a password is set");
    expect(mac.command({ &a }, std::string("password ") + kPassword), "the Mac's user sets a password");
    const int attemptsBefore = Count(mac.report({ &a }), "unknownAttempts");
    a.rx.retryPairing();
    expect(WaitFor({ &a }, 8000, [&] { return a.rx.passwordAsked() == Ask::Needed; }), "PC A is asked for the password");
    const uint32_t connections = a.rx.connectionCount();
    Pause({ &a }, 1500);
    expect(a.rx.connectionCount() == connections, "it waits for its user without trying again");
    auto said = mac.report({ &a });
    expect(Count(said, "requests") == 0 && Count(said, "unknownAttempts") == attemptsBefore, "the Mac shows nothing");

    // 3. A wrong one, then the right one
    Step("a wrong password, then the right one");
    a.rx.submitPassword("sesame");
    expect(WaitFor({ &a }, 8000, [&] { return a.rx.passwordAsked() == Ask::Wrong; }), "a wrong password is said to be wrong");
    expect(!a.rx.isSecure() && a.pm.pairedMacs().empty() && mac.report({ &a })["paired"].empty(), "and pairs nothing");
    const int64_t typedUs = PipelineClock::NowUs();
    a.rx.submitPassword(std::string("  ") + kPassword + " ");   // spaces around it do not matter
    const bool in = WaitFor({ &a }, 8000, [&] { return a.rx.isSecure(); });
    std::printf("[Client] the right password: %s after %.0f ms\n", in ? "paired" : "NOT paired", Ms(PipelineClock::NowUs() - typedUs));
    expect(in, "the right password pairs it");
    expect(WaitFor({ &a }, 8000, [&] { return a.frames() >= 60; }), "and it shows its screen");
    said = mac.report({ &a });
    expect(Contains(said["paired"], "PC A|") && Count(said, "requests") == 0, "the Mac has it as a paired PC, without a click");
    expect(a.pm.pairedMacs().size() == 1 && a.pm.pairedMacs()[0].name == "Loopback Mac", "and PC A has the Mac");

    // 4. It comes back without the password
    Step("back without the password");
    a.rx.disconnect();
    a.rx.connect(host, port);
    expect(WaitFor({ &a }, 8000, [&] { return a.rx.isSecure(); }), "it connects again");
    expect(a.rx.passwordAsked() == Ask::None, "without being asked");
    const size_t framesBefore = a.frames();
    expect(WaitFor({ &a }, 8000, [&] { return a.frames() >= framesBefore + 60; }), "and shows its screen");
    const int64_t watchUs = PipelineClock::NowUs();

    // 5. A PC before passwords: as before. "Pair a new PC…" still means a code, also for a new PC
    Step("a PC before passwords");
    TestPc b("PC B", Env("EXDP_PC_B_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 2));
    b.rx.setPasswordPairing(false);
    b.rx.connect(host, port);
    expect(WaitFor({ &a, &b }, 8000, [&] { return b.rx.pairingClosed(); }), "a PC before passwords hears: pairing is closed");
    expect(OpenPairing(Env("EXDP_OPEN_PAIRING_FILE_WIN")), "Pair a new PC…");
    TestPc c("PC C", Env("EXDP_PC_C_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 3));
    c.rx.connect(host, port);
    expect(PairWithCode(c, codeFile, { &a, &c }), "with pairing open, a new PC pairs with the code");
    c.rx.disconnect();
    b.rx.disconnect();

    // 6. Which Mac is this (WHO): its name and ID, and nothing shows
    Step("WHO");
    const int unknownBefore = Count(mac.report({ &a }), "unknownAttempts");
    exdp::MacIdentity who;
    const bool told = AskWho(host, port, 3000, who) == WhoAnswer::Mac;   // as the list asks a Mac on another network
    std::printf("[Client] WHO: %s\n", told ? (who.name + ", app " + who.appVersion).c_str() : "no answer");
    expect(told && who.hasId && who.name == "Loopback Mac" && (who.features & exdp::MAC_FEATURE_PASSWORD) != 0,
           "the Mac says which one it is, and that it has a password");
    expect(a.pm.pairedMacs().size() == 1 && exdp::MacIdToHex(who.id) == a.pm.pairedMacs()[0].macId, "with its ID");
    expect(Count(mac.report({ &a }), "unknownAttempts") == unknownBefore, "nothing shows on the Mac");
    exdp::MacIdentity nobody;
    expect(AskWho(host, 19899, 1500, nobody) == WhoAnswer::Nobody, "where nothing listens: nobody");

    // 7. Five wrong ones: none is taken for a while, not even the right one
    Step("wrong passwords");
    TestPc d("PC D", Env("EXDP_PC_D_DIR"), static_cast<uint16_t>(exdp::UDP_PORT + 4));
    d.rx.connect(host, port);
    expect(WaitFor({ &a, &d }, 8000, [&] { return d.rx.passwordAsked() == Ask::Needed; }), "PC D is asked");
    int wrong = 0;
    bool closed = false;
    for (int i = 0; i < 8 && !closed; i++) {
        Step("wrong passwords: one more");
        d.rx.submitPassword("guess number " + std::to_string(i));
        if (!WaitFor({ &a, &d }, 15000, [&] { return d.rx.passwordAsked() != Ask::None; })) break;
        if (d.rx.passwordAsked() == Ask::Wrong) wrong++;
        closed = d.rx.passwordAsked() == Ask::TooMany;
    }
    std::printf("[Client] wrong passwords: %d, then %s\n", wrong, closed ? "none is taken" : "STILL TAKEN");
    expect(closed && wrong == 5, "after five wrong ones the Mac takes none");
    Step("wrong passwords: the right one now");
    d.rx.submitPassword(kPassword);
    expect(WaitFor({ &a, &d }, 15000, [&] { return d.rx.passwordAsked() == Ask::TooMany; }), "not even the right one");
    expect(Contains(mac.report({ &a })["notice"], "Too many wrong passwords"), "the Mac's user is told");

    // 8. The password removed: as in 1
    Step("the password is removed");
    expect(mac.command({ &a, &d }, "password"), "the Mac's user removes the password");
    d.rx.submitPassword(kPassword);
    expect(WaitFor({ &a, &d }, 15000, [&] { return d.rx.pairingClosed(); }), "then: pairing is closed");

    const int64_t gapUs = a.longestGapUs(watchUs, PipelineClock::NowUs());
    std::printf("[Client] PC A's longest gap meanwhile: %.0f ms\n", Ms(gapUs));
    expect(a.rx.isSecure() && gapUs < 100'000, "PC A's picture did not wait for any of it");
    Step("the end");
    d.rx.disconnect();
    a.rx.disconnect();
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}

int main(int argc, char** argv) {
    std::string host = argc > 1 ? argv[1] : "127.0.0.1";
    uint16_t port = exdp::TCP_PORT;
    if (host.find(':') != std::string::npos) {   // through the proxy (D2)
        port = static_cast<uint16_t>(atoi(host.c_str() + host.find(':') + 1));
        host = host.substr(0, host.find(':'));
    }
    int seconds = argc > 2 ? atoi(argv[2]) : 15;
    std::string codeFile = argc > 3 ? argv[3] : "code.txt";
    const std::string mode = argc > 4 ? argv[4] : "pair";
    const bool tampered = mode == "tampered-id" || mode == "stripped" || mode == "stripped-hello";
    const bool pretender = mode == "pretend-new" || mode == "pretend-key";   // D3
    const bool sayYes = mode == "impostor" || mode == "mac-forgot";            // to "pair again?"
    const char* expectIdEnv = std::getenv("EXDP_EXPECT_MAC_ID");
    const bool expectMacId = !(expectIdEnv && std::string(expectIdEnv) == "0");
    const char* nameEnv = std::getenv("EXDP_EXPECT_MAC_NAME");
    const std::string expectedName = nameEnv ? nameEnv : "Loopback Mac";
    const char* recordsEnv = std::getenv("EXDP_EXPECT_RECORDS");
    const int expectedRecords = recordsEnv ? atoi(recordsEnv) : -1;
    const bool streams = mode != "rejected" && !tampered && !pretender;
    const bool lossy = mode == "lossy" || mode == "lossy-nofec";
    const bool repair = mode != "lossy-nofec";             // parity + pacing asked for
    const bool narrow = mode == "narrow" || mode == "narrow-tiers";
    const bool pauses = mode == "pauses";
    const uint32_t screenHz = mode == "fps120" ? 120 : 60;  // what RECEIVER_CAPS says
    const bool drowning = mode == "narrow-tiers";   // the old tiers drown the narrow link: that is the comparison
    setvbuf(stdout, nullptr, _IONBF, 0);
    Log::Init("", LogLevel::Info);
    if (mode == "d4-handoff") return RunHandoff(host, port);         // DEVICES.md D4
    if (mode == "d4-steady") return RunSteady(host, port, seconds);
    if (mode == "d4-reconnect") return RunReconnect(host, port);
    if (mode == "d5-pairing") return RunPairingTimes(host, port, codeFile);
    if (mode == "d6-rights") return RunDeviceRights(host, port, codeFile);   // DEVICES.md D6
    if (mode == "d6-restart") return RunAfterRestart(host, port);
    if (mode == "d7-address") return RunAddresses(host, port, codeFile);   // DEVICES.md D7
    if (mode == "d8-ports") return RunPorts(host, port, codeFile);         // DEVICES.md D8
    if (mode == "d8-two-by-two") return RunTwoByTwo(host, port, codeFile);
    if (mode == "d9-attacks") return RunAttacks(host, port, codeFile);   // DEVICES.md D9
    if (mode == "s2-screens") return RunScreens(host, port, codeFile);   // SCREENS.md S2
    if (mode == "s2-full") return RunScreensFull(host, port, codeFile);
    if (mode == "s3-control") return RunControl(host, port, codeFile);   // SCREENS.md S3
    if (mode == "s4-watch") return RunWatch(host, port, codeFile);       // SCREENS.md S4
    if (mode == "s5-hub") return RunHub(host, port, codeFile);           // SCREENS.md S5
    if (mode == "s5-awake") return RunAwake(host, port, codeFile);
    if (mode == "s5-display-sleep") return RunDisplaySleep(host, port, codeFile);
    if (mode == "s6-two-monitors") return RunTwoMonitors(host, port, codeFile);   // SCREENS.md S6
    if (mode == "s7-soak") return RunSoak(host, port, codeFile);         // SCREENS.md S7
    if (mode == "p1-password") return RunPassword(host, port, codeFile);
    if (mode == "f1-follow") return RunFollow(host, port, codeFile);

    PairingManager pm(Env("EXDP_PC_DIR"));   // "": next to the .exe
    pm.initialize();
    if (mode == "impostor") {
        // A wrong key for every Mac this PC knows (the Mac knows the device ID)
        for (PairedMac mac : pm.pairedMacs()) {
            mac.key = std::vector<uint8_t>(32, 0x42);
            pm.savePairing(mac);
        }
    }
    if (mode == "forget-paired") {
        const char* forgetName = std::getenv("EXDP_FORGET_NAME");
        for (const PairedMac& mac : pm.pairedMacs()) {
            if (forgetName && mac.name == forgetName) {
                std::printf("[Client] forgetting %s\n", mac.name.c_str());
                pm.forget(mac.macId, "");
            }
        }
    }
    const std::vector<PairedMac> recordsBefore = pm.pairedMacs();   // D3: what nobody may delete
    StreamReceiver rx;
    rx.setPairingManager(&pm);
    if (!Env("EXDP_PC_NAME").empty()) rx.setReceiverName(Env("EXDP_PC_NAME"));   // D4: another PC
    if (!Env("EXDP_UDP_PORT").empty()) rx.setUdpPort(static_cast<uint16_t>(atoi(Env("EXDP_UDP_PORT").c_str())));

    std::mutex m;
    std::vector<FrameTimeline> frames;
    size_t badStartCodes = 0, keyframes = 0;
    KeyframeGate gate;                       // as in ReceiverApp::decodePending
    int64_t firstFrameUs = 0, lostAtUs = 0, recoveryAskedUs = 0, recoveredUs = 0;
    uint64_t heldAfterLoss = 0;
    VideoColor streamColor;
    int keyframesWithSps = 0;
    rx.setFrameCallback([&](const uint8_t* d, size_t n, const FrameTimeline& t) {
        std::lock_guard<std::mutex> lock(m);
        if (n < 5 || d[0] != 0 || d[1] != 0 || d[2] != 0 || d[3] != 1) badStartCodes++;
        if (t.keyframe) keyframes++;
        if (t.keyframe && FindSpsColor(d, n, streamColor)) keyframesWithSps++;
        FrameTimeline copy = t;
        copy.decodeStartUs = copy.decodeEndUs = copy.presentUs = t.completeUs;   // no decoder here
        frames.push_back(copy);

        if (!firstFrameUs) firstFrameUs = t.completeUs;
        if (!lostAtUs && !t.keyframe && t.completeUs - firstFrameUs > 12'000'000) {
            lostAtUs = t.completeUs;         // never reaches the gate: lost on the way
            return;
        }
        const uint64_t heldBefore = gate.framesHeld();
        gate.admit(t.frameSequence, t.hasSenderTiming, t.keyframe, t.completeUs);
        if (lostAtUs && !recoveredUs) {
            heldAfterLoss += gate.framesHeld() - heldBefore;
            if (t.keyframe && recoveryAskedUs) recoveredUs = t.completeUs;
        }
    });
    bool streamStarted = false;
    rx.setStreamInfoCallback([&](uint32_t w, uint32_t h, uint32_t fps) {
        std::printf("[Client] START_STREAM %ux%u @ %u\n", w, h, fps);
        std::lock_guard<std::mutex> lock(m);
        gate.reset();                        // new stream, new decoder
        streamStarted = true;
    });

    // Pointer drawn here: every message must parse
    const bool askPointer = mode != "wrongcode";
    std::vector<PointerShape> shapes;
    std::vector<PointerPosition> positions;
    int malformedPointer = 0;
    int pointerRequests = askPointer ? 1 : 0;
    rx.setReceiverCaps((askPointer ? exdp::CAP_LOCAL_CURSOR : 0) |
                       (repair ? exdp::CAP_PARITY | exdp::CAP_PACING : 0), screenHz);
    if (lossy) rx.simulateLoss(1.0, 1);
    if (narrow) rx.simulateLink(8000, 200);
    if (pauses) rx.simulateLink(100000, 200, 1000, 100);
    rx.enableRateFeedback(mode != "narrow-tiers");
    struct RateSample { double sinceStartS, targetMbps, queueMs; uint64_t lost; };
    std::vector<RateSample> rateSamples;
    int64_t lastRateSampleUs = 0;
    rx.setPointerCallbacks(
        [&](const uint8_t* d, size_t n) {
            std::lock_guard<std::mutex> lock(m);
            PointerShape shape;
            if (ParsePointerShape(d, n, shape)) shapes.push_back(std::move(shape)); else malformedPointer++;
        },
        [&](const uint8_t* d, size_t n) {
            std::lock_guard<std::mutex> lock(m);
            PointerPosition p;
            if (ParsePointerPosition(d, n, p)) positions.push_back(p); else malformedPointer++;
        });
    rx.connect(host, port);

    int codeRequests = 0;
    int pairAgainQuestions = 0;
    StreamReceiver::PairAgainReason lastReason = StreamReceiver::PairAgainReason::MacForgotUs;
    int64_t streamStartUs = 0;
    int pointerToggle = 0;
    int64_t end = PipelineClock::NowUs() + (int64_t)seconds * 1000000;
    while (PipelineClock::NowUs() < end) {
        StreamReceiver::PairAgainRequest question;
        if (rx.pairAgainPending(question)) {
            if (pairAgainQuestions++ == 0) {
                std::printf("[Client] asked to pair again (%s)%s\n",
                            question.reason == StreamReceiver::PairAgainReason::MacForgotUs ? "the Mac does not know this PC"
                            : question.reason == StreamReceiver::PairAgainReason::KeyRefused ? "the Mac refused the key"
                                                                                              : "no key here",
                            sayYes ? ": yes" : ": no answer");
            }
            lastReason = question.reason;
            if (sayYes) rx.pairAgain();
        }
        uint32_t req = 0;
        if (rx.takeCodeRequest(req)) {
            codeRequests++;
            std::string code;
            for (int i = 0; i < 100 && code.empty(); i++) {
                std::ifstream f(codeFile);
                std::getline(f, code);
                if (code.empty()) Sleep(50);
            }
            std::remove(codeFile.c_str());   // the next request must wait for a new code
            if (mode == "wrongcode" && codeRequests == 1 && code.size() == 6) {
                code[5] = code[5] == '9' ? '0' : static_cast<char>(code[5] + 1);   // one digit off
            }
            auto result = rx.submitVerificationCode(req, code);
            if (codeRequests <= 3) {   // through the tampering proxy it repeats all run long
                std::printf("[Client] typed the code: %s\n",
                            result == StreamReceiver::CodeResult::Sent ? "verified"
                            : result == StreamReceiver::CodeResult::Mismatch ? "mismatch (refused)" : "expired");
            }
        }
        // What the Mac aims for and how long the queue is, every 100 ms
        if (streamStartUs && PipelineClock::NowUs() - lastRateSampleUs >= 100'000) {
            lastRateSampleUs = PipelineClock::NowUs();
            const SenderSample sample = rx.senderStats();
            const auto now = rx.getStats();
            rateSamples.push_back({ (lastRateSampleUs - streamStartUs) / 1e6, sample.valid ? sample.targetMbps : 0,
                                    now.queuingDelayUs / 1000.0, now.packetsLost });
        }
        // Ask while the gate waits for a keyframe: at once, then every 250 ms
        bool askKeyframe = false;
        {
            std::lock_guard<std::mutex> lock(m);
            askKeyframe = streamStarted && gate.shouldRequestKeyframe(PipelineClock::NowUs());
            if (askKeyframe && lostAtUs && !recoveryAskedUs) recoveryAskedUs = PipelineClock::NowUs();
        }
        if (askKeyframe) rx.requestKeyframe();
        // Paired run: F4 off and on again, sent at once over the running session
        if (streamStarted && !streamStartUs) streamStartUs = PipelineClock::NowUs();
        const int64_t sinceStartUs = streamStartUs ? PipelineClock::NowUs() - streamStartUs : 0;
        if (mode == "paired" && pointerToggle == 0 && sinceStartUs > 5'000'000) {
            rx.setReceiverCaps(exdp::CAP_PARITY | exdp::CAP_PACING, screenHz);
            pointerToggle = 1;
        } else if (mode == "paired" && pointerToggle == 1 && sinceStartUs > 6'000'000) {
            rx.setReceiverCaps(exdp::CAP_LOCAL_CURSOR | exdp::CAP_PARITY | exdp::CAP_PACING, screenHz);
            pointerToggle = 2;
            pointerRequests++;
        }
        Sleep(20);
    }

    ClockSync::Estimate sync = rx.clockEstimate();
    SenderSample mac = rx.senderStats();
    StreamReceiver::Stats st = rx.getStats();
    bool secure = rx.isSecure();
    std::string userMessage = rx.takeUserMessage();
    auto finalState = rx.getState();
    rx.disconnect();

    RollingSamples encode(100000), network(100000);
    size_t withTiming = 0;
    for (auto& t : frames) {
        if (!t.hasSenderTiming) continue;
        withTiming++;
        StageTimes s = ComputeStageTimes(t, sync);
        if (s[(size_t)Stage::Encode] >= 0) encode.add(s[(size_t)Stage::Encode]);
        if (s[(size_t)Stage::Network] >= 0) network.add(s[(size_t)Stage::Network]);
    }
    std::printf("[Client] RESULT frames=%zu timing=%zu keyframes=%zu badStartCodes=%zu expected=%llu "
                "lost=%llu codeRequests=%d secure=%d paired=%d\n",
                frames.size(), withTiming, keyframes, badStartCodes, (unsigned long long)st.framesExpected,
                (unsigned long long)st.packetsLost, codeRequests, secure, !pm.pairedMacs().empty());
    std::printf("[Client] encode avg %.2f ms, network avg %.2f ms, RTT %.2f ms, clock +/-%.2f ms, "
                "Mac stats %s (encode %.0f FPS, HW %d)\n",
                encode.summary().avgMs, network.summary().avgMs, sync.smoothedRttMs, sync.errorBoundMs,
                mac.valid ? "ok" : "missing", mac.encodeFps, mac.hardwareEncoder);

    // The scripted path: the last 101 positions (diagonal, then off-display)
    bool scriptedPath = positions.size() >= 101 && !positions.back().visible;
    for (size_t i = 0; scriptedPath && i < 100; i++) {
        const PointerPosition& p = positions[positions.size() - 101 + i];
        const float t = static_cast<float>(i) / 99.0f;
        scriptedPath = p.visible && std::fabs(p.x - t) < 1e-6f && std::fabs(p.y - t) < 1e-6f;
    }
    // The scripted arrow (the last image) must arrive with its opaque body. The
    // real pointer's image shows whatever the Mac's pointer looks like at that
    // moment (hidden while someone types, an app's own cursor): only noted.
    bool shapesDrawable = !shapes.empty();
    for (size_t n = 0; n < shapes.size(); n++) {
        const PointerShape& s = shapes[n];
        bool opaque = false;
        for (size_t i = 3; i < s.bgra.size(); i += 4) opaque = opaque || s.bgra[i] == 255;
        if (n + 1 == shapes.size()) {
            shapesDrawable = shapesDrawable && opaque && s.scale > 0;
        } else {
            shapesDrawable = shapesDrawable && s.scale > 0;
            if (!opaque) std::printf("[Client] note: the real pointer's image %zu has no opaque pixel (hidden or faint)\n", n + 1);
        }
    }
    if (!shapes.empty()) {
        const PointerShape& last = shapes.back();
        std::printf("[Client] pointer: %zu shapes (last %dx%d, hot spot %d,%d, scale %.2f), %zu positions, "
                    "%d malformed, asked %d time(s)\n", shapes.size(), last.width, last.height,
                    last.hotspotX, last.hotspotY, last.scale, positions.size(), malformedPointer, pointerRequests);
    } else {
        std::printf("[Client] pointer: no shapes, %zu positions, asked %d time(s)\n", positions.size(), pointerRequests);
    }

    // Pacing: how long a frame of 10+ packets takes to arrive, first to last packet
    double spreadSumUs = 0;
    size_t spreadFrames = 0;
    for (const FrameTimeline& t : frames) {
        if (t.bytes < 10 * exdp::MAX_FRAGMENT_PAYLOAD) continue;
        spreadSumUs += static_cast<double>(t.completeUs - t.firstPacketUs);
        spreadFrames++;
    }
    const double spreadUs = spreadFrames ? spreadSumUs / spreadFrames : 0;
    const double lossPercent = st.packetsReceived + st.packetsLost
        ? 100.0 * st.packetsLost / (st.packetsReceived + st.packetsLost) : 0;
    const double delivered = st.framesExpected ? 100.0 * frames.size() / st.framesExpected : 0;
    std::printf("[Client] loss repair: %.2f%% of packets lost, %llu rebuilt from %llu parity packets "
                "(%llu frames saved), %.1f%% of frames arrived; Mac paces frames over %.0f us "
                "(10+ packet frames arrive here over %.0f us)\n",
                lossPercent, (unsigned long long)st.fragmentsRebuilt, (unsigned long long)st.parityPackets,
                (unsigned long long)st.framesRebuilt, delivered, mac.pacingSpreadUs, spreadUs);
    double belowLinkS = -1, queueSum = 0, startTarget = 0, endTarget = 0, lowestTarget = 0;
    size_t queueN = 0;
    uint64_t lostAtStart = 0;                            // packets lost in the first 2 s
    for (const RateSample& r : rateSamples) {
        if (r.sinceStartS <= 2.0) lostAtStart = r.lost;
        if (r.targetMbps > 0 && startTarget == 0) startTarget = r.targetMbps;
        if (r.targetMbps > 0) endTarget = r.targetMbps;
        if (r.targetMbps > 0 && (lowestTarget == 0 || r.targetMbps < lowestTarget)) lowestTarget = r.targetMbps;
        if (belowLinkS < 0 && r.targetMbps > 0 && r.targetMbps <= 8.0) belowLinkS = r.sinceStartS;
        if (r.sinceStartS >= seconds - 12) { queueSum += r.queueMs; queueN++; }
    }
    const double queueAvgMs = queueN ? queueSum / queueN : 0;
    if (narrow || pauses) {
        std::string timeline;
        double nextS = 0;
        for (const RateSample& r : rateSamples) {
            if (r.sinceStartS < nextS) continue;
            char item[48];
            snprintf(item, sizeof(item), " %.0fs:%.1f/%.0fms", r.sinceStartS, r.targetMbps, r.queueMs);
            timeline += item;
            nextS += 2;
        }
        std::printf("[Client] timeline (s:Mbps/queue):%s\n", timeline.c_str());
    }
    if (pauses) {
        std::printf("[Client] radio pauses (100 ms every second, 100 Mbps link, idle desktop): Mac target %.1f -> %.1f Mbps, "
                    "lowest %.1f, the encoder sent %.1f Mbps; %.1f%% of frames arrived\n",
                    startTarget, endTarget, lowestTarget, mac.encoderMbps, delivered);
    }
    if (narrow) {
        std::printf("[Client] narrow link 8 Mbps: Mac target %.1f -> %.1f Mbps, below the link after %.1f s; "
                    "queue %.1f ms on average in the last 10 s; %.1f%% of frames arrived; "
                    "packets lost: %llu in the first 2 s, %llu after\n",
                    startTarget, endTarget, belowLinkS, queueAvgMs, delivered, (unsigned long long)lostAtStart,
                    (unsigned long long)(st.packetsLost - lostAtStart));
    }
    std::printf("[Client] colours: %d of %zu keyframes carry an SPS, it says %s\n",
                keyframesWithSps, keyframes, keyframesWithSps ? VideoColorName(streamColor, 720) : "-");
    const int64_t recoveryUs = recoveredUs && recoveryAskedUs ? recoveredUs - recoveryAskedUs : -1;
    std::printf("[Client] keyframes: %zu received, %llu asked for; frame lost on purpose: %s, "
                "keyframe after %.1f ms, %llu frames held meanwhile\n",
                keyframes, (unsigned long long)gate.requests(), lostAtUs ? "yes" : "no",
                recoveryUs >= 0 ? recoveryUs / 1000.0 : -1.0, (unsigned long long)heldAfterLoss);

    // Step 7: how far apart the Mac captured frames (median step, last 10 s)
    double frameSpacingMs = 0;
    {
        std::vector<double> steps;
        for (size_t i = 1; i < frames.size(); i++) {
            const FrameTimeline& a = frames[i - 1];
            const FrameTimeline& b = frames[i];
            if (!a.captureTimeValid || !b.captureTimeValid || b.captureUs <= a.captureUs) continue;
            if (b.completeUs < frames.back().completeUs - 10'000'000) continue;
            steps.push_back((b.captureUs - a.captureUs) / 1000.0);
        }
        if (!steps.empty()) {
            std::nth_element(steps.begin(), steps.begin() + steps.size() / 2, steps.end());
            frameSpacingMs = steps[steps.size() / 2];
        }
        std::printf("[Client] frame rate: screen %u Hz told, frames captured %.2f ms apart, Mac captures %.0f FPS, "
                    "encodes %.0f FPS\n", screenHz, frameSpacingMs, mac.captureFps, mac.encodeFps);
    }

    int failures = 0;
    auto expect = [&](bool c, const char* what) { if (!c) { failures++; std::printf("  FAIL: %s\n", what); } };
    const exdp::MacIdentity macIdentity = rx.macIdentity();
    std::printf("[Client] Mac identity: %s, %s, name '%s', Macs paired: %s\n",
                macIdentity.hasId ? ("ID " + exdp::MacIdToHex(macIdentity.id).substr(0, 8) + "…").c_str() : "no ID",
                rx.macIdentityVerified() ? "verified" : "not verified", macIdentity.name.c_str(),
                std::to_string(pm.pairedMacs().size()).c_str());
    if (expectedRecords >= 0) {
        expect(static_cast<int>(pm.pairedMacs().size()) == expectedRecords, "the number of paired Macs afterwards");
    }
    auto keyOf = [](const std::vector<PairedMac>& macs, const std::string& id) {
        for (const PairedMac& mac : macs) if (mac.macId == id) return mac.key;
        return std::vector<uint8_t>();
    };
    const std::string claimedId = macIdentity.hasId ? exdp::MacIdToHex(macIdentity.id) : std::string();
    if (pretender) {
        // D3: a pretender with A's ID gets nothing, and A's record stays
        expect(!secure && frames.empty(), "no session for a Mac with A's ID but not A's key");
        expect(codeRequests == 0, "no code asked: the user was asked first, and said nothing");
        expect(pairAgainQuestions > 0, "the user was asked whether to pair again");
        expect(lastReason == (mode == "pretend-new" ? StreamReceiver::PairAgainReason::MacForgotUs
                                                    : StreamReceiver::PairAgainReason::KeyRefused),
               "the right question");
        expect(!claimedId.empty() && !keyOf(recordsBefore, claimedId).empty() &&
               keyOf(pm.pairedMacs(), claimedId) == keyOf(recordsBefore, claimedId),
               "A's record and key are still there");
        std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
        return failures ? 1 : 0;
    }
    if (tampered) {
        // D2: changed on the way, so the two sides hashed different bytes
        std::printf("[Client] %d code(s) asked through the proxy, none accepted\n", codeRequests);
        expect(!secure, "no session through the tampering proxy");
        expect(frames.empty(), "no video without authentication");
        expect(!rx.macIdentityVerified(), "the Mac's identity was never verified");
        if (mode == "stripped-hello") {
            expect(codeRequests == 0, "no code asked: the missing ID is noticed before");
        } else {
            expect(codeRequests >= 1, "codes asked, and each refused (they differ on the two screens)");
            expect(pm.pairedMacs().empty(), "nothing paired");
        }
        std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
        return failures ? 1 : 0;
    }
    if (mode == "rejected") {
        expect(!secure, "no session after the Mac rejected");
        expect(frames.empty(), "no video without authentication");
        expect(codeRequests == 1, "one code asked");
        expect(userMessage.find("rejected") != std::string::npos, "user told the pairing was rejected");
        expect(finalState == StreamReceiver::State::Disconnected, "stopped retrying");
        std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
        return failures ? 1 : 0;
    }
    expect(secure, "session authenticated and encrypted");
    expect(!pm.pairedMacs().empty(), "pairing key stored");
    if (expectMacId) {   // D2
        expect(macIdentity.hasId && rx.macIdentityVerified(), "the Mac's ID came in the handshake and is verified");
        expect(macIdentity.name == expectedName, "the Mac's chosen name came with it");
        expect(macIdentity.hasId && !keyOf(pm.pairedMacs(), claimedId).empty(), "the Mac's ID is stored with the pairing");
    } else {
        expect(!macIdentity.hasId && !keyOf(pm.pairedMacs(), "").empty(), "a Mac app from before D2: no ID, still connects");
    }
    if (mode == "mac-forgot") {   // D3
        expect(pairAgainQuestions > 0 && lastReason == StreamReceiver::PairAgainReason::MacForgotUs,
               "asked first: the Mac no longer knows this PC");
        expect(keyOf(pm.pairedMacs(), claimedId) != keyOf(recordsBefore, claimedId), "the new pairing replaced the old key");
    }
    if (mode == "impostor") expect(pairAgainQuestions > 0, "asked before pairing again (the key was refused)");
    if (mode == "pair" || mode == "impostor" || mode == "mac-forgot") {
        expect(codeRequests == 1, "exactly one verification code asked");
    }
    if (mode == "paired" || mode == "forget-paired") expect(codeRequests == 0, "no code asked (already paired)");
    if (mode == "wrongcode") expect(codeRequests == 2, "wrong code refused, a new code issued");
    // A drowning link delivers few frames, and keyframes (the largest) rarely complete
    if (!drowning && !pauses) {
        if (screenHz == 120) {
            expect(streams && frames.size() > (size_t)(seconds - 8) * 80, "encrypted frames received (~120 FPS)");
        } else {
            expect(streams && frames.size() > (size_t)(seconds - 8) * 40, "encrypted frames received (~60 FPS)");
        }
        expect(keyframes >= 2, "keyframes on request: stream start and after the lost frame");
    }
    // Step 7: the Mac streams at what this screen shows
    if (streams && screenHz == 120) {
        expect(frameSpacingMs > 7.0 && frameSpacingMs < 9.5, "frames captured ~8.3 ms apart (120 FPS)");
        expect(mac.captureFps >= 100 && mac.encodeFps >= 100, "the Mac captures and encodes at ~120 FPS");
    } else if (streams) {
        expect(frames.size() < (size_t)seconds * 66, "no more than ~60 FPS for a 60 Hz screen");
    }
    expect(withTiming == frames.size(), "every frame carries the timing prefix");
    expect(badStartCodes == 0, "decrypted frames start with an H.264 start code");
    // Every KEYFRAME_REQ the receiver sent (the gate's, and its own after a lost frame)
    expect(keyframes <= st.keyframeRequests + 1, "no periodic keyframes (one per second before)");
    if (!lossy && !narrow && !pauses) {   // under simulated loss the gate is busy with other gaps
        expect(lostAtUs > 0 && recoveryAskedUs > lostAtUs && recoveryAskedUs - lostAtUs < 100'000,
               "the missing frame was noticed and a keyframe asked for at once");
        expect(recoveryUs >= 0 && recoveryUs < 300'000, "the Mac's keyframe arrived within 300 ms");
    }
    expect(keyframesWithSps == static_cast<int>(keyframes), "every keyframe starts with an SPS");
    if (!drowning || keyframesWithSps > 0) {
        expect(streamColor.fullRange && streamColor.matrix == 1, "the stream says full-range BT.709 (what the shader uses)");
    }
    if (!lossy && !narrow) expect(st.packetsLost == 0, "no packet lost or rejected on localhost");
    if (pauses) {
        expect(lowestTarget >= startTarget * 0.6, "radio pauses do not collapse the bitrate (stays above 60 % of the start)");
        expect(delivered >= 95, "at least 95 % of the frames arrived despite the pauses");
    }
    if (mode == "narrow") {
        expect(belowLinkS >= 0 && belowLinkS < 3.0, "the Mac went below the 8 Mbps link within 3 s");
        expect(queueN > 0 && queueAvgMs < 40, "the queue on the link stays short (under 40 ms on average)");
        expect(delivered >= 90, "at least 90 % of the frames arrived through the narrow link");
    }
    // Pacing is measured where it happens: the Mac reports it in SENDER_STATS
    if (repair) {
        expect(st.parityPackets > 0, "parity packets arrive (asked for in RECEIVER_CAPS)");
        // (On the narrow link the bitrate is low: frames of up to 8 packets are not paced)
        if (!narrow && !pauses) expect(mac.pacingSpreadUs > 0 && mac.pacingSpreadUs < 5000, "the Mac paces frames (reported spread)");
        else expect(mac.pacingSpreadUs < 5000, "pacing spread stays small");
    } else {
        expect(st.parityPackets == 0, "no parity packets unless asked for");
        expect(mac.pacingSpreadUs == 0, "no pacing unless asked for");
    }
    if (lossy) {
        expect(lossPercent > 0.5 && lossPercent < 1.6, "about 1 % of the packets were dropped");
        if (repair) {
            expect(st.fragmentsRebuilt >= st.packetsLost * 8 / 10, "parity rebuilt at least 80 % of the lost packets");
            expect(delivered >= 97, "at least 97 % of the frames arrived despite the loss");
        } else {
            expect(st.fragmentsRebuilt == 0, "nothing rebuilt without parity");
        }
    }
    expect(sync.valid && sync.smoothedRttMs < 50, "clock sync converged over the encrypted channel");
    // The message path, not speed: a busy test Mac can encode slowly for a moment
    expect(mac.valid && mac.encodeFps > 0, "SENDER_STATS received (encrypted control message)");
    expect(malformedPointer == 0, "every pointer message parses");
    if (askPointer) {
        // Per request: the real monitor's image and the scripted arrow
        expect(shapes.size() >= static_cast<size_t>(2 * pointerRequests), "pointer images for every request");
        expect(shapesDrawable, "pointer images have an opaque body");
        expect(scriptedPath, "scripted pointer path arrived complete and in order");
    } else {
        expect(shapes.empty() && positions.empty(), "no pointer messages unless asked for");
    }
    std::printf("[Client] %s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}
