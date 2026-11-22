// =============================================================================
// PairingStore.cpp — Every Mac this PC has paired with
// =============================================================================

#include "Security/PairingStore.h"
#include "Security/PairingRecord.h"
#include "Network/HandshakeExtension.h"

#include <algorithm>
#include <cstdlib>
#include <sstream>

namespace {

const char* kHeader = "EXDP-PAIRINGS";
constexpr size_t kMaxAddresses = 4;   // D7: a Mac's remembered addresses

/// "192.168.1.20" (D7: a remembered address; anything else is not kept)
bool IsIPv4Text(const std::string& text) {
    int parts = 0, digits = 0, value = 0;
    for (char c : text) {
        if (c == '.') {
            if (digits == 0 || ++parts > 3) return false;
            digits = value = 0;
        } else if (c >= '0' && c <= '9') {
            value = value * 10 + (c - '0');
            if (++digits > 3 || value > 255) return false;
        } else {
            return false;
        }
    }
    return parts == 3 && digits > 0;
}

/// A value stays on its line
std::string OneLine(const std::string& value) {
    std::string out;
    for (char c : value) {
        if (static_cast<unsigned char>(c) >= 0x20 && c != 0x7F) out += c;
    }
    return out;
}

int HexValue(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

bool KeyFromHex(const std::string& hex, std::vector<uint8_t>& out) {
    if (hex.size() != 64) return false;
    std::vector<uint8_t> key;
    for (size_t i = 0; i < 64; i += 2) {
        const int high = HexValue(hex[i]), low = HexValue(hex[i + 1]);
        if (high < 0 || low < 0) return false;
        key.push_back(static_cast<uint8_t>(high * 16 + low));
    }
    out = key;
    return true;
}

std::string KeyToHex(const std::vector<uint8_t>& key) {
    static const char digits[] = "0123456789abcdef";
    std::string hex;
    for (uint8_t b : key) {
        hex += digits[b >> 4];
        hex += digits[b & 0x0F];
    }
    return hex;
}

/// A device ID as HELLO carries it: 1–63 printable characters
bool ValidDeviceId(const std::string& id) {
    if (id.empty() || id.size() > 63) return false;
    for (char c : id) {
        if (static_cast<unsigned char>(c) < 0x21 || static_cast<unsigned char>(c) > 0x7E) return false;
    }
    return true;
}

/// "" stays "", otherwise exactly 32 hex digits (kept in lower case)
bool NormalizeMacId(const std::string& text, std::string& out) {
    if (text.empty()) {
        out.clear();
        return true;
    }
    exdp::MacId id;
    if (!exdp::MacIdFromHex(text, id)) return false;
    out = exdp::MacIdToHex(id);
    return true;
}

} // namespace

PairingStore::Load PairingStore::parse(const std::string& text) {
    macs_.clear();
    readOnly_ = false;
    std::istringstream lines(text);
    std::string line;

    // "EXDP-PAIRINGS <version>" first
    bool header = false;
    while (std::getline(lines, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty()) continue;
        if (line.rfind(kHeader, 0) == 0 && line.size() > 14 && line[13] == ' ') {
            const int version = std::atoi(line.c_str() + 14);
            if (version > kVersion) {
                readOnly_ = true;   // a newer receiver's file: neither read nor overwritten
                return Load::NewerVersion;
            }
            header = version >= 1;
        }
        break;
    }
    if (!header) return Load::Damaged;

    bool damaged = false;
    bool inRecord = false;
    PairedMac current;
    std::string keyHex, idText;
    auto finish = [&]() {
        if (!inRecord) return;
        inRecord = false;
        std::string macId;
        PairedMac mac = current;
        const bool valid = NormalizeMacId(idText, macId) && KeyFromHex(keyHex, mac.key) && ValidDeviceId(mac.deviceId);
        if (!valid || find(macId) || macs_.size() >= kMaxMacs) {   // damaged, a second record for one Mac, too many
            damaged = true;
            return;
        }
        mac.macId = macId;
        mac.name = exdp::SanitizeName(mac.name);
        macs_.push_back(mac);
    };
    while (std::getline(lines, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line == "[mac]") {
            finish();
            inRecord = true;
            current = PairedMac{};
            keyHex.clear();
            idText.clear();
            continue;
        }
        if (!inRecord || line.empty()) continue;
        const size_t equals = line.find('=');
        if (equals == std::string::npos) {
            damaged = true;
            continue;
        }
        const std::string name = line.substr(0, equals), value = line.substr(equals + 1);
        if (name == "id") idText = value;
        else if (name == "name") current.name = value;
        else if (name == "device") current.deviceId = value;
        else if (name == "key") keyHex = value;
        else if (name == "paired") current.pairedAt = std::atoll(value.c_str());
        else if (name == "used") current.lastUsed = std::atoll(value.c_str());
        else if (name == "service") current.serviceName = value;
        else if (name == "addresses") {   // D7: "192.168.1.20,10.0.0.5"; anything else is dropped
            size_t start = 0;
            while (start <= value.size()) {
                const size_t comma = value.find(',', start);
                const std::string address = value.substr(start, comma == std::string::npos ? std::string::npos
                                                                                            : comma - start);
                if (IsIPv4Text(address) && current.addresses.size() < kMaxAddresses &&
                    std::find(current.addresses.begin(), current.addresses.end(), address) == current.addresses.end()) {
                    current.addresses.push_back(address);
                }
                if (comma == std::string::npos) break;
                start = comma + 1;
            }
        } else if (name == "port") {
            const long port = std::atol(value.c_str());
            current.port = port > 0 && port <= 65535 ? static_cast<uint16_t>(port) : 0;
        }
        // other names: a later version's fields, skipped
    }
    finish();
    return damaged ? Load::Damaged : Load::Ok;
}

std::string PairingStore::format() const {
    std::string text = std::string(kHeader) + " " + std::to_string(kVersion) + "\n";
    for (const PairedMac& mac : macs_) {
        text += "\n[mac]\n";
        text += "id=" + mac.macId + "\n";
        text += "name=" + OneLine(mac.name) + "\n";
        text += "device=" + OneLine(mac.deviceId) + "\n";
        text += "key=" + KeyToHex(mac.key) + "\n";
        text += "paired=" + std::to_string(mac.pairedAt) + "\n";
        text += "used=" + std::to_string(mac.lastUsed) + "\n";
        if (!mac.serviceName.empty()) text += "service=" + OneLine(mac.serviceName) + "\n";
        if (!mac.addresses.empty()) {   // D7
            std::string list;
            for (const std::string& address : mac.addresses) list += (list.empty() ? "" : ",") + address;
            text += "addresses=" + list + "\n";
        }
        if (mac.port != 0) text += "port=" + std::to_string(mac.port) + "\n";
    }
    return text;
}

bool PairingStore::migrate(const std::string& oldPairingText, const std::string& deviceId,
                           const std::string& serviceHint, int64_t now) {
    PairingRecord old;
    if (!ParsePairingRecord(oldPairingText, old) || old.key.size() != 32) return false;
    std::string device = deviceId;
    while (!device.empty() && (device.back() == '\r' || device.back() == '\n' || device.back() == ' ')) device.pop_back();
    if (!ValidDeviceId(device)) return false;   // without it the Mac would not know this PC
    PairedMac mac;
    mac.macId = old.macId;                       // D2 stored it; 0.1.0 did not
    mac.name = exdp::SanitizeName(old.macName);
    mac.deviceId = device;
    mac.key = old.key;
    mac.pairedAt = now;
    mac.serviceName = old.macId.empty() ? serviceHint : std::string();
    save(mac);
    return true;
}

const PairedMac* PairingStore::find(const std::string& macId) const {
    for (const PairedMac& mac : macs_) {
        if (mac.macId == macId) return &mac;
    }
    return nullptr;
}

PairedMac* PairingStore::findMutable(const std::string& macId) {
    for (PairedMac& mac : macs_) {
        if (mac.macId == macId) return &mac;
    }
    return nullptr;
}

const PairedMac* PairingStore::forList(const std::string& macId, const std::string& serviceName) const {
    if (!macId.empty()) {
        if (const PairedMac* mac = find(macId)) return mac;
    }
    const PairedMac* withoutId = find("");
    if (withoutId && !serviceName.empty() && withoutId->serviceName == serviceName) return withoutId;
    return nullptr;
}

std::string PairingStore::deviceIdFor(const std::string& macId, const std::string& serviceName,
                                      const std::string& mainDeviceId) const {
    const PairedMac* mac = forList(macId, serviceName);
    return mac ? mac->deviceId : mainDeviceId;
}

void PairingStore::save(const PairedMac& mac) {
    if (PairedMac* existing = findMutable(mac.macId)) {
        *existing = mac;
    } else if (macs_.size() < kMaxMacs) {
        macs_.push_back(mac);
    }
}

bool PairingStore::forget(const std::string& macId) {
    for (size_t i = 0; i < macs_.size(); i++) {
        if (macs_[i].macId == macId) {
            macs_.erase(macs_.begin() + static_cast<std::ptrdiff_t>(i));
            return true;
        }
    }
    return false;
}

void PairingStore::attach(const std::string& macId) {
    if (macId.empty()) return;
    PairedMac* withoutId = findMutable("");
    if (!withoutId) return;
    PairedMac attached = *withoutId;
    attached.macId = macId;
    forget("");
    forget(macId);
    macs_.push_back(attached);
}

void PairingStore::rememberAddress(const std::string& macId, const std::string& address, uint16_t port) {
    PairedMac* mac = findMutable(macId);
    if (!mac || !IsIPv4Text(address)) return;
    mac->addresses.erase(std::remove(mac->addresses.begin(), mac->addresses.end(), address), mac->addresses.end());
    mac->addresses.insert(mac->addresses.begin(), address);
    if (mac->addresses.size() > kMaxAddresses) mac->addresses.resize(kMaxAddresses);
    mac->port = port;
}

void PairingStore::touch(const std::string& macId, int64_t now, const std::string& name, const std::string& serviceName) {
    PairedMac* mac = findMutable(macId);
    if (!mac) return;
    mac->lastUsed = now;
    const std::string clean = exdp::SanitizeName(name);
    if (!clean.empty()) mac->name = clean;
    if (!serviceName.empty()) mac->serviceName = serviceName;
}
