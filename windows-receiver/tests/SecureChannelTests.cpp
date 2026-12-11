// =============================================================================
// SecureChannelTests.cpp — Protocol v2 crypto against Mac (CryptoKit) vectors
// =============================================================================
// Windows only (CNG). Every expected value below was produced by the Mac
// implementation (SecureChannel.swift) or comes from a published standard, so
// a pass means both platforms derive byte-identical keys.
//
//   cmake -B build -DEXDP_BUILD_TESTS=ON && cmake --build build
//   .\build\SecureChannelTests.exe
// =============================================================================

#include "Security/Crypto.h"
#include "Security/SecureChannel.h"
#include "Security/ReplayWindow.h"
#include "Security/P256Map.h"
#include "Security/PasswordPairing.h"
#include "Network/Protocol.h"
#include "Network/HandshakeExtension.h"
#include "Security/PairingManager.h"
#include "App/Log.h"

#include <Windows.h>
#include <fstream>
#include <iterator>

#include <cstdio>
#include <cstring>
#include <string>

using crypto::Bytes;

static int gChecks = 0, gFailures = 0;
#define CHECK(cond) do { gChecks++; if (!(cond)) { gFailures++; \
    std::printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } } while (0)

static Bytes Hex(const char* hex) {
    Bytes out;
    for (size_t i = 0; hex[i] && hex[i + 1]; i += 2) {
        unsigned v = 0;
        std::sscanf(hex + i, "%2x", &v);
        out.push_back(static_cast<uint8_t>(v));
    }
    return out;
}

static std::string ToHex(const Bytes& b) {
    std::string s;
    char buf[3];
    for (uint8_t x : b) { std::snprintf(buf, sizeof(buf), "%02x", x); s += buf; }
    return s;
}

#define CHECK_HEX(bytes, expected) do { gChecks++; std::string got_ = ToHex(bytes); \
    if (got_ != (expected)) { gFailures++; std::printf("  FAIL %s:%d  %s\n    got      %s\n    expected %s\n", \
    __FILE__, __LINE__, #bytes, got_.c_str(), (expected)); } } while (0)

static void TestSelfTest() {
    std::printf("Crypto self-test (ECDH byte order, SHA/HMAC, AES-GCM)\n");
    std::string error;
    CHECK(crypto::SelfTest(error));
    if (!error.empty()) std::printf("    %s\n", error.c_str());
}

static void TestHkdfRfc5869() {
    std::printf("HKDF-SHA256: RFC 5869 test case 1\n");
    Bytes ikm(22, 0x0b);
    Bytes salt = Hex("000102030405060708090a0b0c");
    Bytes infoBytes = Hex("f0f1f2f3f4f5f6f7f8f9");
    std::string info(infoBytes.begin(), infoBytes.end());
    CHECK_HEX(crypto::Hkdf(ikm, salt, info, 42),
              "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865");
}

static void TestHmacRfc4231() {
    std::printf("HMAC-SHA256: RFC 4231 test case 2\n");
    Bytes key(reinterpret_cast<const uint8_t*>("Jefe"), reinterpret_cast<const uint8_t*>("Jefe") + 4);
    const char* msg = "what do ya want for nothing?";
    CHECK_HEX(crypto::HmacSha256(key, reinterpret_cast<const uint8_t*>(msg), std::strlen(msg)),
              "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
}

static void TestEcdhAgainstMac() {
    std::printf("ECDH P-256: same secret as CryptoKit\n");
    Bytes d = Hex("519b423d715f8b581f4fa8ee59f4771a5b44c8130b4e3eacca54a56dda72b464");
    Bytes pub = Hex("041ccbe91c075fc7f4f033bfa248db8fccd3565de94bbfb12f3c59ff46c271bf83ce4014c68811f9a21a1fdb2c0e6113e06db7ca93b7404e78dc7ccd5ca89a4ca9");
    Bytes macPub = Hex("0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299");
    auto pair = crypto::EcdhKeyPair::FromPrivate(d.data(), pub.data());
    CHECK(pair != nullptr);
    if (!pair) return;
    Bytes shared;
    CHECK(pair->agree(macPub.data(), macPub.size(), shared));
    CHECK_HEX(shared, "874cc88baf56772eba61b4ccb240ed93d96f2345b346d0e7f9d58a3a555535d0");

    // Generated keys agree with each other and export valid X9.63 points
    auto a = crypto::EcdhKeyPair::Generate();
    auto b = crypto::EcdhKeyPair::Generate();
    CHECK(a && b);
    if (!a || !b) return;
    CHECK(a->publicKey().size() == 65 && a->publicKey()[0] == 0x04);
    Bytes ab, ba;
    CHECK(a->agree(b->publicKey().data(), 65, ab));
    CHECK(b->agree(a->publicKey().data(), 65, ba));
    CHECK(ab == ba && ab.size() == 32);

    // A point that is not on the curve is refused
    Bytes bogus = macPub;
    bogus[64] ^= 0x01;
    Bytes out;
    CHECK(!pair->agree(bogus.data(), bogus.size(), out));
}

static void TestKeyScheduleAgainstMac() {
    std::printf("Key schedule: transcript, code, keys, MACs identical to the Mac\n");
    Bytes hello = Hex("544553542d5043000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000952630313233343536373839616263646566000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000899fbe8efaf514712bcaf48c01dbe8e465af5a531595ce7c388a7d55c4b44f4c");
    Bytes kx = Hex("01000000000000000460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299");
    Bytes winPub = Hex("041ccbe91c075fc7f4f033bfa248db8fccd3565de94bbfb12f3c59ff46c271bf83ce4014c68811f9a21a1fdb2c0e6113e06db7ca93b7404e78dc7ccd5ca89a4ca9");
    Bytes shared = Hex("874cc88baf56772eba61b4ccb240ed93d96f2345b346d0e7f9d58a3a555535d0");
    CHECK(hello.size() == sizeof(exdp::HelloPayload));
    CHECK(kx.size() == sizeof(exdp::KeyExchangePayload));

    // The HELLO commitment is SHA-256 of the revealed key
    CHECK(Bytes(hello.end() - 32, hello.end()) == KeySchedule::Commitment(winPub));

    Bytes th = KeySchedule::TranscriptHash(hello, kx, winPub);
    CHECK_HEX(th, "3d5650db94127644f4406f13604c1ac3eb1b8ef58514e3cb2dd8837a01034c32");

    SessionKeys fresh = KeySchedule::Derive(shared, nullptr, th);
    CHECK(fresh.verificationCode == "188800");
    CHECK_HEX(fresh.confirmWin, "962ef65060d4e889063330e8f167a11362de3df02dff5c721c99a7a3b7c4d706");
    CHECK_HEX(fresh.confirmMac, "7752dcf8e5f82d5abd0fdceea727446890d512829e3c10d0cbc336049494a53c");
    CHECK_HEX(fresh.controlMacToWin, "4f4c49978dfa427e91c18dda95f17db862fef82f74fb4283c9fb771f56c0cfb5");
    CHECK_HEX(fresh.controlWinToMac, "ba7d58c37b5d2612dc7cf57593310a9ccf7f427c94a79b0888d523643f3c2671");
    CHECK_HEX(fresh.videoMacToWin, "dc43337b6126afe9b4341c139bd9e05fbbf8bf5b3e1498f275f64fe2f0d4793e");
    CHECK_HEX(fresh.pairingKey, "5bff0878890e156a7b02ea0ae1f61ae32d9780e7c1625e3861154acea9c9c807");
    CHECK_HEX(KeySchedule::Confirmation(fresh.confirmWin, th), "addca7ace2f6c90f726d2c6bef42769011b5c5113f88e2d2f416021b26b70612");

    Bytes pk = Hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f");
    SessionKeys paired = KeySchedule::Derive(shared, &pk, th);
    CHECK(paired.verificationCode == "631407");
    CHECK_HEX(paired.confirmWin, "f8ccf8ad3a3fc7465ab9d34fe2bc99a4abfd574bcff679939efca4e3467d2542");
    CHECK_HEX(paired.confirmMac, "2bed01989f8091826c46d9dcb592283452335b8087788fdf9b021b8dfd8eb395");
    CHECK_HEX(paired.controlMacToWin, "65454ae785c79b49e40153c2f0604e16d70529fd9741c9eb25aaf9fa23885498");
    CHECK_HEX(paired.controlWinToMac, "bad0c587a63aafd388d340443a6783de4a1ac9ac286bba221389c2b354a7b6b7");
    CHECK_HEX(paired.videoMacToWin, "f56ea9142705cff802be4b4bfd4a7db8977c3f73380b56c73cd74567e5e77f1c");
    Bytes winMac = Hex("7994b2769c09923021e64f36fcdd6240f110cb2d3698808693d84ed4628b9cf9");
    CHECK(KeySchedule::Verify(winMac.data(), paired.confirmWin, th));

    // Without the right pairing key the confirmation does not verify
    Bytes wrongPk(32, 0x42);
    SessionKeys impostor = KeySchedule::Derive(shared, &wrongPk, th);
    CHECK(!KeySchedule::Verify(winMac.data(), impostor.confirmWin, th));
}

static void TestKeyScheduleWithExtensions() {
    std::printf("Handshake extensions (D2): the Mac's bytes, transcript and keys; a changed ID changes them\n");
    const Bytes hello = Hex("544553542d5043000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000952630313233343536373839616263646566000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000899fbe8efaf514712bcaf48c01dbe8e465af5a531595ce7c388a7d55c4b44f4c");
    const Bytes winPub = Hex("041ccbe91c075fc7f4f033bfa248db8fccd3565de94bbfb12f3c59ff46c271bf83ce4014c68811f9a21a1fdb2c0e6113e06db7ca93b7404e78dc7ccd5ca89a4ca9");
    const Bytes shared = Hex("874cc88baf56772eba61b4ccb240ed93d96f2345b346d0e7f9d58a3a555535d0");

    // HELLO as this receiver sends it: the 162 bytes, then its extension
    exdp::HelloExtension ext;
    ext.appVersion = "0.2.0";
    ext.features = exdp::FEATURE_MAC_IDENTITY;
    const std::vector<uint8_t> records = exdp::EncodeHelloExtension(ext);
    Bytes helloD2 = hello;
    helloD2.insert(helloD2.end(), records.begin(), records.end());
    CHECK_HEX(Bytes(records.begin(), records.end()), "0105302e322e30020401000000");

    // KEY_EXCHANGE as a Mac of D2 on sends it: the flag, then its ID and name
    const Bytes kxD2 = Hex("01010000000000000460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d44622990105302e322e300310000102030405060708090a0b0c0d0e0f040c416c6966e2809973204d6163");
    exdp::KeyExchangePayload kx;
    std::memcpy(&kx, kxD2.data(), sizeof(kx));
    CHECK((kx.reserved[0] & exdp::KX_FLAG_EXTENSIONS) != 0);
    exdp::MacIdentity mac;
    CHECK(exdp::ParseKeyExchangeExtension(kxD2.data() + sizeof(kx), kxD2.size() - sizeof(kx), mac));
    CHECK(mac.hasId && mac.name == "Alif\xE2\x80\x99s Mac");

    const Bytes th = KeySchedule::TranscriptHash(helloD2, kxD2, winPub);
    CHECK_HEX(th, "f4ae921817da9a87bb42ef33d122099d701f714e55440aa6971c9823525e20f1");
    SessionKeys fresh = KeySchedule::Derive(shared, nullptr, th);
    CHECK(fresh.verificationCode == "606871");
    CHECK_HEX(fresh.confirmWin, "f267222119808a0f38b57ae76f4cd8930c1f79203932b95040a4fe55c5338e67");
    CHECK_HEX(fresh.confirmMac, "3f4376676a7d1be3674254c4a8dc3c17f68f9187de3d0ff1879b0966a6dbf32f");
    CHECK_HEX(fresh.controlMacToWin, "2c3958a103214cf4f1fb4b1355f2cfdd37fc55cffcc1f36394b8f1d84a470974");
    CHECK_HEX(fresh.controlWinToMac, "d9f3dd91ab53708de4745307f310cb90faf88a1285d4024ebe1052ced9e3affa");
    CHECK_HEX(fresh.videoMacToWin, "5c9013336f76e12169534781e7e989fba792e96233253a80dcc4de495ce2f6ac");
    CHECK_HEX(fresh.pairingKey, "7ba49f9570a2dae686fd576ef80c86eec5574f32241e344a2ec3e765952dad47");
    CHECK_HEX(KeySchedule::Confirmation(fresh.confirmWin, th),
              "9f9016bf295e60785486997740e553b2e7206652c204ade2cb008c34a4682594");
    const Bytes pk = Hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f");
    SessionKeys paired = KeySchedule::Derive(shared, &pk, th);
    CHECK(paired.verificationCode == "971929");
    CHECK_HEX(paired.confirmWin, "88ac5276974f847ca3b54b8faa141dc91a5ec2deed2dfbb520bc788f10cadc4a");
    CHECK_HEX(paired.confirmMac, "dac8b0932b1420ec43cd1f947ba8b112980d2f0bac6b828c4f899f678155f97b");

    // A new Mac answering a 0.1.0 PC: no extensions, the flag still hashed
    const Bytes kxFlagOnly(kxD2.begin(), kxD2.begin() + sizeof(exdp::KeyExchangePayload));
    const Bytes legacy = KeySchedule::TranscriptHash(hello, kxFlagOnly, winPub);
    CHECK_HEX(legacy, "bde2be1bd8d930e62848e5bca4fc9619e296586b16f51e17b8fd71a3577a21b8");
    CHECK(KeySchedule::Derive(shared, nullptr, legacy).verificationCode == "041485");

    // One bit of the Mac's ID changed on the way: other keys, so the Mac's
    // proof (PAIR_ACCEPT) cannot verify and the codes on the screens differ
    Bytes tampered = kxD2;
    tampered[sizeof(exdp::KeyExchangePayload) + 7 + 2] ^= 0x01;   // inside the ID record
    const Bytes thTampered = KeySchedule::TranscriptHash(helloD2, tampered, winPub);
    CHECK(thTampered != th);
    SessionKeys wrong = KeySchedule::Derive(shared, nullptr, thTampered);
    const Bytes macProof = KeySchedule::Confirmation(fresh.confirmMac, th);
    CHECK(!KeySchedule::Verify(macProof.data(), wrong.confirmMac, thTampered));
    CHECK(wrong.verificationCode != fresh.verificationCode);
}

static void TestAesGcmAgainstMac() {
    std::printf("AES-256-GCM: same ciphertext as CryptoKit, tampering rejected\n");
    Bytes key = Hex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308");
    const char* aad = "header-aad";
    const char* pt = "encrypted control message";
    crypto::AesGcm gcm(key);
    CHECK(gcm.valid());
    Bytes sealed(std::strlen(pt) + 16);
    CHECK(gcm.seal(0x0102030405060708ULL, reinterpret_cast<const uint8_t*>(aad), std::strlen(aad),
                   reinterpret_cast<const uint8_t*>(pt), std::strlen(pt), sealed.data()));
    CHECK_HEX(sealed, "0de8c97f5166352ee696f5d10ea368e492573c2f034f7f002b7063c4e7ffec337eee181868c035f70f");

    Bytes back(std::strlen(pt));
    CHECK(gcm.open(0x0102030405060708ULL, reinterpret_cast<const uint8_t*>(aad), std::strlen(aad),
                   sealed.data(), sealed.size(), back.data()));
    CHECK(std::memcmp(back.data(), pt, back.size()) == 0);

    Bytes tampered = sealed;
    tampered[3] ^= 0x80;
    CHECK(!gcm.open(0x0102030405060708ULL, reinterpret_cast<const uint8_t*>(aad), std::strlen(aad),
                    tampered.data(), tampered.size(), back.data()));
    CHECK(!gcm.open(0x0102030405060709ULL, reinterpret_cast<const uint8_t*>(aad), std::strlen(aad),
                    sealed.data(), sealed.size(), back.data()));   // wrong counter
    CHECK(!gcm.open(0x0102030405060708ULL, reinterpret_cast<const uint8_t*>("header-aaD"), 10,
                    sealed.data(), sealed.size(), back.data()));   // header changed
}

static void TestReplayWindow() {
    std::printf("Replay window: reorder accepted, duplicates and stale counters refused\n");
    ReplayWindow w;
    CHECK(w.accept(10));
    CHECK(!w.accept(10));          // duplicate
    CHECK(w.accept(12));
    CHECK(w.accept(11));           // late but inside the window
    CHECK(!w.accept(11));
    CHECK(w.accept(100));
    CHECK(w.accept(37));           // 63 behind: still inside
    CHECK(!w.accept(36));          // 64 behind: too old
    CHECK(w.accept(1000));         // big jump clears the window
    CHECK(!w.accept(100));
    CHECK(w.isFresh(999) && !w.isFresh(1000));
}

static void TestVideoSessionRoundTrip() {
    std::printf("Session: Mac-format video packet decrypts once, replay and forgery refused\n");
    Bytes shared = Hex("874cc88baf56772eba61b4ccb240ed93d96f2345b346d0e7f9d58a3a555535d0");
    Bytes th = Hex("3d5650db94127644f4406f13604c1ac3eb1b8ef58514e3cb2dd8837a01034c32");
    SessionKeys keys = KeySchedule::Derive(shared, nullptr, th);
    SecureSession session(keys);
    CHECK(session.valid());

    // Build a packet exactly like the Mac: header | counter | AES-GCM(payload)
    uint8_t header[exdp::HEADER_SIZE] = {};
    header[5] = static_cast<uint8_t>(exdp::MessageType::VideoFrame);
    const uint64_t counter = 5;
    Bytes packet(header, header + sizeof(header));
    for (int i = 7; i >= 0; i--) packet.push_back(static_cast<uint8_t>(counter >> (8 * i)));
    const char* payload = "frame bytes";
    crypto::AesGcm macVideo(keys.videoMacToWin);
    Bytes sealed(std::strlen(payload) + 16);
    macVideo.seal(counter, packet.data(), packet.size(), reinterpret_cast<const uint8_t*>(payload),
                  std::strlen(payload), sealed.data());
    packet.insert(packet.end(), sealed.begin(), sealed.end());

    Bytes out;
    CHECK(session.openVideo(packet.data(), packet.size(), exdp::HEADER_SIZE, out));
    CHECK(std::string(out.begin(), out.end()) == payload);
    CHECK(!session.openVideo(packet.data(), packet.size(), exdp::HEADER_SIZE, out));   // replay
    Bytes forged = packet;
    forged[2] ^= 1;   // header byte: authenticated as associated data
    forged[exdp::HEADER_SIZE + 7] = 6;
    CHECK(!session.openVideo(forged.data(), forged.size(), exdp::HEADER_SIZE, out));
    CHECK(session.videoRejected() == 2);

    // Control channel: Windows seals with control w2m, the Mac opens with the same key
    Bytes ctl;
    CHECK(session.sealControl(header, sizeof(header), reinterpret_cast<const uint8_t*>("ping"), 4, ctl));
    crypto::AesGcm macIn(keys.controlWinToMac);
    uint8_t plain[4];
    CHECK(macIn.open(0, header, sizeof(header), ctl.data(), ctl.size(), plain));
    CHECK(std::memcmp(plain, "ping", 4) == 0);
}

static void TestPairingFile() {
    std::printf("pairings.dat (D3): the 0.1.0 pairing brought over, sealed with DPAPI, read back, forgotten\n");
    Log::SetConsoleEnabled(false);
    char temp[MAX_PATH] = {};
    GetTempPathA(MAX_PATH, temp);
    const std::string dir = std::string(temp) + "exdp-pairing-test-" + std::to_string(GetCurrentProcessId());
    CreateDirectoryA(dir.c_str(), nullptr);
    auto path = [&dir](const char* name) { return dir + "\\" + name; };
    const std::string mainId = "6f9619ff-8b86-d011-b42d-00c04fc964ff";
    const std::string idA = "000102030405060708090a0b0c0d0e0f", idB = "ffeeddccbbaa99887766554433221100";
    const std::string keyHex = "5bff0878890e156a7b02ea0ae1f61ae32d9780e7c1625e3861154acea9c9c807";

    // What 0.1.0 left: device_id.dat and the sealed pairing.dat
    { std::ofstream(path("device_id.dat")) << mainId; }
    const std::string old = "SERVER=Mac at 192.168.1.5\nKEY=" + keyHex + "\n";
    Bytes sealedOld;
    CHECK(crypto::DpapiProtect(Bytes(old.begin(), old.end()), sealedOld));
    { std::ofstream(path("pairing.dat"), std::ios::binary).write(reinterpret_cast<const char*>(sealedOld.data()),
                                                                  static_cast<std::streamsize>(sealedOld.size())); }
    {
        PairingManager pm(dir);
        pm.initialize("ExternalDisplay-Studio");
        CHECK(pm.mainDeviceId() == mainId);
        CHECK(pm.pairedMacs().size() == 1 && pm.isPaired("", "ExternalDisplay-Studio"));
        CHECK(pm.deviceIdFor(idA, "ExternalDisplay-Studio") == mainId);      // nobody pairs again
        CHECK(GetFileAttributesA(path("pairings.dat").c_str()) != INVALID_FILE_ATTRIBUTES);
        CHECK(GetFileAttributesA(path("pairing.dat").c_str()) != INVALID_FILE_ATTRIBUTES);   // kept for 0.1.0
        pm.confirmPaired("", idA, "Studio", "ExternalDisplay-Studio");      // A authenticated with it
        CHECK(pm.isPaired(idA, "") && pm.pairedMacs().size() == 1);
        PairedMac b;
        b.macId = idB;
        b.name = "Desk";
        b.deviceId = mainId;
        b.key = Bytes(32, 0xB2);
        pm.savePairing(b);                                                   // a second Mac: A untouched
        CHECK(pm.pairedMacs().size() == 2 && pm.isPaired(idA, "") && pm.isPaired(idB, ""));
        pm.beginPairAgain(idA);                                              // its own device ID, A only
        CHECK(pm.deviceIdFor(idA, "") != mainId && pm.deviceIdFor(idB, "") == mainId);
        pm.cancelPairAgain();
        CHECK(pm.deviceIdFor(idA, "") == mainId);
    }
    {
        PairingManager again(dir);                                           // from the sealed file
        again.initialize();
        CHECK(again.pairedMacs().size() == 2 && again.isPaired(idA, "") && again.isPaired(idB, ""));
        CHECK(again.forget(idB, "") && !again.isPaired(idB, "") && again.isPaired(idA, ""));
    }
    {
        PairingManager third(dir);
        third.initialize();
        CHECK(third.pairedMacs().size() == 1 && third.isPaired(idA, ""));    // forgetting was saved
        std::ifstream raw(path("pairings.dat"), std::ios::binary);
        const std::string bytes((std::istreambuf_iterator<char>(raw)), std::istreambuf_iterator<char>());
        CHECK(!bytes.empty() && bytes.find("EXDP-PAIRINGS") == std::string::npos && bytes.find(keyHex) == std::string::npos);
    }
    // A damaged file: no crash, nothing paired, and a new pairing writes a good one
    { std::ofstream(path("pairings.dat"), std::ios::binary | std::ios::trunc) << "garbage"; }
    {
        PairingManager damaged(dir);
        damaged.initialize();
        CHECK(damaged.pairedMacs().empty());
    }
    for (const char* name : { "pairings.dat", "pairing.dat", "device_id.dat", "pairings.dat.tmp" }) DeleteFileA(path(name).c_str());
    RemoveDirectoryA(dir.c_str());
}

static void TestDpapi() {
    std::printf("DPAPI: pairing key at rest round-trips\n");
    Bytes secret(32, 0x5a), sealed, back;
    CHECK(crypto::DpapiProtect(secret, sealed));
    CHECK(sealed != secret && sealed.size() > secret.size());
    CHECK(crypto::DpapiUnprotect(sealed, back));
    CHECK(back == secret);
    // (Tamper detection is DPAPI's own job — Windows signs the blob; Wine's
    // implementation does not, so it is not asserted here.)
}

// ── Pairing with the Mac's password ─────────────────────────────────────────

static void TestP256Map() {
    std::printf("RFC 9380: a hash as a point of the curve (P256_XMD:SHA-256_SSWU_NU_, appendix J.1.2)\n");
    const std::string dst = "QUUX-V01-CS02-with-P256_XMD:SHA-256_SSWU_NU_";
    CHECK_HEX(p256::PointFromHash({}, dst),
              "04f871caad25ea3b59c16cf87c1894902f7e7b2c822c3d3f73596c5ace8ddd14d1"
              "87b9ae23335bee057b99bac1e68588b18b5691af476234b8971bc4f011ddc99b");
    CHECK_HEX(p256::PointFromHash({ 'a', 'b', 'c' }, dst),
              "04fc3f5d734e8dce41ddac49f47dd2b8a57257522a865c124ed02b92b5237befa4"
              "fe4d197ecf5a62645b9690599e1d80e82c500b22ac705a0b421fac7b47157866");
    // Points from x: one that is on the curve (either y), and what is not
    const Bytes point = p256::PointFromHash({ 'x' }, dst);
    const Bytes again = p256::PointFromX(&point[1], 32);
    CHECK(again.size() == 65 && std::equal(again.begin(), again.begin() + 33, point.begin()));
    const Bytes p = Hex("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff");   // not below p
    CHECK(p256::PointFromX(p.data(), 32).empty());
    CHECK(p256::PointFromX(point.data(), 31).empty());
    int onCurve = 0;   // about half of all numbers are an x of the curve
    for (uint8_t i = 1; i <= 100; i++) {
        Bytes x(32, 0);
        x[31] = i;
        if (!p256::PointFromX(x.data(), 32).empty()) onCurve++;
    }
    CHECK(onCurve > 25 && onCurve < 75);
}

static void TestPasswordPairing() {
    std::printf("Pairing with the Mac's password: against an independent reference, and the Mac's own test\n");
    // Computed by a separate script (big integers); PasswordTests.swift has the same values
    Bytes macId(16);
    for (uint8_t i = 0; i < 16; i++) macId[i] = i;
    const Bytes verifier = password::Verifier("correct horse", macId.data(), macId.size());
    CHECK_HEX(verifier, "4849ce26beecbc6e62f9b07e04cf8fb44f198143c1028d76232348cf9e5d3811");
    CHECK_HEX(password::Verifier("  correct horse \r\n", macId.data(), macId.size()), ToHex(verifier));   // spaces around it
    CHECK(password::Verifier("correct Horse", macId.data(), macId.size()) != verifier);
    const Bytes transcript = Hex("c8fe36d115ba12685b4d6c3447888b47caa7d7928b0fa0620c39465719ac9a8a");
    const Bytes ecdh = Hex("7efcbdc95c17bb8ba537425395c51dc046f840222bd5de96739f307160fa900d");
    const Bytes pcSecret = Hex("a7a3ba7c7221677ce4694b717a51a2af770fca68b0c2ac21148ebd20da86b538");
    const Bytes pcPublic = Hex("04ce52c7715454bb41ec127420d5f3361b24edc8d7ceaec5bb02aa00b0d6ac915a"
                               "8b28f4d4bc284029c4012fea61e8b1ff9c8395ca4d438af29cafaf5c2fbaf94d");
    const Bytes macShare = Hex("e37a942a2c364abf323da09c59021d4610ffdd8874924815f7f3c17e196e38fa");
    password::Exchange exchange;
    CHECK(exchange.startWith(crypto::EcdhKeyPair::FromPrivate(pcSecret.data(), pcPublic.data()), verifier, transcript));
    CHECK_HEX(exchange.share(), "77184f18339e22db97d5c37087202431709deae950b9cde70f7de1732af98c2c");
    auto keys = exchange.finish(ecdh, macShare.data(), macShare.size());
    CHECK(keys != nullptr);
    if (keys) {
        CHECK_HEX(keys->transcriptHash, "ea81e1d35db05f957246631188d48d893b73f4beba3f4b98d8764465d88eb717");
        CHECK_HEX(keys->confirmWin, "b3ffc0082a5ea02eaaa04931dfc1054d5ba58545a464c14f0b55b08dc4edb598");
        CHECK_HEX(keys->confirmMac, "58e0da1d0cca4fd176868cdf9614595cdcc135df2218b338accdf37900599b5a");
        CHECK_HEX(keys->pairingKey, "720248a9dcf20b56bcd6b09e48812a07cea81feebb2db0d8380f9a469cff831a");
        CHECK_HEX(KeySchedule::Confirmation(keys->confirmWin, keys->transcriptHash),
                  "ccd5e294c369036f9a1800a28405157469e543ad85765f1b1eaf63bc57949749");
    }
    CHECK(exchange.finish(ecdh, macShare.data(), 31) == nullptr);   // a share of the wrong size, and one that is no point
    Bytes noPoint(32, 0xff);
    CHECK(exchange.finish(ecdh, noPoint.data(), noPoint.size()) == nullptr);

    // Two sides with one password agree; with two they do not (the keys, so the proof)
    auto side = [&](const char* typed) {
        auto e = std::make_unique<password::Exchange>();
        CHECK(e->start(password::Verifier(typed, macId.data(), macId.size()), transcript));
        return e;
    };
    auto a = side("open sesame"), b = side("open sesame"), wrong = side("open sesam");
    // (Both play the PC here, so the transcript's order differs: compare what they agreed on)
    auto ab = a->finish(ecdh, b->share().data(), 32), aw = a->finish(ecdh, wrong->share().data(), 32);
    CHECK(ab && aw && ab->confirmWin != aw->confirmWin);
    CHECK(a->share() != b->share());   // new numbers every time
}

int main() {
    TestSelfTest();
    TestP256Map();
    TestPasswordPairing();
    TestHkdfRfc5869();
    TestHmacRfc4231();
    TestEcdhAgainstMac();
    TestKeyScheduleAgainstMac();
    TestKeyScheduleWithExtensions();
    TestAesGcmAgainstMac();
    TestReplayWindow();
    TestVideoSessionRoundTrip();
    TestDpapi();
    TestPairingFile();
    std::printf("\n%d checks, %d failed\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
