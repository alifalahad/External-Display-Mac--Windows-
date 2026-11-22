// =============================================================================
// NetworkInfo.cpp — Adapters, names, network profile and firewall (Windows)
// =============================================================================

#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <netfw.h>
#include <netlistmgr.h>
#include <Windows.h>

#include "App/NetworkInfo.h"
#include "App/Log.h"

#include <algorithm>
#include <cwctype>

namespace {

std::string Narrow(const wchar_t* text) {
    if (!text || !*text) return {};
    const int size = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    if (size <= 1) return {};
    std::string out(static_cast<size_t>(size - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text, -1, &out[0], size, nullptr, nullptr);
    return out;
}

bool SamePath(const wchar_t* a, const wchar_t* b) {
    if (!a || !b) return false;
    for (; *a && *b; a++, b++) {
        if (std::towlower(*a) != std::towlower(*b)) return false;
    }
    return *a == *b;
}

/// Releases a COM pointer at the end of a scope
template <typename T> struct Com {
    T* p = nullptr;
    ~Com() { if (p) p->Release(); }
    T** put() { return &p; }
    T* operator->() const { return p; }
    explicit operator bool() const { return p != nullptr; }
};

/// Windows treats a connected network as Public (devices stay hidden)
void CheckProfile(NetworkFacts& facts) {
    Com<INetworkListManager> manager;
    if (FAILED(CoCreateInstance(__uuidof(NetworkListManager), nullptr, CLSCTX_ALL, __uuidof(INetworkListManager),
                                reinterpret_cast<void**>(manager.put()))) || !manager) {
        return;
    }
    Com<IEnumNetworks> networks;
    if (FAILED(manager->GetNetworks(NLM_ENUM_NETWORK_CONNECTED, networks.put())) || !networks) return;
    for (;;) {
        Com<INetwork> network;
        ULONG fetched = 0;
        if (networks->Next(1, network.put(), &fetched) != S_OK || !network) break;
        NLM_NETWORK_CATEGORY category = NLM_NETWORK_CATEGORY_PRIVATE;
        if (SUCCEEDED(network->GetCategory(&category)) && category == NLM_NETWORK_CATEGORY_PUBLIC) {
            facts.publicNetwork = true;
            BSTR name = nullptr;
            if (SUCCEEDED(network->GetName(&name)) && name) {
                facts.networkName = Narrow(name);
                SysFreeString(name);
            }
        }
    }
}

/// This .exe's inbound rules for the current profile(s): a block wins
void CheckFirewall(NetworkFacts& facts) {
    Com<INetFwPolicy2> policy;
    if (FAILED(CoCreateInstance(__uuidof(NetFwPolicy2), nullptr, CLSCTX_INPROC_SERVER, __uuidof(INetFwPolicy2),
                                reinterpret_cast<void**>(policy.put()))) || !policy) {
        return;
    }
    long profiles = 0;
    if (FAILED(policy->get_CurrentProfileTypes(&profiles)) || profiles == 0) return;
    bool enabled = false;
    for (long bit : { static_cast<long>(NET_FW_PROFILE2_DOMAIN), static_cast<long>(NET_FW_PROFILE2_PRIVATE),
                      static_cast<long>(NET_FW_PROFILE2_PUBLIC) }) {
        VARIANT_BOOL on = VARIANT_FALSE;
        if ((profiles & bit) && SUCCEEDED(policy->get_FirewallEnabled(static_cast<NET_FW_PROFILE_TYPE2>(bit), &on)) &&
            on == VARIANT_TRUE) {
            enabled = true;
        }
    }
    if (!enabled) {
        facts.firewall = NetworkFacts::Firewall::Allowed;   // off for this network
        return;
    }
    wchar_t exe[MAX_PATH] = {};
    GetModuleFileNameW(nullptr, exe, MAX_PATH);
    Com<INetFwRules> rules;
    if (FAILED(policy->get_Rules(rules.put())) || !rules) return;
    Com<IUnknown> enumUnknown;
    if (FAILED(rules->get__NewEnum(enumUnknown.put())) || !enumUnknown) return;
    Com<IEnumVARIANT> each;
    if (FAILED(enumUnknown->QueryInterface(__uuidof(IEnumVARIANT), reinterpret_cast<void**>(each.put()))) || !each) {
        return;
    }
    bool allowed = false, blocked = false;
    VARIANT item;
    VariantInit(&item);
    while (each->Next(1, &item, nullptr) == S_OK) {
        Com<INetFwRule> rule;
        if (item.vt == VT_DISPATCH && item.pdispVal &&
            SUCCEEDED(item.pdispVal->QueryInterface(__uuidof(INetFwRule), reinterpret_cast<void**>(rule.put()))) && rule) {
            BSTR app = nullptr;
            VARIANT_BOOL ruleOn = VARIANT_FALSE;
            NET_FW_RULE_DIRECTION direction = NET_FW_RULE_DIR_OUT;
            long ruleProfiles = 0;
            NET_FW_ACTION action = NET_FW_ACTION_ALLOW;
            if (SUCCEEDED(rule->get_ApplicationName(&app)) && app && SamePath(app, exe) &&
                SUCCEEDED(rule->get_Enabled(&ruleOn)) && ruleOn == VARIANT_TRUE &&
                SUCCEEDED(rule->get_Direction(&direction)) && direction == NET_FW_RULE_DIR_IN &&
                SUCCEEDED(rule->get_Profiles(&ruleProfiles)) && (ruleProfiles & profiles) != 0 &&
                SUCCEEDED(rule->get_Action(&action))) {
                (action == NET_FW_ACTION_BLOCK ? blocked : allowed) = true;
            }
            if (app) SysFreeString(app);
        }
        VariantClear(&item);
    }
    facts.firewall = blocked ? NetworkFacts::Firewall::Blocked
                   : allowed ? NetworkFacts::Firewall::Allowed : NetworkFacts::Firewall::NoRule;
}

} // namespace

std::vector<LocalNetwork> LocalNetworks() {
    std::vector<LocalNetwork> networks;
    ULONG size = 16 * 1024;
    std::vector<unsigned char> buffer(size);
    const ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
    ULONG result = GetAdaptersAddresses(AF_INET, flags, nullptr,
                                        reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()), &size);
    if (result == ERROR_BUFFER_OVERFLOW) {
        buffer.resize(size);
        result = GetAdaptersAddresses(AF_INET, flags, nullptr, reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()),
                                      &size);
    }
    if (result != NO_ERROR) return networks;
    for (auto* adapter = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()); adapter; adapter = adapter->Next) {
        if (adapter->OperStatus != IfOperStatusUp || adapter->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
        for (auto* unicast = adapter->FirstUnicastAddress; unicast; unicast = unicast->Next) {
            if (!unicast->Address.lpSockaddr || unicast->Address.lpSockaddr->sa_family != AF_INET) continue;
            const auto* in = reinterpret_cast<const sockaddr_in*>(unicast->Address.lpSockaddr);
            // 169.254.x.x counts too: a direct cable between the PC and the Mac
            const uint32_t address = ntohl(in->sin_addr.s_addr);
            networks.push_back({ address, static_cast<int>(unicast->OnLinkPrefixLength) });
        }
    }
    return networks;
}

std::vector<std::string> ResolveHostIPv4(const std::string& name) {
    std::vector<std::string> addresses;
    addrinfo hints{};
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    addrinfo* result = nullptr;
    if (getaddrinfo(name.c_str(), nullptr, &hints, &result) != 0 || !result) return addresses;
    for (addrinfo* it = result; it; it = it->ai_next) {
        char text[INET_ADDRSTRLEN] = {};
        const auto* in = reinterpret_cast<const sockaddr_in*>(it->ai_addr);
        if (inet_ntop(AF_INET, &in->sin_addr, text, sizeof(text)) &&
            std::find(addresses.begin(), addresses.end(), text) == addresses.end()) {
            addresses.push_back(text);
        }
    }
    freeaddrinfo(result);
    return addresses;
}

NetworkFacts CheckNetwork() {
    NetworkFacts facts;
    facts.checked = true;
    facts.connected = !LocalNetworks().empty();
    if (!facts.connected) return facts;
    // COM may already be up on this thread (another apartment): it works either way
    const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    CheckProfile(facts);
    CheckFirewall(facts);
    if (SUCCEEDED(init)) CoUninitialize();
    return facts;
}
