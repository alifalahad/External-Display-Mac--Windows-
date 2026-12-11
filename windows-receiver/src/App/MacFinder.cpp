// =============================================================================
// MacFinder.cpp — Background mDNS search and remembered Mac
// =============================================================================

#include "App/MacFinder.h"
#include "App/Log.h"
#include "App/MacAddress.h"
#include "App/NetworkInfo.h"

#include <Windows.h>
#include <algorithm>

std::string ReceiverSettingsPath() {
    char exePath[MAX_PATH];
    GetModuleFileNameA(nullptr, exePath, MAX_PATH);
    std::string path(exePath);
    auto pos = path.find_last_of("\\/");
    if (pos != std::string::npos) path = path.substr(0, pos + 1);
    return path + "receiver-settings.txt";
}

MacFinder::MacFinder() {
    WSAStartup(MAKEWORD(2, 2), &wsa_);
    discovery_.setDiscoveryCallback([this](const DiscoveredService& svc) {
        if (svc.ipAddress.empty()) return;
        // D7: every address it announces, the ones in this PC's networks first
        FoundMac mac{ svc.name, svc.ipAddress, svc.port, svc.txt.macId, svc.txt.name };
        mac.addresses = OrderByNetwork(svc.addresses.empty() ? std::vector<std::string>{ svc.ipAddress } : svc.addresses,
                                       LocalNetworks());
        mac.address = mac.addresses.front();
        mac.password = svc.txt.password;
        std::lock_guard<std::mutex> lock(mutex_);
        for (auto& known : found_) {
            if (known.name == svc.name) {
                if (known.address != mac.address) {
                    LOG_INFO("Discovery") << MacDisplayName(mac) << " moved to " << mac.address;
                }
                if (MacDisplayName(known) != MacDisplayName(mac)) {
                    LOG_INFO("Discovery") << MacDisplayName(known) << " is now called " << MacDisplayName(mac);
                }
                known = mac;
                return;
            }
        }
        found_.push_back(mac);
        LOG_INFO("Discovery") << "Found " << MacDisplayName(mac) << " at " << mac.address << ":"
                              << (mac.port ? mac.port : 9876)
                              << (mac.id.empty() ? std::string(" (a Mac app from before D2)")
                                                 : " (ID " + mac.id.substr(0, 4) + "…)");
    });
    // DEVICES.md D1: a Mac that quits (goodbye) or stops answering leaves the list
    discovery_.setServiceRemovedCallback([this](const std::string& name) {
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = std::find_if(found_.begin(), found_.end(), [&name](const FoundMac& mac) { return mac.name == name; });
        if (it == found_.end()) return;
        found_.erase(it);
        LOG_INFO("Discovery") << FriendlyMacName(name) << " is gone (the app quit, the Mac sleeps or left the network)";
    });
    discovery_.startBrowsing();
}

MacFinder::~MacFinder() {
    discovery_.stopBrowsing();
    WSACleanup();
}

std::vector<FoundMac> MacFinder::found() const {
    std::vector<FoundMac> macs;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        macs = found_;
    }
    // A Mac that answers here needs no way round; its other address is one more to try
    for (const FoundMac& away : tailnet_.found()) {
        auto here = std::find_if(macs.begin(), macs.end(), [&away](const FoundMac& mac) { return mac.id == away.id; });
        if (here == macs.end()) {
            macs.push_back(away);
        } else if (std::find(here->addresses.begin(), here->addresses.end(), away.address) == here->addresses.end()) {
            here->addresses.push_back(away.address);
        }
    }
    return macs;
}

std::vector<std::string> FindMacAddresses(const std::string& macId, const std::string& serviceName, int timeoutMs,
                                          const std::function<bool()>& keepGoing) {
    if (macId.empty() && serviceName.empty()) return {};
    MacFinder finder;
    for (int waited = 0; waited < timeoutMs; waited += 100) {
        if (keepGoing && !keepGoing()) return {};
        for (const auto& mac : finder.found()) {
            if (macId.empty() ? mac.name == serviceName : mac.id == macId) return mac.addresses;
        }
        Sleep(100);
    }
    return {};
}
