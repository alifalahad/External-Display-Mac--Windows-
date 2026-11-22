#pragma once
// =============================================================================
// PairingStore.h — Every Mac this PC has paired with (DEVICES.md D3; portable)
// =============================================================================
// One record per Mac: its ID (D2), its name, the device ID this PC sends it,
// the 32-byte pairing key, when it was paired and last used, and its service
// name. A Mac without an ID (an app from before D2) has the one record with
// an empty ID: such Macs share one pairing, as in 0.1.0.
//
// Device IDs (docs/PROTOCOL.md, "Device IDs"): a Mac decides "paired or new"
// from the device ID in HELLO. This PC sends its main device ID to every Mac,
// except to one it paired with again: that Mac gets an ID of its own, so
// pairing again with one Mac never touches the others.
//
// Text, versioned ("EXDP-PAIRINGS 1", then one [mac] block per Mac).
// PairingManager seals it with DPAPI: pairings.dat next to the .exe.
// =============================================================================

#include <cstdint>
#include <string>
#include <vector>

struct PairedMac {
    std::string macId;          // 32 hex digits; "" = the Mac without an ID
    std::string name;
    std::string deviceId;       // what HELLO carries to this Mac
    std::vector<uint8_t> key;   // 32 bytes
    int64_t pairedAt = 0;       // Unix seconds
    int64_t lastUsed = 0;       // Unix seconds; 0 = not since D3
    std::string serviceName;    // when last seen: finds the Mac without an ID in the list
    // D7: where it answered and proved who it is, the newest first (IPv4, at
    // most 4), and its TCP port then (0: the default). Lines older receivers skip.
    std::vector<std::string> addresses;
    uint16_t port = 0;
};

class PairingStore {
public:
    static constexpr int kVersion = 1;
    static constexpr size_t kMaxMacs = 1000;   // a damaged file cannot make it grow without end

    enum class Load { Ok, Damaged, NewerVersion };

    /// Records that parse are kept even when others are damaged. A newer
    /// version's file is not read, and the store refuses to be written back
    /// over it (readOnly).
    Load parse(const std::string& text);
    std::string format() const;
    bool readOnly() const { return readOnly_; }

    /// pairing.dat of 0.1.0 or D2 (PairingRecord) and device_id.dat. The Mac
    /// is known by its ID when D2 stored one, else by `serviceHint` (the Mac
    /// used last) until it authenticates (attach). False: nothing to migrate.
    bool migrate(const std::string& oldPairingText, const std::string& deviceId,
                 const std::string& serviceHint, int64_t now);

    const std::vector<PairedMac>& macs() const { return macs_; }
    /// By ID; "" finds the record without an ID
    const PairedMac* find(const std::string& macId) const;
    /// The record of a Mac in the list: by its ID, else the record without an
    /// ID if it was last seen under this service name
    const PairedMac* forList(const std::string& macId, const std::string& serviceName) const;

    /// The device ID for HELLO to this Mac (the main ID unless its record has another)
    std::string deviceIdFor(const std::string& macId, const std::string& serviceName,
                            const std::string& mainDeviceId) const;

    /// Adds, or replaces the record with the same ID (its old key goes now)
    void save(const PairedMac& mac);
    bool forget(const std::string& macId);
    /// The record without an ID authenticated as this Mac: it becomes this Mac's
    /// record (a record this Mac already had is replaced)
    void attach(const std::string& macId);
    /// After a verified session: last used, and the name and service seen now
    void touch(const std::string& macId, int64_t now, const std::string& name, const std::string& serviceName);
    /// D7: it answered at `address` (and proved who it is): tried first next time
    void rememberAddress(const std::string& macId, const std::string& address, uint16_t port);

private:
    PairedMac* findMutable(const std::string& macId);

    std::vector<PairedMac> macs_;
    bool readOnly_ = false;
};
