// =============================================================================
// ReceiverApp.cpp — Main loop of the receiver
// =============================================================================

#include "App/ReceiverApp.h"
#include "App/NetworkInfo.h"
#include "App/Dpi.h"
#include "App/Log.h"
#include "App/SecurityLog.h"
#include "App/Utf8.h"
#include "Input/PointerCursor.h"
#include "Input/VideoViewport.h"
#include "Performance/PipelineClock.h"
#include "UI/PinPrompt.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <ctime>

namespace {

std::string BenchmarkBasePath() {
    std::time_t now = std::time(nullptr);
    std::tm local{};
    localtime_s(&local, &now);
    char name[64];
    std::strftime(name, sizeof(name), "bench-%Y%m%d-%H%M%S", &local);
    return name;
}

const wchar_t* StateName(StreamReceiver::State state) {
    switch (state) {
        case StreamReceiver::State::Disconnected: return L"Disconnected";
        case StreamReceiver::State::Connecting:   return L"Connecting";
        case StreamReceiver::State::Connected:    return L"Connected";
        case StreamReceiver::State::Streaming:    return L"Streaming";
        case StreamReceiver::State::Reconnecting: return L"Reconnecting";
        default:                                  return L"Error";
    }
}

/// Keys of the list of Macs (DEVICES.md D1); the numbers are handled apart
MacChooser::Key ChooserKey(UINT vk) {
    switch (vk) {
        case VK_UP:     return MacChooser::Key::Up;
        case VK_DOWN:   return MacChooser::Key::Down;
        case VK_PRIOR:  return MacChooser::Key::PageUp;
        case VK_NEXT:   return MacChooser::Key::PageDown;
        case VK_HOME:   return MacChooser::Key::Home;
        case VK_END:    return MacChooser::Key::End;
        case VK_RETURN: return MacChooser::Key::Enter;
        case VK_DELETE: return MacChooser::Key::Delete;
        default:        return MacChooser::Key::Other;
    }
}

/// Media Foundation needs COM on the thread that decodes
struct ComScope {
    ComScope() { CoInitializeEx(nullptr, COINIT_MULTITHREADED); }
    ~ComScope() { CoUninitialize(); }
};

} // namespace

// ── Construction ────────────────────────────────────────────────────────────

std::unique_ptr<D3D11Renderer> ReceiverApp::CreateRenderer(const Window& window, GpuPreference gpu,
                                                           RendererMode firstMode, std::string& degraded) {
    std::string failures;
    for (RendererMode mode : { RendererMode::Full, RendererMode::Compatible, RendererMode::Software }) {
        if (static_cast<int>(mode) < static_cast<int>(firstMode)) continue;
        try {
            auto renderer = std::make_unique<D3D11Renderer>(
                window.GetHandle(), window.GetWidth(), window.GetHeight(), gpu, mode);
            degraded = mode == RendererMode::Full ? std::string() : failures;
            if (mode != RendererMode::Full) {
                LOG_WARN("Renderer") << "Running in " << RendererModeName(mode) << " mode";
            }
            return renderer;
        } catch (const std::exception& e) {
            LOG_ERROR("Renderer") << RendererModeName(mode) << " renderer failed: " << e.what();
            failures += std::string(RendererModeName(mode)) + ": " + e.what() + "\n";
        }
    }
    throw std::runtime_error("Direct3D 11 could not be initialised on this PC.\n\n" + failures +
                             "\nUpdate the graphics driver, or try --gpu=high / --gpu=low.");
}

ReceiverApp::ReceiverApp(Window& window, const Options& options)
    : window_(window), options_(options) {
    D3D11Renderer::LogAdapters();
    renderer_ = CreateRenderer(window_, options_.gpu, options_.renderer, rendererDegraded_);
    LOG_INFO("Renderer") << "Rendering on " << WideToUtf8(renderer_->GetAdapterName()) << " ("
                         << RendererModeName(renderer_->GetMode()) << " mode)";
    wakeEvent_ = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    localPointerWanted_ = options_.localCursor;
    presentImmediately_ = options_.presentImmediately;
}

ReceiverApp::ReceiverApp(Window& window, const Options& options, const SecondScreenSetup& setup)
    : window_(window), options_(options), secondSetup_(std::make_unique<SecondScreenSetup>(setup)) {
    // SCREENS.md S6: the second screen. The first one records the benchmark.
    options_.benchSeconds = 0;
    options_.testPattern = false;
    renderer_ = CreateRenderer(window_, options_.gpu, options_.renderer, rendererDegraded_);
    LOG_INFO("Renderer") << "Rendering on " << WideToUtf8(renderer_->GetAdapterName()) << " ("
                         << RendererModeName(renderer_->GetMode()) << " mode)";
    wakeEvent_ = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    localPointerWanted_ = options_.localCursor;
    presentImmediately_ = options_.presentImmediately;
    sharedPairing_ = setup.pairing;
    settings_ = setup.settings;
}

ReceiverApp::~ReceiverApp() {
    // S6: the second screen first: it uses this one's pairing records
    closeSecondScreen("");
    if (resolverCancel_) resolverCancel_->store(true);
    if (clipboard_) clipboard_->stop();
    if (receiver_) receiver_->disconnect();   // joins the network threads
    if (decoder_) decoder_->shutdown();
    window_.SetInputCapture(nullptr);
    window_.SetClientCursor(nullptr, false);
    if (macCursor_) DestroyIcon(macCursor_);
    if (wakeEvent_) CloseHandle(wakeEvent_);
}

// ── Finding and connecting (DEVICES.md D1) ──────────────────────────────────

void ReceiverApp::startChoosing(bool automatic) {
    finder_ = std::make_unique<MacFinder>();
    chooser_ = std::make_unique<MacChooser>(rememberedMac_, automatic, unanswered_);
    forgetPending_ = false;
    LOG_INFO("Discovery") << "Searching for Macs on the network"
                          << (rememberedMac_.serviceName.empty() ? std::string()
                                  : " (last used: " + FriendlyMacName(rememberedMac_.serviceName) +
                                        (rememberedMac_.id.empty() ? ")" : ", ID " + rememberedMac_.id.substr(0, 4) + "…)"));
    lastStatusUs_ = 0;
    forceRender_ = true;
}

void ReceiverApp::handleListInput() {
    // In the order they came: keys typed for the Mac before F6 stay out of
    // the new list, and without a list everything is dropped
    for (const Window::ListInput& input : window_.TakeListInput()) {
        using Kind = Window::ListInput::Kind;
        if (confirmingQuit_) {   // Esc's question: Enter or a click on Quit; anything else stays
            if (input.kind == Kind::Key) {
                answerQuit(input.key == VK_RETURN);
            } else if (input.kind == Kind::Click) {
                const int row = statusRowAt(input.x, input.y);
                if (row == 0) answerQuit(true);
                else if (row == 1) answerQuit(false);
            } else if (input.kind == Kind::ChooseMac) {
                answerQuit(false);
            }
            continue;
        }
        if (input.kind == Kind::ChooseMac) {   // F6
            if (options_.testPattern) continue;
            if (isSecondScreen()) {   // S6: its own list of screens; the Macs are the first screen's
                if (choosingScreen_) {
                    closeScreenList();
                } else if (openScreenList()) {
                    LOG_INFO("Main") << "F6: the screens of " << macName_;
                }
                continue;
            }
            if (chooser_) {
                chooser_->key(MacChooser::Key::Other);   // already the list: only stops a countdown
            } else if (!choosingScreen_ && openScreenList()) {
                // S4: a Mac that lets this PC watch: its screens first, F6 again for the Macs
                LOG_INFO("Main") << "F6: the screens of " << macName_;
            } else {
                closeScreenList();
                LOG_INFO("Main") << "F6: back to the list of Macs";
                endSession();
                setNote("");
                startChoosing(false);
            }
            continue;
        }
        if (choosingScreen_) {   // S4: F6's list of screens
            handleScreenListInput(input);
            continue;
        }
        if (!chooser_) {
            // D3: "pair again?" waits for Enter (F6 is the no, above)
            StreamReceiver::PairAgainRequest question;
            if (input.kind == Kind::Key && input.key == VK_RETURN && receiver_ && receiver_->pairAgainPending(question)) {
                receiver_->pairAgain();
                setNote("");
            } else if (input.kind == Kind::Key && input.key == VK_RETURN && receiver_ &&
                       (receiver_->pairingClosed() || receiver_->accessRefused() || receiver_->removedByMac())) {
                receiver_->retryPairing();   // D5/D6: after "Pair a new PC…", "Not now" or being removed
                setNote("");
            } else if (input.kind == Kind::Key && input.key == VK_RETURN && receiver_ &&
                       elsewhereArmed(PipelineClock::NowUs()) &&
                       receiver_->displayElsewhere().where != StreamReceiver::DisplayWhere::Asking) {
                // D4: the display shows on another PC; this user asks for it
                if (receiver_->takeDisplay()) setNote("");
            } else if (input.kind == Kind::Key && input.key == VK_F3 && receiver_ && !controlAllowed_.load()) {
                // D6: F3 has nothing to switch on (S2: nor while another PC has the mouse and keyboard)
                showNotice(watchingNotice(), PipelineClock::NowUs());
            }
            continue;   // otherwise a session: those were for the Mac
        }
        if (forgetPending_) {
            // D3: Enter forgets the Mac; any other key or a click keeps it
            if (input.kind == Kind::Key || input.kind == Kind::Click) {
                forgetPending_ = false;
                lastStatusUs_ = 0;
                if (input.kind == Kind::Key && input.key == VK_RETURN && pairing_) startForget(forgetMac_);
            }
            continue;
        }
        if (showingPairedMacs_) {   // D6
            handlePairedMacsInput(input);
            continue;
        }
        if (input.kind == Kind::Key && input.key == 'A') {   // D7: type the Mac's address
            addressRequested_ = true;
            continue;
        }
        switch (input.kind) {
            case Kind::Key:
                if (input.key >= '1' && input.key <= '9') {
                    chooser_->digit(static_cast<int>(input.key - '0'));
                } else if (input.key >= VK_NUMPAD1 && input.key <= VK_NUMPAD9) {
                    chooser_->digit(static_cast<int>(input.key - VK_NUMPAD0));
                } else {
                    chooser_->key(ChooserKey(input.key));
                }
                break;
            case Kind::Move:
                chooser_->pointAt(statusRowAt(input.x, input.y));
                break;
            case Kind::Click:
                chooser_->click(statusRowAt(input.x, input.y));
                break;
            case Kind::Wheel:
                for (int i = 0; i < std::abs(input.steps) && i < 10; i++) {
                    chooser_->key(input.steps > 0 ? MacChooser::Key::Up : MacChooser::Key::Down);
                }
                break;
            case Kind::ChooseMac:
                break;
        }
    }
}

int ReceiverApp::statusRowAt(int x, int y) const {
    if (!showStatus_ || status_.rows.empty()) return -1;
    const int row = renderer_->StatusRowAt(x, y);
    return row < 0 ? -1 : statusFirstRow_ + row;
}

void ReceiverApp::updateFinding() {
    if (isSecondScreen()) {   // S6: F6's list of screens only
        handleListInput();
        return;
    }
    // D6: F8 opens and closes the paired Macs (from the list only)
    if (window_.TakePairedMacsRequest() && chooser_ && !forgetPending_ && !goodbye_) {
        showingPairedMacs_ = !showingPairedMacs_;
        pairedHighlight_ = 0;
        chooser_->key(MacChooser::Key::Other);   // no Mac is chosen by itself behind it
        lastStatusUs_ = 0;
    }
    // Input first: a click means the rows as they were drawn
    handleListInput();
    if (!chooser_ || !finder_) return;
    if (addressRequested_) {   // D7
        addressRequested_ = false;
        askForAddress();
        if (!chooser_) return;   // connecting to the typed address
    }
    // D7: paired Macs discovery has not found (yet) are listed by their last addresses
    std::vector<FoundMac> found = MergeRemembered(finder_->found(), rememberedMacs());
    for (FoundMac& mac : found) mac.paired = pairing_ && pairing_->isPaired(mac.id, mac.name);   // D3
    chooser_->update(found, PipelineClock::NowUs() / 1e6);
    FoundMac toForget;
    if (chooser_->takeForgetRequest(toForget)) {
        forgetPending_ = true;
        forgetMac_ = toForget;
        lastStatusUs_ = 0;
    }
    FoundMac chosen;
    if (!chooser_->takeChoice(chosen)) return;
    const std::string label = chooser_->choiceLabel();
    const bool byItself = chooser_->automatic();

    LOG_INFO("Discovery") << "Chose " << (label.empty() ? MacDisplayName(chosen) : label) << " at " << chosen.address
                          << (chosen.remembered ? " (its last known address)" : "")
                          << (byItself ? " (by itself)" : " (by the user)");
    chooser_.reset();
    finder_.reset();   // stop browsing
    settings_.lastMacName = chosen.name;
    settings_.lastMacId = chosen.id;   // a renamed Mac stays the one used last (D2)
    SaveSettings(ReceiverSettingsPath(), settings_);
    rememberedMac_ = LastUsedMac(chosen.name, chosen.id);
    connectTo(chosen, label);
    // D8: chosen by itself at an address from another time: if nobody answers
    // there, the next paired Mac (checkFirstContact)
    if (byItself && chosen.remembered) firstContactDeadlineUs_ = PipelineClock::NowUs() + kFirstContactUs;
}

void ReceiverApp::checkFirstContact(int64_t nowUs) {
    if (!firstContactDeadlineUs_ || !receiver_) return;
    if (receiver_->macReached()) {
        firstContactDeadlineUs_ = 0;   // it is there
        return;
    }
    const StreamReceiver::State state = receiver_->getState();
    if (nowUs < firstContactDeadlineUs_ || state == StreamReceiver::State::Connected ||
        state == StreamReceiver::State::Streaming) {
        return;   // still trying, or a connection waits for its answer
    }
    const std::string name = macName_;
    unanswered_.push_back(macId_.empty() ? macServiceName_ : macId_);
    LOG_INFO("Discovery") << name << " did not answer at its last known address: looking for another paired Mac";
    endSession();
    startChoosing(true);
    setNote(name + " did not answer at its last known address.");
}

void ReceiverApp::checkVerifiedMac() {
    if (isSecondScreen()) return;   // S6: the first screen keeps the records
    if (!receiver_ || macVerified_ || !receiver_->isSecure() || !receiver_->macIdentityVerified()) return;
    macVerified_ = true;
    const exdp::MacIdentity mac = receiver_->macIdentity();
    if (!mac.hasId) return;   // a Mac app from before D2: known by its address and service name
    const std::string id = exdp::MacIdToHex(mac.id);
    const std::string name = exdp::SanitizeName(mac.name);
    if (!macId_.empty() && id != macId_) {
        // The network said another ID: an old announcement, or someone else's.
        // The handshake proved this one.
        LOG_WARN("Discovery") << "The Mac announced ID " << macId_.substr(0, 4) << "… but proved "
                              << id.substr(0, 4) << "… — using the proven one";
    }
    macId_ = id;
    if (!name.empty() && name + macTag_ != macName_) {   // D8: the list's tag stays
        macName_ = name + macTag_;
        lastStatusUs_ = 0;
    }
    if (!macServiceName_.empty() && settings_.lastMacName == macServiceName_ && settings_.lastMacId != id) {
        settings_.lastMacId = id;
        SaveSettings(ReceiverSettingsPath(), settings_);
        rememberedMac_ = LastUsedMac(macServiceName_, id);
    }
    if (macServiceName_.empty() && settings_.lastMacId != id) {
        // D7: a typed address: this Mac is the one used last, known by its ID
        // (its remembered address brings it back at the next start)
        settings_.lastMacName.clear();
        settings_.lastMacId = id;
        SaveSettings(ReceiverSettingsPath(), settings_);
        rememberedMac_ = LastUsedMac("", id);
    }
}

// ── When the PC cannot find the Mac (DEVICES.md D7) ─────────────────────────

std::vector<FoundMac> ReceiverApp::rememberedMacs() const {
    std::vector<FoundMac> macs;
    if (!pairing_) return macs;
    const int64_t now = PipelineClock::NowUs();
    if (localNetworksUs_ == 0 || now - localNetworksUs_ > 5'000'000) {   // the list asks ten times a second
        localNetworks_ = LocalNetworks();
        localNetworksUs_ = now;
    }
    for (const PairedMac& record : pairing_->pairedMacs()) {
        if (record.addresses.empty()) continue;
        FoundMac mac;
        mac.name = record.serviceName;
        mac.port = record.port;
        mac.id = record.macId;
        mac.displayName = record.name;
        mac.paired = true;
        mac.addresses = OrderByNetwork(record.addresses, localNetworks_);
        macs.push_back(mac);
    }
    return macs;
}

void ReceiverApp::askForAddress() {
    if (chooser_) chooser_->key(MacChooser::Key::Other);   // nothing is chosen by itself behind the dialog
    std::string text = lastTypedAddress_, problem;
    TypedAddress typed;
    for (;;) {
        if (!PromptForMacAddress(window_.GetHandle(), text, problem, text)) return;   // cancelled
        if (ParseTypedAddress(text, typed, problem)) break;
    }
    lastTypedAddress_ = text;
    LOG_INFO("Discovery") << "Connecting to the typed address " << typed.host
                          << (typed.port ? ":" + std::to_string(typed.port) : std::string());
    FoundMac mac;
    mac.address = typed.host;          // a name (studio.local) is resolved when connecting
    mac.addresses = { typed.host };
    mac.port = typed.port;
    mac.displayName = typed.host;      // until the Mac says who it is
    chooser_.reset();
    finder_.reset();
    settings_.lastMacName.clear();     // known by its ID once it proved who it is
    connectTo(mac);
}

void ReceiverApp::handleRenameRequest() {
    if (!window_.TakeRenameRequest()) return;
    if (isSecondScreen()) return;   // S6: F7 belongs to the first screen
    // Renaming is touching the list: no Mac is chosen by itself behind the dialog
    if (chooser_) chooser_->key(MacChooser::Key::Other);
    const std::string computerName = DefaultReceiverName();
    std::string name;
    if (!PromptForPcName(window_.GetHandle(), settings_.pcName, computerName, name)) return;
    name = exdp::SanitizeName(name);
    if (name == exdp::SanitizeName(computerName)) name.clear();   // follows the computer's name again
    if (name == settings_.pcName) return;
    settings_.pcName = name;
    SaveSettings(ReceiverSettingsPath(), settings_);
    if (receiver_) receiver_->setReceiverName(name);   // sent from the next connection on
    LOG_INFO("Main") << "Macs will show this PC as '" << (name.empty() ? computerName : name) << "'";
    setNote("Macs will show this PC as “" + (name.empty() ? computerName : name) +
            "” from its next connection.");
}

void ReceiverApp::checkSessionEnded() {
    if (!receiver_ || isSecondScreen()) return;   // S6: the first screen closes the second (secondScreenFailed)
    const StreamReceiver::State state = receiver_->getState();
    if (state != StreamReceiver::State::Disconnected && state != StreamReceiver::State::Error) return;
    const std::string mac = macName_;
    std::string message = endSession();
    if (message.empty()) message = note_;   // e.g. "Pairing was rejected on the Mac."
    if (message.empty()) message = "The connection to " + mac + " ended.";
    LOG_INFO("Main") << "The session with " << mac << " ended: back to the list of Macs";
    startChoosing(false);
    setNote(message);
}

bool ReceiverApp::elsewhereArmed(int64_t nowUs) {
    if (!receiver_) return false;
    const StreamReceiver::DisplayElsewhere where = receiver_->displayElsewhere();
    if (where.serial != elsewhereSerial_) {
        elsewhereSerial_ = where.serial;
        elsewhereSinceUs_ = nowUs;
        lastStatusUs_ = 0;   // another PC's name, or another state: the card follows at once
    }
    return where.where != StreamReceiver::DisplayWhere::Here && nowUs - elsewhereSinceUs_ >= kTakeArmUs;
}

// ── What this PC may do, and the paired Macs (DEVICES.md D6) ────────────────

std::vector<PairedMacRow> ReceiverApp::pairedMacRows() const {
    std::vector<PairedMacRow> rows;
    if (!pairing_) return rows;
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    const std::vector<FoundMac> found = finder_ ? finder_->found() : std::vector<FoundMac>();
    const std::vector<PairedMac> records = pairing_->pairedMacs();
    for (const PairedMac& mac : records) {
        const bool here = std::any_of(found.begin(), found.end(), [&](const FoundMac& f) {
            return (!mac.macId.empty() && f.id == mac.macId) || (!mac.serviceName.empty() && f.name == mac.serviceName);
        });
        PairedMacRow row;
        row.label = mac.name.empty() ? FriendlyMacName(mac.serviceName) : mac.name;
        // D8: two paired Macs with one name: the start of their IDs, as in the list
        const int sameName = static_cast<int>(std::count_if(records.begin(), records.end(), [&](const PairedMac& other) {
            return (other.name.empty() ? FriendlyMacName(other.serviceName) : other.name) == row.label;
        }));
        if (sameName > 1 && !mac.macId.empty()) row.label += "  ·  " + mac.macId.substr(0, 4);
        row.detail = LastUsedText(mac.lastUsed, now) + (here ? "  ·  on this network" : "");
        rows.push_back(row);
    }
    return rows;
}

FoundMac ReceiverApp::pairedMacAt(int index) const {
    FoundMac mac;
    if (!pairing_) return mac;
    const std::vector<PairedMac> records = pairing_->pairedMacs();
    if (index < 0 || index >= static_cast<int>(records.size())) return mac;
    const PairedMac& record = records[static_cast<size_t>(index)];
    mac.id = record.macId;
    mac.name = record.serviceName;
    mac.displayName = record.name;
    mac.paired = true;
    if (finder_) {   // on this network now: it can be told
        for (const FoundMac& f : finder_->found()) {
            if ((!record.macId.empty() && f.id == record.macId) ||
                (!record.serviceName.empty() && f.name == record.serviceName)) {
                mac.address = f.address;
                mac.port = f.port;
                if (mac.name.empty()) mac.name = f.name;
                break;
            }
        }
    }
    return mac;
}

void ReceiverApp::handlePairedMacsInput(const Window::ListInput& input) {
    using Kind = Window::ListInput::Kind;
    const int count = static_cast<int>(pairedMacRows().size());
    auto highlight = [&](int index) {
        pairedHighlight_ = count == 0 ? 0 : (std::max)(0, (std::min)(count - 1, index));
        lastStatusUs_ = 0;
    };
    switch (input.kind) {
        case Kind::Key:
            if (input.key == VK_UP) highlight(pairedHighlight_ - 1);
            else if (input.key == VK_DOWN) highlight(pairedHighlight_ + 1);
            else if (input.key == VK_HOME) highlight(0);
            else if (input.key == VK_END) highlight(count - 1);
            else if (input.key == VK_DELETE && count > 0) {
                forgetMac_ = pairedMacAt(pairedHighlight_);
                forgetPending_ = true;
                lastStatusUs_ = 0;
            }
            break;
        case Kind::Click:
        case Kind::Move: {
            const int row = statusRowAt(input.x, input.y);
            if (row >= 0) highlight(row);
            break;
        }
        case Kind::Wheel:
            highlight(pairedHighlight_ - input.steps);
            break;
        case Kind::ChooseMac:
            break;
    }
}

void ReceiverApp::startForget(const FoundMac& mac) {
    const std::string name = MacDisplayName(mac);
    if (mac.address.empty() || !pairing_) {
        // Not on this network: it cannot be told
        if (pairing_) pairing_->forget(mac.id, mac.name);
        LOG_INFO("Pairing") << "Forgot " << name << " here; it is not on this network";
        SecurityLog::Record("Forgotten by this PC's user: " + name + " (not on this network: it was not told)");
        setNote("Forgot " + name + " here. It is not on this network: remove this PC in its Paired PCs too.");
        pairedHighlight_ = 0;
        return;
    }
    // On this network: a short connection asks it to remove this PC as well
    LOG_INFO("Pairing") << "Forgetting " << name << ": telling it at " << mac.address;
    SecurityLog::Record("Forgotten by this PC's user: " + name + " (telling it at " + mac.address + ")");
    goodbyeMac_ = mac;
    goodbye_ = std::make_unique<StreamReceiver>();
    goodbye_->setPairingManager(pairing_.get());
    goodbye_->setTargetMac(mac.id, mac.name);
    goodbye_->setReceiverName(settings_.pcName);
    goodbye_->setGoodbyeOnly(true);
    goodbye_->connect(mac.address, mac.port ? mac.port : exdp::TCP_PORT);
    goodbyeDeadlineUs_ = PipelineClock::NowUs() + 8'000'000;
    lastStatusUs_ = 0;
}

void ReceiverApp::updateGoodbye(int64_t nowUs) {
    if (!goodbye_) return;
    StreamReceiver::Goodbye result = goodbye_->goodbyeResult();
    if (result == StreamReceiver::Goodbye::Pending && nowUs < goodbyeDeadlineUs_) return;
    goodbye_->disconnect();
    goodbye_.reset();
    const std::string name = MacDisplayName(goodbyeMac_);
    if (result != StreamReceiver::Goodbye::Removed && pairing_) pairing_->forget(goodbyeMac_.id, goodbyeMac_.name);
    switch (result) {
        case StreamReceiver::Goodbye::Removed:
            setNote("Forgot " + name + ". It removed this PC too.");
            break;
        case StreamReceiver::Goodbye::AlreadyForgotten:
            setNote("Forgot " + name + ". It had already removed this PC.");
            break;
        case StreamReceiver::Goodbye::MacTooOld:
            setNote("Forgot " + name + " here. Its app is older and was not told: remove this PC there too.");
            break;
        default:
            setNote("Forgot " + name + " here. It did not answer: remove this PC in its Paired PCs too.");
            break;
    }
    LOG_INFO("Pairing") << "Forgot " << name << " (" << static_cast<int>(result) << ")";
    pairedHighlight_ = 0;
    lastStatusUs_ = 0;
}

void ReceiverApp::updateRights(int64_t nowUs) {
    if (!receiver_) return;
    using Control = StreamReceiver::Control;
    const StreamReceiver::Rights rights = receiver_->rights();
    const bool mayControl = !rights.known || rights.control;   // a Mac before D6 allows everything
    const bool clipboard = !rights.known || rights.clipboard;
    // Who has the Mac's mouse and keyboard. S3: the Mac says it (CONTROL_STATE),
    // and what it said last holds while the connection is made again. S2:
    // DISPLAY_STATE 7 names the PC that has them while this one shows its own screen.
    const StreamReceiver::ControlInfo info = receiver_->control();
    const Control previous = controlState_;
    bool controlNews = false;
    if (info.state != Control::Unknown && info.serial != controlSerial_) {
        controlNews = true;
        controlSerial_ = info.serial;
        controlState_ = info.state;
        controlOther_ = info.otherPc;
        controlSinceUs_ = nowUs;
    }
    const bool s3 = controlState_ != Control::Unknown;
    const bool here = s3 ? controlState_ == Control::Here : receiver_->controllingPc().empty();
    const std::string watching = here ? std::string() : s3 ? controlOther_ : receiver_->controllingPc();
    const bool control = mayControl && here;
    if (control != controlAllowed_.load() || watching != watchingPc_ || controlNews) {
        const bool changed = control != controlAllowed_.load();
        controlAllowed_.store(control);
        watchingPc_ = watching;
        // View only, or another PC has the mouse and keyboard: F3 has nothing to switch on, and nothing is captured
        if (!control && input_) {
            if (mayControl && input_->isEnabled()) resumeInput_ = true;   // watching: back on once this PC has control
            input_->setEnabled(false);
        }
        refreshInputCapture();   // S4: not while F6's list is up
        if (changed && control && (resumeInput_ || askedForControl_) && input_) {
            // S2: the PC that controlled the Mac left; S3: also this PC's F9
            resumeInput_ = false;
            askedForControl_ = false;
            input_->setEnabled(true);
            LOG_INFO("Input") << "This PC uses the Mac's mouse and keyboard now";
            showNotice(ControlNotice(macName_), nowUs);
        } else if (!mayControl) {
            if (changed) {
                LOG_INFO("Input") << "View only: the Mac does not take this PC's mouse and keyboard";
                showNotice(ViewOnlyNotice(macName_), nowUs);
            }
        } else if (s3 && controlNews) {
            ControlNoticeKind kind = ControlNoticeKind::Watching;
            switch (controlState_) {
                case Control::Here:    kind = ControlNoticeKind::Here; break;
                case Control::Other:   kind = previous == Control::Here ? ControlNoticeKind::Lost : ControlNoticeKind::Watching; break;
                case Control::Asking:  kind = ControlNoticeKind::Asking; break;
                case Control::Refused: kind = ControlNoticeKind::Refused; break;
                case Control::Away:    kind = ControlNoticeKind::Away; break;
                case Control::Nobody:  kind = ControlNoticeKind::Nobody; break;
                default: break;
            }
            // Here again without a change (the connection was made again): nothing to say
            if (kind != ControlNoticeKind::Here || changed) {
                if (kind == ControlNoticeKind::Here) askedForControl_ = false;
                if (kind == ControlNoticeKind::Refused || kind == ControlNoticeKind::Lost) askedForControl_ = false;
                LOG_INFO("Input") << ControlStateNotice(kind, controlOther_, macName_);
                showNotice(ControlStateNotice(kind, controlOther_, macName_), nowUs);
            }
        } else if (!s3 && !watching.empty()) {
            LOG_INFO("Input") << "Watching: '" << watching << "' uses the Mac's mouse and keyboard";
            showNotice(WatchingNotice(watching, macName_), nowUs);
        } else if (changed) {
            LOG_INFO("Input") << (control ? "The Mac takes this PC's mouse and keyboard again"
                                          : "View only: the Mac does not take this PC's mouse and keyboard");
            showNotice(control ? macName_ + " takes this PC's mouse and keyboard again (F3)." : ViewOnlyNotice(macName_),
                       nowUs);
        }
    }
    if (clipboard != clipboardAllowed_.load()) {
        clipboardAllowed_.store(clipboard);
        LOG_INFO("Clipboard") << (clipboard ? "Clipboard shared with the Mac again" : "The Mac does not share the clipboard");
    }
    if (noticeUntilUs_ && nowUs >= noticeUntilUs_) {   // the notice has been up long enough
        noticeUntilUs_ = 0;
        forceRender_ = true;
    }
}

std::string ReceiverApp::watchingNotice() const {
    const StreamReceiver::Rights rights = receiver_ ? receiver_->rights() : StreamReceiver::Rights{};
    if (rights.known && !rights.control) return ViewOnlyNotice(macName_);
    switch (controlState_) {   // S3: what the Mac said last
        case StreamReceiver::Control::Unknown:
            return watchingPc_.empty() ? ViewOnlyNotice(macName_) : WatchingNotice(watchingPc_, macName_);
        case StreamReceiver::Control::Away:
            return ControlStateNotice(ControlNoticeKind::Away, controlOther_, macName_);
        case StreamReceiver::Control::Nobody:
            return ControlStateNotice(ControlNoticeKind::Nobody, controlOther_, macName_);
        case StreamReceiver::Control::Asking:
            return ControlStateNotice(ControlNoticeKind::Asking, controlOther_, macName_);
        default:
            return ControlStateNotice(ControlNoticeKind::Watching, controlOther_, macName_);
    }
}

std::string ReceiverApp::controlOverlayText() const {
    const StreamReceiver::Rights rights = receiver_ ? receiver_->rights() : StreamReceiver::Rights{};
    if (rights.known && !rights.control) return "view only";
    const std::string other = "‘" + controlOther_ + "’";
    switch (controlState_) {
        case StreamReceiver::Control::Here:    return "this PC";
        case StreamReceiver::Control::Other:   return other + " (F9 asks)";
        case StreamReceiver::Control::Asking:  return other + ", the Mac's user is asked";
        case StreamReceiver::Control::Refused: return other + " (kept; F9 asks again)";
        case StreamReceiver::Control::Away:    return other + ", lost its connection (F9 takes)";
        case StreamReceiver::Control::Nobody:  return "nobody (F9 takes)";
        default:   // a Mac before S3
            return watchingPc_.empty() ? std::string("this PC") : "‘" + watchingPc_ + "’";
    }
}

// ── Watching another screen (SCREENS.md S4) ───────────────────────────────

bool ReceiverApp::openScreenList() {
    if (!receiver_ || !receiver_->isSecure() || receiver_->getState() != StreamReceiver::State::Streaming) return false;
    const AppPhase phase = currentPhase();
    if (phase != AppPhase::Streaming && phase != AppPhase::WaitingForPicture) return false;
    const StreamReceiver::ScreensInfo list = receiver_->screens();
    if (!list.known || !list.mayWatch) return false;   // as before S4: F6 is the list of Macs
    choosingScreen_ = true;
    refreshInputCapture();   // keys and clicks are for the list now, not the Mac
    buildScreenRows();
    screenHighlight_ = 0;
    for (size_t i = 0; i < screenRows_.size(); i++) {
        if (screenRows_[i].shown) screenHighlight_ = static_cast<int>(i);   // Enter keeps what is shown
    }
    lastStatusUs_ = 0;
    forceRender_ = true;
    return true;
}

void ReceiverApp::closeScreenList() {
    if (!choosingScreen_) return;
    choosingScreen_ = false;
    refreshInputCapture();
    lastStatusUs_ = 0;
    forceRender_ = true;
}

void ReceiverApp::buildScreenRows() {
    screenRows_.clear();
    screenRowIds_.clear();
    if (!receiver_) return;
    const StreamReceiver::ScreensInfo list = receiver_->screens();
    const StreamReceiver::WatchInfo shown = receiver_->watch();
    const bool watching = shown.state == StreamReceiver::Watch::Watching;
    ScreenRow own;
    own.kind = ScreenRow::Kind::Own;
    own.shown = !watching;
    own.watchers = receiver_->watchers().count;
    screenRows_.push_back(own);
    screenRowIds_.push_back(0);
    for (const StreamReceiver::ScreenChoice& screen : list.screens) {
        ScreenRow row;
        row.kind = screen.macScreen ? ScreenRow::Kind::Mac : ScreenRow::Kind::Pc;
        row.name = screen.name;
        row.width = screen.width;
        row.height = screen.height;
        row.controls = screen.controls;
        row.shown = watching && shown.id == screen.id;
        row.watchers = (std::max)(0, screen.watchers - (row.shown ? 1 : 0));   // the others
        screenRows_.push_back(row);
        screenRowIds_.push_back(screen.id);
    }
    if (!isSecondScreen()) {   // S6: the list of Macs belongs to the first screen
        ScreenRow others;
        others.kind = ScreenRow::Kind::OtherMacs;
        screenRows_.push_back(others);
        screenRowIds_.push_back(0);
    }
    const int last = static_cast<int>(screenRows_.size()) - 1;
    screenHighlight_ = (std::min)((std::max)(0, screenHighlight_), last);
}

void ReceiverApp::handleScreenListInput(const Window::ListInput& input) {
    using Kind = Window::ListInput::Kind;
    const int count = static_cast<int>(screenRows_.size());
    auto move = [&](int to) { screenHighlight_ = (std::min)((std::max)(0, to), count - 1); };
    switch (input.kind) {
        case Kind::Key:
            if (input.key >= '1' && input.key <= '9') {
                chooseScreenRow(static_cast<int>(input.key - '1'));
            } else if (input.key >= VK_NUMPAD1 && input.key <= VK_NUMPAD9) {
                chooseScreenRow(static_cast<int>(input.key - VK_NUMPAD1));
            } else if (input.key == VK_RETURN) {
                chooseScreenRow(screenHighlight_);
            } else if (input.key == VK_UP || input.key == VK_PRIOR) {
                move(input.key == VK_UP ? screenHighlight_ - 1 : 0);
            } else if (input.key == VK_DOWN || input.key == VK_NEXT) {
                move(input.key == VK_DOWN ? screenHighlight_ + 1 : count - 1);
            } else if (input.key == VK_HOME || input.key == VK_END) {
                move(input.key == VK_HOME ? 0 : count - 1);
            }
            break;
        case Kind::Move: {
            const int row = statusRowAt(input.x, input.y);
            if (row >= 0) move(row);
            break;
        }
        case Kind::Click: {
            const int row = statusRowAt(input.x, input.y);
            if (row >= 0) chooseScreenRow(row);
            break;
        }
        case Kind::Wheel:
            move(screenHighlight_ - input.steps);
            break;
        case Kind::ChooseMac:
            break;
    }
    lastStatusUs_ = 0;
    forceRender_ = true;
}

void ReceiverApp::chooseScreenRow(int row) {
    if (!receiver_ || row < 0 || row >= static_cast<int>(screenRows_.size())) return;
    const ScreenRow chosen = screenRows_[static_cast<size_t>(row)];
    const uint32_t id = screenRowIds_[static_cast<size_t>(row)];
    closeScreenList();
    switch (chosen.kind) {
        case ScreenRow::Kind::Own:
            if (!chosen.shown) receiver_->requestWatch(0);
            break;
        case ScreenRow::Kind::Pc:
        case ScreenRow::Kind::Mac:
            if (!chosen.shown) receiver_->requestWatch(id);
            break;
        case ScreenRow::Kind::OtherMacs:
            LOG_INFO("Main") << "F6: back to the list of Macs";
            endSession();
            setNote("");
            startChoosing(false);
            break;
    }
}

void ReceiverApp::updateWatch(int64_t nowUs) {
    if (!receiver_) return;
    using Watch = StreamReceiver::Watch;
    const StreamReceiver::WatchInfo w = receiver_->watch();
    if (w.serial != watchSerial_) {
        const bool wasWatching = watchSerial_ != 0 && lastWatch_ == Watch::Watching;
        watchSerial_ = w.serial;
        bool say = true;
        WatchNoticeKind kind = WatchNoticeKind::Own;
        switch (w.state) {
            case Watch::Own:         kind = WatchNoticeKind::Own; say = wasWatching; break;
            case Watch::Watching:    kind = WatchNoticeKind::Watching; break;
            case Watch::Refused:     kind = w.watchedBefore ? WatchNoticeKind::RefusedNow : WatchNoticeKind::Refused; break;
            case Watch::Gone:        kind = WatchNoticeKind::Gone; break;
            case Watch::TooSlow:     kind = WatchNoticeKind::TooSlow; break;
            case Watch::Unavailable: kind = WatchNoticeKind::Unavailable; break;
        }
        if (w.state != Watch::Unavailable && (w.state != Watch::Refused || w.watchedBefore)) {
            lastWatch_ = w.state == Watch::Watching ? Watch::Watching : Watch::Own;
        }
        if (say) {
            const std::string text = WatchStateNotice(kind, w.name, w.macScreen, macName_, controlAllowed_.load());
            LOG_INFO("Main") << text;
            showNotice(text, nowUs);
        }
        lastStatusUs_ = 0;   // the list, if it is up, shows what is shown now
    }
    const StreamReceiver::WatchersInfo watchers = receiver_->watchers();
    if (watchers.serial != watchersSerial_) {
        watchersSerial_ = watchers.serial;
        const int before = watchersCount_;
        watchersCount_ = watchers.count;
        if (watchers.count > 0 || before > 0) {   // the owner is told
            const std::string text = WatchersNotice(watchers.count, watchers.names);
            LOG_INFO("Main") << text;
            showNotice(text, nowUs);
        }
        lastStatusUs_ = 0;
    }
    // The list goes with the picture (the connection dropped), or with the right to watch
    if (choosingScreen_ && (!receiver_->isSecure() || receiver_->getState() != StreamReceiver::State::Streaming ||
                            !receiver_->screens().mayWatch)) {
        closeScreenList();
    }
}

void ReceiverApp::handleControlKey(int64_t nowUs) {
    if (!window_.TakeControlRequest()) return;
    // Only over a Mac's picture: on the list and the cards F9 means nothing
    if (!receiver_ || currentPhase() != AppPhase::Streaming) return;
    using Control = StreamReceiver::Control;
    const StreamReceiver::Rights rights = receiver_->rights();
    if (rights.known && !rights.control) {
        showNotice(ViewOnlyNotice(macName_), nowUs);
        return;
    }
    switch (controlState_) {
        case Control::Unknown:   // a Mac before S3 says nothing about it
            showNotice(ControlStateNotice(receiver_->controllingPc().empty() ? ControlNoticeKind::Already
                                                                              : ControlNoticeKind::OlderMac,
                                          {}, macName_), nowUs);
            return;
        case Control::Here:
            showNotice(ControlStateNotice(ControlNoticeKind::Already, {}, macName_), nowUs);
            return;
        case Control::Asking:
            showNotice(ControlStateNotice(ControlNoticeKind::Asking, controlOther_, macName_), nowUs);
            return;
        default:
            break;
    }
    // As D4's Enter: a key pressed just as control moved is not an answer to it
    if (nowUs - controlSinceUs_ < kTakeArmUs) {
        LOG_DEBUG("Input") << "F9 just as control moved: not counted";
        return;
    }
    if (receiver_->requestControl()) {
        askedForControl_ = true;
        LOG_INFO("Input") << "F9: asking " << (macName_.empty() ? std::string("the Mac") : macName_)
                          << " for its mouse and keyboard";
    }
}

void ReceiverApp::showNotice(const std::string& text, int64_t nowUs) {
    notice_ = WidenUtf8(text);
    noticeUntilUs_ = nowUs + 5'000'000;
    forceRender_ = true;
}

std::string ReceiverApp::endSession() {
    closeSecondScreen("the session ended");   // S6: no second screen without the first
    // The destructor's order: nothing may call into a part that is gone
    if (resolverCancel_) resolverCancel_->store(true);
    if (clipboard_) clipboard_->stop();
    window_.SetInputCapture(nullptr);
    std::string lastMessage;
    if (receiver_) {
        receiver_->disconnect();   // joins the network threads
        lastMessage = receiver_->takeUserMessage();
    }
    if (decoder_) decoder_->shutdown();
    clipboard_.reset();
    input_.reset();
    receiver_.reset();
    decoder_.reset();
    if (pairing_) pairing_->cancelPairAgain();   // the records stay: only a session's "pair again" ends
    resolverCancel_.reset();

    // Nothing of this stream may reach the next one
    {
        std::lock_guard<std::mutex> lock(inputMutex_);
        inputQueue_.clear();
    }
    {
        std::lock_guard<std::mutex> lock(streamInfoMutex_);
        pendingStreamRestart_ = false;
    }
    {
        std::lock_guard<std::mutex> lock(pointerMutex_);
        pendingShape_.reset();
        pendingPositionValid_ = false;
    }
    decoding_.clear();
    pendingDisplay_.clear();
    pictureFresh_ = false;
    consecutiveDecodeFailures_ = 0;
    keyframeGate_.reset();
    streamWidth_ = streamHeight_ = 0;
    videoColorKnown_ = false;
    renderer_->ClearVideoFrame();
    window_.SetVideoSize(0, 0);
    if (input_) input_->setVideoSize(0, 0);

    // The next Mac's pointer images are made afresh
    pointer_ = PointerModel();
    window_.SetClientCursor(nullptr, false);
    if (macCursor_) DestroyIcon(macCursor_);
    macCursor_ = nullptr;
    macCursorShapeId_ = 0;
    spriteShapeId_ = 0;
    spriteW_ = spriteH_ = 0;
    spriteShown_ = false;

    codeSent_ = false;
    elsewhereSerial_ = 0;   // the next receiver counts from the start (D4)
    controlAllowed_.store(true);   // D6: the next Mac says for itself
    watchingPc_.clear();           // S2: so does who controls it
    resumeInput_ = false;
    controlState_ = StreamReceiver::Control::Unknown;   // S3
    controlSerial_ = 0;                                  // the next receiver counts from the start
    controlOther_.clear();
    controlSinceUs_ = 0;
    askedForControl_ = false;
    choosingScreen_ = false;   // S4: input_ is gone; the next Mac sends its own list
    confirmingQuit_ = false;
    screenRows_.clear();
    screenRowIds_.clear();
    watchSerial_ = 0;
    lastWatch_ = StreamReceiver::Watch::Own;
    watchersSerial_ = 0;
    watchersCount_ = 0;
    clipboardAllowed_.store(true);
    elsewhereSinceUs_ = 0;
    macName_.clear();
    macTag_.clear();
    firstContactDeadlineUs_ = 0;
    macAddress_.clear();
    macPort_ = 0;
    macServiceName_.clear();
    macId_.clear();
    macVerified_ = false;
    secondRetryUs_ = 0;              // S6: the next Mac is asked afresh
    secondPauseUs_ = 5'000'000;
    secondDeclinedConnection_ = 0;
    lastStatusUs_ = 0;
    forceRender_ = true;
    return lastMessage;
}

void ReceiverApp::connectTo(const FoundMac& mac, const std::string& label) {
    const std::string address = mac.address;
    const std::string serviceName = mac.name;
    const std::string macId = mac.id;
    const uint16_t port = mac.port ? mac.port : exdp::TCP_PORT;   // announced since D2
    macAddress_ = address;
    macPort_ = port;
    macServiceName_ = serviceName;
    macId_ = macId;
    macVerified_ = false;
    macName_ = serviceName.empty() ? address : MacDisplayName(mac);
    // D8: two Macs with one name: the list's tag ("MacBook Air · 3f2a") everywhere
    if (!serviceName.empty() && label.size() > macName_.size() && label.compare(0, macName_.size(), macName_) == 0) {
        macTag_ = label.substr(macName_.size());
        macName_ = label;
    }
    LOG_INFO("Main") << "Connecting to " << macName_ << " at " << address << ":" << port;
    setNote("");   // a note about the last Mac does not apply to this one

    decoder_ = std::make_unique<H264Decoder>();
    receiver_ = std::make_unique<StreamReceiver>();
    if (isSecondScreen()) {   // S6: this PC's second monitor, beside its first
        receiver_->setMonitor(1);
        receiver_->setPlacement(secondSetup_->placement.side, secondSetup_->placement.offset);
    }

    // Stream (re)start: the UI thread rebuilds the decoder
    receiver_->setStreamInfoCallback([this](uint32_t w, uint32_t h, uint32_t fps) {
        {
            std::lock_guard<std::mutex> lock(streamInfoMutex_);
            pendingWidth_ = w;
            pendingHeight_ = h;
            pendingFps_ = fps;
            pendingStreamRestart_ = true;
        }
        LOGF_DEBUG("Net", "Stream info queued: %ux%u @ %u FPS", w, h, fps);
        SetEvent(wakeEvent_);
    });

    // Network thread: queue H.264 frames (decoding happens on the UI thread)
    receiver_->setFrameCallback([this](const uint8_t* data, size_t len, const FrameTimeline& timeline) {
        queueFrame(data, len, timeline);
    });

    // Decoder output (UI thread) goes straight to the renderer.
    // Hardware: GPU→GPU copy of the decoded surface.
    decoder_->setTextureCallback([this](ID3D11Texture2D* texture, UINT subresource,
                                        uint32_t w, uint32_t h, int64_t sampleTime) {
        FrameTimeline timeline = takeDecodingTimeline(sampleTime);
        timeline.decodeEndUs = PipelineClock::NowUs();
        if (renderer_->UpdateFrameTexture(texture, subresource, w, h)) onPictureDecoded(timeline);
    });
    // Software fallback: upload the NV12 planes from system memory
    decoder_->setRawNV12Callback([this](const uint8_t* yData, const uint8_t* uvData,
                                        int stride, uint32_t w, uint32_t h, int64_t sampleTime) {
        FrameTimeline timeline = takeDecodingTimeline(sampleTime);
        timeline.decodeEndUs = PipelineClock::NowUs();
        renderer_->UpdateFrameNV12(yData, uvData, stride, w, h);
        onPictureDecoded(timeline);
    });

    // Pointer drawn here (docs/SMOOTHNESS.md, step 1): only the newest shape
    // and position wait for the UI thread
    // Step 7: the Mac streams at up to 120 FPS if this screen shows that many
    screenHz_ = RefreshHzForWindow(window_.GetHandle());
    LOGF_INFO("Main", "Screen refresh rate: %u Hz%s", screenHz_,
              options_.maxFps > 0 ? (" (asking the Mac for at most " + std::to_string(options_.maxFps) +
                                     " FPS: --max-fps)").c_str() : "");
    receiver_->setReceiverCaps(wantedCaps(), reportedRefreshHz());
    reportScreenSize();   // SCREENS.md S2: the Mac makes this PC's screen at its size
    receiver_->enableRateFeedback(options_.adaptToDelay);
    if (options_.simulatedLinkKbps > 0) {
        LOGF_WARN("Net", "Simulating a %.0f kbps link with a %.0f ms queue (--simulate-link)",
                  options_.simulatedLinkKbps, options_.simulatedLinkQueueMs);
        receiver_->simulateLink(options_.simulatedLinkKbps, options_.simulatedLinkQueueMs);
    }
    if (options_.simulatedLossPercent > 0) {
        LOGF_WARN("Net", "Simulating %.1f%% packet loss in bursts of %d (--simulate-loss)",
                  options_.simulatedLossPercent, options_.simulatedLossBurst);
        receiver_->simulateLoss(options_.simulatedLossPercent, options_.simulatedLossBurst);
    }
    receiver_->setPointerCallbacks(
        [this](const uint8_t* data, size_t len) {
            auto shape = std::make_unique<PointerShape>();
            if (!ParsePointerShape(data, len, *shape)) {
                LOG_EVERY_MS(5000, LogLevel::Warning, "Input") << "Ignoring a malformed CURSOR_SHAPE";
                return;
            }
            {
                std::lock_guard<std::mutex> lock(pointerMutex_);
                pendingShape_ = std::move(shape);
            }
            SetEvent(wakeEvent_);
        },
        [this](const uint8_t* data, size_t len) {
            PointerPosition position;
            if (!ParsePointerPosition(data, len, position)) return;
            {
                std::lock_guard<std::mutex> lock(pointerMutex_);
                pendingPosition_ = position;
                pendingPositionValid_ = true;
            }
            SetEvent(wakeEvent_);
        });

    receiver_->setPairingManager(sessionPairing());   // S6: the second screen uses the first one's
    receiver_->setTargetMac(macId, serviceName);   // D3: which device ID HELLO carries
    // The Mac may get a new address (DHCP, other network): the network thread
    // looks for this Mac by its ID (D2), or a 0.1.0 Mac by its service name.
    // With an address on the command line there is neither, and any other Mac
    // would be the wrong one.
    // D7: the addresses it was found or remembered at, besides what discovery finds later
    const std::vector<std::string> hosts = mac.addresses.empty() ? std::vector<std::string>{ address } : mac.addresses;
    if (!serviceName.empty() || !macId.empty()) {
        resolverCancel_ = std::make_shared<std::atomic<bool>>(false);
        std::shared_ptr<std::atomic<bool>> cancelled = resolverCancel_;
        receiver_->setHostResolver([macId, serviceName, cancelled, hosts] {
            std::vector<std::string> found =
                FindMacAddresses(macId, serviceName, 5000, [cancelled] { return !cancelled->load(); });
            for (const std::string& known : hosts) {   // what worked before stays worth a try
                if (std::find(found.begin(), found.end(), known) == found.end()) found.push_back(known);
            }
            return found;
        });
    }
    receiver_->setReceiverName(settings_.pcName);   // "" = the computer's name
    if (!receiver_->connect(hosts, port)) LOG_ERROR("Net") << "Failed to start connecting to " << address;

    input_ = std::make_unique<InputCapture>();
    input_->setSendCallback([this](const exdp::InputEventPayload& evt) {
        if (receiver_) receiver_->sendInputEvent(evt);
    });
    refreshInputCapture();

    if (!isSecondScreen()) {   // S6: one PC, one clipboard: the first screen's connection carries it
        clipboard_ = std::make_unique<ClipboardSync>();
        receiver_->setClipboardCallback([this](const std::string& text) {   // Mac → Windows
            if (clipboard_) clipboard_->receiveRemoteClipboard(text);
        });
        clipboard_->setClipboardCallback([this](const std::string& text) {  // Windows → Mac
            if (receiver_ && clipboardAllowed_.load()) receiver_->sendClipboardData(text);   // D6
        });
        clipboard_->start(GetModuleHandle(nullptr));
    }
    forceRender_ = true;
}

// ── Video pipeline ──────────────────────────────────────────────────────────

void ReceiverApp::queueFrame(const uint8_t* data, size_t len, const FrameTimeline& timeline) {
    {
        std::lock_guard<std::mutex> lock(inputMutex_);
        if (inputQueue_.size() >= kMaxInputQueue) {
            // Fresh frames matter more than old ones: drop up to the newest keyframe
            int lastKey = -1;
            for (int i = static_cast<int>(inputQueue_.size()) - 1; i >= 0; i--) {
                if (inputQueue_[static_cast<size_t>(i)].timeline.keyframe) { lastKey = i; break; }
            }
            if (lastKey > 0) {
                inputQueue_.erase(inputQueue_.begin(), inputQueue_.begin() + lastKey);
                inputDropped_ += static_cast<uint64_t>(lastKey);
            } else if (inputQueue_.size() >= kMaxInputQueue * 2) {
                inputDropped_ += inputQueue_.size() - kMaxInputQueue;
                inputQueue_.erase(inputQueue_.begin(), inputQueue_.end() - kMaxInputQueue);
            }
        }
        inputQueue_.push_back({ std::vector<uint8_t>(data, data + len), timeline });
    }
    SetEvent(wakeEvent_);
}

FrameTimeline ReceiverApp::takeDecodingTimeline(int64_t sampleTime) {
    // Exact match; older inputs that produced no picture are discarded
    for (size_t i = 0; i < decoding_.size(); i++) {
        if (decoding_[i].first == sampleTime) {
            FrameTimeline t = decoding_[i].second;
            decoding_.erase(decoding_.begin(), decoding_.begin() + static_cast<std::ptrdiff_t>(i) + 1);
            return t;
        }
    }
    // Time not passed through: no B-frames, so pictures come out in input order
    if (decoding_.empty()) return FrameTimeline{};
    FrameTimeline t = decoding_.front().second;
    decoding_.pop_front();
    return t;
}

void ReceiverApp::onPictureDecoded(const FrameTimeline& timeline) {
    if (pictureFresh_) picturesOverwritten_++;   // latest picture wins
    pictureTimeline_ = timeline;
    pictureFresh_ = true;
}

void ReceiverApp::restartDecoder(uint32_t width, uint32_t height) {
    // On the renderer's current device: hardware decoding when the GPU allows
    // it. The decoder can only start from a keyframe: the gate holds the
    // other frames and asks the Mac for one (decodePending).
    decoder_->shutdown();
    decoding_.clear();
    pictureFresh_ = false;
    decoder_->setD3D11Device(renderer_->GetVideoDevice());
    decoder_->initialize(width, height);
    keyframeGate_.reset();
}

void ReceiverApp::decodePending() {
    if (!decoder_) return;
    std::deque<InputFrame> frames;
    {
        std::lock_guard<std::mutex> lock(inputMutex_);
        frames.swap(inputQueue_);   // don't hold the lock while decoding
    }
    const int64_t nowUs = PipelineClock::NowUs();
    for (auto& frame : frames) {
        // A frame after a missing one waits for the keyframe (KeyframeGate.h)
        if (!keyframeGate_.admit(frame.timeline.frameSequence, frame.timeline.hasSenderTiming,
                                 frame.timeline.keyframe, nowUs)) {
            continue;
        }
        // A keyframe's SPS says how its colours map to RGB (VideoColor.h)
        VideoColor color;
        if (frame.timeline.keyframe && FindSpsColor(frame.data.data(), frame.data.size(), color) &&
            (!videoColorKnown_ || color != videoColor_)) {
            videoColor_ = color;
            videoColorKnown_ = true;
            renderer_->SetVideoColor(color, streamHeight_);
            LOG_INFO("Decoder") << "Video colours: " << VideoColorName(color, streamHeight_);
        }
        const int64_t sampleTime = nextSampleTime_;
        nextSampleTime_ += kSampleTimeStep;
        frame.timeline.decodeStartUs = PipelineClock::NowUs();
        decoding_.emplace_back(sampleTime, frame.timeline);

        if (decoder_->decode(frame.data.data(), frame.data.size(), sampleTime)) {
            metrics_.onFrameDecoded();
            consecutiveDecodeFailures_ = 0;
        } else if (++consecutiveDecodeFailures_ >= 30) {
            // Phase 15: a decoder that keeps failing is rebuilt
            LOGF_WARN("Decoder", "%d consecutive failures — reinitializing decoder", consecutiveDecodeFailures_);
            consecutiveDecodeFailures_ = 0;
            restartDecoder(streamWidth_ ? streamWidth_ : 1920, streamHeight_ ? streamHeight_ : 1080);
            break;
        }
    }
    // Pictures the decoder finished after the last input
    if (!decoding_.empty()) decoder_->drainOutput();

    // The Mac sends keyframes only when asked: at once, then every 250 ms
    // until one arrives
    if (receiver_ && receiver_->getState() == StreamReceiver::State::Streaming &&
        keyframeGate_.shouldRequestKeyframe(nowUs)) {
        LOG_DEBUG("Decoder") << "Asking the Mac for a keyframe";
        receiver_->requestKeyframe();
    }

    // Inputs that never produced a picture (e.g. before the first keyframe)
    // must not keep the loop polling
    const int64_t staleUs = PipelineClock::NowUs() - 500'000;
    while (!decoding_.empty() && decoding_.front().second.decodeStartUs < staleUs) decoding_.pop_front();
}

void ReceiverApp::finishFrame(const FrameTimeline& t) {
    StageTimes stages = metrics_.onFrameDisplayed(t, receiver_ ? receiver_->clockEstimate() : ClockSync::Estimate{});
    if (options_.benchSeconds > 0 && !bench_.active() && bench_.basePath().empty()) {
        std::string base = BenchmarkBasePath();
        if (bench_.start(base, options_.benchSeconds, PipelineClock::NowUs())) {
            LOGF_INFO("Bench", "Recording %d s to %s-*.csv", options_.benchSeconds, base.c_str());
            bench_.addNote(decoder_ && decoder_->isHardwareAccelerated()
                ? "Decoder: hardware (D3D11 video engine)" : "Decoder: software (CPU)");
            bench_.addNote(std::string("Renderer: ") + RendererModeName(renderer_->GetMode()) +
                           (sizeof(void*) == 8 ? ", 64-bit build" : ", 32-bit build"));
            // Step 5: what the Network stage and the drops depend on
            char simulated[128] = "";
            if (options_.simulatedLossPercent > 0) {
                snprintf(simulated, sizeof(simulated), ", SIMULATED LOSS %.1f%% (bursts of %d)",
                         options_.simulatedLossPercent, options_.simulatedLossBurst);
            }
            if (options_.simulatedLinkKbps > 0) {
                const size_t used = strlen(simulated);
                snprintf(simulated + used, sizeof(simulated) - used, ", SIMULATED LINK %.0f kbps",
                         options_.simulatedLinkKbps);
            }
            bench_.addNote(std::string("Loss repair: parity ") + (options_.parity ? "on" : "off") +
                           ", pacing " + (options_.pacing ? "on" : "off") + "; bitrate follows " +
                           (options_.adaptToDelay ? "the delay" : "loss/RTT tiers") + simulated);
            // Step 3: what the Display stage depends on
            bench_.addNote("Window: " + std::to_string(window_.GetWidth()) + "x" +
                           std::to_string(window_.GetHeight()) + (window_.IsFullscreen() ? " full screen" : " windowed") +
                           " at " + std::to_string(MulDiv(100, static_cast<int>(window_.GetDpi()), 96)) +
                           "% scale; present " + (renderer_->PresentsImmediately() ? "at once (tearing allowed)"
                                                                                   : "on the refresh") +
                           "; screen " + std::to_string(screenHz_) + " Hz" +
                           (options_.maxFps > 0 ? ", at most " + std::to_string(options_.maxFps) + " FPS asked for"
                                                : std::string()));
        } else {
            LOGF_ERROR("Bench", "Cannot create %s-*.csv — benchmark disabled", base.c_str());
            options_.benchSeconds = 0;
        }
    }
    bench_.recordFrame(t, stages);
}

// ── Main loop ───────────────────────────────────────────────────────────────

void ReceiverApp::run() {
    ComScope com;
    begin();
    while (window_.ProcessMessages()) {   // S6: the second screen's window's messages too
        if (!step()) break;               // the benchmark is done
        sleepUntilNeeded(PipelineClock::NowUs());
    }
    finish();
}

void ReceiverApp::begin() {
    startTime_ = std::chrono::high_resolution_clock::now();
    lastTickUs_ = lastConsoleUs_ = phaseSinceUs_ = PipelineClock::NowUs();
    lastShowStats_ = window_.ShowStats();

    if (isSecondScreen()) {   // S6: straight to the first screen's Mac
        LOG_INFO("Main") << "Second screen: connecting to " << secondSetup_->macName << " as this PC's second monitor";
        connectTo(secondSetup_->mac);
        macName_ = secondSetup_->macName;
        return;
    }
    settings_ = LoadSettings(ReceiverSettingsPath());
    pairing_ = std::make_unique<PairingManager>();
    pairing_->initialize(settings_.lastMacName);   // D3: a 0.1.0 pairing belongs to the Mac used last
    rememberedMac_ = LastUsedMac(settings_.lastMacName, settings_.lastMacId);   // first in the list, also after F6
    LOG_INFO("Main") << "Macs see this PC as '" << (settings_.pcName.empty() ? DefaultReceiverName() : settings_.pcName)
                     << "' (F7 changes it)";
    if (settings_.secondScreen) LOG_INFO("Main") << "Second screen on (F10): it opens on another monitor once a Mac shows this PC's screen";
    if (options_.testPattern) {
        LOG_INFO("Main") << "Test pattern mode (no network)";
    } else if (!options_.macAddress.empty()) {
        FoundMac given;
        given.address = options_.macAddress;
        given.port = options_.macPort;
        connectTo(given);
    } else {
        startChoosing(true);
    }
    if (options_.benchSeconds > 0) {
        LOG_INFO("Bench") << "Benchmark: " << options_.benchSeconds << " s, starts with the first video frame";
    }
}

bool ReceiverApp::step() {
    if (window_.WasResized()) {
        renderer_->Resize(window_.GetWidth(), window_.GetHeight());
        window_.ClearResizedFlag();
        forceRender_ = true;
    }
    handleRendererLoss();

    // Phase 15: laptop woke up — the old TCP connection is dead, don't
    // wait for the 15 s timeout
    if (window_.TakeResumeEvent() && receiver_) {
        LOG_INFO("Power") << "Resumed from sleep — reconnecting now";
        receiver_->forceReconnect();
    }

    handleStreamRestart();
    handleQuitQuestion();   // Esc
    updateFinding();
    handleRenameRequest();
    handlePairingPrompt();
    handlePasswordPrompt();
    checkVerifiedMac();
    if (receiver_) {
        std::string message = receiver_->takeUserMessage();
        if (!message.empty()) setNote(message);
    }
    checkSessionEnded();
    checkFirstContact(PipelineClock::NowUs());   // D8
    updateGoodbye(PipelineClock::NowUs());   // D6
    updateRights(PipelineClock::NowUs());
    handleControlKey(PipelineClock::NowUs());   // S3: F9
    updateWatch(PipelineClock::NowUs());        // S4: what this PC shows, who watches its screen
    if (clipboard_) clipboard_->poll();
    if (input_) input_->flushPendingMove();
    decodePending();

    int64_t nowUs = PipelineClock::NowUs();
    updateOverlay(nowUs);
    updateStatus(nowUs);
    updatePointer();
    updateDisplayPath();
    renderIfNeeded(nowUs);
    trackScanout(nowUs);
    tickOncePerSecond(nowUs);
    if (!isSecondScreen()) updateSecondScreen(nowUs);   // S6: and its turn of the loop

    if (bench_.due(nowUs)) {
        std::printf("\n%s\n", bench_.finish(nowUs).c_str());
        LOGF_INFO("Bench", "Files: %s-frames.csv, %s-seconds.csv, %s-summary.txt",
                  bench_.basePath().c_str(), bench_.basePath().c_str(), bench_.basePath().c_str());
        if (!frameStatsSeen_) LOG_INFO("Bench") << "No DXGI scan-out times — Total is measured to Present()";
        return false;   // benchmark complete: exit
    }
    return true;
}

void ReceiverApp::finish() {
    closeSecondScreen("the receiver ends");   // S6
    if (bench_.active()) {   // Esc before the benchmark finished: keep what we have
        LOG_WARN("Bench") << "Stopped early";
        std::printf("\n%s\n", bench_.finish(PipelineClock::NowUs()).c_str());
    }
}

void ReceiverApp::handleRendererLoss() {
    // Phase 15: GPU removed/reset (driver update, TDR, hybrid GPU switch) or a
    // failed resize — rebuild the renderer instead of crashing
    if (!renderer_->IsDeviceLost()) return;
    LOG_WARN("Renderer") << "Recreating renderer…";
    renderer_.reset();   // release the old swap chain first
    for (int attempt = 1; !renderer_; attempt++) {
        try {
            renderer_ = CreateRenderer(window_, options_.gpu, options_.renderer, rendererDegraded_);
        } catch (const std::exception& e) {
            if (attempt >= 10) throw;
            LOG_WARN("Renderer") << "Recreate failed, retrying: " << e.what();
            Sleep(500);
        }
    }
    LOG_INFO("Renderer") << "Recovered on " << WideToUtf8(renderer_->GetAdapterName());
    // The new swap chain numbers its presents from scratch
    for (const auto& p : pendingDisplay_) finishFrame(p.timeline);
    pendingDisplay_.clear();
    // A hardware decoder is bound to the old device, and so was the pointer image
    if (decoder_ && streamWidth_) restartDecoder(streamWidth_, streamHeight_);
    renderer_->SetVideoColor(videoColor_, streamHeight_);
    spriteShapeId_ = 0;
    spriteW_ = spriteH_ = 0;
    forceRender_ = true;
}

void ReceiverApp::handleStreamRestart() {
    if (!decoder_) return;
    uint32_t w, h, fps;
    {
        std::lock_guard<std::mutex> lock(streamInfoMutex_);
        if (!pendingStreamRestart_) return;
        pendingStreamRestart_ = false;
        w = pendingWidth_;
        h = pendingHeight_;
        fps = pendingFps_;
    }
    LOGF_INFO("Main", "Stream %ux%u @ %u FPS — (re)initializing decoder", w, h, fps);
    {
        std::lock_guard<std::mutex> lock(inputMutex_);
        inputQueue_.clear();   // frames of the previous stream
    }
    pendingDisplay_.clear();
    streamWidth_ = w;
    streamHeight_ = h;
    restartDecoder(w, h);
    renderer_->SetVideoColor(videoColor_, h);   // "unspecified" depends on the height
    if (h > 0) {
        window_.SetVideoSize(w, h);        // R12: drawn 1:1 when it fits, clicks mapped the same way
        if (input_) input_->setVideoSize(w, h);
    }
    forceRender_ = true;
}

void ReceiverApp::handlePairingPrompt() {
    // Phase 14/18: the code is typed in a dialog above the display window.
    // Modal, but nothing streams before pairing completes.
    if (!receiver_) return;
    uint32_t request = 0;
    if (!receiver_->takeCodeRequest(request)) return;
    if (isSecondScreen()) {   // S6: only the first screen pairs; it closes this one
        LOG_WARN("Pairing") << "The Mac asked the second screen for a pairing code: it closes";
        secondNeedsCode_ = true;
        return;
    }

    codeSent_ = false;
    updateStatus(PipelineClock::NowUs());   // show "Pair with …" behind the dialog
    int64_t nowUs = PipelineClock::NowUs();
    forceRender_ = true;
    renderIfNeeded(nowUs);

    // The name the Mac gave in this handshake (D2): if someone changed it on
    // the way, the codes on the two screens differ and pairing fails
    const exdp::MacIdentity claimed = receiver_->macIdentity();
    const std::string claimedName = exdp::SanitizeName(claimed.name);
    std::string code;
    bool entered = PromptForPIN(window_.GetHandle(), claimedName.empty() ? macName_ : claimedName, code,
        [this, request] { return receiver_->isCodeRequestCurrent(request); });
    if (!entered) {
        if (receiver_->isCodeRequestCurrent(request)) {
            LOG_WARN("Pairing") << "Pairing cancelled";
            const std::string mac = macName_;
            endSession();
            startChoosing(false);   // DEVICES.md D1: no dead end
            setNote("Pairing with " + mac + " was cancelled.");
        }
        return;
    }
    switch (receiver_->submitVerificationCode(request, code)) {
        case StreamReceiver::CodeResult::Sent:
            codeSent_ = true;
            setNote("");
            break;
        case StreamReceiver::CodeResult::Mismatch:
            setNote("That code does not match the Mac's. Check the digits — a new code is on its way.");
            break;
        case StreamReceiver::CodeResult::Expired:
            break;
    }
    forceRender_ = true;
}

void ReceiverApp::handlePasswordPrompt() {
    // The Mac asks a new PC for its password, as a Wi-Fi network does
    if (!receiver_ || isSecondScreen()) return;   // S6: only the first screen pairs (secondScreenFailed)
    using Ask = StreamReceiver::PasswordAsk;
    const Ask ask = receiver_->passwordAsked();
    if (ask == Ask::None) return;
    updateStatus(PipelineClock::NowUs());   // the card behind the dialog
    int64_t nowUs = PipelineClock::NowUs();
    forceRender_ = true;
    renderIfNeeded(nowUs);

    const std::string claimed = exdp::SanitizeName(receiver_->macIdentity().name);
    const std::string mac = claimed.empty() ? macName_ : claimed;
    std::string text;
    const bool entered = PromptForPassword(window_.GetHandle(), mac,
        ask == Ask::Wrong ? "That is not this Mac's password. Try again: capital letters count."
        : ask == Ask::TooMany ? "Too many wrong passwords. The Mac takes none for a minute or more: wait, then try again."
                              : std::string(),
        text, [this] { return receiver_->passwordAsked() != Ask::None; });
    if (!entered) {
        if (receiver_->passwordAsked() == Ask::None) return;   // the session ended meanwhile
        LOG_INFO("Pairing") << "No password given: back to the list";
        endSession();
        startChoosing(false);
        return;
    }
    if (text.empty()) return;   // asked again
    receiver_->submitPassword(text);
    SecureZeroMemory(&text[0], text.size());
    forceRender_ = true;
}

void ReceiverApp::setNote(const std::string& note) {
    if (note_ != note) {
        note_ = note;
        lastStatusUs_ = 0;
        forceRender_ = true;
    }
}

AppPhase ReceiverApp::currentPhase() const {
    if (confirmingQuit_) return AppPhase::ConfirmQuit;   // Esc: over whatever is shown
    if (!receiver_) {
        if (goodbye_) return AppPhase::ForgettingMac;   // D6
        if (chooser_ && forgetPending_) return AppPhase::ConfirmForget;
        if (chooser_ && showingPairedMacs_) return AppPhase::PairedMacs;
        if (chooser_ && !chooser_->rows().empty() && !chooser_->settling()) return AppPhase::Choosing;
        return AppPhase::Searching;
    }
    StreamReceiver::PairAgainRequest question;
    if (receiver_->pairAgainPending(question)) return AppPhase::PairAgain;
    if (receiver_->removedByMac()) return AppPhase::RemovedByMac;      // D6: waits for Enter
    if (receiver_->accessRefused()) return AppPhase::AccessRefused;
    if (receiver_->pairingClosed()) return AppPhase::PairingClosed;   // D5: waits for Enter
    if (receiver_->passwordAsked() != StreamReceiver::PasswordAsk::None) return AppPhase::Password;
    switch (receiver_->getState()) {
        case StreamReceiver::State::Connecting:
        case StreamReceiver::State::Reconnecting:
            return AppPhase::Connecting;
        case StreamReceiver::State::Disconnected:
        case StreamReceiver::State::Error:
            return AppPhase::Disconnected;
        default:
            break;
    }
    if (!receiver_->isSecure()) {
        if (codeSent_) return AppPhase::WaitingForApproval;
        return receiver_->isAwaitingCode() ? AppPhase::Pairing : AppPhase::Securing;
    }
    if (choosingScreen_) return AppPhase::ChoosingScreen;   // S4: F6's list of screens, over the picture
    // D4: connected, while another PC shows the display (the Mac said so)
    if (receiver_->accessWaiting()) return AppPhase::AwaitingAccess;   // D6: the Mac's user is asked
    if (receiver_->displayElsewhere().where != StreamReceiver::DisplayWhere::Here) return AppPhase::DisplayElsewhere;
    if (receiver_->getState() == StreamReceiver::State::Streaming && renderer_->HasVideoFrame()) {
        return AppPhase::Streaming;
    }
    return AppPhase::WaitingForPicture;
}

void ReceiverApp::updateStatus(int64_t nowUs) {
    if (options_.testPattern) {
        showStatus_ = false;
        return;
    }
    AppPhase phase = currentPhase();
    elsewhereArmed(nowUs);   // D4: a new state or name redraws the card at once
    if (phase != lastPhase_) {
        // A new phase: reset its clock; old notes don't apply to a working stream
        if (phase == AppPhase::Streaming || phase == AppPhase::WaitingForPicture ||
            phase == AppPhase::DisplayElsewhere) {
            note_.clear();
        }
        if (phase != AppPhase::WaitingForApproval) codeSent_ = false;   // approved, or the connection dropped
        // D6: the picture appears on a view-only PC: say so once (not each time F6's list closes)
        if (phase == AppPhase::Streaming && !controlAllowed_.load() && lastPhase_ != AppPhase::ChoosingScreen &&
            lastPhase_ != AppPhase::ConfirmQuit) {
            showNotice(watchingNotice(), nowUs);
        }
        lastPhase_ = phase;
        phaseSinceUs_ = nowUs;
        lastStatusUs_ = 0;
        forceRender_ = true;
        LOG_DEBUG("Main") << "Phase " << static_cast<int>(phase);
    }
    showStatus_ = phase != AppPhase::Streaming;
    // D4: the picture went to another PC. No old frame (one still on its way
    // included) may show when the display comes back, before the new one.
    if (phase == AppPhase::DisplayElsewhere && renderer_->HasVideoFrame()) {
        renderer_->ClearVideoFrame();
        forceRender_ = true;
    }
    // The list follows every key, click and Mac at once; the other texts
    // change by the second
    const bool live = phase == AppPhase::Choosing || phase == AppPhase::ChoosingScreen ||
                      phase == AppPhase::ConfirmQuit;
    if (!showStatus_ || (!live && nowUs - lastStatusUs_ < 1'000'000)) return;

    StatusInputs in;
    in.phase = phase;
    in.macName = macName_;
    in.address = macAddress_;
    in.secondsInPhase = (nowUs - phaseSinceUs_) / 1e6;
    in.note = note_;
    if (chooser_) {
        in.rows = chooser_->rows();
        in.highlighted = chooser_->highlighted();
        in.firstVisible = chooser_->firstVisible();
        in.visibleRows = MacChooser::kVisibleRows;
        in.countdownLeft = chooser_->countdownLeft(nowUs / 1e6);
    }
    if (phase == AppPhase::ChoosingScreen) {   // S4: as the Mac says it now
        buildScreenRows();
        in.screenRows = screenRows_;
        in.screenHighlighted = screenHighlight_;
        in.controlsMac = controlAllowed_.load();
    }
    if (phase == AppPhase::ConfirmForget) in.macName = MacDisplayName(forgetMac_);
    if (phase == AppPhase::ForgettingMac) in.macName = MacDisplayName(goodbyeMac_);   // D6
    // D7: after 10 s without a Mac, what this PC can check (every 15 s)
    if (phase == AppPhase::Searching && nowUs - phaseSinceUs_ >= 10'000'000 &&
        (!network_.checked || nowUs - lastNetworkCheckUs_ >= 15'000'000)) {
        const NetworkFacts before = network_;
        network_ = CheckNetwork();
        network_.tailscale = finder_ ? finder_->tailscale() : NetworkFacts::Tailscale::Unknown;   // 1.1: another network
        lastNetworkCheckUs_ = nowUs;
        if (!before.checked || before.connected != network_.connected || before.publicNetwork != network_.publicNetwork ||
            before.firewall != network_.firewall) {
            LOG_INFO("Discovery") << "No Mac found yet: " << (!network_.connected ? "no network"
                : network_.publicNetwork ? "a Public network ('" + network_.networkName + "')" : "network not Public")
                << ", firewall for this app: "
                << (network_.firewall == NetworkFacts::Firewall::Allowed ? "allowed"
                    : network_.firewall == NetworkFacts::Firewall::Blocked ? "blocked"
                    : network_.firewall == NetworkFacts::Firewall::NoRule ? "no rule" : "unknown");
        }
    }
    in.network = network_;
    if (phase == AppPhase::PairedMacs) {
        in.pairedRows = pairedMacRows();
        if (pairedHighlight_ >= static_cast<int>(in.pairedRows.size())) {
            pairedHighlight_ = (std::max)(0, static_cast<int>(in.pairedRows.size()) - 1);
        }
        in.pairedHighlighted = pairedHighlight_;
    }
    StreamReceiver::PairAgainRequest question;
    if (phase == AppPhase::PairAgain && receiver_ && receiver_->pairAgainPending(question)) {
        in.pairAgainWhy = question.reason == StreamReceiver::PairAgainReason::NoKeyHere ? PairAgainWhy::NoKeyHere
                        : question.reason == StreamReceiver::PairAgainReason::KeyRefused ? PairAgainWhy::KeyRefused
                                                                                         : PairAgainWhy::MacForgotUs;
        if (!question.macName.empty()) in.macName = question.macName;
    }
    in.secondScreen = isSecondScreen() || (phase == AppPhase::ConfirmQuit && secondApp_ != nullptr);   // S6
    in.macBusy = receiver_ && receiver_->macBusy();   // D4: shown while connecting again
    in.stoppedByMac = receiver_ && receiver_->stoppedByMac();   // S5
    if (phase == AppPhase::DisplayElsewhere && receiver_) {
        const StreamReceiver::DisplayElsewhere where = receiver_->displayElsewhere();
        in.elsewhere = where.where == StreamReceiver::DisplayWhere::MovedTo ? ElsewhereWhy::MovedTo
                     : where.where == StreamReceiver::DisplayWhere::Free    ? ElsewhereWhy::Free
                     : where.where == StreamReceiver::DisplayWhere::Asking  ? ElsewhereWhy::Asking
                     : where.where == StreamReceiver::DisplayWhere::Kept    ? ElsewhereWhy::Kept
                     : where.where == StreamReceiver::DisplayWhere::Reconnecting ? ElsewhereWhy::Reconnecting   // D8
                     : where.where == StreamReceiver::DisplayWhere::Full    ? ElsewhereWhy::Full           // S2
                                                                            : ElsewhereWhy::InUse;
        in.otherPc = where.otherPc;
        in.pcName = settings_.pcName.empty() ? DefaultReceiverName() : settings_.pcName;
    }
    if (renderer_->GetMode() != RendererMode::Full) {
        in.rendererNote = std::string("Graphics: ") + RendererModeName(renderer_->GetMode()) +
                          " mode (the GPU refused the full mode — see receiver.log).";
    }
    StatusStrings s = BuildStatus(in);
    StatusCard card{ WidenUtf8(s.title), WidenUtf8(s.body), WidenUtf8(s.footer), {} };
    for (const StatusRowText& row : s.rows) {
        StatusRow drawn;
        drawn.key = WidenUtf8(row.key);
        drawn.label = WidenUtf8(row.label);
        drawn.detail = WidenUtf8(row.detail);
        drawn.below = WidenUtf8(row.below);
        drawn.icon = row.icon == StatusRowText::Icon::Screen ? wchar_t(0xE7F4)
                   : row.icon == StatusRowText::Icon::Globe  ? wchar_t(0xE774) : wchar_t(0);
        drawn.locked = row.locked;
        drawn.highlighted = row.highlighted;
        card.rows.push_back(drawn);
    }
    statusFirstRow_ = s.firstRow;
    if (card != status_) {
        status_ = std::move(card);
        forceRender_ = true;
    }
    lastStatusUs_ = nowUs;
}

uint32_t ReceiverApp::wantedCaps() const {
    uint32_t caps = 0;
    if (localPointerWanted_ && renderer_->CanDrawPointer()) caps |= exdp::CAP_LOCAL_CURSOR;
    if (options_.parity) caps |= exdp::CAP_PARITY;     // docs/SMOOTHNESS.md, step 5
    if (options_.pacing) caps |= exdp::CAP_PACING;
    return caps;
}

void ReceiverApp::updateDisplayPath() {
    // F5: compare presenting on the next refresh with presenting at once
    if (window_.TakePresentToggle()) {
        presentImmediately_ = !presentImmediately_;
        if (presentImmediately_ && !renderer_->CanPresentImmediately()) {
            LOG_WARN("Renderer") << "Presenting at once is not available here (needs Windows 10 1607+ and "
                                    "driver support): presenting on the refresh (F5)";
        } else {
            LOG_INFO("Renderer") << "Present " << (presentImmediately_ ? "at once (may tear)" : "on the next refresh")
                                 << " (F5)";
        }
        lastOverlayUs_ = 0;   // the overlay names the mode
    }
    renderer_->SetPresentImmediately(presentImmediately_);
    // Step 7: on another monitor, or in another display mode, the refresh rate
    // may differ: the Mac is told (RECEIVER_CAPS, from updatePointer)
    if (window_.TakeScreenChange()) {
        const uint32_t hz = RefreshHzForWindow(window_.GetHandle());
        if (hz != screenHz_) {
            LOGF_INFO("Main", "Screen refresh rate now %u Hz (was %u)", hz, screenHz_);
            screenHz_ = hz;
            lastOverlayUs_ = 0;   // the overlay names it
        }
        reportScreenSize();   // S2: another monitor, another size
    }
    // Real pixels (per-monitor DPI): the status card and overlay scale themselves
    if (renderer_->SetUiScale(static_cast<float>(window_.GetDpi()) / 96.0f)) {
        forceRender_ = true;
        reportScreenSize();   // S2: another scale
    }
}

void ReceiverApp::reportScreenSize() {
    if (!receiver_) return;
    const ScreenSize size = ScreenSizeForWindow(window_.GetHandle());
    receiver_->setScreenSize(size.pixelsWide, size.pixelsHigh, size.scalePercent);
}

void ReceiverApp::updatePointer() {
    window_.FollowPointerUnderTaskbar();   // the Mac's Dock: the pointer under a taskbar left over the picture
    // F4: compare the pointer drawn here with the pointer in the video
    if (window_.TakePointerToggle()) {
        localPointerWanted_ = !localPointerWanted_;
        LOG_INFO("Input") << "Pointer " << (localPointerWanted_ ? "drawn on this PC" : "in the video") << " (F4)";
        lastOverlayUs_ = 0;   // the overlay names the mode
    }

    // What the Mac sent since the last loop (only the newest counts)
    {
        std::lock_guard<std::mutex> lock(pointerMutex_);
        if (pendingShape_) {
            pointer_.onShape(std::move(*pendingShape_));
            pendingShape_.reset();
        }
        if (pendingPositionValid_) {
            pointer_.onMacPosition(pendingPosition_);
            pendingPositionValid_ = false;
        }
    }

    // Drawn here only if this renderer can; otherwise the Mac keeps it in the video
    const bool local = localPointerWanted_ && renderer_->CanDrawPointer();
    if (receiver_) receiver_->setReceiverCaps(wantedCaps(), reportedRefreshHz());
    pointer_.setLocalPointer(local);
    pointer_.setForwarding(input_ && input_->isEnabled());

    const int w = window_.GetWidth(), h = window_.GetHeight();
    int mx = 0, my = 0;
    if (window_.TakeMouseMove(mx, my)) {
        float u = 0, v = 0;
        WindowToVideo(mx, my, w, h, window_.GetVideoWidth(), window_.GetVideoHeight(), u, v);
        pointer_.onLocalMove(u, v);
    }

    // Before the picture (status card, pairing): Windows' normal arrow
    const bool streaming = !showStatus_ && renderer_->HasVideoFrame();
    const PointerView view = streaming ? pointer_.view() : PointerView::System;
    const PointerShape* shape = pointer_.shape();

    // Windows' own pointer, wearing the Mac's image
    HCURSOR retired = nullptr;
    if (view == PointerView::MacShape && shape) {
        const PointerPlacement place = PlacePointer(*shape, 0, 0, w, h, streamWidth_, streamHeight_);
        if (!macCursor_ || macCursorShapeId_ != shape->id || macCursorW_ != place.width ||
            macCursorH_ != place.height) {
            std::vector<uint8_t> pixels = ResampleBgra(shape->bgra, shape->width, shape->height,
                                                       place.width, place.height);
            UnpremultiplyBgra(pixels);
            HCURSOR cursor = pixels.empty() ? nullptr
                : CreatePointerCursor(pixels.data(), place.width, place.height, place.hotspotX, place.hotspotY);
            if (cursor) {
                retired = macCursor_;
                macCursor_ = cursor;
                macCursorShapeId_ = shape->id;
                macCursorW_ = place.width;
                macCursorH_ = place.height;
            } else {
                LOG_EVERY_MS(5000, LogLevel::Warning, "Input") << "Could not make a Windows pointer from the Mac's image";
            }
        }
    }
    window_.SetClientCursor(view == PointerView::MacShape ? macCursor_ : nullptr, view == PointerView::Hidden);
    if (retired) DestroyIcon(retired);   // replaced above: no longer set

    // The pointer we draw: where the Mac says it is
    if (streaming && shape && pointer_.drawPointer()) {
        const PointerPosition mac = pointer_.macPosition();
        const PointerPlacement place = PlacePointer(*shape, mac.x, mac.y, w, h, streamWidth_, streamHeight_);
        if (spriteShapeId_ != shape->id || spriteW_ != place.width || spriteH_ != place.height) {
            std::vector<uint8_t> pixels = ResampleBgra(shape->bgra, shape->width, shape->height,
                                                       place.width, place.height);
            renderer_->SetPointerImage(pixels.empty() ? nullptr : pixels.data(), place.width, place.height);
            spriteShapeId_ = shape->id;
            spriteW_ = place.width;
            spriteH_ = place.height;
            forceRender_ = true;
        }
        const PointerSprite next{ place.x, place.y, place.width, place.height };
        if (!spriteShown_ || next != sprite_) {
            sprite_ = next;
            spriteShown_ = true;
            forceRender_ = true;
        }
    } else if (spriteShown_) {
        spriteShown_ = false;
        forceRender_ = true;
    }
}

void ReceiverApp::updateOverlay(int64_t nowUs) {
    // Rebuilt 4× per second (DirectWrite layout is not free)
    if (window_.ShowStats() != lastShowStats_) {
        lastShowStats_ = window_.ShowStats();
        lastOverlayUs_ = 0;
        forceRender_ = true;
    }
    if (!window_.ShowStats() || nowUs - lastOverlayUs_ < 250'000) return;
    lastOverlayUs_ = nowUs;

    OverlayInputs in;
    in.metrics = metrics_.snapshot();
    in.pc = systemMonitor_.latest();
    in.gpuName = renderer_->GetAdapterName();
    in.hardwareDecode = decoder_ && decoder_->isHardwareAccelerated();
    in.screenHz = screenHz_;
    in.benchmarking = bench_.active();
    if (receiver_) {
        in.sync = receiver_->clockEstimate();
        in.mac = receiver_->senderStats();
        wchar_t line[320];
        const std::wstring colour = WidenUtf8(VideoColorName(videoColor_, streamHeight_));
        // R12: "1:1" when the Mac sends this screen's own pixels (sharp), else how much it is scaled
        wchar_t shown[48] = L"";
        if (renderer_->HasVideoFrame() && streamWidth_ > 0) {
            if (renderer_->VideoShownOneToOne()) swprintf(shown, 48, L"1:1");
            else swprintf(shown, 48, L"scaled x%.2f", renderer_->VideoShownWidth() / static_cast<float>(streamWidth_));
        }
        swprintf(line, 320, L"%ls%ls %ux%u, %ls -> window %dx%d at %d%%%ls%ls\n"
                            L"Pointer %ls (F4)  present %ls (F5)",
                 StateName(receiver_->getState()), receiver_->isSecure() ? L" (encrypted)" : L"",
                 streamWidth_, streamHeight_, colour.c_str(), window_.GetWidth(), window_.GetHeight(),
                 MulDiv(100, static_cast<int>(window_.GetDpi()), 96), shown[0] ? L", " : L"", shown,
                 localPointerWanted_ && renderer_->CanDrawPointer() ? L"drawn here" : L"in the video",
                 renderer_->PresentsImmediately() ? L"at once" : L"on refresh");
        in.connection = std::wstring(line) + L"\nMouse and keyboard: " + WidenUtf8(controlOverlayText());   // S3
        if (receiver_->screens().known) {   // S4
            const StreamReceiver::WatchInfo shown = receiver_->watch();
            const StreamReceiver::WatchersInfo watchers = receiver_->watchers();
            in.connection += L"\n" + WidenUtf8(WatchOverlayText(shown.state == StreamReceiver::Watch::Watching, shown.name,
                                                                 shown.macScreen, watchers.count, watchers.names));
        }
    } else {
        in.connection = options_.testPattern ? L"Test pattern (no Mac connection)" : L"Looking for a Mac";
    }
    overlayText_ = FormatDiagnostics(in);
    forceRender_ = true;
}

void ReceiverApp::renderIfNeeded(int64_t& nowUs) {
    const bool animating = options_.testPattern;   // the test pattern moves every frame
    if (!pictureFresh_ && !forceRender_ && !animating) return;

    // Wait for a free frame slot, then take whatever arrived meanwhile: the
    // frame we present is the newest one, not the one that woke us
    if (slotTaken_) {
        slotTaken_ = false;   // S6: the loop's wait took this screen's slot already
    } else if (sharedLoop()) {
        // S6: the other screen must not wait for this monitor's refresh: no
        // free slot, no render now; the loop wakes when it frees
        // (sleepUntilNeeded). After 100 ms it renders anyway, as the wait below.
        if (!renderer_->WaitForFrameSlot(0)) {
            if (!waitingForSlot_) slotWaitSinceUs_ = nowUs;
            waitingForSlot_ = true;
            if (nowUs - slotWaitSinceUs_ < 100'000) return;
        }
    } else {
        renderer_->WaitForFrameSlot(100);
    }
    waitingForSlot_ = false;
    decodePending();

    float elapsed = std::chrono::duration<float>(std::chrono::high_resolution_clock::now() - startTime_).count();
    const int64_t renderStartUs = PipelineClock::NowUs();
    renderer_->Render(elapsed, static_cast<float>(frameCounter_),
                      window_.ShowStats() ? &overlayText_ : nullptr,
                      showStatus_ ? &status_ : nullptr,
                      spriteShown_ ? &sprite_ : nullptr,
                      noticeUntilUs_ > nowUs ? &notice_ : nullptr);   // top centre, also over the diagnostics
    nowUs = PipelineClock::NowUs();
    metrics_.onRender((nowUs - renderStartUs) / 1000.0);
    frameCounter_++;
    forceRender_ = false;

    // Phase 16: follow each new video frame until it is on screen
    if (!pictureFresh_) return;
    pictureFresh_ = false;
    FrameTimeline presented = pictureTimeline_;
    presented.presentUs = nowUs;
    uint32_t presentCount = 0;
    if (frameStatsUsable_ && renderer_->GetLastPresentCount(presentCount)) {
        if (lastFrameStatsOkUs_ == 0) lastFrameStatsOkUs_ = nowUs;
        presentsTracked_++;
        pendingDisplay_.push_back({ presentCount, presented });
        if (pendingDisplay_.size() > 8) {   // statistics stalled: give up on the oldest
            finishFrame(pendingDisplay_.front().timeline);
            pendingDisplay_.pop_front();
        }
    } else {
        finishFrame(presented);   // no scan-out time available
    }
}

void ReceiverApp::trackScanout(int64_t nowUs) {
    if (pendingDisplay_.empty()) return;
    uint32_t shownCount = 0;
    int64_t shownUs = 0;
    bool statsOk = renderer_->GetLastDisplayedPresent(shownCount, shownUs);
    if (statsOk) lastFrameStatsOkUs_ = nowUs;

    // Give up on scan-out times when the driver does not deliver them:
    // failing for 2 s, or 120 presents without a single match
    const char* why = nullptr;
    if (!statsOk && nowUs - lastFrameStatsOkUs_ > 2'000'000) why = "not provided";
    else if (!frameStatsSeen_ && presentsTracked_ > 120) why = "never matched a present";
    if (why && frameStatsUsable_) {
        LOGF_WARN("Perf", "DXGI frame statistics %s — Display stage unavailable, Total measured to Present()", why);
        frameStatsUsable_ = false;
    }

    while (!pendingDisplay_.empty()) {
        PendingDisplay& p = pendingDisplay_.front();
        int32_t ahead = static_cast<int32_t>(shownCount - p.presentCount);
        if (statsOk && frameStatsUsable_) {
            if (ahead < 0 && ahead > -1000) break;   // not on screen yet
            int64_t delayUs = shownUs - p.timeline.presentUs;
            if (ahead == 0 && delayUs >= -1000 && delayUs < 100'000) {
                p.timeline.displayUs = (std::max)(shownUs, p.timeline.presentUs);
                frameStatsSeen_ = true;
            }
        } else if (frameStatsUsable_ && nowUs - p.timeline.presentUs < 250'000) {
            break;   // statistics briefly unavailable: wait a little
        }
        finishFrame(p.timeline);
        pendingDisplay_.pop_front();
    }
}

void ReceiverApp::tickOncePerSecond(int64_t nowUs) {
    if (nowUs - lastTickUs_ < 1'000'000) return;
    lastTickUs_ = nowUs;

    NetworkCounters net;
    if (receiver_) {
        auto ns = receiver_->getStats();
        net.bytesReceived = ns.bytesReceived;
        net.packetsReceived = ns.packetsReceived;
        net.packetsLost = ns.packetsLost;
        net.framesExpected = ns.framesExpected;
        net.framesReceived = ns.framesReceived;
        net.jitterMs = ns.jitterMs;
        net.keyframesReceived = ns.keyframesReceived;
        net.keyframeRequests = ns.keyframeRequests;
        net.fragmentsRebuilt = ns.fragmentsRebuilt;
        net.framesRebuilt = ns.framesRebuilt;
        net.queuingDelayUs = ns.queuingDelayUs;
        net.rateState = static_cast<uint8_t>(ns.rateState);
    }
    if (keyframeGate_.framesHeld() > heldReported_) {
        metrics_.onFramesHeld(keyframeGate_.framesHeld() - heldReported_);
        heldReported_ = keyframeGate_.framesHeld();
    }
    uint64_t skippedNow;
    {
        std::lock_guard<std::mutex> lock(inputMutex_);
        skippedNow = inputDropped_;
    }
    skippedNow += picturesOverwritten_;
    if (skippedNow > skippedReported_) {
        metrics_.onFramesSkipped(skippedNow - skippedReported_);
        skippedReported_ = skippedNow;
    }
    metrics_.tick(nowUs, net);

    MetricsSnapshot snap = metrics_.snapshot();
    const StageSummary& total = snap.stages[static_cast<size_t>(Stage::Total)];
    if (receiver_) receiver_->setReportedLatencyUs(total.samples ? static_cast<uint32_t>(total.avgMs * 1000) : 0);
    ClockSync::Estimate sync = receiver_ ? receiver_->clockEstimate() : ClockSync::Estimate{};
    SenderSample mac = receiver_ ? receiver_->senderStats() : SenderSample{};
    bench_.recordSecond(nowUs, snap, systemMonitor_.latest(), mac, sync);

    // Log summary every 5 s while streaming (the overlay has the full breakdown)
    if (nowUs - lastConsoleUs_ < 5'000'000 || lastPhase_ != AppPhase::Streaming) return;
    lastConsoleUs_ = nowUs;
    auto stageAvg = [&snap](Stage s) {
        const StageSummary& x = snap.stages[static_cast<size_t>(s)];
        return x.samples ? x.avgMs : -1.0;
    };
    LOGF_INFO("Perf", "shown %.1f FPS (recv %.1f, rendered %.1f) | %.1f Mbps | RTT %.1f ms | "
              "jitter %.1f ms | drop %.2f%% | loss %.2f%%",
              snap.presentedFps, snap.receivedFps, snap.renderedFps, snap.bitrateMbps,
              sync.valid ? sync.smoothedRttMs : -1.0, snap.jitterMs,
              snap.frameDropPercent, snap.packetLossPercent);
    LOGF_INFO("Perf", "latency ms: capture %.1f  encode %.1f  send %.1f  network %.1f  queue %.1f  "
              "decode %.1f  render %.1f  display %.1f  | total %.1f (p95 %.1f)",
              stageAvg(Stage::Capture), stageAvg(Stage::Encode), stageAvg(Stage::Send),
              stageAvg(Stage::Network), stageAvg(Stage::Queue), stageAvg(Stage::Decode),
              stageAvg(Stage::Render), stageAvg(Stage::Display),
              stageAvg(Stage::Total), total.samples ? total.p95Ms : -1.0);
}

int64_t ReceiverApp::wakeDelayUs(int64_t nowUs) const {
    int64_t waitUs = 100'000;           // pairing requests, resume, state changes
    waitUs = (std::min)(waitUs, lastTickUs_ + 1'000'000 - nowUs);
    if (window_.ShowStats()) waitUs = (std::min)(waitUs, lastOverlayUs_ + 250'000 - nowUs);
    // Decoder still holds frames: check soon. A scan-out time is due within a
    // refresh or two: half a refresh period is precise enough.
    if (!decoding_.empty()) waitUs = (std::min)(waitUs, (int64_t)4'000);
    if (!pendingDisplay_.empty()) waitUs = (std::min)(waitUs, (int64_t)8'000);
    // A mouse move held back by the 120 Hz limit
    const int64_t moveDueUs = input_ ? input_->pendingMoveDueInUs() : -1;
    if (moveDueUs >= 0) waitUs = (std::min)(waitUs, moveDueUs);
    // S6: a render waiting for its frame slot: the slot's handle wakes the
    // loop; should it not (a lost device), within a refresh
    if (waitingForSlot_) waitUs = (std::min)(waitUs, (int64_t)16'000);
    return waitUs;
}

void ReceiverApp::sleepUntilNeeded(int64_t nowUs) {
    if (options_.testPattern) return;   // animating
    int64_t waitUs = wakeDelayUs(nowUs);
    if (!secondApp_) {
        if (waitUs > 0) {
            MsgWaitForMultipleObjectsEx(1, &wakeEvent_, static_cast<DWORD>((waitUs + 999) / 1000),
                                        QS_ALLINPUT, MWMO_INPUTAVAILABLE);
        }
        return;
    }
    // S6: either screen's frames, timers and free frame slots wake the same loop
    waitUs = (std::min)(waitUs, secondApp_->wakeDelayUs(nowUs));
    HANDLE events[4] = { wakeEvent_, secondApp_->wakeEvent_, nullptr, nullptr };
    ReceiverApp* slotOf[4] = { nullptr, nullptr, nullptr, nullptr };
    DWORD count = 2;
    for (ReceiverApp* app : { this, secondApp_.get() }) {
        HANDLE slot = app->waitingForSlot_ && !app->slotTaken_ ? app->renderer_->FrameSlotHandle() : nullptr;
        if (!slot) continue;
        slotOf[count] = app;
        events[count++] = slot;
    }
    if (waitUs <= 0) return;
    const DWORD woke = MsgWaitForMultipleObjectsEx(count, events, static_cast<DWORD>((waitUs + 999) / 1000),
                                                   QS_ALLINPUT, MWMO_INPUTAVAILABLE);
    // A slot that woke the loop is taken by that wait: the next render uses it
    if (woke >= WAIT_OBJECT_0 + 2 && woke < WAIT_OBJECT_0 + count) slotOf[woke - WAIT_OBJECT_0]->slotTaken_ = true;
}

// ── The second screen (SCREENS.md S6) ───────────────────────────────────────

namespace {

const char* SideText(uint8_t side) {
    switch (side) {
        case exdp::MONITOR_SIDE_RIGHT: return "right of";
        case exdp::MONITOR_SIDE_LEFT:  return "left of";
        case exdp::MONITOR_SIDE_ABOVE: return "above";
        case exdp::MONITOR_SIDE_BELOW: return "below";
        default:                       return "next to";
    }
}

RECT ToRect(const MonitorRect& m) {
    RECT r = { m.left, m.top, m.right, m.bottom };
    return r;
}

} // namespace

SecondScreenFacts ReceiverApp::secondScreenFacts() const {
    SecondScreenFacts f;
    f.wanted = settings_.secondScreen;
    f.monitor = secondMonitorFound_;
    f.session = receiver_ != nullptr;
    f.open = secondApp_ != nullptr;
    f.retryDue = secondRetryUs_ == 0 || PipelineClock::NowUs() >= secondRetryUs_;
    if (receiver_) {
        f.verified = receiver_->isSecure() && receiver_->macIdentityVerified();
        // The Mac said so in this connection's proven KEY_EXCHANGE, and did not
        // send the second screen away since (it went to one PC at a time)
        f.macTakes = receiver_->macTakesSecondMonitor() &&
                     (secondDeclinedConnection_ == 0 || receiver_->connectionCount() != secondDeclinedConnection_);
        const AppPhase phase = currentPhase();
        f.shown = f.verified && !receiver_->accessWaiting() &&
                  (phase == AppPhase::Streaming || phase == AppPhase::WaitingForPicture ||
                   phase == AppPhase::ChoosingScreen);
    }
    return f;
}

void ReceiverApp::updateSecondScreen(int64_t nowUs) {
    // F10, on either screen
    bool toggled = window_.TakeSecondScreenToggle();
    if (secondWindow_ && secondWindow_->TakeSecondScreenToggle()) toggled = true;
    // Alt+F4 on the second screen, or Quit after Esc there, end the receiver
    if ((secondWindow_ && secondWindow_->TakeCloseRequest()) || (secondApp_ && secondApp_->quitRequested_)) {
        PostMessageW(window_.GetHandle(), WM_CLOSE, 0, 0);
    }
    if (options_.testPattern) return;
    if (toggled) {
        settings_.secondScreen = !settings_.secondScreen;
        SaveSettings(ReceiverSettingsPath(), settings_);
        secondRetryUs_ = 0;   // F10 again: at once, and the Mac is asked again
        secondPauseUs_ = 5'000'000;
        secondDeclinedConnection_ = 0;
        layoutKnown_ = false;
        LOG_INFO("Main") << "F10: second screen " << (settings_.secondScreen ? "on" : "off");
        if (!settings_.secondScreen) closeSecondScreen("F10");
    }
    if (!layoutKnown_ || nowUs - lastLayoutUs_ >= 1'000'000) refreshMonitorLayout(nowUs);

    // Its connection ended, or it needs what only this screen does: closed, tried again later
    std::string failed;
    bool failedNow = false;
    {
        Log::TagScope tag("/2");
        failedNow = secondApp_ && secondApp_->secondScreenFailed(failed);
    }
    if (failedNow) {
        if (secondApp_->receiver_ && secondApp_->receiver_->macSaidDisconnect() && receiver_) {
            secondDeclinedConnection_ = receiver_->connectionCount();   // not again in this connection
        }
        closeSecondScreen(failed);
        secondRetryUs_ = nowUs + secondPauseUs_;
        secondPauseUs_ = (std::min)(secondPauseUs_ * 2, (int64_t)60'000'000);
        if (receiver_) showNotice("The second screen closed: " + failed + ".", nowUs);
    }

    const SecondScreenFacts facts = secondScreenFacts();
    if (toggled) {
        SecondScreenNoticeKind kind = SecondScreenNoticeKind::Off;
        if (settings_.secondScreen) {
            switch (SecondScreenWaitReason(facts)) {
                case 2:  kind = SecondScreenNoticeKind::NoMonitor; break;
                case 3:  kind = SecondScreenNoticeKind::NotYet; break;
                case 4:  kind = SecondScreenNoticeKind::MacCannot; break;
                default: kind = SecondScreenNoticeKind::On; break;
            }
        }
        const std::string text = SecondScreenNotice(kind, macName_);
        if (kind != SecondScreenNoticeKind::On) LOG_INFO("Main") << text;
        showNotice(text, nowUs);
    }
    switch (DecideSecondScreen(facts)) {
        case SecondScreenAction::Open:
            openSecondScreen(nowUs);
            break;
        case SecondScreenAction::Close:
            if (!facts.session) {
                closeSecondScreen("the session ended");   // the first screen's card says why
            } else if (!facts.monitor) {
                closeSecondScreen("this PC has one monitor now");
                showNotice("The second screen closed: this PC has one monitor now. It comes back with the other "
                           "monitor.", nowUs);
            } else {
                closeSecondScreen("the Mac does not take a second monitor in this connection");
                showNotice(SecondScreenNotice(SecondScreenNoticeKind::MacCannot, macName_), nowUs);
            }
            break;
        case SecondScreenAction::None:
            break;
    }
    // Once per run: a second monitor and a Mac that takes it, F10 off
    if (!secondHintShown_ && !settings_.secondScreen && facts.monitor && facts.verified && facts.macTakes &&
        currentPhase() == AppPhase::Streaming && noticeUntilUs_ <= nowUs) {
        secondHintShown_ = true;
        showNotice(SecondScreenNotice(SecondScreenNoticeKind::Hint, macName_), nowUs);
    }
    if (!secondApp_) return;
    syncInputAcrossScreens();
    {
        Log::TagScope tag("/2");   // its lines say "/2"
        secondApp_->step();
    }
    syncInputAcrossScreens();
}

void ReceiverApp::refreshMonitorLayout(int64_t nowUs) {
    layoutKnown_ = true;
    lastLayoutUs_ = nowUs;
    const std::vector<MonitorEntry> entries = ListMonitors();
    const HMONITOR mine = MonitorFromWindow(window_.GetHandle(), MONITOR_DEFAULTTONEAREST);
    std::vector<MonitorRect> rects;
    int first = -1;
    for (size_t i = 0; i < entries.size(); i++) {
        const RECT& r = entries[i].rect;
        rects.push_back({ r.left, r.top, r.right, r.bottom });
        if (entries[i].handle == mine) first = static_cast<int>(i);
    }
    const int second = ChooseSecondMonitor(rects, first);
    const MonitorRect firstRect = first >= 0 ? rects[static_cast<size_t>(first)] : MonitorRect{};
    const MonitorRect secondRect = second >= 0 ? rects[static_cast<size_t>(second)] : MonitorRect{};
    if (rects == monitorsSeen_ && firstRect == firstMonitor_ && secondRect == secondMonitor_ &&
        (second >= 0) == secondMonitorFound_) {
        return;   // as before
    }
    monitorsSeen_ = rects;
    firstMonitor_ = firstRect;
    secondMonitor_ = secondRect;
    secondMonitorFound_ = second >= 0;
    if (!secondMonitorFound_) {
        LOG_INFO("Main") << "Monitors: " << rects.size() << " (no second monitor for a second screen)";
        return;
    }
    placement_ = PlaceSecondMonitor(firstRect, secondRect, ScreenSizeForWindow(window_.GetHandle()).scalePercent);
    LOG_INFO("Main") << "Monitors: " << rects.size() << "; the second screen's is " << secondRect.width() << "×"
                     << secondRect.height() << " px, " << SideText(placement_.side) << " this one ("
                     << placement_.offset << " pt along its edge)";
    if (secondApp_ && secondWindow_) {   // the monitors changed: it follows, and the Mac too
        secondWindow_->MoveToMonitor(ToRect(secondRect));
        if (secondApp_->receiver_) secondApp_->receiver_->setPlacement(placement_.side, placement_.offset);
    }
}

void ReceiverApp::openSecondScreen(int64_t nowUs) {
    if (!receiver_ || !secondMonitorFound_ || !pairing_) return;
    SecondScreenSetup setup;
    setup.pairing = pairing_.get();
    setup.settings = settings_;
    // The address the first screen reached, the Mac it proved (D2)
    setup.mac.address = receiver_->connectedAddress();
    if (setup.mac.address.empty()) setup.mac.address = macAddress_;
    setup.mac.addresses = { setup.mac.address };
    setup.mac.port = macPort_;
    setup.mac.name = macServiceName_;
    setup.mac.id = macId_;
    setup.mac.displayName = macName_;
    setup.macName = macName_;
    setup.placement = placement_;
    LOG_INFO("Main") << "Second screen: opening on the monitor " << SideText(placement_.side) << " this one";
    const RECT monitor = ToRect(secondMonitor_);
    try {
        Log::TagScope tag("/2");
        secondWindow_ = std::make_unique<Window>(L"External Display Receiver — second screen", true,
                                                 Window::Role::SecondScreen, &monitor);
        secondNeedsCode_ = false;
        secondApp_.reset(new ReceiverApp(*secondWindow_, options_, setup));   // its constructor is private
        secondApp_->begin();
    } catch (const std::exception& e) {
        LOG_ERROR("Main") << "The second screen could not open: " << e.what();
        secondApp_.reset();
        secondWindow_.reset();
        secondRetryUs_ = nowUs + 60'000'000;
        showNotice("The second screen could not open (see receiver.log).", nowUs);
        return;
    }
    // One PC, one mouse and keyboard: F3's state as on this screen
    const bool inputOn = input_ && input_->isEnabled();
    if (secondApp_->input_) secondApp_->input_->setEnabled(inputOn);
    secondInputWasOn_ = inputOn;
    secondPauseUs_ = 5'000'000;
}

void ReceiverApp::closeSecondScreen(const std::string& why) {
    if (!secondApp_ && !secondWindow_) return;
    if (!why.empty()) LOG_INFO("Main") << "Second screen closed: " << why;
    {
        Log::TagScope tag("/2");
        secondApp_.reset();      // says DISCONNECT: the Mac removes that screen at once
        secondWindow_.reset();
    }
    forceRender_ = true;
}

void ReceiverApp::syncInputAcrossScreens() {
    if (!secondApp_ || !input_ || !secondApp_->input_) return;
    const bool first = input_->isEnabled(), second = secondApp_->input_->isEnabled();
    if (first == second) {
        secondInputWasOn_ = first;
        return;
    }
    // F3 on one of them, or control came or went: the other follows
    const bool on = first != secondInputWasOn_ ? first : second;
    input_->setEnabled(on);
    secondApp_->input_->setEnabled(on);
    secondInputWasOn_ = on;
}

void ReceiverApp::refreshInputCapture() {
    window_.SetInputCapture(input_ && controlAllowed_.load() && !choosingScreen_ && !confirmingQuit_ ? input_.get()
                                                                                                   : nullptr);
}

void ReceiverApp::handleQuitQuestion() {
    if (!window_.TakeEscapeRequest()) return;
    if (options_.testPattern || options_.benchSeconds > 0) {   // a test run: no question
        PostMessageW(window_.GetHandle(), WM_CLOSE, 0, 0);
        return;
    }
    confirmingQuit_ = !confirmingQuit_;   // Esc again: stay
    refreshInputCapture();
    lastStatusUs_ = 0;
    forceRender_ = true;
    if (confirmingQuit_) LOG_DEBUG("Main") << "Esc: asking whether to quit";
}

void ReceiverApp::answerQuit(bool quit) {
    confirmingQuit_ = false;
    refreshInputCapture();
    lastStatusUs_ = 0;
    forceRender_ = true;
    if (!quit) return;
    LOG_INFO("Main") << "Quit (Esc, then Enter or a click)";
    quitRequested_ = true;
    if (!isSecondScreen()) PostMessageW(window_.GetHandle(), WM_CLOSE, 0, 0);   // else the first screen closes
}

bool ReceiverApp::secondScreenFailed(std::string& why) const {
    if (!receiver_) {
        why = "no connection";
        return true;
    }
    if (secondNeedsCode_) {
        why = "the Mac asked it for a pairing code (only the first screen pairs)";
        return true;
    }
    // (Each reason is shown to the user after "The second screen closed: ")
    StreamReceiver::PairAgainRequest question;
    if (receiver_->pairAgainPending(question) || receiver_->removedByMac() || receiver_->pairingClosed() ||
        receiver_->passwordAsked() != StreamReceiver::PasswordAsk::None) {
        why = "the Mac does not accept this PC's key on it";
        return true;
    }
    if (receiver_->accessRefused()) {
        why = receiver_->stoppedByMac() ? "the Mac's user stopped this PC's screen" : "the Mac's user refused it";
        return true;
    }
    const StreamReceiver::State state = receiver_->getState();
    if (state == StreamReceiver::State::Disconnected || state == StreamReceiver::State::Error) {
        why = receiver_->macSaidDisconnect() ? "the Mac closed it (it shows one PC at a time now, or it stopped)"
                                             : "its connection ended";
        return true;
    }
    // One PC at a time (D4 states): a second monitor has no place there
    if (receiver_->isSecure()) {
        const StreamReceiver::DisplayWhere where = receiver_->displayElsewhere().where;
        if (where != StreamReceiver::DisplayWhere::Here && where != StreamReceiver::DisplayWhere::Full) {
            why = "the Mac shows one PC at a time";
            return true;
        }
    }
    return false;
}
