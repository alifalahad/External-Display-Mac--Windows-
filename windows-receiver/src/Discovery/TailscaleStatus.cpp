// =============================================================================
// TailscaleStatus.cpp — Reading `tailscale status --json`
// =============================================================================
// A small JSON reader: whole documents only, strings decoded, numbers kept as
// text, at most 64 levels deep. What is not JSON gives no Macs.
// =============================================================================

#include "Discovery/TailscaleStatus.h"
#include "App/MacAddress.h"

#include <cctype>
#include <cstdint>
#include <utility>

namespace {

struct Json {
    enum class Kind { Null, False, True, Number, String, Array, Object } kind = Kind::Null;
    std::string text;                                   // String, Number
    std::vector<Json> items;                            // Array
    std::vector<std::pair<std::string, Json>> members;  // Object

    const Json* get(const char* key) const {
        for (const auto& member : members) if (member.first == key) return &member.second;
        return nullptr;
    }
};

class Reader {
public:
    explicit Reader(const std::string& text) : s_(text) {}

    bool document(Json& out) {
        if (!value(out, 0)) return false;
        spaces();
        return at_ == s_.size();
    }

private:
    static constexpr int kDepth = 64;

    void spaces() {
        while (at_ < s_.size() && (s_[at_] == ' ' || s_[at_] == '\t' || s_[at_] == '\r' || s_[at_] == '\n')) at_++;
    }
    bool take(char c) {
        spaces();
        if (at_ >= s_.size() || s_[at_] != c) return false;
        at_++;
        return true;
    }
    bool word(const char* w) {
        const std::string expected = w;
        if (s_.compare(at_, expected.size(), expected) != 0) return false;
        at_ += expected.size();
        return true;
    }

    bool value(Json& out, int depth) {
        if (depth > kDepth) return false;
        spaces();
        if (at_ >= s_.size()) return false;
        switch (s_[at_]) {
            case '{': return object(out, depth);
            case '[': return array(out, depth);
            case '"': out.kind = Json::Kind::String; return string(out.text);
            case 't': out.kind = Json::Kind::True; return word("true");
            case 'f': out.kind = Json::Kind::False; return word("false");
            case 'n': out.kind = Json::Kind::Null; return word("null");
            default: break;
        }
        out.kind = Json::Kind::Number;
        const size_t start = at_;
        while (at_ < s_.size() && (std::isdigit(static_cast<unsigned char>(s_[at_])) || s_[at_] == '-' || s_[at_] == '+' ||
                                   s_[at_] == '.' || s_[at_] == 'e' || s_[at_] == 'E')) at_++;
        out.text = s_.substr(start, at_ - start);
        return at_ > start;
    }

    bool object(Json& out, int depth) {
        out.kind = Json::Kind::Object;
        at_++;   // {
        if (take('}')) return true;
        for (;;) {
            std::pair<std::string, Json> member;
            spaces();
            if (at_ >= s_.size() || s_[at_] != '"' || !string(member.first) || !take(':') ||
                !value(member.second, depth + 1)) return false;
            out.members.push_back(std::move(member));
            if (take('}')) return true;
            if (!take(',')) return false;
        }
    }

    bool array(Json& out, int depth) {
        out.kind = Json::Kind::Array;
        at_++;   // [
        if (take(']')) return true;
        for (;;) {
            Json item;
            if (!value(item, depth + 1)) return false;
            out.items.push_back(std::move(item));
            if (take(']')) return true;
            if (!take(',')) return false;
        }
    }

    bool hex4(uint32_t& out) {
        if (at_ + 4 > s_.size()) return false;
        out = 0;
        for (int i = 0; i < 4; i++) {
            const char c = s_[at_++];
            const int digit = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10
                            : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
            if (digit < 0) return false;
            out = out << 4 | static_cast<uint32_t>(digit);
        }
        return true;
    }

    static void utf8(std::string& out, uint32_t c) {
        if (c < 0x80) {
            out += static_cast<char>(c);
        } else if (c < 0x800) {
            out += static_cast<char>(0xC0 | c >> 6);
            out += static_cast<char>(0x80 | (c & 0x3F));
        } else if (c < 0x10000) {
            out += static_cast<char>(0xE0 | c >> 12);
            out += static_cast<char>(0x80 | (c >> 6 & 0x3F));
            out += static_cast<char>(0x80 | (c & 0x3F));
        } else {
            out += static_cast<char>(0xF0 | c >> 18);
            out += static_cast<char>(0x80 | (c >> 12 & 0x3F));
            out += static_cast<char>(0x80 | (c >> 6 & 0x3F));
            out += static_cast<char>(0x80 | (c & 0x3F));
        }
    }

    bool string(std::string& out) {
        at_++;   // "
        while (at_ < s_.size()) {
            const char c = s_[at_++];
            if (c == '"') return true;
            if (c != '\\') {
                out += c;
                continue;
            }
            if (at_ >= s_.size()) return false;
            const char e = s_[at_++];
            switch (e) {
                case '"': case '\\': case '/': out += e; break;
                case 'b': out += '\b'; break;
                case 'f': out += '\f'; break;
                case 'n': out += '\n'; break;
                case 'r': out += '\r'; break;
                case 't': out += '\t'; break;
                case 'u': {
                    uint32_t unit = 0, low = 0;
                    if (!hex4(unit)) return false;
                    if (unit >= 0xD800 && unit < 0xDC00) {   // two halves of one character
                        if (!word("\\u") || !hex4(low) || low < 0xDC00 || low > 0xDFFF) return false;
                        unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
                    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
                        return false;
                    }
                    utf8(out, unit);
                    break;
                }
                default: return false;
            }
        }
        return false;
    }

    const std::string& s_;
    size_t at_ = 0;
};

bool IsTailnet(const std::string& address) {
    uint32_t ip = 0;
    return ParseIPv4(address, ip) && (ip & 0xFFC00000u) == 0x64400000u;   // 100.64.0.0/10
}

} // namespace

TailscaleBackend ParseTailscaleBackend(const std::string& json) {
    Json status;
    if (!Reader(json).document(status)) return TailscaleBackend::Unknown;
    const Json* state = status.get("BackendState");
    if (!state || state->kind != Json::Kind::String) return TailscaleBackend::Unknown;
    if (state->text == "Running") return TailscaleBackend::Running;
    if (state->text == "NeedsLogin" || state->text == "NeedsMachineAuth") return TailscaleBackend::NeedsLogin;
    if (state->text == "Stopped") return TailscaleBackend::Stopped;
    return TailscaleBackend::Unknown;
}

std::vector<TailscaleMac> ParseTailscaleStatus(const std::string& json) {
    std::vector<TailscaleMac> macs;
    Json status;
    if (!Reader(json).document(status)) return macs;
    const Json* peers = status.get("Peer");
    if (!peers || peers->kind != Json::Kind::Object) return macs;
    for (const auto& member : peers->members) {
        const Json& peer = member.second;
        const Json* os = peer.get("OS");
        const Json* online = peer.get("Online");
        const Json* addresses = peer.get("TailscaleIPs");
        if (!os || os->text != "macOS" || !online || online->kind != Json::Kind::True || !addresses) continue;
        TailscaleMac mac;
        if (const Json* name = peer.get("HostName")) mac.machine = name->text;
        for (const Json& address : addresses->items) {
            if (address.kind == Json::Kind::String && IsTailnet(address.text)) {
                mac.address = address.text;
                break;
            }
        }
        if (!mac.address.empty()) macs.push_back(mac);
    }
    return macs;
}
