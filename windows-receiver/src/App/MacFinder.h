#pragma once
// =============================================================================
// MacFinder.h — Find Mac senders on the network (mDNS) in the background
// =============================================================================
// The receiver window shows what is found; nothing blocks the UI thread.
// Macs on other networks come through Tailscale, where it is (TailnetFinder).
// Macs that quit or go silent leave the list (DEVICES.md D1). From D2 on a
// Mac also says its ID, name and port (TXT and SRV records). The Mac the user
// picks is remembered (receiver-settings.txt next to the .exe, Settings.h)
// and comes first in the list next time (MacChooser).
// =============================================================================

#include <winsock2.h>   // before anything that includes windows.h

#include "App/StatusText.h"
#include "App/TailnetFinder.h"
#include "Discovery/ServiceDiscovery.h"

#include <functional>
#include <mutex>
#include <string>
#include <vector>

class MacFinder {
public:
    MacFinder();
    ~MacFinder();
    MacFinder(const MacFinder&) = delete;
    MacFinder& operator=(const MacFinder&) = delete;

    /// Macs that answer now (with an IPv4 address), in discovery order. Each
    /// with all its addresses, those in this PC's networks first (D7). Then
    /// the ones on other networks.
    std::vector<FoundMac> found() const;
    /// Tailscale on this PC (TailnetFinder): for the search screen's help
    NetworkFacts::Tailscale tailscale() const { return tailnet_.state(); }

private:
    WSADATA wsa_{};
    ServiceDiscovery discovery_;
    TailnetFinder tailnet_;
    mutable std::mutex mutex_;
    std::vector<FoundMac> found_;
};

/// Look up one Mac's current addresses (they may have changed: DHCP, other
/// network): by its ID when known (it survives a rename), else by its service
/// name. Blocks up to timeoutMs, or until keepGoing() says false (checked
/// every 100 ms); empty if it does not answer.
std::vector<std::string> FindMacAddresses(const std::string& macId, const std::string& serviceName,
                                          int timeoutMs = 5000, const std::function<bool()>& keepGoing = {});

/// receiver-settings.txt next to the .exe (Settings.h)
std::string ReceiverSettingsPath();
