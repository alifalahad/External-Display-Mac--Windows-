#pragma once
// =============================================================================
// PasswordPairing.h — Pair with a Mac by its password (as a Wi-Fi network's)
// =============================================================================
// The Mac's user sets a password there; this PC's user picks the Mac in the
// list and types it. It never crosses the network, and nothing that does lets
// anyone test guesses: CPace, a password-authenticated key exchange, inside
// the handshake (the Mac's PasswordPairing.swift has the whole exchange):
//
//   w   = PBKDF2-SHA256(password, "EXDP/2 password" | Mac ID)
//   G   = a point made from w and the handshake's transcript TH (P256Map)
//   this PC sends A = x(a·G), the Mac B = x(b·G); both have K = x(a·b·G)
//   the session's keys from Z | K, with TH' = SHA-256("EXDP/2 password" | TH | A | B)
// =============================================================================

#include "Security/Crypto.h"
#include "Security/SecureChannel.h"

#include <cstdint>
#include <memory>
#include <string>

namespace password {

constexpr uint32_t kIterations = 200000;
constexpr size_t kShareSize = 32;

/// No spaces around it, as on the Mac
std::string Trimmed(const std::string& utf8);

/// w; empty on failure. A tenth of a second: not on the UI thread.
crypto::Bytes Verifier(const std::string& passwordUtf8, const uint8_t* macId, size_t macIdSize);

/// This PC's part of one exchange
class Exchange {
public:
    /// False when CNG failed
    bool start(const crypto::Bytes& verifier, const crypto::Bytes& transcriptHash);
    const crypto::Bytes& share() const { return share_; }
    /// The Mac's share arrived: the session's keys (Z = `sharedSecret`). Null when it is no point of the curve.
    std::unique_ptr<SessionKeys> finish(const crypto::Bytes& sharedSecret, const uint8_t* macShare, size_t size) const;

    /// Tests: a known secret
    bool startWith(std::unique_ptr<crypto::EcdhKeyPair> secret, const crypto::Bytes& verifier,
                   const crypto::Bytes& transcriptHash);

private:
    std::unique_ptr<crypto::EcdhKeyPair> secret_;
    crypto::Bytes transcript_;
    crypto::Bytes share_;
};

} // namespace password
