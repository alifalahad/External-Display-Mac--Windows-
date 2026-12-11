// =============================================================================
// HandshakeExtension.cpp — Records after HELLO and KEY_EXCHANGE, names
// =============================================================================

#include "Network/HandshakeExtension.h"

namespace exdp {
namespace {

void AppendRecord(std::vector<uint8_t>& out, uint8_t type, const uint8_t* value, size_t size) {
    out.push_back(type);
    out.push_back(static_cast<uint8_t>(size));
    out.insert(out.end(), value, value + size);
}

void AppendText(std::vector<uint8_t>& out, uint8_t type, const std::string& text, size_t maxBytes) {
    if (text.empty() || text.size() > maxBytes) return;   // callers keep to the limits
    AppendRecord(out, type, reinterpret_cast<const uint8_t*>(text.data()), text.size());
}

/// Calls visit(type, value, size) for every record. False when a record is
/// cut short, a type comes twice, or visit refuses one.
template <typename Visit>
bool ForEachRecord(const uint8_t* data, size_t length, Visit visit) {
    bool seen[256] = {};
    size_t pos = 0;
    while (pos < length) {
        if (length - pos < 2) return false;
        const uint8_t type = data[pos];
        const size_t size = data[pos + 1];
        pos += 2;
        if (length - pos < size || seen[type]) return false;
        seen[type] = true;
        if (!visit(type, data + pos, size)) return false;
        pos += size;
    }
    return true;
}

bool ReadText(const uint8_t* value, size_t size, size_t maxBytes, std::string& out) {
    if (size == 0 || size > maxBytes) return false;
    std::string text(reinterpret_cast<const char*>(value), size);
    if (!IsValidUtf8(text)) return false;
    out = std::move(text);
    return true;
}

/// One code point at text[pos]: its length in bytes, or 0 when invalid
size_t DecodeUtf8(const std::string& text, size_t pos, uint32_t& cp) {
    const uint8_t lead = static_cast<uint8_t>(text[pos]);
    if (lead < 0x80) {
        cp = lead;
        return 1;
    }
    size_t length;
    uint32_t smallest;
    if (lead >= 0xC2 && lead <= 0xDF) {
        length = 2; cp = lead & 0x1Fu; smallest = 0x80;
    } else if (lead >= 0xE0 && lead <= 0xEF) {
        length = 3; cp = lead & 0x0Fu; smallest = 0x800;
    } else if (lead >= 0xF0 && lead <= 0xF4) {
        length = 4; cp = lead & 0x07u; smallest = 0x10000;
    } else {
        return 0;   // a continuation byte, an overlong lead (C0, C1) or beyond U+10FFFF
    }
    if (text.size() - pos < length) return 0;
    for (size_t i = 1; i < length; i++) {
        const uint8_t next = static_cast<uint8_t>(text[pos + i]);
        if ((next & 0xC0) != 0x80) return 0;
        cp = (cp << 6) | (next & 0x3Fu);
    }
    if (cp < smallest || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) return 0;
    return length;
}

void AppendUtf8(std::string& out, uint32_t cp) {
    if (cp < 0x80) {
        out += static_cast<char>(cp);
    } else if (cp < 0x800) {
        out += static_cast<char>(0xC0 | (cp >> 6));
        out += static_cast<char>(0x80 | (cp & 0x3F));
    } else if (cp < 0x10000) {
        out += static_cast<char>(0xE0 | (cp >> 12));
        out += static_cast<char>(0x80 | ((cp >> 6) & 0x3F));
        out += static_cast<char>(0x80 | (cp & 0x3F));
    } else {
        out += static_cast<char>(0xF0 | (cp >> 18));
        out += static_cast<char>(0x80 | ((cp >> 12) & 0x3F));
        out += static_cast<char>(0x80 | ((cp >> 6) & 0x3F));
        out += static_cast<char>(0x80 | (cp & 0x3F));
    }
}

/// Never shown: control characters, writing-direction controls, invisible
/// characters that could make two names look the same, non-characters
bool Hidden(uint32_t cp) {
    return cp < 0x20 || (cp >= 0x7F && cp <= 0x9F) || cp == 0x061C || cp == 0x200B || cp == 0x200E ||
           cp == 0x200F || (cp >= 0x202A && cp <= 0x202E) || (cp >= 0x2066 && cp <= 0x2069) ||
           cp == 0xFEFF || cp == 0xFFFE || cp == 0xFFFF;
}

int HexValue(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

} // namespace

std::vector<uint8_t> EncodeHelloExtension(const HelloExtension& ext) {
    std::vector<uint8_t> out;
    AppendText(out, EXT_APP_VERSION, ext.appVersion, MAX_VERSION_BYTES);
    const uint8_t features[4] = {
        static_cast<uint8_t>(ext.features), static_cast<uint8_t>(ext.features >> 8),
        static_cast<uint8_t>(ext.features >> 16), static_cast<uint8_t>(ext.features >> 24) };
    AppendRecord(out, EXT_FEATURES, features, sizeof(features));
    if (ext.hasWantedMac) AppendRecord(out, EXT_WANTED_MAC, ext.wantedMac.data(), ext.wantedMac.size());
    if (ext.monitor != 0) AppendRecord(out, EXT_MONITOR, &ext.monitor, 1);   // S6
    return out;
}

bool ParseHelloExtension(const uint8_t* data, size_t length, HelloExtension& out) {
    HelloExtension ext;
    const bool ok = ForEachRecord(data, length, [&ext](uint8_t type, const uint8_t* value, size_t size) {
        switch (type) {
            case EXT_APP_VERSION:
                return ReadText(value, size, MAX_VERSION_BYTES, ext.appVersion);
            case EXT_FEATURES:
                if (size != 4) return false;
                ext.features = uint32_t(value[0]) | uint32_t(value[1]) << 8 | uint32_t(value[2]) << 16 |
                               uint32_t(value[3]) << 24;
                return true;
            case EXT_WANTED_MAC:
                if (size != MAC_ID_SIZE) return false;
                for (size_t i = 0; i < MAC_ID_SIZE; i++) ext.wantedMac[i] = value[i];
                ext.hasWantedMac = true;
                return true;
            case EXT_MONITOR:
                if (size != 1) return false;
                ext.monitor = value[0];
                return true;
            default:
                return true;   // a later version's record
        }
    });
    if (ok) out = ext;
    return ok;
}

std::vector<uint8_t> EncodeKeyExchangeExtension(const MacIdentity& mac) {
    std::vector<uint8_t> out;
    AppendText(out, EXT_APP_VERSION, mac.appVersion, MAX_VERSION_BYTES);
    if (mac.hasId) AppendRecord(out, EXT_MAC_ID, mac.id.data(), mac.id.size());
    AppendText(out, EXT_NAME, mac.name, MAX_NAME_BYTES);
    if (mac.features != 0) {   // S6
        const uint8_t features[4] = {
            static_cast<uint8_t>(mac.features), static_cast<uint8_t>(mac.features >> 8),
            static_cast<uint8_t>(mac.features >> 16), static_cast<uint8_t>(mac.features >> 24) };
        AppendRecord(out, EXT_MAC_FEATURES, features, sizeof(features));
    }
    return out;
}

bool ParseKeyExchangeExtension(const uint8_t* data, size_t length, MacIdentity& out) {
    MacIdentity mac;
    const bool ok = ForEachRecord(data, length, [&mac](uint8_t type, const uint8_t* value, size_t size) {
        switch (type) {
            case EXT_APP_VERSION:
                return ReadText(value, size, MAX_VERSION_BYTES, mac.appVersion);
            case EXT_MAC_ID:
                if (size != MAC_ID_SIZE) return false;
                for (size_t i = 0; i < MAC_ID_SIZE; i++) mac.id[i] = value[i];
                mac.hasId = true;
                return true;
            case EXT_NAME:
                return ReadText(value, size, MAX_NAME_BYTES, mac.name);
            case EXT_MAC_FEATURES:
                if (size != 4) return false;
                mac.features = uint32_t(value[0]) | uint32_t(value[1]) << 8 | uint32_t(value[2]) << 16 |
                               uint32_t(value[3]) << 24;
                return true;
            default:
                return true;
        }
    });
    if (ok) out = mac;
    return ok;
}

bool IsValidUtf8(const std::string& text) {
    for (size_t pos = 0; pos < text.size();) {
        uint32_t cp;
        const size_t length = DecodeUtf8(text, pos, cp);
        if (length == 0) return false;
        pos += length;
    }
    return true;
}

std::string SanitizeName(const std::string& text, size_t maxBytes) {
    std::string out;
    for (size_t pos = 0; pos < text.size();) {
        uint32_t cp;
        size_t length = DecodeUtf8(text, pos, cp);
        if (length == 0) {
            cp = 0xFFFD;   // one replacement character per bad byte
            length = 1;
        }
        pos += length;
        if (cp == 0x09 || cp == 0x0A || cp == 0x0D || cp == 0x2028 || cp == 0x2029) cp = ' ';
        if (Hidden(cp)) continue;
        if (cp == ' ' && (out.empty() || out.back() == ' ')) continue;   // none at the start, no runs
        std::string encoded;
        AppendUtf8(encoded, cp);
        if (out.size() + encoded.size() > maxBytes) break;
        out += encoded;
    }
    while (!out.empty() && out.back() == ' ') out.pop_back();
    return out;
}

std::string MacIdToHex(const MacId& id) {
    static const char digits[] = "0123456789abcdef";
    std::string hex;
    for (uint8_t b : id) {
        hex += digits[b >> 4];
        hex += digits[b & 0x0F];
    }
    return hex;
}

bool MacIdFromHex(const std::string& hex, MacId& out) {
    if (hex.size() != MAC_ID_SIZE * 2) return false;
    MacId id{};
    for (size_t i = 0; i < MAC_ID_SIZE; i++) {
        const int high = HexValue(hex[2 * i]), low = HexValue(hex[2 * i + 1]);
        if (high < 0 || low < 0) return false;
        id[i] = static_cast<uint8_t>(high * 16 + low);
    }
    out = id;
    return true;
}

} // namespace exdp
