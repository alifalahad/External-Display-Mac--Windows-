// =============================================================================
// PairingManager.cpp — pairings.dat (DPAPI) and the device IDs
// =============================================================================

#include "Security/PairingManager.h"
#include "Security/Crypto.h"
#include "App/Log.h"

#include <Windows.h>

#include <chrono>
#include <fstream>
#include <iomanip>
#include <iterator>
#include <sstream>

namespace {

int64_t NowSeconds() {
    return std::chrono::duration_cast<std::chrono::seconds>(
        std::chrono::system_clock::now().time_since_epoch()).count();
}

bool ReadWholeFile(const std::string& path, crypto::Bytes& out) {
    std::ifstream file(path, std::ios::binary);
    if (!file) return false;
    out.assign(std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>());
    return true;
}

/// Random UUID-style ID (not secret)
std::string RandomDeviceId() {
    uint8_t random[16];
    std::ostringstream oss;
    if (crypto::Random(random, sizeof(random))) {
        for (int i = 0; i < 16; i++) {
            if (i == 4 || i == 6 || i == 8 || i == 10) oss << "-";
            oss << std::hex << std::setw(2) << std::setfill('0') << int(random[i]);
        }
    } else {
        char name[256];
        DWORD size = sizeof(name);
        GetComputerNameA(name, &size);
        oss << name << "-" << GetTickCount64();
    }
    return oss.str();
}

std::string Short(const std::string& id) { return id.empty() ? std::string("none") : id.substr(0, 4) + "…"; }

} // namespace

PairingManager::PairingManager(std::string directory) : m_directory(std::move(directory)) {}

void PairingManager::initialize(const std::string& lastUsedService) {
    // Protocol v1 stored a key that had been sent over the network in
    // plaintext: never use it again
    if (DeleteFileA(filePath("paired_server.dat").c_str())) {
        LOG_WARN("Pairing") << "Removed the old (protocol v1) pairing — pair with the Mac again";
    }

    std::lock_guard<std::mutex> lock(m_mutex);
    {
        std::ifstream file(filePath("device_id.dat"));
        if (file) std::getline(file, m_mainDeviceId);
        while (!m_mainDeviceId.empty() &&
               (m_mainDeviceId.back() == '\r' || m_mainDeviceId.back() == '\n' || m_mainDeviceId.back() == ' ')) {
            m_mainDeviceId.pop_back();
        }
    }
    if (m_mainDeviceId.empty()) createDeviceId();
    loadOrMigrate(lastUsedService);

    std::string names;
    for (const PairedMac& mac : m_store.macs()) {
        names += (names.empty() ? "" : ", ") + mac.name + " (ID " + Short(mac.macId) + ")";
    }
    LOG_INFO("Pairing") << "Device ID " << m_mainDeviceId.substr(0, 8) << "…, "
                        << (m_store.macs().empty() ? std::string("no Mac paired yet")
                                                   : std::to_string(m_store.macs().size()) + " Mac(s) paired: " + names);
}

void PairingManager::loadOrMigrate(const std::string& lastUsedService) {
    crypto::Bytes sealed;
    if (ReadWholeFile(filePath("pairings.dat"), sealed)) {
        crypto::Bytes plain;
        if (!crypto::DpapiUnprotect(sealed, plain)) {
            // Another Windows user, or a copy from another PC: DPAPI cannot open it
            LOG_WARN("Pairing") << "pairings.dat cannot be decrypted for this Windows user — pair again";
            return;
        }
        std::string text(plain.begin(), plain.end());
        SecureZeroMemory(plain.data(), plain.size());
        switch (m_store.parse(text)) {
            case PairingStore::Load::Ok:
                break;
            case PairingStore::Load::Damaged:
                LOG_WARN("Pairing") << "pairings.dat is partly damaged: kept " << m_store.macs().size() << " pairing(s)";
                break;
            case PairingStore::Load::NewerVersion:
                LOG_WARN("Pairing") << "pairings.dat is from a newer receiver: left as it is, nothing is saved "
                                       "(update this receiver)";
                break;
        }
        if (!text.empty()) SecureZeroMemory(&text[0], text.size());
        return;
    }

    // The update from 0.1.0 and D2: pairing.dat holds one pairing. It becomes
    // the first record; the file stays, for going back to the older receiver.
    crypto::Bytes oldSealed;
    if (!ReadWholeFile(filePath("pairing.dat"), oldSealed)) return;   // nothing paired yet
    crypto::Bytes plain;
    if (!crypto::DpapiUnprotect(oldSealed, plain)) {
        LOG_WARN("Pairing") << "pairing.dat cannot be decrypted for this Windows user — pair again";
        return;
    }
    std::string text(plain.begin(), plain.end());
    SecureZeroMemory(plain.data(), plain.size());
    if (m_store.migrate(text, m_mainDeviceId, lastUsedService, NowSeconds()) && writeStore()) {
        const PairedMac& mac = m_store.macs().front();
        LOG_INFO("Pairing") << "Kept the pairing with " << mac.name << " from the earlier version (pairings.dat; "
                            << (mac.macId.empty() ? "its Mac is known once it connects" : "Mac ID " + Short(mac.macId))
                            << ")";
    }
    if (!text.empty()) SecureZeroMemory(&text[0], text.size());
}

std::string PairingManager::mainDeviceId() const {
    std::lock_guard<std::mutex> lock(m_mutex);
    return m_mainDeviceId;
}

std::string PairingManager::deviceIdFor(const std::string& macId, const std::string& serviceName) const {
    std::lock_guard<std::mutex> lock(m_mutex);
    auto again = m_pairAgainIds.find(macId);
    if (again != m_pairAgainIds.end()) return again->second;
    return m_store.deviceIdFor(macId, serviceName, m_mainDeviceId);
}

bool PairingManager::isPaired(const std::string& macId, const std::string& serviceName) const {
    std::lock_guard<std::mutex> lock(m_mutex);
    return m_store.forList(macId, serviceName) != nullptr;
}

PairingStore PairingManager::snapshot() const {
    std::lock_guard<std::mutex> lock(m_mutex);
    return m_store;
}

std::vector<PairedMac> PairingManager::pairedMacs() const {
    std::lock_guard<std::mutex> lock(m_mutex);
    return m_store.macs();
}

void PairingManager::savePairing(const PairedMac& mac) {
    std::lock_guard<std::mutex> lock(m_mutex);
    // The record without an ID last seen under this Mac's name was this Mac's
    // pairing from before: the new pairing replaces it too
    const PairedMac* withoutId = m_store.find("");
    if (!mac.macId.empty() && withoutId && !mac.serviceName.empty() && withoutId->serviceName == mac.serviceName) {
        m_store.forget("");
    }
    m_store.save(mac);
    m_pairAgainIds.erase(mac.macId);
    writeStore();
    LOG_INFO("Pairing") << "Paired with " << mac.name << " (ID " << Short(mac.macId) << ", device ID "
                        << mac.deviceId.substr(0, 8) << "…); " << m_store.macs().size() << " Mac(s) paired";
}

void PairingManager::confirmPaired(const std::string& recordId, const std::string& macId, const std::string& name,
                                   const std::string& serviceName) {
    std::lock_guard<std::mutex> lock(m_mutex);
    std::string id = recordId;
    if (recordId.empty() && !macId.empty() && m_store.find("") && !m_store.find(macId)) {
        m_store.attach(macId);   // its key worked for this Mac: it is this Mac's pairing
        id = macId;
        LOG_INFO("Pairing") << "The pairing from before D3 belongs to " << name << " (ID " << Short(macId) << ")";
    }
    m_store.touch(id, NowSeconds(), name, serviceName);
    writeStore();
}

void PairingManager::rememberAddress(const std::string& macId, const std::string& serviceName,
                                     const std::string& address, uint16_t port) {
    std::lock_guard<std::mutex> lock(m_mutex);
    const PairedMac* mac = m_store.forList(macId, serviceName);
    if (!mac) return;
    const std::string id = mac->macId;
    if (!mac->addresses.empty() && mac->addresses.front() == address && mac->port == port) return;   // as before
    m_store.rememberAddress(id, address, port);
    writeStore();
}

void PairingManager::beginPairAgain(const std::string& macId) {
    std::lock_guard<std::mutex> lock(m_mutex);
    m_pairAgainIds[macId] = RandomDeviceId();
    LOG_INFO("Pairing") << "Pairing again with Mac " << Short(macId) << ": it gets a device ID of its own ("
                        << m_pairAgainIds[macId].substr(0, 8) << "…); the old pairing stays until this one succeeds";
}

bool PairingManager::isPairAgainId(const std::string& macId, const std::string& deviceId) const {
    std::lock_guard<std::mutex> lock(m_mutex);
    auto again = m_pairAgainIds.find(macId);
    return again != m_pairAgainIds.end() && again->second == deviceId;
}

void PairingManager::cancelPairAgain() {
    std::lock_guard<std::mutex> lock(m_mutex);
    m_pairAgainIds.clear();
}

bool PairingManager::forget(const std::string& macId, const std::string& serviceName) {
    std::lock_guard<std::mutex> lock(m_mutex);
    const PairedMac* mac = m_store.forList(macId, serviceName);
    if (!mac) return false;
    const std::string id = mac->macId, name = mac->name;
    m_store.forget(id);
    m_pairAgainIds.erase(id);
    writeStore();
    LOG_INFO("Pairing") << "Forgot " << name << " (ID " << Short(id) << "); " << m_store.macs().size()
                        << " Mac(s) still paired";
    return true;
}

std::string PairingManager::filePath(const char* name) const {
    if (!m_directory.empty()) return m_directory + "\\" + name;
    char exePath[MAX_PATH];
    GetModuleFileNameA(nullptr, exePath, MAX_PATH);
    std::string path(exePath);
    auto pos = path.find_last_of("\\/");
    if (pos != std::string::npos) path = path.substr(0, pos + 1);
    return path + name;
}

void PairingManager::createDeviceId() {
    m_mainDeviceId = RandomDeviceId();
    std::ofstream out(filePath("device_id.dat"), std::ios::trunc);
    out << m_mainDeviceId;
}

bool PairingManager::writeStore() {
    if (m_store.readOnly()) {
        LOG_ERROR("Pairing") << "pairings.dat is from a newer receiver — not overwritten";
        return false;
    }
    std::string text = m_store.format();
    crypto::Bytes sealed;
    const bool sealedOk = crypto::DpapiProtect(crypto::Bytes(text.begin(), text.end()), sealed);
    if (!text.empty()) SecureZeroMemory(&text[0], text.size());
    if (!sealedOk) {
        LOG_ERROR("Pairing") << "Could not encrypt the pairings (DPAPI) — kept for this session only";
        return false;
    }
    // Written beside, then swapped in: a crash or a full disk never leaves half a file
    const std::string path = filePath("pairings.dat"), temporary = path + ".tmp";
    {
        std::ofstream file(temporary, std::ios::binary | std::ios::trunc);
        file.write(reinterpret_cast<const char*>(sealed.data()), static_cast<std::streamsize>(sealed.size()));
        if (!file) {
            LOG_ERROR("Pairing") << "Could not write " << temporary;
            return false;
        }
    }
    if (!MoveFileExA(temporary.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        LOG_ERROR("Pairing") << "Could not replace pairings.dat (error " << GetLastError() << ")";
        DeleteFileA(temporary.c_str());
        return false;
    }
    return true;
}
