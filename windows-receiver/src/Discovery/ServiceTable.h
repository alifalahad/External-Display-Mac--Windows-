#pragma once
// =============================================================================
// ServiceTable.h — Which Macs answer now (portable, unit-tested)
// =============================================================================
// DEVICES.md D1. Fed with the records of every mDNS answer, it reports Macs
// that appear, move and go:
//   goodbye  a Mac quitting the app says so (its PTR record with TTL 0): at once
//   silence  no answer for kStaleSeconds (the PC asks every 3 s): the app
//            crashed, the Mac sleeps or left the network
// A Mac's addresses come from the A records of its SRV record's host, in this
// answer or an earlier one; without any, from the answer's sender.
// From D2 on a Mac's TXT record says who it is: its ID, the name chosen on it
// and its versions (ParseTxt). Only a hint for the list: the handshake proves
// the ID. A 0.1.0 Mac has none and is known by its service name.
// =============================================================================

#include "Discovery/MdnsMessage.h"

#include <cstdint>
#include <map>
#include <string>
#include <vector>

/// What a Mac's TXT record says (DEVICES.md D2). Every field may be empty.
struct TxtInfo {
    std::string macId;        // id=: exactly 32 hex digits, kept in lower case
    std::string name;         // name=: the name chosen on the Mac (SanitizeName)
    std::string appVersion;   // app=
    std::string protocol;     // proto=: digits
    bool password = false;    // pw=1: a new PC is asked for the Mac's password

    bool operator==(const TxtInfo& o) const {
        return macId == o.macId && name == o.name && appVersion == o.appVersion && protocol == o.protocol &&
               password == o.password;
    }
    bool operator!=(const TxtInfo& o) const { return !(*this == o); }
};

/// "key=value" strings (RFC 6763 §6): keys without case, only the first of a
/// key counts, strings without a key or with unprintable keys are skipped,
/// values that break the rules above are dropped
TxtInfo ParseTxt(const std::vector<std::string>& strings);

struct DiscoveredService {
    std::string name;                     // e.g. "ExternalDisplay-Alif's MacBook Air"
    std::string host;                     // e.g. "Alifs-MacBook-Air.local" (empty: not known yet)
    std::string ipAddress;                // the first of `addresses`
    std::vector<std::string> addresses;   // IPv4
    uint16_t port = 0;                    // 0: not announced yet
    bool resolved = false;                // has an address
    TxtInfo txt;                          // empty until the TXT record arrived (and from a 0.1.0 Mac)
};

class ServiceTable {
public:
    static constexpr double kStaleSeconds = 10.0;
    /// DEVICES.md D9: anyone can answer mDNS. A flood of made-up Macs and hosts
    /// cannot grow the list without end: the one heard of longest ago goes first.
    static constexpr size_t kMaxServices = 64;
    static constexpr size_t kMaxHosts = 256;

    enum class Change { Added, Updated, Removed };
    struct Event {
        Change change;
        DiscoveredService service;
    };

    /// Services of this type, e.g. {"_externaldisplay", "_tcp", "local"}
    explicit ServiceTable(mdns::Name serviceType) : type_(std::move(serviceType)) {}

    /// The records of one answer, sent by `fromIp`. nowS: any steady clock.
    std::vector<Event> apply(const std::vector<mdns::Record>& records, const std::string& fromIp, double nowS);
    /// Services silent for longer than kStaleSeconds
    std::vector<Event> expire(double nowS);

    std::vector<DiscoveredService> services() const;
    size_t trackedServices() const { return entries_.size(); }
    size_t trackedHosts() const { return hosts_.size(); }

private:
    struct Entry {
        DiscoveredService service;
        double lastSeen = 0;
    };
    struct Host {
        std::vector<std::string> addresses;
        double lastSeen = 0;
    };
    void resolve(Entry& entry, const std::string& fromIp) const;

    mdns::Name type_;
    std::map<std::string, Entry> entries_;   // by service name
    std::map<std::string, Host> hosts_;      // by lower-case host name
};
