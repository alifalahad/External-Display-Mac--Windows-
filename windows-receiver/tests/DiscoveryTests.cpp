// =============================================================================
// DiscoveryTests.cpp — Finding Macs: mDNS answers and the table of Macs
// =============================================================================
// DEVICES.md D1. Recorded answers from macOS's own mDNSResponder: two pretend
// Macs, "Test Mac" and "Office Mac", announced with dns-sd -P at the
// documentation addresses 192.0.2.10 and .11. Constructed packets cover what a
// recording cannot show: two addresses, odd names, damage, loops.
// Portable: builds with MSVC and with clang/gcc anywhere.
// =============================================================================

#include "Discovery/MdnsMessage.h"
#include "Discovery/ServiceTable.h"
#include "Discovery/TailscaleStatus.h"

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

static int gChecks = 0, gFailures = 0;
#define CHECK(cond) do { gChecks++; if (!(cond)) { gFailures++; \
    std::printf("  FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } } while (0)

static const mdns::Name kType = { "_externaldisplay", "_tcp", "local" };

// ── Recorded with tests' own dns-sd registrations (2026-11-20) ──────────────

// Both Macs in ONE answer: two PTRs, then SRV, TXT, A and NSEC as additional
// records. The receiver before D1 kept only the last Mac of a packet.
static const char* kAnswer0 =
    "00008400000000020000000a105f65787465726e616c646973706c6179045f746370056c6f63616c00000c0001000011"
    "94001d1a45787465726e616c446973706c61792d4f6666696365204d6163c00cc00c000c000100001194001b18457874"
    "65726e616c446973706c61792d54657374204d6163c00cc0330010800100001194000100c05c00108001000011940001"
    "000a6f66666963652d6d6163c02200018001000000f00004c000020b08746573742d6d6163c02200018001000000f000"
    "04c000020ac03300218001000011940008000000002694c091c05c00218001000011940008000000002694c0acc03300"
    "2f8001000011940009c03300050000800040c05c002f8001000011940009c05c00050000800040c091002f8001000000"
    "f00005c091000140c0ac002f8001000000f00005c0ac000140";
// The same Macs announced, everything as answers, plus a _services PTR
static const char* kAnswer1 =
    "0000840000000009000000041a45787465726e616c446973706c61792d4f6666696365204d6163105f65787465726e61"
    "6c646973706c6179045f746370056c6f63616c000010800100001194000100095f7365727669636573075f646e732d73"
    "64045f756470c03d000c0001000011940002c027c027000c0001000011940002c00c1845787465726e616c446973706c"
    "61792d54657374204d6163c0270010800100001194000100c027000c0001000011940002c0820a6f66666963652d6d61"
    "63c03d00018001000000f00004c000020b08746573742d6d6163c03d00018001000000f00004c000020ac00c00218001"
    "000011940008000000002694c0b6c08200218001000011940008000000002694c0d1c00c002f8001000011940009c00c"
    "00050000800040c082002f8001000011940009c08200050000800040c0b6002f8001000000f00005c0b6000140c0d100"
    "2f8001000000f00005c0d1000140";
// "Office Mac" quits (sent twice), then "Test Mac"
static const char* kGoodbyeOffice =
    "000084000000000100000000105f65787465726e616c646973706c6179045f746370056c6f63616c00000c0001000000"
    "00001d1a45787465726e616c446973706c61792d4f6666696365204d6163c00c";
static const char* kGoodbyeTest =
    "000084000000000100000000105f65787465726e616c646973706c6179045f746370056c6f63616c00000c0001000000"
    "00001b1845787465726e616c446973706c61792d54657374204d6163c00c";

static std::vector<uint8_t> FromHex(const char* hex) {
    std::vector<uint8_t> out;
    for (size_t i = 0; hex[i] && hex[i + 1]; i += 2) {
        out.push_back(static_cast<uint8_t>(std::stoi(std::string(hex + i, 2), nullptr, 16)));
    }
    return out;
}

static std::vector<mdns::Record> Parse(const std::vector<uint8_t>& packet, bool* ok = nullptr) {
    std::vector<mdns::Record> records;
    const bool parsed = mdns::ParseResponse(packet.data(), packet.size(), records);
    if (ok) *ok = parsed;
    return records;
}

static int Count(const std::vector<ServiceTable::Event>& events, ServiceTable::Change change) {
    int n = 0;
    for (const auto& e : events) n += e.change == change;
    return n;
}

static const DiscoveredService* Find(const std::vector<ServiceTable::Event>& events, const std::string& name) {
    for (const auto& e : events) if (e.service.name == name) return &e.service;
    return nullptr;
}

// A Mac of D2 on (DEVICES.md D2), recorded the same way: dns-sd -P "ExternalDisplay-Studio"
// on port 9886, studio-mac.local 192.0.2.30, with the TXT record a Mac app announces:
// proto=2 app=0.2.0 id=00112233445566778899aabbccddeeff name=Studio ’s Mac
static const char* kAnswerD2 =
    "000084000000000100000005105f65787465726e616c646973706c6179045f746370056c6f63616c00000c0001000011"
    "9400191645787465726e616c446973706c61792d53747564696fc00cc0330010800100001194004b0770726f746f3d32"
    "096170703d302e322e302369643d3030313132323333343435353636373738383939616162626363646465656666146e"
    "616d653d53747564696f20e2809973204d61630a73747564696f2d6d6163c02200018001000000f00004c000021ec033"
    "0021800100001194000800000000269ec0a3c033002f8001000011940009c03300050000800040c0a3002f8001000000"
    "f00005c0a3000140";

// ── Constructed packets ─────────────────────────────────────────────────────

struct Builder {
    std::vector<uint8_t> bytes = std::vector<uint8_t>(12, 0);
    uint16_t records = 0;
    explicit Builder(uint16_t flags = 0x8400) {
        bytes[2] = static_cast<uint8_t>(flags >> 8);
        bytes[3] = static_cast<uint8_t>(flags);
    }
    static void PutName(std::vector<uint8_t>& out, const mdns::Name& name) {
        for (const std::string& label : name) {
            out.push_back(static_cast<uint8_t>(label.size()));
            out.insert(out.end(), label.begin(), label.end());
        }
        out.push_back(0);
    }
    void Record(const mdns::Name& name, uint16_t type, uint32_t ttl, const std::vector<uint8_t>& rdata) {
        PutName(bytes, name);
        const uint8_t head[] = { static_cast<uint8_t>(type >> 8), static_cast<uint8_t>(type), 0x80, 0x01,
                                 static_cast<uint8_t>(ttl >> 24), static_cast<uint8_t>(ttl >> 16),
                                 static_cast<uint8_t>(ttl >> 8), static_cast<uint8_t>(ttl),
                                 static_cast<uint8_t>(rdata.size() >> 8), static_cast<uint8_t>(rdata.size()) };
        bytes.insert(bytes.end(), head, head + sizeof(head));
        bytes.insert(bytes.end(), rdata.begin(), rdata.end());
        records++;
        bytes[6] = static_cast<uint8_t>(records >> 8);
        bytes[7] = static_cast<uint8_t>(records);
    }
    void Ptr(const std::string& service, uint32_t ttl = 4500, const mdns::Name& type = kType) {
        mdns::Name target = type;
        target.insert(target.begin(), service);
        std::vector<uint8_t> rdata;
        PutName(rdata, target);
        Record(type, mdns::kTypePtr, ttl, rdata);
    }
    void Srv(const std::string& service, const mdns::Name& host, uint16_t port, uint32_t ttl = 120) {
        mdns::Name owner = kType;
        owner.insert(owner.begin(), service);
        std::vector<uint8_t> rdata = { 0, 0, 0, 0, static_cast<uint8_t>(port >> 8), static_cast<uint8_t>(port) };
        PutName(rdata, host);
        Record(owner, mdns::kTypeSrv, ttl, rdata);
    }
    void A(const mdns::Name& host, uint8_t a, uint8_t b, uint8_t c, uint8_t d, uint32_t ttl = 120) {
        Record(host, mdns::kTypeA, ttl, { a, b, c, d });
    }
    void Txt(const std::string& service, const std::vector<std::string>& strings, uint32_t ttl = 4500) {
        mdns::Name owner = kType;
        owner.insert(owner.begin(), service);
        std::vector<uint8_t> rdata;
        for (const std::string& text : strings) {
            rdata.push_back(static_cast<uint8_t>(text.size()));
            rdata.insert(rdata.end(), text.begin(), text.end());
        }
        Record(owner, mdns::kTypeTxt, ttl, rdata);
    }
};

// ── Tests ───────────────────────────────────────────────────────────────────

static void TestRecordedAnswers() {
    std::printf("Recorded answers: two Macs in one packet, announcements, goodbyes\n");
    bool ok = false;
    std::vector<mdns::Record> records = Parse(FromHex(kAnswer0), &ok);
    CHECK(ok);
    int ptr = 0, srv = 0, a = 0, txt = 0;
    for (const auto& r : records) {
        ptr += r.type == mdns::kTypePtr;
        srv += r.type == mdns::kTypeSrv;
        a += r.type == mdns::kTypeA;
        txt += r.type == mdns::kTypeTxt;
    }
    CHECK(ptr == 2 && srv == 2 && a == 2 && txt == 2);   // the 4 NSEC records are skipped
    CHECK(records.size() == 8);

    ServiceTable table(kType);
    std::vector<ServiceTable::Event> events = table.apply(records, "192.0.2.1", 0.0);
    CHECK(Count(events, ServiceTable::Change::Added) == 2);   // both Macs, not just the last one
    const DiscoveredService* office = Find(events, "ExternalDisplay-Office Mac");
    const DiscoveredService* test = Find(events, "ExternalDisplay-Test Mac");
    CHECK(office && office->ipAddress == "192.0.2.11" && office->port == 9876 && office->host == "office-mac.local");
    CHECK(test && test->ipAddress == "192.0.2.10" && test->port == 9876);
    CHECK(table.services().size() == 2);

    // The announcement repeats what is known: no events; _services is not a Mac
    CHECK(table.apply(Parse(FromHex(kAnswer1)), "192.0.2.1", 1.0).empty());
    ServiceTable fresh(kType);
    events = fresh.apply(Parse(FromHex(kAnswer1)), "192.0.2.1", 0.0);
    CHECK(Count(events, ServiceTable::Change::Added) == 2 && fresh.services().size() == 2);
    CHECK(Find(events, "ExternalDisplay-Test Mac") && Find(events, "ExternalDisplay-Test Mac")->ipAddress == "192.0.2.10");

    // Goodbyes: Office Mac leaves at once, a repeated goodbye changes nothing
    events = table.apply(Parse(FromHex(kGoodbyeOffice)), "192.0.2.1", 2.0);
    CHECK(events.size() == 1 && events[0].change == ServiceTable::Change::Removed &&
          events[0].service.name == "ExternalDisplay-Office Mac");
    CHECK(table.apply(Parse(FromHex(kGoodbyeOffice)), "192.0.2.1", 2.1).empty());
    CHECK(table.services().size() == 1 && table.services()[0].name == "ExternalDisplay-Test Mac");
    events = table.apply(Parse(FromHex(kGoodbyeTest)), "192.0.2.1", 2.2);
    CHECK(Count(events, ServiceTable::Change::Removed) == 1 && table.services().empty());
}

static void TestSilence() {
    std::printf("Silence: a Mac that stops answering leaves after 10 s\n");
    ServiceTable table(kType);
    table.apply(Parse(FromHex(kAnswer0)), "192.0.2.1", 0.0);
    CHECK(table.expire(9.0).empty());
    table.apply(Parse(FromHex(kAnswer1)), "192.0.2.1", 5.0);      // answered again
    CHECK(table.expire(14.0).empty());
    std::vector<ServiceTable::Event> events = table.expire(15.5);
    CHECK(Count(events, ServiceTable::Change::Removed) == 2 && table.services().empty());

    // Back after the silence: listed again, with its address
    events = table.apply(Parse(FromHex(kAnswer0)), "192.0.2.1", 30.0);
    CHECK(Count(events, ServiceTable::Change::Added) == 2 && table.services().size() == 2);
    // One of two goes quiet: only that one leaves
    Builder office;
    office.Ptr("ExternalDisplay-Office Mac");
    office.Srv("ExternalDisplay-Office Mac", { "office-mac", "local" }, 9876);
    table.apply(Parse(office.bytes), "192.0.2.11", 36.0);
    events = table.expire(40.5);
    CHECK(events.size() == 1 && events[0].service.name == "ExternalDisplay-Test Mac");
    CHECK(table.services().size() == 1 && table.services()[0].ipAddress == "192.0.2.11");
}

static void TestConstructedAnswers() {
    std::printf("Constructed answers: two addresses, moves, odd names, other services\n");
    const mdns::Name host = { "Studio", "local" };
    ServiceTable table(kType);

    // Ethernet and Wi-Fi: two addresses for one host
    Builder two;
    two.Ptr("ExternalDisplay-Studio");
    two.Srv("ExternalDisplay-Studio", host, 9876);
    two.A({ "studio", "LOCAL" }, 192, 0, 2, 20);   // host names compare without case
    two.A(host, 192, 0, 2, 21);
    std::vector<ServiceTable::Event> events = table.apply(Parse(two.bytes), "192.0.2.1", 0.0);
    CHECK(events.size() == 1 && events[0].service.addresses.size() == 2 &&
          events[0].service.ipAddress == "192.0.2.20" && events[0].service.addresses[1] == "192.0.2.21");

    // It moved: a new address is an update
    Builder moved;
    moved.Ptr("ExternalDisplay-Studio");
    moved.A(host, 192, 0, 2, 30);
    events = table.apply(Parse(moved.bytes), "192.0.2.1", 1.0);
    CHECK(events.size() == 1 && events[0].change == ServiceTable::Change::Updated &&
          events[0].service.ipAddress == "192.0.2.30");

    // No SRV and no A: the sender's address, as before D1
    Builder bare;
    bare.Ptr("ExternalDisplay-Mr. Smith's Mac");   // a dot inside the name
    events = table.apply(Parse(bare.bytes), "192.0.2.40", 2.0);
    CHECK(events.size() == 1 && events[0].service.name == "ExternalDisplay-Mr. Smith's Mac" &&
          events[0].service.ipAddress == "192.0.2.40" && events[0].service.port == 0);

    // The type compares without case; other services are not Macs
    Builder mixed;
    mixed.Ptr("ExternalDisplay-Loud", 4500, { "_ExternalDisplay", "_TCP", "Local" });
    mixed.Ptr("Living Room", 4500, { "_airplay", "_tcp", "local" });
    events = table.apply(Parse(mixed.bytes), "192.0.2.50", 3.0);
    CHECK(events.size() == 1 && events[0].service.name == "ExternalDisplay-Loud");

    // A goodbye in the same answer as its own PTR wins: the Mac is leaving
    Builder leaving;
    leaving.Ptr("ExternalDisplay-Studio", 0);
    leaving.Srv("ExternalDisplay-Studio", host, 9876, 0);
    events = table.apply(Parse(leaving.bytes), "192.0.2.1", 4.0);
    CHECK(events.size() == 1 && events[0].change == ServiceTable::Change::Removed);

    // A goodbye for a Mac never listed reports nothing
    Builder unknown;
    unknown.Ptr("ExternalDisplay-Never", 0);
    CHECK(table.apply(Parse(unknown.bytes), "192.0.2.1", 5.0).empty());

    // An address with TTL 0 is no address
    ServiceTable other(kType);
    Builder zeroA;
    zeroA.Ptr("ExternalDisplay-Zero");
    zeroA.Srv("ExternalDisplay-Zero", { "zero", "local" }, 9876);
    zeroA.A({ "zero", "local" }, 192, 0, 2, 60, 0);
    events = other.apply(Parse(zeroA.bytes), "192.0.2.61", 0.0);
    CHECK(events.size() == 1 && events[0].service.ipAddress == "192.0.2.61");

    // The query the receiver sends: one PTR question for the type
    const std::vector<uint8_t> query = mdns::BuildQuery(kType);
    CHECK(query.size() == 12 + 29 + 4 && query[5] == 1 && query[12] == 16);
    CHECK(query[query.size() - 3] == mdns::kTypePtr && query[query.size() - 1] == 1);
    std::vector<mdns::Record> none;
    CHECK(!mdns::ParseResponse(query.data(), query.size(), none));   // a query is not an answer
}

static void TestTxtRecords() {
    std::printf("TXT records (D2): ID, name, versions, the announced port; hostile values\n");
    // The rules (RFC 6763 §6)
    TxtInfo info = ParseTxt({ "id=000102030405060708090A0B0C0D0E0F", "name=Studio", "app=0.2.0", "proto=2" });
    CHECK(info.macId == "000102030405060708090a0b0c0d0e0f" && info.name == "Studio" && info.appVersion == "0.2.0" &&
          info.protocol == "2");
    CHECK(ParseTxt({}) == TxtInfo{} && ParseTxt({ "" }) == TxtInfo{});           // missing; dns-sd's empty record
    CHECK(ParseTxt({ "name=First", "NAME=Second" }).name == "First");             // keys without case, first wins
    CHECK(ParseTxt({ "id=xyz", "id=000102030405060708090a0b0c0d0e0f" }).macId.empty());   // the first counts
    CHECK(ParseTxt({ "name", "name=Late" }).name.empty());                        // a flag is the first "name"
    CHECK(ParseTxt({ "=Studio" }).name.empty() && ParseTxt({ "na\x01me=X" }).name.empty());
    CHECK(ParseTxt({ "name=caf\xC3" }).name == "caf\xEF\xBF\xBD");                // bad UTF-8 shown as U+FFFD
    CHECK(ParseTxt({ "name=Studio\nEvil\xE2\x80\xAE" }).name == "Studio Evil");    // line breaks, direction tricks
    CHECK(ParseTxt({ "name=" + std::string(200, 'a') }).name == std::string(63, 'a'));
    CHECK(ParseTxt({ "id=000102030405060708090a0b0c0d0e" }).macId.empty());       // 30 digits
    CHECK(ParseTxt({ "proto=two" }).protocol.empty() && ParseTxt({ "proto=1234" }).protocol.empty());

    // Recorded from mDNSResponder: everything arrives, with the announced port
    ServiceTable table(kType);
    std::vector<ServiceTable::Event> events = table.apply(Parse(FromHex(kAnswerD2)), "192.0.2.1", 0.0);
    CHECK(events.size() == 1 && events[0].change == ServiceTable::Change::Added);
    const DiscoveredService* studio = Find(events, "ExternalDisplay-Studio");
    CHECK(studio && studio->port == 9886 && studio->ipAddress == "192.0.2.30");
    CHECK(studio && studio->txt.macId == "00112233445566778899aabbccddeeff" &&
          studio->txt.name == "Studio \xE2\x80\x99s Mac" && studio->txt.appVersion == "0.2.0" &&
          studio->txt.protocol == "2");
    CHECK(table.apply(Parse(FromHex(kAnswerD2)), "192.0.2.1", 1.0).empty());     // nothing new

    // Renamed on the Mac: the same service answers with another name (an update)
    Builder renamed;
    renamed.Ptr("ExternalDisplay-Studio");
    renamed.Txt("ExternalDisplay-Studio", { "proto=2", "id=00112233445566778899aabbccddeeff", "name=Desk" });
    events = table.apply(Parse(renamed.bytes), "192.0.2.30", 2.0);
    CHECK(events.size() == 1 && events[0].change == ServiceTable::Change::Updated && events[0].service.txt.name == "Desk");
    CHECK(events.size() == 1 && events[0].service.port == 9886);                   // the SRV from before still counts

    // A TXT record alone: an update for a known Mac, nothing for an unknown one
    Builder txtOnly;
    txtOnly.Txt("ExternalDisplay-Studio", { "id=00112233445566778899aabbccddeeff", "name=Desk 2" });
    txtOnly.Txt("ExternalDisplay-Stranger", { "id=ffeeddccbbaa99887766554433221100", "name=Stranger" });
    events = table.apply(Parse(txtOnly.bytes), "192.0.2.30", 3.0);
    CHECK(events.size() == 1 && events[0].service.txt.name == "Desk 2");
    CHECK(table.services().size() == 1);
    // Its goodbye takes the TXT record with it
    Builder goodbye;
    goodbye.Ptr("ExternalDisplay-Studio", 0);
    events = table.apply(Parse(goodbye.bytes), "192.0.2.30", 4.0);
    CHECK(events.size() == 1 && events[0].change == ServiceTable::Change::Removed && table.services().empty());
}

static void TestDamagedPackets() {
    std::printf("Damaged and hostile packets: no crash, no loop, nothing invented\n");
    std::vector<mdns::Record> records;
    CHECK(!mdns::ParseResponse(nullptr, 0, records));
    const std::vector<uint8_t> full = FromHex(kAnswer0);
    CHECK(!mdns::ParseResponse(full.data(), 11, records));

    // Every truncation: the records before the cut, never more
    bool monotonic = true;
    size_t previous = 0;
    for (size_t n = 12; n <= full.size(); n++) {
        mdns::ParseResponse(full.data(), n, records);
        if (records.size() < previous) monotonic = false;
        previous = records.size();
    }
    CHECK(monotonic && previous == 8);

    // A name pointing at itself, and one pointing forwards
    Builder loop;
    loop.Ptr("ExternalDisplay-Loop");
    std::vector<uint8_t> self = loop.bytes;
    self[12] = 0xC0;
    self[13] = 12;
    CHECK(mdns::ParseResponse(self.data(), self.size(), records) && records.empty());
    std::vector<uint8_t> forward = loop.bytes;
    forward[12] = 0xC0;
    forward[13] = 40;
    CHECK(mdns::ParseResponse(forward.data(), forward.size(), records) && records.empty());

    // Label types 0x40 / 0x80, and a name longer than 255 bytes
    std::vector<uint8_t> extended = loop.bytes;
    extended[12] = 0x41;
    CHECK(mdns::ParseResponse(extended.data(), extended.size(), records) && records.empty());
    Builder longName;
    mdns::Name huge(5, std::string(60, 'x'));
    longName.Record(huge, mdns::kTypeA, 120, { 192, 0, 2, 1 });
    CHECK(mdns::ParseResponse(longName.bytes.data(), longName.bytes.size(), records) && records.empty());

    // Record data that does not fit its type
    Builder odd;
    odd.Record({ "a", "local" }, mdns::kTypeA, 120, { 1, 2, 3 });               // 3-byte address
    odd.Record(kType, mdns::kTypeSrv, 120, { 0, 0 });                             // SRV too short
    odd.Record({ "t", "local" }, mdns::kTypeTxt, 120, { 5, 'a', 'b' });         // TXT string past the end
    odd.A({ "fine", "local" }, 192, 0, 2, 7);
    CHECK(mdns::ParseResponse(odd.bytes.data(), odd.bytes.size(), records) && records.size() == 1 &&
          records[0].ipv4 == "192.0.2.7");

    // A record count far beyond the packet
    std::vector<uint8_t> counts = FromHex(kGoodbyeTest);
    counts[6] = counts[7] = counts[10] = counts[11] = 0xFF;
    CHECK(mdns::ParseResponse(counts.data(), counts.size(), records) && records.size() == 1);

    // Random packets, and random changes to a real one
    uint64_t state = 0x9E3779B97F4A7C15ULL;
    auto next = [&state] { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state; };
    bool survived = true;
    for (int i = 0; i < 3000; i++) {
        std::vector<uint8_t> packet;
        if (i % 2) {
            packet.resize(12 + next() % 400);
            for (auto& b : packet) b = static_cast<uint8_t>(next());
            packet[2] |= 0x80;
        } else {
            packet = full;
            for (int k = 0; k < 4; k++) packet[next() % packet.size()] = static_cast<uint8_t>(next());
        }
        ServiceTable table(kType);
        if (mdns::ParseResponse(packet.data(), packet.size(), records)) table.apply(records, "192.0.2.1", 0.0);
        if (table.services().size() > 50) survived = false;
    }
    CHECK(survived);
}

// ── Macs on other networks (Tailscale) ──────────────────────────────────────

static void TestTailscaleStatus() {
    std::printf("Tailscale: the Macs online in `tailscale status --json`, the password flag in TXT\n");
    const std::string json = R"({
      "Version": "1.80.0", "Self": { "HostName": "DESKTOP-1", "OS": "windows", "TailscaleIPs": ["100.101.1.2"] },
      "Peer": {
        "nodekey:aa": { "HostName": "Alif\u2019s MacBook Air", "DNSName": "alifs-macbook-air.tail1.ts.net.",
                        "OS": "macOS", "Online": true, "TailscaleIPs": ["fd7a:115c:a1e0::1", "100.88.7.6"] },
        "nodekey:bb": { "HostName": "Office iMac", "OS": "macOS", "Online": false, "TailscaleIPs": ["100.88.7.7"] },
        "nodekey:cc": { "HostName": "phone", "OS": "iOS", "Online": true, "TailscaleIPs": ["100.88.7.8"] },
        "nodekey:dd": { "HostName": "odd", "OS": "macOS", "Online": true, "TailscaleIPs": ["192.168.1.4"] }
      }
    })";
    const std::vector<TailscaleMac> macs = ParseTailscaleStatus(json);
    CHECK(macs.size() == 1);
    if (!macs.empty()) {
        CHECK(macs[0].machine == "Alif\xE2\x80\x99s MacBook Air" && macs[0].address == "100.88.7.6");
    }
    CHECK(ParseTailscaleStatus("").empty());
    CHECK(ParseTailscaleStatus("Tailscale is stopped.").empty());
    CHECK(ParseTailscaleStatus(R"({"Peer": {"x": {"OS": "macOS", "Online": true, "TailscaleIPs": ["100.64.0.1"]}}})").size() == 1);
    CHECK(ParseTailscaleStatus(R"({"Peer": {"x": {"OS": "macOS", "Online": true, "TailscaleIPs": ["100.64.0.1"]}}})" "x").empty());
    CHECK(ParseTailscaleStatus(std::string(200, '[')).empty());   // too deep: nothing, no crash
    CHECK(ParseTxt({ "id=000102030405060708090a0b0c0d0e0f", "pw=1" }).password);
    CHECK(!ParseTxt({ "pw=0" }).password && !ParseTxt({ "name=Studio" }).password);
    // Whether it is connected (1.1: the search screen says what to do)
    CHECK(ParseTailscaleBackend(R"({"BackendState": "Running", "Peer": {}})") == TailscaleBackend::Running);
    CHECK(ParseTailscaleBackend(R"({"BackendState": "NeedsLogin"})") == TailscaleBackend::NeedsLogin);
    CHECK(ParseTailscaleBackend(R"({"BackendState": "NeedsMachineAuth"})") == TailscaleBackend::NeedsLogin);
    CHECK(ParseTailscaleBackend(R"({"BackendState": "Stopped"})") == TailscaleBackend::Stopped);
    CHECK(ParseTailscaleBackend(R"({"BackendState": "Starting"})") == TailscaleBackend::Unknown);
    CHECK(ParseTailscaleBackend(R"({"BackendState": 3})") == TailscaleBackend::Unknown);
    CHECK(ParseTailscaleBackend("failed to connect to local tailscaled") == TailscaleBackend::Unknown);
    CHECK(ParseTailscaleBackend(json) == TailscaleBackend::Unknown);   // no state in it
}

int main() {
    TestTailscaleStatus();
    TestRecordedAnswers();
    TestSilence();
    TestConstructedAnswers();
    TestTxtRecords();
    TestDamagedPackets();
    std::printf("\n%d checks, %d failed\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
