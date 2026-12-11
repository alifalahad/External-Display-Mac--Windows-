// =============================================================================
// ServiceTable.cpp — Which Macs answer now
// =============================================================================

#include "Discovery/ServiceTable.h"
#include "Network/HandshakeExtension.h"

#include <algorithm>
#include <iterator>
#include <set>

namespace {

bool SameAnnouncement(const DiscoveredService& a, const DiscoveredService& b) {
    return a.addresses == b.addresses && a.port == b.port && a.txt == b.txt;
}

} // namespace

TxtInfo ParseTxt(const std::vector<std::string>& strings) {
    TxtInfo info;
    std::set<std::string> keys;
    for (const std::string& entry : strings) {
        const size_t equals = entry.find('=');
        std::string key = entry.substr(0, equals);
        if (key.empty()) continue;   // "" or "=value": no key
        bool printable = true;
        for (char& c : key) {
            const unsigned char u = static_cast<unsigned char>(c);
            if (u < 0x20 || u > 0x7E) printable = false;
            if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
        }
        if (!printable || !keys.insert(key).second) continue;   // only the first of a key counts
        if (equals == std::string::npos) continue;              // a flag without value: none of ours
        const std::string value = entry.substr(equals + 1);
        if (key == "id") {
            exdp::MacId id;
            if (exdp::MacIdFromHex(value, id)) info.macId = exdp::MacIdToHex(id);
        } else if (key == "name") {
            info.name = exdp::SanitizeName(value);
        } else if (key == "app") {
            info.appVersion = exdp::SanitizeName(value, exdp::MAX_VERSION_BYTES);
        } else if (key == "proto") {
            const bool digits = !value.empty() && value.size() <= 3 &&
                                std::all_of(value.begin(), value.end(), [](char c) { return c >= '0' && c <= '9'; });
            if (digits) info.protocol = value;
        } else if (key == "pw") {
            info.password = value == "1";
        }
    }
    return info;
}

std::vector<ServiceTable::Event> ServiceTable::apply(const std::vector<mdns::Record>& records,
                                                     const std::string& fromIp, double nowS) {
    std::vector<Event> events;

    // A host's A records in this answer replace the addresses known before
    std::map<std::string, std::vector<std::string>> fresh;
    for (const mdns::Record& r : records) {
        if (r.type != mdns::kTypeA || r.ttl == 0 || r.ipv4.empty()) continue;
        std::vector<std::string>& list = fresh[mdns::Lower(mdns::ToString(r.name))];
        if (std::find(list.begin(), list.end(), r.ipv4) == list.end()) list.push_back(r.ipv4);
    }
    for (auto& [host, list] : fresh) hosts_[host] = Host{ list, nowS };
    while (hosts_.size() > kMaxHosts) {
        auto stalest = std::min_element(hosts_.begin(), hosts_.end(),
                                        [](const auto& a, const auto& b) { return a.second.lastSeen < b.second.lastSeen; });
        hosts_.erase(stalest);
    }

    // The services this answer mentions, and those saying goodbye
    struct Seen {
        bool srv = false;
        std::string host;
        uint16_t port = 0;
    };
    std::map<std::string, Seen> seen;
    std::map<std::string, TxtInfo> txtOf;   // D2: who the Mac says it is
    std::vector<std::string> gone;
    for (const mdns::Record& r : records) {
        std::string service;
        if (r.type == mdns::kTypePtr && mdns::SameName(r.name, type_) && mdns::IsInstanceOf(r.target, type_)) {
            service = r.target[0];
        } else if (r.type == mdns::kTypeSrv && mdns::IsInstanceOf(r.name, type_)) {
            service = r.name[0];
        } else if (r.type == mdns::kTypeTxt && mdns::IsInstanceOf(r.name, type_)) {
            if (r.ttl > 0) txtOf[r.name[0]] = ParseTxt(r.txt);   // its goodbye comes with the PTR's
            continue;
        } else {
            continue;
        }
        if (r.ttl == 0) {
            gone.push_back(service);
            continue;
        }
        Seen& s = seen[service];
        if (r.type == mdns::kTypeSrv) {
            s.srv = true;
            s.host = mdns::ToString(r.target);
            s.port = r.port;
        }
    }

    for (const std::string& name : gone) {
        seen.erase(name);
        auto it = entries_.find(name);
        if (it == entries_.end()) continue;
        if (it->second.service.resolved) events.push_back({ Change::Removed, it->second.service });
        entries_.erase(it);
    }
    for (const auto& [name, s] : seen) {
        if (entries_.count(name) == 0 && entries_.size() >= kMaxServices) {
            auto stalest = std::min_element(entries_.begin(), entries_.end(), [](const auto& a, const auto& b) {
                return a.second.lastSeen < b.second.lastSeen;
            });
            if (stalest->second.service.resolved) events.push_back({ Change::Removed, stalest->second.service });
            entries_.erase(stalest);
        }
        Entry& entry = entries_[name];
        const DiscoveredService before = entry.service;
        entry.service.name = name;
        if (s.srv) {
            entry.service.host = s.host;
            entry.service.port = s.port;
        }
        auto txt = txtOf.find(name);
        if (txt != txtOf.end()) entry.service.txt = txt->second;
        entry.lastSeen = nowS;
        resolve(entry, fromIp);
        if (!entry.service.resolved) continue;
        if (!before.resolved) {
            events.push_back({ Change::Added, entry.service });
        } else if (!SameAnnouncement(before, entry.service)) {
            events.push_back({ Change::Updated, entry.service });
        }
    }
    // A TXT record alone, for a Mac known from an earlier answer (a TXT record
    // without its PTR or SRV adds nothing: there is no port to connect to)
    for (const auto& [name, info] : txtOf) {
        auto it = entries_.find(name);
        if (seen.count(name) || it == entries_.end()) continue;
        const DiscoveredService before = it->second.service;
        it->second.service.txt = info;
        it->second.lastSeen = nowS;
        if (it->second.service.resolved && !SameAnnouncement(before, it->second.service)) {
            events.push_back({ Change::Updated, it->second.service });
        }
    }
    return events;
}

void ServiceTable::resolve(Entry& entry, const std::string& fromIp) const {
    std::vector<std::string> addresses;
    if (!entry.service.host.empty()) {
        auto host = hosts_.find(mdns::Lower(entry.service.host));
        if (host != hosts_.end()) addresses = host->second.addresses;
    }
    if (addresses.empty()) addresses = entry.service.addresses;   // what was known before
    if (addresses.empty() && !fromIp.empty()) addresses = { fromIp };
    entry.service.addresses = addresses;
    entry.service.ipAddress = addresses.empty() ? std::string() : addresses.front();
    entry.service.resolved = !addresses.empty();
}

std::vector<ServiceTable::Event> ServiceTable::expire(double nowS) {
    std::vector<Event> events;
    for (auto it = entries_.begin(); it != entries_.end();) {
        if (nowS - it->second.lastSeen > kStaleSeconds) {
            if (it->second.service.resolved) events.push_back({ Change::Removed, it->second.service });
            it = entries_.erase(it);
        } else {
            ++it;
        }
    }
    // Hosts unheard of for long may come back with other addresses
    for (auto it = hosts_.begin(); it != hosts_.end();) {
        it = nowS - it->second.lastSeen > 10 * kStaleSeconds ? hosts_.erase(it) : std::next(it);
    }
    return events;
}

std::vector<DiscoveredService> ServiceTable::services() const {
    std::vector<DiscoveredService> list;
    for (const auto& [name, entry] : entries_) {
        if (entry.service.resolved) list.push_back(entry.service);
    }
    return list;
}
