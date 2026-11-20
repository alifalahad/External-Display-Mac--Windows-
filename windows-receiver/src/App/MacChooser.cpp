// =============================================================================
// MacChooser.cpp — Order, highlight and automatic choice of the Mac list
// =============================================================================

#include "App/MacChooser.h"

#include <algorithm>
#include <cctype>

namespace {

std::string SortKey(const std::string& serviceName) {
    std::string key = FriendlyMacName(serviceName);
    for (char& c : key) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return key;
}

} // namespace

MacChooser::MacChooser(std::string lastUsedName, bool automatic)
    : lastUsed_(std::move(lastUsedName)), automatic_(automatic) {}

void MacChooser::update(const std::vector<FoundMac>& found, double nowS) {
    std::vector<MacListRow> rows;
    rows.reserve(found.size());
    for (const FoundMac& mac : found) rows.push_back({ mac, !lastUsed_.empty() && mac.name == lastUsed_ });
    std::sort(rows.begin(), rows.end(), [](const MacListRow& a, const MacListRow& b) {
        if (a.lastUsed != b.lastUsed) return a.lastUsed;
        const std::string ka = SortKey(a.mac.name), kb = SortKey(b.mac.name);
        if (ka != kb) return ka < kb;
        if (a.mac.name != b.mac.name) return a.mac.name < b.mac.name;
        return a.mac.address < b.mac.address;
    });
    rows_ = std::move(rows);

    settling_ = false;
    if (rows_.empty()) {
        firstSeenS_ = -1;
        countdownFromS_ = -1;
        firstVisible_ = 0;
        return;
    }
    if (firstSeenS_ < 0) firstSeenS_ = nowS;

    // The highlight: the first row until the user touches the list, then the
    // same Mac; if that Mac left, the one that took its place
    int row = 0;
    if (touched_) {
        row = indexOf(highlightName_);
        if (row < 0) row = highlight_;
    }
    moveHighlight(row);

    if (chosen_ || !automatic()) {
        countdownFromS_ = -1;
        return;
    }
    if (rows_.size() == 1) {
        countdownFromS_ = -1;
        if (nowS - firstSeenS_ >= kSettleSeconds) {
            choose(0);
        } else {
            settling_ = true;
        }
    } else if (rows_[0].lastUsed) {
        if (countdownFromS_ < 0) countdownFromS_ = nowS;
        if (nowS - countdownFromS_ >= kCountdownSeconds) choose(0);
    } else {
        countdownFromS_ = -1;   // several, none used before: the user chooses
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
    if (row < firstVisible_) firstVisible_ = row;
    if (row >= firstVisible_ + kVisibleRows) firstVisible_ = row - kVisibleRows + 1;
    firstVisible_ = (std::min)(firstVisible_, (std::max)(0, count - kVisibleRows));
}

void MacChooser::choose(int row) {
    if (chosen_ || row < 0 || row >= static_cast<int>(rows_.size())) return;
    chosen_ = true;
    choice_ = rows_[static_cast<size_t>(row)].mac;
    countdownFromS_ = -1;
    settling_ = false;
}

int MacChooser::indexOf(const std::string& name) const {
    for (size_t i = 0; i < rows_.size(); i++) {
        if (rows_[i].mac.name == name) return static_cast<int>(i);
    }
    return -1;
}
