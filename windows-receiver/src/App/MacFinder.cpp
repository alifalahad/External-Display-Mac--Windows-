// =============================================================================
// MacFinder.cpp — Background mDNS search and remembered Mac
// =============================================================================

#include "App/MacFinder.h"
#include "App/Log.h"

#include <Windows.h>
#include <algorithm>
#include <fstream>

namespace {

std::string SettingsPath() {
    char exePath[MAX_PATH];
    GetModuleFileNameA(nullptr, exePath, MAX_PATH);
    std::string path(exePath);
    auto pos = path.find_last_of("\\/");
    if (pos != std::string::npos) path = path.substr(0, pos + 1);
    return path + "receiver-settings.txt";
}

} // namespace

MacFinder::MacFinder() {
    WSAStartup(MAKEWORD(2, 2), &wsa_);
    discovery_.setDiscoveryCallback([this](const DiscoveredService& svc) {
        if (svc.ipAddress.empty()) return;
        std::lock_guard<std::mutex> lock(mutex_);
        for (auto& mac : found_) {
            if (mac.name == svc.name) {
                if (mac.address != svc.ipAddress) {
                    LOG_INFO("Discovery") << FriendlyMacName(svc.name) << " moved to " << svc.ipAddress;
                }
                mac.address = svc.ipAddress;
                return;
            }
        }
        found_.push_back({ svc.name, svc.ipAddress });
        LOG_INFO("Discovery") << "Found " << FriendlyMacName(svc.name) << " at " << svc.ipAddress;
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
    std::lock_guard<std::mutex> lock(mutex_);
    return found_;
}

std::string MacFinder::RememberedMac() {
    std::ifstream file(SettingsPath());
    std::string line;
    while (std::getline(file, line)) {
        if (line.rfind("last_mac=", 0) == 0) return line.substr(9);
    }
    return {};
}

void MacFinder::RememberMac(const std::string& serviceName) {
    std::ofstream file(SettingsPath(), std::ios::trunc);
    file << "last_mac=" << serviceName << "\n";
}

std::string FindMacAddress(const std::string& serviceName, int timeoutMs, const std::function<bool()>& keepGoing) {
    MacFinder finder;
    for (int waited = 0; waited < timeoutMs; waited += 100) {
        if (keepGoing && !keepGoing()) return {};
        for (const auto& mac : finder.found()) {
            if (serviceName.empty() || mac.name == serviceName) return mac.address;
        }
        Sleep(100);
    }
    return {};
}
