#pragma once
// =============================================================================
// WhoProbe.h — Ask a computer whether it is a Mac that shares its screen
// =============================================================================
// Where discovery does not reach (another network, TailnetFinder.h): connects
// to the app's port, asks WHO, and reads I_AM — the ID, the name and whether
// there is a password, as the Mac's announcement says them on its own
// network. Nothing shows on the Mac. Like an announcement it is only a hint
// for the list: the handshake proves who the Mac is.
// =============================================================================

#include "Network/HandshakeExtension.h"

#include <cstdint>
#include <string>

enum class WhoAnswer {
    Mac,        // `out` says which
    OldMac,     // something is there that hangs up on WHO (a Mac app from before it)
    Nobody,
};

/// Blocks up to timeoutMs. `address`: IPv4.
WhoAnswer AskWho(const std::string& address, uint16_t port, int timeoutMs, exdp::MacIdentity& out);
