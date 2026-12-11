// =============================================================================
// Protocol.h — External Display streaming protocol definitions (C++)
// =============================================================================
// C++ mirror of Protocol.swift. Same wire format, same constants.
//
// Wire format (28 bytes header):
//   Magic(4) | Version(1) | Type(1) | Flags(2) |
//   Sequence(4) | Timestamp(8) | PayloadLen(4) | CRC32(4)
//
// All multi-byte integers are little-endian on the wire.
//
// Version 2: every message after the handshake is AES-256-GCM encrypted
// (FLAG_ENCRYPTED, header = associated data, CRC field 0):
//   TCP: header | ciphertext | tag(16)                 nonce counter implicit
//   UDP: header | counter(8, big-endian) | ciphertext | tag
// See Security/SecureChannel.h and docs/PROTOCOL.md.
// =============================================================================

#pragma once

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace exdp {

// ── Constants ───────────────────────────────────────────────────────────────

constexpr uint32_t PROTOCOL_MAGIC   = 0x50445845;  // "EXDP" little-endian
constexpr uint8_t  PROTOCOL_VERSION = 0x02;
constexpr int      HEADER_SIZE      = 28;
constexpr uint16_t TCP_PORT         = 9876;
constexpr uint16_t UDP_PORT         = 9877;
constexpr int      MAX_FRAGMENT_PAYLOAD = 1340;  // 1400 - 28 header - 8 counter - 16 tag - 8 frag
constexpr int      UDP_COUNTER_SIZE = 8;
constexpr int      AEAD_TAG_SIZE    = 16;
constexpr int      PUBLIC_KEY_SIZE  = 65;        // P-256, X9.63 uncompressed (04 | X | Y)

// ── Message Types ───────────────────────────────────────────────────────────

enum class MessageType : uint8_t {
    // Control (TCP)
    Hello         = 0x01,
    Welcome       = 0x02,
    Who           = 0x03,   // Win → Mac: which Mac is this? (where discovery does not reach)
    IAm           = 0x04,   // Mac → Win: its ID, name and version (the records of KEY_EXCHANGE)
    StartStream   = 0x10,
    StopStream    = 0x11,
    Ping          = 0x20,
    Pong          = 0x21,
    KeyframeReq   = 0x30,
    QualityReport = 0x50,
    SenderStats   = 0x51,   // Mac → Win: sender performance, once per second
    RateFeedback  = 0x52,   // Win → Mac: queuing delay and received rate, every 100 ms (step 6)
    InputEvent    = 0x60,
    ClipboardData = 0x70,
    KeyExchange   = 0x80,   // Mac → Win: handshake mode + Mac's ephemeral key
    PairConfirm   = 0x81,   // Win → Mac: HMAC over the handshake transcript
    PairAccept    = 0x82,   // Mac → Win: Mac's HMAC; encryption starts after it
    PairReject    = 0x83,   // Mac → Win: handshake refused (reason)
    KeyReveal     = 0x84,   // Win → Mac: our ephemeral key (committed in HELLO)
    PasswordShare = 0x85,   // Both: a share of the password exchange (Security/PasswordPairing.h)
    ReceiverCaps  = 0x90,   // Win → Mac: what this receiver can do (ReceiverCapsPayload)
    CursorShape   = 0x91,   // Mac → Win: pointer image, when it changes
    CursorPosition = 0x92,  // Mac → Win: pointer moved on the Mac
    DisplayState  = 0x93,   // Mac → Win: the display is shown on another PC, moved, or free (D4)
    TakeDisplay   = 0x94,   // Win → Mac: move the display here (D4; the user pressed Enter)
    Permissions   = 0x95,   // Mac → Win: what this PC may do (D6)
    Access        = 0x96,   // Mac → Win: the Mac's user is asked whether this PC may connect, or said no (D6)
    Forgotten     = 0x97,   // Mac → Win: the Mac removed this PC (D6)
    ControlRequest = 0x98,  // Win → Mac: this PC's user pressed F9: the mouse and keyboard, please (SCREENS.md S3)
    ControlState  = 0x99,   // Mac → Win: who has the mouse and keyboard; what became of F9 (S3)
    ScreenList    = 0x9A,   // Mac → Win: the screens this PC may watch (SCREENS.md S4)
    WatchRequest  = 0x9B,   // Win → Mac: show that screen here (0: this PC's own) (S4)
    WatchState    = 0x9C,   // Mac → Win: the screen this PC shows; what became of its request (S4)
    ScreenWatchers = 0x9D,  // Mac → Win: the PCs that watch this PC's screen (S4)
    Disconnect    = 0xFF,

    // Data (UDP)
    VideoFrame    = 0x40,
    VideoFragment = 0x41,
    VideoParity   = 0x42,   // XOR of a group of fragments: rebuilds a lost one (step 5)
};

// ── Flags ───────────────────────────────────────────────────────────────────

enum MessageFlags : uint16_t {
    FLAG_NONE     = 0,
    FLAG_KEYFRAME = 1 << 0,
    FLAG_TIMING   = 1 << 1,   // video: reassembled frame starts with FrameTimingPrefix
    FLAG_ENCRYPTED = 1 << 2,  // payload is AES-GCM sealed (protocol v2)
};

// ── Protocol Header (28 bytes) ─────────────────────────────────────────────

#pragma pack(push, 1)
struct ProtocolHeader {
    uint32_t magic       = PROTOCOL_MAGIC;
    uint8_t  version     = PROTOCOL_VERSION;
    uint8_t  type        = 0;
    uint16_t flags       = 0;
    uint32_t sequence    = 0;
    uint64_t timestamp   = 0;    // microseconds since stream start
    uint32_t payloadLength = 0;
    uint32_t crc32       = 0;
};
static_assert(sizeof(ProtocolHeader) == HEADER_SIZE, "Header must be 28 bytes");

// ── Fragment Header (8 bytes, inside VIDEO_FRAGMENT payload) ────────────────

struct FragmentHeader {
    uint32_t frameSequence = 0;   // Which frame this fragment belongs to
    uint16_t fragmentIndex = 0;   // 0-based index
    uint16_t fragmentTotal = 0;   // Total fragments
};
static_assert(sizeof(FragmentHeader) == 8, "Fragment header must be 8 bytes");

// ── Parity Header (16 bytes, inside VIDEO_PARITY payload; SMOOTHNESS.md step 5) ──
// Then the XOR of fragments groupIndex, groupIndex + groupCount, … each
// zero-padded to the longest. frameBytes gives the last fragment's length.

struct ParityHeader {
    uint32_t frameSequence = 0;
    uint16_t fragmentTotal = 0;
    uint16_t groupIndex = 0;
    uint16_t groupCount = 0;
    uint16_t reserved = 0;
    uint32_t frameBytes = 0;
};
static_assert(sizeof(ParityHeader) == 16, "Parity header must be 16 bytes");

// ── HELLO payload (162 bytes) ───────────────────────────────────────────────

struct HelloPayload {
    char     receiverName[64] = {};  // Null-terminated UTF-8
    uint16_t udpPort = UDP_PORT;
    char     deviceId[64] = {};      // Unique device identifier for pairing
    uint8_t  commitment[32] = {};    // SHA-256 of our ephemeral public key
};
static_assert(sizeof(HelloPayload) == 162, "HelloPayload must be 162 bytes");

// ── START_STREAM payload (20 bytes) ─────────────────────────────────────────

struct StartStreamPayload {
    uint32_t width   = 0;
    uint32_t height  = 0;
    uint32_t fps     = 60;
    uint32_t bitrate = 15000000;
    uint32_t codec   = 1;  // 1 = H.264
};

// ── QUALITY_REPORT payload (20 bytes, Windows → Mac) ───────────────────────────

struct QualityReportPayload {
    uint32_t packetLossPercent = 0;  // Loss × 100 (e.g. 350 = 3.50%)
    uint32_t rttMs = 0;              // Round-trip time in milliseconds (PING/PONG)
    uint32_t framesDropped = 0;      // Frames dropped since last report
    uint32_t queueDepth = 0;         // Current decode queue depth
    uint32_t latencyUs = 0;          // Avg capture→display latency (0 = unknown)
};
static_assert(sizeof(QualityReportPayload) == 20, "QualityReportPayload must be 20 bytes");

// ── Performance payloads (Phase 16) ─────────────────────────────────────────

/// Mac-side timestamps of one frame (Mac HostClock µs). Prefixes the frame
/// data of every packet flagged FLAG_TIMING; stripped before decoding.
struct FrameTimingPrefix {
    uint32_t frameSequence = 0;
    uint32_t flags = 0;              // TIMING_CAPTURE_VALID
    uint64_t captureUs = 0;          // frame was on screen (SCK displayTime)
    uint64_t encodeStartUs = 0;
    uint64_t encodeEndUs = 0;
    uint64_t sendUs = 0;             // packetization started
};
static_assert(sizeof(FrameTimingPrefix) == 40, "FrameTimingPrefix must be 40 bytes");
constexpr uint32_t TIMING_CAPTURE_VALID = 1 << 0;

/// SENDER_STATS payload (Mac → Windows, 32 bytes)
struct SenderStatsPayload {
    uint32_t captureFps100 = 0;      // × 100
    uint32_t encodeFps100 = 0;       // × 100
    uint32_t cpuPercent100 = 0;      // Mac process, % of all cores × 100
    uint32_t memoryMB = 0;
    uint32_t encoderKbps = 0;        // measured encoder output, last second
    uint32_t targetKbps = 0;
    uint32_t flags = 0;              // SENDER_HW_ENCODER
    uint32_t pacingSpreadUs = 0;     // a paced frame, first to last datagram (step 5; 0: not paced)
};
static_assert(sizeof(SenderStatsPayload) == 32, "SenderStatsPayload must be 32 bytes");
constexpr uint32_t SENDER_HW_ENCODER = 1 << 0;

// ── RATE_FEEDBACK payload (16 bytes, Windows → Mac, every 100 ms) ───────────
// docs/SMOOTHNESS.md, step 6 (Network/DelayMonitor.h)

struct RateFeedbackPayload {
    uint32_t queuingDelayUs = 0;     // median over 100 ms of (one-way delay − its 10 s minimum)
    uint32_t receivedKbps = 0;       // everything that arrived (fragments, parity), last 500 ms
    uint16_t lossPercent100 = 0;     // packets, last 500 ms
    uint8_t  state = 0;              // 0 normal (may rise), 1 hold, 2 overuse (lower now)
    uint8_t  samples = 0;            // frames behind the figure (0: no information)
    uint32_t linkKbps = 0;           // the last 100 ms if no frame got through without waiting
                                     // (the link was full: its capacity), else 0
};
static_assert(sizeof(RateFeedbackPayload) == 16, "RateFeedbackPayload must be 16 bytes");

// ── INPUT_EVENT payload (24 bytes, Windows → Mac) ─────────────────────────────

enum class InputEventType : uint8_t {
    MouseMove  = 1,
    MouseDown  = 2,
    MouseUp    = 3,
    Scroll     = 4,
    KeyDown    = 5,
    KeyUp      = 6,
};

enum InputModifiers : uint32_t {
    INPUT_MOD_NONE    = 0,
    INPUT_MOD_SHIFT   = 1 << 0,
    INPUT_MOD_CTRL    = 1 << 1,   // Maps to Cmd on Mac
    INPUT_MOD_ALT     = 1 << 2,   // Maps to Option on Mac
    INPUT_MOD_WIN     = 1 << 3,   // Maps to Ctrl on Mac
};

struct InputEventPayload {
    uint8_t  eventType  = 0;   // InputEventType
    uint8_t  button     = 0;   // 0=Left, 1=Right, 2=Middle
    uint16_t keyCode    = 0;   // Windows virtual key code
    uint32_t modifiers  = 0;   // InputModifiers bitmask
    float    x          = 0;   // Normalized X (0.0–1.0)
    float    y          = 0;   // Normalized Y (0.0–1.0)
    float    scrollDeltaX = 0; // Horizontal scroll; a move: pushed beyond the screen's edge (EdgePush.h)
    float    scrollDeltaY = 0; // Vertical scroll; a move: the same, downwards
};
static_assert(sizeof(InputEventPayload) == 24, "InputEventPayload must be 24 bytes");

// ── Handshake Payloads (protocol v2) ────────────────────────────────────────

enum HandshakeMode : uint8_t {
    HANDSHAKE_NEW_PAIRING = 0,   // verification code + approval on the Mac
    HANDSHAKE_PAIRED      = 1,   // stored pairing key mixed into the keys
    HANDSHAKE_PASSWORD    = 2,   // the Mac has a password: a new PC proves it knows it
                                 // (PASSWORD_SHARE), and is paired. Only to FEATURE_PASSWORD
};

/// KEY_EXCHANGE payload (Mac → Windows, 73 bytes)
struct KeyExchangePayload {
    uint8_t mode = 0;                      // HandshakeMode
    uint8_t reserved[7] = {};
    uint8_t publicKey[PUBLIC_KEY_SIZE] = {};
};
static_assert(sizeof(KeyExchangePayload) == 73, "KeyExchangePayload must be 73 bytes");

/// KEY_REVEAL payload (Windows → Mac, 65 bytes)
struct KeyRevealPayload {
    uint8_t publicKey[PUBLIC_KEY_SIZE] = {};
};

/// PAIR_CONFIRM payload (Windows → Mac, 32 bytes): HMAC(confirm-win, transcript)
struct PairConfirmPayload {
    uint8_t mac[32] = {};
};

/// PAIR_ACCEPT payload (Mac → Windows, 40 bytes): HMAC(confirm-mac, transcript)
struct PairAcceptPayload {
    uint8_t newlyPaired = 0;
    uint8_t reserved[7] = {};
    uint8_t mac[32] = {};
};
static_assert(sizeof(PairAcceptPayload) == 40, "PairAcceptPayload must be 40 bytes");

enum PairRejectReason : uint8_t {
    REJECT_GENERIC          = 0,
    REJECT_USER_REJECTED    = 1,   // the Mac user clicked Reject
    REJECT_UNKNOWN_DEVICE   = 2,   // stored keys differ: pair again
    REJECT_VERSION_MISMATCH = 3,   // update both apps
    REJECT_BAD_HANDSHAKE    = 4,
    REJECT_BUSY             = 5,   // another PC shows the display, or another PC pairs:
                                   // try again later (a 0.1.0 PC retries quietly)
    REJECT_PAIRING_CLOSED   = 6,   // an unknown PC outside the pairing time (D5): click
                                   // "Pair a new PC…" on the Mac first (a 0.1.0 PC retries quietly)
    REJECT_NOT_THIS_MAC     = 7,   // HELLO looked for another Mac (D8): an old address of the
                                   // one this PC wants; that Mac showed nothing
    REJECT_WRONG_PASSWORD   = 8,   // not the Mac's password
    REJECT_PASSWORD_PAUSED  = 9,   // too many wrong passwords: the Mac takes none for a while
};

/// PAIR_REJECT payload (Mac → Windows, 4 bytes)
struct PairRejectPayload {
    uint8_t reason = 0;
    uint8_t reserved[3] = {};
};

// ── Pointer (docs/SMOOTHNESS.md, step 1) ────────────────────────────────────

/// RECEIVER_CAPS payload (Windows → Mac, 20 bytes; 8 before SCREENS.md S2,
/// and a Mac before S2 reads only those; 28 with ReceiverCapsPlacement from a
/// second monitor's connection, S6). Sent once the session is encrypted, and
/// again whenever it changes.
struct ReceiverCapsPayload {
    uint32_t flags = 0;
    uint32_t refreshHz = 0;          // the screen showing the picture (step 7): the Mac streams
                                     // at most this many frames per second; 0 = unknown
    uint32_t pixelsWide = 0;         // S2: that screen in pixels, and its scale in percent
    uint32_t pixelsHigh = 0;         // (150 = 150 %): the Mac makes this PC's screen the
    uint32_t scalePercent = 0;       // same logical size. 0 = unknown
};
static_assert(sizeof(ReceiverCapsPayload) == 20, "ReceiverCapsPayload must be 20 bytes");
/// SCREENS.md S6: 8 more bytes after ReceiverCapsPayload from the connection
/// of a PC's second monitor (28 in all; a Mac before S6 reads the first 20):
/// where that monitor is next to the PC's first one. The Mac puts the second
/// screen there, so the pointer and dragged windows cross as on the PC.
struct ReceiverCapsPlacement {
    uint8_t side = 0;               // MONITOR_SIDE_*; 0 = not said
    uint8_t reserved[3] = {};
    int32_t offset = 0;             // along the shared edge, in the first monitor's points:
                                    // from its top (right, left) or its left (above, below)
};
static_assert(sizeof(ReceiverCapsPlacement) == 8, "ReceiverCapsPlacement must be 8 bytes");
constexpr uint8_t MONITOR_SIDE_RIGHT = 1;   // the second monitor is right of the first
constexpr uint8_t MONITOR_SIDE_LEFT  = 2;
constexpr uint8_t MONITOR_SIDE_ABOVE = 3;
constexpr uint8_t MONITOR_SIDE_BELOW = 4;
constexpr uint32_t CAP_LOCAL_CURSOR = 1 << 0;   // we draw the pointer: capture without it
constexpr uint32_t CAP_PARITY       = 1 << 1;   // send VIDEO_PARITY: we rebuild lost fragments (step 5)
constexpr uint32_t CAP_PACING       = 1 << 2;   // spread each frame's datagrams over ~1 ms (step 5)

/// CURSOR_SHAPE (Mac → Windows): this header, then width × height × 4 bytes
/// BGRA, premultiplied alpha, top row first
struct CursorShapeHeader {
    uint64_t shapeId  = 0;        // same image, same id
    uint16_t width    = 0;        // bitmap pixels (≤ MAX_CURSOR_SIDE)
    uint16_t height   = 0;
    uint16_t hotspotX = 0;        // from the top-left, bitmap pixels
    uint16_t hotspotY = 0;
    float    scale    = 1;        // stream pixels per bitmap pixel
    uint32_t reserved = 0;
};
static_assert(sizeof(CursorShapeHeader) == 24, "CursorShapeHeader must be 24 bytes");
constexpr int MAX_CURSOR_SIDE = 256;

/// CURSOR_POSITION payload (Mac → Windows, 12 bytes)
struct CursorPositionPayload {
    float    x = 0;               // 0…1 across the stream, as in INPUT_EVENT
    float    y = 0;
    uint32_t flags = 0;           // CURSOR_VISIBLE (else: on another Mac display)
};
static_assert(sizeof(CursorPositionPayload) == 12, "CursorPositionPayload must be 12 bytes");
constexpr uint32_t CURSOR_VISIBLE = 1 << 0;

// ── More than one PC (DEVICES.md D4) ────────────────────────────────────────

enum DisplayStateKind : uint8_t {
    DISPLAY_IN_USE   = 1,   // another PC shows the display: Enter moves it here
    DISPLAY_MOVED_TO = 2,   // it moved from here to another PC: Enter brings it back
    DISPLAY_FREE     = 3,   // the PC that showed it is gone: Enter shows it here
    DISPLAY_ASKING   = 4,   // this PC asked for it: the Mac's user decides (D6)
    DISPLAY_KEPT     = 5,   // the Mac's user kept it on the other PC (D6): Enter asks again
    DISPLAY_RECONNECTING = 6,   // kept for the PC that showed it, which lost its connection (D8):
                                // Enter shows it here instead
    // SCREENS.md S2, to a PC with HELLO feature bit 5:
    DISPLAY_OWN_SCREEN = 7,     // this PC shows a screen of its own; the name: the PC whose mouse
                                // and keyboard reach the Mac ("" = this one)
    DISPLAY_FULL = 8,           // the Mac shows all the screens it can; the name: the PCs that show them
};

/// DISPLAY_STATE payload (Mac → Windows, 68 bytes, only after authentication).
/// Sent to a PC that waits, connected, while another one shows the display.
struct DisplayStatePayload {
    uint8_t state = 0;            // DisplayStateKind
    uint8_t reserved[3] = {};
    char    otherName[64] = {};   // the other PC's name, UTF-8, NUL-padded ("" with DISPLAY_FREE)
};
static_assert(sizeof(DisplayStatePayload) == 68, "DisplayStatePayload must be 68 bytes");

// ── What each PC may do (DEVICES.md D6) ─────────────────────────────────────

/// PERMISSIONS payload (Mac → Windows, 8 bytes, only after authentication).
/// The Mac enforces it; this PC shows it and keeps its input and clipboard home.
struct PermissionsPayload {
    uint32_t flags = 0;           // PERM_*
    uint32_t reserved = 0;
};
static_assert(sizeof(PermissionsPayload) == 8, "PermissionsPayload must be 8 bytes");
constexpr uint32_t PERM_CONTROL   = 1 << 0;   // this PC's mouse and keyboard reach the Mac
constexpr uint32_t PERM_CLIPBOARD = 1 << 1;   // clipboard text, both ways

// ── One PC controls, the others watch (SCREENS.md S3) ──────────────────────

enum ControlStateKind : uint8_t {
    CONTROL_HERE    = 1,   // this PC has the Mac's mouse and keyboard
    CONTROL_OTHER   = 2,   // the PC named has them: F9 asks for them
    CONTROL_ASKING  = 3,   // this PC asked: the Mac's user decides (name: who has them)
    CONTROL_REFUSED = 4,   // the Mac's user kept them with the PC named, or did not answer
    CONTROL_AWAY    = 5,   // the PC named has them but lost its connection: F9 takes them at once
    CONTROL_NOBODY  = 6,   // no PC has them: F9 takes them
};

/// CONTROL_STATE payload (Mac → Windows, 68 bytes, only after authentication,
/// only to a PC with HELLO feature bit 6 that shows a screen): whenever it
/// changes, and as the answer to each CONTROL_REQUEST (which has no payload)
struct ControlStatePayload {
    uint8_t state = 0;            // ControlStateKind
    uint8_t reserved[3] = {};
    char    otherName[64] = {};   // the other PC's name, UTF-8, NUL-padded
};
static_assert(sizeof(ControlStatePayload) == 68, "ControlStatePayload must be 68 bytes");

// ── Watching another screen (SCREENS.md S4) ─────────────────────────────────

/// SCREEN_LIST (Mac → Windows, after authentication): this header, then
/// `count` ScreenListEntry. Sent to a PC with HELLO feature bit 7 that shows a
/// screen, whenever its list changes. Without SCREEN_LIST_MAY_WATCH: no screens.
struct ScreenListHeader {
    uint8_t count = 0;
    uint8_t flags = 0;            // SCREEN_LIST_MAY_WATCH
    uint8_t reserved[2] = {};
};
static_assert(sizeof(ScreenListHeader) == 4, "ScreenListHeader must be 4 bytes");
constexpr uint8_t SCREEN_LIST_MAY_WATCH = 1u << 0;   // this PC may watch other screens
constexpr size_t SCREEN_LIST_MAX = 16;

enum ScreenKind : uint8_t {
    SCREEN_KIND_PC  = 1,   // the screen of the PC named
    SCREEN_KIND_MAC = 2,   // the Mac's own screen (name: the Mac's)
};
constexpr uint8_t SCREEN_STATE_CONTROLS = 1u << 0;   // its PC has the mouse and keyboard
constexpr uint8_t SCREEN_STATE_WATCHING = 1u << 1;   // this PC watches it now

struct ScreenListEntry {
    uint32_t id = 0;              // the Mac's number for it (WATCH_REQUEST); 1: the Mac's own
    uint8_t  kind = 0;            // ScreenKind; a newer kind ends the list here
    uint8_t  state = 0;           // SCREEN_STATE_*
    uint8_t  watchers = 0;        // how many PCs watch it
    uint8_t  reserved = 0;
    uint16_t width = 0, height = 0;
    char     name[64] = {};       // UTF-8, NUL-padded
};
static_assert(sizeof(ScreenListEntry) == 76, "ScreenListEntry must be 76 bytes");

/// WATCH_REQUEST (Windows → Mac, 8 bytes): show that screen here; 0 = this PC's own
struct WatchRequestPayload {
    uint32_t screenId = 0;
    uint32_t reserved = 0;
};
static_assert(sizeof(WatchRequestPayload) == 8, "WatchRequestPayload must be 8 bytes");

enum WatchStateKind : uint8_t {
    WATCH_OWN         = 1,   // this PC shows its own screen
    WATCH_WATCHING    = 2,   // it shows the screen named (kind, id)
    WATCH_REFUSED     = 3,   // it may not watch other screens; with an id: it watched that one and shows its own again
    WATCH_GONE        = 4,   // the screen it watched went (its PC left): its own again
    WATCH_TOO_SLOW    = 5,   // its connection is far slower than the others' for that screen: its own again
    WATCH_UNAVAILABLE = 6,   // the answer: no such screen now, or one PC at a time; what it shows stays
};

/// WATCH_STATE (Mac → Windows, 72 bytes): the answer to each WATCH_REQUEST,
/// and whenever the Mac changes what this PC shows. START_STREAM with that
/// screen's size and a keyframe follow.
struct WatchStatePayload {
    uint8_t  state = 0;           // WatchStateKind
    uint8_t  kind = 0;            // ScreenKind of the screen named
    uint8_t  reserved[2] = {};
    uint32_t screenId = 0;
    char     name[64] = {};
};
static_assert(sizeof(WatchStatePayload) == 72, "WatchStatePayload must be 72 bytes");

/// SCREEN_WATCHERS (Mac → Windows): who watches this PC's screen. This header,
/// then min(count, 4) names of 64 bytes.
struct ScreenWatchersHeader {
    uint8_t count = 0;            // how many PCs watch it; 0: nobody
    uint8_t reserved[3] = {};
};
static_assert(sizeof(ScreenWatchersHeader) == 4, "ScreenWatchersHeader must be 4 bytes");
constexpr size_t SCREEN_WATCHERS_NAMES = 4;

enum AccessState : uint8_t {
    ACCESS_WAITING = 1,   // the Mac's user is asked whether this PC may connect
    ACCESS_REFUSED = 2,   // they said no (or did not answer): the Mac closes the connection
    ACCESS_STOPPED = 3,   // SCREENS.md S5, to a PC with HELLO feature bit 8: the Mac's user stopped
                          // this PC's screen; the Mac closes the connection, Enter connects again
};

/// ACCESS payload (Mac → Windows, 4 bytes, only after authentication)
struct AccessPayload {
    uint8_t state = 0;            // AccessState
    uint8_t reserved[3] = {};
};
static_assert(sizeof(AccessPayload) == 4, "AccessPayload must be 4 bytes");

#pragma pack(pop)

// ── CRC32 ───────────────────────────────────────────────────────────────────

inline uint32_t computeCRC32(const void* data, size_t length) {
    // Generate CRC32 table at first call (IEEE 802.3 polynomial)
    static uint32_t table[256] = {};
    static bool tableReady = false;
    if (!tableReady) {
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t crc = i;
            for (int j = 0; j < 8; j++) {
                crc = (crc & 1) ? (0xEDB88320 ^ (crc >> 1)) : (crc >> 1);
            }
            table[i] = crc;
        }
        tableReady = true;
    }

    auto bytes = static_cast<const uint8_t*>(data);
    uint32_t crc = 0xFFFFFFFF;
    for (size_t i = 0; i < length; i++) {
        crc = (crc >> 8) ^ table[(crc ^ bytes[i]) & 0xFF];
    }
    return crc ^ 0xFFFFFFFF;
}

// ── Header Helpers ──────────────────────────────────────────────────────────

/// Build a complete message (header + payload) ready for sending
inline std::vector<uint8_t> buildMessage(
    MessageType type,
    uint16_t flags,
    uint32_t sequence,
    uint64_t timestamp,
    const void* payload,
    uint32_t payloadLen
) {
    std::vector<uint8_t> msg(HEADER_SIZE + payloadLen);

    ProtocolHeader hdr;
    hdr.type = static_cast<uint8_t>(type);
    hdr.flags = flags;
    hdr.sequence = sequence;
    hdr.timestamp = timestamp;
    hdr.payloadLength = payloadLen;
    hdr.crc32 = 0;

    // Copy header
    std::memcpy(msg.data(), &hdr, HEADER_SIZE);

    // Copy payload
    if (payload && payloadLen > 0) {
        std::memcpy(msg.data() + HEADER_SIZE, payload, payloadLen);
    }

    // Compute CRC over entire message (with crc field = 0)
    uint32_t crc = computeCRC32(msg.data(), msg.size());
    std::memcpy(msg.data() + 24, &crc, 4);  // Offset 24 = CRC32 field

    return msg;
}

/// Parse a protocol header from raw bytes. Returns true if valid.
inline bool parseHeader(const void* data, size_t length, ProtocolHeader& out) {
    if (length < HEADER_SIZE) return false;
    std::memcpy(&out, data, HEADER_SIZE);
    return out.magic == PROTOCOL_MAGIC;
}

// ── Before the proof (DEVICES.md D9; the Mac's rules are in Protocol.swift) ──

/// A message before the session is proven is part of the handshake: small
/// (the Mac's limit too; after the proof 4 MB, for the clipboard)
constexpr uint32_t MAX_HANDSHAKE_PAYLOAD = 4096;

/// From a Mac that has not proven who it is: the handshake and keepalives.
/// Anything else (an unknown type too) ends the connection.
inline bool AllowedBeforeProof(uint8_t type) {
    switch (static_cast<MessageType>(type)) {
        case MessageType::KeyExchange:
        case MessageType::IAm:
        case MessageType::PasswordShare:
        case MessageType::PairAccept:
        case MessageType::PairReject:
        case MessageType::Ping:
        case MessageType::Pong:
        case MessageType::Disconnect:
            return true;
        default:
            return false;
    }
}

/// What this PC sends unencrypted, before PAIR_ACCEPT: the handshake and
/// keepalives; never input, clipboard or anything else
inline bool PlaintextAllowed(MessageType type) {
    switch (type) {
        case MessageType::Hello:
        case MessageType::Who:
        case MessageType::KeyReveal:
        case MessageType::PasswordShare:
        case MessageType::PairConfirm:
        case MessageType::Ping:
        case MessageType::Pong:
        case MessageType::Disconnect:
            return true;
        default:
            return false;
    }
}

} // namespace exdp
