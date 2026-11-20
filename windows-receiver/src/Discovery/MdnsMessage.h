#pragma once
// =============================================================================
// MdnsMessage.h — mDNS answers → records (portable, unit-tested)
// =============================================================================
// DEVICES.md D1. One answer can describe several Macs at once: PTR records
// name the services, SRV records give each one's host and port, A records the
// hosts' addresses (RFC 6762, RFC 6763). Names are kept as labels: a service's
// name is a single label and may itself contain dots.
//
// Anyone on the network can send these packets: every length and compression
// pointer is checked, and pointers may only point backwards (no loops).
// =============================================================================

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace mdns {

constexpr uint16_t kTypeA = 1;
constexpr uint16_t kTypePtr = 12;
constexpr uint16_t kTypeTxt = 16;
constexpr uint16_t kTypeSrv = 33;

/// A DNS name as labels, e.g. {"_externaldisplay", "_tcp", "local"}
using Name = std::vector<std::string>;

struct Record {
    Name name;                       // owner
    uint16_t type = 0;
    uint32_t ttl = 0;                // 0: a goodbye ("this record is gone")
    Name target;                     // PTR: the service; SRV: the host
    uint16_t port = 0;               // SRV
    std::string ipv4;                // A, dotted
    std::vector<std::string> txt;    // TXT strings
};

/// The records of a response (answers, authority, additional). False for a
/// query or a packet too short for a header. A damaged record ends parsing:
/// the records before it are kept.
bool ParseResponse(const uint8_t* data, size_t length, std::vector<Record>& out);

/// DNS names compare without regard to ASCII case
bool SameName(const Name& a, const Name& b);
/// `name` is one label followed by `suffix` (a service of type `suffix`)
bool IsInstanceOf(const Name& name, const Name& suffix);
std::string Lower(std::string text);
/// "label.label.label", for logs
std::string ToString(const Name& name);

/// A PTR question for `type`, as sent to 224.0.0.251:5353
std::vector<uint8_t> BuildQuery(const Name& type);

} // namespace mdns
