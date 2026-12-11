// =============================================================================
// IdentityTests.cpp — Who is who (DEVICES.md D2; the second monitor, SCREENS.md S6)
// =============================================================================
// Handshake extensions (the bytes mac-sender/Tests/IdentityTests.swift checks
// too), hostile records, names on screen, Mac IDs, receiver-settings.txt and
// the text inside pairing.dat, including files written by 0.1.0.
// Portable (no Windows headers): builds with MSVC and with clang/gcc anywhere.
// =============================================================================

#include "App/Settings.h"
#include "Network/HandshakeExtension.h"
#include "Network/Protocol.h"
#include "Security/PairingRecord.h"

#include <cstdio>
#include <cstdlib>
#include <random>
#include <string>
#include <vector>

static int gChecks = 0, gFailures = 0;
#define CHECK(cond) do { gChecks++; if (!(cond)) { gFailures++; \
    std::printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } } while (0)

using namespace exdp;

static std::vector<uint8_t> Hex(const std::string& hex) {
    std::vector<uint8_t> out;
    for (size_t i = 0; i + 1 < hex.size(); i += 2) {
        out.push_back(static_cast<uint8_t>(std::strtol(hex.substr(i, 2).c_str(), nullptr, 16)));
    }
    return out;
}

static std::string ToHex(const std::vector<uint8_t>& bytes) {
    static const char digits[] = "0123456789abcdef";
    std::string out;
    for (uint8_t b : bytes) {
        out += digits[b >> 4];
        out += digits[b & 15];
    }
    return out;
}

static bool ParseMac(const std::vector<uint8_t>& bytes, MacIdentity& out) {
    return ParseKeyExchangeExtension(bytes.data(), bytes.size(), out);
}

static const char* kHelloExtension = "0105302e322e30020401000000";
static const char* kMacExtension =
    "0105302e322e300310000102030405060708090a0b0c0d0e0f040c416c6966e2809973204d6163";

static void TestSharedBytes() {
    std::printf("Extension bytes: the same as the Mac's (and an independent computation)\n");
    HelloExtension hello;
    hello.appVersion = "0.2.0";
    hello.features = FEATURE_MAC_IDENTITY;
    CHECK(ToHex(EncodeHelloExtension(hello)) == kHelloExtension);
    // The feature bits as the Mac reads them (D4, D6)
    CHECK(FEATURE_DISPLAY_HANDOFF == 2 && FEATURE_DEVICE_RIGHTS == 4 && FEATURE_GOODBYE == 8);

    MacIdentity mac;
    mac.hasId = true;
    for (size_t i = 0; i < MAC_ID_SIZE; i++) mac.id[i] = static_cast<uint8_t>(i);
    mac.name = "Alif\xE2\x80\x99s Mac";   // a curly apostrophe, as macOS writes computer names
    mac.appVersion = "0.2.0";
    CHECK(ToHex(EncodeKeyExchangeExtension(mac)) == kMacExtension);

    // And back
    HelloExtension readHello;
    const std::vector<uint8_t> helloBytes = Hex(kHelloExtension);
    CHECK(ParseHelloExtension(helloBytes.data(), helloBytes.size(), readHello));
    CHECK(readHello.appVersion == "0.2.0" && readHello.features == FEATURE_MAC_IDENTITY);
    MacIdentity read;
    CHECK(ParseMac(Hex(kMacExtension), read));
    CHECK(read.hasId && read.id == mac.id && read.name == mac.name && read.appVersion == "0.2.0");
    CHECK(MacIdToHex(read.id) == "000102030405060708090a0b0c0d0e0f");

    // Nothing said: valid, empty
    MacIdentity none;
    CHECK(ParseKeyExchangeExtension(nullptr, 0, none) && !none.hasId && none.name.empty());
}

/// D8: the Mac a PC is looking for, in HELLO (IdentityTests.swift has the same bytes)
static void TestWantedMac() {
    std::printf("The Mac a PC looks for (D8): the same bytes as the Mac's\n");
    static const char* kWanted = "0105302e322e3002041f0000000510000102030405060708090a0b0c0d0e0f";
    HelloExtension hello;
    hello.appVersion = "0.2.0";
    hello.features = 0x1F;
    hello.hasWantedMac = true;
    for (size_t i = 0; i < MAC_ID_SIZE; i++) hello.wantedMac[i] = static_cast<uint8_t>(i);
    CHECK(ToHex(EncodeHelloExtension(hello)) == kWanted);
    CHECK(FEATURE_KEPT_DISPLAY == 16);
    CHECK(FEATURE_OWN_SCREEN == 32);   // SCREENS.md S2 (ScreenPlanTests.swift: the same)
    CHECK(FEATURE_CONTROL == 64);      // SCREENS.md S3 (ControlTests.swift: the same)
    CHECK(FEATURE_WATCH == 128);       // SCREENS.md S4 (WatchTests.swift: the same)
    CHECK(FEATURE_HUB == 256);         // SCREENS.md S5 (HubTests.swift: the same)
    HelloExtension read;
    const std::vector<uint8_t> bytes = Hex(kWanted);
    CHECK(ParseHelloExtension(bytes.data(), bytes.size(), read));
    CHECK(read.hasWantedMac && read.wantedMac == hello.wantedMac && read.features == 0x1F && read.appVersion == "0.2.0");
    std::vector<uint8_t> shortId = { 0x05, 15 };
    shortId.resize(17, 0);
    CHECK(!ParseHelloExtension(shortId.data(), shortId.size(), read));   // 15 bytes
    std::vector<uint8_t> twice = { 0x05, 16 };
    twice.resize(18, 0);
    twice.push_back(0x05);
    twice.push_back(16);
    twice.resize(36, 1);
    CHECK(!ParseHelloExtension(twice.data(), twice.size(), read));      // twice
    // No Mac named (a typed address): no record, the bytes of D2
    HelloExtension plain;
    plain.appVersion = "0.2.0";
    plain.features = FEATURE_MAC_IDENTITY;
    CHECK(ToHex(EncodeHelloExtension(plain)) == kHelloExtension);
    CHECK(exdp::REJECT_NOT_THIS_MAC == 7 && exdp::DISPLAY_RECONNECTING == 6);
}

/// SCREENS.md S6: a PC's second monitor in HELLO, a Mac that takes it in
/// KEY_EXCHANGE (TwoMonitorTests.swift has the same bytes)
static void TestSecondMonitorRecords() {
    std::printf("Second monitor (S6): the same bytes as the Mac's\n");
    static const char* kHello = "0105302e322e30" "0204ff010000" "060101";
    HelloExtension hello;
    hello.appVersion = "0.2.0";
    hello.features = 0x1FF;
    hello.monitor = 1;
    CHECK(ToHex(EncodeHelloExtension(hello)) == kHello);
    HelloExtension readHello;
    std::vector<uint8_t> bytes = Hex(kHello);
    CHECK(ParseHelloExtension(bytes.data(), bytes.size(), readHello) && readHello.monitor == 1 && readHello.features == 0x1FF);
    hello.monitor = 0;   // its first monitor: no record, as before S6
    CHECK(ToHex(EncodeHelloExtension(hello)) == "0105302e322e30" "0204ff010000");
    std::vector<uint8_t> wrong = { 0x06, 2, 1, 0 };
    CHECK(!ParseHelloExtension(wrong.data(), wrong.size(), readHello));   // a wrong length: invalid

    static const char* kMac = "0105302e322e30" "0310" "07070707070707070707070707070707" "040653747564696f" "070401000000";
    MacIdentity mac;
    mac.hasId = true;
    mac.id.fill(7);
    mac.name = "Studio";
    mac.appVersion = "0.2.0";
    mac.features = MAC_FEATURE_SECOND_MONITOR;
    CHECK(MAC_FEATURE_SECOND_MONITOR == 1);
    CHECK(ToHex(EncodeKeyExchangeExtension(mac)) == kMac);
    MacIdentity read;
    CHECK(ParseMac(Hex(kMac), read) && read.features == MAC_FEATURE_SECOND_MONITOR && read.name == "Studio");
    // A Mac before S6 says nothing: no feature
    mac.features = 0;
    CHECK(ParseMac(EncodeKeyExchangeExtension(mac), read) && read.features == 0);
    CHECK(!ParseMac({ 0x07, 3, 1, 0, 0 }, read));                        // 3 bytes: invalid
    CHECK(ParseMac({ 0x07, 4, 3, 0, 0, 0 }, read) && read.features == 3); // later bits are kept
}

static void TestHostileRecords() {
    std::printf("Hostile extensions: cut, repeated, wrong lengths, bad UTF-8, random bytes\n");
    MacIdentity mac;
    CHECK(!ParseMac({ 0x03 }, mac));                                   // a record header cut short
    CHECK(!ParseMac({ 0x03, 16, 1, 2 }, mac));                         // a value cut short
    std::vector<uint8_t> shortId = { 0x03, 15 };
    shortId.resize(17, 0);
    CHECK(!ParseMac(shortId, mac));                                    // an ID of 15 bytes
    CHECK(!ParseMac({ 0x04, 2, 0xC3, 0x28 }, mac));                    // not UTF-8
    CHECK(!ParseMac({ 0x04, 2, 0xC0, 0x80 }, mac));                    // an overlong NUL
    CHECK(!ParseMac({ 0x04, 3, 0xED, 0xA0, 0x80 }, mac));              // a lone surrogate
    CHECK(!ParseMac({ 0x04, 4, 0xF4, 0x90, 0x80, 0x80 }, mac));        // beyond U+10FFFF
    CHECK(!ParseMac({ 0x04, 0 }, mac));                                // an empty name
    std::vector<uint8_t> longName = { 0x04, 64 };
    longName.resize(66, 'A');
    CHECK(!ParseMac(longName, mac));                                   // 64 bytes
    CHECK(!ParseMac({ 0x04, 1, 'A', 0x04, 1, 'B' }, mac));             // a name twice
    std::vector<uint8_t> twoIds = { 0x03, 16 };
    twoIds.resize(18, 0);
    twoIds.push_back(0x03);
    twoIds.push_back(16);
    twoIds.resize(36, 1);
    CHECK(!ParseMac(twoIds, mac));                                     // two IDs
    CHECK(ParseMac(std::vector<uint8_t>(twoIds.begin(), twoIds.begin() + 18), mac) && mac.hasId);   // one is fine
    CHECK(ParseMac({ 0x7F, 3, 1, 2, 3, 0x04, 1, 'A' }, mac) && mac.name == "A");           // later records skipped

    HelloExtension hello;
    const uint8_t badFeatures[] = { 0x02, 3, 1, 0, 0 };
    CHECK(!ParseHelloExtension(badFeatures, sizeof(badFeatures), hello));
    const uint8_t cutAfterRecord[] = { 0x02, 4, 1, 0, 0, 0, 0x01 };
    CHECK(!ParseHelloExtension(cutAfterRecord, sizeof(cutAfterRecord), hello));

    // Cut anywhere: invalid, or valid with the records before the cut only
    const std::vector<uint8_t> full = Hex(kMacExtension);
    bool everyCutSafe = true;
    for (size_t length = 0; length < full.size(); length++) {
        MacIdentity cut;
        if (!ParseKeyExchangeExtension(full.data(), length, cut)) continue;
        MacIdentity whole;
        ParseMac(full, whole);
        if ((cut.hasId && cut.id != whole.id) || (!cut.name.empty() && cut.name != whole.name)) everyCutSafe = false;
    }
    CHECK(everyCutSafe);

    // Random bytes: no crash, never more than the limits
    std::mt19937 random(2026);
    bool withinLimits = true;
    for (int i = 0; i < 5000; i++) {
        std::vector<uint8_t> bytes(random() % 90);
        for (uint8_t& b : bytes) b = static_cast<uint8_t>(random());
        if (i % 3 == 0 && !bytes.empty()) bytes[0] = static_cast<uint8_t>(1 + random() % 4);   // a known type
        MacIdentity any;
        if (ParseKeyExchangeExtension(bytes.data(), bytes.size(), any)) {
            if (any.name.size() > MAX_NAME_BYTES || any.appVersion.size() > MAX_VERSION_BYTES ||
                !IsValidUtf8(any.name)) {
                withinLimits = false;
            }
        }
        HelloExtension anyHello;
        ParseHelloExtension(bytes.data(), bytes.size(), anyHello);
    }
    CHECK(withinLimits);
}

static void TestNames() {
    std::printf("Names on screen: control and direction characters, spaces, length, bad UTF-8\n");
    CHECK(SanitizeName("  Alif\xE2\x80\x99s\tMac  ") == "Alif\xE2\x80\x99s Mac");
    CHECK(SanitizeName("Studio\xE2\x80\xAE" "caM") == "StudiocaM");                // U+202E: no direction tricks
    CHECK(SanitizeName(std::string("a\0b", 3) + "\xC2\x85" "c\xE2\x80\x8B" "d\xEF\xBB\xBF") == "abcd");
    CHECK(SanitizeName("Two   spaces\r\n\r\nand lines") == "Two spaces and lines");
    CHECK(SanitizeName("caf\xC3") == "caf\xEF\xBF\xBD");                           // cut UTF-8 → U+FFFD
    CHECK(SanitizeName("\xFF\xFE") == "\xEF\xBF\xBD\xEF\xBF\xBD");
    std::string accents;
    for (int i = 0; i < 40; i++) accents += "\xC3\xA9";                             // é: 2 bytes each
    CHECK(SanitizeName(accents).size() == 62);                                       // cut between characters
    CHECK(SanitizeName(accents, 5).size() == 4);
    CHECK(SanitizeName("\n \t").empty());
    CHECK(SanitizeName("\xF0\x9F\x91\xA9\xE2\x80\x8D\xF0\x9F\x92\xBB Studio") ==
          "\xF0\x9F\x91\xA9\xE2\x80\x8D\xF0\x9F\x92\xBB Studio");                    // emoji with a joiner stay
    CHECK(IsValidUtf8("Alif\xE2\x80\x99s") && !IsValidUtf8("\xE2\x80") && !IsValidUtf8("\xC1\xBF"));

    MacId id;
    CHECK(MacIdFromHex("000102030405060708090A0B0C0D0E0F", id) && MacIdToHex(id) == "000102030405060708090a0b0c0d0e0f");
    CHECK(!MacIdFromHex("000102030405060708090a0b0c0d0e0", id));                     // 31 digits
    CHECK(!MacIdFromHex("000102030405060708090a0b0c0d0e0g", id));
    CHECK(!MacIdFromHex("", id));
}

static void TestSettings() {
    std::printf("receiver-settings.txt: 0.1.0's file, new keys, lines kept, values on one line\n");
    // 0.1.0 wrote one line
    ReceiverSettings old = ParseSettings("last_mac=ExternalDisplay-Studio\n");
    CHECK(old.lastMacName == "ExternalDisplay-Studio" && old.lastMacId.empty() && old.pcName.empty());

    ReceiverSettings s = ParseSettings("last_mac=ExternalDisplay-Studio\r\nlast_mac_id=000102030405060708090A0B0C0D0E0F\n"
                                       "pc_name=  Desk PC\n# a comment\nfuture_key=1\n\n");
    CHECK(s.lastMacId == "000102030405060708090a0b0c0d0e0f" && s.pcName == "Desk PC");
    CHECK(s.otherLines.size() == 2 && s.otherLines[1] == "future_key=1");
    CHECK(ParseSettings("last_mac_id=nothex\n").lastMacId.empty());

    // Written back: what this version does not know survives
    const ReceiverSettings again = ParseSettings(FormatSettings(s));
    CHECK(again.lastMacName == s.lastMacName && again.lastMacId == s.lastMacId && again.pcName == s.pcName &&
          again.otherLines == s.otherLines);
    // A value cannot add a line
    ReceiverSettings sneaky;
    sneaky.pcName = "PC\nlast_mac=evil";
    CHECK(ParseSettings(FormatSettings(sneaky)).lastMacName.empty());

    // A file on disk
    const std::string path = "identity-test-settings.txt";
    std::remove(path.c_str());
    CHECK(LoadSettings(path).lastMacName.empty());                                  // missing: defaults
    CHECK(SaveSettings(path, s));
    CHECK(LoadSettings(path).lastMacId == s.lastMacId);
    std::remove(path.c_str());

    // S6: F10's second screen, remembered; off when the line is missing or not 1
    CHECK(!s.secondScreen && !ParseSettings("second_screen=0\n").secondScreen &&
          !ParseSettings("second_screen=yes\n").secondScreen);
    ReceiverSettings two = s;
    two.secondScreen = true;
    const std::string written = FormatSettings(two);
    CHECK(written.find("second_screen=1\n") != std::string::npos);
    CHECK(ParseSettings(written).secondScreen && ParseSettings(written).otherLines == s.otherLines);
    CHECK(FormatSettings(s).find("second_screen") == std::string::npos);
}

static void TestPairingRecord() {
    std::printf("pairing.dat: a 0.1.0 file still opens, a new one still opens in 0.1.0\n");
    const std::string key = "5bff0878890e156a7b02ea0ae1f61ae32d9780e7c1625e3861154acea9c9c807";
    PairingRecord old;
    CHECK(ParsePairingRecord("SERVER=Mac at 192.168.1.5\nKEY=" + key + "\n", old));
    CHECK(old.macName == "Mac at 192.168.1.5" && old.macId.empty() && old.key.size() == 32 && old.key[0] == 0x5b);

    PairingRecord record;
    record.macName = "Studio";
    record.macId = "000102030405060708090a0b0c0d0e0f";
    record.key = old.key;
    const std::string text = FormatPairingRecord(record);
    CHECK(text == "SERVER=Studio\nMAC_ID=000102030405060708090a0b0c0d0e0f\nKEY=" + key + "\n");
    PairingRecord back;
    CHECK(ParsePairingRecord(text, back) && back.macName == "Studio" && back.macId == record.macId &&
          back.key == record.key);

    // How 0.1.0 read it: SERVER and KEY lines, nothing else
    std::string server, keyHex;
    size_t start = 0;
    while (start < text.size()) {
        const size_t end = text.find('\n', start);
        const std::string line = text.substr(start, end - start);
        if (line.rfind("SERVER=", 0) == 0) server = line.substr(7);
        else if (line.rfind("KEY=", 0) == 0) keyHex = line.substr(4);
        start = end + 1;
    }
    CHECK(server == "Studio" && keyHex == key);

    PairingRecord bad;
    CHECK(!ParsePairingRecord("SERVER=x\nKEY=abc\n", bad));
    CHECK(!ParsePairingRecord("SERVER=x\nKEY=" + std::string(63, 'a') + "z\n", bad));
    CHECK(ParsePairingRecord("SERVER=x\nMAC_ID=short\nKEY=" + key + "\n", bad) && bad.macId.empty());
}

int main() {
    TestSharedBytes();
    TestWantedMac();
    TestSecondMonitorRecords();
    TestHostileRecords();
    TestNames();
    TestSettings();
    TestPairingRecord();
    std::printf("\n%d checks, %d failed\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
