// =============================================================================
// ServiceDiscovery.h — Find Mac senders on the LAN (plain mDNS, no Bonjour SDK)
// =============================================================================
// Asks for "_externaldisplay._tcp" every 3 s on 224.0.0.251:5353 and reads
// every answer (MdnsMessage). ServiceTable keeps the list: Macs that appear,
// move, say goodbye or go silent (DEVICES.md D1). Callbacks run on the
// browse thread.
//
// Usage:
//   ServiceDiscovery discovery;
//   discovery.setDiscoveryCallback([](const DiscoveredService& svc) { ... });   // new or moved
//   discovery.setServiceRemovedCallback([](const std::string& name) { ... });  // gone
//   discovery.startBrowsing();
//   // ... later:
//   discovery.stopBrowsing();
// =============================================================================

#pragma once

#include "Discovery/ServiceTable.h"

#include <atomic>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

class ServiceDiscovery {
public:
    using DiscoveryCallback = std::function<void(const DiscoveredService& service)>;
    using ServiceRemovedCallback = std::function<void(const std::string& serviceName)>;

    ServiceDiscovery();
    ~ServiceDiscovery();

    void startBrowsing();
    void stopBrowsing();
    bool isBrowsing() const { return m_browsing.load(); }

    /// Set both before startBrowsing
    void setDiscoveryCallback(DiscoveryCallback cb) { m_discoveryCallback = std::move(cb); }
    void setServiceRemovedCallback(ServiceRemovedCallback cb) { m_removedCallback = std::move(cb); }

    /// Every Mac known now (thread-safe)
    std::vector<DiscoveredService> getServices() const;

    /// Ask again now
    void refresh();

private:
    void browseThread();
    void report(const std::vector<ServiceTable::Event>& events);

    std::atomic<bool> m_browsing{false};
    std::thread m_browseThread;

    mutable std::mutex m_tableMutex;
    ServiceTable m_table;

    DiscoveryCallback m_discoveryCallback;
    ServiceRemovedCallback m_removedCallback;
    std::atomic<bool> m_refreshRequested{false};

    static constexpr uint16_t MDNS_PORT = 5353;
    static constexpr const char* MDNS_MULTICAST_ADDR = "224.0.0.251";
    static constexpr int QUERY_INTERVAL_MS = 3000;   // ServiceTable::kStaleSeconds = three missed answers
    static constexpr int RECEIVE_WAIT_MS = 100;      // stopBrowsing waits at most this long
};
