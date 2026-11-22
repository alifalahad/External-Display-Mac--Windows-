#pragma once
// =============================================================================
// NetworkInfo.h — What this PC's network looks like (Windows)
// =============================================================================
// DEVICES.md D7: the PC's own IPv4 networks (a Mac's address there is tried
// first), names like studio.local resolved to addresses, and what the PC can
// check itself when no Mac answers: no network, a network Windows treats as
// Public, a firewall rule that blocks this app.
// =============================================================================

#include "App/MacAddress.h"
#include "App/StatusText.h"

#include <string>
#include <vector>

/// IPv4 networks of the adapters that are up (no loopback; 169.254.x.x counts:
/// a direct cable to the Mac)
std::vector<LocalNetwork> LocalNetworks();

/// "studio.local" → its IPv4 addresses (the system's resolver: DNS, mDNS); empty if none
std::vector<std::string> ResolveHostIPv4(const std::string& name);

/// No network, Public profile, firewall rules for this .exe (COM; a few ms,
/// more with very many firewall rules). Any thread.
NetworkFacts CheckNetwork();
