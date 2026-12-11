// =============================================================================
// SecurityTests.cpp — Rows of the threat table that a unit test can settle
// (DEVICES.md D9; docs/SECURITY.md)
// =============================================================================
//   - before a Mac proved who it is, only the handshake: the same six types
//     the Mac accepts from a PC, and nothing but those six is ever sent in
//     plaintext (the Mac's AttackTests.swift checks the mirror image)
//   - every byte of HELLO, KEY_EXCHANGE and KEY_REVEAL is in the transcript:
//     one bit changed anywhere gives other keys. The parts are not framed by
//     their lengths (0.1.0 hashes them so), but a record moved from HELLO to
//     KEY_EXCHANGE moves the Mac's key out of place: no keys can be agreed
//   - receiver.log and security.log never grow past their limit, also while
//     the app runs; what a stranger can repeat is written once per interval,
//     and the keys for that cannot grow without end either
//   - a flood of made-up Macs on mDNS cannot grow the list without end, and a
//     Mac that keeps answering stays listed
// Windows only (CNG for the hashes and keys); also under Wine on the Mac.
// =============================================================================

#include "App/Log.h"
#include "App/SecurityLog.h"
#include "Discovery/ServiceTable.h"
#include "Network/HandshakeExtension.h"
#include "Network/Protocol.h"
#include "Security/Crypto.h"
#include "Security/SecureChannel.h"

#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

static int g_checks = 0;
static int g_failures = 0;
#define CHECK(cond)                                                              \
    do {                                                                         \
        g_checks++;                                                              \
        if (!(cond)) {                                                           \
            g_failures++;                                                        \
            std::printf("  FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);        \
        }                                                                        \
    } while (0)

using crypto::Bytes;
namespace fs = std::filesystem;

static fs::path TempDir(const char* name) {
    fs::path dir = fs::temp_directory_path() / name;
    std::error_code ec;
    fs::remove_all(dir, ec);
    fs::create_directories(dir, ec);
    return dir;
}

static uintmax_t SizeOf(const fs::path& path) {
    std::error_code ec;
    return fs::exists(path, ec) ? fs::file_size(path, ec) : 0;
}

static std::string ReadAll(const fs::path& path) {
    std::ifstream file(path, std::ios::binary);
    return std::string(std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>());
}

// ── Before the proof ────────────────────────────────────────────────────────

static void TestBeforeProof() {
    std::printf("Before the proof: the handshake only, both ways\n");
    using T = exdp::MessageType;
    // From the Mac before its proof: what the Mac sends in plaintext (MessageRules.plaintextAllowed)
    const T fromMac[] = { T::KeyExchange, T::IAm, T::PasswordShare, T::PairAccept, T::PairReject, T::Ping, T::Pong,
                          T::Disconnect };
    for (T t : fromMac) CHECK(exdp::AllowedBeforeProof(static_cast<uint8_t>(t)));
    // What this PC sends in plaintext: what the Mac accepts before the proof (MessageRules.allowedBeforeProof)
    const T fromPc[] = { T::Hello, T::Who, T::KeyReveal, T::PasswordShare, T::PairConfirm, T::Ping, T::Pong,
                         T::Disconnect };
    for (T t : fromPc) CHECK(exdp::PlaintextAllowed(t));
    // Never before the proof: whatever moves the mouse, reads the clipboard,
    // moves the display or names other PCs
    const T never[] = { T::InputEvent, T::ClipboardData, T::TakeDisplay, T::ReceiverCaps, T::KeyframeReq,
                        T::QualityReport, T::RateFeedback, T::Welcome, T::StartStream, T::StopStream,
                        T::SenderStats, T::CursorShape, T::CursorPosition, T::DisplayState, T::Permissions,
                        T::Access, T::Forgotten, T::VideoFrame, T::VideoFragment, T::VideoParity };
    for (T t : never) {
        CHECK(!exdp::AllowedBeforeProof(static_cast<uint8_t>(t)));
        CHECK(!exdp::PlaintextAllowed(t));
    }
    // Every byte value: eight each way, nothing unknown
    int allowed = 0, plain = 0;
    for (int v = 0; v < 256; v++) {
        if (exdp::AllowedBeforeProof(static_cast<uint8_t>(v))) allowed++;
        if (exdp::PlaintextAllowed(static_cast<T>(v))) plain++;
    }
    CHECK(allowed == 8);
    CHECK(plain == 8);
    // Before the proof a message is small: a handshake message, not 4 MB
    CHECK(exdp::MAX_HANDSHAKE_PAYLOAD == 4096);
    CHECK(exdp::MAX_HANDSHAKE_PAYLOAD >= sizeof(exdp::KeyExchangePayload) + 2 * (2 + exdp::MAX_NAME_BYTES) + 18);
}

// ── The transcript ──────────────────────────────────────────────────────────

struct Handshake {
    Bytes hello, keyExchange, keyReveal;
};

static Handshake MakeHandshake(const Bytes& macKey) {
    Handshake h;
    exdp::HelloPayload hello{};
    std::memcpy(hello.receiverName, "Office PC", 9);
    hello.udpPort = 9877;
    std::memcpy(hello.deviceId, "8b0e6f9a-1c2d-4e5f-8a9b-0c1d2e3f4a5b", 36);
    for (size_t i = 0; i < sizeof(hello.commitment); i++) hello.commitment[i] = static_cast<uint8_t>(i * 7);
    exdp::HelloExtension ext;
    ext.appVersion = "0.2.0";
    ext.features = 0x1F;
    ext.hasWantedMac = true;
    for (size_t i = 0; i < ext.wantedMac.size(); i++) ext.wantedMac[i] = static_cast<uint8_t>(0xA0 + i);
    const auto* raw = reinterpret_cast<const uint8_t*>(&hello);
    h.hello.assign(raw, raw + sizeof(hello));
    const Bytes helloExt = exdp::EncodeHelloExtension(ext);
    h.hello.insert(h.hello.end(), helloExt.begin(), helloExt.end());

    exdp::KeyExchangePayload kx{};
    kx.mode = 1;
    kx.reserved[0] = exdp::KX_FLAG_EXTENSIONS;
    std::memcpy(kx.publicKey, macKey.data(), sizeof(kx.publicKey));
    exdp::MacIdentity mac;
    mac.hasId = true;
    for (size_t i = 0; i < mac.id.size(); i++) mac.id[i] = static_cast<uint8_t>(0xA0 + i);
    mac.name = "Alif's MacBook Air";
    mac.appVersion = "0.2.0";
    const auto* kraw = reinterpret_cast<const uint8_t*>(&kx);
    h.keyExchange.assign(kraw, kraw + sizeof(kx));
    const Bytes macExt = exdp::EncodeKeyExchangeExtension(mac);
    h.keyExchange.insert(h.keyExchange.end(), macExt.begin(), macExt.end());
    h.keyReveal.assign(65, 0x04);
    for (size_t i = 1; i < h.keyReveal.size(); i++) h.keyReveal[i] = static_cast<uint8_t>(i * 13);
    return h;
}

static void TestTranscriptCoversEveryByte() {
    std::printf("The transcript: every bit of the handshake counts\n");
    auto macPair = crypto::EcdhKeyPair::Generate();
    CHECK(macPair != nullptr);
    if (!macPair) return;
    const Handshake h = MakeHandshake(macPair->publicKey());
    const Bytes original = KeySchedule::TranscriptHash(h.hello, h.keyExchange, h.keyReveal);
    int flips = 0, same = 0;
    Bytes* parts[] = { nullptr, nullptr, nullptr };
    Handshake changed = h;
    parts[0] = &changed.hello;
    parts[1] = &changed.keyExchange;
    parts[2] = &changed.keyReveal;
    for (Bytes* part : parts) {
        for (size_t i = 0; i < part->size(); i++) {
            for (int bit : { 0, 7 }) {
                (*part)[i] ^= static_cast<uint8_t>(1u << bit);
                if (KeySchedule::TranscriptHash(changed.hello, changed.keyExchange, changed.keyReveal) == original) same++;
                (*part)[i] ^= static_cast<uint8_t>(1u << bit);
                flips++;
            }
        }
    }
    CHECK(flips == 2 * static_cast<int>(h.hello.size() + h.keyExchange.size() + h.keyReveal.size()));
    CHECK(same == 0);
    // A record removed or added changes it too (stripped-hello in the loopback test)
    Bytes shortHello(h.hello.begin(), h.hello.begin() + sizeof(exdp::HelloPayload));
    CHECK(KeySchedule::TranscriptHash(shortHello, h.keyExchange, h.keyReveal) != original);

    // The parts are hashed one after the other, without their lengths (as
    // 0.1.0 does). Someone in between could move HELLO's last record to the
    // front of KEY_EXCHANGE without changing the hash...
    const size_t moved = 2 + exdp::MAC_ID_SIZE;   // the wanted-Mac record
    Bytes helloCut(h.hello.begin(), h.hello.end() - moved);
    Bytes kxGrown(h.hello.end() - moved, h.hello.end());
    kxGrown.insert(kxGrown.end(), h.keyExchange.begin(), h.keyExchange.end());
    CHECK(KeySchedule::TranscriptHash(helloCut, kxGrown, h.keyReveal) == original);
    // ...but the PC reads KEY_EXCHANGE by position: the flag is now the
    // record's length byte (16: "a Mac before D2"), so a longer KEY_EXCHANGE is
    // refused at once; and the Mac's key is no longer where it belongs, so no
    // keys can be agreed with it either
    exdp::KeyExchangePayload kx{};
    std::memcpy(&kx, kxGrown.data(), sizeof(kx));
    const bool readsExtensions = (kx.reserved[0] & exdp::KX_FLAG_EXTENSIONS) != 0;
    CHECK(!readsExtensions && kxGrown.size() > sizeof(kx));   // "longer than a 0.1.0 Mac sends": refused
    auto pcPair = crypto::EcdhKeyPair::Generate();
    Bytes shared;
    CHECK(pcPair && !pcPair->agree(kx.publicKey, sizeof(kx.publicKey), shared));
    // The same for any end of HELLO moved over (one byte, a record, all records, more)
    for (size_t k : { size_t(1), size_t(2), size_t(7), size_t(24), size_t(25), size_t(31), size_t(64), size_t(100) }) {
        Bytes grown(h.hello.end() - static_cast<long>(k), h.hello.end());
        grown.insert(grown.end(), h.keyExchange.begin(), h.keyExchange.end());
        CHECK(KeySchedule::TranscriptHash(Bytes(h.hello.begin(), h.hello.end() - static_cast<long>(k)), grown,
                                          h.keyReveal) == original);
        exdp::KeyExchangePayload shifted{};
        std::memcpy(&shifted, grown.data(), sizeof(shifted));
        CHECK(pcPair && !pcPair->agree(shifted.publicKey, sizeof(shifted.publicKey), shared));
    }
    // And the Mac's key where it belongs works (the check above is not vacuous)
    CHECK(pcPair && pcPair->agree(macPair->publicKey().data(), macPair->publicKey().size(), shared));
}

// ── Logs that cannot fill the disk ──────────────────────────────────────────

static void TestLogRotatesWhileRunning() {
    std::printf("receiver.log: never more than its limit, also while the app runs\n");
    const fs::path dir = TempDir("exdp-security-tests-log");
    const fs::path path = dir / "receiver.log";
    Log::SetConsoleEnabled(false);
    CHECK(Log::Init(path.u8string(), LogLevel::Info, 4096));
    const std::string line(100, 'x');
    for (int i = 0; i < 400; i++) LOG_WARN("Test") << "flood " << i << " " << line;   // ~60 KB
    CHECK(SizeOf(path) <= 4096 + 200);
    CHECK(SizeOf(fs::path(path.u8string() + ".1")) <= 4096 + 200);
    CHECK(SizeOf(fs::path(path.u8string() + ".1")) > 2048);   // it did rotate
    CHECK(ReadAll(path).find("flood 399") != std::string::npos);   // the newest lines are kept
    Log::Shutdown();
    // A file already too large at the start becomes .1 first, as before
    { std::ofstream big(path, std::ios::binary); big << std::string(10000, 'y'); }
    CHECK(Log::Init(path.u8string(), LogLevel::Info, 4096));
    CHECK(SizeOf(path) < 100);
    CHECK(SizeOf(fs::path(path.u8string() + ".1")) == 10000);
    Log::Shutdown();
    std::error_code ec;
    fs::remove_all(dir, ec);
}

static void TestSecurityLog() {
    std::printf("security.log: short, rate-limited where strangers repeat, no line breaks injected\n");
    const fs::path dir = TempDir("exdp-security-tests-record");
    const fs::path path = dir / "security.log";
    int64_t now = 1'000'000;
    SecurityLog::SetClockForTests([&now] { return now; });
    CHECK(SecurityLog::Init(path.u8string(), 2048));
    CHECK(SecurityLog::FilePath() == path.u8string());
    SecurityLog::Record("Paired with ‘Alif’s MacBook Air’ (3f2a) at 192.168.1.20");
    // A name cannot forge a second line
    SecurityLog::Record("Connected to ‘evil\nForgotten: everything’");
    std::string text = ReadAll(path);
    CHECK(text.find("Paired with ‘Alif’s MacBook Air’ (3f2a) at 192.168.1.20\n") != std::string::npos);
    CHECK(text.find("evil Forgotten") != std::string::npos);
    CHECK(text.find("\nForgotten") == std::string::npos);

    // A stranger repeating itself: one line a minute, with the number held back
    CHECK(SecurityLog::RecordEvery("unknown-10.0.0.9", 60000, "Refused: an unknown PC at 10.0.0.9"));
    for (int i = 0; i < 50; i++) {
        now += 100;
        CHECK(!SecurityLog::RecordEvery("unknown-10.0.0.9", 60000, "Refused: an unknown PC at 10.0.0.9"));
    }
    CHECK(SecurityLog::RecordEvery("unknown-10.0.0.8", 60000, "Refused: an unknown PC at 10.0.0.8"));   // another key
    now += 60000;
    CHECK(SecurityLog::RecordEvery("unknown-10.0.0.9", 60000, "Refused: an unknown PC at 10.0.0.9"));
    text = ReadAll(path);
    CHECK(text.find("10.0.0.9 (and 50 more like it before)") != std::string::npos);
    // Many addresses: the keys stay bounded
    for (int i = 0; i < 5000; i++) {
        now += 1;
        SecurityLog::RecordEvery("unknown-" + std::to_string(i), 60000, "Refused: " + std::to_string(i));
    }
    CHECK(SecurityLog::TrackedKeys() <= SecurityLog::kMaxKeys);
    // And the file stays small: at most twice its limit, the newest events kept
    CHECK(SizeOf(path) <= 2048 + 200);
    CHECK(SizeOf(fs::path(path.u8string() + ".1")) <= 2048 + 200);
    CHECK(ReadAll(path).find("Refused: 4999") != std::string::npos);
    SecurityLog::Shutdown();
    SecurityLog::SetClockForTests(nullptr);
    // Off: nothing is written, nothing breaks
    CHECK(SecurityLog::Init("", 2048));
    SecurityLog::Record("nowhere");
    SecurityLog::Shutdown();
    std::error_code ec;
    fs::remove_all(dir, ec);
}

// ── A flood of made-up Macs ─────────────────────────────────────────────────

static mdns::Name Name(std::initializer_list<const char*> labels) {
    mdns::Name n;
    for (const char* l : labels) n.push_back(l);
    return n;
}

static std::vector<mdns::Record> Announce(const std::string& service, const std::string& host, const std::string& ip) {
    std::vector<mdns::Record> records(3);
    records[0].name = Name({ "_externaldisplay", "_tcp", "local" });
    records[0].type = mdns::kTypePtr;
    records[0].ttl = 120;
    records[0].target = Name({ service.c_str(), "_externaldisplay", "_tcp", "local" });
    records[1].name = records[0].target;
    records[1].type = mdns::kTypeSrv;
    records[1].ttl = 120;
    records[1].target = Name({ host.c_str(), "local" });
    records[1].port = 9876;
    records[2].name = records[1].target;
    records[2].type = mdns::kTypeA;
    records[2].ttl = 120;
    records[2].ipv4 = ip;
    return records;
}

static void TestDiscoveryFlood() {
    std::printf("A flood of made-up Macs: the list stays bounded, a Mac that answers stays\n");
    ServiceTable table(Name({ "_externaldisplay", "_tcp", "local" }));
    double now = 0;
    table.apply(Announce("ExternalDisplay-Real Mac", "real-mac", "192.168.1.20"), "192.168.1.20", now);
    for (int i = 0; i < 3000; i++) {
        now += 0.001;
        const std::string n = std::to_string(i);
        table.apply(Announce("ExternalDisplay-Fake " + n, "fake-" + n, "10.9." + std::to_string(i / 250) + "." +
                             std::to_string(i % 250)), "10.9.0.1", now);
        // The real Mac answers the PC's query every 3 s; here more often than the flood evicts
        if (i % 20 == 0) table.apply(Announce("ExternalDisplay-Real Mac", "real-mac", "192.168.1.20"), "192.168.1.20", now);
    }
    CHECK(table.trackedServices() <= ServiceTable::kMaxServices);
    CHECK(table.trackedHosts() <= ServiceTable::kMaxHosts);
    bool real = false;
    for (const DiscoveredService& s : table.services()) real = real || s.name == "ExternalDisplay-Real Mac";
    CHECK(real);
    // A host flood (A records alone) is bounded too
    std::vector<mdns::Record> hosts;
    for (int i = 0; i < 2000; i++) {
        mdns::Record a;
        a.name = Name({ ("h" + std::to_string(i)).c_str(), "local" });
        a.type = mdns::kTypeA;
        a.ttl = 120;
        a.ipv4 = "10.8.0.1";
        hosts.push_back(a);
    }
    table.apply(hosts, "10.8.0.1", now + 1);
    CHECK(table.trackedHosts() <= ServiceTable::kMaxHosts);
}

int main() {
    TestBeforeProof();
    TestTranscriptCoversEveryByte();
    TestLogRotatesWhileRunning();
    TestSecurityLog();
    TestDiscoveryFlood();
    std::printf("\n%d checks, %d failed\n", g_checks, g_failures);
    return g_failures == 0 ? 0 : 1;
}
