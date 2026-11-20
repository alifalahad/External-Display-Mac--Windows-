#pragma once
// =============================================================================
// MacFinder.h — Find Mac senders on the network (mDNS) in the background
// =============================================================================
// The receiver window shows what is found; nothing blocks the UI thread.
// Macs that quit or go silent leave the list (DEVICES.md D1). The Mac the
// user picks is remembered (receiver-settings.txt next to the .exe) and comes
// first in the list next time (MacChooser).
// =============================================================================

#include <winsock2.h>   // before anything that includes windows.h

#include "App/StatusText.h"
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

    /// Macs that answer now (with an IPv4 address), in discovery order
    std::vector<FoundMac> found() const;

    static std::string RememberedMac();
    static void RememberMac(const std::string& serviceName);

private:
    WSADATA wsa_{};
    ServiceDiscovery discovery_;
    mutable std::mutex mutex_;
    std::vector<FoundMac> found_;
};

/// Look up one Mac's current address (it may have changed: DHCP, other
/// network). Blocks up to timeoutMs, or until keepGoing() says false (checked
/// every 100 ms); returns "" if it does not answer.
std::string FindMacAddress(const std::string& serviceName, int timeoutMs = 5000,
                           const std::function<bool()>& keepGoing = {});
