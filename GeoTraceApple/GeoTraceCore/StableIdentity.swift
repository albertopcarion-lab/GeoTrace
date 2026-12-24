import Foundation

public extension UUID {
    /// Deterministic UUID, so trips and stops keep their identity (and the user's selection)
    /// when they are rebuilt or the app relaunches.
    init(stableFrom string: String) {
        func fnv1a(_ seed: UInt64) -> UInt64 {
            string.utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
        }
        let high = fnv1a(0xCBF2_9CE4_8422_2325)
        let low = fnv1a(0x9E37_79B9_7F4A_7C15)
        func byte(_ value: UInt64, _ index: Int) -> UInt8 { UInt8(truncatingIfNeeded: value >> (UInt64(index) * 8)) }
        self.init(uuid: (
            byte(high, 0), byte(high, 1), byte(high, 2), byte(high, 3),
            byte(high, 4), byte(high, 5), byte(high, 6), byte(high, 7),
            byte(low, 0), byte(low, 1), byte(low, 2), byte(low, 3),
            byte(low, 4), byte(low, 5), byte(low, 6), byte(low, 7)
        ))
    }
}

public extension Array {
    /// Up to `limit` elements spread evenly from first to last.
    func evenlySampled(_ limit: Int) -> [Element] {
        guard limit > 0 else { return [] }
        guard count > limit else { return self }
        guard limit > 1 else { return [self[0]] }
        return (0..<limit).map { self[$0 * (count - 1) / (limit - 1)] }
    }
}
