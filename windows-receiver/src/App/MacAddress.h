#pragma once
// =============================================================================
// MacAddress.h — Reaching a Mac by its address (portable, unit-tested)
// =============================================================================
// DEVICES.md D7. Discovery uses multicast, which many networks block. So:
//   - an address can be typed: IPv4 or name.local, with an optional port;
//   - each paired Mac's last addresses are remembered (only ones where it
//     answered and proved who it is), and a paired Mac that discovery has
//     not found is listed with them: the Mac used last is tried at once;
//   - a Mac with several addresses (Wi-Fi and Ethernet) is tried on all of
//     them at once, the ones in this PC's own networks first.
// =============================================================================

#include "App/StatusText.h"

#include <cstdint>
#include <string>
#include <vector>

/// What was typed: "192.168.1.20", "192.168.1.20:9886", "studio.local", "Studio.local:9886",
/// "alifs-macbook-air" (a Tailscale machine's name)
struct TypedAddress {
    std::string host;        // an IPv4 address, or a name
    uint16_t port = 0;       // 0: the default
    bool isName = false;     // a name: resolved when connecting
};

/// False with `why` (for the dialog) when it is neither IPv4 nor a computer's name
bool ParseTypedAddress(const std::string& text, TypedAddress& out, std::string& why);

/// "192.168.1.20" → host byte order; false for anything else
bool ParseIPv4(const std::string& text, uint32_t& out);
inline bool IsIPv4(const std::string& text) {
    uint32_t ignored;
    return ParseIPv4(text, ignored);
}

/// One of this PC's IPv4 networks (host byte order)
struct LocalNetwork {
    uint32_t address = 0;
    int prefixLength = 0;     // 24 for 255.255.255.0
};

/// The addresses in one of this PC's networks first; the order is kept within each group
std::vector<std::string> OrderByNetwork(const std::vector<std::string>& addresses,
                                        const std::vector<LocalNetwork>& networks);

constexpr size_t kMaxRememberedAddresses = 4;

/// A Mac's remembered addresses with `address` first: no repeats, at most kMaxRememberedAddresses
std::vector<std::string> RememberAddress(std::vector<std::string> list, const std::string& address);

/// Discovered Macs, plus paired Macs discovery has not found (yet), listed with
/// their last known addresses (remembered = true). A discovered Mac that is also
/// remembered (same ID, or same service name) gets those as further addresses.
std::vector<FoundMac> MergeRemembered(std::vector<FoundMac> found, const std::vector<FoundMac>& remembered);
