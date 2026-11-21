// =============================================================================
// PairingPolicy.cpp — Which key for which Mac, and when to ask
// =============================================================================

#include "Security/PairingPolicy.h"

PairingDecision DecideAfterKeyExchange(const PairingStore& store, const KeyExchangeFacts& kx) {
    PairingDecision d;
    const PairedMac* byId = kx.macId.empty() ? nullptr : store.find(kx.macId);
    const PairedMac* withoutId = store.find("");

    // Pairing again with a fresh device ID (the user agreed): the Mac cannot
    // know that ID, so the code follows. Never back to the old ID.
    if (kx.pairingAgain) {
        d.action = kx.macSaysPaired ? PairingAction::NoKey : PairingAction::NewPairing;
        d.recordId = kx.macId;
        return d;
    }

    // This Mac's record has its own device ID (it was paired again): HELLO
    // must carry that one, or the Mac cannot know this PC
    if (byId && byId->deviceId != kx.sentDeviceId && !kx.alreadyReconnected) {
        d.action = PairingAction::Reconnect;
        d.deviceId = byId->deviceId;
        d.recordId = byId->macId;
        return d;
    }

    if (kx.macSaysPaired) {
        // Its own record, or for a Mac without an ID the record without one
        const PairedMac* mine = kx.macId.empty() ? withoutId : byId;
        if (mine && mine->deviceId == kx.sentDeviceId) {
            d.action = PairingAction::UseKey;
            d.key = mine->key;
            d.recordId = mine->macId;
            return d;
        }
        // A Mac with an ID and no record yet: the record without an ID may be
        // its pairing from before D2 or D3. If the key works, it is attached.
        if (!kx.macId.empty() && !byId && withoutId && withoutId->deviceId == kx.sentDeviceId) {
            d.action = PairingAction::UseKey;
            d.key = withoutId->key;
            d.recordId = "";
            return d;
        }
        d.action = PairingAction::NoKey;
        d.recordId = kx.macId;
        return d;
    }

    // "New pairing": a Mac that should know this PC asks first. Without an ID
    // only when it is the Mac last seen under this service name.
    const PairedMac* known = byId;
    if (!known && kx.macId.empty() && withoutId && withoutId->deviceId == kx.sentDeviceId &&
        !kx.serviceName.empty() && withoutId->serviceName == kx.serviceName) {
        known = withoutId;
    }
    if (known) {
        d.action = PairingAction::AskFirst;
        d.recordId = known->macId;
        return d;
    }
    d.action = PairingAction::NewPairing;
    d.recordId = kx.macId;
    return d;
}

const char* PairingActionName(PairingAction action) {
    switch (action) {
        case PairingAction::UseKey:     return "use the stored key";
        case PairingAction::NewPairing: return "new pairing";
        case PairingAction::AskFirst:   return "ask before pairing again";
        case PairingAction::NoKey:      return "no key here: ask, then pair again";
        case PairingAction::Reconnect:  return "reconnect with this Mac's device ID";
    }
    return "?";
}
