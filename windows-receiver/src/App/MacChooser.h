#pragma once
// =============================================================================
// MacChooser.h — The list of Macs on the PC (portable, unit-tested)
// =============================================================================
// DEVICES.md D1. The app passes in the Macs that answer and the user's keys
// and clicks. The chooser keeps the order and the highlight, and says which
// Mac to connect to:
//
//   order      the Mac used last first, then the paired ones (D3), then by
//              name (ignoring case)
//   identity   a Mac's ID (DEVICES.md D2), so a renamed Mac is still the one
//              used last; a 0.1.0 Mac by its service name
//   names      the name chosen on the Mac; two Macs with the same name get a
//              tag: the start of their IDs, or their addresses
//   highlight  on the first row until the user touches the list; after that
//              it stays on the same Mac while others come and go
//   automatic  at start, until any key or a click on a Mac:
//                one Mac                   connect after kSettleSeconds
//                                          (others may still answer)
//                several, the last used    count down kCountdownSeconds on
//                among them, paired        it, then connect (not when two
//                                          claim its ID: one is a pretender)
//              never to a new Mac while a paired one is listed (D3)
//                several, none used        wait for the user
//                before
//   manual     after F6, after a session ended, or once the user touched
//              the list: only Enter, a click or a number connects
//
// It chooses once: a new list is a new MacChooser, so a key pressed before
// it existed never chooses anything.
// =============================================================================

#include "App/StatusText.h"

#include <string>
#include <utility>
#include <vector>

/// The Mac used last (receiver-settings.txt)
struct LastUsedMac {
    std::string serviceName;   // what 0.1.0 remembered
    std::string id;            // from D2 on

    LastUsedMac() = default;
    /// Not explicit: a service name alone is what 0.1.0 remembered
    LastUsedMac(std::string service, std::string macId = {})
        : serviceName(std::move(service)), id(std::move(macId)) {}
};

class MacChooser {
public:
    static constexpr double kSettleSeconds = 1.0;     // one Mac: time for others to answer
    static constexpr double kCountdownSeconds = 3.0;  // the last-used Mac among several
    static constexpr int kVisibleRows = 9;            // more Macs scroll

    enum class Key { Up, Down, PageUp, PageDown, Home, End, Enter, Delete, Other };

    /// lastUsed: the Mac used last (empty if none).
    /// automatic: false after F6 or when a session ended.
    explicit MacChooser(LastUsedMac lastUsed = {}, bool automatic = true);

    /// The Macs that answer now (MacFinder::found()). nowS: any steady clock.
    void update(const std::vector<FoundMac>& found, double nowS);

    // The user: each of these ends the automatic choice
    void key(Key k);
    /// 1–9: the Mac with that number, at once
    void digit(int number);
    /// A click on a row (index in rows()): connect to it. -1, not on a Mac
    /// (e.g. the click that brings the window to the front): nothing.
    void click(int row);

    /// The mouse is over a row (-1: none): highlight it. Ignored while a
    /// countdown runs, so a mouse passing by does not stop it.
    void pointAt(int row);

    /// The Mac to connect to: true once
    bool takeChoice(FoundMac& mac);

    /// Delete on a paired Mac (D3): the app asks before forgetting it. True once.
    bool takeForgetRequest(FoundMac& mac);

    const std::vector<MacListRow>& rows() const { return rows_; }
    /// Index in rows(), -1 when the list is empty
    int highlighted() const { return rows_.empty() ? -1 : highlight_; }
    /// The first row shown (kVisibleRows are shown)
    int firstVisible() const { return firstVisible_; }
    bool automatic() const { return automatic_ && !touched_; }
    /// One Mac answered and the list waits a moment for others: show
    /// "looking" rather than a list that is gone a second later
    bool settling() const { return settling_; }
    /// Seconds until the first row is chosen by itself; 0: no countdown
    double countdownLeft(double nowS) const;

private:
    void touch();
    void moveHighlight(int row);   // and scroll to it
    void choose(int row);
    bool isLastUsed(const FoundMac& mac) const;
    int indexOfService(const std::string& name) const;
    int indexOfId(const std::string& id) const;

    LastUsedMac lastUsed_;
    bool automatic_;
    bool touched_ = false;
    std::vector<MacListRow> rows_;
    int highlight_ = 0;
    std::string highlightName_;    // its service name, and its ID: a renamed Mac
    std::string highlightId_;      // changes the first, not the second
    int firstVisible_ = 0;
    double firstSeenS_ = -1;       // when the list stopped being empty
    double countdownFromS_ = -1;   // -1: no countdown
    bool settling_ = false;
    bool chosen_ = false;          // decided: nothing changes it any more
    bool taken_ = false;
    FoundMac choice_;
    bool forgetRequested_ = false;
    FoundMac forget_;
};
