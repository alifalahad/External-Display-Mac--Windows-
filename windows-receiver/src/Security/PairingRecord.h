#pragma once
// =============================================================================
// PairingRecord.h — The text inside pairing.dat (portable, unit-tested)
// =============================================================================
// PairingManager seals it with DPAPI. Lines:
//   SERVER=  the Mac's name (0.1.0 wrote "Mac at <address>")
//   MAC_ID=  the Mac's ID, from DEVICES.md D2 on; absent in a 0.1.0 file
//   KEY=     the 32-byte pairing key, 64 hex digits
// A 0.1.0 receiver reads SERVER and KEY and skips MAC_ID; this one reads a
// 0.1.0 file with an empty ID, which the next verified connection fills in.
// =============================================================================

#include <cstdint>
#include <string>
#include <vector>

struct PairingRecord {
    std::string macName;
    std::string macId;              // 32 hex digits, or ""
    std::vector<uint8_t> key;       // 32 bytes
};

std::string FormatPairingRecord(const PairingRecord& record);
/// False unless KEY holds exactly 64 hex digits
bool ParsePairingRecord(const std::string& text, PairingRecord& out);
