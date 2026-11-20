// =============================================================================
// ServiceDiscovery.cpp — Find Mac senders on the LAN (plain mDNS)
// =============================================================================
// No Bonjour SDK: standard mDNS queries to 224.0.0.251:5353 (RFC 6762).
// Parsing and the list itself are portable and tested (MdnsMessage,
// ServiceTable, tests/DiscoveryTests.cpp); this file is the sockets.
// =============================================================================

#include "Discovery/ServiceDiscovery.h"
#include "Discovery/MdnsMessage.h"
#include "App/Log.h"

#include <winsock2.h>
#include <ws2tcpip.h>

#include <chrono>

#pragma comment(lib, "ws2_32.lib")

namespace {

const mdns::Name kServiceType = { "_externaldisplay", "_tcp", "local" };

double NowSeconds() {
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

} // namespace

// =============================================================================
// Lifecycle
// =============================================================================

ServiceDiscovery::ServiceDiscovery() : m_table(kServiceType) {
    // Winsock is started by the owner (MacFinder, StreamReceiver)
}

ServiceDiscovery::~ServiceDiscovery() {
    stopBrowsing();
}

void ServiceDiscovery::startBrowsing() {
    if (m_browsing.load()) return;
    m_browsing.store(true);
    m_browseThread = std::thread(&ServiceDiscovery::browseThread, this);
    LOG_INFO("Discovery") << "Started browsing for External Display senders...";
}

void ServiceDiscovery::stopBrowsing() {
    m_browsing.store(false);
    if (m_browseThread.joinable()) {
        m_browseThread.join();
        LOG_INFO("Discovery") << "Stopped browsing";
    }
}

std::vector<DiscoveredService> ServiceDiscovery::getServices() const {
    std::lock_guard<std::mutex> lock(m_tableMutex);
    return m_table.services();
}

void ServiceDiscovery::refresh() {
    m_refreshRequested.store(true);
}

void ServiceDiscovery::report(const std::vector<ServiceTable::Event>& events) {
    for (const ServiceTable::Event& e : events) {
        if (e.change == ServiceTable::Change::Removed) {
            LOG_DEBUG("Discovery") << "Service gone: " << e.service.name;
            if (m_removedCallback) m_removedCallback(e.service.name);
        } else {
            LOG_DEBUG("Discovery") << (e.change == ServiceTable::Change::Added ? "New" : "Updated")
                                   << " service: " << e.service.name << " @ " << e.service.ipAddress << ":"
                                   << e.service.port << " (" << e.service.addresses.size() << " address(es))";
            if (m_discoveryCallback) m_discoveryCallback(e.service);
        }
    }
}

// =============================================================================
// mDNS Browse Thread
// =============================================================================

void ServiceDiscovery::browseThread() {
    // Create UDP socket for mDNS
    SOCKET sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (sock == INVALID_SOCKET) {
        LOG_ERROR("Discovery") << "Failed to create mDNS socket: " << WSAGetLastError();
        return;
    }

    // Allow address reuse (multiple mDNS listeners)
    BOOL reuseAddr = TRUE;
    setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, (char*)&reuseAddr, sizeof(reuseAddr));

    // Bind to mDNS port
    sockaddr_in bindAddr{};
    bindAddr.sin_family = AF_INET;
    bindAddr.sin_port = htons(MDNS_PORT);
    bindAddr.sin_addr.s_addr = INADDR_ANY;

    if (bind(sock, (sockaddr*)&bindAddr, sizeof(bindAddr)) == SOCKET_ERROR) {
        LOG_ERROR("Discovery") << "Failed to bind mDNS socket: " << WSAGetLastError();
        closesocket(sock);
        return;
    }

    // Join mDNS multicast group on all interfaces
    ip_mreq mreq{};
    inet_pton(AF_INET, MDNS_MULTICAST_ADDR, &mreq.imr_multiaddr);
    mreq.imr_interface.s_addr = INADDR_ANY;
    if (setsockopt(sock, IPPROTO_IP, IP_ADD_MEMBERSHIP, (char*)&mreq, sizeof(mreq)) == SOCKET_ERROR) {
        LOG_ERROR("Discovery") << "Failed to join mDNS multicast group: " << WSAGetLastError();
        // Continue anyway — we can still send queries and get unicast replies
    }

    // Short receive wait: the loop also expires silent Macs, and stopBrowsing
    // (on the UI thread when a Mac is chosen) waits for it
    DWORD timeout = RECEIVE_WAIT_MS;
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, (char*)&timeout, sizeof(timeout));

    sockaddr_in mdnsAddr{};
    mdnsAddr.sin_family = AF_INET;
    mdnsAddr.sin_port = htons(MDNS_PORT);
    inet_pton(AF_INET, MDNS_MULTICAST_ADDR, &mdnsAddr.sin_addr);

    const std::vector<uint8_t> query = mdns::BuildQuery(kServiceType);
    auto lastQuery = std::chrono::steady_clock::now() - std::chrono::seconds(10);   // ask at once
    std::vector<uint8_t> recvBuf(65536);
    std::vector<mdns::Record> records;

    while (m_browsing.load()) {
        auto now = std::chrono::steady_clock::now();
        if (now - lastQuery >= std::chrono::milliseconds(QUERY_INTERVAL_MS) || m_refreshRequested.exchange(false)) {
            sendto(sock, (const char*)query.data(), (int)query.size(), 0, (sockaddr*)&mdnsAddr, sizeof(mdnsAddr));
            lastQuery = now;
        }

        sockaddr_in fromAddr{};
        int fromLen = sizeof(fromAddr);
        int n = recvfrom(sock, (char*)recvBuf.data(), (int)recvBuf.size(), 0, (sockaddr*)&fromAddr, &fromLen);

        std::vector<ServiceTable::Event> events;
        {
            std::lock_guard<std::mutex> lock(m_tableMutex);
            if (n > 0 && mdns::ParseResponse(recvBuf.data(), (size_t)n, records) && !records.empty()) {
                char ip[INET_ADDRSTRLEN] = "";
                inet_ntop(AF_INET, &fromAddr.sin_addr, ip, sizeof(ip));
                events = m_table.apply(records, ip, NowSeconds());
            }
            std::vector<ServiceTable::Event> gone = m_table.expire(NowSeconds());
            events.insert(events.end(), gone.begin(), gone.end());
        }
        report(events);   // outside the lock: callbacks may ask for the list
    }

    setsockopt(sock, IPPROTO_IP, IP_DROP_MEMBERSHIP, (char*)&mreq, sizeof(mreq));
    closesocket(sock);
}
