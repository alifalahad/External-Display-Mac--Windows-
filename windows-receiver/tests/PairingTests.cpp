// =============================================================================
// PairingTests.cpp — Every Mac this PC paired with (DEVICES.md D3)
// =============================================================================
// The store (format, damaged and newer files, 50 Macs, the update from 0.1.0
// and D2), device IDs per Mac, and the decision after KEY_EXCHANGE: which key,
// when to ask, when to reconnect. Nothing here ever removes a record.
// Portable (no Windows headers): builds with MSVC and with clang/gcc anywhere.
// =============================================================================

#include "Security/PairingPolicy.h"
#include "Security/PairingStore.h"

#include <cstdio>
#include <string>
#include <vector>

static int gChecks = 0, gFailures = 0;
#define CHECK(cond) do { gChecks++; if (!(cond)) { gFailures++; \
    std::printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } } while (0)

static const std::string kMain = "6f9619ff-8b86-d011-b42d-00c04fc964ff";
static const std::string kIdA = "000102030405060708090a0b0c0d0e0f";
static const std::string kIdB = "ffeeddccbbaa99887766554433221100";

static std::vector<uint8_t> Key(uint8_t fill) { return std::vector<uint8_t>(32, fill); }

static PairedMac Mac(const std::string& id, const std::string& name, const std::string& device, uint8_t key,
                     const std::string& service = {}) {
    PairedMac mac;
    mac.macId = id;
    mac.name = name;
    mac.deviceId = device;
    mac.key = Key(key);
    mac.pairedAt = 1763700000;
    mac.serviceName = service;
    return mac;
}

static void TestFormat() {
    std::printf("Store: written and read back, the Mac without an ID, names, line breaks\n");
    PairingStore store;
    store.save(Mac(kIdA, "Studio", kMain, 0xA1, "ExternalDisplay-Studio"));
    store.save(Mac(kIdB, "Desk Mac", "fresh-id-for-b", 0xB2));
    store.save(Mac("", "Mac at 192.168.1.5", kMain, 0xC3, "ExternalDisplay-Old"));
    PairingStore back;
    CHECK(back.parse(store.format()) == PairingStore::Load::Ok && back.macs().size() == 3);
    const PairedMac* a = back.find(kIdA);
    CHECK(a && a->name == "Studio" && a->deviceId == kMain && a->key == Key(0xA1) && a->pairedAt == 1763700000 &&
          a->serviceName == "ExternalDisplay-Studio");
    CHECK(back.find(kIdB) && back.find(kIdB)->deviceId == "fresh-id-for-b");
    CHECK(back.find("") && back.find("")->key == Key(0xC3));
    CHECK(store.format().rfind("EXDP-PAIRINGS 1\n", 0) == 0);

    // A name cannot add a line, and comes back cleaned
    PairingStore sneaky;
    sneaky.save(Mac(kIdA, "Studio\n[mac]\nkey=00", kMain, 0xA1));
    PairingStore read;
    CHECK(read.parse(sneaky.format()) == PairingStore::Load::Ok && read.macs().size() == 1);
    CHECK(read.find(kIdA) && read.find(kIdA)->name == "Studio[mac]key=00");

    // Replacing, forgetting, touching
    store.save(Mac(kIdA, "Studio", kMain, 0xAA));                 // paired again: the old key goes now
    CHECK(store.macs().size() == 3 && store.find(kIdA)->key == Key(0xAA));
    store.touch(kIdA, 1763800000, "Studio 2", "ExternalDisplay-Studio 2");
    CHECK(store.find(kIdA)->lastUsed == 1763800000 && store.find(kIdA)->name == "Studio 2");
    CHECK(store.forget(kIdB) && !store.find(kIdB) && store.find(kIdA) && store.macs().size() == 2);
    CHECK(!store.forget(kIdB));
}

static void TestRememberedAddresses() {
    std::printf("Store: each Mac's last addresses and port (DEVICES.md D7)\n");
    PairingStore store;
    store.save(Mac(kIdA, "Studio", kMain, 0xA1, "ExternalDisplay-Studio"));
    store.save(Mac(kIdB, "Desk Mac", kMain, 0xB2));
    store.rememberAddress(kIdA, "10.0.0.5", 9876);
    store.rememberAddress(kIdA, "192.168.1.20", 9886);
    store.rememberAddress(kIdA, "10.0.0.5", 9886);               // again: first, not twice
    CHECK(store.find(kIdA)->addresses == std::vector<std::string>({ "10.0.0.5", "192.168.1.20" }) &&
          store.find(kIdA)->port == 9886);
    for (int i = 0; i < 6; i++) store.rememberAddress(kIdA, "10.0.1." + std::to_string(i), 9886);
    CHECK(store.find(kIdA)->addresses.size() == 4 && store.find(kIdA)->addresses.front() == "10.0.1.5");
    store.rememberAddress(kIdA, "studio.local", 9886);           // only IPv4 is kept
    store.rememberAddress("no-such-mac", "10.0.0.9", 9876);      // no record: nothing happens
    CHECK(store.find(kIdA)->addresses.front() == "10.0.1.5" && store.macs().size() == 2);
    // Written and read back; a Mac never reached by address writes neither line
    PairingStore back;
    CHECK(back.parse(store.format()) == PairingStore::Load::Ok);
    CHECK(back.find(kIdA)->addresses == store.find(kIdA)->addresses && back.find(kIdA)->port == 9886);
    CHECK(back.find(kIdB)->addresses.empty() && back.find(kIdB)->port == 0);
    CHECK(store.format().find("addresses=10.0.1.5,10.0.1.4,10.0.1.3,10.0.1.2\nport=9886\n") != std::string::npos);
    // A file of D3 to D6 (no such lines) reads as before; damaged values are dropped, the record kept
    const std::string old = "EXDP-PAIRINGS 1\n\n[mac]\nid=" + kIdA + "\nname=Studio\ndevice=" + kMain +
                            "\nkey=" + std::string(64, 'a') + "\npaired=1\nused=2\n";
    PairingStore fromOld;
    CHECK(fromOld.parse(old) == PairingStore::Load::Ok && fromOld.find(kIdA)->addresses.empty());
    PairingStore odd;
    CHECK(odd.parse(old + "addresses=10.0.0.5,999.1.1.1,,x,10.0.0.5,10.0.0.6\nport=70000\n") == PairingStore::Load::Ok);
    CHECK(odd.find(kIdA)->addresses == std::vector<std::string>({ "10.0.0.5", "10.0.0.6" }) && odd.find(kIdA)->port == 0);
}

static void TestDamagedFiles() {
    std::printf("Store: damaged records skipped, the rest kept; a newer version's file left alone\n");
    const std::string goodKey = std::string(64, 'a');
    PairingStore store;
    CHECK(store.parse("") == PairingStore::Load::Damaged && store.macs().empty());
    CHECK(store.parse("not a pairing file\nkey=" + goodKey + "\n") == PairingStore::Load::Damaged && store.macs().empty());
    const std::string text =
        "EXDP-PAIRINGS 1\r\n\r\n"
        "[mac]\r\nid=" + kIdA + "\r\nname=Studio\r\ndevice=" + kMain + "\r\nkey=" + goodKey + "\r\nfuture=1\r\n"
        "\n[mac]\nid=" + kIdB + "\nname=Short key\ndevice=" + kMain + "\nkey=abcd\n"
        "\n[mac]\nid=not-hex\nname=Bad ID\ndevice=" + kMain + "\nkey=" + goodKey + "\n"
        "\n[mac]\nid=" + kIdA + "\nname=Second A\ndevice=" + kMain + "\nkey=" + goodKey + "\n"
        "\n[mac]\nid=\nname=No device\nkey=" + goodKey + "\n"
        "\n[mac]\nid=\nname=Old\ndevice=" + kMain + "\nkey=" + goodKey + "\npaired=12x\n";
    CHECK(store.parse(text) == PairingStore::Load::Damaged);
    CHECK(store.macs().size() == 2);                                   // Studio (CRLF, a later field) and Old
    CHECK(store.find(kIdA) && store.find(kIdA)->name == "Studio" && store.find("") && store.find("")->name == "Old");
    CHECK(!store.readOnly());

    PairingStore newer;
    CHECK(newer.parse("EXDP-PAIRINGS 2\n\n[mac]\nid=" + kIdA + "\n") == PairingStore::Load::NewerVersion);
    CHECK(newer.readOnly() && newer.macs().empty());
}

static void TestFiftyMacs() {
    std::printf("Store: 50 Macs, each with its key and device ID\n");
    PairingStore store;
    for (int i = 0; i < 50; i++) {
        char id[33];
        std::snprintf(id, sizeof(id), "%032x", i + 1);
        store.save(Mac(id, "Mac " + std::to_string(i), i % 2 ? kMain : "device-" + std::to_string(i),
                       static_cast<uint8_t>(i)));
    }
    PairingStore back;
    CHECK(back.parse(store.format()) == PairingStore::Load::Ok && back.macs().size() == 50);
    bool all = true;
    for (int i = 0; i < 50; i++) {
        char id[33];
        std::snprintf(id, sizeof(id), "%032x", i + 1);
        const PairedMac* mac = back.find(id);
        const std::string device = i % 2 ? kMain : "device-" + std::to_string(i);
        if (!mac || mac->key != Key(static_cast<uint8_t>(i)) || back.deviceIdFor(id, "", kMain) != device) all = false;
    }
    CHECK(all);
    CHECK(back.forget("00000000000000000000000000000019") && back.macs().size() == 49);
}

static void TestMigration() {
    std::printf("Update: the pairing of 0.1.0 and of D2 kept, nobody pairs again\n");
    const std::string key = "5bff0878890e156a7b02ea0ae1f61ae32d9780e7c1625e3861154acea9c9c807";
    // 0.1.0: no Mac ID. The Mac used last tells which Mac it is until it authenticates.
    PairingStore old;
    CHECK(old.migrate("SERVER=Mac at 192.168.1.5\nKEY=" + key + "\n", kMain + "\r\n", "ExternalDisplay-Studio",
                      1763700000));
    CHECK(old.macs().size() == 1);
    const PairedMac* mac = old.find("");
    CHECK(mac && mac->deviceId == kMain && mac->key.size() == 32 && mac->key[0] == 0x5b &&
          mac->serviceName == "ExternalDisplay-Studio" && mac->pairedAt == 1763700000);
    CHECK(old.forList("", "ExternalDisplay-Studio") == mac);       // shown as paired
    CHECK(old.forList(kIdA, "ExternalDisplay-Studio") == mac);     // also a D2 Mac under that name
    CHECK(old.forList(kIdA, "ExternalDisplay-Other") == nullptr);
    CHECK(old.deviceIdFor(kIdA, "ExternalDisplay-Studio", "other-main") == kMain);

    // It authenticates as Mac A: the record becomes A's
    old.attach(kIdA);
    CHECK(old.find(kIdA) && old.find(kIdA)->key[0] == 0x5b && !old.find("") && old.macs().size() == 1);

    // D2 stored the Mac's ID: it is that Mac's record at once
    PairingStore d2;
    CHECK(d2.migrate("SERVER=Studio\nMAC_ID=" + kIdA + "\nKEY=" + key + "\n", kMain, "ExternalDisplay-Studio", 1));
    CHECK(d2.find(kIdA) && d2.find(kIdA)->serviceName.empty() && !d2.find(""));

    PairingStore none;
    CHECK(!none.migrate("SERVER=x\nKEY=short\n", kMain, "", 1) && none.macs().empty());
    CHECK(!none.migrate("SERVER=x\nKEY=" + key + "\n", "", "", 1));    // without the device ID the Mac would not know this PC
}

static void TestDeviceIds() {
    std::printf("Device IDs: the main one, unless a Mac was paired again\n");
    PairingStore store;
    store.save(Mac(kIdA, "Studio", kMain, 0xA1));
    store.save(Mac(kIdB, "Desk", "own-id-of-b", 0xB2));
    CHECK(store.deviceIdFor(kIdA, "", kMain) == kMain);
    CHECK(store.deviceIdFor(kIdB, "", kMain) == "own-id-of-b");
    CHECK(store.deviceIdFor("", "", kMain) == kMain);                  // a typed address: the main one
    CHECK(store.deviceIdFor("aaaabbbbccccddddeeeeffff00001111", "", kMain) == kMain);   // a new Mac
}

static void TestDecisions() {
    std::printf("After KEY_EXCHANGE: the right key, asking first, reconnecting; never removing\n");
    PairingStore store;
    store.save(Mac(kIdA, "Studio", kMain, 0xA1, "ExternalDisplay-Studio"));
    store.save(Mac(kIdB, "Desk", "own-id-of-b", 0xB2, "ExternalDisplay-Desk"));
    const std::string before = store.format();

    KeyExchangeFacts kx;
    kx.sentDeviceId = kMain;
    kx.macSaysPaired = true;
    kx.macId = kIdA;
    PairingDecision d = DecideAfterKeyExchange(store, kx);
    CHECK(d.action == PairingAction::UseKey && d.key == Key(0xA1) && d.recordId == kIdA);

    // B was paired again: HELLO to B must carry B's own ID (a typed address sent the main one)
    kx.macId = kIdB;
    d = DecideAfterKeyExchange(store, kx);
    CHECK(d.action == PairingAction::Reconnect && d.deviceId == "own-id-of-b");
    kx.sentDeviceId = "own-id-of-b";
    d = DecideAfterKeyExchange(store, kx);
    CHECK(d.action == PairingAction::UseKey && d.key == Key(0xB2));
    // Once only: still the wrong ID after reconnecting means no key for that one
    kx.sentDeviceId = kMain;
    kx.alreadyReconnected = true;
    CHECK(DecideAfterKeyExchange(store, kx).action == PairingAction::NoKey);
    kx.alreadyReconnected = false;

    // A Mac that knows this PC but has no record here (forgotten here)
    kx.macId = "aaaabbbbccccddddeeeeffff00001111";
    d = DecideAfterKeyExchange(store, kx);
    CHECK(d.action == PairingAction::NoKey && d.recordId == kx.macId);

    // "New pairing" from A, whose key this PC holds: A forgot this PC, or it is
    // not A (a pretender with A's ID). Ask; the record stays.
    kx.macSaysPaired = false;
    kx.macId = kIdA;
    d = DecideAfterKeyExchange(store, kx);
    CHECK(d.action == PairingAction::AskFirst && d.recordId == kIdA);
    // A new Mac: the code
    kx.macId = "aaaabbbbccccddddeeeeffff00001111";
    CHECK(DecideAfterKeyExchange(store, kx).action == PairingAction::NewPairing);

    // Macs without an ID (0.1.0): the one record without an ID
    PairingStore old;
    old.save(Mac("", "Mac at 192.168.1.5", kMain, 0xC3, "ExternalDisplay-Old"));
    KeyExchangeFacts legacy;
    legacy.sentDeviceId = kMain;
    legacy.macSaysPaired = true;
    d = DecideAfterKeyExchange(old, legacy);
    CHECK(d.action == PairingAction::UseKey && d.key == Key(0xC3) && d.recordId.empty());
    legacy.sentDeviceId = "another";
    CHECK(DecideAfterKeyExchange(old, legacy).action == PairingAction::NoKey);
    legacy.sentDeviceId = kMain;
    legacy.macSaysPaired = false;
    legacy.serviceName = "ExternalDisplay-Old";                        // the Mac last seen under that name
    CHECK(DecideAfterKeyExchange(old, legacy).action == PairingAction::AskFirst);
    legacy.serviceName = "ExternalDisplay-Other";                      // another old Mac: as 0.1.0, a new pairing
    CHECK(DecideAfterKeyExchange(old, legacy).action == PairingAction::NewPairing);
    legacy.serviceName.clear();                                        // a typed address
    CHECK(DecideAfterKeyExchange(old, legacy).action == PairingAction::NewPairing);

    // A Mac with an ID, paired before D2 (the record without an ID): its key is
    // tried, and attached when it works
    KeyExchangeFacts upgraded;
    upgraded.sentDeviceId = kMain;
    upgraded.macSaysPaired = true;
    upgraded.macId = kIdA;
    d = DecideAfterKeyExchange(old, upgraded);
    CHECK(d.action == PairingAction::UseKey && d.key == Key(0xC3) && d.recordId.empty());

    // Pairing again with a fresh device ID (the user agreed): the code, never
    // back to the old device ID of the record
    KeyExchangeFacts again;
    again.sentDeviceId = "fresh-id-for-a";
    again.macSaysPaired = false;
    again.macId = kIdA;
    again.pairingAgain = true;
    d = DecideAfterKeyExchange(store, again);
    CHECK(d.action == PairingAction::NewPairing && d.recordId == kIdA);
    again.pairingAgain = false;                                        // without the flag it would go back
    CHECK(DecideAfterKeyExchange(store, again).action == PairingAction::Reconnect);

    CHECK(store.format() == before);                                   // deciding changed nothing
}

int main() {
    TestFormat();
    TestRememberedAddresses();
    TestDamagedFiles();
    TestFiftyMacs();
    TestMigration();
    TestDeviceIds();
    TestDecisions();
    std::printf("\n%d checks, %d failed\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
