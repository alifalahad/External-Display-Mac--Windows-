#pragma once
// =============================================================================
// TailscaleStatus.h — The Macs of this PC's Tailscale network (portable, tested)
// =============================================================================
// mDNS finds the Macs of this PC's own network only. With Tailscale on the PC
// and on the Mac, signed in to one account, the two reach each other from any
// network; `tailscale status --json` says which machines there are. This
// reads that answer: the Macs that are online, and their addresses. Which of
// them run External Display, they say themselves (WhoProbe.h).
// =============================================================================

#include <string>
#include <vector>

struct TailscaleMac {
    std::string machine;   // its name in the network, e.g. "Alif's MacBook Air"
    std::string address;   // 100.64.0.0/10
};

/// The Macs online in `tailscale status --json`'s answer; none when it is not
/// that (signed out, another program's output)
std::vector<TailscaleMac> ParseTailscaleStatus(const std::string& json);

/// Whether Tailscale on this PC is connected ("BackendState" in that answer):
/// what the list of Macs tells someone who looks for a Mac on another network
enum class TailscaleBackend {
    Unknown,      // no answer it understands (the service is not running)
    Running,      // connected: the Macs of that account answer
    NeedsLogin,   // installed, signed out
    Stopped,      // signed in, switched off
};
TailscaleBackend ParseTailscaleBackend(const std::string& json);
