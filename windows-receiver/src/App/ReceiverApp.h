#pragma once
// =============================================================================
// ReceiverApp.h — The receiver: find the Mac, connect, pair, show the stream
// =============================================================================
// Runs on the UI thread. Event-driven (Phase 17): sleeps until a frame
// arrives, a window message comes in or a timer is due, and renders only
// when something changed. Phases (Phase 18):
//
//   the list of Macs ─(chosen, or an IP on the command line)→ session:
//     Connecting → Pairing / Securing → WaitingForPicture → Streaming
//   F6, a rejection on the Mac or a cancelled pairing end the session and
//   bring the list back (DEVICES.md D1). On a Mac that lets this PC watch
//   other screens, F6 first lists that Mac's screens over the picture
//   (SCREENS.md S4); F6 again ends the session.
//
// Without a picture the window shows a status card instead of a console.
//
// Two monitors (SCREENS.md S6): F10 shows a second screen of the Mac on the
// PC's other monitor. It is a ReceiverApp of its own (window, renderer,
// decoder, connection with HELLO monitor = 1, input), owned and run by this
// one's loop; it shares the paired Macs, never pairs and never chooses a Mac.
// It opens only while the Mac shows this PC's screen and said in a proven
// handshake that it takes a second monitor.
// =============================================================================

#include "App/MacAddress.h"
#include "App/MacChooser.h"
#include "App/MacFinder.h"
#include "App/MonitorLayout.h"
#include "App/Options.h"
#include "App/Settings.h"
#include "App/StatusText.h"
#include "App/Window.h"
#include "Clipboard/ClipboardSync.h"
#include "Decoder/H264Decoder.h"
#include "Decoder/KeyframeGate.h"
#include "Decoder/H264Sps.h"
#include "Input/InputCapture.h"
#include "Input/Pointer.h"
#include "Network/StreamReceiver.h"
#include "Performance/PipelineMetrics.h"
#include "Performance/SystemMonitor.h"
#include "Renderer/D3D11Renderer.h"
#include "Security/PairingManager.h"

#include <atomic>
#include <chrono>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

class ReceiverApp {
public:
    ReceiverApp(Window& window, const Options& options);
    ~ReceiverApp();
    ReceiverApp(const ReceiverApp&) = delete;
    ReceiverApp& operator=(const ReceiverApp&) = delete;

    /// Run until the window closes or the benchmark ends. Throws on fatal errors.
    void run();

    /// Create the renderer, stepping down full → compatible → software (WARP).
    /// Every refusal is logged; throws with all reasons if none works.
    static std::unique_ptr<D3D11Renderer> CreateRenderer(const Window& window, GpuPreference gpu,
                                                         RendererMode firstMode, std::string& degraded);

private:
    // ── The loop (S6: the second screen's is run by the first's) ──
    void begin();
    /// One turn: messages were taken already. False: the benchmark is done.
    bool step();
    void finish();
    /// How long the loop may sleep (it wakes earlier for a message or a frame)
    int64_t wakeDelayUs(int64_t nowUs) const;

    // ── The second screen (SCREENS.md S6) ──
    /// What the second screen connects with: the first screen's Mac and pairing
    struct SecondScreenSetup {
        PairingManager* pairing = nullptr;   // the first screen's: outlives the second
        ReceiverSettings settings;           // this PC's name (never saved by the second)
        FoundMac mac;                        // the address the first one reached
        std::string macName;                 // as the first screen shows it
        MonitorPlacement placement;
    };
    /// The second screen's app: on `window`, connecting at once
    ReceiverApp(Window& window, const Options& options, const SecondScreenSetup& setup);
    bool isSecondScreen() const { return secondSetup_ != nullptr; }
    /// F10, the monitors, the Mac: opens, moves and closes the second screen,
    /// then runs its turn of the loop
    void updateSecondScreen(int64_t nowUs);
    SecondScreenFacts secondScreenFacts() const;
    void openSecondScreen(int64_t nowUs);
    void closeSecondScreen(const std::string& why);
    /// The monitors: which one is the second, and where it is (every second)
    void refreshMonitorLayout(int64_t nowUs);
    /// F3 on either screen: one PC, one mouse and keyboard
    void syncInputAcrossScreens();
    /// Esc on this screen: "quit?" over the picture; Enter or a click on Quit
    /// closes the receiver, Esc or any other key stays
    void handleQuitQuestion();
    void answerQuit(bool quit);
    /// The Mac gets this PC's mouse and keyboard (with control, and nothing on top)
    void refreshInputCapture();
    /// Second screen: its connection ended for good, or needs what only the
    /// first screen does (pairing, a question): the first one closes it
    bool secondScreenFailed(std::string& why) const;

    // ── Finding the Mac (DEVICES.md D1) ──
    /// automatic: at start; false after F6 or when a session ended
    void startChoosing(bool automatic);
    void handleListInput();
    void updateFinding();
    /// The list's row (index in MacChooser::rows) under a window pixel, or -1
    int statusRowAt(int x, int y) const;
    /// label: its name as the list showed it (a tag when two Macs share a name, D8)
    void connectTo(const FoundMac& mac, const std::string& label = {});
    /// After the handshake proved who the Mac is (D2): its name and ID count
    /// from now on, whatever the network announced
    void checkVerifiedMac();
    /// F7: the name Macs show for this PC (D2)
    void handleRenameRequest();
    /// Rejected on the Mac, or the receiver gave up: back to the list
    void checkSessionEnded();
    /// D4: notes when the Mac says something new about where the display is.
    /// True when Enter may move it here: not a key typed for the Mac just as
    /// the display moved away.
    bool elsewhereArmed(int64_t nowUs);
    // ── What this PC may do, and the paired Macs (DEVICES.md D6) ──
    /// F8 from the list: every paired Mac; Del forgets one
    void handlePairedMacsInput(const Window::ListInput& input);
    std::vector<PairedMacRow> pairedMacRows() const;
    /// The record under the highlight, as a FoundMac (its address if found now)
    FoundMac pairedMacAt(int index) const;
    /// Forget a Mac here; one on this network is asked to remove this PC too
    void startForget(const FoundMac& mac);
    void updateGoodbye(int64_t nowUs);
    /// The Mac's word on mouse, keyboard and clipboard: applied here too
    void updateRights(int64_t nowUs);
    /// SCREENS.md S3: F9 asks the Mac for its mouse and keyboard
    void handleControlKey(int64_t nowUs);
    /// What a PC that does not control the Mac shows: view only, or who has control
    std::string watchingNotice() const;
    /// F2's line: who has the Mac's mouse and keyboard
    std::string controlOverlayText() const;
    // ── Watching another screen (SCREENS.md S4) ──
    /// F6 in a session with a Mac that lets this PC watch: the list of its
    /// screens (false: F6 means the list of Macs, as before)
    bool openScreenList();
    void closeScreenList();
    void handleScreenListInput(const Window::ListInput& input);
    void buildScreenRows();
    void chooseScreenRow(int row);
    /// What the Mac said about the screen this PC shows, and who watches its own
    void updateWatch(int64_t nowUs);
    void showNotice(const std::string& text, int64_t nowUs);
    // ── When the PC cannot find the Mac (DEVICES.md D7) ──
    /// Paired Macs with remembered addresses, as list entries
    std::vector<FoundMac> rememberedMacs() const;
    /// A: type the Mac's address, then connect to it
    void askForAddress();
    /// D8: a Mac chosen by itself by its remembered address did not answer
    /// there: the list again, without it, so that another paired Mac that
    /// answers (the office's, not home's) is chosen
    void checkFirstContact(int64_t nowUs);
    /// Stop and forget the session, keep the window and renderer. Returns the
    /// receiver's last message for the user (may be empty).
    std::string endSession();

    // ── Video pipeline ──
    struct InputFrame {
        std::vector<uint8_t> data;
        FrameTimeline timeline;
    };
    struct PendingDisplay {
        uint32_t presentCount;
        FrameTimeline timeline;
    };
    void queueFrame(const uint8_t* data, size_t len, const FrameTimeline& timeline);   // network thread
    FrameTimeline takeDecodingTimeline(int64_t sampleTime);
    void onPictureDecoded(const FrameTimeline& timeline);
    void restartDecoder(uint32_t width, uint32_t height);
    void decodePending();
    void finishFrame(const FrameTimeline& t);

    // ── Loop steps ──
    void handleRendererLoss();
    void handleStreamRestart();
    void handlePairingPrompt();
    void handlePasswordPrompt();
    void updateOverlay(int64_t nowUs);
    void updateStatus(int64_t nowUs);
    void updatePointer();
    void updateDisplayPath();
    /// RECEIVER_CAPS: pointer drawn here, parity, pacing
    uint32_t wantedCaps() const;
    /// RECEIVER_CAPS: this screen's refresh rate, at most --max-fps (step 7)
    uint32_t reportedRefreshHz() const { return ReportedRefreshHz(screenHz_, options_.maxFps); }
    /// SCREENS.md S2: this window's monitor (pixels, scale) to the Mac
    void reportScreenSize();
    void renderIfNeeded(int64_t& nowUs);
    void trackScanout(int64_t nowUs);
    void tickOncePerSecond(int64_t nowUs);
    void sleepUntilNeeded(int64_t nowUs);
    AppPhase currentPhase() const;
    /// The session's pairing records: this app's, or the first screen's (S6)
    PairingManager* sessionPairing() const { return pairing_ ? pairing_.get() : sharedPairing_; }
    void setNote(const std::string& note);

    Window& window_;
    Options options_;
    std::unique_ptr<D3D11Renderer> renderer_;
    std::string rendererDegraded_;
    HANDLE wakeEvent_ = nullptr;     // set by the network thread: frame / stream change

    // Finding (until a Mac is chosen)
    std::unique_ptr<MacFinder> finder_;
    std::unique_ptr<MacChooser> chooser_;
    bool forgetPending_ = false;     // Delete on a paired Mac: waiting for Enter (D3)
    FoundMac forgetMac_;
    ReceiverSettings settings_;      // receiver-settings.txt: last used Mac, this PC's name
    LastUsedMac rememberedMac_;
    int statusFirstRow_ = 0;         // the list's first row on the card (mouse)
    std::string macServiceName_;
    std::string macId_;              // from its TXT record, then proven by the handshake (D2)
    std::string macName_;            // shown
    std::string macAddress_;
    uint16_t macPort_ = 0;           // S6: the second screen connects there too
    std::string macTag_;             // D8: " · 3f2a" when two Macs in the list shared its name
    bool macVerified_ = false;       // checkVerifiedMac() ran for this session

    // Every Mac this PC paired with (D3): for the whole run, the list shows it.
    // Declared before the session: the receiver's network thread uses it.
    std::unique_ptr<PairingManager> pairing_;

    // Session (declaration order = reverse destruction order)
    std::unique_ptr<StreamReceiver> receiver_;
    std::unique_ptr<H264Decoder> decoder_;
    std::unique_ptr<InputCapture> input_;
    std::unique_ptr<ClipboardSync> clipboard_;
    // Set when the session ends: the network thread's search for the Mac's
    // new address stops instead of holding up disconnect() for 5 s
    std::shared_ptr<std::atomic<bool>> resolverCancel_;

    // Frames from the network thread
    std::mutex inputMutex_;
    std::deque<InputFrame> inputQueue_;
    uint64_t inputDropped_ = 0;              // trimmed from the queue (inputMutex_)
    static constexpr size_t kMaxInputQueue = 4;

    // Decoding (UI thread)
    static constexpr int64_t kSampleTimeStep = 166667;   // 100 ns units, 1/60 s
    std::deque<std::pair<int64_t, FrameTimeline>> decoding_;
    int64_t nextSampleTime_ = 0;
    int consecutiveDecodeFailures_ = 0;
    KeyframeGate keyframeGate_;              // docs/SMOOTHNESS.md, step 2
    uint64_t heldReported_ = 0;
    VideoColor videoColor_;                  // from the stream's SPS (step 4)
    bool videoColorKnown_ = false;
    bool pictureFresh_ = false;              // in the renderer, not presented yet
    FrameTimeline pictureTimeline_;
    uint64_t picturesOverwritten_ = 0;

    // Stream changes (network thread → UI thread)
    std::mutex streamInfoMutex_;
    bool pendingStreamRestart_ = false;
    uint32_t pendingWidth_ = 0, pendingHeight_ = 0, pendingFps_ = 0;
    uint32_t streamWidth_ = 0, streamHeight_ = 0;

    // Measurement (Phase 16)
    SystemMonitor systemMonitor_;
    PipelineMetrics metrics_;
    BenchmarkRecorder bench_;
    std::deque<PendingDisplay> pendingDisplay_;
    bool frameStatsUsable_ = true;
    bool frameStatsSeen_ = false;
    int64_t lastFrameStatsOkUs_ = 0;
    uint64_t presentsTracked_ = 0;
    int64_t lastTickUs_ = 0;
    int64_t lastOverlayUs_ = 0;
    int64_t lastConsoleUs_ = 0;
    uint64_t skippedReported_ = 0;
    std::wstring overlayText_;

    // Rendering
    std::chrono::high_resolution_clock::time_point startTime_;
    uint64_t frameCounter_ = 0;
    bool forceRender_ = true;
    bool lastShowStats_ = false;
    bool benchDone_ = false;

    // Status card (Phase 18)
    StatusCard status_;
    bool showStatus_ = true;
    AppPhase lastPhase_ = AppPhase::Searching;
    int64_t phaseSinceUs_ = 0;
    int64_t lastStatusUs_ = 0;
    std::string note_;
    bool codeSent_ = false;                  // waiting for the Mac user to click Pair
    // D7: a typed address; why nothing is found
    bool addressRequested_ = false;
    std::string lastTypedAddress_;
    NetworkFacts network_;
    int64_t lastNetworkCheckUs_ = 0;
    // D8: Macs that did not answer at their remembered addresses in this run
    std::vector<std::string> unanswered_;
    int64_t firstContactDeadlineUs_ = 0;        // 0: not watching
    static constexpr int64_t kFirstContactUs = 4'000'000;   // one round of connection attempts
    mutable std::vector<LocalNetwork> localNetworks_;   // this PC's networks, asked for every 5 s
    mutable int64_t localNetworksUs_ = 0;
    // D6: paired Macs, forgetting, what this PC may do
    bool showingPairedMacs_ = false;
    int pairedHighlight_ = 0;
    std::unique_ptr<StreamReceiver> goodbye_;   // asks a Mac to remove this PC
    FoundMac goodbyeMac_;
    int64_t goodbyeDeadlineUs_ = 0;
    std::atomic<bool> controlAllowed_{true};
    std::string watchingPc_;   // S2: the PC that uses the Mac's mouse and keyboard while this one watches
    bool resumeInput_ = false; // S2: input was on when watching began: back on once this PC controls
    // S3: who has the Mac's mouse and keyboard, as the Mac said last (CONTROL_STATE);
    // Unknown with a Mac before S3. It holds while the connection is made again.
    StreamReceiver::Control controlState_ = StreamReceiver::Control::Unknown;
    std::string controlOther_;
    uint32_t controlSerial_ = 0;
    int64_t controlSinceUs_ = 0;   // when it last changed: F9 counts from 0.75 s later
    bool askedForControl_ = false; // F9 sent: this PC's input switches on when control comes
    // S4: F6's list of screens; what this PC shows; who watches its own
    bool choosingScreen_ = false;  // the list is up: keys and clicks are for it, not the Mac
    int screenHighlight_ = 0;
    std::vector<ScreenRow> screenRows_;
    std::vector<uint32_t> screenRowIds_;   // the Mac's numbers, per row (this PC's own: 0)
    uint32_t watchSerial_ = 0;
    StreamReceiver::Watch lastWatch_ = StreamReceiver::Watch::Own;   // what it showed: own or watching
    uint32_t watchersSerial_ = 0;
    int watchersCount_ = 0;
    std::atomic<bool> clipboardAllowed_{true};
    std::wstring notice_;                       // over the picture, top left, a few seconds
    int64_t noticeUntilUs_ = 0;
    // D4: the display shows on another PC (StreamReceiver::displayElsewhere)
    uint32_t elsewhereSerial_ = 0;
    int64_t elsewhereSinceUs_ = 0;
    static constexpr int64_t kTakeArmUs = 750'000;

    // S6: the second screen. Its setup is set only in the second screen's app.
    std::unique_ptr<SecondScreenSetup> secondSetup_;
    PairingManager* sharedPairing_ = nullptr;        // second screen: the first one's records
    bool secondNeedsCode_ = false;                   // second screen: the Mac asked it for a code
    bool confirmingQuit_ = false;                    // Esc was pressed: the question is up
    bool quitRequested_ = false;                     // answered Quit (second screen: the first one closes)
    // Two screens on one loop: neither waits for its monitor's refresh while
    // the other has a frame. A render that found no free frame slot waits for
    // the loop (which also wakes on the slot's handle) instead of blocking it.
    bool waitingForSlot_ = false;
    bool slotTaken_ = false;                         // the loop's wait took this screen's slot
    int64_t slotWaitSinceUs_ = 0;
    bool sharedLoop() const { return isSecondScreen() || secondApp_ != nullptr; }
    // First screen: the second one (the app before its window goes)
    std::unique_ptr<Window> secondWindow_;
    std::unique_ptr<ReceiverApp> secondApp_;
    int64_t secondRetryUs_ = 0;                      // after a failure: not before
    int64_t secondPauseUs_ = 5'000'000;              // doubles with each failure, at most a minute
    uint32_t secondDeclinedConnection_ = 0;          // the Mac said DISCONNECT to it in this connection (+1)
    bool secondHintShown_ = false;                   // "F10 shows a second screen" once per run
    bool secondInputWasOn_ = false;                  // F3's state at the last loop
    bool layoutKnown_ = false;
    int64_t lastLayoutUs_ = 0;
    bool secondMonitorFound_ = false;
    MonitorRect firstMonitor_, secondMonitor_;
    MonitorPlacement placement_;
    std::vector<MonitorRect> monitorsSeen_;          // the layout at the last look

    // Pointer drawn here (docs/SMOOTHNESS.md, step 1)
    std::mutex pointerMutex_;                // network thread → UI thread
    std::unique_ptr<PointerShape> pendingShape_;
    PointerPosition pendingPosition_;
    bool pendingPositionValid_ = false;
    PointerModel pointer_;
    bool localPointerWanted_ = true;         // --cursor, F4
    bool presentImmediately_ = false;        // --present, F5 (docs/SMOOTHNESS.md, step 3)
    uint32_t screenHz_ = 0;                  // refresh rate of the window's monitor (step 7)
    HCURSOR macCursor_ = nullptr;            // Windows pointer with the Mac's image
    uint64_t macCursorShapeId_ = 0;
    int macCursorW_ = 0, macCursorH_ = 0;
    uint64_t spriteShapeId_ = 0;             // image the renderer holds
    int spriteW_ = 0, spriteH_ = 0;
    PointerSprite sprite_;
    bool spriteShown_ = false;
};
