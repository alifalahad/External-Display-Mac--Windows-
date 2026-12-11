// =============================================================================
// PasswordPairing.cpp — The PC's side of the password exchange
// =============================================================================

#include "Security/PasswordPairing.h"
#include "Security/P256Map.h"

namespace password {
namespace {

const char* const kLabel = "EXDP/2 password";
const char* const kDst = "EXDP/2-password-P256_XMD:SHA-256_SSWU_NU_";

crypto::Bytes Label() {
    const std::string label = kLabel;
    return crypto::Bytes(label.begin(), label.end());
}

} // namespace

std::string Trimmed(const std::string& text) {
    const char* const spaces = " \t\r\n";
    const size_t begin = text.find_first_not_of(spaces);
    if (begin == std::string::npos) return {};
    return text.substr(begin, text.find_last_not_of(spaces) - begin + 1);
}

crypto::Bytes Verifier(const std::string& passwordUtf8, const uint8_t* macId, size_t macIdSize) {
    crypto::Bytes salt = Label();
    salt.insert(salt.end(), macId, macId + macIdSize);
    return crypto::Pbkdf2Sha256(Trimmed(passwordUtf8), salt, kIterations, 32);
}

bool Exchange::start(const crypto::Bytes& verifier, const crypto::Bytes& transcriptHash) {
    return startWith(crypto::EcdhKeyPair::Generate(), verifier, transcriptHash);
}

bool Exchange::startWith(std::unique_ptr<crypto::EcdhKeyPair> secret, const crypto::Bytes& verifier,
                         const crypto::Bytes& transcriptHash) {
    if (!secret || verifier.size() != 32) return false;
    crypto::Bytes message = verifier;
    message.insert(message.end(), transcriptHash.begin(), transcriptHash.end());
    const crypto::Bytes generator = p256::PointFromHash(message, kDst);
    if (generator.empty() || !secret->agree(generator.data(), generator.size(), share_)) return false;
    secret_ = std::move(secret);
    transcript_ = transcriptHash;
    return true;
}

std::unique_ptr<SessionKeys> Exchange::finish(const crypto::Bytes& sharedSecret, const uint8_t* macShare,
                                              size_t size) const {
    if (!secret_ || size != kShareSize) return nullptr;
    const crypto::Bytes point = p256::PointFromX(macShare, size);
    crypto::Bytes agreed;
    if (point.empty() || !secret_->agree(point.data(), point.size(), agreed)) return nullptr;
    crypto::Bytes message = Label();
    message.insert(message.end(), transcript_.begin(), transcript_.end());
    message.insert(message.end(), share_.begin(), share_.end());
    message.insert(message.end(), macShare, macShare + size);
    const crypto::Bytes transcript = crypto::Sha256(message);
    return std::make_unique<SessionKeys>(KeySchedule::Derive(sharedSecret, &agreed, transcript));
}

} // namespace password
