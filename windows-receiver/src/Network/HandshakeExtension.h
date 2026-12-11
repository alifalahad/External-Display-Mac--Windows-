#pragma once
// =============================================================================
// HandshakeExtension.h — Who is on the other side (DEVICES.md D2; portable)
// =============================================================================
// Protocol 2 grows without a version bump (docs/PROTOCOL.md, "Handshake
// extensions"):
//   - a PC from D2 on appends an extension to HELLO (162 bytes before);
//   - a Mac from D2 on always sets KX_FLAG_EXTENSIONS in KEY_EXCHANGE's first
//     reserved byte, and appends its ID and name when HELLO had an extension.
// Each side hashes exactly the bytes that crossed the network. A 0.1.0 Mac
// hashes the first 162 bytes of HELLO and sends no flag, so a new PC hashes
// those 162 too; a 0.1.0 PC sends no extension and so gets none. Whatever is
// changed, added or removed on the way gives the two sides different
// transcripts: the handshake fails.
//
// An extension is a list of records: type (1 byte), length (1 byte), value.
// Unknown types are skipped (and still hashed). A record cut short, a type
// given twice, a known type with a wrong length, or text that is not UTF-8
// makes the whole extension invalid.
// =============================================================================

#include <array>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace exdp {

/// KEY_EXCHANGE reserved[0], bit 0: this Mac reads HELLO extensions
constexpr uint8_t KX_FLAG_EXTENSIONS = 0x01;

enum ExtensionType : uint8_t {
    EXT_APP_VERSION = 0x01,   // HELLO and KEY_EXCHANGE: UTF-8, 1–32 bytes ("0.2.0")
    EXT_FEATURES    = 0x02,   // HELLO: u32 little-endian, FEATURE_*
    EXT_MAC_ID      = 0x03,   // KEY_EXCHANGE: 16 bytes, random, created once on the Mac
    EXT_NAME        = 0x04,   // KEY_EXCHANGE: UTF-8, 1–63 bytes, the name chosen on the Mac
    EXT_WANTED_MAC  = 0x05,   // HELLO: 16 bytes, the Mac this PC is looking for (D8): another
                              // Mac answers PAIR_REJECT "not this Mac" and shows nothing
    EXT_MONITOR     = 0x06,   // HELLO: 1 byte, 1 = this connection shows the PC's second
                              // monitor (SCREENS.md S6); left out for the first
    EXT_MAC_FEATURES = 0x07,  // KEY_EXCHANGE: u32 little-endian, MAC_FEATURE_* (S6)
};

/// KEY_EXCHANGE macFeatures: this Mac takes a second connection from a PC as
/// that PC's second monitor (HELLO monitor = 1): a screen of its own, beside
/// the first (SCREENS.md S6). A Mac before S6 would take that connection for
/// the same PC again and let it replace the first: a PC opens it only to a
/// Mac that says this, in a handshake that was proven.
constexpr uint32_t MAC_FEATURE_SECOND_MONITOR = 1u << 0;
/// I_AM and KEY_EXCHANGE macFeatures: a new PC may pair with this Mac's password
constexpr uint32_t MAC_FEATURE_PASSWORD = 1u << 1;

/// HELLO: send the Mac's ID and name in KEY_EXCHANGE
constexpr uint32_t FEATURE_MAC_IDENTITY = 1u << 0;
/// HELLO: this PC can wait, connected, while another PC shows the display,
/// and take it when its user asks (DISPLAY_STATE, TAKE_DISPLAY; D4)
constexpr uint32_t FEATURE_DISPLAY_HANDOFF = 1u << 1;
/// HELLO: this PC reads PERMISSIONS, ACCESS, FORGOTTEN and DISPLAY_STATE 4–5 (D6)
constexpr uint32_t FEATURE_DEVICE_RIGHTS = 1u << 2;
/// HELLO: this connection only asks the Mac to forget this PC (D6). The Mac
/// acts on it only after this PC proved its key (it is in the transcript).
constexpr uint32_t FEATURE_GOODBYE = 1u << 3;
/// HELLO: this PC reads DISPLAY_STATE 6, "kept for a PC that lost its
/// connection" (D8), and sends DISCONNECT when its user ends the session
constexpr uint32_t FEATURE_KEPT_DISPLAY = 1u << 4;
/// HELLO: this PC shows a screen of its own on a Mac that makes one for each
/// PC: it says its screen's size in RECEIVER_CAPS and reads DISPLAY_STATE 7
/// and 8 (SCREENS.md S2)
constexpr uint32_t FEATURE_OWN_SCREEN = 1u << 5;
/// HELLO: this PC asks for the Mac's mouse and keyboard with F9
/// (CONTROL_REQUEST) and reads CONTROL_STATE (SCREENS.md S3)
constexpr uint32_t FEATURE_CONTROL = 1u << 6;
/// HELLO: this PC may watch other screens (SCREEN_LIST, WATCH_REQUEST,
/// WATCH_STATE) and shows who watches its own (SCREEN_WATCHERS; SCREENS.md S4).
/// The Mac lists only the screens of PCs that say so: their users are told.
constexpr uint32_t FEATURE_WATCH = 1u << 7;
/// HELLO: this PC reads ACCESS 3, "the Mac's user stopped this PC's screen",
/// and connects again only when its user asks (SCREENS.md S5)
constexpr uint32_t FEATURE_HUB = 1u << 8;
/// HELLO: this PC can pair with the Mac's password (KEY_EXCHANGE mode 2, PASSWORD_SHARE)
constexpr uint32_t FEATURE_PASSWORD = 1u << 9;

constexpr size_t MAC_ID_SIZE = 16;
constexpr size_t MAX_NAME_BYTES = 63;      // as HELLO's 64-byte name field
constexpr size_t MAX_VERSION_BYTES = 32;

using MacId = std::array<uint8_t, MAC_ID_SIZE>;

struct HelloExtension {
    std::string appVersion;
    uint32_t features = 0;
    bool hasWantedMac = false;   // D8: the ID of the Mac this PC wants (its list, its records)
    MacId wantedMac{};
    uint8_t monitor = 0;         // S6: 1 = the PC's second monitor (only 0 and 1 are sent)
};

/// What a Mac says about itself in KEY_EXCHANGE. Only a claim until the
/// handshake verified (PAIR_ACCEPT); the name is shown after SanitizeName.
struct MacIdentity {
    bool hasId = false;
    MacId id{};
    std::string name;
    std::string appVersion;
    uint32_t features = 0;       // S6: MAC_FEATURE_*
};

std::vector<uint8_t> EncodeHelloExtension(const HelloExtension& ext);
bool ParseHelloExtension(const uint8_t* data, size_t length, HelloExtension& out);

std::vector<uint8_t> EncodeKeyExchangeExtension(const MacIdentity& mac);
/// False when invalid (see the top of this file). Missing records stay empty.
bool ParseKeyExchangeExtension(const uint8_t* data, size_t length, MacIdentity& out);

/// Strict UTF-8: no overlong forms, no surrogates, nothing above U+10FFFF
bool IsValidUtf8(const std::string& text);

/// A name for the screen: invalid UTF-8 becomes U+FFFD; tabs and line breaks
/// become spaces; other control characters and the ones that change the
/// writing direction (which could make "caM s'ecilA" read as another name)
/// are removed; no spaces at either end; at most maxBytes of UTF-8, cut
/// between characters. May return "".
std::string SanitizeName(const std::string& text, size_t maxBytes = MAX_NAME_BYTES);

/// 32 lower-case hex digits
std::string MacIdToHex(const MacId& id);
/// Exactly 32 hex digits (either case)
bool MacIdFromHex(const std::string& hex, MacId& out);

} // namespace exdp
