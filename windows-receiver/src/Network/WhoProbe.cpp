// =============================================================================
// WhoProbe.cpp — WHO and I_AM over a connection of its own
// =============================================================================

#include <winsock2.h>
#include <ws2tcpip.h>

#include "Network/WhoProbe.h"
#include "Network/Protocol.h"

#include <chrono>
#include <vector>

namespace {

using Clock = std::chrono::steady_clock;

/// Waits until the socket can be read (or written), or the time is up
bool Ready(SOCKET s, bool write, Clock::time_point until) {
    const auto left = std::chrono::duration_cast<std::chrono::microseconds>(until - Clock::now()).count();
    if (left <= 0) return false;
    fd_set set, failed;
    FD_ZERO(&set);
    FD_ZERO(&failed);
    FD_SET(s, &set);
    FD_SET(s, &failed);
    timeval tv{ static_cast<long>(left / 1000000), static_cast<long>(left % 1000000) };
    if (select(0, write ? nullptr : &set, write ? &set : nullptr, &failed, &tv) <= 0) return false;
    return !FD_ISSET(s, &failed);
}

bool Receive(SOCKET s, uint8_t* out, size_t size, Clock::time_point until) {
    size_t got = 0;
    while (got < size) {
        if (!Ready(s, false, until)) return false;
        const int n = recv(s, reinterpret_cast<char*>(out + got), static_cast<int>(size - got), 0);
        if (n <= 0) return false;
        got += static_cast<size_t>(n);
    }
    return true;
}

} // namespace

WhoAnswer AskWho(const std::string& address, uint16_t port, int timeoutMs, exdp::MacIdentity& out) {
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, address.c_str(), &addr.sin_addr) != 1) return WhoAnswer::Nobody;
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) return WhoAnswer::Nobody;
    const auto until = Clock::now() + std::chrono::milliseconds(timeoutMs);
    u_long nonBlocking = 1;
    ioctlsocket(s, FIONBIO, &nonBlocking);
    WhoAnswer answer = WhoAnswer::Nobody;
    const int started = ::connect(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
    if (started == 0 || (WSAGetLastError() == WSAEWOULDBLOCK && Ready(s, true, until))) {
        answer = WhoAnswer::OldMac;   // until it says who it is
        const std::vector<uint8_t> who = exdp::buildMessage(exdp::MessageType::Who, 0, 0, 0, nullptr, 0);
        uint8_t raw[exdp::HEADER_SIZE];
        exdp::ProtocolHeader header;
        if (send(s, reinterpret_cast<const char*>(who.data()), static_cast<int>(who.size()), 0) ==
                static_cast<int>(who.size()) &&
            Receive(s, raw, sizeof(raw), until) && exdp::parseHeader(raw, sizeof(raw), header) &&
            header.type == static_cast<uint8_t>(exdp::MessageType::IAm) &&
            header.payloadLength <= exdp::MAX_HANDSHAKE_PAYLOAD) {
            std::vector<uint8_t> payload(header.payloadLength);
            if (Receive(s, payload.data(), payload.size(), until) &&
                exdp::ParseKeyExchangeExtension(payload.data(), payload.size(), out) && out.hasId) {
                answer = WhoAnswer::Mac;
            }
        }
    }
    closesocket(s);
    return answer;
}
