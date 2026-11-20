// =============================================================================
// AppLogicTests.cpp — Options, status texts, the list of Macs, logging, replay
//                     window, keyframe gate
// =============================================================================
// Portable (no Windows headers): builds with MSVC and with clang/gcc anywhere.
// =============================================================================

#include "App/Log.h"
#include "App/MacChooser.h"
#include "App/Options.h"
#include "App/StatusText.h"
#include "Security/ReplayWindow.h"
#include "Decoder/KeyframeGate.h"
#include "Input/VideoViewport.h"

#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>

static int gChecks = 0, gFailures = 0;
#define CHECK(cond) do { gChecks++; if (!(cond)) { gFailures++; \
    std::printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } } while (0)

static bool Contains(const std::string& text, const std::string& part) {
    return text.find(part) != std::string::npos;
}

static void TestOptions() {
    std::printf("Options: parsing and warnings\n");
    Options o = ParseOptions("");
    CHECK(o.macAddress.empty() && o.gpu == GpuPreference::Default && o.renderer == RendererMode::Full);
    CHECK(o.benchSeconds == 0 && o.logLevel == LogLevel::Info && !o.showConsole && o.warnings.empty());

    o = ParseOptions("192.168.1.5 --gpu=high --bench=60 --log=trace --console --renderer=software");
    CHECK(o.macAddress == "192.168.1.5");
    CHECK(o.gpu == GpuPreference::HighPerformance);
    CHECK(o.benchSeconds == 60);
    CHECK(o.logLevel == LogLevel::Trace);
    CHECK(o.showConsole);
    CHECK(o.renderer == RendererMode::Software);

    o = ParseOptions("--verbose --renderer=compatible --test-pattern");
    CHECK(o.logLevel == LogLevel::Debug && o.renderer == RendererMode::Compatible && o.testPattern);

    // Pointer drawn here unless asked for the old way (docs/SMOOTHNESS.md, step 1)
    CHECK(ParseOptions("").localCursor);
    CHECK(!ParseOptions("--cursor=video").localCursor);
    CHECK(ParseOptions("--cursor=video --cursor=local").localCursor);
    CHECK(ParseOptions("--cursor=both").warnings.size() == 1);
    // Present on the refresh unless asked (docs/SMOOTHNESS.md, step 3)
    CHECK(!ParseOptions("").presentImmediately);
    CHECK(ParseOptions("--present=immediate").presentImmediately);
    CHECK(!ParseOptions("--present=immediate --present=vsync").presentImmediately);
    // Loss repair (step 5): on unless switched off; simulated loss for tests
    o = ParseOptions("");
    CHECK(o.parity && o.pacing && o.simulatedLossPercent == 0);
    o = ParseOptions("--fec=off --pacing=off --simulate-loss=2");
    CHECK(!o.parity && !o.pacing && o.simulatedLossPercent == 2 && o.simulatedLossBurst == 1);
    o = ParseOptions("--simulate-loss=1.5:4");
    CHECK(o.simulatedLossPercent == 1.5 && o.simulatedLossBurst == 4 && o.warnings.empty());
    o = ParseOptions("--simulate-loss=80 --simulate-loss=2:99");
    CHECK(o.simulatedLossPercent == 0 && o.warnings.size() == 2);
    // Bitrate that follows the delay (step 6)
    o = ParseOptions("");
    CHECK(o.adaptToDelay && o.simulatedLinkKbps == 0);
    o = ParseOptions("--adapt=tiers --simulate-link=8000");
    CHECK(!o.adaptToDelay && o.simulatedLinkKbps == 8000 && o.simulatedLinkQueueMs == 200);
    o = ParseOptions("--simulate-link=5000:50");
    CHECK(o.simulatedLinkKbps == 5000 && o.simulatedLinkQueueMs == 50 && o.warnings.empty());
    o = ParseOptions("--simulate-link=10 --simulate-link=8000:5");
    CHECK(o.simulatedLinkKbps == 0 && o.warnings.size() == 2);

    // 120 Hz (step 7): what the Mac is told about this screen
    o = ParseOptions("");
    CHECK(o.maxFps == 0 && ReportedRefreshHz(120, o.maxFps) == 120 && ReportedRefreshHz(0, o.maxFps) == 0);
    o = ParseOptions("--max-fps=60");
    CHECK(o.maxFps == 60 && o.warnings.empty());
    CHECK(ReportedRefreshHz(144, o.maxFps) == 60 && ReportedRefreshHz(50, o.maxFps) == 50);
    CHECK(ReportedRefreshHz(0, o.maxFps) == 60);          // unknown screen: the limit asked for
    o = ParseOptions("--max-fps=10 --max-fps=fast");
    CHECK(o.maxFps == 0 && o.warnings.size() == 2);

    o = ParseOptions("--bench=abc --log=loud --frobnicate 10.0.0.1 10.0.0.2");
    CHECK(o.benchSeconds == 0);
    CHECK(o.macAddress == "10.0.0.1");
    CHECK(o.warnings.size() == 4);   // bench, log, unknown option, extra argument
}

static void TestMacChooser() {
    std::printf("Mac list: order, highlight, choosing by itself, keys, mouse (DEVICES.md D1)\n");
    const FoundMac air{ "ExternalDisplay-Air", "10.0.0.2" };
    const FoundMac pro{ "ExternalDisplay-Pro", "10.0.0.3" };
    const FoundMac studio{ "ExternalDisplay-studio", "10.0.0.4" };   // sorted ignoring case
    FoundMac mac;

    // Nobody answers yet
    MacChooser none;
    none.update({}, 0.0);
    CHECK(none.rows().empty() && none.highlighted() == -1 && !none.takeChoice(mac));

    // One Mac: chosen once others had a second to answer, and only once
    MacChooser one;
    one.update({ air }, 10.0);
    CHECK(one.settling() && !one.takeChoice(mac));
    one.update({ air }, 10.9);
    CHECK(!one.takeChoice(mac));
    one.update({ air }, 11.0);
    CHECK(one.takeChoice(mac) && mac.name == air.name && !one.takeChoice(mac));
    one.update({ air }, 20.0);
    CHECK(!one.takeChoice(mac));

    // A second Mac answers within that second, none used before: the user chooses
    MacChooser late;
    late.update({ pro }, 0.0);
    late.update({ pro, air }, 0.5);
    late.update({ pro, air }, 60.0);
    CHECK(!late.takeChoice(mac) && !late.settling() && late.countdownLeft(60.0) == 0);
    CHECK(late.rows().size() == 2 && late.rows()[0].mac.name == air.name && late.highlighted() == 0);

    // Several with the last used: it comes first, highlighted, and is chosen after 3 s
    MacChooser countdown(pro.name);
    countdown.update({ air, studio, pro }, 100.0);
    CHECK(countdown.rows()[0].mac.name == pro.name && countdown.rows()[0].lastUsed);
    CHECK(countdown.rows()[1].mac.name == air.name && countdown.rows()[2].mac.name == studio.name);
    CHECK(countdown.highlighted() == 0 && countdown.countdownLeft(100.0) == 3.0);
    countdown.update({ air, studio, pro }, 102.0);
    CHECK(!countdown.takeChoice(mac) && countdown.countdownLeft(102.0) == 1.0);
    countdown.update({ air, studio, pro }, 103.0);
    CHECK(countdown.takeChoice(mac) && mac.name == pro.name);

    // Any key stops the countdown; down and Enter choose another Mac
    MacChooser cancelled(pro.name);
    cancelled.update({ air, pro }, 0.0);
    cancelled.key(MacChooser::Key::Down);
    CHECK(!cancelled.automatic() && cancelled.countdownLeft(1.0) == 0 && cancelled.highlighted() == 1);
    cancelled.update({ air, pro }, 30.0);
    CHECK(!cancelled.takeChoice(mac));
    cancelled.key(MacChooser::Key::Enter);
    CHECK(cancelled.takeChoice(mac) && mac.name == air.name);
    MacChooser other(pro.name);
    other.update({ air, pro }, 0.0);
    other.key(MacChooser::Key::Other);
    other.update({ air, pro }, 10.0);
    CHECK(!other.takeChoice(mac) && other.highlighted() == 0);

    // The last used Mac leaves during its countdown: no countdown, no choice
    MacChooser gone(pro.name);
    gone.update({ air, studio, pro }, 0.0);
    gone.update({ air, studio }, 1.0);
    CHECK(gone.countdownLeft(1.0) == 0);
    gone.update({ air, studio }, 10.0);
    CHECK(!gone.takeChoice(mac));

    // The mouse passing over a row does not stop a countdown; a click
    // beside the rows does nothing; a click on a row chooses it
    MacChooser mouse(pro.name);
    mouse.update({ air, pro }, 0.0);
    mouse.pointAt(1);
    CHECK(mouse.highlighted() == 0 && mouse.countdownLeft(0.5) > 0);
    mouse.click(-1);
    CHECK(mouse.countdownLeft(0.5) > 0 && !mouse.takeChoice(mac));
    mouse.click(1);
    CHECK(mouse.takeChoice(mac) && mac.name == air.name);
    // Without a countdown the mouse highlights
    MacChooser hover;
    hover.update({ air, pro }, 0.0);
    hover.pointAt(1);
    CHECK(hover.highlighted() == 1 && !hover.automatic());
    hover.pointAt(7);
    CHECK(hover.highlighted() == 1);

    // Macs come and go: the highlight stays on the same Mac
    MacChooser steady;
    steady.update({ pro, studio }, 0.0);
    steady.key(MacChooser::Key::Down);
    CHECK(steady.highlighted() == 1);
    steady.update({ pro, studio, air }, 1.0);   // Air comes first now
    CHECK(steady.highlighted() == 2 && steady.rows()[2].mac.name == studio.name);
    steady.update({ pro, air }, 2.0);           // the highlighted Mac leaves: the row in its place
    CHECK(steady.highlighted() == 1 && steady.rows()[1].mac.name == pro.name);
    steady.update({}, 3.0);
    CHECK(steady.highlighted() == -1);
    steady.update({ air }, 4.0);                // touched: one Mac is not chosen by itself
    CHECK(steady.highlighted() == 0 && !steady.settling() && !steady.takeChoice(mac));

    // After F6 or a session that ended: even one Mac waits for the user
    MacChooser manual(air.name, false);
    manual.update({ air }, 0.0);
    manual.update({ air }, 30.0);
    CHECK(!manual.takeChoice(mac) && !manual.settling() && manual.rows()[0].lastUsed);
    manual.key(MacChooser::Key::Enter);
    CHECK(manual.takeChoice(mac) && mac.name == air.name);
    MacChooser manualTwo(air.name, false);
    manualTwo.update({ air, pro }, 0.0);
    CHECK(manualTwo.countdownLeft(0.0) == 0);

    // Numbers choose at once. One pressed before its Mac appears is not kept:
    // it does not choose that Mac later
    MacChooser numbers;
    numbers.update({ air, pro }, 0.0);
    numbers.digit(3);
    numbers.update({ air, pro, studio }, 1.0);
    CHECK(!numbers.takeChoice(mac));
    numbers.digit(2);
    CHECK(numbers.takeChoice(mac) && mac.name == pro.name);
    numbers.digit(1);
    CHECK(!numbers.takeChoice(mac));   // it chose once

    // More than nine: the list scrolls with the highlight
    std::vector<FoundMac> many;
    for (int i = 1; i <= 12; i++) {
        char name[48], address[16];
        std::snprintf(name, sizeof(name), "ExternalDisplay-Mac %02d", i);
        std::snprintf(address, sizeof(address), "10.0.1.%d", i);
        many.push_back({ name, address });
    }
    MacChooser scroll;
    scroll.update(many, 0.0);
    CHECK(scroll.rows().size() == 12 && scroll.firstVisible() == 0 && !scroll.settling());
    for (int i = 0; i < 9; i++) scroll.key(MacChooser::Key::Down);
    CHECK(scroll.highlighted() == 9 && scroll.firstVisible() == 1);
    scroll.key(MacChooser::Key::End);
    CHECK(scroll.highlighted() == 11 && scroll.firstVisible() == 3);
    scroll.key(MacChooser::Key::PageUp);
    CHECK(scroll.highlighted() == 2 && scroll.firstVisible() == 2);
    scroll.key(MacChooser::Key::Home);
    CHECK(scroll.highlighted() == 0 && scroll.firstVisible() == 0);
    scroll.key(MacChooser::Key::PageDown);
    CHECK(scroll.highlighted() == 9 && scroll.firstVisible() == 1);
    scroll.key(MacChooser::Key::Up);
    CHECK(scroll.highlighted() == 8 && scroll.firstVisible() == 1);
    scroll.update(std::vector<FoundMac>(many.begin(), many.begin() + 5), 1.0);   // seven leave
    CHECK(scroll.highlighted() == 4 && scroll.firstVisible() == 0);
    scroll.digit(9);                             // no ninth Mac now
    CHECK(!scroll.takeChoice(mac));
    scroll.update(many, 2.0);
    scroll.digit(9);
    CHECK(scroll.takeChoice(mac) && mac.name == "ExternalDisplay-Mac 09");

    CHECK(FriendlyMacName("ExternalDisplay-Alif's MacBook Air") == "Alif's MacBook Air");
    CHECK(FriendlyMacName("Other") == "Other");
}

static void TestStatusTexts() {
    std::printf("Status card: every phase has the right message\n");
    StatusInputs in;
    in.macName = "Air";
    in.address = "10.0.0.2";

    in.phase = AppPhase::Searching;
    StatusStrings s = BuildStatus(in);
    CHECK(Contains(s.title, "Looking") && !Contains(s.footer, "F6"));
    CHECK(!Contains(s.body, "firewall"));
    in.secondsInPhase = 12;
    CHECK(Contains(BuildStatus(in).body, "firewall"));   // help after a while
    in.secondsInPhase = 0;

    // The list (DEVICES.md D1): number, name, address, "last used", highlight
    in.phase = AppPhase::Choosing;
    in.rows = { { { "ExternalDisplay-Pro", "10.0.0.3" }, true }, { { "ExternalDisplay-Air", "10.0.0.2" }, false } };
    in.highlighted = 1;
    s = BuildStatus(in);
    CHECK(s.title == "Choose a Mac" && Contains(s.body, "Enter") && s.rows.size() == 2 && s.firstRow == 0);
    CHECK(s.rows[0].key == "1" && s.rows[0].label == "Pro" && Contains(s.rows[0].detail, "10.0.0.3") &&
          Contains(s.rows[0].detail, "last used") && !s.rows[0].highlighted);
    CHECK(s.rows[1].key == "2" && s.rows[1].label == "Air" && !Contains(s.rows[1].detail, "last used") &&
          s.rows[1].highlighted);
    CHECK(Contains(s.footer, "Enter") && !Contains(s.footer, "F6"));
    in.countdownLeft = 2.2;
    s = BuildStatus(in);
    CHECK(s.title == "Connecting to Pro in 3 s" && Contains(s.body, "any key"));
    in.countdownLeft = 0.1;
    CHECK(BuildStatus(in).title == "Connecting to Pro in 1 s");
    in.countdownLeft = 0;
    in.note = "Pairing was rejected on the Mac.";
    CHECK(Contains(BuildStatus(in).body, "rejected"));   // why the list is back
    in.note.clear();
    // More than nine: the rows shown; numbers for the first nine only
    in.rows.clear();
    for (int i = 1; i <= 12; i++) {
        in.rows.push_back({ { "ExternalDisplay-Mac " + std::to_string(i), "10.0.1." + std::to_string(i) }, false });
    }
    in.firstVisible = 3;
    in.highlighted = 11;
    s = BuildStatus(in);
    CHECK(s.rows.size() == 9 && s.firstRow == 3 && s.rows[0].label == "Mac 4");
    CHECK(s.rows[5].key == "9" && s.rows[6].key.empty() && s.rows[8].highlighted);
    CHECK(Contains(s.body, "Showing 4–12 of 12"));
    in.firstVisible = 50;                                 // past the end: the last rows
    CHECK(BuildStatus(in).firstRow == 3);
    in.rows.clear();
    in.highlighted = -1;
    in.firstVisible = 0;
    CHECK(BuildStatus(in).rows.empty());

    in.phase = AppPhase::Pairing;
    in.note = "That code does not match";
    s = BuildStatus(in);
    CHECK(Contains(s.title, "Pair with Air") && Contains(s.body, "6-digit") && Contains(s.body, "does not match"));
    CHECK(Contains(s.footer, "F6") && s.rows.empty());   // back to the list from every phase

    in.note.clear();
    in.phase = AppPhase::WaitingForApproval;
    CHECK(Contains(BuildStatus(in).body, "Click Pair") && Contains(BuildStatus(in).footer, "F6"));
    in.phase = AppPhase::WaitingForPicture;
    CHECK(Contains(BuildStatus(in).body, "Start Capture") && Contains(BuildStatus(in).footer, "F6"));
    in.phase = AppPhase::Disconnected;
    CHECK(Contains(BuildStatus(in).body, "Esc") && Contains(BuildStatus(in).body, "F6"));
    in.phase = AppPhase::Streaming;
    s = BuildStatus(in);
    CHECK(s.title.empty() && s.footer.empty());

    // A Mac that does not answer: after 10 s the card offers another
    in.phase = AppPhase::Connecting;
    in.secondsInPhase = 4;
    CHECK(!Contains(BuildStatus(in).body, "F6") && Contains(BuildStatus(in).footer, "F6"));
    in.secondsInPhase = 11;
    CHECK(Contains(BuildStatus(in).body, "press F6 to choose another Mac"));
    in.rendererNote = "Graphics: compatible mode";
    CHECK(Contains(BuildStatus(in).body, "compatible mode"));
}

static void TestWiden() {
    std::printf("UTF-8 → wide: ASCII, accents, emoji, malformed input\n");
    CHECK(WidenUtf8("abc") == L"abc");
    CHECK(WidenUtf8("caf\xC3\xA9") == L"café");
    std::wstring emoji = WidenUtf8("\xF0\x9F\x98\x80");
    CHECK(emoji.size() == (sizeof(wchar_t) == 2 ? 2u : 1u));
    CHECK(WidenUtf8("\xC3") == L"?");            // truncated sequence
    CHECK(WidenUtf8("a\xFF" "b") == L"a?b");     // invalid lead byte
}

static void TestLogging() {
    std::printf("Logging: levels, file output, rate limiting\n");
    const std::string path = "applogic-test.log";
    std::remove(path.c_str());
    Log::SetConsoleEnabled(false);
    CHECK(Log::Init(path, LogLevel::Info));
    LOG_DEBUG("Test") << "hidden debug";
    LOG_INFO("Test") << "visible " << 42;
    LOGF_WARN("Test", "warn %d", 7);
    for (int i = 0; i < 5; i++) { LOG_EVERY_MS(60'000, LogLevel::Info, "Hot") << "once"; }
    LogLevel parsed;
    CHECK(Log::ParseLevel("warning", parsed) && parsed == LogLevel::Warning);
    CHECK(!Log::ParseLevel("loud", parsed));
    Log::Shutdown();

    std::ifstream file(path);
    std::stringstream text;
    text << file.rdbuf();
    std::string log = text.str();
    CHECK(Contains(log, "INFO  [Test] visible 42"));
    CHECK(Contains(log, "WARN  [Test] warn 7"));
    CHECK(!Contains(log, "hidden debug"));
    size_t onceCount = 0;
    for (size_t pos = 0; (pos = log.find("[Hot] once", pos)) != std::string::npos; pos++) onceCount++;
    CHECK(onceCount == 1);
    std::remove(path.c_str());
}

static void TestReplayWindow() {
    std::printf("Replay window: reordering accepted, duplicates and stale counters refused\n");
    ReplayWindow w;
    CHECK(w.accept(0));
    CHECK(!w.accept(0));
    CHECK(w.accept(2) && w.accept(1) && !w.accept(1));
    CHECK(w.accept(70));
    CHECK(w.accept(7));          // 63 behind
    CHECK(!w.accept(6));         // 64 behind
    CHECK(w.accept(10'000) && !w.accept(70));
}

static bool Near(float a, float b) { return a - b < 1e-4f && b - a < 1e-4f; }

static void TestVideoViewport() {
    std::printf("Mouse mapping: letterbox and pillarbox, edges, clamping\n");
    // 16:9 stream on a 16:10 panel (2560x1600): bars top and bottom
    VideoViewport v = ComputeVideoViewport(2560, 1600, 16.0f / 9.0f);
    CHECK(Near(v.x, 0) && Near(v.width, 2560) && Near(v.height, 1440) && Near(v.y, 80));
    float x, y;
    WindowToVideo(1280, 800, 2560, 1600, 16.0f / 9.0f, x, y);       // pixel-exact: last pixel = 1.0
    CHECK(Near(x, 1280.0f / 2559.0f) && Near(y, 720.0f / 1439.0f));
    WindowToVideo(0, 80, 2560, 1600, 16.0f / 9.0f, x, y);           // top-left of the picture
    CHECK(Near(x, 0) && Near(y, 0));
    WindowToVideo(2559, 1519, 2560, 1600, 16.0f / 9.0f, x, y);      // bottom-right pixel
    CHECK(Near(x, 1) && Near(y, 1));
    WindowToVideo(100, 20, 2560, 1600, 16.0f / 9.0f, x, y);         // in the top bar → edge
    CHECK(Near(y, 0));
    // Stretching over the whole window (the old mapping) would give 0.725 here
    WindowToVideo(0, 1160, 2560, 1600, 16.0f / 9.0f, x, y);
    CHECK(Near(y, 1080.0f / 1439.0f));

    // 16:10 stream on a 16:9 window: bars left and right
    v = ComputeVideoViewport(1920, 1080, 1.6f);
    CHECK(Near(v.y, 0) && Near(v.height, 1080) && Near(v.width, 1728) && Near(v.x, 96));
    WindowToVideo(50, 500, 1920, 1080, 1.6f, x, y);                 // in the left bar
    CHECK(Near(x, 0));

    // Unknown aspect: whole window
    WindowToVideo(959, 539, 1919, 1079, 0.0f, x, y);
    CHECK(Near(x, 0.5f) && Near(y, 0.5f));
    WindowToVideo(-5, 99999, 100, 100, 0.0f, x, y);
    CHECK(Near(x, 0) && Near(y, 1));
}

static void TestKeyframeGate() {
    std::printf("Keyframe gate: hold after a missing frame, ask, recover (SMOOTHNESS.md step 2)\n");
    KeyframeGate g;
    int64_t t = 1'000'000;
    // Stream start: nothing before the first keyframe; ask at once, then every 250 ms
    CHECK(g.waitingForKeyframe());
    CHECK(!g.admit(5, true, false, t));
    CHECK(g.shouldRequestKeyframe(t));
    CHECK(!g.shouldRequestKeyframe(t + 100'000));
    CHECK(g.shouldRequestKeyframe(t + 250'000));
    CHECK(!g.admit(6, true, false, t + 900'000));      // never decoded without a keyframe
    CHECK(g.admit(7, true, true, t + 950'000));        // the keyframe
    CHECK(!g.waitingForKeyframe() && !g.shouldRequestKeyframe(t + 2'000'000));
    for (uint32_t n = 8; n < 20; n++) CHECK(g.admit(n, true, false, t + 1'000'000));
    CHECK(g.framesHeld() == 2 && g.requests() == 2);

    // Frame 20 lost: 21 builds on it → hold, ask at once
    t = 5'000'000;
    CHECK(!g.admit(21, true, false, t));
    CHECK(g.waitingForKeyframe());
    CHECK(g.shouldRequestKeyframe(t));
    CHECK(!g.admit(22, true, false, t + 100'000));
    CHECK(!g.admit(23, true, false, t + 299'000));
    // Keyframe late: after 300 ms decode anyway (damaged), still asking
    CHECK(g.admit(24, true, false, t + 300'000));
    CHECK(g.shouldRequestKeyframe(t + 300'000));
    CHECK(g.admit(25, true, true, t + 320'000));       // repaired
    CHECK(!g.waitingForKeyframe());
    CHECK(g.admit(26, true, false, t + 330'000));
    // A keyframe right after a gap is fine: nothing missing it builds on
    CHECK(g.admit(30, true, true, t + 400'000) && !g.waitingForKeyframe());

    // Late or duplicate frames are dropped without damaging anything
    CHECK(!g.admit(29, true, false, t + 410'000));
    CHECK(!g.admit(30, true, false, t + 410'000));
    CHECK(g.admit(31, true, false, t + 420'000) && !g.waitingForKeyframe());

    // The Mac restarted its numbering (huge jump): not a loss
    CHECK(g.admit(1'000'000, true, false, t + 430'000) && !g.waitingForKeyframe());
    // Frames without numbers (older Mac app): decoded, never checked
    CHECK(g.admit(0, false, false, t + 440'000) && g.admit(0, false, false, t + 450'000));

    // New decoder: back to waiting, asks at once
    g.reset();
    CHECK(g.waitingForKeyframe() && g.shouldRequestKeyframe(t + 460'000));
    CHECK(!g.admit(1'000'001, true, false, t + 470'000));
    CHECK(g.admit(3, true, true, t + 480'000));        // new numbering after reset: no gap check
}

int main() {
    TestVideoViewport();
    TestOptions();
    TestMacChooser();
    TestStatusTexts();
    TestWiden();
    TestLogging();
    TestReplayWindow();
    TestKeyframeGate();
    std::printf("\n%d checks, %d failed\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
