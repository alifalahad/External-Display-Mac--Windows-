// =============================================================================
// SystemTests.cpp — Windows itself: one receiver, the video port (DEVICES.md D8)
// =============================================================================
// Windows only (also under Wine on the Mac); no window, no Mac:
//   - the session-wide mutex: the first holder runs, a second start is told;
//     once the first has gone, the next start runs
//   - the video port: free → the usual one; held by another program
//     (exclusively, or shared the old way with SO_REUSEADDR) → the next free
//     one, never a share; all ten taken → any port Windows gives; the note
//     names the port, the new one and the holder
// Ports 29877–29899: the app uses 9877, the loopback test 19877–19891.
// =============================================================================

#include "App/SingleInstance.h"
#include "Network/UdpPort.h"

#include <cstdio>
#include <string>
#include <vector>

static int g_checks = 0;
static int g_failures = 0;
#define CHECK(cond)                                                              \
    do {                                                                         \
        g_checks++;                                                              \
        if (!(cond)) {                                                           \
            g_failures++;                                                        \
            std::printf("  FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);        \
        }                                                                        \
    } while (0)

static bool UnderWine() {
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    return ntdll && GetProcAddress(ntdll, "wine_get_version") != nullptr;
}

static void TestSingleInstance() {
    std::printf("One receiver per session: the first runs, a second start is told\n");
    const wchar_t* name = L"Local\\ExternalDisplayReceiver.SystemTests";
    {
        SingleInstance first(name);
        CHECK(first.first());
        SingleInstance second(name);
        CHECK(!second.first());
        SingleInstance third(name);
        CHECK(!third.first());
    }
    SingleInstance again(name);
    CHECK(again.first());   // the first has gone: the next start runs
    // A second start with no window to show (none of this class): told so at once
    CHECK(!ShowRunningReceiver(L"ExternalDisplayNoSuchWindowClass", 0));
    // The class a second start looks for is the one the window registers
    CHECK(std::wstring(kReceiverWindowClass) == L"ExternalDisplayReceiverClass");
}

/// Another program on a UDP port: exclusive, or the old shared way
static SOCKET Hold(uint16_t port, bool shared) {
    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    BOOL on = TRUE;
    if (shared) setsockopt(s, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&on), sizeof(on));
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = INADDR_ANY;
    if (bind(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == SOCKET_ERROR) {
        closesocket(s);
        return INVALID_SOCKET;
    }
    return s;
}

static void TestVideoPort() {
    std::printf("The video port: the usual one, else the next free one, never shared\n");
    const uint16_t base = 29877;

    BoundUdpPort usual = BindVideoPort(base);
    CHECK(usual.socket != INVALID_SOCKET && usual.port == base && usual.note.empty());

    // A second receiver on this computer: the next port, not a share of the first's
    BoundUdpPort second = BindVideoPort(base);
    CHECK(second.socket != INVALID_SOCKET && second.port == base + 1);
    CHECK(second.note.find("29877") != std::string::npos && second.note.find("29878") != std::string::npos);
    std::printf("  note: %s\n", second.note.c_str());
    const std::string holder = UdpPortHolder(base);
    if (holder.empty() && UnderWine()) {
        std::printf("  (the holder's name is not available under Wine)\n");
    } else {
        CHECK(holder.find("(pid ") != std::string::npos);
        std::printf("  holder of %u: %s\n", base, holder.c_str());
    }
    closesocket(usual.socket);
    closesocket(second.socket);

    // A program that holds it the old way (SO_REUSEADDR, as receivers before
    // D8 did): not shared either
    SOCKET old = Hold(base, true);
    CHECK(old != INVALID_SOCKET);
    BoundUdpPort beside = BindVideoPort(base);
    CHECK(beside.socket != INVALID_SOCKET && beside.port != base);
    // And while ours is there, that old way cannot take ours (exclusive)
    if (beside.socket != INVALID_SOCKET && !UnderWine()) {
        SOCKET thief = Hold(beside.port, true);
        CHECK(thief == INVALID_SOCKET);
        if (thief != INVALID_SOCKET) closesocket(thief);
    }
    if (beside.socket != INVALID_SOCKET) closesocket(beside.socket);
    if (old != INVALID_SOCKET) closesocket(old);

    // All ten taken: any free port, and still a working socket
    std::vector<SOCKET> held;
    for (int i = 0; i < kVideoPortCandidates; i++) held.push_back(Hold(static_cast<uint16_t>(base + i), false));
    BoundUdpPort any = BindVideoPort(base);
    CHECK(any.socket != INVALID_SOCKET && (any.port < base || any.port >= base + kVideoPortCandidates));
    std::printf("  all ten taken: port %u\n", any.port);
    if (any.socket != INVALID_SOCKET) closesocket(any.socket);
    for (SOCKET s : held) {
        if (s != INVALID_SOCKET) closesocket(s);
    }
}

int main() {
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        std::printf("WSAStartup failed\n");
        return 1;
    }
    TestSingleInstance();
    TestVideoPort();
    WSACleanup();
    std::printf("\n%d checks, %d failed\n", g_checks, g_failures);
    return g_failures == 0 ? 0 : 1;
}
