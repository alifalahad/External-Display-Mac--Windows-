#pragma once
// =============================================================================
// P256Map.h — A password as a point on the curve (RFC 9380; portable, tested)
// =============================================================================
// The password pairing (PasswordPairing.h) needs one thing Windows' CNG does
// not offer: a point on P-256 made from a hash, whose discrete logarithm
// nobody knows (RFC 9380, P256_XMD:SHA-256_SSWU_NU_, as CPace uses it), and
// the point that belongs to an x-coordinate. Checked against the RFC's test
// vectors, and the same on the Mac (P256Map.swift); everything else stays
// with CNG.
// =============================================================================

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace p256 {

using Bytes = std::vector<uint8_t>;

/// RFC 9380 expand_message_xmd with SHA-256
Bytes Expand(const Bytes& message, const std::string& dst, size_t length);

/// RFC 9380 encode_to_curve: 65 bytes, 04 | X | Y
Bytes PointFromHash(const Bytes& message, const std::string& dst);

/// The point with this x-coordinate (32 bytes; either y will do): 65 bytes, or
/// empty when no point of the curve has it
Bytes PointFromX(const uint8_t* x, size_t length);

} // namespace p256
