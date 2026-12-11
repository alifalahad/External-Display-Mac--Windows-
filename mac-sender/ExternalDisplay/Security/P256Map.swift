// =============================================================================
// P256Map.swift — A password as a point on the curve (RFC 9380)
// =============================================================================
// The password pairing (PasswordPairing.swift) needs one thing CryptoKit does
// not offer: a point on P-256 made from a hash, whose discrete logarithm
// nobody knows. This is RFC 9380's P256_XMD:SHA-256_SSWU_NU_ (hash to field,
// then the "simplified SWU" map), the encoding CPace uses on this curve.
// Checked against the RFC's test vectors, and the same on Windows
// (P256Map.cpp); everything else stays with CryptoKit.
//
// The hashed value is secret, so nothing here branches or indexes on it:
// choices are masks, exponents are fixed. Numbers are four 64-bit limbs, the
// lowest first, in Montgomery form (x · 2^256 mod p), always below p.
// =============================================================================

import Foundation
import CryptoKit

enum P256Map {
    typealias Field = [UInt64]

    // ── The field ───────────────────────────────────────────────────────────

    /// 2^256 − 2^224 + 2^192 + 2^96 − 1
    static let p: Field = [0xffff_ffff_ffff_ffff, 0x0000_0000_ffff_ffff, 0, 0xffff_ffff_0000_0001]
    /// 2^512 mod p: into Montgomery form
    private static let r2: Field = [0x3, 0xffff_fffb_ffff_ffff, 0xffff_ffff_ffff_fffe, 0x0000_0004_ffff_fffd]
    private static let one = montgomery([1, 0, 0, 0])
    private static let zero: Field = [0, 0, 0, 0]

    /// a·b + c + d, high and low half (never more than 128 bits)
    private static func mulAdd(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) -> (high: UInt64, low: UInt64) {
        let (high, low) = a.multipliedFullWidth(by: b)
        let (s1, o1) = low.addingReportingOverflow(c)
        let (s2, o2) = s1.addingReportingOverflow(d)
        return (high &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0), s2)
    }

    /// All ones when `c`, else zero
    private static func mask(_ c: Bool) -> UInt64 { 0 &- (c ? 1 : 0) }

    /// `a` when `c`, else `b`
    private static func select(_ c: Bool, _ a: Field, _ b: Field) -> Field {
        let m = mask(c)
        return (0..<4).map { (a[$0] & m) | (b[$0] & ~m) }
    }

    /// value (with `top`, 0 or 1, as a fifth limb) below 2p → below p
    private static func reduceOnce(_ value: Field, _ top: UInt64) -> Field {
        var less = zero, borrow: UInt64 = 0
        for i in 0..<4 {
            let (s1, o1) = value[i].subtractingReportingOverflow(p[i])
            let (s2, o2) = s1.subtractingReportingOverflow(borrow)
            less[i] = s2
            borrow = (o1 ? 1 : 0) | (o2 ? 1 : 0)
        }
        return select(borrow == 1 && top == 0, value, less)
    }

    static func add(_ a: Field, _ b: Field) -> Field {
        var sum = zero, carry: UInt64 = 0
        for i in 0..<4 {
            let (s1, o1) = a[i].addingReportingOverflow(b[i])
            let (s2, o2) = s1.addingReportingOverflow(carry)
            sum[i] = s2
            carry = (o1 ? 1 : 0) | (o2 ? 1 : 0)
        }
        return reduceOnce(sum, carry)
    }

    static func negate(_ a: Field) -> Field {
        var less = zero, borrow: UInt64 = 0
        for i in 0..<4 {
            let (s1, o1) = p[i].subtractingReportingOverflow(a[i])
            let (s2, o2) = s1.subtractingReportingOverflow(borrow)
            less[i] = s2
            borrow = (o1 ? 1 : 0) | (o2 ? 1 : 0)
        }
        return reduceOnce(less, 0)   // p − 0 = p → 0
    }

    /// Montgomery product: a · b · 2^−256 mod p
    static func mul(_ a: Field, _ b: Field) -> Field {
        var t: [UInt64] = [0, 0, 0, 0, 0, 0]
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let r = mulAdd(a[j], b[i], t[j], carry)
                t[j] = r.low
                carry = r.high
            }
            var (sum, over) = t[4].addingReportingOverflow(carry)
            t[4] = sum
            t[5] = over ? 1 : 0
            // Plus m·p, so that the lowest limb becomes 0 and drops out. p ≡ −1 (mod 2^64): m = t[0]
            let m = t[0]
            carry = mulAdd(m, p[0], t[0], 0).high
            for j in 1..<4 {
                let r = mulAdd(m, p[j], t[j], carry)
                t[j - 1] = r.low
                carry = r.high
            }
            (sum, over) = t[4].addingReportingOverflow(carry)
            t[3] = sum
            t[4] = t[5] &+ (over ? 1 : 0)
        }
        return reduceOnce(Array(t[0..<4]), t[4])
    }

    /// Any 256-bit number → its Montgomery form
    static func montgomery(_ value: Field) -> Field { mul(value, r2) }
    /// Montgomery form → the number itself
    static func plain(_ a: Field) -> Field { mul(a, [1, 0, 0, 0]) }

    /// a^exponent; the exponents used are fixed and public
    private static func power(_ a: Field, _ exponent: Field) -> Field {
        var result = one
        for limb in exponent.reversed() {
            for bit in stride(from: 63, through: 0, by: -1) {
                result = mul(result, result)
                if (limb >> UInt64(bit)) & 1 == 1 { result = mul(result, a) }
            }
        }
        return result
    }

    private static func equal(_ a: Field, _ b: Field) -> Bool {
        (0..<4).reduce(UInt64(0)) { $0 | (a[$1] ^ b[$1]) } == 0
    }

    /// RFC 9380 sgn0: is the number odd
    private static func isOdd(_ a: Field) -> Bool { plain(a)[0] & 1 == 1 }

    private static func fromBytes(_ bytes: Data) -> Field {   // big-endian, at most 32
        var limbs = zero
        for (i, byte) in bytes.reversed().enumerated() { limbs[i / 8] |= UInt64(byte) << UInt64(8 * (i % 8)) }
        return limbs
    }

    private static func bytes(_ a: Field) -> Data {
        let limbs = plain(a)
        return Data((0..<32).map { UInt8(truncatingIfNeeded: limbs[3 - $0 / 8] >> UInt64(56 - 8 * ($0 % 8))) })
    }

    // ── The curve: y² = x³ − 3x + B ─────────────────────────────────────────

    private static let curveA = negate(montgomery([3, 0, 0, 0]))
    private static let curveB = montgomery([0x3bce_3c3e_27d2_604b, 0x651d_06b0_cc53_b0f6, 0xb3eb_bd55_7698_86bc,
                                            0x5ac6_35d8_aa3a_93e7])
    /// The map's constant Z = −10, and √10 (c2 of sqrt_ratio)
    private static let mapZ = negate(montgomery([10, 0, 0, 0]))
    private static let rootOf10 = power(montgomery([10, 0, 0, 0]), quarterUp)
    /// (p − 3) / 4, (p + 1) / 4, p − 2
    private static let quarterDown: Field = [0xffff_ffff_ffff_ffff, 0x0000_0000_3fff_ffff, 0x4000_0000_0000_0000,
                                             0x3fff_ffff_c000_0000]
    private static let quarterUp: Field = [0, 0x0000_0000_4000_0000, 0x4000_0000_0000_0000, 0x3fff_ffff_c000_0000]
    private static let minusTwo: Field = [0xffff_ffff_ffff_fffd, 0x0000_0000_ffff_ffff, 0, 0xffff_ffff_0000_0001]

    /// √(u/v), or √(Z·u/v) when u/v has none (RFC 9380 F.2.1.2, p ≡ 3 mod 4)
    private static func rootOfRatio(_ u: Field, _ v: Field) -> (isSquare: Bool, root: Field) {
        let uv = mul(u, v)
        var y1 = mul(power(mul(mul(v, v), uv), quarterDown), uv)
        let y2 = mul(y1, rootOf10)
        let ok = equal(mul(mul(y1, y1), v), u)
        y1 = select(ok, y1, y2)
        return (ok, y1)
    }

    /// RFC 9380 map_to_curve_simple_swu (F.2): a field element → a point (x, y)
    static func map(_ u: Field) -> (x: Field, y: Field) {
        let tv1 = mul(mapZ, mul(u, u))
        let tv2 = add(mul(tv1, tv1), tv1)
        let tv3 = mul(curveB, add(tv2, one))
        let tv4 = mul(curveA, select(equal(tv2, zero), mapZ, negate(tv2)))
        let square4 = mul(tv4, tv4)
        let cube4 = mul(square4, tv4)
        // gx1 = (tv3³ + A·tv3·tv4² + B·tv4³) / tv4³
        let numerator = add(mul(add(mul(tv3, tv3), mul(curveA, square4)), tv3), mul(curveB, cube4))
        let (isSquare, root) = rootOfRatio(numerator, cube4)
        let x = select(isSquare, tv3, mul(tv1, tv3))
        var y = select(isSquare, root, mul(mul(tv1, u), root))
        y = select(isOdd(u) == isOdd(y), y, negate(y))
        return (mul(x, power(tv4, minusTwo)), y)
    }

    // ── Hash to a point ─────────────────────────────────────────────────────

    /// RFC 9380 expand_message_xmd with SHA-256
    static func expand(_ message: Data, dst: Data, length: Int) -> Data {
        let tag = dst + Data([UInt8(dst.count)])
        let blocks = (length + 31) / 32
        let b0 = Data(SHA256.hash(data: Data(count: 64) + message + Data([UInt8(length >> 8), UInt8(length & 0xff), 0]) + tag))
        var block = Data(SHA256.hash(data: b0 + Data([1]) + tag))
        var out = block
        for i in 2..<max(3, blocks + 1) where i <= blocks {
            block = Data(SHA256.hash(data: Data(zip(b0, block).map { $0 ^ $1 }) + Data([UInt8(i)]) + tag))
            out += block
        }
        return out.prefix(length)
    }

    /// RFC 9380 encode_to_curve (P256_XMD:SHA-256_SSWU_NU_): 65 bytes, 04 ‖ X ‖ Y
    static func point(_ message: Data, dst: Data) -> Data {
        let uniform = Data(expand(message, dst: dst, length: 48))
        // 48 bytes mod p: the top 16 count 2^256 times as much
        let high = mul(montgomery(fromBytes(uniform.prefix(16))), r2)
        let u = add(high, montgomery(fromBytes(uniform.suffix(32))))
        let (x, y) = map(u)
        return Data([4]) + bytes(x) + bytes(y)
    }
}
