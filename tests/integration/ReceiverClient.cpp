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
//
//   ReceiverClient <host[:port]> <seconds> <code-file> <mode>
// =============================================================================

#include "Network/StreamReceiver.h"
#include "Input/Pointer.h"
#include "Decoder/KeyframeGate.h"
#include "Decoder/H264Sps.h"
#include "Security/PairingManager.h"
#include "Performance/PipelineMetrics.h"
#include "Performance/PipelineClock.h"
#include "App/Log.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <functional>
#include <memory>
#include <mutex>
#include <random>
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
    std::vector<int64_t> startUs;     // when each START_STREAM came
    size_t keyframesAsked = 0;

    TestPc(const std::string& pcName, const std::string& dir, uint16_t udpPort) : name(pcName), pm(dir) {
        pm.initialize();
        rx.setPairingManager(&pm);
        rx.setReceiverName(pcName);
        rx.setUdpPort(udpPort);
        rx.setReceiverCaps(exdp::CAP_PARITY | exdp::CAP_PACING, 60);
        rx.setFrameCallback([this](const uint8_t*, size_t, const FrameTimeline& t) {
            std::lock_guard<std::mutex> lock(m);
            frameUs.push_back(t.completeUs);
        });
        rx.setStreamInfoCallback([this](uint32_t, uint32_t, uint32_t) {
            std::lock_guard<std::mutex> lock(m);
            startUs.push_back(PipelineClock::NowUs());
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

/// PC A streams for the whole run; an old receiver tries meanwhile (run-loopback.sh)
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
