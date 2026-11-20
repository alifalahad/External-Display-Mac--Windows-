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
// =============================================================================

#include "Discovery/MdnsMessage.h"

#include <cstdint>
#include <map>
#include <string>
#include <vector>

struct DiscoveredService {
    std::string name;                     // e.g. "ExternalDisplay-Alif's MacBook Air"
    std::string host;                     // e.g. "Alifs-MacBook-Air.local" (empty: not known yet)
    std::string ipAddress;                // the first of `addresses`
    std::vector<std::string> addresses;   // IPv4
    uint16_t port = 0;                    // 0: not announced yet
    bool resolved = false;                // has an address
};

class ServiceTable {
public:
    static constexpr double kStaleSeconds = 10.0;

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
