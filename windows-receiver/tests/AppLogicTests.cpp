// =============================================================================
// AppLogicTests.cpp — Options, status texts, the list of Macs, logging, replay
//                     window, keyframe gate, the second monitor (SCREENS.md S6)
// =============================================================================
// Portable (no Windows headers): builds with MSVC and with clang/gcc anywhere.
// =============================================================================

#include "App/Log.h"
#include "App/MacChooser.h"
#include "App/Options.h"
#include "App/StatusText.h"
#include "App/MacAddress.h"
#include "App/MonitorLayout.h"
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

    // A second copy of the Mac app listens on another port (D2): address:port
    o = ParseOptions("192.168.1.5:9886");
    CHECK(o.macAddress == "192.168.1.5" && o.macPort == 9886 && o.warnings.empty());
    CHECK(ParseOptions("192.168.1.5").macPort == 0);
    o = ParseOptions("10.0.0.1:x");
    CHECK(o.macAddress == "10.0.0.1" && o.macPort == 0 && o.warnings.size() == 1);
    CHECK(ParseOptions("10.0.0.1:70000").warnings.size() == 1 && ParseOptions("10.0.0.1:").warnings.size() == 1);

    o = ParseOptions("--bench=abc --log=loud --frobnicate 10.0.0.1 10.0.0.2");
    CHECK(o.benchSeconds == 0);
    CHECK(o.macAddress == "10.0.0.1");
    CHECK(o.warnings.size() == 4);   // bench, log, unknown option, extra argument
}

static void TestMacChooser() {
    std::printf("Mac list: order, highlight, choosing by itself, keys, mouse (DEVICES.md D1)\n");
    const FoundMac air{ "ExternalDisplay-Air", "10.0.0.2", 0, "", "" };
    const FoundMac pro{ "ExternalDisplay-Pro", "10.0.0.3", 0, "", "" };
    const FoundMac proPaired{ "ExternalDisplay-Pro", "10.0.0.3", 0, "", "", true };   // D3: counted down only when paired
    const FoundMac studio{ "ExternalDisplay-studio", "10.0.0.4", 0, "", "" };   // sorted ignoring case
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
    countdown.update({ air, studio, proPaired }, 100.0);
    CHECK(countdown.rows()[0].mac.name == pro.name && countdown.rows()[0].lastUsed);
    CHECK(countdown.rows()[1].mac.name == air.name && countdown.rows()[2].mac.name == studio.name);
    CHECK(countdown.highlighted() == 0 && countdown.countdownLeft(100.0) == 3.0);
    countdown.update({ air, studio, proPaired }, 102.0);
    CHECK(!countdown.takeChoice(mac) && countdown.countdownLeft(102.0) == 1.0);
    countdown.update({ air, studio, proPaired }, 103.0);
    CHECK(countdown.takeChoice(mac) && mac.name == pro.name);

    // Any key stops the countdown; down and Enter choose another Mac
    MacChooser cancelled(pro.name);
    cancelled.update({ air, proPaired }, 0.0);
    cancelled.key(MacChooser::Key::Down);
    CHECK(!cancelled.automatic() && cancelled.countdownLeft(1.0) == 0 && cancelled.highlighted() == 1);
    cancelled.update({ air, proPaired }, 30.0);
    CHECK(!cancelled.takeChoice(mac));
    cancelled.key(MacChooser::Key::Enter);
    CHECK(cancelled.takeChoice(mac) && mac.name == air.name);
    MacChooser other(pro.name);
    other.update({ air, proPaired }, 0.0);
    other.key(MacChooser::Key::Other);
    other.update({ air, proPaired }, 10.0);
    CHECK(!other.takeChoice(mac) && other.highlighted() == 0);

    // The last used Mac leaves during its countdown: no countdown, no choice
    MacChooser gone(pro.name);
    gone.update({ air, studio, proPaired }, 0.0);
    gone.update({ air, studio }, 1.0);
    CHECK(gone.countdownLeft(1.0) == 0);
    gone.update({ air, studio }, 10.0);
    CHECK(!gone.takeChoice(mac));

    // The mouse passing over a row does not stop a countdown; a click
    // beside the rows does nothing; a click on a row chooses it
    MacChooser mouse(pro.name);
    mouse.update({ air, proPaired }, 0.0);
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
        many.push_back({ name, address, 0, "", "" });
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

static void TestMacIdentityInList() {
    std::printf("Mac list (D2): names chosen on the Mac, IDs, tags, a renamed Mac, a pretender\n");
    FoundMac mac;
    const FoundMac studio{ "ExternalDisplay-Studio", "10.0.0.2", 9886, "00112233445566778899aabbccddeeff", "Studio" };
    const FoundMac studio2{ "ExternalDisplay-Studio (2)", "10.0.0.3", 9876, "ffeeddccbbaa99887766554433221100", "Studio" };
    const FoundMac oldMac{ "ExternalDisplay-Air", "10.0.0.4", 0, "", "" };   // a Mac app from before D2

    CHECK(MacDisplayName(studio) == "Studio" && MacDisplayName(oldMac) == "Air");

    // Two Macs with the same name: tagged with the start of their IDs
    MacChooser two;
    two.update({ studio, studio2, oldMac }, 0.0);
    CHECK(two.rows().size() == 3 && two.rows()[0].label == "Air");
    CHECK(two.rows()[1].label == "Studio  ·  0011" && two.rows()[2].label == "Studio  ·  ffee");

    // The Mac used last was renamed (another service name and name): found by its ID
    FoundMac renamed = studio;
    renamed.name = "ExternalDisplay-Desk";
    renamed.displayName = "Desk";
    renamed.paired = true;   // D3: counted down only when paired
    MacChooser byId(LastUsedMac("ExternalDisplay-Studio", studio.id));
    byId.update({ oldMac, renamed }, 0.0);
    CHECK(byId.rows()[0].mac.name == "ExternalDisplay-Desk" && byId.rows()[0].lastUsed && byId.countdownLeft(0.0) > 0);
    byId.update({ oldMac, renamed }, 3.0);
    CHECK(byId.takeChoice(mac) && mac.id == studio.id && mac.port == 9886);

    // Remembered before D2 (a service name only): found by that name
    MacChooser byName(LastUsedMac("ExternalDisplay-Studio"));
    byName.update({ studio, oldMac }, 0.0);
    CHECK(byName.rows()[0].mac.name == studio.name && byName.rows()[0].lastUsed);

    // Another Mac with the remembered service name but another ID is not the one
    FoundMac sameServiceName = studio2;
    sameServiceName.name = "ExternalDisplay-Studio";
    MacChooser notThisOne(LastUsedMac("ExternalDisplay-Studio", studio.id));
    notThisOne.update({ sameServiceName, oldMac }, 0.0);
    CHECK(!notThisOne.rows()[0].lastUsed && !notThisOne.rows()[1].lastUsed && notThisOne.countdownLeft(0.0) == 0);

    // Two answers claiming the last-used Mac's ID: both shown, tagged with their
    // addresses, neither chosen by itself
    FoundMac pretender = studio;
    pretender.name = "ExternalDisplay-Studio (2)";
    pretender.address = "10.0.0.66";
    MacChooser unclear(LastUsedMac("ExternalDisplay-Studio", studio.id));
    unclear.update({ studio, pretender }, 0.0);
    CHECK(unclear.rows()[0].lastUsed && unclear.rows()[1].lastUsed);
    CHECK(unclear.rows()[0].label == "Studio  ·  10.0.0.2" && unclear.rows()[1].label == "Studio  ·  10.0.0.66");
    CHECK(unclear.countdownLeft(0.0) == 0);
    unclear.update({ studio, pretender }, 10.0);
    CHECK(!unclear.takeChoice(mac));

    // The highlight follows a Mac that was renamed while the list was open
    MacChooser follow;
    follow.update({ oldMac, studio }, 0.0);
    follow.key(MacChooser::Key::Down);
    CHECK(follow.rows()[static_cast<size_t>(follow.highlighted())].mac.name == studio.name);
    follow.update({ oldMac, renamed }, 1.0);
    CHECK(follow.rows()[static_cast<size_t>(follow.highlighted())].mac.id == studio.id);

    // The card shows the label
    StatusInputs in;
    in.phase = AppPhase::Choosing;
    in.rows = two.rows();
    StatusStrings s = BuildStatus(in);
    CHECK(s.rows.size() == 3 && s.rows[1].label == "Studio  ·  0011" && s.rows[1].below == "New  ·  pair it with a code");
    CHECK(s.rows[1].icon == StatusRowText::Icon::Screen && !s.rows[1].locked && s.rows[1].detail.empty());
    CHECK(Contains(s.footer, "F7"));
}

static void TestPairedInList() {
    std::printf("Mac list (D3): paired Macs first, never by itself to a new Mac while a paired one is there, Delete\n");
    FoundMac mac;
    const FoundMac studio{ "ExternalDisplay-Studio", "10.0.0.2", 0, "00112233445566778899aabbccddeeff", "Studio", true };
    const FoundMac air{ "ExternalDisplay-Air", "10.0.0.3", 0, "ffeeddccbbaa99887766554433221100", "Air", false };
    const FoundMac zeta{ "ExternalDisplay-Zeta", "10.0.0.4", 0, "aaaabbbbccccddddeeeeffff00001111", "Zeta", true };

    // Paired first (by name), then the new ones; the card says which
    MacChooser order;
    order.update({ air, zeta, studio }, 0.0);
    CHECK(order.rows()[0].mac.name == studio.name && order.rows()[1].mac.name == zeta.name &&
          order.rows()[2].mac.name == air.name);
    StatusInputs in;
    in.phase = AppPhase::Choosing;
    in.rows = order.rows();
    StatusStrings s = BuildStatus(in);
    CHECK(s.rows[0].below == "Paired" && Contains(s.rows[2].below, "New") && Contains(s.footer, "Del"));
    // A Mac with a password, one on another network (Tailscale): the list says so, a lock for the password
    MacListRow secured{ air, false, "Air", false };
    secured.mac.password = true;
    secured.mac.elsewhere = true;
    in.rows = { secured };
    s = BuildStatus(in);
    CHECK(s.rows[0].below == "Asks for its password  ·  another network (Tailscale)" && s.rows[0].locked &&
          s.rows[0].icon == StatusRowText::Icon::Globe);
    secured.mac.paired = true;   // paired already: no lock, no password
    in.rows = { secured };
    CHECK(BuildStatus(in).rows[0].below == "Paired  ·  another network (Tailscale)" && !BuildStatus(in).rows[0].locked);
    in.rows = order.rows();
    // Several, none used last: nobody is chosen by itself, paired or not
    order.update({ air, zeta, studio }, 30.0);
    CHECK(!order.takeChoice(mac));

    // The Mac used last, but no longer paired (forgotten here): no countdown
    FoundMac forgotten = studio;
    forgotten.paired = false;
    MacChooser noCountdown(LastUsedMac(studio.name, studio.id));
    noCountdown.update({ forgotten, zeta }, 0.0);
    CHECK(noCountdown.rows()[0].lastUsed && noCountdown.countdownLeft(0.0) == 0);
    noCountdown.update({ forgotten, zeta }, 10.0);
    CHECK(!noCountdown.takeChoice(mac));
    // Paired: counted down and chosen
    MacChooser countdown(LastUsedMac(studio.name, studio.id));
    countdown.update({ air, studio }, 0.0);
    CHECK(countdown.countdownLeft(0.0) > 0);
    countdown.update({ air, studio }, 3.0);
    CHECK(countdown.takeChoice(mac) && mac.name == studio.name);
    // One new Mac alone (nothing paired there): connected after a second, as in D1
    MacChooser alone;
    alone.update({ air }, 0.0);
    alone.update({ air }, 1.0);
    CHECK(alone.takeChoice(mac) && mac.name == air.name);

    // Delete forgets only a paired Mac, and only after the app asks
    MacChooser forget;
    forget.update({ studio, air }, 0.0);
    forget.key(MacChooser::Key::Delete);                    // Studio, highlighted first
    CHECK(forget.takeForgetRequest(mac) && mac.name == studio.name && !forget.takeForgetRequest(mac));
    forget.key(MacChooser::Key::Down);
    forget.key(MacChooser::Key::Delete);                    // Air is new: nothing to forget
    CHECK(!forget.takeForgetRequest(mac) && !forget.takeChoice(mac));

    // The two questions
    in = StatusInputs{};
    in.macName = "Studio";
    in.phase = AppPhase::PairAgain;
    in.pairAgainWhy = PairAgainWhy::MacForgotUs;
    s = BuildStatus(in);
    CHECK(s.title == "Studio no longer recognises this PC" && Contains(s.body, "Enter = yes") &&
          Contains(s.body, "F6") && Contains(s.body, "pretending") && Contains(s.footer, "F6"));
    in.pairAgainWhy = PairAgainWhy::KeyRefused;
    CHECK(BuildStatus(in).title == "Studio no longer recognises this PC");
    in.pairAgainWhy = PairAgainWhy::NoKeyHere;
    s = BuildStatus(in);
    CHECK(s.title == "This PC has no pairing with Studio" && Contains(s.body, "forgotten here") &&
          Contains(s.body, "Enter = yes"));
    in.phase = AppPhase::ConfirmForget;
    s = BuildStatus(in);
    CHECK(s.title == "Forget Studio?" && Contains(s.body, "Other Macs stay paired") && Contains(s.body, "Enter = forget"));
}

static void TestDisplayElsewhereTexts() {
    std::printf("Status card: the display shows on another PC (DEVICES.md D4)\n");
    StatusInputs in;
    in.macName = "Studio";
    in.phase = AppPhase::DisplayElsewhere;
    in.elsewhere = ElsewhereWhy::InUse;
    in.otherPc = "Office PC";
    StatusStrings s = BuildStatus(in);
    CHECK(s.title == "Studio is showing on ‘Office PC’" && s.body == "Press Enter to move the display here.");
    CHECK(Contains(s.footer, "Enter move the display here") && Contains(s.footer, "F6"));
    in.elsewhere = ElsewhereWhy::MovedTo;
    in.otherPc = "B";
    s = BuildStatus(in);
    CHECK(s.title == "The display moved to ‘B’" && s.body == "Enter = bring it back." &&
          Contains(s.footer, "Enter bring it back"));
    in.elsewhere = ElsewhereWhy::Free;
    in.otherPc.clear();
    s = BuildStatus(in);
    CHECK(s.title == "Studio is not showing on any PC" && Contains(s.body, "Enter to show it here"));
    // A PC without a name, and a note (e.g. why the last move did not happen)
    in.elsewhere = ElsewhereWhy::InUse;
    in.note = "Trying again…";
    s = BuildStatus(in);
    CHECK(s.title == "Studio is showing on another PC" && Contains(s.body, "Trying again…"));
    // The Mac's name may be unknown yet
    in.macName.clear();
    CHECK(BuildStatus(in).title == "The Mac is showing on another PC");

    // Turned away as busy (another PC is pairing): said while connecting again,
    // and nowhere else, so the code card that follows is clean
    in = StatusInputs{};
    in.macName = "Studio";
    in.macBusy = true;
    in.phase = AppPhase::Connecting;
    CHECK(Contains(BuildStatus(in).body, "busy pairing with another PC"));
    in.phase = AppPhase::Securing;
    CHECK(Contains(BuildStatus(in).body, "busy pairing with another PC"));
    in.phase = AppPhase::Pairing;
    CHECK(!Contains(BuildStatus(in).body, "busy"));
    in.macBusy = false;
    in.phase = AppPhase::Connecting;
    CHECK(!Contains(BuildStatus(in).body, "busy"));
}

static void TestSeveralMacs() {
    std::printf("Several Macs (D8): the ones that answer here first, home and office, every one tried, names\n");
    FoundMac mac;
    const FoundMac home{ "ExternalDisplay-Home", "192.168.1.20", 0, "00112233445566778899aabbccddeeff", "Home Mac", true };
    const FoundMac office{ "ExternalDisplay-Office", "10.0.5.7", 0, "ffeeddccbbaa99887766554433221100", "Office Mac", true };
    FoundMac homeRemembered = home;
    homeRemembered.remembered = true;
    FoundMac officeRemembered = office;
    officeRemembered.remembered = true;
    const LastUsedMac usedHome(home.name, home.id);

    // At the office, home used last: while nothing answers, home is first (D7);
    // once the office Mac answers, it counts down for itself and is chosen, never home
    MacChooser atOffice(usedHome);
    atOffice.update({ homeRemembered, officeRemembered }, 0.0);
    CHECK(atOffice.rows()[0].mac.id == home.id && atOffice.countdownLeft(0.0) == 3.0);
    atOffice.update({ homeRemembered, office }, 0.5);
    CHECK(atOffice.rows()[0].mac.id == office.id && atOffice.rows()[1].mac.remembered);
    CHECK(atOffice.countdownLeft(0.5) == 3.0);
    atOffice.update({ homeRemembered, office }, 3.0);
    CHECK(!atOffice.takeChoice(mac));
    atOffice.update({ homeRemembered, office }, 3.5);
    CHECK(atOffice.takeChoice(mac) && mac.id == office.id && !mac.remembered);

    // At home: home answers and is chosen a second later
    MacChooser atHome(usedHome);
    atHome.update({ homeRemembered, officeRemembered }, 0.0);
    atHome.update({ home, officeRemembered }, 0.5);
    atHome.update({ home, officeRemembered }, 1.25);
    CHECK(!atHome.takeChoice(mac) && atHome.settling());
    atHome.update({ home, officeRemembered }, 1.5);
    CHECK(atHome.takeChoice(mac) && mac.id == home.id);

    // Both on, both answer (a PC paired with two Macs): the one used last
    MacChooser bothOn(usedHome);
    bothOn.update({ office, home }, 0.0);
    CHECK(bothOn.rows()[0].mac.id == home.id && bothOn.countdownLeft(0.0) == 3.0);
    bothOn.update({ office, home }, 3.0);
    CHECK(bothOn.takeChoice(mac) && mac.id == home.id);

    // The office network blocks discovery: home first by its address...
    MacChooser blocked(usedHome);
    blocked.update({ homeRemembered, officeRemembered }, 0.0);
    blocked.update({ homeRemembered, officeRemembered }, 3.0);
    CHECK(blocked.takeChoice(mac) && mac.id == home.id && mac.remembered);
    // ...nobody answers there: the list again without it, the office Mac a second later
    MacChooser next(usedHome, true, { home.id });
    next.update({ homeRemembered, officeRemembered }, 10.0);
    CHECK(next.rows()[0].mac.id == office.id && next.rows()[1].unanswered && !next.rows()[0].unanswered);
    StatusInputs in;
    in.phase = AppPhase::Choosing;
    in.rows = next.rows();
    StatusStrings s = BuildStatus(in);
    CHECK(Contains(s.rows[1].below, "did not answer at"));
    CHECK(Contains(s.rows[0].below, "not seen here now") && !Contains(s.rows[0].below, "did not answer"));
    CHECK(!next.takeChoice(mac));
    next.update({ homeRemembered, officeRemembered }, 11.0);
    CHECK(next.takeChoice(mac) && mac.id == office.id);
    // Neither answered: the user chooses (A types an address)...
    MacChooser neither(usedHome, true, { home.id, office.id });
    neither.update({ homeRemembered, officeRemembered }, 0.0);
    neither.update({ homeRemembered, officeRemembered }, 30.0);
    CHECK(!neither.takeChoice(mac) && neither.countdownLeft(30.0) == 0 && !neither.settling());
    // ...until one answers on this network
    neither.update({ homeRemembered, office }, 31.0);
    neither.update({ homeRemembered, office }, 31.5);
    CHECK(!neither.takeChoice(mac));
    neither.update({ homeRemembered, office }, 32.0);
    CHECK(neither.takeChoice(mac) && mac.id == office.id);

    // A friend's Mac answers while home is only remembered: never by itself (D3)
    const FoundMac friendMac{ "ExternalDisplay-Friend", "10.0.5.9", 0, "0123012301230123012301230123abcd", "Friend", false };
    MacChooser friendly(usedHome);
    friendly.update({ homeRemembered, friendMac }, 0.0);
    friendly.update({ homeRemembered, friendMac }, 20.0);
    CHECK(!friendly.takeChoice(mac) && friendly.rows()[0].mac.id == friendMac.id);

    // Two Macs with one name: the choice keeps the list's tag (cards, code prompt, log)
    FoundMac twinA = home, twinB = office;
    twinA.displayName = twinB.displayName = "MacBook Air";
    MacChooser twins;
    twins.update({ twinA, twinB }, 0.0);
    twins.digit(2);
    CHECK(twins.takeChoice(mac) && Contains(twins.choiceLabel(), "MacBook Air  ·  ") &&
          twins.choiceLabel() != "MacBook Air");
}

static void TestSameNamesAndKeptTexts() {
    std::printf("Status card (D8): another PC with this PC's name; the display kept for a PC that dropped\n");
    CHECK(OtherPcText("Office PC", "Studio PC") == "‘Office PC’");
    CHECK(OtherPcText("PC A \xC2\xB7 3f2a", "PC A") == "another PC named ‘PC A’ (3f2a)");
    CHECK(OtherPcText("pc a", "PC A") == "another PC named ‘pc a’");
    CHECK(OtherPcText("PC A \xC2\xB7 3f2a", "PC B") == "‘PC A \xC2\xB7 3f2a’");
    CHECK(OtherPcText("PC A", "") == "‘PC A’");

    StatusInputs in;
    in.macName = "Studio";
    in.phase = AppPhase::DisplayElsewhere;
    in.elsewhere = ElsewhereWhy::Reconnecting;
    in.otherPc = "PC A";
    in.pcName = "PC B";
    StatusStrings s = BuildStatus(in);
    CHECK(s.title == "‘PC A’ lost its connection" && Contains(s.body, "kept for it") &&
          Contains(s.body, "Enter to show it here") && Contains(s.footer, "Enter show it here"));
    in.otherPc = "PC B \xC2\xB7 9c1b";   // a PC named as this one
    s = BuildStatus(in);
    CHECK(s.title == "Another PC named ‘PC B’ (9c1b) lost its connection");
    in.elsewhere = ElsewhereWhy::InUse;
    s = BuildStatus(in);
    CHECK(s.title == "Studio is showing on another PC named ‘PC B’ (9c1b)");
}

static void TestDeviceRightsTexts() {
    std::printf("Status card: what this PC may do, and being removed (DEVICES.md D6)\n");
    StatusInputs in;
    in.macName = "Studio";
    in.phase = AppPhase::AwaitingAccess;
    StatusStrings s = BuildStatus(in);
    CHECK(s.title == "Waiting for Studio" && Contains(s.body, "click Allow") && Contains(s.footer, "F6"));
    in.phase = AppPhase::AccessRefused;
    s = BuildStatus(in);
    CHECK(s.title == "Studio did not allow this PC" && Contains(s.body, "Enter to ask again") &&
          Contains(s.footer, "Enter ask again") && Contains(s.footer, "F6"));
    in.phase = AppPhase::RemovedByMac;
    s = BuildStatus(in);
    CHECK(s.title == "Studio removed this PC" && Contains(s.body, "Pair again?") && Contains(s.body, "Enter = yes") &&
          Contains(s.body, "forgot that pairing too") && Contains(s.footer, "F6"));
    // Asking for the display, and the Mac's user keeping it
    in.phase = AppPhase::DisplayElsewhere;
    in.elsewhere = ElsewhereWhy::Asking;
    in.otherPc = "Office PC";
    CHECK(BuildStatus(in).title == "Asking Studio…");
    in.elsewhere = ElsewhereWhy::Kept;
    s = BuildStatus(in);
    CHECK(s.title == "Studio kept the display on ‘Office PC’" && Contains(s.footer, "Enter ask again"));
    // Paired Macs (F8)
    in = StatusInputs{};
    in.phase = AppPhase::PairedMacs;
    s = BuildStatus(in);
    CHECK(s.title == "Paired Macs" && Contains(s.body, "not paired with any Mac") && s.rows.empty() &&
          Contains(s.footer, "F8 back"));
    in.pairedRows = { { "Studio", "last used today  ·  on this network" }, { "Air", "last used 3 days ago" } };
    in.pairedHighlighted = 1;
    s = BuildStatus(in);
    CHECK(s.rows.size() == 2 && s.rows[0].label == "Studio" && Contains(s.rows[0].detail, "on this network") &&
          !s.rows[0].highlighted && s.rows[1].highlighted && Contains(s.body, "told"));
    in.phase = AppPhase::ForgettingMac;
    in.macName = "Studio";
    CHECK(BuildStatus(in).title == "Forgetting Studio…");
    // The list says where Paired Macs are
    in = StatusInputs{};
    in.phase = AppPhase::Choosing;
    CHECK(Contains(BuildStatus(in).footer, "F8 paired Macs"));
    // Last used, and the view-only notice
    const int64_t now = 1'800'000'000;
    CHECK(LastUsedText(0, now) == "never used");
    CHECK(LastUsedText(now - 3600, now) == "last used today");
    CHECK(LastUsedText(now - 86400 - 60, now) == "last used yesterday");
    CHECK(LastUsedText(now - 5 * 86400, now) == "last used 5 days ago");
    CHECK(LastUsedText(now - 90 * 86400, now) == "last used 3 months ago");
    CHECK(LastUsedText(now - 800 * 86400, now) == "last used 2 years ago");
    CHECK(ViewOnlyNotice("Studio") == "View only: Studio does not take this PC's mouse and keyboard.");
}

static void TestOwnScreenTexts() {
    std::printf("Status card (SCREENS.md S2): the Mac shows all the screens it can; watching\n");
    StatusInputs in;
    in.macName = "Studio";
    in.phase = AppPhase::DisplayElsewhere;
    in.elsewhere = ElsewhereWhy::Full;
    in.otherPc = "PC A, PC B";
    in.pcName = "PC C";
    StatusStrings s = BuildStatus(in);
    CHECK(s.title == "Studio is showing all the screens it can");
    CHECK(Contains(s.body, "‘PC A, PC B’") && Contains(s.body, "gets one as soon as one is free"));
    CHECK(!Contains(s.footer, "Enter") && Contains(s.footer, "F6 choose a Mac"));   // no key to press: it comes by itself
    in.otherPc.clear();
    s = BuildStatus(in);
    CHECK(s.body == "This PC gets one as soon as one is free.");
    CHECK(WatchingNotice("PC A", "Studio") == "Watching: ‘PC A’ uses the mouse and keyboard on Studio.");
    CHECK(WatchingNotice("PC A", "") == "Watching: ‘PC A’ uses the mouse and keyboard on the Mac.");
    CHECK(ControlNotice("Studio") == "This PC uses the mouse and keyboard on Studio now.");
}

static void TestControlTexts() {
    std::printf("Notices (SCREENS.md S3): who has the Mac's mouse and keyboard, and F9\n");
    using K = ControlNoticeKind;
    CHECK(ControlStateNotice(K::Here, "", "Studio") == "This PC uses the mouse and keyboard on Studio now.");
    CHECK(ControlStateNotice(K::Lost, "PC B", "Studio") == "‘PC B’ has the mouse and keyboard on Studio now. F9 = ask for them back.");
    CHECK(ControlStateNotice(K::Watching, "PC A", "Studio") == "Watching: ‘PC A’ uses the mouse and keyboard on Studio. F9 = ask for them.");
    CHECK(ControlStateNotice(K::Asking, "PC A", "Studio") == "Asking Studio's user for the mouse and keyboard (‘PC A’ has them)…");
    CHECK(ControlStateNotice(K::Asking, "", "Studio") == "Asking Studio's user for the mouse and keyboard…");
    CHECK(ControlStateNotice(K::Refused, "PC A", "Studio") == "Studio's user kept the mouse and keyboard with ‘PC A’. F9 = ask again.");
    CHECK(ControlStateNotice(K::Away, "PC A", "Studio") == "‘PC A’ lost its connection to Studio. F9 = take the mouse and keyboard.");
    CHECK(ControlStateNotice(K::Nobody, "", "Studio") == "Nobody uses the mouse and keyboard on Studio. F9 = take them.");
    CHECK(ControlStateNotice(K::Already, "", "Studio") == "This PC already uses the mouse and keyboard on Studio.");
    CHECK(ControlStateNotice(K::OlderMac, "", "Studio") == "Studio's app is older: update it to move the mouse and keyboard with F9.");
    CHECK(ControlStateNotice(K::Nobody, "", "") == "Nobody uses the mouse and keyboard on the Mac. F9 = take them.");
    CHECK(ControlStateNotice(K::Refused, "", "") == "The Mac's user kept the mouse and keyboard. F9 = ask again.");
    CHECK(ControlStateNotice(K::OlderMac, "", "") == "The Mac's app is older: update it to move the mouse and keyboard with F9.");
}

static void TestTypedAddresses() {
    std::printf("Typed addresses, this PC's networks, remembered addresses (DEVICES.md D7)\n");
    TypedAddress t;
    std::string why;
    CHECK(ParseTypedAddress("192.168.1.20", t, why) && t.host == "192.168.1.20" && t.port == 0 && !t.isName);
    CHECK(ParseTypedAddress(" 10.0.0.5:9886 ", t, why) && t.host == "10.0.0.5" && t.port == 9886);
    CHECK(ParseTypedAddress("Alifs-MacBook-Air.local", t, why) && t.isName && t.host == "Alifs-MacBook-Air.local");
    CHECK(ParseTypedAddress("studio.local.:9886", t, why) && t.host == "studio.local" && t.port == 9886);
    CHECK(ParseTypedAddress("STUDIO.LOCAL", t, why) && t.isName);
    CHECK(!ParseTypedAddress("", t, why) && Contains(why, "192.168.1.20"));
    CHECK(!ParseTypedAddress("192.168.1.256", t, why));   // digits only: no name, no IPv4
    CHECK(!ParseTypedAddress("192.168.1", t, why) && Contains(why, "name"));
    CHECK(ParseTypedAddress("alifs-macbook-air", t, why) && t.isName);   // a Tailscale machine
    CHECK(ParseTypedAddress("mac.example.com:9876", t, why) && t.host == "mac.example.com" && t.port == 9876);
    CHECK(!ParseTypedAddress("my mac.local", t, why) && Contains(why, "letters, digits and hyphens"));
    CHECK(!ParseTypedAddress("-studio.local", t, why));
    CHECK(!ParseTypedAddress("a..local", t, why));
    CHECK(!ParseTypedAddress(".local", t, why));
    CHECK(!ParseTypedAddress("10.0.0.5:0", t, why) && Contains(why, "65535"));
    CHECK(!ParseTypedAddress("10.0.0.5:70000", t, why));
    CHECK(!ParseTypedAddress("10.0.0.5:abc", t, why));
    uint32_t v = 0;
    CHECK(ParseIPv4("192.168.1.20", v) && v == 0xC0A80114u);
    CHECK(!ParseIPv4("1.2.3.4.5", v) && !ParseIPv4("1..3.4", v) && !ParseIPv4("+1.2.3.4", v) && !ParseIPv4("1.2.3.4 ", v));

    // This PC on 192.168.1.x/24 and 10.x/8: addresses there first, the order kept
    const std::vector<LocalNetwork> nets = { { 0xC0A80105u, 24 }, { 0x0A000002u, 8 } };
    CHECK(OrderByNetwork({ "172.16.0.9", "192.168.1.20", "10.1.2.3" }, nets) ==
          std::vector<std::string>({ "192.168.1.20", "10.1.2.3", "172.16.0.9" }));
    CHECK(OrderByNetwork({ "192.168.2.20", "192.168.1.20" }, nets).front() == "192.168.1.20");
    CHECK(OrderByNetwork({ "a.local", "192.168.1.20" }, nets).front() == "192.168.1.20");
    CHECK(OrderByNetwork({ "172.16.0.9", "172.16.0.8" }, {}) == std::vector<std::string>({ "172.16.0.9", "172.16.0.8" }));

    // Remembered: the newest first, no repeats, at most four
    std::vector<std::string> list;
    list = RememberAddress(list, "10.0.0.5");
    list = RememberAddress(list, "192.168.1.20");
    list = RememberAddress(list, "10.0.0.5");
    CHECK(list == std::vector<std::string>({ "10.0.0.5", "192.168.1.20" }));
    for (int i = 0; i < 6; i++) list = RememberAddress(list, "10.0.1." + std::to_string(i));
    CHECK(list.size() == kMaxRememberedAddresses && list.front() == "10.0.1.5");
    CHECK(RememberAddress(list, "") == list);

    // A paired Mac discovery has not found: listed with its last known addresses
    FoundMac studio{ "ExternalDisplay-Studio", "", 9886, "aa", "Studio", true, { "192.168.1.20", "10.0.0.5" } };
    std::vector<FoundMac> merged = MergeRemembered({}, { studio });
    CHECK(merged.size() == 1 && merged[0].remembered && merged[0].address == "192.168.1.20" && merged[0].port == 9886);
    // Found now, at another address: the remembered ones come after
    FoundMac live{ "ExternalDisplay-Studio", "192.168.1.30", 9886, "aa", "Studio", true };
    merged = MergeRemembered({ live }, { studio });
    CHECK(merged.size() == 1 && !merged[0].remembered && merged[0].address == "192.168.1.30" &&
          merged[0].addresses == std::vector<std::string>({ "192.168.1.30", "192.168.1.20", "10.0.0.5" }));
    live.name = "ExternalDisplay-Desk";                       // renamed: the same ID, the same Mac
    CHECK(MergeRemembered({ live }, { studio }).size() == 1);
    FoundMac never{ "ExternalDisplay-Air", "", 0, "bb", "Air", true };
    CHECK(MergeRemembered({}, { never }).empty());            // never reached: nothing to try
    FoundMac oldMac{ "ExternalDisplay-Old", "", 0, "", "", true, { "10.0.0.9" } };
    FoundMac oldLive{ "ExternalDisplay-Old", "10.0.0.8", 0, "", "", true };
    CHECK(MergeRemembered({ oldLive }, { oldMac }).size() == 1);   // no ID (before D2): by its service name

    // The list says which address is only remembered
    StatusInputs in;
    in.phase = AppPhase::Choosing;
    MacListRow row;
    row.mac = MergeRemembered({}, { studio })[0];
    in.rows = { row };
    const StatusStrings s = BuildStatus(in);
    CHECK(s.rows.size() == 1 && Contains(s.rows[0].below, "192.168.1.20") &&
          Contains(s.rows[0].below, "not seen here now") && Contains(s.footer, "A type an address"));
}

static void TestSearchHelp() {
    std::printf("Status card: exact help when no Mac answers (DEVICES.md D7)\n");
    StatusInputs in;
    in.phase = AppPhase::Searching;
    StatusStrings s = BuildStatus(in);
    CHECK(Contains(s.body, "Press A to type the Mac's address") && Contains(s.footer, "A type the Mac's address"));
    in.secondsInPhase = 12;
    s = BuildStatus(in);
    CHECK(Contains(s.body, "Some networks") && Contains(s.body, "Not in the PC's list?"));
    CHECK(!Contains(s.body, "Tailscale"));   // not known yet: nothing said about it
    in.network.checked = true;
    in.network.connected = false;
    CHECK(Contains(BuildStatus(in).body, "not connected to a network"));
    in.network.connected = true;
    in.network.publicNetwork = true;
    in.network.networkName = "Café";
    s = BuildStatus(in);
    CHECK(Contains(s.body, "‘Café’ as a Public network") && Contains(s.body, "Network profile type: Private"));
    in.network.publicNetwork = false;
    in.network.firewall = NetworkFacts::Firewall::Blocked;
    CHECK(Contains(BuildStatus(in).body, "Allow an app through firewall"));
    in.network.firewall = NetworkFacts::Firewall::NoRule;
    CHECK(Contains(BuildStatus(in).body, "Windows Firewall does not let this app"));
    in.network.firewall = NetworkFacts::Firewall::Allowed;
    CHECK(Contains(BuildStatus(in).body, "Some networks"));
    // 1.1: the Mac on another network, through Tailscale: what to do on this PC
    in.network.tailscale = NetworkFacts::Tailscale::NotInstalled;
    s = BuildStatus(in);
    CHECK(Contains(s.body, "Some networks") && Contains(s.body, "Install Tailscale") && Contains(s.body, "same account")
          && Contains(s.body, "its password connects"));
    in.network.tailscale = NetworkFacts::Tailscale::SignedOut;
    CHECK(Contains(BuildStatus(in).body, "signed out: open it and sign in"));
    in.network.tailscale = NetworkFacts::Tailscale::Off;
    CHECK(Contains(BuildStatus(in).body, "not connected: open it and connect"));
    in.network.tailscale = NetworkFacts::Tailscale::On;
    CHECK(Contains(BuildStatus(in).body, "no Mac there shares its screen"));
    in.network.publicNetwork = true;   // with another problem too: both said
    s = BuildStatus(in);
    CHECK(Contains(s.body, "Network profile type: Private") && Contains(s.body, "no Mac there shares its screen"));
    in.network.connected = false;      // no network at all: only that
    CHECK(!Contains(BuildStatus(in).body, "Tailscale"));
}

static void TestPairingClosedText() {
    std::printf("Status card: pairing closed on the Mac (DEVICES.md D5)\n");
    StatusInputs in;
    in.macName = "Studio";
    in.phase = AppPhase::PairingClosed;
    StatusStrings s = BuildStatus(in);
    CHECK(s.title == "Pairing is closed on Studio");
    CHECK(Contains(s.body, "Click Pair a new PC in the Mac app, then press Enter."));
    CHECK(Contains(s.footer, "Enter try again") && Contains(s.footer, "F6"));   // no dead end
    in.macName.clear();
    CHECK(BuildStatus(in).title == "Pairing is closed on the Mac");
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
    CHECK(Contains(BuildStatus(in).body, "Some networks"));   // help after a while (D7: SearchHelp)
    in.secondsInPhase = 0;

    // The list (DEVICES.md D1): number, name, address, "last used", highlight
    in.phase = AppPhase::Choosing;
    in.rows = { { { "ExternalDisplay-Pro", "10.0.0.3", 0, "", "" }, true, "" },
                { { "ExternalDisplay-Air", "10.0.0.2", 0, "", "" }, false, "" } };
    in.highlighted = 1;
    s = BuildStatus(in);
    CHECK(s.title == "Macs sharing their screen" && s.rows.size() == 2 && s.firstRow == 0);
    CHECK(s.rows[0].key == "1" && s.rows[0].label == "Pro" && Contains(s.rows[0].below, "used last") &&
          !s.rows[0].highlighted);
    CHECK(s.rows[1].key == "2" && s.rows[1].label == "Air" && !Contains(s.rows[1].below, "used last") &&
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
        in.rows.push_back({ { "ExternalDisplay-Mac " + std::to_string(i), "10.0.1." + std::to_string(i), 0, "", "" }, false, "" });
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
    CHECK(Contains(BuildStatus(in).body, "click Start in the Mac app") && Contains(BuildStatus(in).footer, "F6"));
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

    // S6: the second screen's lines carry "/2" after their component, on this thread only
    CHECK(Log::Init(path, LogLevel::Info));
    {
        Log::TagScope tag("/2");
        LOG_INFO("Net") << "second";
    }
    LOG_INFO("Net") << "first";
    Log::Shutdown();
    std::ifstream tagged(path);
    std::stringstream taggedText;
    taggedText << tagged.rdbuf();
    CHECK(Contains(taggedText.str(), "INFO  [Net/2] second"));
    CHECK(Contains(taggedText.str(), "INFO  [Net] first"));
    CHECK(Log::ThreadTag() == nullptr);
    std::remove(path.c_str());
}

static void TestSecondMonitor() {
    std::printf("Second monitor (S6): which one, where it is, when it opens\n");
    // Two 1920×1080 monitors side by side: the second right of the first, level
    std::vector<MonitorRect> two = { { 0, 0, 1920, 1080 }, { 1920, 0, 3840, 1080 } };
    CHECK(ChooseSecondMonitor(two, 0) == 1);
    CHECK(ChooseSecondMonitor(two, 1) == 0);
    CHECK(ChooseSecondMonitor({ { 0, 0, 1920, 1080 } }, 0) == -1);   // one monitor
    CHECK(ChooseSecondMonitor(two, -1) == -1 && ChooseSecondMonitor(two, 2) == -1);
    MonitorPlacement p = PlaceSecondMonitor(two[0], two[1], 100);
    CHECK(p.side == 1 && p.offset == 0);
    p = PlaceSecondMonitor(two[1], two[0], 100);   // seen from the other one: left of it
    CHECK(p.side == 2 && p.offset == 0);
    // A laptop at 150 % (2880×1800 px = 1920×1200 pt) with a monitor left of it,
    // 300 px lower: the offset is in the laptop's points (300 ÷ 1.5 = 200)
    const MonitorRect laptop = { 0, 0, 2880, 1800 }, left = { -1920, 300, 0, 1380 };
    p = PlaceSecondMonitor(laptop, left, 150);
    CHECK(p.side == 2 && p.offset == 200);
    // Above (negative x along: it starts left of the first's left edge) and below
    p = PlaceSecondMonitor(laptop, { -300, -1080, 1620, 0 }, 150);
    CHECK(p.side == 3 && p.offset == -200);
    p = PlaceSecondMonitor(laptop, { 480, 1800, 2400, 2880 }, 150);
    CHECK(p.side == 4 && p.offset == 320);
    // Corner to corner counts as beside (the Mac keeps them touching)
    p = PlaceSecondMonitor({ 0, 0, 1920, 1080 }, { 1920, 1080, 3840, 2160 }, 100);
    CHECK(p.side == 1 && p.offset == 1080);
    // A scale Windows does not use is taken as 100 %
    p = PlaceSecondMonitor({ 0, 0, 1920, 1080 }, { 1920, 100, 3840, 1180 }, 0);
    CHECK(p.side == 1 && p.offset == 100);
    // Three monitors: the one sharing the longest edge with the first, not the first listed
    std::vector<MonitorRect> three = { { 0, 0, 1920, 1080 }, { 1920, 900, 3840, 1980 }, { -1920, 0, 0, 1080 } };
    CHECK(ChooseSecondMonitor(three, 0) == 2);
    // None touches along an edge: the nearest
    std::vector<MonitorRect> apart = { { 0, 0, 1920, 1080 }, { 5000, 0, 6920, 1080 }, { 0, 2000, 1920, 3080 } };
    CHECK(ChooseSecondMonitor(apart, 0) == 2);
    // An empty or identical rectangle is never the second
    std::vector<MonitorRect> odd = { { 0, 0, 1920, 1080 }, { 0, 0, 1920, 1080 }, { 1920, 0, 1920, 1080 } };
    CHECK(ChooseSecondMonitor(odd, 0) == -1);

    // When it opens: only on proven facts
    SecondScreenFacts f;
    f.wanted = f.monitor = f.session = f.verified = f.macTakes = f.shown = true;
    CHECK(DecideSecondScreen(f) == SecondScreenAction::Open);
    CHECK(SecondScreenWaitReason(f) == 0);
    SecondScreenFacts g = f;
    g.wanted = false;                              // F10 off
    CHECK(DecideSecondScreen(g) == SecondScreenAction::None);
    g = f; g.monitor = false;
    CHECK(DecideSecondScreen(g) == SecondScreenAction::None && SecondScreenWaitReason(g) == 2);
    g = f; g.verified = false;                     // the first screen's proof is not there (yet)
    CHECK(DecideSecondScreen(g) == SecondScreenAction::None && SecondScreenWaitReason(g) == 3);
    g = f; g.macTakes = false;                     // an older Mac, or one PC at a time
    CHECK(DecideSecondScreen(g) == SecondScreenAction::None && SecondScreenWaitReason(g) == 4);
    g = f; g.shown = false;                        // asked, waiting, full or stopped on the Mac
    CHECK(DecideSecondScreen(g) == SecondScreenAction::None && SecondScreenWaitReason(g) == 3);
    g = f; g.retryDue = false;                     // the pause after a failure
    CHECK(DecideSecondScreen(g) == SecondScreenAction::None);
    // When it closes: F10, the monitor gone, the session gone, the Mac proven to say no
    SecondScreenFacts o = f;
    o.open = true;
    CHECK(DecideSecondScreen(o) == SecondScreenAction::None);
    g = o; g.wanted = false;
    CHECK(DecideSecondScreen(g) == SecondScreenAction::Close);
    g = o; g.monitor = false;
    CHECK(DecideSecondScreen(g) == SecondScreenAction::Close);
    g = o; g.session = false;
    CHECK(DecideSecondScreen(g) == SecondScreenAction::Close);
    g = o; g.macTakes = false;
    CHECK(DecideSecondScreen(g) == SecondScreenAction::Close);
    // The first screen connecting again (no proof yet, not shown): the second stays
    g = o; g.verified = false; g.macTakes = false; g.shown = false;
    CHECK(DecideSecondScreen(g) == SecondScreenAction::None);

    // What F10 says, and the card on the second monitor
    CHECK(Contains(SecondScreenNotice(SecondScreenNoticeKind::On, "Studio"), "second screen of Studio"));
    CHECK(Contains(SecondScreenNotice(SecondScreenNoticeKind::Off, "Studio"), "F10 turns it on again"));
    CHECK(Contains(SecondScreenNotice(SecondScreenNoticeKind::NoMonitor, ""), "second monitor"));
    CHECK(Contains(SecondScreenNotice(SecondScreenNoticeKind::NotYet, ""), "once the Mac shows"));
    CHECK(Contains(SecondScreenNotice(SecondScreenNoticeKind::MacCannot, "Studio"), "Studio does not show"));
    CHECK(Contains(SecondScreenNotice(SecondScreenNoticeKind::MacCannot, "Studio"), "A screen for each PC"));
    CHECK(Contains(SecondScreenNotice(SecondScreenNoticeKind::Hint, "Studio"), "F10"));
    StatusInputs in;
    in.phase = AppPhase::Connecting;
    in.macName = "Studio";
    in.secondScreen = true;
    StatusStrings card = BuildStatus(in);
    CHECK(card.title == "Second screen · Connecting to Studio…");
    CHECK(Contains(card.footer, "F10 second screen off") && !Contains(card.footer, "F6"));
    in.phase = AppPhase::ChoosingScreen;
    card = BuildStatus(in);
    CHECK(Contains(card.footer, "F6 close the list") && !Contains(card.footer, "other Macs"));
    in.phase = AppPhase::Streaming;
    card = BuildStatus(in);
    CHECK(card.title.empty());                      // the picture: no card
    in.phase = AppPhase::ConfirmQuit;               // Esc asks first, on both monitors
    card = BuildStatus(in);
    CHECK(card.title == "Quit External Display?" && card.rows.size() == 2 && card.rows[0].highlighted);
    CHECK(card.rows[0].detail == "Enter" && card.rows[1].detail == "Esc" && Contains(card.body, "Both"));
    in.secondScreen = false;
    card = BuildStatus(in);
    CHECK(card.title == "Quit External Display?" && !Contains(card.body, "Both"));
    in.phase = AppPhase::Connecting;
    in.secondScreen = false;                        // the first screen as before
    card = BuildStatus(in);
    CHECK(card.title == "Connecting to Studio…" && Contains(card.footer, "F6 choose a Mac"));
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
    // 16:9 stream (1920x1080) on a 16:10 panel (2560x1600): bars top and bottom
    VideoViewport v = ComputeVideoViewport(2560, 1600, 1920, 1080);
    CHECK(Near(v.x, 0) && Near(v.width, 2560) && Near(v.height, 1440) && Near(v.y, 80));
    CHECK(!IsOneToOne(v, 1920, 1080));
    float x, y;
    WindowToVideo(1280, 800, 2560, 1600, 1920, 1080, x, y);         // pixel-exact: last pixel = 1.0
    CHECK(Near(x, 1280.0f / 2559.0f) && Near(y, 720.0f / 1439.0f));
    WindowToVideo(0, 80, 2560, 1600, 1920, 1080, x, y);             // top-left of the picture
    CHECK(Near(x, 0) && Near(y, 0));
    WindowToVideo(2559, 1519, 2560, 1600, 1920, 1080, x, y);        // bottom-right pixel
    CHECK(Near(x, 1) && Near(y, 1));
    WindowToVideo(100, 20, 2560, 1600, 1920, 1080, x, y);           // in the top bar → edge
    CHECK(Near(y, 0));
    // Stretching over the whole window (the old mapping) would give 0.725 here
    WindowToVideo(0, 1160, 2560, 1600, 1920, 1080, x, y);
    CHECK(Near(y, 1080.0f / 1439.0f));

    // 16:10 stream on a 16:9 window: bars left and right
    v = ComputeVideoViewport(1920, 1080, 1920, 1200);
    CHECK(Near(v.y, 0) && Near(v.height, 1080) && Near(v.width, 1728) && Near(v.x, 96));
    WindowToVideo(50, 500, 1920, 1080, 1920, 1200, x, y);           // in the left bar
    CHECK(Near(x, 0));

    // Unknown size: whole window
    WindowToVideo(959, 539, 1919, 1079, 0, 0, x, y);
    CHECK(Near(x, 0.5f) && Near(y, 0.5f));
    WindowToVideo(-5, 99999, 100, 100, 0, 0, x, y);
    CHECK(Near(x, 0) && Near(y, 1));
}

static void TestOneToOne() {
    std::printf("Sharp text (R12): this screen's own pixels drawn 1:1 on whole pixels\n");
    // The Mac sends the PC's pixels: exactly the window
    VideoViewport v = ComputeVideoViewport(1920, 1080, 1920, 1080);
    CHECK(v.x == 0 && v.y == 0 && v.width == 1920 && v.height == 1080 && IsOneToOne(v, 1920, 1080));
    // Mirror optimized for the Mac (1920x1243 fitted: 1670x1080): 1:1 between bars, whole pixels
    v = ComputeVideoViewport(1920, 1080, 1670, 1080);
    CHECK(IsOneToOne(v, 1670, 1080) && v.x == 125 && v.y == 0);
    // An odd difference: the half pixel goes, not every pixel blurred by it
    v = ComputeVideoViewport(1366, 768, 1364, 768);
    CHECK(IsOneToOne(v, 1364, 768) && v.x == 1);
    // A 16:9 stream on a 16:10 panel at its own size: bars top and bottom, 1:1
    v = ComputeVideoViewport(1920, 1200, 1920, 1080);
    CHECK(IsOneToOne(v, 1920, 1080) && v.y == 60);
    // A stream a little larger than the window (a window's frame) is scaled, not cut
    v = ComputeVideoViewport(1918, 1078, 1920, 1080);
    CHECK(!IsOneToOne(v, 1920, 1080));
    // Scaled (light: 1536x864 on 1920x1080): edges on whole pixels
    v = ComputeVideoViewport(1920, 1080, 1536, 864);
    CHECK(!IsOneToOne(v, 1536, 864) && v.width == 1920 && v.height == 1080);
    v = ComputeVideoViewport(1000, 1000, 1920, 1080);
    CHECK(v.x == 0 && v.y == std::round(v.y) && v.height == std::round(v.height) && v.width == 1000);
    // The mouse maps through the same rectangle: the picture's first and last pixels
    float x, y;
    WindowToVideo(125, 0, 1920, 1080, 1670, 1080, x, y);
    CHECK(Near(x, 0) && Near(y, 0));
    WindowToVideo(125 + 1669, 1079, 1920, 1080, 1670, 1080, x, y);
    CHECK(Near(x, 1) && Near(y, 1));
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

/// SCREENS.md S4: F6's list of screens, the notices, F2's line
static void TestWatchTexts() {
    std::printf("Watching another screen (SCREENS.md S4): F6's list, notices, F2\n");
    StatusInputs in;
    in.phase = AppPhase::ChoosingScreen;
    in.macName = "Studio";
    ScreenRow own;
    own.kind = ScreenRow::Kind::Own;
    own.shown = true;
    own.watchers = 1;
    ScreenRow a;
    a.kind = ScreenRow::Kind::Pc;
    a.name = "PC A";
    a.width = 1280;
    a.height = 720;
    a.controls = true;
    a.watchers = 2;
    ScreenRow mac;
    mac.kind = ScreenRow::Kind::Mac;
    mac.name = "Studio";
    mac.width = 1440;
    mac.height = 900;
    ScreenRow others;
    others.kind = ScreenRow::Kind::OtherMacs;
    in.screenRows = { own, a, mac, others };
    in.screenHighlighted = 1;
    StatusStrings s = BuildStatus(in);
    CHECK(s.title == "Screens on Studio");
    CHECK(Contains(s.body, "Your own screen stays on Studio meanwhile"));
    CHECK(!Contains(s.body, "mouse and keyboard"));
    CHECK(Contains(s.footer, "F6 other Macs") && Contains(s.footer, "Enter show"));
    CHECK(s.rows.size() == 4);
    if (s.rows.size() == 4) {
        CHECK(s.rows[0].key == "1" && s.rows[0].label == "This PC's own screen");
        CHECK(s.rows[0].detail == "yours on Studio  ·  watched by 1 PC  ·  shown now");
        CHECK(s.rows[1].label == "‘PC A’" && s.rows[1].highlighted && !s.rows[0].highlighted);
        CHECK(s.rows[1].detail == "1280 × 720  ·  has the mouse and keyboard  ·  watched by 2 PCs");
        CHECK(s.rows[2].label == "Studio (the Mac's own screen)" && s.rows[2].detail == "1440 × 900");
        CHECK(s.rows[3].key == "4" && s.rows[3].label == "Other Macs…" &&
              s.rows[3].detail == "ends the session with Studio");
    }
    in.controlsMac = true;
    CHECK(Contains(BuildStatus(in).body, "they work on the screen it shows"));

    using K = WatchNoticeKind;
    CHECK(WatchStateNotice(K::Watching, "PC A", false, "Studio", false) ==
          "Showing ‘PC A’'s screen. F6 = another screen or this PC's own.");
    CHECK(WatchStateNotice(K::Watching, "PC A", false, "Studio", true) ==
          "Showing ‘PC A’'s screen. F6 = another screen or this PC's own. This PC's mouse and keyboard work on it.");
    CHECK(WatchStateNotice(K::Watching, "Studio", true, "Studio", false) ==
          "Showing Studio's own screen. F6 = another screen or this PC's own.");
    CHECK(WatchStateNotice(K::Own, "PC A", false, "Studio", false) == "This PC's own screen again.");
    CHECK(WatchStateNotice(K::Refused, "", false, "Studio", false) == "Studio's user does not let this PC watch other screens.");
    CHECK(WatchStateNotice(K::Refused, "", false, "", false) == "The Mac's user does not let this PC watch other screens.");
    CHECK(WatchStateNotice(K::RefusedNow, "PC A", false, "Studio", false) ==
          "Studio's user switched off watching for this PC: its own screen again.");
    CHECK(WatchStateNotice(K::Gone, "PC A", false, "Studio", false) == "‘PC A’'s screen is gone: this PC's own screen again.");
    CHECK(WatchStateNotice(K::TooSlow, "PC A", false, "Studio", false) ==
          "This PC's connection is too slow for ‘PC A’'s screen: its own screen again.");
    CHECK(WatchStateNotice(K::Unavailable, "", false, "Studio", false) == "That screen is not on Studio now.");

    CHECK(WatchersNotice(0, {}) == "Nobody watches this screen now.");
    CHECK(WatchersNotice(1, { "PC B" }) == "‘PC B’ is watching this screen.");
    CHECK(WatchersNotice(2, { "PC B", "PC C" }) == "‘PC B’ and ‘PC C’ are watching this screen.");
    CHECK(WatchersNotice(3, { "PC B", "PC C", "PC D" }) == "‘PC B’, ‘PC C’ and ‘PC D’ are watching this screen.");
    CHECK(WatchersNotice(6, { "B", "C", "D", "E" }) == "‘B’, ‘C’, ‘D’, ‘E’ and 2 more are watching this screen.");

    CHECK(WatchOverlayText(false, "", false, 0, {}) == "Showing: this PC's own screen");
    CHECK(WatchOverlayText(true, "PC A", false, 2, { "PC B", "PC C" }) ==
          "Showing: ‘PC A’'s screen\nWatched by: ‘PC B’, ‘PC C’");
    CHECK(WatchOverlayText(true, "Studio", true, 5, { "B", "C", "D", "E" }) ==
          "Showing: the Mac's own screen\nWatched by: ‘B’, ‘C’, ‘D’, ‘E’ and 1 more");

    // S5: the Mac's user stopped this PC's screen
    StatusInputs stopped;
    stopped.phase = AppPhase::AccessRefused;
    stopped.macName = "Studio";
    stopped.stoppedByMac = true;
    s = BuildStatus(stopped);
    CHECK(s.title == "Studio stopped this PC's screen");
    CHECK(Contains(s.body, "Its windows are on Studio's own screen now.") && Contains(s.body, "Press Enter to connect again"));
    CHECK(Contains(s.footer, "Enter connect again"));
    stopped.stoppedByMac = false;
    CHECK(BuildStatus(stopped).title == "Studio did not allow this PC");   // D6 as before
    stopped.macName.clear();
    stopped.stoppedByMac = true;
    CHECK(BuildStatus(stopped).title == "The Mac stopped this PC's screen");
}

int main() {
    TestVideoViewport();
    TestOneToOne();
    TestOptions();
    TestMacChooser();
    TestMacIdentityInList();
    TestPairedInList();
    TestStatusTexts();
    TestDisplayElsewhereTexts();
    TestPairingClosedText();
    TestDeviceRightsTexts();
    TestSeveralMacs();
    TestSameNamesAndKeptTexts();
    TestOwnScreenTexts();
    TestControlTexts();
    TestWatchTexts();
    TestTypedAddresses();
    TestSearchHelp();
    TestWiden();
    TestLogging();
    TestReplayWindow();
    TestKeyframeGate();
    TestSecondMonitor();
    std::printf("\n%d checks, %d failed\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
