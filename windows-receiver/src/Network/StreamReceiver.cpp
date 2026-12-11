// =============================================================================
// StreamReceiver.cpp — Network receiver implementation
// =============================================================================

#include "StreamReceiver.h"
#include "App/Log.h"
#include "App/SecurityLog.h"
#include "Network/UdpPort.h"
#include "../Performance/PipelineClock.h"
#include <iostream>
#include <chrono>
#include <algorithm>
#include <ctime>
#include <exception>
#include <cstring>

#ifndef EXDP_APP_VERSION
#define EXDP_APP_VERSION "dev"   // CMake passes the project version
#endif

using Clock = std::chrono::steady_clock;

namespace {

/// Wait up to timeoutMs for the socket to become readable.
/// Returns >0 readable, 0 timeout, SOCKET_ERROR on error.
int WaitReadable(SOCKET s, int timeoutMs) {
    fd_set readSet;
    FD_ZERO(&readSet);
    FD_SET(s, &readSet);
    timeval tv{ timeoutMs / 1000, (timeoutMs % 1000) * 1000 };
    return select(0, &readSet, nullptr, nullptr, &tv);
}


} // namespace

std::string DefaultReceiverName() {
    wchar_t name[256] = {};
    DWORD size = 256;
    if (!GetComputerNameExW(ComputerNameDnsHostname, name, &size) || size == 0) {
        size = 256;   // the NetBIOS name: upper case, 15 letters at most
        if (!GetComputerNameW(name, &size) || size == 0) return "Windows PC";
    }
    const int length = WideCharToMultiByte(CP_UTF8, 0, name, -1, nullptr, 0, nullptr, nullptr);
    if (length <= 1) return "Windows PC";
    std::string out(static_cast<size_t>(length) - 1, '\0');
    WideCharToMultiByte(CP_UTF8, 0, name, -1, out.data(), length, nullptr, nullptr);
    return out;
}

// ── Lifecycle ───────────────────────────────────────────────────────────────

StreamReceiver::StreamReceiver() {
    WSADATA wsaData;
    WSAStartup(MAKEWORD(2, 2), &wsaData);
}

StreamReceiver::~StreamReceiver() {
    disconnect();
    WSACleanup();
}

bool StreamReceiver::connect(const std::string& hostIP, uint16_t port) {
    return connect(std::vector<std::string>{ hostIP }, port);
}

std::string StreamReceiver::connectedAddress() const {
    std::lock_guard<std::mutex> lock(m_hostMutex);
    return m_connectedAddress;
}

bool StreamReceiver::connect(const std::vector<std::string>& hosts, uint16_t port) {
    if (m_running.load()) {
        disconnect();
    }
    if (hosts.empty()) return false;
    m_port = port ? port : exdp::TCP_PORT;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);   // a new session (D3)
        m_learnedMacId.clear();
        m_deviceIdOverride.clear();
        m_reconnectedForDeviceId = false;
        m_pairAgainPending = false;
        m_pairAgainConsent = false;
        m_pendingReveal.clear();
    }
    m_pairAgainAnswered.store(false);
    m_macBusy.store(false);
    m_pairingClosed.store(false);
    m_pairingRetry.store(false);
    m_accessRefused.store(false);
    m_stoppedByMac.store(false);
    m_removedByMac.store(false);
    m_goodbye.store(Goodbye::Pending);
    m_macReached.store(false);   // D8
    m_macSaidDisconnect.store(false);   // S6
    {
        std::lock_guard<std::mutex> lock(m_hostMutex);
        m_wrongHosts.clear();
    }
    m_leaving.store(false);
    m_threadDone.store(false);

    m_running.store(true);
    m_state.store(State::Connecting);

    m_logTag = Log::ThreadTag();   // S6: the second screen's threads tag their lines too
    m_networkThread = std::thread(&StreamReceiver::networkThread, this, hosts);
    return true;
}

void StreamReceiver::disconnect(bool sayGoodbye) {
    // D8: the user ends this session (quit, F6, another Mac): DISCONNECT, so
    // that the Mac keeps nothing for this PC, as it does after a dropped
    // connection. Then FIN after it, and the network thread reads on until the
    // Mac closes: closing at once with unread data would reset the connection,
    // and the reset can lose DISCONNECT on the way (seen in the loopback test).
    // At most half a second.
    if (sayGoodbye && m_running.load() && std::atomic_load(&m_session)) {
        m_leaving.store(true);
        tcpSendMessage(exdp::MessageType::Disconnect, nullptr, 0);
        {
            std::lock_guard<std::mutex> lock(m_sendMutex);
            if (m_tcpSocket != INVALID_SOCKET) shutdown(m_tcpSocket, SD_SEND);
        }
        for (int waited = 0; waited < 500 && !m_threadDone.load(); waited += 10) Sleep(10);
    }
    m_running.store(false);
    m_state.store(State::Disconnected);
    m_pinWantedFor.store(0);
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);   // an unanswered question goes with the session
        m_pairAgainPending = false;
    }

    // The TCP socket wakes the network thread; the video thread stops by itself
    // (within 100 ms) and only then its socket closes (D9)
    closeTcpSocket();
    m_udpStop.store(true);

    if (m_networkThread.joinable()) m_networkThread.join();
    if (m_udpThread.joinable()) m_udpThread.join();
    closeUdpSocket();
}

void StreamReceiver::forceReconnect() {
    m_skipBackoff.store(true);
    // The receive loop checks this every 500 ms: a shut-down socket does not
    // always wake select() (seen under Wine when the peer answers with FIN)
    m_dropRequested.store(true);
    std::lock_guard<std::mutex> lock(m_sendMutex);
    if (m_tcpSocket != INVALID_SOCKET) {
        // The network thread sees EOF, cleans up and reconnects immediately
        shutdown(m_tcpSocket, SD_BOTH);
    }
}

// ── Network Thread ──────────────────────────────────────────────────────────

void StreamReceiver::networkThread(std::vector<std::string> hosts) {
    Log::SetThreadTag(m_logTag);
    // An exception escaping a std::thread calls std::terminate — log it instead
    try {
        runConnectionLoop(std::move(hosts));
    } catch (const std::exception& e) {
        LOG_CRITICAL("Net") << "Fatal error in network thread: " << e.what();
        m_state.store(State::Error);
    }
    m_threadDone.store(true);
}

void StreamReceiver::runConnectionLoop(std::vector<std::string> hosts) {
    while (m_running.load()) {
        std::string list;
        for (const std::string& host : hosts) list += (list.empty() ? "" : ", ") + host;
        LOG_INFO("Net") << "Connecting to " << list << " (port " << m_port << ")";
        m_state.store(State::Connecting);

        // Step 1: Connect TCP (bounded by CONNECT_TIMEOUT_MS; D7: every address at once)
        if (!tcpConnect(hosts)) {
            if (!m_running.load()) break;
            if (!m_autoReconnect.load()) {
                if (m_goodbyeOnly) finishGoodbye(Goodbye::Failed);   // D6: not reachable
                m_state.store(State::Error);
                return;
            }
            // Phase 15: the Mac may have a new IP (DHCP renew, other network)
            m_failedConnects++;
            if (m_hostResolver && m_failedConnects % REDISCOVER_AFTER == 0) {
                LOG_WARN("Net") << "Mac unreachable at " << list
                          << " — searching the network (mDNS)...";
                const std::vector<std::string> found = m_hostResolver();
                if (!found.empty() && found != hosts) {
                    LOG_INFO("Net") << "Mac found at " << found.front()
                                    << (found.size() > 1 ? " (and " + std::to_string(found.size() - 1) + " more)" : "");
                    hosts = found;
                    continue;
                }
            }
            waitBeforeReconnect();
            continue;
        }
        m_failedConnects = 0;
        m_dropRequested.store(false);   // asked for before this connection: it is the new one
        LOG_INFO("Net") << "TCP connected to " << m_currentHost;
        m_connectionId.fetch_add(1);
        {
            std::lock_guard<std::mutex> lock(m_hostMutex);
            m_connectedAddress = m_currentHost;
        }
        {
            std::lock_guard<std::mutex> lock(m_sendMutex);
            std::atomic_store(&m_session, std::shared_ptr<SecureSession>());
        }
        m_clockSync.reset();   // the Mac's clock may differ after a reconnect (sleep, restart)
        m_pinWantedFor.store(0);
        setDisplayElsewhere(DisplayWhere::Here, {});   // D4: a new connection says it again
        {
            std::lock_guard<std::mutex> lock(m_controlMutex);
            m_controllingPc.clear();                   // S2: so does who controls the Mac
            if (m_control.state != Control::Unknown) {   // S3: the Mac says it again
                m_control.state = Control::Unknown;
                m_control.otherPc.clear();
                m_control.serial++;
            }
            // S4: a new connection shows this PC's own screen; the list comes again
            if (m_screens.known) {
                m_screens = ScreensInfo{ false, false, {}, m_screens.serial + 1 };
            }
            if (m_watch.state != Watch::Own) {
                m_watch = WatchInfo{ Watch::Own, false, false, 0, {}, m_watch.serial + 1 };
            }
            if (m_watchers.count != 0) {
                m_watchers = WatchersInfo{ 0, {}, m_watchers.serial + 1 };
            }
        }
        m_rightsKnown.store(false);                    // D6: so does what this PC may do
        m_rights.store(exdp::PERM_CONTROL | exdp::PERM_CLIPBOARD);
        m_accessWaiting.store(false);
        m_lastRxTime = Clock::now();

        // Step 2: Bind UDP socket (a goodbye needs none: D6)
        if (!m_goodbyeOnly && !udpBind()) {
            closeTcpSocket();
            if (!m_running.load()) break;
            waitBeforeReconnect();
            continue;
        }
        LOG_INFO("Net") << "UDP bound on port " << m_boundUdpPort.load();

        // Step 3: HELLO starts the handshake (protocol v2)
        sendHello();

        m_state.store(State::Connected);

        // Step 4: Start UDP receive thread
        m_udpStop.store(false);
        if (!m_goodbyeOnly) m_udpThread = std::thread(&StreamReceiver::udpReceiveLoop, this);

        // Step 5: TCP receive loop (control messages)
        bool keepConnection = true;
        while (m_running.load() && keepConnection) {
            exdp::ProtocolHeader header;
            uint8_t rawHeader[exdp::HEADER_SIZE];
            std::vector<uint8_t> payload;

            if (!tcpReceiveMessage(header, rawHeader, payload)) {
                if (m_leaving.load()) {
                    LOG_INFO("Net") << "Session ended (DISCONNECT)";
                } else {
                    LOG_WARN("Net") << "TCP connection lost";
                }
                break;
            }

            if (header.version != exdp::PROTOCOL_VERSION) {
                LOG_ERROR("Net") << "The Mac app speaks protocol v" << int(header.version)
                                 << ", this receiver v" << int(exdp::PROTOCOL_VERSION)
                                 << " — update both apps";
                setUserMessage("The Mac app and this receiver are different versions.\nUpdate both apps.");
                m_versionMismatch = true;
                break;
            }

            auto type = static_cast<exdp::MessageType>(header.type);
            auto session = std::atomic_load(&m_session);
            if (header.flags & exdp::FLAG_ENCRYPTED) {
                std::vector<uint8_t> plaintext;
                if (!session || !session->openControl(rawHeader, exdp::HEADER_SIZE, payload.data(),
                                                      payload.size(), plaintext)) {
                    LOG_EVERY_MS(10000, LogLevel::Error, "Net") << "Control message failed authentication — dropping connection";
                    SecurityLog::RecordEvery("failed-auth-" + m_currentHost, 60000,
                        session ? "Closed: a message from the Mac at " + m_currentHost +
                                      " failed authentication (changed on the way, or a damaged connection)"
                                : "Refused: the Mac at " + m_currentHost + " sent an encrypted message before the handshake");
                    break;
                }
                payload.swap(plaintext);
            } else if (session) {
                LOG_EVERY_MS(10000, LogLevel::Warning, "Net") << "Unencrypted message (type " << int(header.type)
                                                              << ") after authentication — dropping connection";
                SecurityLog::RecordEvery("plain-after-" + m_currentHost, 60000,
                                         "Closed: the Mac at " + m_currentHost + " sent an unencrypted message after "
                                         "its proof (someone in between, or a damaged connection)");
                break;
            } else if (!exdp::AllowedBeforeProof(header.type)) {
                // D9: before its proof a Mac sends only the handshake: anything
                // else ends the connection (before, it was skipped, a line each)
                LOG_EVERY_MS(10000, LogLevel::Warning, "Net") << "Message type " << int(header.type)
                                                              << " before the Mac proved who it is — dropping the connection";
                SecurityLog::RecordEvery("unproven-" + m_currentHost, 60000,
                                         "Refused: the Mac at " + m_currentHost + " sent message type " +
                                             std::to_string(int(header.type)) + " before proving who it is");
                break;
            }

            switch (type) {
                case exdp::MessageType::Welcome:
                    handleWelcome(payload);
                    break;
                case exdp::MessageType::StartStream:
                    if (m_goodbyeOnly) { finishGoodbye(Goodbye::MacTooOld); break; }   // a Mac from before D6
                    handleStartStream(payload);
                    break;
                case exdp::MessageType::StopStream:
                    handleStopStream();
                    break;
                case exdp::MessageType::Ping:
                    // Heartbeat — the Mac drops us after 15 s without a PONG
                    tcpSendMessage(exdp::MessageType::Pong, nullptr, 0);
                    // D6: a goodbye that a Mac from before D6 never answers
                    if (m_goodbyeOnly && isSecure() && Clock::now() - m_goodbyeAcceptedAt > std::chrono::seconds(3)) {
                        finishGoodbye(Goodbye::MacTooOld);
                    }
                    break;
                case exdp::MessageType::Pong:
                    handlePong(header, payload);
                    break;
                case exdp::MessageType::SenderStats:
                    handleSenderStats(payload);
                    break;
                case exdp::MessageType::Disconnect:
                    LOG_INFO("Net") << "Disconnect received";
                    m_macSaidDisconnect.store(true);   // S6: a second monitor does not come back by itself
                    m_running.store(false);
                    break;
                case exdp::MessageType::ClipboardData:
                    if (m_clipboardCallback && !payload.empty()) {
                        std::string text(payload.begin(), payload.end());
                        m_clipboardCallback(text);
                    }
                    break;
                case exdp::MessageType::CursorShape:
                    if (m_cursorShapeCallback) m_cursorShapeCallback(payload.data(), payload.size());
                    break;
                case exdp::MessageType::CursorPosition:
                    if (m_cursorPositionCallback) m_cursorPositionCallback(payload.data(), payload.size());
                    break;
                case exdp::MessageType::DisplayState:   // encrypted: only after authentication
                    if (m_goodbyeOnly) { finishGoodbye(Goodbye::MacTooOld); break; }   // it took this PC in
                    handleDisplayState(payload);
                    break;
                case exdp::MessageType::Permissions:    // D6, encrypted
                    handlePermissions(payload);
                    break;
                case exdp::MessageType::ControlState:   // S3, encrypted
                    handleControlState(payload);
                    break;
                case exdp::MessageType::ScreenList:     // S4, encrypted
                    handleScreenList(payload);
                    break;
                case exdp::MessageType::WatchState:     // S4, encrypted
                    handleWatchState(payload);
                    break;
                case exdp::MessageType::ScreenWatchers: // S4, encrypted
                    handleScreenWatchers(payload);
                    break;
                case exdp::MessageType::Access:
                    handleAccess(payload);
                    break;
                case exdp::MessageType::Forgotten:
                    handleForgotten();
                    break;
                case exdp::MessageType::KeyExchange:
                    keepConnection = handleKeyExchange(payload);
                    break;
                case exdp::MessageType::PasswordShare:
                    keepConnection = handlePasswordShare(payload);
                    break;
                case exdp::MessageType::PairAccept:
                    keepConnection = handlePairAccept(payload);
                    break;
                case exdp::MessageType::PairReject:
                    keepConnection = handlePairReject(payload);
                    break;
                default:
                    break;
            }
        }

        // Cleanup sockets for potential reconnect. The video thread stops
        // first (within its 100 ms receive timeout), then its socket closes:
        // never a socket closed under a thread that still reads it (D9)
        m_pinWantedFor.store(0);
        closeTcpSocket();
        m_udpStop.store(true);
        if (m_udpThread.joinable()) m_udpThread.join();
        closeUdpSocket();
        {
            std::lock_guard<std::mutex> lock(m_handshakeMutex);
            m_ephemeral.reset();
            m_handshakeKeys.reset();
            m_passwordExchange.reset();
            m_sharedSecret.clear();
        }
        {
            std::lock_guard<std::mutex> lock(m_sendMutex);
            std::atomic_store(&m_session, std::shared_ptr<SecureSession>());
        }
        if (m_versionMismatch) {
            m_versionMismatch = false;
            m_reconnectAttempts = 10;   // longest backoff: retrying won't help until updated
        }
        if (m_leaving.load()) break;   // D8: the user ended it (disconnect)

        if (!m_running.load() || !m_autoReconnect.load()) break;
        if (waitForPairAgainAnswer()) continue;   // D3: the user agreed, at once
        if (waitForPairingRetry()) continue;      // D5: Enter after "pairing closed", at once
        if (waitForPassword()) continue;          // the user typed the Mac's password: at once
        if (!m_running.load()) break;
        waitBeforeReconnect();
    }

    m_state.store(State::Disconnected);
    LOG_DEBUG("Net") << "Network thread exiting";
}

void StreamReceiver::waitBeforeReconnect() {
    m_state.store(State::Reconnecting);
    if (m_skipBackoff.exchange(false)) {
        LOG_INFO("Net") << "Reconnecting now";
        return;
    }
    if (m_retrySoon.exchange(false)) {
        // D5: waiting in the Mac's pairing queue: back within its patience (12 s).
        // D8: 1.7–2.3 s, so that PCs waiting together do not all come at once
        const int delayMs = 1700 + static_cast<int>(m_retryRandom() % 601);
        for (int waited = 0; waited < delayMs && m_running.load(); waited += 100) {
            if (m_skipBackoff.exchange(false)) break;
            Sleep(100);
        }
        return;
    }

    // Phase 15: exponential backoff 1 s, 2 s, 4 s, 8 s (cap). D8: ±20 %, so that
    // PCs that lost the Mac together (it slept, the network dropped) spread out
    m_reconnectAttempts++;
    const int baseMs = (std::min)(1000 << (std::min)(m_reconnectAttempts - 1, 3), MAX_BACKOFF_MS);
    const int delayMs = baseMs * 8 / 10 + static_cast<int>(m_retryRandom() % static_cast<unsigned>(baseMs * 4 / 10 + 1));
    LOG_INFO("Net") << "Reconnecting in " << (delayMs + 50) / 100 / 10.0 << " s (attempt "
              << m_reconnectAttempts << ")";
    for (int waited = 0; waited < delayMs && m_running.load(); waited += 100) {
        if (m_skipBackoff.exchange(false)) break;
        Sleep(100);
    }
}

// ── TCP Operations ──────────────────────────────────────────────────────────

namespace {

/// D7: the addresses to try — names (studio.local) resolved, no repeats, at most 8
std::vector<std::string> ExpandHosts(const std::vector<std::string>& hosts) {
    std::vector<std::string> out;
    auto add = [&out](const std::string& address) {
        if (std::find(out.begin(), out.end(), address) == out.end()) out.push_back(address);
    };
    for (const std::string& host : hosts) {
        in_addr literal{};
        if (inet_pton(AF_INET, host.c_str(), &literal) == 1) {
            add(host);
            continue;
        }
        addrinfo hints{};
        hints.ai_family = AF_INET;
        hints.ai_socktype = SOCK_STREAM;
        addrinfo* result = nullptr;
        if (getaddrinfo(host.c_str(), nullptr, &hints, &result) != 0 || !result) {
            LOG_EVERY_MS(10000, LogLevel::Warning, "Net") << "Cannot find the address of " << host;
            continue;
        }
        for (addrinfo* it = result; it; it = it->ai_next) {
            char text[INET_ADDRSTRLEN] = {};
            const auto* in = reinterpret_cast<const sockaddr_in*>(it->ai_addr);
            if (inet_ntop(AF_INET, &in->sin_addr, text, sizeof(text))) add(text);
        }
        freeaddrinfo(result);
    }
    if (out.size() > 8) out.resize(8);
    return out;
}

} // namespace

bool StreamReceiver::tcpConnect(const std::vector<std::string>& hosts) {
    // D7: one attempt per address, all at once; an unreachable Wi-Fi address
    // does not delay the Ethernet one behind it
    struct Attempt {
        SOCKET socket = INVALID_SOCKET;
        std::string address;
        bool failed = false;
    };
    std::vector<Attempt> attempts;
    m_connectAttempts.fetch_add(1);
    std::vector<std::string> wrong;
    {
        std::lock_guard<std::mutex> lock(m_hostMutex);
        wrong = m_wrongHosts;
    }
    for (const std::string& address : ExpandHosts(hosts)) {
        if (std::find(wrong.begin(), wrong.end(), address) != wrong.end()) continue;   // D8: another Mac there
        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_port = htons(m_port);
        if (inet_pton(AF_INET, address.c_str(), &addr.sin_addr) != 1) continue;
        SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (s == INVALID_SOCKET) {
            LOG_ERROR("Net") << "TCP socket creation failed";
            continue;
        }
        // Non-blocking connect so an unreachable address fails in seconds, not ~21 s
        u_long nonBlocking = 1;
        ioctlsocket(s, FIONBIO, &nonBlocking);
        Attempt attempt;
        attempt.socket = s;
        attempt.address = address;
        if (::connect(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0 && WSAGetLastError() != WSAEWOULDBLOCK) {
            attempt.failed = true;   // refused at once
        }
        attempts.push_back(attempt);
    }
    if (attempts.empty()) {
        LOG_WARN("Net") << "No address to connect to";
        return false;
    }

    // In 100 ms slices: disconnect() (F6, quitting) must not wait for the
    // whole timeout of a Mac that does not answer (DEVICES.md D1)
    int winner = -1;
    for (int waited = 0; winner < 0 && waited < CONNECT_TIMEOUT_MS && m_running.load(); waited += 100) {
        fd_set writeSet, errorSet;
        FD_ZERO(&writeSet);
        FD_ZERO(&errorSet);
        int open = 0;
        for (const Attempt& a : attempts) {
            if (a.failed) continue;
            FD_SET(a.socket, &writeSet);
            FD_SET(a.socket, &errorSet);
            open++;
        }
        if (open == 0) break;   // every address refused
        timeval tv{ 0, 100 * 1000 };
        if (select(0, nullptr, &writeSet, &errorSet, &tv) <= 0) continue;
        // In the order given: when several answer in the same slice, the preferred one wins
        for (size_t i = 0; i < attempts.size(); i++) {
            Attempt& a = attempts[i];
            if (a.failed) continue;
            if (FD_ISSET(a.socket, &errorSet)) {
                a.failed = true;
            } else if (FD_ISSET(a.socket, &writeSet) && winner < 0) {
                winner = static_cast<int>(i);
            }
        }
    }
    for (size_t i = 0; i < attempts.size(); i++) {
        if (static_cast<int>(i) != winner) closesocket(attempts[i].socket);
    }
    if (winner < 0) {
        if (m_running.load()) {
            LOG_WARN("Net") << "TCP connect failed or timed out (" << attempts.size() << " address"
                            << (attempts.size() == 1 ? "" : "es") << ")";
        }
        return false;
    }

    SOCKET s = attempts[static_cast<size_t>(winner)].socket;
    u_long blocking = 0;
    ioctlsocket(s, FIONBIO, &blocking);
    // Set TCP_NODELAY for low latency control messages
    BOOL nodelay = TRUE;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (char*)&nodelay, sizeof(nodelay));
    m_currentHost = attempts[static_cast<size_t>(winner)].address;
    if (attempts.size() > 1) {
        LOG_INFO("Net") << "Reached the Mac at " << m_currentHost << " (" << attempts.size() << " addresses tried at once)";
    }
    std::lock_guard<std::mutex> lock(m_sendMutex);
    m_tcpSocket = s;
    return true;
}

void StreamReceiver::closeTcpSocket() {
    std::lock_guard<std::mutex> lock(m_sendMutex);
    if (m_tcpSocket != INVALID_SOCKET) {
        closesocket(m_tcpSocket);
        m_tcpSocket = INVALID_SOCKET;
    }
}

void StreamReceiver::closeUdpSocket() {
    std::lock_guard<std::mutex> lock(m_sendMutex);
    if (m_udpSocket != INVALID_SOCKET) {
        closesocket(m_udpSocket);
        m_udpSocket = INVALID_SOCKET;
    }
}

void StreamReceiver::tcpSendMessage(exdp::MessageType type, const void* payload, uint32_t payloadLen,
                                    uint64_t timestamp) {
    // Serialize whole messages so concurrent senders can't interleave bytes —
    // and so the encryption counter advances in send order
    std::lock_guard<std::mutex> lock(m_sendMutex);
    if (m_tcpSocket == INVALID_SOCKET) return;

    auto session = std::atomic_load(&m_session);
    if (!session) {
        // D9: before PAIR_ACCEPT only the handshake and keepalives; a mistake
        // elsewhere must never put input or clipboard on the wire in plaintext
        if (!exdp::PlaintextAllowed(type)) {
            LOG_EVERY_MS(10000, LogLevel::Error, "Net") << "Not sending message type " << int(type)
                                                        << " before the session is encrypted";
            return;
        }
        auto msg = exdp::buildMessage(type, 0, m_sequence++, timestamp, payload, payloadLen);
        send(m_tcpSocket, (const char*)msg.data(), (int)msg.size(), 0);
        return;
    }

    // header (CRC 0, authenticated as associated data) | ciphertext | tag
    exdp::ProtocolHeader hdr;
    hdr.type = static_cast<uint8_t>(type);
    hdr.flags = exdp::FLAG_ENCRYPTED;
    hdr.sequence = m_sequence++;
    hdr.timestamp = timestamp;
    hdr.payloadLength = payloadLen + exdp::AEAD_TAG_SIZE;
    std::vector<uint8_t> msg(exdp::HEADER_SIZE);
    memcpy(msg.data(), &hdr, exdp::HEADER_SIZE);
    std::vector<uint8_t> sealed;
    if (!session->sealControl(msg.data(), exdp::HEADER_SIZE, static_cast<const uint8_t*>(payload),
                              payloadLen, sealed)) {
        LOG_ERROR("Net") << "Encrypting a control message failed";
        return;
    }
    msg.insert(msg.end(), sealed.begin(), sealed.end());
    send(m_tcpSocket, (const char*)msg.data(), (int)msg.size(), 0);
}

bool StreamReceiver::recvExact(uint8_t* dst, size_t len) {
    size_t got = 0;
    while (got < len) {
        if (!m_running.load()) return false;
        if (m_dropRequested.exchange(false)) return false;   // forceReconnect()

        // select() instead of SO_RCVTIMEO: a timed-out blocking recv leaves a
        // Winsock TCP socket in an indeterminate state.
        int ready = WaitReadable(m_tcpSocket, 500);
        if (ready == SOCKET_ERROR) return false;
        if (ready == 0) {
            auto silentMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                Clock::now() - m_lastRxTime).count();
            if (silentMs > PEER_TIMEOUT_MS) {
                LOG_WARN("Net") << "No data from Mac for " << silentMs / 1000
                          << "s — connection presumed dead";
                return false;
            }
            continue;
        }

        int n = recv(m_tcpSocket, (char*)dst + got, (int)(len - got), 0);
        if (n <= 0) return false;  // closed or error
        got += (size_t)n;
        m_lastRxTime = Clock::now();
    }
    return true;
}

bool StreamReceiver::tcpReceiveMessage(exdp::ProtocolHeader& header, uint8_t headerBuf[exdp::HEADER_SIZE],
                                       std::vector<uint8_t>& payload) {
    if (!recvExact(headerBuf, exdp::HEADER_SIZE)) return false;

    if (!exdp::parseHeader(headerBuf, exdp::HEADER_SIZE, header)) {
        LOG_ERROR("Net") << "Bad message header (stream out of sync)";
        return false;
    }
    // Never trust the length field: a corrupt value would allocate gigabytes.
    // Before the Mac proved who it is, only the handshake: a few hundred bytes (D9).
    const bool proven = std::atomic_load(&m_session) != nullptr;
    const uint32_t limit = proven ? MAX_CONTROL_PAYLOAD + exdp::AEAD_TAG_SIZE : exdp::MAX_HANDSHAKE_PAYLOAD;
    if (header.payloadLength > limit) {
        LOG_EVERY_MS(10000, LogLevel::Error, "Net") << "Control payload too large (" << header.payloadLength
                                                    << " bytes) — dropping connection";
        if (!proven) {
            SecurityLog::RecordEvery("unproven-" + m_currentHost, 60000,
                                     "Refused: the Mac at " + m_currentHost + " announced a message of " +
                                         std::to_string(header.payloadLength) + " bytes before proving who it is");
        }
        return false;
    }

    payload.resize(header.payloadLength);
    if (header.payloadLength > 0 && !recvExact(payload.data(), header.payloadLength)) {
        return false;
    }
    return true;
}

// ── UDP Operations ──────────────────────────────────────────────────────────

bool StreamReceiver::udpBind() {
    // D8: the usual port, or another free one (the Mac is told in HELLO); never shared
    BoundUdpPort bound = BindVideoPort(m_udpPort);
    SOCKET s = bound.socket;
    if (s == INVALID_SOCKET) {
        LOG_ERROR("Net") << "No UDP port for the video: " << WSAGetLastError();
        setUserMessage("This PC cannot receive the video: Windows gave no network port.\nSee receiver.log.");
        return false;
    }
    if (!bound.note.empty()) LOG_EVERY_MS(60000, LogLevel::Warning, "Net") << bound.note;
    m_boundUdpPort.store(bound.port);

    // Increase receive buffer size for burst traffic
    int rcvBufSize = 4 * 1024 * 1024; // 4 MB
    setsockopt(s, SOL_SOCKET, SO_RCVBUF, (char*)&rcvBufSize, sizeof(rcvBufSize));

    // Timeout so the loop can check m_running and send quality reports
    DWORD timeout = 100;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (char*)&timeout, sizeof(timeout));

    std::lock_guard<std::mutex> lock(m_sendMutex);
    m_udpSocket = s;
    return true;
}

void StreamReceiver::udpReceiveLoop() {
    Log::SetThreadTag(m_logTag);
    // Packets are timed when read: a late read adds latency and looks like a
    // queue on the way (step 6), so this thread goes first. It mostly waits.
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
    try {
        std::vector<uint8_t> buffer(65536);
        std::vector<uint8_t> plaintext;
        plaintext.reserve(2048);
        SOCKET s = m_udpSocket;

        m_haveUdpSequence = false;
        m_haveFrameSeq = false;
        m_jitter.reset();
        m_lastQualityReport = Clock::now();
        m_nextPing = Clock::now();
        {
            std::lock_guard<std::mutex> lock(m_statsMutex);
            m_prevFramesReceived = m_stats.framesReceived;
            m_prevFramesDropped = m_stats.framesDropped;
            m_prevPacketsReceived = m_stats.packetsReceived;
            m_prevPacketsLost = m_stats.packetsLost;
        }

        m_linkSimulator.reset();
        std::vector<uint8_t> leftLink;
        while (m_running.load() && !m_udpStop.load()) {
            // --simulate-link: wait for the next datagram only until the next held
            // packet leaves the simulated link (then the select timer's precision;
            // the packet keeps its exact exit time as its arrival time)
            bool readable = true;
            if (m_linkSimulator.nextExitUs() != INT64_MAX) {
                const int64_t dueUs = m_linkSimulator.nextExitUs() - PipelineClock::NowUs();
                readable = WaitReadable(s, static_cast<int>(std::clamp<int64_t>((dueUs + 999) / 1000, 0, 100))) != 0;
            }
            if (readable) {
                sockaddr_in from{};
                int fromLen = sizeof(from);
                int n = recvfrom(s, (char*)buffer.data(), (int)buffer.size(), 0,
                                 (sockaddr*)&from, &fromLen);
                const int64_t rxUs = PipelineClock::NowUs();

                if (n == SOCKET_ERROR) {
                    int err = WSAGetLastError();
                    if (err != WSAETIMEDOUT && err != WSAECONNRESET) break;  // socket closed
                } else if (n >= exdp::HEADER_SIZE && m_lossSimulator.drop()) {
                    // --simulate-loss: as if the network had lost it
                } else if (n >= exdp::HEADER_SIZE && m_linkSimulator.active()) {
                    // --simulate-link: into the narrow link's queue (dropped if it is full)
                    m_linkSimulator.hold(rxUs, buffer.data(), static_cast<size_t>(n));
                } else if (n >= exdp::HEADER_SIZE) {
                    handleDatagram(buffer.data(), static_cast<size_t>(n), rxUs, plaintext);
                }
            }
            int64_t exitUs = 0;
            while (m_linkSimulator.release(PipelineClock::NowUs(), leftLink, exitUs)) {
                handleDatagram(leftLink.data(), leftLink.size(), exitUs, plaintext);
            }

            // Periodic quality report and clock sync (also while the screen is static)
            if (m_state.load() == State::Streaming) {
                auto now = Clock::now();
                float elapsed = std::chrono::duration<float>(now - m_lastQualityReport).count();
                if (elapsed >= QUALITY_REPORT_INTERVAL) {
                    sendQualityReport();
                    m_lastQualityReport = now;
                }
                sendRateFeedback();
                if (m_pingBurst.exchange(false)) {
                    m_fastPingsLeft = CLOCK_PING_BURST;
                    m_nextPing = now;
                }
                if (now >= m_nextPing) {
                    sendClockPing();
                    int intervalMs = m_fastPingsLeft > 0 ? CLOCK_PING_BURST_MS : CLOCK_PING_INTERVAL_MS;
                    if (m_fastPingsLeft > 0) m_fastPingsLeft--;
                    m_nextPing = now + std::chrono::milliseconds(intervalMs);
                }
            }
        }
    } catch (const std::exception& e) {
        LOG_CRITICAL("Net") << "Fatal error in UDP thread: " << e.what();
    }

    LOG_DEBUG("Net") << "UDP receive loop exiting";
}

void StreamReceiver::handleDatagram(const uint8_t* data, size_t n, int64_t rxUs, std::vector<uint8_t>& plaintext) {
    exdp::ProtocolHeader header;
    auto session = std::atomic_load(&m_session);
    if (!exdp::parseHeader(data, n, header)) {
        countRejectedPacket();   // not ours
    } else if (!session || !(header.flags & exdp::FLAG_ENCRYPTED) ||
               header.version != exdp::PROTOCOL_VERSION) {
        countRejectedPacket();
        LOG_EVERY_MS(5000, LogLevel::Warning, "Net") << "Dropping unauthenticated UDP packet";
    } else if (!session->openVideo(data, n, exdp::HEADER_SIZE, plaintext)) {
        // Forged, corrupted or replayed: never reaches the decoder
        countRejectedPacket();
        LOG_EVERY_MS(5000, LogLevel::Warning, "Net")
            << "Video packet failed authentication or was replayed ("
            << session->videoRejected() << " so far)";
    } else {
        {
            std::lock_guard<std::mutex> lock(m_statsMutex);
            m_stats.bytesReceived += n;
            m_stats.packetsReceived++;
        }
        trackUdpSequence(header.sequence);
        // Step 6: every video packet carries its frame's Mac send time
        if (m_delayReset.exchange(false)) m_delayMonitor.reset();
        m_delayMonitor.onPacket(header.timestamp, rxUs, n);

        auto type = static_cast<exdp::MessageType>(header.type);
        const uint8_t* payload = plaintext.data();
        size_t payloadLen = plaintext.size();

        if (type == exdp::MessageType::VideoFrame) {
            handleVideoFrame(header, payload, payloadLen, rxUs);
        } else if (type == exdp::MessageType::VideoFragment) {
            handleVideoFragment(header, payload, payloadLen, rxUs);
        } else if (type == exdp::MessageType::VideoParity) {
            handleVideoParity(header, payload, payloadLen, rxUs);
        }
    }
}

void StreamReceiver::countRejectedPacket() {
    std::lock_guard<std::mutex> lock(m_statsMutex);
    m_stats.packetsRejected++;
}

void StreamReceiver::trackUdpSequence(uint32_t sequence) {
    // The Mac numbers every UDP packet consecutively; a gap means packets were lost
    if (m_udpSequenceReset.exchange(false)) m_haveUdpSequence = false;
    if (!m_haveUdpSequence) {
        m_haveUdpSequence = true;
        m_expectedUdpSequence = sequence + 1;
        return;
    }

    int32_t gap = (int32_t)(sequence - m_expectedUdpSequence);
    if (gap == 0) {
        m_expectedUdpSequence = sequence + 1;
    } else if (gap > 0 && gap < 10000) {
        {
            std::lock_guard<std::mutex> lock(m_statsMutex);
            m_stats.packetsLost += (uint64_t)gap;
        }
        m_expectedUdpSequence = sequence + 1;
        // Later P-frames reference the lost data — refresh with a keyframe.
        // With parity the lost packet is usually rebuilt: the KeyframeGate
        // asks only if a frame really goes missing.
        if (!m_parityActive.load()) requestKeyframeAfterLoss();
    } else if (gap < 0 && gap > -1000) {
        // Late / reordered packet — already counted as lost, nothing to do
    } else {
        m_expectedUdpSequence = sequence + 1;  // sender restarted numbering
    }
}

void StreamReceiver::requestKeyframeAfterLoss() {
    if (m_state.load() != State::Streaming) return;
    auto now = Clock::now();
    if (now - m_lastLossKeyframeRequest <
        std::chrono::milliseconds(KEYFRAME_REQUEST_INTERVAL_MS)) return;
    m_lastLossKeyframeRequest = now;
    requestKeyframe();
}

void StreamReceiver::sendRateFeedback() {
    // UDP thread, every 100 ms while streaming (DelayMonitor.h)
    uint64_t received, lost;
    {
        std::lock_guard<std::mutex> lock(m_statsMutex);
        received = m_stats.packetsReceived;
        lost = m_stats.packetsLost;
    }
    RateReport r;
    if (!m_delayMonitor.report(PipelineClock::NowUs(), received, lost, r)) return;
    {
        std::lock_guard<std::mutex> lock(m_statsMutex);
        if (r.samples) {
            m_stats.queuingDelayUs = r.queuingDelayUs;
            m_stats.rateState = r.state;
        }
    }
    if (!m_rateFeedback.load() || !isSecure()) return;
    exdp::RateFeedbackPayload p;
    p.queuingDelayUs = r.queuingDelayUs;
    p.receivedKbps = r.receivedKbps;
    p.lossPercent100 = r.lossPercent100;
    p.state = static_cast<uint8_t>(r.state);
    p.samples = r.samples;
    p.linkKbps = r.linkKbps;
    tcpSendMessage(exdp::MessageType::RateFeedback, &p, sizeof(p));
}

void StreamReceiver::requestKeyframe() {
    if (!isSecure()) return;
    tcpSendMessage(exdp::MessageType::KeyframeReq, nullptr, 0);
    std::lock_guard<std::mutex> lock(m_statsMutex);
    m_stats.keyframeRequests++;
}

// ── Control Message Handlers ────────────────────────────────────────────────

void StreamReceiver::handleWelcome(const std::vector<uint8_t>&) {
    // The keyframe is requested by the UI thread once the decoder is ready
    // (requesting it here races with the decoder reset on START_STREAM).
    LOG_INFO("Net") << "WELCOME received";
}

void StreamReceiver::handleStartStream(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::StartStreamPayload)) return;

    exdp::StartStreamPayload info;
    memcpy(&info, payload.data(), sizeof(info));

    LOG_INFO("Net") << "START_STREAM: " << info.width << "x" << info.height
              << " @ " << info.fps << " FPS, " << (info.bitrate / 1000000) << " Mbps";

    m_udpSequenceReset.store(true);
    m_frameSeqReset.store(true);     // the Mac restarts its frame numbering
    m_assemblerReset.store(true);
    m_parityActive.store(false);     // until this stream's first parity packet
    m_delayReset.store(true);        // the Mac's packet timestamps restart at 0
    m_pingBurst.store(true);         // a few quick pings so latency is known within ~1 s
    m_reconnectAttempts = 0;  // fully recovered — reset backoff
    setDisplayElsewhere(DisplayWhere::Here, {});   // D4: shown here now
    m_accessWaiting.store(false);                  // D6: allowed
    m_state.store(State::Streaming);

    if (m_streamInfoCallback) {
        m_streamInfoCallback(info.width, info.height, info.fps);
    }
}

void StreamReceiver::handleStopStream() {
    LOG_INFO("Net") << "STOP_STREAM received";
    m_state.store(State::Connected);
}

// ── More than one PC (DEVICES.md D4) ────────────────────────────────────────

void StreamReceiver::handleDisplayState(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::DisplayStatePayload)) {
        LOG_WARN("Net") << "Ignoring a short DISPLAY_STATE";
        return;
    }
    exdp::DisplayStatePayload state;
    memcpy(&state, payload.data(), sizeof(state));
    const std::string other = exdp::SanitizeName(
        std::string(state.otherName, strnlen(state.otherName, sizeof(state.otherName))));
    switch (state.state) {
        case exdp::DISPLAY_IN_USE:
            LOG_INFO("Net") << "The display is shown on '" << other << "': Enter moves it here";
            setDisplayElsewhere(DisplayWhere::InUse, other);
            break;
        case exdp::DISPLAY_MOVED_TO:
            LOG_INFO("Net") << "The display moved to '" << other << "': Enter brings it back";
            SecurityLog::Record("Display moved to ‘" + other + "’ (the Mac at " + m_currentHost + ")");
            setDisplayElsewhere(DisplayWhere::MovedTo, other);
            break;
        case exdp::DISPLAY_FREE:
            LOG_INFO("Net") << "The PC that showed the display has gone: Enter shows it here";
            setDisplayElsewhere(DisplayWhere::Free, {});
            break;
        case exdp::DISPLAY_ASKING:   // D6
            LOG_INFO("Net") << "The Mac's user is asked whether the display may move here";
            setDisplayElsewhere(DisplayWhere::Asking, other);
            break;
        case exdp::DISPLAY_KEPT:
            LOG_INFO("Net") << "The Mac's user kept the display" << (other.empty() ? "" : " on '" + other + "'");
            setDisplayElsewhere(DisplayWhere::Kept, other);
            break;
        case exdp::DISPLAY_RECONNECTING:   // D8
            LOG_INFO("Net") << "'" << other << "' lost its connection: the display is kept for it a while; "
                               "Enter shows it here instead";
            setDisplayElsewhere(DisplayWhere::Reconnecting, other);
            break;
        case exdp::DISPLAY_OWN_SCREEN: {   // SCREENS.md S2: shown here, on a screen of its own
            {
                std::lock_guard<std::mutex> lock(m_controlMutex);
                if (m_controllingPc != other) {
                    LOG_INFO("Net") << (other.empty() ? std::string("This PC has its own screen and uses the Mac's mouse and keyboard")
                                                      : "This PC has its own screen; '" + other + "' uses the Mac's mouse and keyboard");
                }
                m_controllingPc = other;
            }
            setDisplayElsewhere(DisplayWhere::Here, {});
            m_accessWaiting.store(false);
            return;   // it shows here: the stream goes on
        }
        case exdp::DISPLAY_FULL:   // S2
            LOG_INFO("Net") << "The Mac shows all the screens it can (on '" << other << "'): this PC waits for one";
            setDisplayElsewhere(DisplayWhere::Full, other);
            break;
        default:
            LOG_WARN("Net") << "Ignoring DISPLAY_STATE " << int(state.state);
            return;
    }
    // Not shown here (the Mac sent STOP_STREAM first when it moved away)
    State expected = State::Streaming;
    m_state.compare_exchange_strong(expected, State::Connected);
    m_accessWaiting.store(false);   // D6: allowed, it waits for the display
}

// ── What this PC may do, and being removed (DEVICES.md D6) ─────────────────

StreamReceiver::Rights StreamReceiver::rights() const {
    Rights r;
    r.known = m_rightsKnown.load();
    const uint32_t flags = m_rights.load();
    r.control = (flags & exdp::PERM_CONTROL) != 0;
    r.clipboard = (flags & exdp::PERM_CLIPBOARD) != 0;
    return r;
}

void StreamReceiver::handlePermissions(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::PermissionsPayload)) return;
    exdp::PermissionsPayload p;
    memcpy(&p, payload.data(), sizeof(p));
    m_rights.store(p.flags);
    m_rightsKnown.store(true);
    // The security record: the first time, and when they change (not at every reconnect)
    if (m_recordedRights.exchange(static_cast<int64_t>(p.flags)) != static_cast<int64_t>(p.flags)) {
        exdp::MacIdentity mac;
        {
            std::lock_guard<std::mutex> lock(m_handshakeMutex);
            mac = m_macIdentity;
        }
        const std::string name = exdp::SanitizeName(mac.name);
        SecurityLog::Record("Permissions from ‘" + (name.empty() ? std::string("the Mac") : name) + "’" +
                            (mac.hasId ? " (" + exdp::MacIdToHex(mac.id).substr(0, 4) + ")" : std::string()) + ": " +
                            ((p.flags & exdp::PERM_CONTROL) ? "mouse and keyboard" : "view only") +
                            ((p.flags & exdp::PERM_CLIPBOARD) ? ", clipboard" : ", no clipboard"));
    }
    m_accessWaiting.store(false);   // allowed: the Mac says what it may do
    LOG_INFO("Net") << "The Mac allows: " << ((p.flags & exdp::PERM_CONTROL) ? "mouse and keyboard" : "view only")
                    << ((p.flags & exdp::PERM_CLIPBOARD) ? ", clipboard" : ", no clipboard");
}

void StreamReceiver::handleAccess(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::AccessPayload)) return;
    switch (payload[0]) {
        case exdp::ACCESS_WAITING:
            LOG_INFO("Net") << "The Mac asks its user whether this PC may connect";
            m_accessWaiting.store(true);
            break;
        case exdp::ACCESS_REFUSED:
            // Nothing more until this PC's user asks again (Enter)
            LOG_INFO("Net") << "The Mac's user did not allow this PC to connect";
            m_accessWaiting.store(false);
            m_accessRefused.store(true);
            break;
        case exdp::ACCESS_STOPPED:
            // SCREENS.md S5: the Mac's user stopped this PC's screen; Enter connects again
            LOG_INFO("Net") << "The Mac's user stopped this PC's screen";
            SecurityLog::Record("Screen stopped by the user of the Mac at " + m_currentHost +
                                ": disconnected until this PC connects again (Enter)");
            m_accessWaiting.store(false);
            m_stoppedByMac.store(true);
            m_accessRefused.store(true);
            break;
        default:
            break;
    }
}

void StreamReceiver::handleForgotten() {
    // Only inside the session that PAIR_ACCEPT proved (encrypted): the Mac
    // really removed this PC, so its key is useless here too (rule 5)
    std::string macId, service;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        macId = !m_learnedMacId.empty() ? m_learnedMacId : m_targetMacId;
        service = m_targetService;
    }
    if (m_pairingManager) m_pairingManager->forget(macId, service);
    const std::string mac = "the Mac" + (macId.empty() ? std::string() : " " + macId.substr(0, 4)) + " at " + m_currentHost;
    if (m_goodbyeOnly) {
        LOG_INFO("Pairing") << "The Mac removed this PC, as asked";
        SecurityLog::Record("Forgotten: " + mac + " removed this PC, as this PC asked");
        finishGoodbye(Goodbye::Removed);
        return;
    }
    LOG_WARN("Pairing") << "The Mac removed this PC — this PC forgot that pairing too";
    SecurityLog::Record("Forgotten: " + mac + " removed this PC (inside the proven session); this PC forgot it too");
    m_removedByMac.store(true);
}

void StreamReceiver::finishGoodbye(Goodbye result) {
    if (m_goodbye.load() == Goodbye::Pending) m_goodbye.store(result);
    m_running.store(false);   // the connection loop ends; the socket closes behind it
}

void StreamReceiver::setDisplayElsewhere(DisplayWhere where, const std::string& otherPc) {
    std::lock_guard<std::mutex> lock(m_displayMutex);
    if (m_displayElsewhere.where == where && m_displayElsewhere.otherPc == otherPc) return;
    m_displayElsewhere.where = where;
    m_displayElsewhere.otherPc = otherPc;
    m_displayElsewhere.serial++;
}

StreamReceiver::DisplayElsewhere StreamReceiver::displayElsewhere() const {
    std::lock_guard<std::mutex> lock(m_displayMutex);
    return m_displayElsewhere;
}

std::string StreamReceiver::controllingPc() const {
    std::lock_guard<std::mutex> lock(m_controlMutex);
    return m_controllingPc;
}

// ── One PC controls, the others watch (SCREENS.md S3) ──────────────────────

void StreamReceiver::handleControlState(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::ControlStatePayload)) {
        LOG_WARN("Net") << "Ignoring a short CONTROL_STATE";
        return;
    }
    exdp::ControlStatePayload p;
    memcpy(&p, payload.data(), sizeof(p));
    const std::string other = exdp::SanitizeName(std::string(p.otherName, strnlen(p.otherName, sizeof(p.otherName))));
    Control state;
    switch (p.state) {
        case exdp::CONTROL_HERE:    state = Control::Here; break;
        case exdp::CONTROL_OTHER:   state = Control::Other; break;
        case exdp::CONTROL_ASKING:  state = Control::Asking; break;
        case exdp::CONTROL_REFUSED: state = Control::Refused; break;
        case exdp::CONTROL_AWAY:    state = Control::Away; break;
        case exdp::CONTROL_NOBODY:  state = Control::Nobody; break;
        default:
            LOG_WARN("Net") << "Ignoring CONTROL_STATE " << int(p.state);
            return;
    }
    Control before;
    {
        std::lock_guard<std::mutex> lock(m_controlMutex);
        before = m_control.state;
        const bool changed = before != state || m_control.otherPc != other;
        m_control.state = state;
        m_control.otherPc = other;
        m_control.serial++;
        if (!changed && state != Control::Refused) return;
    }
    switch (state) {
        case Control::Here:
            LOG_INFO("Net") << "This PC has the Mac's mouse and keyboard";
            break;
        case Control::Other:
            LOG_INFO("Net") << "'" << other << "' has the Mac's mouse and keyboard: F9 asks for them";
            break;
        case Control::Asking:
            LOG_INFO("Net") << "The Mac's user is asked whether this PC may have the mouse and keyboard";
            break;
        case Control::Refused:
            LOG_INFO("Net") << "The Mac's user kept the mouse and keyboard with '" << other << "'";
            break;
        case Control::Away:
            LOG_INFO("Net") << "'" << other << "' has the Mac's mouse and keyboard but lost its connection: F9 takes them";
            break;
        case Control::Nobody:
            LOG_INFO("Net") << "No PC has the Mac's mouse and keyboard: F9 takes them";
            break;
        default:
            break;
    }
    // The security record: control moved here, or away from here
    if (state == Control::Here && before != Control::Here && before != Control::Unknown) {
        SecurityLog::Record("Mouse and keyboard of the Mac at " + m_currentHost + " moved here");
    } else if (before == Control::Here && state == Control::Other) {
        SecurityLog::Record("Mouse and keyboard of the Mac at " + m_currentHost + " moved to ‘" + other + "’");
    }
}

StreamReceiver::ControlInfo StreamReceiver::control() const {
    std::lock_guard<std::mutex> lock(m_controlMutex);
    return m_control;
}

bool StreamReceiver::requestControl() {
    if (!isSecure()) return false;
    {
        std::lock_guard<std::mutex> lock(m_controlMutex);
        if (m_control.state == Control::Unknown) return false;   // a Mac before S3 would not answer
    }
    LOG_INFO("Net") << "Asking the Mac for its mouse and keyboard (F9)";
    tcpSendMessage(exdp::MessageType::ControlRequest, nullptr, 0);
    return true;
}

// ── Watching another screen (SCREENS.md S4) ────────────────────────────────

void StreamReceiver::handleScreenList(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::ScreenListHeader)) {
        LOG_WARN("Net") << "Ignoring a short SCREEN_LIST";
        return;
    }
    exdp::ScreenListHeader header;
    memcpy(&header, payload.data(), sizeof(header));
    ScreensInfo list;
    list.known = true;
    list.mayWatch = (header.flags & exdp::SCREEN_LIST_MAY_WATCH) != 0;
    for (size_t i = 0; i < header.count && i < exdp::SCREEN_LIST_MAX; i++) {
        const size_t at = sizeof(header) + i * sizeof(exdp::ScreenListEntry);
        if (at + sizeof(exdp::ScreenListEntry) > payload.size()) break;   // cut short
        exdp::ScreenListEntry entry;
        memcpy(&entry, payload.data() + at, sizeof(entry));
        if (entry.kind != exdp::SCREEN_KIND_PC && entry.kind != exdp::SCREEN_KIND_MAC) break;   // a newer kind
        ScreenChoice choice;
        choice.id = entry.id;
        choice.macScreen = entry.kind == exdp::SCREEN_KIND_MAC;
        choice.controls = (entry.state & exdp::SCREEN_STATE_CONTROLS) != 0;
        choice.watching = (entry.state & exdp::SCREEN_STATE_WATCHING) != 0;
        choice.watchers = entry.watchers;
        choice.width = entry.width;
        choice.height = entry.height;
        choice.name = exdp::SanitizeName(std::string(entry.name, strnlen(entry.name, sizeof(entry.name))));
        list.screens.push_back(std::move(choice));
    }
    if (!list.mayWatch) list.screens.clear();
    const bool mayWatch = list.mayWatch;
    const size_t count = list.screens.size();
    bool first;
    {
        std::lock_guard<std::mutex> lock(m_controlMutex);
        first = !m_screens.known || m_screens.mayWatch != mayWatch;
        list.serial = m_screens.serial + 1;
        m_screens = std::move(list);
    }
    if (first) {
        LOG_INFO("Net") << (mayWatch ? "The Mac lets this PC watch other screens (F6): " + std::to_string(count) + " now"
                                     : std::string("The Mac does not let this PC watch other screens"));
    }
}

void StreamReceiver::handleWatchState(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::WatchStatePayload)) {
        LOG_WARN("Net") << "Ignoring a short WATCH_STATE";
        return;
    }
    exdp::WatchStatePayload p;
    memcpy(&p, payload.data(), sizeof(p));
    const std::string name = exdp::SanitizeName(std::string(p.name, strnlen(p.name, sizeof(p.name))));
    Watch state;
    switch (p.state) {
        case exdp::WATCH_OWN:         state = Watch::Own; break;
        case exdp::WATCH_WATCHING:    state = Watch::Watching; break;
        case exdp::WATCH_REFUSED:     state = Watch::Refused; break;
        case exdp::WATCH_GONE:        state = Watch::Gone; break;
        case exdp::WATCH_TOO_SLOW:    state = Watch::TooSlow; break;
        case exdp::WATCH_UNAVAILABLE: state = Watch::Unavailable; break;
        default:
            LOG_WARN("Net") << "Ignoring WATCH_STATE " << int(p.state);
            return;
    }
    const bool mac = p.kind == exdp::SCREEN_KIND_MAC;
    const std::string what = mac ? "the Mac's own screen" : "'" + name + "'s screen";
    WatchInfo before;
    {
        std::lock_guard<std::mutex> lock(m_controlMutex);
        before = m_watch;
        m_watch.state = state;
        m_watch.watchedBefore = state == Watch::Refused && p.screenId != 0;
        m_watch.macScreen = mac;
        m_watch.id = p.screenId;
        m_watch.name = name;
        m_watch.serial++;
    }
    switch (state) {
        case Watch::Own:
            LOG_INFO("Net") << "This PC shows its own screen" << (before.state == Watch::Watching ? " again" : "");
            break;
        case Watch::Watching:
            LOG_INFO("Net") << "This PC shows " << what;
            if (before.state != Watch::Watching || before.id != p.screenId) {
                SecurityLog::Record(mac ? "Watching the Mac's own screen (the Mac at " + m_currentHost + ")"
                                        : "Watching ‘" + name + "’'s screen on the Mac at " + m_currentHost);
            }
            break;
        case Watch::Refused:
            LOG_INFO("Net") << "The Mac does not let this PC watch other screens"
                            << (p.screenId != 0 ? " any more: its own screen again" : "");
            break;
        case Watch::Gone:
            LOG_INFO("Net") << what << " went: this PC shows its own again";
            break;
        case Watch::TooSlow:
            LOG_INFO("Net") << "This PC's connection is too slow for " << what << ": its own screen again";
            break;
        case Watch::Unavailable:
            LOG_INFO("Net") << "That screen is not on the Mac now";
            break;
    }
}

void StreamReceiver::handleScreenWatchers(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::ScreenWatchersHeader)) {
        LOG_WARN("Net") << "Ignoring a short SCREEN_WATCHERS";
        return;
    }
    WatchersInfo now;
    now.count = payload[0];
    for (size_t i = 0; i < static_cast<size_t>(now.count) && i < exdp::SCREEN_WATCHERS_NAMES; i++) {
        const size_t at = sizeof(exdp::ScreenWatchersHeader) + i * 64;
        if (at + 64 > payload.size()) break;
        const char* field = reinterpret_cast<const char*>(payload.data() + at);
        now.names.push_back(exdp::SanitizeName(std::string(field, strnlen(field, 64))));
    }
    std::vector<std::string> added;
    {
        std::lock_guard<std::mutex> lock(m_controlMutex);
        for (const std::string& name : now.names) {
            if (std::find(m_watchers.names.begin(), m_watchers.names.end(), name) == m_watchers.names.end()) {
                added.push_back(name);
            }
        }
        now.serial = m_watchers.serial + 1;
        m_watchers = now;
    }
    // The owner is told, and the security record keeps it
    for (const std::string& name : added) {
        LOG_INFO("Net") << "'" << name << "' watches this PC's screen";
        SecurityLog::Record("‘" + name + "’ watches this PC's screen (the Mac at " + m_currentHost + ")");
    }
    if (now.count == 0) LOG_INFO("Net") << "Nobody watches this PC's screen now";
}

StreamReceiver::ScreensInfo StreamReceiver::screens() const {
    std::lock_guard<std::mutex> lock(m_controlMutex);
    return m_screens;
}

StreamReceiver::WatchInfo StreamReceiver::watch() const {
    std::lock_guard<std::mutex> lock(m_controlMutex);
    return m_watch;
}

StreamReceiver::WatchersInfo StreamReceiver::watchers() const {
    std::lock_guard<std::mutex> lock(m_controlMutex);
    return m_watchers;
}

bool StreamReceiver::requestWatch(uint32_t screenId) {
    if (!isSecure()) return false;
    {
        std::lock_guard<std::mutex> lock(m_controlMutex);
        if (!m_screens.known) return false;   // a Mac before S4 would not answer
    }
    LOG_INFO("Net") << (screenId == 0 ? std::string("Back to this PC's own screen")
                                      : "Asking the Mac to show screen #" + std::to_string(screenId) + " here");
    exdp::WatchRequestPayload request;
    request.screenId = screenId;
    tcpSendMessage(exdp::MessageType::WatchRequest, &request, sizeof(request));
    return true;
}

bool StreamReceiver::takeDisplay() {
    DisplayElsewhere now = displayElsewhere();
    // S2: a full Mac gives this PC a screen by itself when one is free
    if (now.where == DisplayWhere::Here || now.where == DisplayWhere::Full || !isSecure()) return false;
    LOG_INFO("Net") << "Moving the display here"
                    << (now.otherPc.empty() ? std::string() : " from '" + now.otherPc + "'") << " (Enter)";
    SecurityLog::Record("Display taken here (Enter)" +
                        (now.otherPc.empty() ? std::string() : " from ‘" + now.otherPc + "’"));
    tcpSendMessage(exdp::MessageType::TakeDisplay, nullptr, 0);
    return true;
}

// ── Video Frame Handlers ────────────────────────────────────────────────────

void StreamReceiver::handleVideoFrame(const exdp::ProtocolHeader& header,
                                       const uint8_t* data, size_t dataLen, int64_t rxUs) {
    // Complete frame in a single packet
    bool isKeyframe = (header.flags & exdp::FLAG_KEYFRAME) != 0;
    bool hasTiming = (header.flags & exdp::FLAG_TIMING) != 0;
    std::vector<uint8_t> frameData(data, data + dataLen);
    deliverFrame(frameData, isKeyframe, hasTiming, rxUs, rxUs);
}

void StreamReceiver::handleVideoFragment(const exdp::ProtocolHeader& header,
                                          const uint8_t* data, size_t dataLen, int64_t rxUs) {
    if (dataLen < sizeof(exdp::FragmentHeader)) return;
    exdp::FragmentHeader fragHeader;
    memcpy(&fragHeader, data, sizeof(fragHeader));

    const FrameAssembler::PacketInfo info{ (header.flags & exdp::FLAG_KEYFRAME) != 0,
                                           (header.flags & exdp::FLAG_TIMING) != 0, rxUs };
    AssembledFrame frame;
    bool complete;
    size_t lost;
    uint64_t parity, rebuiltFragments, rebuiltFrames;
    {
        std::lock_guard<std::mutex> lock(m_fragmentMutex);
        if (m_assemblerReset.exchange(false)) m_assembler.reset();
        // The assembler rejects nonsensical headers instead of building huge frames
        complete = m_assembler.addFragment(fragHeader.frameSequence, fragHeader.fragmentIndex,
                                           fragHeader.fragmentTotal, data + sizeof(fragHeader),
                                           dataLen - sizeof(fragHeader), info, frame);
        lost = m_assembler.dropOld();
        parity = m_assembler.parityPackets();
        rebuiltFragments = m_assembler.fragmentsRebuilt();
        rebuiltFrames = m_assembler.framesRebuilt();
    }
    {
        std::lock_guard<std::mutex> slock(m_statsMutex);
        m_stats.fragmentsReceived++;
    }
    afterAssembly(complete, frame, lost, parity, rebuiltFragments, rebuiltFrames, rxUs);
}

void StreamReceiver::handleVideoParity(const exdp::ProtocolHeader& header,
                                       const uint8_t* data, size_t dataLen, int64_t rxUs) {
    if (dataLen < sizeof(exdp::ParityHeader)) return;
    exdp::ParityHeader parityHeader;
    memcpy(&parityHeader, data, sizeof(parityHeader));
    m_parityActive.store(true);

    const FrameAssembler::PacketInfo info{ (header.flags & exdp::FLAG_KEYFRAME) != 0,
                                           (header.flags & exdp::FLAG_TIMING) != 0, rxUs };
    AssembledFrame frame;
    bool complete;
    size_t lost;
    uint64_t parity, rebuiltFragments, rebuiltFrames;
    {
        std::lock_guard<std::mutex> lock(m_fragmentMutex);
        if (m_assemblerReset.exchange(false)) m_assembler.reset();
        complete = m_assembler.addParity(parityHeader.frameSequence, parityHeader.fragmentTotal,
                                         parityHeader.groupIndex, parityHeader.groupCount,
                                         parityHeader.frameBytes, data + sizeof(parityHeader),
                                         dataLen - sizeof(parityHeader), info, frame);
        lost = m_assembler.dropOld();
        parity = m_assembler.parityPackets();
        rebuiltFragments = m_assembler.fragmentsRebuilt();
        rebuiltFrames = m_assembler.framesRebuilt();
    }
    afterAssembly(complete, frame, lost, parity, rebuiltFragments, rebuiltFrames, rxUs);
}

void StreamReceiver::afterAssembly(bool complete, AssembledFrame& frame, size_t framesLost,
                                   uint64_t parityPackets, uint64_t fragmentsRebuilt,
                                   uint64_t framesRebuilt, int64_t rxUs) {
    {
        std::lock_guard<std::mutex> lock(m_statsMutex);
        m_stats.framesDropped += framesLost;
        m_stats.parityPackets = parityPackets;
        m_stats.fragmentsRebuilt = fragmentsRebuilt;
        m_stats.framesRebuilt = framesRebuilt;
    }
    // Late safety net: the KeyframeGate has usually asked already
    if (framesLost) requestKeyframeAfterLoss();
    if (complete) deliverFrame(frame.data, frame.keyframe, frame.hasTiming, frame.firstPacketUs, rxUs);
}

void StreamReceiver::deliverFrame(const std::vector<uint8_t>& frameData, bool isKeyframe,
                                  bool hasTiming, int64_t firstPacketUs, int64_t completeUs) {
    FrameTimeline timeline;
    timeline.keyframe = isKeyframe;
    timeline.firstPacketUs = firstPacketUs;
    timeline.completeUs = completeUs;

    const uint8_t* bitstream = frameData.data();
    size_t bitstreamLen = frameData.size();
    uint64_t newlyExpected = 1;   // without frame numbers every frame counts once

    if (hasTiming) {
        // Phase 16: Mac timestamps precede the H.264 data
        if (bitstreamLen <= sizeof(exdp::FrameTimingPrefix)) return;  // malformed
        exdp::FrameTimingPrefix prefix;
        memcpy(&prefix, bitstream, sizeof(prefix));
        bitstream += sizeof(prefix);
        bitstreamLen -= sizeof(prefix);

        timeline.hasSenderTiming = true;
        timeline.captureTimeValid = (prefix.flags & exdp::TIMING_CAPTURE_VALID) != 0;
        timeline.frameSequence = prefix.frameSequence;
        timeline.captureUs = prefix.captureUs;
        timeline.encodeStartUs = prefix.encodeStartUs;
        timeline.encodeEndUs = prefix.encodeEndUs;
        timeline.sendUs = prefix.sendUs;

        // Frames lost completely (every fragment) show up as gaps in the numbering
        if (m_frameSeqReset.exchange(false)) m_haveFrameSeq = false;
        if (m_haveFrameSeq) {
            int32_t gap = (int32_t)(prefix.frameSequence - m_lastFrameSeq);
            if (gap > 0 && gap < 10000) {
                newlyExpected = (uint64_t)gap;
                m_lastFrameSeq = prefix.frameSequence;
            } else if (gap <= 0 && gap > -10000) {
                newlyExpected = 0;   // late or duplicate frame: already counted
            } else {
                m_lastFrameSeq = prefix.frameSequence;   // numbering restarted
            }
        } else {
            m_haveFrameSeq = true;
            m_lastFrameSeq = prefix.frameSequence;
        }

        if (timeline.captureTimeValid) m_jitter.addFrame(prefix.captureUs, completeUs);
    }
    timeline.bytes = (uint32_t)bitstreamLen;

    {
        std::lock_guard<std::mutex> lock(m_statsMutex);
        m_stats.framesReceived++;
        m_stats.framesExpected += newlyExpected;
        if (isKeyframe) m_stats.keyframesReceived++;
        m_stats.jitterMs = m_jitter.jitterMs();
    }

    if (m_frameCallback) {
        m_frameCallback(bitstream, bitstreamLen, timeline);
    }
}

// ── Quality Reporting ───────────────────────────────────────────────────────

void StreamReceiver::sendQualityReport() {
    Stats currentStats = getStats();

    // Packet loss since last report, from UDP sequence gaps
    uint64_t newPackets = currentStats.packetsReceived - m_prevPacketsReceived;
    uint64_t newLost = currentStats.packetsLost - m_prevPacketsLost;
    uint64_t expected = newPackets + newLost;
    uint32_t lossPercent100 = expected > 0 ? (uint32_t)((newLost * 10000) / expected) : 0;

    uint64_t newDropped = currentStats.framesDropped - m_prevFramesDropped;

    // Queue depth from fragment reassembly
    uint32_t queueDepth = 0;
    {
        std::lock_guard<std::mutex> lock(m_fragmentMutex);
        queueDepth = (uint32_t)m_assembler.incomplete();
    }

    ClockSync::Estimate sync = m_clockSync.estimate();

    exdp::QualityReportPayload report;
    report.packetLossPercent = lossPercent100;
    report.rttMs = sync.valid ? (uint32_t)(sync.smoothedRttMs + 0.5) : 0;
    report.framesDropped = (uint32_t)newDropped;
    report.queueDepth = queueDepth;
    report.latencyUs = m_reportedLatencyUs.load();

    tcpSendMessage(exdp::MessageType::QualityReport, &report, sizeof(report));

    m_prevFramesReceived = currentStats.framesReceived;
    m_prevFramesDropped = currentStats.framesDropped;
    m_prevPacketsReceived = currentStats.packetsReceived;
    m_prevPacketsLost = currentStats.packetsLost;
}

// ── Clock Sync & Sender Stats (Phase 16) ────────────────────────────────────

void StreamReceiver::sendClockPing() {
    // Our clock goes in the header; the Mac's PONG echoes it back with its own
    tcpSendMessage(exdp::MessageType::Ping, nullptr, 0, (uint64_t)PipelineClock::NowUs());
}

void StreamReceiver::handlePong(const exdp::ProtocolHeader& header, const std::vector<uint8_t>& payload) {
    const int64_t recvUs = PipelineClock::NowUs();
    if (payload.size() < sizeof(uint64_t)) return;   // old Mac build: no echo, no sync
    uint64_t sentUs = 0;
    memcpy(&sentUs, payload.data(), sizeof(sentUs));
    if (sentUs == 0) return;
    m_clockSync.addSample((int64_t)sentUs, header.timestamp, recvUs);
}

void StreamReceiver::handleSenderStats(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::SenderStatsPayload)) return;
    exdp::SenderStatsPayload p;
    memcpy(&p, payload.data(), sizeof(p));

    SenderSample s;
    s.valid = true;
    s.captureFps = p.captureFps100 / 100.0;
    s.encodeFps = p.encodeFps100 / 100.0;
    s.cpuPercent = p.cpuPercent100 / 100.0;
    s.memoryMB = p.memoryMB;
    s.encoderMbps = p.encoderKbps / 1000.0;
    s.targetMbps = p.targetKbps / 1000.0;
    s.hardwareEncoder = (p.flags & exdp::SENDER_HW_ENCODER) != 0;
    s.pacingSpreadUs = p.pacingSpreadUs;

    std::lock_guard<std::mutex> lock(m_senderMutex);
    m_senderSample = s;
    m_senderSampleTime = Clock::now();
}

SenderSample StreamReceiver::senderStats() const {
    std::lock_guard<std::mutex> lock(m_senderMutex);
    if (!m_senderSample.valid || Clock::now() - m_senderSampleTime > std::chrono::seconds(3)) {
        return SenderSample{};
    }
    return m_senderSample;
}

// ── Handshake (protocol v2, see Security/SecureChannel.h) ───────────────────

void StreamReceiver::setTargetMac(const std::string& macId, const std::string& serviceName) {
    std::lock_guard<std::mutex> lock(m_handshakeMutex);
    m_targetMacId = macId;
    m_targetService = serviceName;
}

bool StreamReceiver::pairAgainPending(PairAgainRequest& out) const {
    std::lock_guard<std::mutex> lock(m_handshakeMutex);
    if (!m_pairAgainPending) return false;
    out = m_pairAgain;
    return true;
}

void StreamReceiver::askPairAgain(PairAgainReason reason, const std::string& macId, bool connectionStaysOpen) {
    m_pairAgainPending = true;
    m_pairAgainOnOpenConnection = connectionStaysOpen;
    m_pairAgainConnection = m_connectionId.load();
    m_pairAgain.reason = reason;
    m_pairAgain.macId = macId;
    m_pairAgain.macName = exdp::SanitizeName(m_macIdentity.name);
}

bool StreamReceiver::consentFor(const std::string& macId) const {
    return m_pairAgainConsent && m_pairAgainConsentMac == macId;
}

void StreamReceiver::pairAgain() {
    crypto::Bytes reveal;
    bool revealNow = false;
    std::string macId;
    PairAgainReason reason;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        if (!m_pairAgainPending) return;
        m_pairAgainPending = false;
        reason = m_pairAgain.reason;
        macId = m_pairAgain.macId;
        m_pairAgainConsent = true;   // for the rest of this session: no second question
        m_pairAgainConsentMac = macId;
        if (m_pairAgainOnOpenConnection && m_pairAgainConnection == m_connectionId.load() && !m_pendingReveal.empty()) {
            reveal.swap(m_pendingReveal);
            revealNow = true;
        }
        if (reason != PairAgainReason::MacForgotUs) m_deviceIdOverride.clear();   // the fresh ID must win
    }
    LOG_INFO("Pairing") << "Pairing again with Mac " << (macId.empty() ? std::string("(no ID)") : macId.substr(0, 4) + "…")
                        << ", as the user asked";
    SecurityLog::Record("The user agreed to pair again with the Mac " +
                        (macId.empty() ? std::string("(no ID)") : macId.substr(0, 4)) + " (a new code is needed)");
    if (revealNow) {
        // This connection waited: now the Mac may show its code
        tcpSendMessage(exdp::MessageType::KeyReveal, reveal.data(), static_cast<uint32_t>(reveal.size()));
        m_pinWantedFor.store(m_connectionId.load());
        m_pinRequestNew.store(true);
        return;
    }
    // The connection ended. A Mac that knows this PC by another key needs a
    // device ID of its own; then reconnect at once.
    if (reason != PairAgainReason::MacForgotUs && m_pairingManager) m_pairingManager->beginPairAgain(macId);
    m_skipBackoff.store(true);
    m_pairAgainAnswered.store(true);
}

bool StreamReceiver::waitForPairAgainAnswer() {
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        if (!m_pairAgainPending) return false;
        m_pairAgainOnOpenConnection = false;   // that connection is gone
    }
    m_state.store(State::Reconnecting);
    while (m_running.load() && !m_pairAgainAnswered.load()) Sleep(100);
    const bool answered = m_pairAgainAnswered.exchange(false);
    return answered && m_running.load();
}

// ── Several Macs (DEVICES.md D8) ───────────────────────────────────────────

void StreamReceiver::markWrongMac(const std::string& why) {
    const std::string host = m_currentHost;
    LOG_WARN("Net") << "The Mac at " << host << " is not the one this PC looks for (" << why
                    << "): that address is skipped from now on";
    SecurityLog::RecordEvery("wrong-mac-" + host, 60000,
                             "Not used: the Mac at " + host + " is not the one this PC looks for (" + why + ")");
    {
        std::lock_guard<std::mutex> lock(m_hostMutex);
        if (std::find(m_wrongHosts.begin(), m_wrongHosts.end(), host) == m_wrongHosts.end()) m_wrongHosts.push_back(host);
    }
    if (m_goodbyeOnly) finishGoodbye(Goodbye::Failed);   // D6: the Mac to tell is not there
    m_skipBackoff.store(true);   // the Mac's other addresses at once
}

std::vector<std::string> StreamReceiver::wrongAddresses() const {
    std::lock_guard<std::mutex> lock(m_hostMutex);
    return m_wrongHosts;
}

bool StreamReceiver::waitForPairingRetry() {
    // D5 "pairing closed", D6 "not allowed" and "removed this PC": the user decides
    if (!m_pairingClosed.load() && !m_accessRefused.load() && !m_removedByMac.load()) return false;
    m_state.store(State::Reconnecting);
    while (m_running.load() && !m_pairingRetry.load()) Sleep(100);
    m_pairingRetry.store(false);
    m_pairingClosed.store(false);
    m_accessRefused.store(false);
    m_stoppedByMac.store(false);
    m_removedByMac.store(false);
    return m_running.load();
}

void StreamReceiver::retryPairing() {
    if (!m_pairingClosed.load() && !m_accessRefused.load() && !m_removedByMac.load()) return;
    LOG_INFO("Pairing") << "Trying again (Enter)";
    m_pairingRetry.store(true);
}

// ── Pairing with the Mac's password ─────────────────────────────────────────

bool StreamReceiver::waitForPassword() {
    if (m_passwordAsk.load() == PasswordAsk::None) return false;
    m_state.store(State::Reconnecting);
    while (m_running.load() && m_passwordAsk.load() != PasswordAsk::None) Sleep(50);
    return m_running.load();
}

void StreamReceiver::submitPassword(const std::string& password) {
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        m_password = password;
    }
    LOG_INFO("Pairing") << "Trying the password typed";
    m_passwordAsk.store(PasswordAsk::None);   // waitForPassword goes on
}

void StreamReceiver::forgetPassword() {
    std::lock_guard<std::mutex> lock(m_handshakeMutex);
    if (!m_password.empty()) SecureZeroMemory(&m_password[0], m_password.size());
    m_password.clear();
}

bool StreamReceiver::handlePasswordShare(const std::vector<uint8_t>& payload) {
    std::unique_ptr<password::Exchange> exchange;
    crypto::Bytes shared;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        exchange = std::move(m_passwordExchange);
        shared.swap(m_sharedSecret);
    }
    if (!exchange) return false;   // not asked for
    auto keys = exchange->finish(shared, payload.data(), payload.size());
    if (!keys) {
        LOG_ERROR("Pairing") << "The Mac's part of the password exchange is malformed — not trusting this connection";
        return false;
    }
    const crypto::Bytes mac = KeySchedule::Confirmation(keys->confirmWin, keys->transcriptHash);
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        m_handshakeKeys = std::move(keys);
        m_handshakeIsNewPairing = true;
    }
    tcpSendMessage(exdp::MessageType::PairConfirm, mac.data(), static_cast<uint32_t>(mac.size()));
    return true;
}

exdp::MacIdentity StreamReceiver::macIdentity() const {
    std::lock_guard<std::mutex> lock(m_handshakeMutex);
    return m_macIdentity;
}

bool StreamReceiver::macIdentityVerified() const {
    std::lock_guard<std::mutex> lock(m_handshakeMutex);
    return m_macIdentityVerified;
}

bool StreamReceiver::macTakesSecondMonitor() const {
    std::lock_guard<std::mutex> lock(m_handshakeMutex);
    return m_macIdentityVerified && (m_macIdentity.features & exdp::MAC_FEATURE_SECOND_MONITOR) != 0;
}

void StreamReceiver::sendHello() {
    exdp::HelloPayload hello{};
    // Whole characters only: the field holds 63 bytes and a terminating zero
    std::string chosen;
    {
        std::lock_guard<std::mutex> lock(m_nameMutex);
        chosen = m_receiverName;
    }
    const std::string name = exdp::SanitizeName(chosen.empty() ? DefaultReceiverName() : chosen);
    memcpy(hello.receiverName, name.data(), (std::min)(name.size(), sizeof(hello.receiverName) - 1));
    hello.udpPort = m_boundUdpPort.load() ? m_boundUdpPort.load() : m_udpPort;   // D8: the port it really got
    // D3: the device ID this Mac knows this PC by (PairingStore)
    std::string deviceId;
    exdp::MacId wanted{};
    bool hasWanted = false;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        const std::string target = !m_targetMacId.empty() ? m_targetMacId : m_learnedMacId;
        hasWanted = exdp::MacIdFromHex(target, wanted);   // D8: the Mac this PC looks for
        deviceId = !m_deviceIdOverride.empty() ? m_deviceIdOverride
                 : m_pairingManager ? m_pairingManager->deviceIdFor(target, m_targetService) : std::string();
        m_sentDeviceId = deviceId;
        m_usedRecordId.clear();
    }
    strncpy_s(hello.deviceId, deviceId.c_str(), sizeof(hello.deviceId) - 1);

    // A fresh key for every connection; HELLO commits to it so the Mac can't
    // be shown a key chosen after seeing its own
    auto ephemeral = crypto::EcdhKeyPair::Generate();
    if (!ephemeral) {
        LOG_CRITICAL("Pairing") << "Could not generate a P-256 key (Windows CNG) — cannot connect securely";
        setUserMessage("Windows could not create an encryption key.\nSee receiver.log.");
        return;
    }
    crypto::Bytes commitment = KeySchedule::Commitment(ephemeral->publicKey());
    memcpy(hello.commitment, commitment.data(), sizeof(hello.commitment));

    // D2: this receiver reads the Mac's ID and name. A 0.1.0 Mac reads the
    // first 162 bytes and hashes only those (handleKeyExchange).
    exdp::HelloExtension extension;
    extension.appVersion = EXDP_APP_VERSION;
    // D4: this PC waits, connected, while another shows the display
    // D6: it reads what it may do; a goodbye says so
    // D8: it reads "kept for a PC that lost its connection" and says DISCONNECT;
    // and it names the Mac it looks for: another one at this address says so
    extension.features = exdp::FEATURE_MAC_IDENTITY | exdp::FEATURE_DISPLAY_HANDOFF | exdp::FEATURE_DEVICE_RIGHTS |
                         exdp::FEATURE_KEPT_DISPLAY | (m_goodbyeOnly ? exdp::FEATURE_GOODBYE : 0u) |
                         (m_ownScreen ? exdp::FEATURE_OWN_SCREEN : 0u) |
                         (m_ownScreen && m_controlRequests ? exdp::FEATURE_CONTROL : 0u) |
                         (m_ownScreen && m_watchScreens ? exdp::FEATURE_WATCH : 0u) |
                         (m_hubAware ? exdp::FEATURE_HUB : 0u) |
                         (m_passwordPairing ? exdp::FEATURE_PASSWORD : 0u);
    extension.hasWantedMac = hasWanted;
    extension.wantedMac = wanted;
    extension.monitor = m_monitor;   // S6: 1 = this PC's second monitor
    const std::vector<uint8_t> records = exdp::EncodeHelloExtension(extension);
    const uint8_t* bytes = reinterpret_cast<const uint8_t*>(&hello);
    crypto::Bytes message(bytes, bytes + sizeof(hello));
    message.insert(message.end(), records.begin(), records.end());
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        m_ephemeral = std::move(ephemeral);
        m_handshakeKeys.reset();
        m_helloBytes = message;
        m_macIdentity = exdp::MacIdentity{};
        m_macIdentityVerified = false;
    }
    tcpSendMessage(exdp::MessageType::Hello, message.data(), static_cast<uint32_t>(message.size()));
    LOG_INFO("Net") << "HELLO sent as '" << name << "' (device " << deviceId.substr(0, 8) << "…)";
}

bool StreamReceiver::handleKeyExchange(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::KeyExchangePayload)) return false;
    exdp::KeyExchangePayload kx;
    memcpy(&kx, payload.data(), sizeof(kx));
    m_macBusy.store(false);   // D4: the Mac goes on with this PC (it says "busy" only before this)

    // D2: who the Mac says it is, and which bytes both sides hash. A Mac that
    // reads extensions sets the flag even when it sends none, so it cannot be
    // made to look like a 0.1.0 Mac: clearing the flag changes the bytes it hashed.
    const bool macReadsExtensions = (kx.reserved[0] & exdp::KX_FLAG_EXTENSIONS) != 0;
    const size_t extensionSize = payload.size() - sizeof(kx);
    exdp::MacIdentity identity;
    if (macReadsExtensions) {
        if (!exdp::ParseKeyExchangeExtension(payload.data() + sizeof(kx), extensionSize, identity)) {
            LOG_ERROR("Pairing") << "The Mac's identity in KEY_EXCHANGE is malformed — not trusting this connection";
            SecurityLog::RecordEvery("changed-" + m_currentHost, 60000,
                                     "Refused: the Mac at " + m_currentHost + " sent a malformed identity");
            return false;
        }
        if (!identity.hasId) {
            // Our HELLO asked for it, and a Mac that reads extensions always sends it
            LOG_ERROR("Pairing") << "The Mac's ID is missing from KEY_EXCHANGE — the handshake was changed on the "
                                    "way. Not trusting this connection";
            SecurityLog::RecordEvery("changed-" + m_currentHost, 60000,
                                     "Refused: the Mac at " + m_currentHost + " — its ID was removed on the way");
            return false;
        }
    } else if (extensionSize > 0) {
        LOG_ERROR("Pairing") << "KEY_EXCHANGE is longer than a 0.1.0 Mac sends — not trusting this connection";
        SecurityLog::RecordEvery("changed-" + m_currentHost, 60000,
                                 "Refused: the Mac at " + m_currentHost + " — its handshake was changed on the way");
        return false;
    }
    // D8: the Mac this PC looks for (from its list, its records, or this
    // session's first answer): another Mac at this address (an old address of
    // it, now another's) is not used at all — no pairing, no session
    {
        std::string wantedId;
        {
            std::lock_guard<std::mutex> lock(m_handshakeMutex);
            wantedId = !m_targetMacId.empty() ? m_targetMacId : m_learnedMacId;
        }
        const std::string saidId = identity.hasId ? exdp::MacIdToHex(identity.id) : std::string();
        if (!wantedId.empty() && saidId != wantedId) {
            markWrongMac(identity.hasId ? "it says it is the Mac with ID " + saidId.substr(0, 4) + "…"
                                        : std::string("it is a Mac app from before D2"));
            return false;
        }
    }
    m_macReached.store(true);
    crypto::Bytes kxBytes(payload.begin(), payload.end());   // all of it, as the Mac hashed it

    crypto::Bytes ourKey, helloBytes, shared;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        if (!m_ephemeral || m_handshakeKeys) return false;   // unexpected
        ourKey = m_ephemeral->publicKey();
        // A 0.1.0 Mac hashed only the first 162 bytes of our HELLO
        helloBytes = macReadsExtensions || m_helloBytes.size() < sizeof(exdp::HelloPayload)
            ? m_helloBytes
            : crypto::Bytes(m_helloBytes.begin(), m_helloBytes.begin() + sizeof(exdp::HelloPayload));
        if (!m_ephemeral->agree(kx.publicKey, sizeof(kx.publicKey), shared)) {
            LOG_ERROR("Pairing") << "The Mac sent an invalid public key";
            return false;
        }
        m_macIdentity = identity;
        m_macIdentityVerified = false;
    }
    if (identity.hasId) {
        LOG_INFO("Pairing") << "The Mac says it is '" << exdp::SanitizeName(identity.name) << "' (ID "
                            << exdp::MacIdToHex(identity.id).substr(0, 4) << "…, app "
                            << (identity.appVersion.empty() ? "?" : exdp::SanitizeName(identity.appVersion)) << ")";
    } else {
        LOG_INFO("Pairing") << "The Mac app is from before D2: known by its address and network name";
    }

    crypto::Bytes transcript = KeySchedule::TranscriptHash(helloBytes, kxBytes, ourKey);

    // D3: which key, from the records of every paired Mac (PairingPolicy)
    KeyExchangeFacts facts;
    facts.macSaysPaired = kx.mode == exdp::HANDSHAKE_PAIRED;
    facts.macId = identity.hasId ? exdp::MacIdToHex(identity.id) : std::string();
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        facts.sentDeviceId = m_sentDeviceId;
        facts.serviceName = m_targetService;
        facts.alreadyReconnected = m_reconnectedForDeviceId;
        if (!facts.macId.empty()) m_learnedMacId = facts.macId;   // the next HELLO goes to this Mac
    }
    facts.pairingAgain = m_pairingManager && m_pairingManager->isPairAgainId(facts.macId, facts.sentDeviceId);
    if (m_goodbyeOnly && !facts.macSaysPaired) {
        // D6: a Mac from before D6 that does not know this PC: nothing to remove there
        finishGoodbye(Goodbye::AlreadyForgotten);
        return false;
    }
    if (kx.mode == exdp::HANDSHAKE_PASSWORD) {
        // A Mac with a password, which does not know this PC. Whoever answers here learns
        // nothing about what is typed (PasswordPairing.h), also when this PC holds a key for
        // that Mac: the key goes only when the new pairing succeeds.
        std::string typed;
        {
            std::lock_guard<std::mutex> lock(m_handshakeMutex);
            typed = m_password;
        }
        if (typed.empty()) {
            LOG_INFO("Pairing") << "The Mac asks for its password";
            m_passwordAsk.store(PasswordAsk::Needed);
            return false;   // asked without a connection held open: it comes again with the password
        }
        auto exchange = std::make_unique<password::Exchange>();
        const crypto::Bytes verifier = password::Verifier(typed, identity.id.data(), identity.id.size());
        SecureZeroMemory(&typed[0], typed.size());
        if (!identity.hasId || verifier.empty() || !exchange->start(verifier, transcript)) {
            LOG_ERROR("Pairing") << "Could not start the password exchange (Windows CNG)";
            return false;
        }
        const crypto::Bytes share = exchange->share();
        {
            std::lock_guard<std::mutex> lock(m_handshakeMutex);
            m_passwordExchange = std::move(exchange);
            m_sharedSecret = shared;
        }
        LOG_INFO("Pairing") << "Pairing with the Mac's password";
        tcpSendMessage(exdp::MessageType::KeyReveal, ourKey.data(), static_cast<uint32_t>(ourKey.size()));
        tcpSendMessage(exdp::MessageType::PasswordShare, share.data(), static_cast<uint32_t>(share.size()));
        return true;
    }
    const PairingDecision decision = m_pairingManager ? DecideAfterKeyExchange(m_pairingManager->snapshot(), facts)
                                                      : PairingDecision{};
    LOG_INFO("Pairing") << (facts.macSaysPaired ? "The Mac knows this PC" : "The Mac asks for a new pairing")
                        << ": " << PairingActionName(decision.action);

    switch (decision.action) {
        case PairingAction::Reconnect: {
            // This Mac was paired again and knows this PC by its own device ID
            std::lock_guard<std::mutex> lock(m_handshakeMutex);
            m_deviceIdOverride = decision.deviceId;
            m_reconnectedForDeviceId = true;
            m_skipBackoff.store(true);
            return false;
        }
        case PairingAction::NoKey: {
            // Forgotten here, or never paired with this device ID: the Mac can
            // only be asked for a new pairing under a device ID of its own
            std::lock_guard<std::mutex> lock(m_handshakeMutex);
            if (consentFor(facts.macId)) {
                if (m_pairingManager) m_pairingManager->beginPairAgain(facts.macId);
                m_deviceIdOverride.clear();
                m_skipBackoff.store(true);
            } else {
                askPairAgain(PairAgainReason::NoKeyHere, facts.macId, false);
            }
            return false;
        }
        case PairingAction::UseKey: {
            tcpSendMessage(exdp::MessageType::KeyReveal, ourKey.data(), (uint32_t)ourKey.size());
            auto keys = std::make_unique<SessionKeys>(KeySchedule::Derive(shared, &decision.key, transcript));
            crypto::Bytes mac = KeySchedule::Confirmation(keys->confirmWin, transcript);
            {
                std::lock_guard<std::mutex> lock(m_handshakeMutex);
                m_handshakeKeys = std::move(keys);
                m_handshakeIsNewPairing = false;
                m_usedRecordId = decision.recordId;
            }
            tcpSendMessage(exdp::MessageType::PairConfirm, mac.data(), (uint32_t)mac.size());
            LOG_INFO("Pairing") << "Authenticating with the stored pairing";
            return true;
        }
        case PairingAction::NewPairing:
        case PairingAction::AskFirst:
            break;
    }

    // New pairing: the user types the code the Mac shows; it must equal ours
    auto keys = std::make_unique<SessionKeys>(KeySchedule::Derive(shared, nullptr, transcript));
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        m_handshakeKeys = std::move(keys);
        m_handshakeIsNewPairing = true;
        if (decision.action == PairingAction::AskFirst && !consentFor(facts.macId)) {
            // The Mac does not know this PC although this PC holds its key: it
            // forgot this PC, or it is not that Mac. KEY_REVEAL waits, so the
            // Mac shows no pairing request until the user agrees.
            m_pendingReveal = ourKey;
            askPairAgain(PairAgainReason::MacForgotUs, facts.macId, true);
            LOG_WARN("Pairing") << "The Mac does not know this PC although this PC holds its key — asking the user";
            SecurityLog::Record("Asked the user: the Mac at " + m_currentHost + " asks for a new pairing although this PC "
                                "holds its key (it forgot this PC, or it is not that Mac); KEY_REVEAL held back");
            return true;
        }
    }
    tcpSendMessage(exdp::MessageType::KeyReveal, ourKey.data(), (uint32_t)ourKey.size());
    LOG_INFO("Pairing") << "New pairing — enter the code shown in the Mac app";
    m_pinWantedFor.store(m_connectionId.load());
    m_pinRequestNew.store(true);
    return true;
}

bool StreamReceiver::takeCodeRequest(uint32_t& outRequestId) {
    if (!m_pinRequestNew.exchange(false)) return false;
    outRequestId = m_pinWantedFor.load();
    return outRequestId != 0;
}

StreamReceiver::CodeResult StreamReceiver::submitVerificationCode(uint32_t requestId, const std::string& typed) {
    // Claim the request so a double submit or a stale dialog can't send twice
    uint32_t expected = requestId;
    if (requestId == 0 || !m_pinWantedFor.compare_exchange_strong(expected, 0)) {
        LOG_INFO("Pairing") << "Pairing request expired — waiting for a new one";
        return CodeResult::Expired;
    }

    std::string code;
    for (char c : typed) {
        if (c >= '0' && c <= '9') code += c;
    }

    std::string wanted;
    crypto::Bytes mac;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        if (!m_handshakeKeys) return CodeResult::Expired;
        wanted = m_handshakeKeys->verificationCode;
        mac = KeySchedule::Confirmation(m_handshakeKeys->confirmWin, m_handshakeKeys->transcriptHash);
    }

    if (code.size() != wanted.size() ||
        !crypto::ConstantTimeEqual(reinterpret_cast<const uint8_t*>(code.data()),
                                   reinterpret_cast<const uint8_t*>(wanted.data()), wanted.size())) {
        // A typo — or a man in the middle, who causes different codes on the two sides
        LOG_WARN("Pairing") << "The code does not match this connection — restarting pairing with a new code";
        forceReconnect();
        return CodeResult::Mismatch;
    }

    tcpSendMessage(exdp::MessageType::PairConfirm, mac.data(), (uint32_t)mac.size());
    LOG_INFO("Pairing") << "Code verified — approve the pairing on the Mac";
    return CodeResult::Sent;
}

bool StreamReceiver::handlePairAccept(const std::vector<uint8_t>& payload) {
    if (payload.size() < sizeof(exdp::PairAcceptPayload)) return false;
    exdp::PairAcceptPayload accept;
    memcpy(&accept, payload.data(), sizeof(accept));
    m_pinWantedFor.store(0);
    m_macBusy.store(false);

    std::unique_ptr<SessionKeys> keys;
    bool newlyPaired = false;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        keys = std::move(m_handshakeKeys);
        newlyPaired = m_handshakeIsNewPairing;
        m_ephemeral.reset();
    }
    // The Mac proves it derived the same keys (mutual authentication)
    if (!keys || !KeySchedule::Verify(accept.mac, keys->confirmMac, keys->transcriptHash)) {
        LOG_ERROR("Pairing") << "The Mac could not prove the shared keys — not trusting this connection";
        SecurityLog::RecordEvery("proof-" + m_currentHost, 60000,
                                 "Refused: the Mac at " + m_currentHost + " did not prove the shared keys "
                                 "(not the Mac it claims, or the handshake was changed on the way)");
        return false;
    }

    // D9: whether this was a new pairing is what this PC did (the code, or the
    // stored key; the transcript covers KEY_EXCHANGE's mode). PAIR_ACCEPT's
    // flag is outside the proof: someone in between could flip it and make a
    // PC replace a working key, or never store a new one.
    if ((accept.newlyPaired != 0) != newlyPaired) {
        LOG_WARN("Pairing") << "PAIR_ACCEPT says " << (accept.newlyPaired ? "new pairing" : "paired")
                            << ", this handshake was " << (newlyPaired ? "a new pairing" : "with the stored key")
                            << " — going by the handshake";
        SecurityLog::RecordEvery("accept-flag-" + m_currentHost, 60000,
                                 "The Mac at " + m_currentHost + " sent PAIR_ACCEPT with a changed flag (someone "
                                 "in between?): ignored, the pairing is kept as the handshake proved it");
    }
    auto session = std::make_shared<SecureSession>(*keys);
    if (!session->valid()) {
        LOG_CRITICAL("Pairing") << "Could not set up AES-GCM (Windows CNG)";
        return false;
    }
    forgetPassword();   // it did its work, if one was typed
    // The transcript is proven: what the Mac said about itself is true now
    exdp::MacIdentity identity;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        m_macIdentityVerified = true;
        identity = m_macIdentity;
    }
    const std::string macId = identity.hasId ? exdp::MacIdToHex(identity.id) : std::string();
    const std::string macName = exdp::SanitizeName(identity.name);
    std::string sentDeviceId, usedRecordId, service;
    {
        std::lock_guard<std::mutex> lock(m_handshakeMutex);
        sentDeviceId = m_sentDeviceId;
        usedRecordId = m_usedRecordId;
        service = m_targetService;
        m_pairAgainConsent = false;          // done: a later question is a new one
        m_pairAgainPending = false;
        m_reconnectedForDeviceId = false;
    }
    if (newlyPaired && m_pairingManager) {
        // D3: this Mac's record, under the device ID this connection used
        PairedMac paired;
        paired.macId = macId;
        paired.name = macName.empty() ? "Mac at " + m_currentHost : macName;
        paired.deviceId = sentDeviceId;
        paired.key = keys->pairingKey;
        paired.pairedAt = paired.lastUsed = static_cast<int64_t>(std::time(nullptr));
        paired.serviceName = service;
        m_pairingManager->savePairing(paired);
    } else if (m_pairingManager) {
        m_pairingManager->confirmPaired(usedRecordId, macId, macName, service);   // last used; a renamed Mac
    }
    // D7: where it answered, now that it proved who it is: tried first next time
    if (m_pairingManager && !m_goodbyeOnly) m_pairingManager->rememberAddress(macId, service, m_currentHost, m_port);
    {
        // Under the send lock: every message after this point is encrypted
        std::lock_guard<std::mutex> lock(m_sendMutex);
        std::atomic_store(&m_session, session);
    }
    LOG_INFO("Pairing") << (newlyPaired ? "Paired with the Mac" : "Authenticated")
                        << " — connection encrypted (AES-256-GCM)";
    {
        const std::string who = "‘" + (macName.empty() ? std::string("a Mac") : macName) + "’" +
                                (macId.empty() ? std::string() : " (" + macId.substr(0, 4) + ")") + " at " + m_currentHost;
        if (newlyPaired) {
            SecurityLog::Record("Paired with " + who);
        } else if (!m_goodbyeOnly) {
            SecurityLog::RecordEvery("connected-" + macId + m_currentHost, 60000, "Connected to " + who);
        }
    }
    if (m_goodbyeOnly) {
        m_goodbyeAcceptedAt = Clock::now();   // D6: FORGOTTEN follows at once from a Mac of D6
        return true;
    }
    sendReceiverCaps();
    return true;
}

void StreamReceiver::setReceiverCaps(uint32_t flags, uint32_t refreshHz) {
    const bool flagsChanged = m_receiverCaps.exchange(flags) != flags;
    const bool refreshChanged = m_refreshHz.exchange(refreshHz) != refreshHz;
    if ((flagsChanged || refreshChanged) && isSecure()) sendReceiverCaps();
}

void StreamReceiver::setScreenSize(uint32_t pixelsWide, uint32_t pixelsHigh, uint32_t scalePercent) {
    // All three are stored, whichever changed
    const bool wideChanged = m_pixelsWide.exchange(pixelsWide) != pixelsWide;
    const bool highChanged = m_pixelsHigh.exchange(pixelsHigh) != pixelsHigh;
    const bool scaleChanged = m_scalePercent.exchange(scalePercent) != scalePercent;
    const bool changed = wideChanged || highChanged || scaleChanged;
    if (changed && isSecure()) sendReceiverCaps();
}

void StreamReceiver::setPlacement(uint8_t side, int32_t offset) {
    if (side > exdp::MONITOR_SIDE_BELOW) side = 0;
    const bool sideChanged = m_side.exchange(side) != side;
    const bool offsetChanged = m_offset.exchange(offset) != offset;
    if ((sideChanged || offsetChanged) && isSecure()) sendReceiverCaps();
}

void StreamReceiver::sendReceiverCaps() {
    // S6: a second monitor's connection adds where it is (28 bytes); the first
    // one sends 20, as since S2
    struct {
        exdp::ReceiverCapsPayload caps;
        exdp::ReceiverCapsPlacement placement;
    } message{};
    static_assert(sizeof(message) == 28, "RECEIVER_CAPS with placement is 28 bytes");
    exdp::ReceiverCapsPayload& caps = message.caps;
    caps.flags = m_receiverCaps.load();
    caps.refreshHz = m_refreshHz.load();
    caps.pixelsWide = m_pixelsWide.load();       // SCREENS.md S2
    caps.pixelsHigh = m_pixelsHigh.load();
    caps.scalePercent = m_scalePercent.load();
    message.placement.side = m_monitor ? m_side.load() : 0;
    message.placement.offset = message.placement.side ? m_offset.load() : 0;
    static const char* const kSides[] = { "", "right of", "left of", "above", "below" };
    const std::string where = message.placement.side
        ? ", " + std::string(kSides[message.placement.side]) + " the first monitor (" +
              std::to_string(message.placement.offset) + " pt along)"
        : std::string();
    LOGF_INFO("Net", "Telling the Mac: pointer drawn %s, screen %u Hz, %u×%u px at %u %%%s",
              (caps.flags & exdp::CAP_LOCAL_CURSOR) ? "here" : "in the video", caps.refreshHz,
              caps.pixelsWide, caps.pixelsHigh, caps.scalePercent, where.c_str());
    tcpSendMessage(exdp::MessageType::ReceiverCaps, &message,
                   message.placement.side ? static_cast<uint32_t>(sizeof(message))
                                          : static_cast<uint32_t>(sizeof(exdp::ReceiverCapsPayload)));
}

bool StreamReceiver::handlePairReject(const std::vector<uint8_t>& payload) {
    m_pinWantedFor.store(0);
    uint8_t reason = payload.empty() ? static_cast<uint8_t>(exdp::REJECT_GENERIC) : payload[0];
    if (reason == exdp::REJECT_NOT_THIS_MAC) {
        // D8: another Mac has this address now; it showed nothing there
        markWrongMac("it said so");
        return false;
    }
    m_macReached.store(true);   // a Mac at this address answered (one before D8 cannot say "not me")
    if (m_goodbyeOnly) {
        // D6: a Mac that does not know this PC (any more) has nothing to remove
        finishGoodbye(reason == exdp::REJECT_UNKNOWN_DEVICE || reason == exdp::REJECT_PAIRING_CLOSED
                          ? Goodbye::AlreadyForgotten : Goodbye::Failed);
        return false;
    }
    switch (reason) {
        case exdp::REJECT_USER_REJECTED:
            LOG_WARN("Pairing") << "Pairing was rejected on the Mac";
            // Before any proof: what the Mac says, not what is known
            SecurityLog::Record("Pairing turned down: the Mac at " + m_currentHost + " says its user chose Not my PC");
            setUserMessage("Pairing was rejected on the Mac.");   // the list of Macs comes back (D1)
            m_autoReconnect.store(false);   // don't pester the Mac with new requests
            break;
        case exdp::REJECT_UNKNOWN_DEVICE: {
            // D3: the key was refused. Nothing is deleted on the word of an
            // unproven device (rule 5): ask, then pair again with a device ID
            // of its own for this Mac. The record stays until that succeeds.
            LOG_WARN("Pairing") << "The Mac refused this PC's key — keeping the pairing, asking the user";
            SecurityLog::RecordEvery("key-refused-" + m_currentHost, 60000,
                                     "The Mac at " + m_currentHost + " says it does not know this PC's key: the pairing "
                                     "is kept, the user is asked (it forgot this PC, or it is not that Mac)");
            std::lock_guard<std::mutex> lock(m_handshakeMutex);
            const std::string macId = m_learnedMacId;
            if (consentFor(macId)) {
                if (m_pairingManager) m_pairingManager->beginPairAgain(macId);
                m_deviceIdOverride.clear();
                m_skipBackoff.store(true);
            } else {
                askPairAgain(PairAgainReason::KeyRefused, macId, false);
            }
            break;
        }
        case exdp::REJECT_VERSION_MISMATCH:
            LOG_ERROR("Pairing") << "The Mac app uses a different protocol version — update both apps";
            setUserMessage("The Mac app and this receiver are different versions.\nUpdate both apps.");
            m_versionMismatch = true;
            break;
        case exdp::REJECT_BUSY:
            // D4: another PC is pairing with the Mac (decided at HELLO, so no
            // code was asked). Not an error: try again after the usual pause,
            // as an older PC does quietly.
            LOG_INFO("Pairing") << "The Mac is busy pairing with another PC — trying again in 2 s";
            m_macBusy.store(true);   // the card says so while this PC connects again
            m_retrySoon.store(true);
            break;
        case exdp::REJECT_WRONG_PASSWORD:
            LOG_WARN("Pairing") << "The Mac says the password is wrong";
            forgetPassword();
            m_passwordAsk.store(PasswordAsk::Wrong);
            break;
        case exdp::REJECT_PASSWORD_PAUSED:
            LOG_WARN("Pairing") << "Too many wrong passwords: the Mac takes none for a while";
            forgetPassword();
            m_passwordAsk.store(PasswordAsk::TooMany);
            break;
        case exdp::REJECT_PAIRING_CLOSED:
            // D5: this Mac does not know this PC, and nobody opened pairing on
            // it. Retrying would only show "unknown PC" lines there: wait for
            // the user (Enter, after "Pair a new PC…" on the Mac).
            LOG_INFO("Pairing") << "Pairing is closed on the Mac — click \"Pair a new PC\" there, then press Enter here";
            m_macBusy.store(false);
            m_pairingClosed.store(true);
            break;
        default:
            LOG_WARN("Pairing") << "The Mac refused the handshake (reason " << int(reason) << ")";
            break;
    }
    return false;
}

void StreamReceiver::setUserMessage(const std::string& text) {
    std::lock_guard<std::mutex> lock(m_messageMutex);
    m_userMessage = text;
}

std::string StreamReceiver::takeUserMessage() {
    std::lock_guard<std::mutex> lock(m_messageMutex);
    std::string text;
    text.swap(m_userMessage);
    return text;
}
