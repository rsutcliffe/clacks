/// base ^ exponent mod modulus on big-endian numbers, for the key agreement in the Mac's sign-in.
/// Montgomery multiplication, so the modulus must be odd, which every usable prime is.
package enum ModPow {
    /// Returns nil for an even or trivial modulus. The answer is always as wide as the modulus, zeros included.
    package static func compute(base: [UInt8], exponent: [UInt8], modulus: [UInt8]) -> [UInt8]? {
        let n = limbs(modulus)
        let k = n.count
        guard k > 0, n[0] & 1 == 1, n[0] > 1 || n.dropFirst().contains(where: { $0 != 0 }) else { return nil }

        // Newton's iteration for -n^-1 mod 2^32.
        var inverse: UInt32 = 1
        for _ in 0..<5 { inverse = inverse &* (2 &- n[0] &* inverse) }
        let nPrime = 0 &- inverse

        // R mod n and R^2 mod n, by doubling 1.
        var one = [UInt32](repeating: 0, count: k)
        one[0] = 1
        if !less(one, n) { return nil }
        for _ in 0..<(32 * k) { double(&one, n) }
        var rSquared = one
        for _ in 0..<(32 * k) { double(&rSquared, n) }

        // The base is reduced one bit at a time, so it may be wider than the modulus.
        var reduced = [UInt32](repeating: 0, count: k)
        for byte in base {
            for bit in (0..<8).reversed() {
                double(&reduced, n)
                if byte >> bit & 1 == 1 { addOne(&reduced, n) }
            }
        }

        let b = multiply(reduced, rSquared, n, nPrime)
        var result = one
        for byte in exponent {
            for bit in (0..<8).reversed() {
                result = multiply(result, result, n, nPrime)
                if byte >> bit & 1 == 1 { result = multiply(result, b, n, nPrime) }
            }
        }
        var plainOne = [UInt32](repeating: 0, count: k)
        plainOne[0] = 1
        result = multiply(result, plainOne, n, nPrime)
        return bytes(result, count: modulus.count)
    }

    /// Compares two big-endian numbers of the same width.
    package static func isLess(_ a: [UInt8], _ b: [UInt8]) -> Bool { a.lexicographicallyPrecedes(b) }

    private static func limbs(_ bytes: [UInt8]) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: (bytes.count + 3) / 4)
        for (i, byte) in bytes.reversed().enumerated() { out[i / 4] |= UInt32(byte) << (8 * UInt32(i % 4)) }
        return out
    }

    private static func bytes(_ limbs: [UInt32], count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8(limbs[$0 / 4] >> (8 * UInt32($0 % 4)) & 0xFF) }
    }

    private static func less(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        for i in a.indices.reversed() where a[i] != b[i] { return a[i] < b[i] }
        return false
    }

    private static func subtract(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: UInt64 = 0
        for i in a.indices {
            let d = UInt64(a[i]) &- UInt64(b[i]) &- borrow
            a[i] = UInt32(truncatingIfNeeded: d)
            borrow = d >> 63
        }
    }

    private static func double(_ a: inout [UInt32], _ n: [UInt32]) {
        var carry: UInt32 = 0
        for i in a.indices {
            let next = a[i] >> 31
            a[i] = a[i] << 1 | carry
            carry = next
        }
        if carry == 1 || !less(a, n) { subtract(&a, n) }
    }

    private static func addOne(_ a: inout [UInt32], _ n: [UInt32]) {
        for i in a.indices {
            a[i] &+= 1
            if a[i] != 0 { break }
        }
        if !less(a, n) { subtract(&a, n) }
    }

    private static func multiply(_ a: [UInt32], _ b: [UInt32], _ n: [UInt32], _ nPrime: UInt32) -> [UInt32] {
        let k = n.count
        var t = [UInt32](repeating: 0, count: k + 2)
        for i in 0..<k {
            var carry: UInt64 = 0
            for j in 0..<k {
                let sum = UInt64(a[j]) * UInt64(b[i]) + UInt64(t[j]) + carry
                t[j] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
            }
            var top = UInt64(t[k]) + carry
            t[k] = UInt32(truncatingIfNeeded: top)
            t[k + 1] = UInt32(top >> 32)

            let m = t[0] &* nPrime
            carry = (UInt64(m) * UInt64(n[0]) + UInt64(t[0])) >> 32
            for j in 1..<max(k, 1) {
                let sum = UInt64(m) * UInt64(n[j]) + UInt64(t[j]) + carry
                t[j - 1] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
            }
            top = UInt64(t[k]) + carry
            t[k - 1] = UInt32(truncatingIfNeeded: top)
            t[k] = t[k + 1] &+ UInt32(top >> 32)
        }
        var out = Array(t[0..<k])
        if t[k] != 0 || !less(out, n) { subtract(&out, n) }
        return out
    }
}
