// =============================================================================
// MacAddress.cpp — Typed addresses, this PC's networks, remembered addresses
// =============================================================================

#include "App/MacAddress.h"

#include <algorithm>
#include <cctype>

namespace {

std::string Trim(const std::string& text) {
    size_t begin = 0, end = text.size();
    while (begin < end && std::isspace(static_cast<unsigned char>(text[begin]))) begin++;
    while (end > begin && std::isspace(static_cast<unsigned char>(text[end - 1]))) end--;
    return text.substr(begin, end - begin);
}

bool AllDigits(const std::string& text) {
    return !text.empty() && std::all_of(text.begin(), text.end(), [](char c) { return c >= '0' && c <= '9'; });
}

/// One label of a .local name: letters, digits, hyphens inside
bool ValidLabel(const std::string& label) {
    if (label.empty() || label.size() > 63 || label.front() == '-' || label.back() == '-') return false;
    return std::all_of(label.begin(), label.end(), [](char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-';
    });
}

bool InNetwork(uint32_t address, const LocalNetwork& network) {
    if (network.prefixLength <= 0 || network.prefixLength > 32) return false;
    const uint32_t mask = network.prefixLength == 32 ? 0xFFFFFFFFu : ~(0xFFFFFFFFu >> network.prefixLength);
    return (address & mask) == (network.address & mask);
}

bool SameMac(const FoundMac& a, const FoundMac& b) {
    if (!a.id.empty() && !b.id.empty()) return a.id == b.id;
    return !a.name.empty() && a.name == b.name;
}

} // namespace

bool ParseIPv4(const std::string& text, uint32_t& out) {
    if (std::count(text.begin(), text.end(), '.') != 3) return false;   // exactly four numbers
    uint32_t value = 0;
    size_t start = 0;
    for (int i = 0; i < 4; i++) {
        const size_t end = i < 3 ? text.find('.', start) : text.size();
        const std::string part = text.substr(start, end - start);
        if (!AllDigits(part) || part.size() > 3) return false;
        const int number = std::stoi(part);
        if (number > 255) return false;
        value = (value << 8) | static_cast<uint32_t>(number);
        start = end + 1;
    }
    out = value;
    return true;
}

bool ParseTypedAddress(const std::string& raw, TypedAddress& out, std::string& why) {
    const std::string example = "Type the address the Mac app shows, e.g. 192.168.1.20 or Alifs-MacBook-Air.local";
    std::string text = Trim(raw);
    if (text.empty()) {
        why = example + ".";
        return false;
    }
    TypedAddress typed;
    const size_t colon = text.rfind(':');
    if (colon != std::string::npos) {
        const std::string port = text.substr(colon + 1);
        if (!AllDigits(port) || port.size() > 5 || std::stoi(port) < 1 || std::stoi(port) > 65535) {
            why = "After the colon comes the Mac's port, a number from 1 to 65535 (e.g. :9886).";
            return false;
        }
        typed.port = static_cast<uint16_t>(std::stoi(port));
        text = text.substr(0, colon);
    }
    if (IsIPv4(text)) {
        typed.host = text;
        out = typed;
        return true;
    }
    // A Bonjour name: labels, ending in .local (a final dot is allowed)
    std::string name = text;
    if (!name.empty() && name.back() == '.') name.pop_back();
    std::string lower = name;
    std::transform(lower.begin(), lower.end(), lower.begin(), [](unsigned char c) { return std::tolower(c); });
    const std::string suffix = ".local";
    if (name.size() > 253 || lower.size() <= suffix.size() ||
        lower.compare(lower.size() - suffix.size(), suffix.size(), suffix) != 0) {
        why = example + " (an IPv4 address, or a name that ends in .local).";
        return false;
    }
    size_t start = 0;
    const std::string labels = name.substr(0, name.size() - suffix.size());
    while (start <= labels.size()) {
        const size_t dot = labels.find('.', start);
        if (!ValidLabel(labels.substr(start, dot == std::string::npos ? std::string::npos : dot - start))) {
            why = "A name may hold letters, digits and hyphens only. " + example + ".";
            return false;
        }
        if (dot == std::string::npos) break;
        start = dot + 1;
    }
    typed.host = name;
    typed.isName = true;
    out = typed;
    return true;
}

std::vector<std::string> OrderByNetwork(const std::vector<std::string>& addresses,
                                        const std::vector<LocalNetwork>& networks) {
    std::vector<std::string> near, far;
    for (const std::string& address : addresses) {
        uint32_t value = 0;
        const bool here = ParseIPv4(address, value) &&
                          std::any_of(networks.begin(), networks.end(),
                                      [&](const LocalNetwork& n) { return InNetwork(value, n); });
        (here ? near : far).push_back(address);
    }
    near.insert(near.end(), far.begin(), far.end());
    return near;
}

std::vector<std::string> RememberAddress(std::vector<std::string> list, const std::string& address) {
    if (address.empty()) return list;
    list.erase(std::remove(list.begin(), list.end(), address), list.end());
    list.insert(list.begin(), address);
    if (list.size() > kMaxRememberedAddresses) list.resize(kMaxRememberedAddresses);
    return list;
}

std::vector<FoundMac> MergeRemembered(std::vector<FoundMac> found, const std::vector<FoundMac>& remembered) {
    for (const FoundMac& known : remembered) {
        if (known.addresses.empty()) continue;   // never reached by address: nothing to try
        auto match = std::find_if(found.begin(), found.end(), [&](const FoundMac& f) { return SameMac(f, known); });
        if (match == found.end()) {
            FoundMac row = known;
            row.address = known.addresses.front();
            row.remembered = true;
            found.push_back(row);
            continue;
        }
        // Discovered now: what it announces first, its earlier addresses as further tries
        if (match->addresses.empty() && !match->address.empty()) match->addresses.push_back(match->address);
        for (const std::string& address : known.addresses) {
            if (std::find(match->addresses.begin(), match->addresses.end(), address) == match->addresses.end()) {
                match->addresses.push_back(address);
            }
        }
    }
    return found;
}
