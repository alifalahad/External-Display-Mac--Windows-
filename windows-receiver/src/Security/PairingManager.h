// =============================================================================
// PairingManager.h — This receiver's pairings with every Mac (DEVICES.md D3)
// =============================================================================
// Protocol v2 (see SecureChannel.h): each pairing key is derived by both sides
// during pairing — it never crosses the network. All of them are stored in
// pairings.dat next to the .exe (PairingStore's text, sealed with DPAPI for the
// current Windows user): one record per Mac, with its name, ID and the device
// ID this PC sends it.
//
// device_id.dat holds the main device ID (not secret), sent to every Mac. A
// Mac paired again gets a device ID of its own (docs/PROTOCOL.md, "Device
// IDs"), so the pairings with the others stay as they are.
//
// The update from 0.1.0 and D2: pairing.dat (one pairing) becomes the first
// record and stays on disk untouched, for going back to the older receiver.
//
// Records change only after a verified handshake or by the user (rule 5).
// Thread-safe: the network thread reads keys during the handshake while the
// UI thread lists and forgets Macs.
// =============================================================================

#pragma once

#include "Security/PairingStore.h"

#include <cstdint>
#include <map>
#include <mutex>
#include <string>
#include <vector>

class PairingManager {
public:
    /// directory: where the files are ("" = next to the .exe)
    explicit PairingManager(std::string directory = {});

    /// Load pairings.dat, or bring over pairing.dat. lastUsedService: the Mac
    /// used last (receiver-settings.txt), which tells which Mac a 0.1.0
    /// pairing belongs to until that Mac authenticates.
    void initialize(const std::string& lastUsedService = {});

    std::string mainDeviceId() const;
    /// What HELLO carries to this Mac (macId from its TXT record, "" unknown)
    std::string deviceIdFor(const std::string& macId, const std::string& serviceName) const;
    /// For the list: this PC holds a key for that Mac
    bool isPaired(const std::string& macId, const std::string& serviceName) const;
    /// A copy, for deciding after KEY_EXCHANGE (PairingPolicy)
    PairingStore snapshot() const;
    std::vector<PairedMac> pairedMacs() const;

    /// After a verified new pairing: this Mac's record, its old key gone now
    void savePairing(const PairedMac& mac);
    /// After a verified paired session: last used, the name seen now; the
    /// record without an ID becomes this Mac's when its key worked for it
    void confirmPaired(const std::string& recordId, const std::string& macId, const std::string& name,
                       const std::string& serviceName);
    /// D7: it answered at `address` and proved who it is (the record that
    /// list shows for macId / serviceName): that address is tried first next time
    void rememberAddress(const std::string& macId, const std::string& serviceName, const std::string& address,
                         uint16_t port);
    /// The user said "pair again" for this Mac: a fresh device ID for it, used
    /// until that pairing succeeds (or the session ends: cancelPairAgain)
    void beginPairAgain(const std::string& macId);
    void cancelPairAgain();
    /// This is the fresh device ID of a "pair again" with that Mac
    bool isPairAgainId(const std::string& macId, const std::string& deviceId) const;
    /// The user forgot this Mac (the record the list shows for it)
    bool forget(const std::string& macId, const std::string& serviceName);

private:
    std::string filePath(const char* name) const;
    void loadOrMigrate(const std::string& lastUsedService);
    void createDeviceId();          // with m_mutex held
    bool writeStore();              // with m_mutex held

    std::string m_directory;
    mutable std::mutex m_mutex;
    std::string m_mainDeviceId;
    PairingStore m_store;
    std::map<std::string, std::string> m_pairAgainIds;   // Mac ID → fresh device ID, until paired
};
