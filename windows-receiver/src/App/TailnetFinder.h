#pragma once
// =============================================================================
// TailnetFinder.h — Macs on other networks, through Tailscale
// =============================================================================
// The list of Macs (MacFinder) is what answers on this PC's own network. With
// Tailscale on both, signed in to one account, it also has the Macs that
// share their screen anywhere else: every ten seconds, while a list shows,
// this asks Tailscale which Macs are online (`tailscale status --json`) and
// each of them whether it runs External Display (WhoProbe). Without Tailscale
// on this PC it does nothing.
// =============================================================================

#include <winsock2.h>   // before anything that includes windows.h

#include "App/StatusText.h"

#include <atomic>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

class TailnetFinder {
public:
    TailnetFinder();
    ~TailnetFinder();
    TailnetFinder(const TailnetFinder&) = delete;
    TailnetFinder& operator=(const TailnetFinder&) = delete;

    /// The Macs there that share their screen now (elsewhere = true). Any thread.
    std::vector<FoundMac> found() const;
    /// Tailscale on this PC: not installed, off, signed out or on (the search
    /// screen's help for a Mac on another network). Any thread.
    NetworkFacts::Tailscale state() const { return static_cast<NetworkFacts::Tailscale>(state_.load()); }

private:
    void run(std::wstring program);

    std::thread thread_;
    std::atomic<bool> stop_{ false };
    std::atomic<int> state_{ static_cast<int>(NetworkFacts::Tailscale::Unknown) };
    mutable std::mutex mutex_;
    std::vector<FoundMac> found_;
};

/// tailscale.exe, where its installer puts it ("" when it is not installed)
std::wstring TailscaleProgram();
