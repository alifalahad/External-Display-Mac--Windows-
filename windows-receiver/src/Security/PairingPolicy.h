#pragma once
// =============================================================================
// PairingPolicy.h — Which key for which Mac, and when to ask (D3; portable)
// =============================================================================
// After KEY_EXCHANGE the PC knows whether the Mac says "paired" or "new
// pairing", and from D2 on the Mac's ID. With its records it decides:
//
//   UseKey      the Mac knows this PC and the PC holds its key
//   NewPairing  neither knows the other: the code, then the Mac's approval
//   AskFirst    the Mac does not know this PC although the PC holds its key:
//               it forgot this PC, or it is not that Mac. Ask the user before
//               pairing again on this connection
//   NoKey       the Mac knows this PC, but the PC has no key for it (forgotten
//               here). Ask, then pair again with a device ID of its own
//   Reconnect   this Mac's record has another device ID than HELLO carried (a
//               typed address, an old announcement): once more with that one
//
// Nothing is removed here (DEVICES.md rule 5): a record goes only when a new
// pairing with that Mac succeeds, or when the user forgets it. A Mac that
// rejects the key ("unknown device", StreamReceiver) is asked about too.
// =============================================================================

#include "Security/PairingStore.h"

#include <string>
#include <vector>

struct KeyExchangeFacts {
    std::string sentDeviceId;        // what HELLO carried
    bool macSaysPaired = false;      // KEY_EXCHANGE mode
    std::string macId;               // from KEY_EXCHANGE; "" from a Mac app before D2
    std::string serviceName;         // the Mac chosen in the list; "" for a typed address
    bool alreadyReconnected = false; // Reconnect happens once
    bool pairingAgain = false;       // HELLO carried this Mac's fresh device ID: the user said yes
};

enum class PairingAction { UseKey, NewPairing, AskFirst, NoKey, Reconnect };

struct PairingDecision {
    PairingAction action = PairingAction::NewPairing;
    std::vector<uint8_t> key;        // UseKey
    std::string recordId;            // the record this is about ("" = the one without an ID)
    std::string deviceId;            // Reconnect
};

PairingDecision DecideAfterKeyExchange(const PairingStore& store, const KeyExchangeFacts& kx);

const char* PairingActionName(PairingAction action);
