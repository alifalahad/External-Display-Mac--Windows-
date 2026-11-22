// =============================================================================
// MacChooser.cpp — Order, highlight and automatic choice of the Mac list
// =============================================================================

#include "App/MacChooser.h"

#include <algorithm>
#include <cctype>
#include <map>

namespace {

std::string Lower(std::string text) {
    for (char& c : text) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return text;
}

/// Rows whose names look the same get a tag: the start of their IDs when
/// those differ, else their addresses (a 0.1.0 Mac, or two claiming one ID)
void Label(std::vector<MacListRow>& rows) {
    std::map<std::string, std::vector<size_t>> byName;
    for (size_t i = 0; i < rows.size(); i++) byName[Lower(MacDisplayName(rows[i].mac))].push_back(i);
    for (const auto& [name, group] : byName) {
        bool idsTell = group.size() > 1;
        std::map<std::string, int> prefixes;
        for (size_t i : group) {
            const std::string& id = rows[i].mac.id;
            if (id.empty() || ++prefixes[id.substr(0, 4)] > 1) idsTell = false;
        }
        for (size_t i : group) {
            MacListRow& row = rows[i];
            row.label = MacDisplayName(row.mac);
            if (group.size() > 1) row.label += "  ·  " + (idsTell ? row.mac.id.substr(0, 4) : row.mac.address);
        }
    }
}

/// D8: Macs that answer on this network first, then the ones known only by
/// their last addresses, then those that did not answer there in this run
int Group(const MacListRow& row) {
    return !row.mac.remembered ? 0 : row.unanswered ? 2 : 1;
}

} // namespace

MacChooser::MacChooser(LastUsedMac lastUsed, bool automatic, std::vector<std::string> unanswered)
    : lastUsed_(std::move(lastUsed)), automatic_(automatic), unanswered_(std::move(unanswered)) {}

bool MacChooser::isUnanswered(const FoundMac& mac) const {
    const std::string& key = mac.id.empty() ? mac.name : mac.id;
    return !key.empty() && std::find(unanswered_.begin(), unanswered_.end(), key) != unanswered_.end();
}

bool MacChooser::isLastUsed(const FoundMac& mac) const {
    if (!lastUsed_.id.empty() && !mac.id.empty()) return mac.id == lastUsed_.id;   // renamed or not
    return !lastUsed_.serviceName.empty() && mac.name == lastUsed_.serviceName;
}

void MacChooser::update(const std::vector<FoundMac>& found, double nowS) {
    std::vector<MacListRow> rows;
    rows.reserve(found.size());
    for (const FoundMac& mac : found) rows.push_back({ mac, isLastUsed(mac), {}, mac.remembered && isUnanswered(mac) });
    Label(rows);
    std::sort(rows.begin(), rows.end(), [](const MacListRow& a, const MacListRow& b) {
        if (Group(a) != Group(b)) return Group(a) < Group(b);   // D8
        if (a.lastUsed != b.lastUsed) return a.lastUsed;
        if (a.mac.paired != b.mac.paired) return a.mac.paired;   // D3: paired Macs first
        const std::string la = Lower(a.label), lb = Lower(b.label);
        if (la != lb) return la < lb;
        if (a.mac.name != b.mac.name) return a.mac.name < b.mac.name;
        return a.mac.address < b.mac.address;
    });
    rows_ = std::move(rows);
    // Two answers claiming the last-used Mac's ID: one is a pretender. Show
    // both, choose neither by itself.
    const bool lastUsedUnclear = rows_.size() > 1 && rows_[0].lastUsed && rows_[1].lastUsed &&
                                 Group(rows_[0]) == Group(rows_[1]);

    settling_ = false;
    if (rows_.empty()) {
        firstSeenS_ = -1;
        answeringSinceS_ = -1;
        countdownFromS_ = -1;
        firstVisible_ = 0;
        return;
    }
    if (firstSeenS_ < 0) firstSeenS_ = nowS;
    if (Group(rows_[0]) == 0) {
        if (answeringSinceS_ < 0) answeringSinceS_ = nowS;
    } else {
        answeringSinceS_ = -1;
    }

    // The highlight: the first row until the user touches the list, then the
    // same Mac; if that Mac left, the one that took its place
    int row = 0;
    if (touched_) {
        row = indexOfService(highlightName_);
        if (row < 0 && !highlightId_.empty()) row = indexOfId(highlightId_);   // renamed
        if (row < 0) row = highlight_;
    }
    moveHighlight(row);

    if (chosen_ || !automatic()) {
        countdownFromS_ = -1;
        return;
    }
    // D8: the candidates are the Macs that answer here (row 0 is the best of
    // them); with none, the remembered ones not tried yet; when every one was
    // tried, the user chooses
    const int group = Group(rows_[0]);
    const size_t candidates = static_cast<size_t>(std::count_if(rows_.begin(), rows_.end(),
                                                                [group](const MacListRow& r) { return Group(r) == group; }));
    const bool pairedListed = std::any_of(rows_.begin(), rows_.end(), [](const MacListRow& r) { return r.mac.paired; });
    const bool lastUsedWaits = std::any_of(rows_.begin(), rows_.end(), [](const MacListRow& r) {
        return r.lastUsed && Group(r) != 2;   // listed, and it may still answer
    });
    const MacListRow& best = rows_[0];
    enum class Rule { Wait, Settle, Countdown } rule = Rule::Wait;
    if (group == 2) {
        rule = Rule::Wait;
    } else if (candidates == 1) {
        if (!best.mac.paired && pairedListed) rule = Rule::Wait;            // D3: never a new Mac then
        else if (best.lastUsed || !lastUsedWaits) rule = Rule::Settle;      // D1
        else rule = Rule::Countdown;                                        // D8: the Mac used last may still answer
    } else if (best.lastUsed && best.mac.paired && !lastUsedUnclear) {      // D3: only a paired one
        rule = Rule::Countdown;
    }
    const std::string bestKey = best.mac.id.empty() ? best.mac.name : best.mac.id;
    if (rule != Rule::Countdown || bestKey != countdownFor_) countdownFromS_ = -1;   // another Mac: its own countdown
    switch (rule) {
        case Rule::Settle: {
            const double since = group == 0 ? answeringSinceS_ : firstSeenS_;
            if (nowS - since >= kSettleSeconds) {
                choose(0);
            } else {
                settling_ = true;
            }
            break;
        }
        case Rule::Countdown:
            if (countdownFromS_ < 0) {
                countdownFromS_ = nowS;
                countdownFor_ = bestKey;
            }
            if (nowS - countdownFromS_ >= kCountdownSeconds) choose(0);
            break;
        case Rule::Wait:
            break;   // several, none used before (or every one tried): the user chooses
    }
}

void MacChooser::touch() {
    touched_ = true;
    countdownFromS_ = -1;
    settling_ = false;
}

void MacChooser::key(Key k) {
    touch();
    if (rows_.empty()) return;
    int row = highlight_;
    switch (k) {
        case Key::Up:       row -= 1; break;
        case Key::Down:     row += 1; break;
        case Key::PageUp:   row -= kVisibleRows; break;
        case Key::PageDown: row += kVisibleRows; break;
        case Key::Home:     row = 0; break;
        case Key::End:      row = static_cast<int>(rows_.size()) - 1; break;
        case Key::Enter:    choose(highlight_); return;
        case Key::Delete:   // D3: forget it, if this PC holds its key (the app asks first)
            if (rows_[static_cast<size_t>(highlight_)].mac.paired) {
                forget_ = rows_[static_cast<size_t>(highlight_)].mac;
                forgetRequested_ = true;
            }
            return;
        case Key::Other:    return;   // "press any key to choose"
    }
    moveHighlight(row);
}

void MacChooser::digit(int number) {
    touch();
    if (number >= 1 && number <= 9 && number <= static_cast<int>(rows_.size())) {
        moveHighlight(number - 1);
        choose(number - 1);
    }
}

void MacChooser::click(int row) {
    if (row < 0 || row >= static_cast<int>(rows_.size())) return;
    touch();
    moveHighlight(row);
    choose(row);
}

void MacChooser::pointAt(int row) {
    if (row < 0 || row >= static_cast<int>(rows_.size()) || countdownFromS_ >= 0 || settling_) return;
    if (touched_ && row == highlight_) return;
    touched_ = true;
    moveHighlight(row);
}

bool MacChooser::takeForgetRequest(FoundMac& mac) {
    if (!forgetRequested_) return false;
    forgetRequested_ = false;
    mac = forget_;
    return true;
}

bool MacChooser::takeChoice(FoundMac& mac) {
    if (!chosen_ || taken_) return false;
    taken_ = true;
    mac = choice_;
    return true;
}

double MacChooser::countdownLeft(double nowS) const {
    if (countdownFromS_ < 0 || chosen_) return 0;
    return (std::max)(0.0, kCountdownSeconds - (nowS - countdownFromS_));
}

void MacChooser::moveHighlight(int row) {
    const int count = static_cast<int>(rows_.size());
    if (count == 0) return;
    row = (std::min)((std::max)(row, 0), count - 1);
    highlight_ = row;
    highlightName_ = rows_[static_cast<size_t>(row)].mac.name;
    highlightId_ = rows_[static_cast<size_t>(row)].mac.id;
    if (row < firstVisible_) firstVisible_ = row;
    if (row >= firstVisible_ + kVisibleRows) firstVisible_ = row - kVisibleRows + 1;
    firstVisible_ = (std::min)(firstVisible_, (std::max)(0, count - kVisibleRows));
}

void MacChooser::choose(int row) {
    if (chosen_ || row < 0 || row >= static_cast<int>(rows_.size())) return;
    chosen_ = true;
    choice_ = rows_[static_cast<size_t>(row)].mac;
    choiceLabel_ = rows_[static_cast<size_t>(row)].label;
    countdownFromS_ = -1;
    settling_ = false;
}

int MacChooser::indexOfService(const std::string& name) const {
    for (size_t i = 0; i < rows_.size(); i++) {
        if (rows_[i].mac.name == name) return static_cast<int>(i);
    }
    return -1;
}

int MacChooser::indexOfId(const std::string& id) const {
    for (size_t i = 0; i < rows_.size(); i++) {
        if (rows_[i].mac.id == id) return static_cast<int>(i);
    }
    return -1;
}
