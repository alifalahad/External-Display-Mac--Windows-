// =============================================================================
// PairingRecord.cpp — The text inside pairing.dat
// =============================================================================

#include "Security/PairingRecord.h"
#include "Network/HandshakeExtension.h"

#include <sstream>

namespace {

int HexValue(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

} // namespace

std::string FormatPairingRecord(const PairingRecord& record) {
    static const char digits[] = "0123456789abcdef";
    std::string key;
    for (uint8_t b : record.key) {
        key += digits[b >> 4];
        key += digits[b & 0x0F];
    }
    std::string text = "SERVER=" + exdp::SanitizeName(record.macName) + "\n";
    if (!record.macId.empty()) text += "MAC_ID=" + record.macId + "\n";
    text += "KEY=" + key + "\n";
    return text;
}

bool ParsePairingRecord(const std::string& text, PairingRecord& out) {
    PairingRecord record;
    std::string keyHex;
    std::istringstream lines(text);
    std::string line;
    while (std::getline(lines, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.rfind("SERVER=", 0) == 0) {
            record.macName = line.substr(7);
        } else if (line.rfind("MAC_ID=", 0) == 0) {
            exdp::MacId id;
            if (exdp::MacIdFromHex(line.substr(7), id)) record.macId = exdp::MacIdToHex(id);
        } else if (line.rfind("KEY=", 0) == 0) {
            keyHex = line.substr(4);
        }
    }
    if (keyHex.size() != 64) return false;
    for (size_t i = 0; i < 64; i += 2) {
        const int high = HexValue(keyHex[i]), low = HexValue(keyHex[i + 1]);
        if (high < 0 || low < 0) return false;
        record.key.push_back(static_cast<uint8_t>(high * 16 + low));
    }
    out = std::move(record);
    return true;
}
