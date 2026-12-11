// =============================================================================
// StreamReceiver.h — Network receiver for Windows (Winsock2)
// =============================================================================
// Connects to the Mac sender via TCP (control) and receives H.264 video
// data over UDP. Reassembles fragmented frames.
//
// Fault tolerance (Phase 15):
//   - connect timeout, exponential backoff (1→8 s), immediate retry on resume
//   - dead-peer detection: no TCP data for 15 s (Mac pings every 5 s)
//   - mDNS re-discovery when the Mac's IP changes
//   - UDP packet-loss detection → rate-limited keyframe requests
//
// Performance (Phase 16):
//   - strips the per-frame timing prefix into a FrameTimeline
//   - PING/PONG clock sync (1 Hz) → RTT, Mac↔PC clock offset
//   - interarrival jitter, frames expected from Mac frame numbers
//   - keeps the latest SENDER_STATS for the diagnostics overlay
//
// Usage:
//   StreamReceiver receiver;
//   receiver.setFrameCallback([](const uint8_t* data, size_t len, const FrameTimeline& t) { ... });
//   receiver.connect("192.168.1.x");
//   receiver.disconnect();
// =============================================================================

#pragma once

#include "Protocol.h"
#include "HandshakeExtension.h"
#include "DelayMonitor.h"
#include "FrameAssembler.h"
#include "NetworkSimulator.h"
#include "../Security/PairingManager.h"
#include "../Security/PasswordPairing.h"
#include "../Security/PairingPolicy.h"
#include "../Security/SecureChannel.h"
#include "../Performance/ClockSync.h"
#include "../Performance/PipelineMetrics.h"
#include <winsock2.h>
#include <ws2tcpip.h>
#include <functional>
#include <vector>
#include <map>
#include <string>
#include <mutex>
#include <thread>
#include <atomic>
#include <chrono>
#include <random>

#pragma comment(lib, "ws2_32.lib")

/// This PC's name as Windows' Settings show it ("Device name", case kept),
/// UTF-8: what Macs show for this PC unless another was chosen (D2)
std::string DefaultReceiverName();

class StreamReceiver {
public:
    // ── Types ───────────────────────────────────────────────────────────────

    enum class State {
        Disconnected,
        Connecting,
        Connected,       // TCP connected, waiting for START_STREAM
        Streaming,       // Receiving video data
        Reconnecting,    // Connection lost, retrying
        Error
    };

    /// Called on the receive thread when a complete H.264 frame is ready.
    /// The timeline has the Mac timestamps and the arrival times filled in.
    using FrameCallback = std::function<void(const uint8_t*, size_t, const FrameTimeline&)>;

    /// Called when stream parameters are received from sender
    using StreamInfoCallback = std::function<void(uint32_t width, uint32_t height, uint32_t fps)>;

    /// Called on the network thread after repeated connect failures (the Mac's
    /// IP may have changed). Returns the Mac's current addresses (empty if not found).
    using HostResolver = std::function<std::vector<std::string>()>;

    // ── Lifecycle ───────────────────────────────────────────────────────────

    StreamReceiver();
    ~StreamReceiver();

    /// Connect to the Mac sender at the given IP address and TCP port (the
    /// port its Bonjour service announces; D2). Starts a background thread.
    bool connect(const std::string& hostIP, uint16_t port = exdp::TCP_PORT);
    /// D7: a Mac with several addresses (Wi-Fi and Ethernet, remembered ones):
    /// all are tried at once, the first that answers wins (earlier ones first
    /// when several do). Names like studio.local are resolved each time.
    bool connect(const std::vector<std::string>& hosts, uint16_t port = exdp::TCP_PORT);
    /// The address this connection reached (D7; "" when not connected)
    std::string connectedAddress() const;

    /// The name Macs show for this PC (sent in HELLO). "" = the computer's
    /// name. Any thread; a new name goes out with the next connection.
    void setReceiverName(const std::string& name) {
        std::lock_guard<std::mutex> lock(m_nameMutex);
        m_receiverName = name;
    }

    /// What the Mac said about itself in this connection's handshake
    /// (DEVICES.md D2): a claim until PAIR_ACCEPT verified it. Empty (no ID)
    /// from a Mac app of before D2.
    exdp::MacIdentity macIdentity() const;
    bool macIdentityVerified() const;

    /// The Mac chosen in the list (D3): its ID from the TXT record ("" unknown,
    /// e.g. a typed address) and service name pick the device ID for HELLO.
    /// Set before connect().
    void setTargetMac(const std::string& macId, const std::string& serviceName);

    // ── Pairing again (D3): asked, never decided by a Mac's word alone ──
    enum class PairAgainReason {
        MacForgotUs,   // it asks for a new pairing, though this PC holds its key
        KeyRefused,    // it refused this PC's key ("unknown device")
        NoKeyHere,     // it knows this PC, but this PC has no key for it (forgotten here)
    };
    struct PairAgainRequest {
        PairAgainReason reason = PairAgainReason::MacForgotUs;
        std::string macId;     // "" = a Mac app from before D2
        std::string macName;   // as the Mac gave it (may be empty)
    };
    /// A question waiting for the user (the UI asks: Enter = yes, F6 = no)
    bool pairAgainPending(PairAgainRequest& out) const;
    /// The user said yes: pair again with that Mac (its old key goes only
    /// when the new pairing succeeds). Any thread.
    void pairAgain();

    // ── More than one PC (DEVICES.md D4) ──
    enum class DisplayWhere {
        Here,      // nothing said: shown here, or not authenticated yet
        InUse,     // another PC shows the display: Enter moves it here
        MovedTo,   // it moved from here to another PC: Enter brings it back
        Free,      // the PC that showed it is gone: Enter shows it here
        Asking,    // this PC asked for it, the Mac's user decides (D6)
        Kept,      // the Mac's user kept it on the other PC (D6): Enter asks again
        Reconnecting,   // kept for the PC that showed it, which lost its connection (D8):
                        // Enter shows it here instead
        Full,      // SCREENS.md S2: the Mac shows all the screens it can (otherPc: on which PCs);
                   // this PC gets one when one is free
    };
    struct DisplayElsewhere {
        DisplayWhere where = DisplayWhere::Here;
        std::string otherPc;       // the PC that shows it (InUse, MovedTo), as the Mac named it
        uint32_t serial = 0;       // changes with every DISPLAY_STATE
    };
    /// What the Mac said in this connection (DISPLAY_STATE). Any thread.
    DisplayElsewhere displayElsewhere() const;
    /// The user pressed Enter: move the display here (TAKE_DISPLAY). Only
    /// while it shows elsewhere; false otherwise. Any thread.
    bool takeDisplay();

    // ── A screen for each PC (SCREENS.md S2) ──
    /// The PC whose mouse and keyboard reach the Mac, while this PC shows a
    /// screen of its own and only watches ("": this PC, or the Mac did not
    /// say: a Mac before S2). Any thread.
    std::string controllingPc() const;
    /// This PC's screen: pixels and scale (percent), told to the Mac in
    /// RECEIVER_CAPS; a change during a session is sent at once. Any thread.
    void setScreenSize(uint32_t pixelsWide, uint32_t pixelsHigh, uint32_t scalePercent);
    /// Off: HELLO without feature bits 5 and 6, as a PC before S2 (tests). Call before connect().
    void setOwnScreen(bool on) { m_ownScreen = on; }

    // ── One PC controls, the others watch (SCREENS.md S3) ──
    enum class Control {
        Unknown,   // the Mac said nothing in this connection (a Mac before S3, or not yet)
        Here,      // this PC has the Mac's mouse and keyboard
        Other,     // otherPc has them: F9 asks for them
        Asking,    // this PC asked: the Mac's user decides (otherPc has them)
        Refused,   // the Mac's user kept them with otherPc, or did not answer
        Away,      // otherPc has them but lost its connection: F9 takes them at once
        Nobody,    // no PC has them: F9 takes them
    };
    struct ControlInfo {
        Control state = Control::Unknown;
        std::string otherPc;       // as the Mac names it
        uint32_t serial = 0;       // changes with every CONTROL_STATE and connection; never goes back
    };
    /// What the Mac said last about its mouse and keyboard (CONTROL_STATE). Any thread.
    ControlInfo control() const;
    /// F9: ask the Mac for its mouse and keyboard (CONTROL_REQUEST). Only in an
    /// encrypted session with a Mac that said who has them (a Mac before S3
    /// never does); false otherwise. The answer comes as CONTROL_STATE. Any thread.
    bool requestControl();
    /// Off: HELLO without feature bit 6, as a PC before S3 (tests). Call before connect().
    void setControlRequests(bool on) { m_controlRequests = on; }

    // ── Watching another screen (SCREENS.md S4) ──
    struct ScreenChoice {
        uint32_t id = 0;            // the Mac's number for it (requestWatch)
        bool macScreen = false;     // the Mac's own screen (name: the Mac's)
        bool controls = false;      // its PC has the Mac's mouse and keyboard
        bool watching = false;      // this PC watches it now
        int watchers = 0;           // how many PCs watch it
        uint32_t width = 0, height = 0;
        std::string name;
    };
    struct ScreensInfo {
        bool known = false;         // the Mac sent a list in this connection (a Mac before S4 never does)
        bool mayWatch = false;      // the Mac lets this PC watch other screens
        std::vector<ScreenChoice> screens;   // the other screens it may show, the Mac's own last
        uint32_t serial = 0;
    };
    /// The screens this PC may show instead of its own (SCREEN_LIST). Any thread.
    ScreensInfo screens() const;

    enum class Watch {
        Own,          // this PC shows its own screen
        Watching,     // it shows `name`'s screen (id; macScreen: the Mac's own)
        Refused,      // the Mac does not let it watch (with watchedBefore: it did, and shows its own again)
        Gone,         // the screen it watched went (its PC left): its own again
        TooSlow,      // its connection is far slower than the others' for that screen: its own again
        Unavailable,  // the answer to a request: no such screen now, or one PC at a time; nothing changed
    };
    struct WatchInfo {
        Watch state = Watch::Own;
        bool watchedBefore = false; // Refused: it was watching `name` until now
        bool macScreen = false;
        uint32_t id = 0;
        std::string name;
        uint32_t serial = 0;        // changes with every WATCH_STATE and connection
    };
    /// What the Mac said last about the screen this PC shows (WATCH_STATE). Any thread.
    WatchInfo watch() const;
    /// Show that screen here (WATCH_REQUEST); 0 = this PC's own again. Only in
    /// an encrypted session with a Mac that sent a list; false otherwise. The
    /// answer comes as WATCH_STATE, the picture with START_STREAM. Any thread.
    bool requestWatch(uint32_t screenId);

    struct WatchersInfo {
        int count = 0;              // how many PCs watch this PC's screen
        std::vector<std::string> names;   // the first four
        uint32_t serial = 0;
    };
    /// Who watches this PC's screen (SCREEN_WATCHERS). Any thread.
    WatchersInfo watchers() const;
    /// Off: HELLO without feature bit 7, as a PC before S4 (tests). Call before connect().
    void setWatchScreens(bool on) { m_watchScreens = on; }

    /// The Mac turned the last attempt away as busy (another PC pairs first):
    /// this PC tries again every 2 s, keeping its place in the Mac's queue.
    /// Cleared once the Mac goes on with this PC. Any thread.
    bool macBusy() const { return m_macBusy.load(); }

    // ── Pairing only when the Mac's user asks for it (DEVICES.md D5) ──
    /// The Mac does not know this PC and pairing is closed there: nothing is
    /// tried until the user clicks "Pair a new PC…" on the Mac and presses
    /// Enter here (retryPairing). Any thread.
    bool pairingClosed() const { return m_pairingClosed.load(); }
    /// Enter: try again now — after "pairing closed", "not allowed" or
    /// "removed this PC" (D6). Any thread.
    void retryPairing();

    // ── Pairing with the Mac's password (Security/PasswordPairing.h) ──
    enum class PasswordAsk {
        None,
        Needed,    // the Mac asks a new PC for its password
        Wrong,     // the one given is not the Mac's
        TooMany,   // too many wrong ones: the Mac takes none for a while
    };
    /// The Mac wants its password: nothing is tried until submitPassword. Any thread.
    PasswordAsk passwordAsked() const { return m_passwordAsk.load(); }
    /// What the user typed (UTF-8): tried at once, kept until the Mac answered. Any thread.
    void submitPassword(const std::string& password);
    /// Off: HELLO without feature bit 9, as a PC before passwords (tests). Call before connect().
    void setPasswordPairing(bool on) { m_passwordPairing = on; }

    // ── What this PC may do, and being removed (DEVICES.md D6) ──
    struct Rights {
        bool known = false;     // the Mac said (a Mac from before D6 never does: all allowed)
        bool control = true;    // this PC's mouse and keyboard reach the Mac
        bool clipboard = true;
    };
    Rights rights() const;
    /// Authenticated, the Mac's user is asked whether this PC may connect
    bool accessWaiting() const { return m_accessWaiting.load(); }
    /// They said no: nothing is tried until Enter (retryPairing)
    bool accessRefused() const { return m_accessRefused.load(); }
    /// SCREENS.md S5: the refusal was "the Mac's user stopped this PC's screen"
    bool stoppedByMac() const { return m_stoppedByMac.load(); }
    /// Off: HELLO without feature bit 8, as a PC before S5 (tests). Call before connect().
    void setHubAware(bool on) { m_hubAware = on; }
    /// The Mac removed this PC (FORGOTTEN, after its proof): this PC forgot
    /// that pairing too. Enter pairs again (retryPairing).
    bool removedByMac() const { return m_removedByMac.load(); }

    /// A connection that only asks the Mac to forget this PC (D6): set before
    /// connect(), together with setTargetMac(). One attempt, no video.
    enum class Goodbye { Pending, Removed, AlreadyForgotten, MacTooOld, Failed };
    void setGoodbyeOnly(bool on) { m_goodbyeOnly = on; if (on) m_autoReconnect.store(false); }
    Goodbye goodbyeResult() const { return m_goodbye.load(); }
    /// TCP connections made so far (tests: no attempt without the user)
    uint32_t connectionCount() const { return m_connectionId.load(); }
    /// Connection attempts so far, answered or not (D8 tests: waiting stays quiet)
    uint32_t connectAttempts() const { return m_connectAttempts.load(); }

    // ── Several Macs (DEVICES.md D8) ──
    /// A Mac answered at an address this session reached: its KEY_EXCHANGE
    /// (the Mac this PC looks for, when it named one), or a refusal other than
    /// "not this Mac". False until then. Any thread.
    bool macReached() const { return m_macReached.load(); }
    /// Addresses where another Mac answered than the one this PC looks for
    /// (an old address of it): skipped for the rest of the session
    std::vector<std::string> wrongAddresses() const;
    /// The UDP port the video comes in on (another one when the usual one is
    /// taken; 0 before the first connection)
    uint16_t boundUdpPort() const { return m_boundUdpPort.load(); }

    // ── Two monitors on one PC (SCREENS.md S6) ──
    /// 1: this connection shows the PC's second monitor (HELLO record 0x06):
    /// the Mac makes it a screen of its own, beside the first. Only to a Mac
    /// that takes it (macTakesSecondMonitor on the first connection). Call
    /// before connect().
    void setMonitor(uint8_t monitor) { m_monitor = monitor ? 1 : 0; }
    uint8_t monitor() const { return m_monitor; }
    /// Where the second monitor is next to the first (exdp::MONITOR_SIDE_*,
    /// offset in the first monitor's points), told in RECEIVER_CAPS bytes
    /// 20–27; a change during a session is sent at once. Any thread.
    void setPlacement(uint8_t side, int32_t offset);
    /// The Mac said in a proven handshake that it takes a PC's second monitor
    /// (KEY_EXCHANGE macFeatures bit 0). False before PAIR_ACCEPT. Any thread.
    bool macTakesSecondMonitor() const;
    /// The Mac ended this connection with DISCONNECT (S6: a second monitor's,
    /// when the Mac goes to one PC at a time). Any thread.
    bool macSaidDisconnect() const { return m_macSaidDisconnect.load(); }

    /// Tests: another UDP port, bound and announced in HELLO (two receivers
    /// on one computer). Call before connect().
    void setUdpPort(uint16_t port) { m_udpPort = port ? port : exdp::UDP_PORT; }

    /// Disconnect and clean up. sayGoodbye: tell the Mac the user ended the
    /// session (DISCONNECT, D8); false only in tests, for a PC that vanishes
    /// as when it sleeps
    void disconnect(bool sayGoodbye = true);

    /// Drop the current connection and reconnect without backoff
    /// (e.g. after the laptop resumes from sleep). Safe from any thread.
    void forceReconnect();

    /// Get current connection state
    State getState() const { return m_state.load(); }

    /// Set callback for decoded frames
    void setFrameCallback(FrameCallback cb) { m_frameCallback = std::move(cb); }

    /// Set callback for stream info
    void setStreamInfoCallback(StreamInfoCallback cb) { m_streamInfoCallback = std::move(cb); }

    /// Enable/disable auto-reconnect on connection loss (default: enabled)
    void enableAutoReconnect(bool enable) { m_autoReconnect.store(enable); }

    /// Set pairing manager for secure authentication
    void setPairingManager(PairingManager* pm) { m_pairingManager = pm; }

    /// Set the re-discovery hook used when the Mac is unreachable
    void setHostResolver(HostResolver resolver) { m_hostResolver = std::move(resolver); }

    /// Request a keyframe from the sender (decoder reset / recovery). The Mac
    /// sends keyframes only when asked (docs/SMOOTHNESS.md, step 2). Any thread.
    void requestKeyframe();

    // ── Pairing (the code is typed on the UI thread, never on the network thread) ──

    /// Returns true once per new pairing. outRequestId identifies the
    /// connection the verification code belongs to.
    bool takeCodeRequest(uint32_t& outRequestId);

    /// True while that pairing is still waiting for the code
    bool isCodeRequestCurrent(uint32_t requestId) const {
        return requestId != 0 && m_pinWantedFor.load() == requestId;
    }

    /// A new pairing is waiting for the user to type the code
    bool isAwaitingCode() const { return m_pinWantedFor.load() != 0; }

    enum class CodeResult { Sent, Mismatch, Expired };

    /// Check the code the user typed against the one this side derived from
    /// the handshake. A match is confirmed to the Mac; a mismatch means a
    /// typo or someone in the middle — the connection restarts with a new code.
    CodeResult submitVerificationCode(uint32_t requestId, const std::string& code);

    /// A pairing problem the user should see (empty if none); cleared on read
    std::string takeUserMessage();

    /// The session is authenticated and encrypted
    bool isSecure() const { return std::atomic_load(&m_session) != nullptr; }

    // ── Stats ───────────────────────────────────────────────────────────────

    struct Stats {
        uint64_t bytesReceived = 0;
        uint64_t packetsReceived = 0;
        uint64_t packetsLost = 0;      // gaps in the UDP packet sequence
        uint64_t framesReceived = 0;
        uint64_t framesDropped = 0;    // incomplete fragments
        uint64_t fragmentsReceived = 0;
        uint64_t keyframeRequests = 0;   // every KEYFRAME_REQ sent
        uint64_t keyframesReceived = 0;  // complete keyframes
        uint64_t parityPackets = 0;      // docs/SMOOTHNESS.md, step 5
        uint64_t fragmentsRebuilt = 0;   // lost fragments rebuilt from parity
        uint64_t framesRebuilt = 0;      // frames that needed it
        uint64_t packetsRejected = 0;    // not of this session: unencrypted, forged or replayed (D9)
        uint32_t queuingDelayUs = 0;     // step 6: the latest RATE_FEEDBACK figure
        RateState rateState = RateState::Normal;
        uint64_t framesExpected = 0;   // from Mac frame numbers (gaps = whole frames lost)
        double   jitterMs = 0;         // RFC 3550 interarrival jitter
    };

    Stats getStats() const {
        std::lock_guard<std::mutex> lock(m_statsMutex);
        return m_stats;
    }

    // ── Performance (Phase 16) ──────────────────────────────────────────────

    /// Mac↔PC clock offset and RTT from PING/PONG
    ClockSync::Estimate clockEstimate() const { return m_clockSync.estimate(); }

    /// Latest SENDER_STATS from the Mac (valid = false if none in the last 3 s)
    SenderSample senderStats() const;

    /// Average capture→display latency to report back to the Mac (0 = unknown)
    void setReportedLatencyUs(uint32_t us) { m_reportedLatencyUs.store(us); }

    // ── Input Forwarding ────────────────────────────────────────────────────

    /// Send an input event to the Mac sender
    void sendInputEvent(const exdp::InputEventPayload& evt) {
        if (m_state.load() == State::Streaming) {
            tcpSendMessage(exdp::MessageType::InputEvent, &evt, sizeof(evt));
        }
    }

    // ── Pointer (docs/SMOOTHNESS.md, step 1) ────────────────────────────────

    /// What we tell the Mac once the session is encrypted (RECEIVER_CAPS,
    /// exdp::CAP_*, and the screen's refresh rate: step 7). A change during a
    /// session is sent at once. Any thread.
    void setReceiverCaps(uint32_t flags, uint32_t refreshHz);

    /// Drop incoming video packets on purpose (--simulate-loss: tests loss
    /// repair on a good network). Call before connect().
    void simulateLoss(double percent, int burst) { m_lossSimulator.configure(percent, burst); }
    /// A narrow link in front of the receiver (--simulate-link): tests the
    /// bitrate that follows the delay. Call before connect().
    void simulateLink(double kbps, double bufferMs, double pausePeriodMs = 0, double pauseMs = 0) {
        m_linkSimulator.configure(kbps, bufferMs);
        m_linkSimulator.configurePauses(pausePeriodMs, pauseMs);
    }

    /// Report the queuing delay to the Mac every 100 ms (RATE_FEEDBACK,
    /// docs/SMOOTHNESS.md step 6). Off: the Mac keeps its loss/RTT tiers.
    void enableRateFeedback(bool on) { m_rateFeedback.store(on); }

    /// CURSOR_SHAPE / CURSOR_POSITION payloads (decrypted), network thread
    using PointerCallback = std::function<void(const uint8_t* data, size_t len)>;
    void setPointerCallbacks(PointerCallback shape, PointerCallback position) {
        m_cursorShapeCallback = std::move(shape);
        m_cursorPositionCallback = std::move(position);
    }

    // ── Clipboard Sync ──────────────────────────────────────────────────────

    using ClipboardCallback = std::function<void(const std::string& utf8Text)>;

    /// Set callback for clipboard data received from Mac
    void setClipboardCallback(ClipboardCallback cb) { m_clipboardCallback = std::move(cb); }

    /// Send clipboard text to the Mac sender
    void sendClipboardData(const std::string& utf8Text) {
        if (m_state.load() == State::Streaming && !utf8Text.empty()) {
            tcpSendMessage(exdp::MessageType::ClipboardData,
                           utf8Text.data(), static_cast<uint32_t>(utf8Text.size()));
        }
    }

private:
    // ── Network Thread ──────────────────────────────────────────────────────

    void networkThread(std::vector<std::string> hosts);
    void runConnectionLoop(std::vector<std::string> hosts);

    /// Sleep before the next connection attempt (exponential backoff,
    /// interrupted by forceReconnect / disconnect)
    void waitBeforeReconnect();

    /// TCP control channel operations
    bool tcpConnect(const std::vector<std::string>& hosts);   // D7: the first that answers
    void tcpSendMessage(exdp::MessageType type, const void* payload, uint32_t payloadLen,
                        uint64_t timestamp = 0);
    bool tcpReceiveMessage(exdp::ProtocolHeader& header, uint8_t rawHeader[exdp::HEADER_SIZE],
                           std::vector<uint8_t>& payload);
    bool recvExact(uint8_t* dst, size_t len);
    void closeTcpSocket();
    void closeUdpSocket();

    /// UDP data channel operations
    bool udpBind();
    void udpReceiveLoop();
    void trackUdpSequence(uint32_t sequence);
    void countRejectedPacket();

    /// Handle control messages
    void handleWelcome(const std::vector<uint8_t>& payload);
    void handleStartStream(const std::vector<uint8_t>& payload);
    void handleStopStream();
    void handleDisplayState(const std::vector<uint8_t>& payload);   // D4
    void setDisplayElsewhere(DisplayWhere where, const std::string& otherPc);

    /// Handle video data (rxUs = arrival time of this packet, PipelineClock)
    /// One datagram as it arrives (or leaves the simulated link): authenticate,
    /// count, measure the delay, then hand the video on
    void handleDatagram(const uint8_t* data, size_t n, int64_t rxUs, std::vector<uint8_t>& plaintext);
    void handleVideoFrame(const exdp::ProtocolHeader& header,
                          const uint8_t* data, size_t dataLen, int64_t rxUs);
    void handleVideoFragment(const exdp::ProtocolHeader& header,
                             const uint8_t* data, size_t dataLen, int64_t rxUs);
    void handleVideoParity(const exdp::ProtocolHeader& header,
                           const uint8_t* data, size_t dataLen, int64_t rxUs);
    /// After the assembler took a packet: deliver, count, recover
    void afterAssembly(bool complete, AssembledFrame& frame, size_t framesLost,
                       uint64_t parityPackets, uint64_t fragmentsRebuilt, uint64_t framesRebuilt, int64_t rxUs);
    void deliverFrame(const std::vector<uint8_t>& frameData, bool isKeyframe, bool hasTiming,
                      int64_t firstPacketUs, int64_t completeUs);

    /// Phase 16: clock sync and sender statistics
    void sendClockPing();
    void handlePong(const exdp::ProtocolHeader& header, const std::vector<uint8_t>& payload);
    void handleSenderStats(const std::vector<uint8_t>& payload);

    /// Ask the Mac for a keyframe after loss (at most once per interval)
    void requestKeyframeAfterLoss();

    /// Handshake (protocol v2). Return false when the connection must be dropped.
    void sendHello();
    bool handleKeyExchange(const std::vector<uint8_t>& payload);
    bool handlePasswordShare(const std::vector<uint8_t>& payload);
    bool handlePairAccept(const std::vector<uint8_t>& payload);
    bool handlePairReject(const std::vector<uint8_t>& payload);
    void setUserMessage(const std::string& text);

    // ── State ───────────────────────────────────────────────────────────────

    std::atomic<State> m_state{State::Disconnected};
    std::atomic<bool> m_running{false};
    std::atomic<bool> m_autoReconnect{true};
    std::atomic<bool> m_skipBackoff{false};     // set by forceReconnect()
    std::atomic<bool> m_dropRequested{false};   // set by forceReconnect(), taken by recvExact()
    int m_reconnectAttempts = 0;                // backoff counter (network thread)
    int m_failedConnects = 0;                   // consecutive TCP connect failures

    PairingManager* m_pairingManager = nullptr;  // Not owned — must outlive this receiver
    HostResolver m_hostResolver;

    // PIN handshake state, shared between network and UI threads
    std::atomic<uint32_t> m_connectionId{0};    // incremented per TCP connection
    std::string m_currentHost;                  // network thread: the address reached
    mutable std::mutex m_hostMutex;
    std::string m_connectedAddress;             // m_hostMutex: the same, for other threads

    // Handshake of the current connection (network thread; keys also read by
    // the UI thread when the user submits the code → m_handshakeMutex)
    mutable std::mutex m_handshakeMutex;
    std::unique_ptr<crypto::EcdhKeyPair> m_ephemeral;
    crypto::Bytes m_helloBytes;                 // as sent: 162 bytes and the extension (D2)
    std::unique_ptr<SessionKeys> m_handshakeKeys;
    std::string m_password;                               // typed, until the Mac answered
    std::unique_ptr<password::Exchange> m_passwordExchange;   // between KEY_REVEAL and the Mac's share
    crypto::Bytes m_sharedSecret;
    // D9: a new pairing (the code) or the stored key: what this PC did, not
    // PAIR_ACCEPT's flag (no proof covers that byte)
    bool m_handshakeIsNewPairing = false;
    std::atomic<int64_t> m_recordedRights{-1};   // D9: permissions last written to the security record
    exdp::MacIdentity m_macIdentity;            // from KEY_EXCHANGE (D2)
    bool m_macIdentityVerified = false;         // PAIR_ACCEPT proved the transcript
    // Which pairing (D3; m_handshakeMutex): set per session, kept over reconnects
    std::string m_targetMacId;                  // from the list (TXT record)
    std::string m_targetService;
    std::string m_learnedMacId;                 // from KEY_EXCHANGE: later HELLOs go to this Mac
    std::string m_deviceIdOverride;             // PairingAction::Reconnect
    bool m_reconnectedForDeviceId = false;
    std::string m_sentDeviceId;                 // in this connection's HELLO
    std::string m_usedRecordId;                 // whose key this connection used
    crypto::Bytes m_pendingReveal;              // KEY_REVEAL held back while the user is asked
    bool m_pairAgainPending = false;
    bool m_pairAgainOnOpenConnection = false;   // MacForgotUs: this connection waits for the answer
    uint32_t m_pairAgainConnection = 0;
    PairAgainRequest m_pairAgain;
    bool m_pairAgainConsent = false;            // the user said yes for m_pairAgainConsentMac
    std::string m_pairAgainConsentMac;
    std::atomic<bool> m_pairAgainAnswered{false};
    void askPairAgain(PairAgainReason reason, const std::string& macId, bool connectionStaysOpen);   // with m_handshakeMutex held
    bool consentFor(const std::string& macId) const;                                              // with m_handshakeMutex held
    bool waitForPairAgainAnswer();
    bool waitForPairingRetry();                 // D5: until Enter after "pairing closed"
    bool waitForPassword();                     // until the user typed the Mac's password
    void forgetPassword();                      // the one typed: used, or wrong
    /// D8: another Mac answered at this address: skip it for this session
    void markWrongMac(const std::string& why);  // network thread
    std::atomic<bool> m_macReached{false};
    std::vector<std::string> m_wrongHosts;      // m_hostMutex
    std::atomic<uint32_t> m_connectAttempts{0};
    std::atomic<uint16_t> m_boundUdpPort{0};
    std::atomic<bool> m_leaving{false};         // DISCONNECT sent: end on the Mac's close, no reconnect
    std::atomic<bool> m_threadDone{true};       // the network thread has finished
    std::mt19937 m_retryRandom{std::random_device{}()};   // network thread: retries do not march in step

    std::mutex m_nameMutex;                     // F7 renames from the UI thread
    std::string m_receiverName;
    uint16_t m_port = exdp::TCP_PORT;           // set by connect()
    uint16_t m_udpPort = exdp::UDP_PORT;        // setUdpPort() (tests)

    // D4: where the display is while this PC waits (network thread writes)
    mutable std::mutex m_displayMutex;
    DisplayElsewhere m_displayElsewhere;
    std::atomic<bool> m_macBusy{false};         // PAIR_REJECT "busy" until the Mac goes on
    std::atomic<bool> m_retrySoon{false};       // busy: the next attempt in 2 s, not after the backoff
    std::atomic<bool> m_pairingClosed{false};   // D5: PAIR_REJECT "pairing closed", until Enter
    std::atomic<PasswordAsk> m_passwordAsk{PasswordAsk::None};
    bool m_passwordPairing = true;
    std::atomic<bool> m_pairingRetry{false};    // Enter was pressed
    // D6
    std::atomic<bool> m_rightsKnown{false};
    std::atomic<uint32_t> m_rights{exdp::PERM_CONTROL | exdp::PERM_CLIPBOARD};
    std::atomic<bool> m_accessWaiting{false};
    std::atomic<bool> m_accessRefused{false};
    std::atomic<bool> m_stoppedByMac{false};   // S5: ACCESS 3
    bool m_hubAware = true;                    // S5: HELLO feature bit 8
    std::atomic<bool> m_removedByMac{false};
    bool m_goodbyeOnly = false;                 // set before connect()
    std::atomic<Goodbye> m_goodbye{Goodbye::Pending};
    std::chrono::steady_clock::time_point m_goodbyeAcceptedAt{};   // network thread
    void handlePermissions(const std::vector<uint8_t>& payload);
    void handleAccess(const std::vector<uint8_t>& payload);
    void handleForgotten();
    void finishGoodbye(Goodbye result);

    // Set (under m_sendMutex) when PAIR_ACCEPT verified; read lock-free by the
    // UDP thread via std::atomic_load
    std::shared_ptr<SecureSession> m_session;

    std::mutex m_messageMutex;
    std::string m_userMessage;
    bool m_versionMismatch = false;             // network thread
    std::atomic<uint32_t> m_pinWantedFor{0};    // connection awaiting a PIN (0 = none)
    std::atomic<bool> m_pinRequestNew{false};   // not yet picked up by the UI

    SOCKET m_tcpSocket = INVALID_SOCKET;
    SOCKET m_udpSocket = INVALID_SOCKET;

    std::thread m_networkThread;
    std::thread m_udpThread;
    // D9: the video thread stops before its socket is closed. A socket closed
    // under a thread still reading it lets the next socket opened get its
    // number (seen under Wine: a second receiver in one process then took the
    // first one's video).
    std::atomic<bool> m_udpStop{false};

    FrameCallback m_frameCallback;
    StreamInfoCallback m_streamInfoCallback;
    ClipboardCallback m_clipboardCallback;
    PointerCallback m_cursorShapeCallback;
    PointerCallback m_cursorPositionCallback;
    std::atomic<uint32_t> m_receiverCaps{0};
    std::atomic<uint32_t> m_refreshHz{0};
    std::atomic<uint32_t> m_pixelsWide{0}, m_pixelsHigh{0}, m_scalePercent{0};   // S2
    bool m_ownScreen = true;                 // S2: HELLO feature bit 5
    bool m_controlRequests = true;           // S3: HELLO feature bit 6
    bool m_watchScreens = true;              // S4: HELLO feature bit 7
    uint8_t m_monitor = 0;                   // S6: HELLO record 0x06 (set before connect())
    std::atomic<bool> m_macSaidDisconnect{false};
    const char* m_logTag = nullptr;          // S6: the log tag of the thread that called connect()
    std::atomic<uint8_t> m_side{0};          // S6: RECEIVER_CAPS bytes 20–27
    std::atomic<int32_t> m_offset{0};
    mutable std::mutex m_controlMutex;
    std::string m_controllingPc;             // S2: DISPLAY_STATE 7 (m_controlMutex)
    ControlInfo m_control;                   // S3: CONTROL_STATE (m_controlMutex)
    ScreensInfo m_screens;                   // S4: SCREEN_LIST (m_controlMutex)
    WatchInfo m_watch;                       // S4: WATCH_STATE (m_controlMutex)
    WatchersInfo m_watchers;                 // S4: SCREEN_WATCHERS (m_controlMutex)
    void handleControlState(const std::vector<uint8_t>& payload);
    void handleScreenList(const std::vector<uint8_t>& payload);
    void handleWatchState(const std::vector<uint8_t>& payload);
    void handleScreenWatchers(const std::vector<uint8_t>& payload);
    void sendReceiverCaps();

    std::mutex m_sendMutex;   // TCP sends come from network, UI and UDP threads
    uint32_t m_sequence = 0;  // guarded by m_sendMutex

    // Dead-peer detection (network thread only)
    std::chrono::steady_clock::time_point m_lastRxTime;

    static constexpr int      CONNECT_TIMEOUT_MS  = 3000;
    static constexpr int      PEER_TIMEOUT_MS     = 15000;   // Mac pings every 5 s
    static constexpr int      MAX_BACKOFF_MS      = 8000;
    static constexpr int      REDISCOVER_AFTER    = 3;       // failed connects
    static constexpr uint32_t MAX_CONTROL_PAYLOAD = 4 * 1024 * 1024;
    static constexpr int      KEYFRAME_REQUEST_INTERVAL_MS = 500;

    // ── UDP loss detection (UDP thread only) ────────────────────────────────

    std::atomic<bool> m_udpSequenceReset{false};  // set on START_STREAM (sender restarts numbering)
    bool m_haveUdpSequence = false;
    uint32_t m_expectedUdpSequence = 0;
    std::chrono::steady_clock::time_point m_lastLossKeyframeRequest{};

    // ── Fragment reassembly and repair (docs/SMOOTHNESS.md, step 5) ─────────

    std::mutex m_fragmentMutex;
    FrameAssembler m_assembler;                    // m_fragmentMutex
    std::atomic<bool> m_assemblerReset{false};     // START_STREAM: numbering restarts
    // Parity packets arrive in this stream: a lost packet is usually rebuilt,
    // so the keyframe is asked for only when a frame really goes missing
    // (KeyframeGate), not on every gap in the packet numbers
    std::atomic<bool> m_parityActive{false};
    LossSimulator m_lossSimulator;                 // UDP thread (configured before connect)
    LinkSimulator m_linkSimulator;                 // UDP thread (configured before connect)

    // ── Bitrate that follows the delay (step 6; UDP thread) ─────────────────
    DelayMonitor m_delayMonitor;
    std::atomic<bool> m_delayReset{false};         // START_STREAM: the Mac's timestamps restart
    std::atomic<bool> m_rateFeedback{true};
    void sendRateFeedback();

    // ── Stats ───────────────────────────────────────────────────────────────

    mutable std::mutex m_statsMutex;
    Stats m_stats;

    // ── Quality Reporting ───────────────────────────────────────────────────

    /// Send quality report to Mac every N seconds
    void sendQualityReport();

    // Tracking for quality reports
    uint64_t m_prevFramesReceived = 0;
    uint64_t m_prevFramesDropped = 0;
    uint64_t m_prevPacketsReceived = 0;
    uint64_t m_prevPacketsLost = 0;
    std::chrono::steady_clock::time_point m_lastQualityReport;
    static constexpr float QUALITY_REPORT_INTERVAL = 2.0f;  // seconds

    // ── Performance (Phase 16) ──────────────────────────────────────────────

    ClockSync m_clockSync;                          // thread-safe
    std::atomic<bool> m_pingBurst{false};           // START_STREAM: converge quickly
    std::chrono::steady_clock::time_point m_nextPing{};  // UDP thread
    int m_fastPingsLeft = 0;                        // UDP thread
    static constexpr int CLOCK_PING_INTERVAL_MS = 1000;
    static constexpr int CLOCK_PING_BURST_MS = 200;
    static constexpr int CLOCK_PING_BURST = 5;

    std::atomic<uint32_t> m_reportedLatencyUs{0};

    // Frame accounting (UDP thread)
    std::atomic<bool> m_frameSeqReset{false};
    bool m_haveFrameSeq = false;
    uint32_t m_lastFrameSeq = 0;
    JitterEstimator m_jitter;

    mutable std::mutex m_senderMutex;
    SenderSample m_senderSample;
    std::chrono::steady_clock::time_point m_senderSampleTime{};
};
