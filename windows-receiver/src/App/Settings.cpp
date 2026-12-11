// =============================================================================
// Settings.cpp — receiver-settings.txt
// =============================================================================

#include "App/Settings.h"
#include "Network/HandshakeExtension.h"

#include <fstream>
#include <sstream>

namespace {

/// A value stays on its line: no line breaks or other control characters
std::string OneLine(const std::string& value) {
    std::string out;
    for (char c : value) {
        if (static_cast<unsigned char>(c) >= 0x20 && c != 0x7F) out += c;
    }
    return out;
}

} // namespace

ReceiverSettings ParseSettings(const std::string& text) {
    ReceiverSettings settings;
    std::istringstream lines(text);
    std::string line;
    while (std::getline(lines, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.rfind("last_mac=", 0) == 0) {
            settings.lastMacName = line.substr(9);
        } else if (line.rfind("last_mac_id=", 0) == 0) {
            exdp::MacId id;
            if (exdp::MacIdFromHex(line.substr(12), id)) settings.lastMacId = exdp::MacIdToHex(id);
        } else if (line.rfind("pc_name=", 0) == 0) {
            settings.pcName = exdp::SanitizeName(line.substr(8));
        } else if (line.rfind("second_screen=", 0) == 0) {
            settings.secondScreen = line.substr(14) == "1";
        } else if (!line.empty()) {
            settings.otherLines.push_back(line);
        }
    }
    return settings;
}

std::string FormatSettings(const ReceiverSettings& settings) {
    std::string text;
    if (!settings.lastMacName.empty()) text += "last_mac=" + OneLine(settings.lastMacName) + "\n";
    if (!settings.lastMacId.empty()) text += "last_mac_id=" + OneLine(settings.lastMacId) + "\n";
    if (!settings.pcName.empty()) text += "pc_name=" + OneLine(settings.pcName) + "\n";
    if (settings.secondScreen) text += "second_screen=1\n";
    for (const std::string& line : settings.otherLines) text += OneLine(line) + "\n";
    return text;
}

ReceiverSettings LoadSettings(const std::string& path) {
    std::ifstream file(path, std::ios::binary);
    if (!file) return {};
    std::stringstream text;
    text << file.rdbuf();
    return ParseSettings(text.str());
}

bool SaveSettings(const std::string& path, const ReceiverSettings& settings) {
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    file << FormatSettings(settings);
    return static_cast<bool>(file);
}
