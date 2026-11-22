#pragma once
// =============================================================================
// UdpPort.h — The UDP port this PC receives video on (DEVICES.md D8)
// =============================================================================
// The usual one (9877) may be held by another program. Then the next free one
// of ten is used, and any port Windows gives after that; HELLO tells the Mac
// which (every Mac version sends video to the port in HELLO). The socket is
// exclusive (SO_EXCLUSIVEADDRUSE): before D8 it was shared (SO_REUSEADDR), so
// a second program on the port took part of the video, unnoticed. (Only a
// 32-bit receiver under Wine binds plainly: see UdpPort.cpp.)
// =============================================================================

#include <winsock2.h>
#include <cstdint>
#include <string>

struct BoundUdpPort {
    SOCKET socket = INVALID_SOCKET;   // INVALID_SOCKET: no port at all
    uint16_t port = 0;
    std::string note;                 // why it is not the usual one ("" when it is)
};

constexpr int kVideoPortCandidates = 10;

/// A UDP socket for video, bound to `preferred` if it is free
BoundUdpPort BindVideoPort(uint16_t preferred);

/// The program that holds this UDP port, e.g. "obs64.exe (pid 4120)"; "" when unknown
std::string UdpPortHolder(uint16_t port);
