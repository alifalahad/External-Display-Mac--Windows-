// =============================================================================
// UdpPort.cpp — Binding the video port, and who holds it otherwise
// =============================================================================

#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <windows.h>

#include "Network/UdpPort.h"

#include <vector>

#pragma comment(lib, "iphlpapi.lib")

namespace {

/// The 32-bit receiver under Wine (the loopback test on a Mac): Wine's WoW64
/// layer crashed now and then (an access violation inside Wine, never in this
/// code) while video arrived on an exclusive socket, and never on a plain one.
/// There the port is bound plainly: it still is never shared with a program
/// that did not ask to share it. Windows, and 64-bit Wine, keep it exclusive.
bool PlainBindOnly() {
    if (sizeof(void*) != 4) return false;
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    return ntdll && GetProcAddress(ntdll, "wine_get_version") != nullptr;
}

SOCKET BindExclusive(uint16_t port) {
    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s == INVALID_SOCKET) return s;
    // Nobody else may bind this port while we have it (and we never share one)
    BOOL exclusive = TRUE;
    if (!PlainBindOnly()) {
        setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, reinterpret_cast<const char*>(&exclusive), sizeof(exclusive));
    }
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

std::string FileName(const wchar_t* path) {
    const wchar_t* name = path;
    for (const wchar_t* p = path; *p; p++) {
        if (*p == L'\\' || *p == L'/') name = p + 1;
    }
    const int size = WideCharToMultiByte(CP_UTF8, 0, name, -1, nullptr, 0, nullptr, nullptr);
    if (size <= 1) return {};
    std::string out(static_cast<size_t>(size - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, name, -1, &out[0], size, nullptr, nullptr);
    return out;
}

} // namespace

BoundUdpPort BindVideoPort(uint16_t preferred) {
    BoundUdpPort result;
    for (int i = 0; i <= kVideoPortCandidates; i++) {
        // The usual port, the next nine, then any free one (0: Windows chooses)
        const bool any = i == kVideoPortCandidates;
        const uint32_t wanted = any ? 0u : static_cast<uint32_t>(preferred) + static_cast<uint32_t>(i);
        if (wanted > 65535) continue;
        SOCKET s = BindExclusive(static_cast<uint16_t>(wanted));
        if (s == INVALID_SOCKET) continue;
        sockaddr_in bound{};
        int length = sizeof(bound);
        getsockname(s, reinterpret_cast<sockaddr*>(&bound), &length);
        result.socket = s;
        result.port = ntohs(bound.sin_port);
        if (result.port != preferred) {
            const std::string holder = UdpPortHolder(preferred);
            result.note = "UDP port " + std::to_string(preferred) + " is used by " +
                          (holder.empty() ? std::string("another program") : holder) + ": the video comes in on port " +
                          std::to_string(result.port) + " instead (the Mac is told)";
        }
        return result;
    }
    return result;
}

std::string UdpPortHolder(uint16_t port) {
    ULONG size = 0;
    GetExtendedUdpTable(nullptr, &size, FALSE, AF_INET, UDP_TABLE_OWNER_PID, 0);
    if (size == 0) return {};
    std::vector<unsigned char> buffer(size + 1024);
    size = static_cast<ULONG>(buffer.size());
    if (GetExtendedUdpTable(buffer.data(), &size, FALSE, AF_INET, UDP_TABLE_OWNER_PID, 0) != NO_ERROR) return {};
    const auto* table = reinterpret_cast<const MIB_UDPTABLE_OWNER_PID*>(buffer.data());
    for (DWORD i = 0; i < table->dwNumEntries; i++) {
        const MIB_UDPROW_OWNER_PID& row = table->table[i];
        if (ntohs(static_cast<u_short>(row.dwLocalPort)) != port) continue;
        std::string name;
        if (HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, row.dwOwningPid)) {
            wchar_t path[MAX_PATH] = {};
            DWORD length = MAX_PATH;
            if (QueryFullProcessImageNameW(process, 0, path, &length)) name = FileName(path);
            CloseHandle(process);
        }
        return (name.empty() ? std::string("a program") : name) + " (pid " + std::to_string(row.dwOwningPid) + ")";
    }
    return {};
}
