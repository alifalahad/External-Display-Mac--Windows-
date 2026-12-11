// =============================================================================
// P256Map.cpp — RFC 9380's map to P-256, and points from x-coordinates
// =============================================================================
// The hashed value is secret, so nothing here branches or indexes on it:
// choices are masks, exponents are fixed. Numbers are eight 32-bit limbs (all
// compilers this builds with have the 64-bit products), the lowest first, in
// Montgomery form (x · 2^256 mod p), always below p.
// =============================================================================

#include "Security/P256Map.h"
#include "Security/Crypto.h"

namespace p256 {
namespace {

struct Field {
    uint32_t v[8] = {};
};

// 2^256 − 2^224 + 2^192 + 2^96 − 1
constexpr Field kP = { { 0xffffffff, 0xffffffff, 0xffffffff, 0, 0, 0, 1, 0xffffffff } };
// 2^512 mod p: into Montgomery form
constexpr Field kR2 = { { 0x00000003, 0x00000000, 0xffffffff, 0xfffffffb, 0xfffffffe, 0xffffffff, 0xfffffffd, 0x00000004 } };
constexpr Field kOnePlain = { { 1, 0, 0, 0, 0, 0, 0, 0 } };
// Exponents: (p − 3) / 4, (p + 1) / 4, p − 2
constexpr Field kQuarterDown = { { 0xffffffff, 0xffffffff, 0x3fffffff, 0, 0, 0x40000000, 0xc0000000, 0x3fffffff } };
constexpr Field kQuarterUp = { { 0, 0, 0x40000000, 0, 0, 0x40000000, 0xc0000000, 0x3fffffff } };
constexpr Field kMinusTwo = { { 0xfffffffd, 0xffffffff, 0xffffffff, 0, 0, 0, 1, 0xffffffff } };
// The curve's B: y² = x³ − 3x + B
constexpr Field kBPlain = { { 0x27d2604b, 0x3bce3c3e, 0xcc53b0f6, 0x651d06b0, 0x769886bc, 0xb3ebbd55, 0xaa3a93e7, 0x5ac635d8 } };

/// All ones when `c` is 1, zero when it is 0
uint32_t Mask(uint32_t c) { return 0u - c; }

/// `a` when c is 1, `b` when it is 0
Field Select(uint32_t c, const Field& a, const Field& b) {
    const uint32_t m = Mask(c);
    Field out;
    for (int i = 0; i < 8; i++) out.v[i] = (a.v[i] & m) | (b.v[i] & ~m);
    return out;
}

/// a − b, and the borrow (0 or 1)
Field Subtract(const Field& a, const Field& b, uint32_t& borrow) {
    Field out;
    uint64_t carry = 0;
    for (int i = 0; i < 8; i++) {
        const uint64_t d = static_cast<uint64_t>(a.v[i]) - b.v[i] - carry;
        out.v[i] = static_cast<uint32_t>(d);
        carry = (d >> 32) & 1;
    }
    borrow = static_cast<uint32_t>(carry);
    return out;
}

/// value (with `top`, 0 or 1, as a ninth limb) below 2p → below p
Field ReduceOnce(const Field& value, uint32_t top) {
    uint32_t borrow = 0;
    const Field less = Subtract(value, kP, borrow);
    return Select(borrow & (top ^ 1u), value, less);
}

Field Add(const Field& a, const Field& b) {
    Field sum;
    uint64_t carry = 0;
    for (int i = 0; i < 8; i++) {
        carry += static_cast<uint64_t>(a.v[i]) + b.v[i];
        sum.v[i] = static_cast<uint32_t>(carry);
        carry >>= 32;
    }
    return ReduceOnce(sum, static_cast<uint32_t>(carry));
}

Field Negate(const Field& a) {
    uint32_t borrow = 0;
    return ReduceOnce(Subtract(kP, a, borrow), 0);   // p − 0 = p → 0
}

/// Montgomery product: a · b · 2^−256 mod p
Field Mul(const Field& a, const Field& b) {
    uint32_t t[10] = {};
    for (int i = 0; i < 8; i++) {
        uint64_t carry = 0;
        for (int j = 0; j < 8; j++) {
            carry += static_cast<uint64_t>(a.v[j]) * b.v[i] + t[j];
            t[j] = static_cast<uint32_t>(carry);
            carry >>= 32;
        }
        carry += t[8];
        t[8] = static_cast<uint32_t>(carry);
        t[9] = static_cast<uint32_t>(carry >> 32);
        // Plus m·p, so that the lowest limb becomes 0 and drops out. p ≡ −1 (mod 2^32): m = t[0]
        const uint64_t m = t[0];
        carry = (m * kP.v[0] + t[0]) >> 32;
        for (int j = 1; j < 8; j++) {
            carry += m * kP.v[j] + t[j];
            t[j - 1] = static_cast<uint32_t>(carry);
            carry >>= 32;
        }
        carry += t[8];
        t[7] = static_cast<uint32_t>(carry);
        t[8] = t[9] + static_cast<uint32_t>(carry >> 32);
    }
    Field out;
    for (int i = 0; i < 8; i++) out.v[i] = t[i];
    return ReduceOnce(out, t[8]);
}

Field Montgomery(const Field& plain) { return Mul(plain, kR2); }
Field Plain(const Field& a) { return Mul(a, kOnePlain); }

Field Small(uint32_t n) {
    Field plain;
    plain.v[0] = n;
    return Montgomery(plain);
}

/// a^exponent; the exponents used are fixed and public
Field Power(const Field& a, const Field& exponent) {
    Field result = Small(1);
    for (int limb = 7; limb >= 0; limb--) {
        for (int bit = 31; bit >= 0; bit--) {
            result = Mul(result, result);
            if ((exponent.v[limb] >> bit) & 1) result = Mul(result, a);
        }
    }
    return result;
}

/// 1 when they are the same
uint32_t Equal(const Field& a, const Field& b) {
    uint32_t difference = 0;
    for (int i = 0; i < 8; i++) difference |= a.v[i] ^ b.v[i];
    return 1u ^ ((difference | (0u - difference)) >> 31);
}

/// RFC 9380 sgn0: 1 when the number is odd
uint32_t Odd(const Field& a) { return Plain(a).v[0] & 1; }

Field FromBytes(const uint8_t* bytes, size_t length) {   // big-endian, at most 32
    Field out;
    for (size_t i = 0; i < length; i++) {
        out.v[i / 4] |= static_cast<uint32_t>(bytes[length - 1 - i]) << (8 * (i % 4));
    }
    return out;
}

void ToBytes(const Field& a, uint8_t out[32]) {
    const Field plain = Plain(a);
    for (int i = 0; i < 32; i++) out[31 - i] = static_cast<uint8_t>(plain.v[i / 4] >> (8 * (i % 4)));
}

/// x³ − 3x + B
Field CurveY2(const Field& x) {
    return Add(Mul(x, Add(Mul(x, x), Negate(Small(3)))), Montgomery(kBPlain));
}

/// RFC 9380 map_to_curve_simple_swu (F.2), with sqrt_ratio for p ≡ 3 mod 4
/// (F.2.1.2): a field element → a point
void MapToCurve(const Field& u, Field& outX, Field& outY) {
    const Field a = Negate(Small(3)), b = Montgomery(kBPlain), z = Negate(Small(10));
    const Field rootOf10 = Power(Small(10), kQuarterUp);
    const Field tv1 = Mul(z, Mul(u, u));
    const Field tv2 = Add(Mul(tv1, tv1), tv1);
    const Field tv3 = Mul(b, Add(tv2, Small(1)));
    const Field tv4 = Mul(a, Select(Equal(tv2, Field{}), z, Negate(tv2)));
    const Field square4 = Mul(tv4, tv4);
    const Field cube4 = Mul(square4, tv4);
    // gx1 = (tv3³ + A·tv3·tv4² + B·tv4³) / tv4³
    const Field numerator = Add(Mul(Add(Mul(tv3, tv3), Mul(a, square4)), tv3), Mul(b, cube4));
    // √(numerator / cube4), or √(Z · numerator / cube4) when there is none
    const Field uv = Mul(numerator, cube4);
    Field y1 = Mul(Power(Mul(Mul(cube4, cube4), uv), kQuarterDown), uv);
    const Field y2 = Mul(y1, rootOf10);
    const uint32_t isSquare = Equal(Mul(Mul(y1, y1), cube4), numerator);
    y1 = Select(isSquare, y1, y2);

    const Field x = Select(isSquare, tv3, Mul(tv1, tv3));
    Field y = Select(isSquare, y1, Mul(Mul(tv1, u), y1));
    y = Select(1u ^ (Odd(u) ^ Odd(y)), y, Negate(y));
    outX = Mul(x, Power(tv4, kMinusTwo));
    outY = y;
}

Bytes Uncompressed(const Field& x, const Field& y) {
    Bytes out(65);
    out[0] = 0x04;
    ToBytes(x, &out[1]);
    ToBytes(y, &out[33]);
    return out;
}

} // namespace

Bytes Expand(const Bytes& message, const std::string& dst, size_t length) {
    Bytes tag(dst.begin(), dst.end());
    tag.push_back(static_cast<uint8_t>(dst.size()));
    Bytes first(64, 0);
    first.insert(first.end(), message.begin(), message.end());
    first.push_back(static_cast<uint8_t>(length >> 8));
    first.push_back(static_cast<uint8_t>(length & 0xff));
    first.push_back(0);
    first.insert(first.end(), tag.begin(), tag.end());
    const Bytes b0 = crypto::Sha256(first);
    if (b0.size() != 32) return {};
    Bytes out, block(32, 0);
    for (uint8_t i = 1; out.size() < length; i++) {
        Bytes input(32);
        for (size_t k = 0; k < 32; k++) input[k] = static_cast<uint8_t>(b0[k] ^ block[k]);   // block: zeros at first
        input.push_back(i);
        input.insert(input.end(), tag.begin(), tag.end());
        block = crypto::Sha256(input);
        if (block.size() != 32) return {};
        out.insert(out.end(), block.begin(), block.end());
    }
    out.resize(length);
    return out;
}

Bytes PointFromHash(const Bytes& message, const std::string& dst) {
    const Bytes uniform = Expand(message, dst, 48);
    if (uniform.size() != 48) return {};
    // 48 bytes mod p: the top 16 count 2^256 times as much
    const Field high = Mul(Montgomery(FromBytes(uniform.data(), 16)), kR2);
    const Field u = Add(high, Montgomery(FromBytes(uniform.data() + 16, 32)));
    Field x, y;
    MapToCurve(u, x, y);
    return Uncompressed(x, y);
}

Bytes PointFromX(const uint8_t* bytes, size_t length) {
    if (length != 32) return {};
    const Field plain = FromBytes(bytes, 32);
    uint32_t borrow = 0;
    Subtract(plain, kP, borrow);
    if (!borrow) return {};   // not below p
    const Field x = Montgomery(plain);
    const Field y2 = CurveY2(x);
    const Field y = Power(y2, kQuarterUp);
    if (!Equal(Mul(y, y), y2)) return {};
    return Uncompressed(x, y);
}

} // namespace p256
