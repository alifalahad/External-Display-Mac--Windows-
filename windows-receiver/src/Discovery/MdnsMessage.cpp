// =============================================================================
// MdnsMessage.cpp — mDNS answers → records
// =============================================================================

#include "Discovery/MdnsMessage.h"

namespace mdns {

namespace {

constexpr size_t kHeaderSize = 12;
constexpr size_t kMaxNameLength = 255;   // RFC 1035, in wire format
constexpr int kMaxJumps = 32;            // compression pointers followed per name

uint16_t ReadU16(const uint8_t* p) { return static_cast<uint16_t>((p[0] << 8) | p[1]); }
uint32_t ReadU32(const uint8_t* p) {
    return (static_cast<uint32_t>(p[0]) << 24) | (static_cast<uint32_t>(p[1]) << 16) |
           (static_cast<uint32_t>(p[2]) << 8) | p[3];
}

/// Read the name at `offset`; afterwards `offset` points behind it (behind the
/// first pointer, if any). False for a damaged name.
bool ReadName(const uint8_t* data, size_t length, size_t& offset, Name& out) {
    out.clear();
    size_t pos = offset;
    size_t wireLength = 1;
    bool jumped = false;
    int jumps = 0;
    while (true) {
        if (pos >= length) return false;
        const uint8_t len = data[pos];
        if (len == 0) {
            if (!jumped) offset = pos + 1;
            return true;
        }
        if ((len & 0xC0) == 0xC0) {
            if (pos + 1 >= length || ++jumps > kMaxJumps) return false;
            const size_t target = (static_cast<size_t>(len & 0x3F) << 8) | data[pos + 1];
            if (target >= pos) return false;   // only backwards: no loops
            if (!jumped) offset = pos + 2;
            jumped = true;
            pos = target;
            continue;
        }
        if (len & 0xC0) return false;          // 0x40 / 0x80: label types nobody uses
        if (pos + 1 + len > length) return false;
        wireLength += len + 1;
        if (wireLength > kMaxNameLength) return false;
        out.emplace_back(reinterpret_cast<const char*>(data + pos + 1), len);
        pos += 1 + len;
    }
}

char LowerAscii(char c) { return (c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c; }

bool SameLabel(const std::string& a, const std::string& b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); i++) {
        if (LowerAscii(a[i]) != LowerAscii(b[i])) return false;
    }
    return true;
}

} // namespace

bool ParseResponse(const uint8_t* data, size_t length, std::vector<Record>& out) {
    out.clear();
    if (!data || length < kHeaderSize) return false;
    const uint16_t flags = ReadU16(data + 2);
    if (!(flags & 0x8000)) return false;       // a query, not an answer
    const uint16_t questions = ReadU16(data + 4);
    const uint32_t records = static_cast<uint32_t>(ReadU16(data + 6)) + ReadU16(data + 8) + ReadU16(data + 10);

    size_t offset = kHeaderSize;
    Name name;
    for (uint16_t i = 0; i < questions; i++) {
        if (!ReadName(data, length, offset, name) || offset + 4 > length) return true;
        offset += 4;                           // type, class
    }
    for (uint32_t i = 0; i < records; i++) {
        Record r;
        if (!ReadName(data, length, offset, r.name) || offset + 10 > length) return true;
        r.type = ReadU16(data + offset);
        // offset + 2: class, with the cache-flush bit on top: not needed here
        r.ttl = ReadU32(data + offset + 4);
        const size_t rdLength = ReadU16(data + offset + 8);
        offset += 10;
        if (offset + rdLength > length) return true;
        const size_t rdEnd = offset + rdLength;

        bool keep = true;
        switch (r.type) {
            case kTypePtr: {
                size_t at = offset;   // the name may point back into the packet, but must end in its record
                keep = ReadName(data, length, at, r.target) && at <= rdEnd;
                break;
            }
            case kTypeSrv: {
                size_t at = offset + 6;
                keep = rdLength >= 7 && ReadName(data, length, at, r.target) && at <= rdEnd;
                if (keep) r.port = ReadU16(data + offset + 4);
                break;
            }
            case kTypeA:
                keep = rdLength == 4;
                if (keep) {
                    const uint8_t* a = data + offset;
                    r.ipv4 = std::to_string(a[0]) + "." + std::to_string(a[1]) + "." +
                             std::to_string(a[2]) + "." + std::to_string(a[3]);
                }
                break;
            case kTypeTxt:
                for (size_t at = offset; at < rdEnd;) {
                    const size_t len = data[at];
                    if (at + 1 + len > rdEnd) { keep = false; break; }
                    r.txt.emplace_back(reinterpret_cast<const char*>(data + at + 1), len);
                    at += 1 + len;
                }
                break;
            default:
                keep = false;                  // NSEC, AAAA, …: not needed
                break;
        }
        if (keep) out.push_back(std::move(r));
        offset = rdEnd;
    }
    return true;
}

bool SameName(const Name& a, const Name& b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); i++) {
        if (!SameLabel(a[i], b[i])) return false;
    }
    return true;
}

bool IsInstanceOf(const Name& name, const Name& suffix) {
    if (name.size() != suffix.size() + 1 || name[0].empty()) return false;
    for (size_t i = 0; i < suffix.size(); i++) {
        if (!SameLabel(name[i + 1], suffix[i])) return false;
    }
    return true;
}

std::string Lower(std::string text) {
    for (char& c : text) c = LowerAscii(c);
    return text;
}

std::string ToString(const Name& name) {
    std::string text;
    for (const std::string& label : name) {
        if (!text.empty()) text += '.';
        text += label;
    }
    return text;
}

std::vector<uint8_t> BuildQuery(const Name& type) {
    std::vector<uint8_t> packet = { 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0 };   // one question
    for (const std::string& label : type) {
        packet.push_back(static_cast<uint8_t>(label.size()));
        packet.insert(packet.end(), label.begin(), label.end());
    }
    packet.push_back(0);
    packet.insert(packet.end(), { 0, kTypePtr, 0, 1 });                     // PTR, IN
    return packet;
}

} // namespace mdns
