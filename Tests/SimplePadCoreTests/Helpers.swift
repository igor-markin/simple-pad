import Foundation
@testable import SimplePadCore

func units(_ text: String) -> [UInt16] { Array(text.utf16) }

func format(_ text: String, _ language: Language) -> String? {
    Syntax.format(units(text), as: language).map { String(units: $0) }
}

/// Repeatable random numbers, so that a failure can be reproduced.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Unlike `String`, keeps a broken surrogate pair.
func string(_ units: [UInt16]) -> NSString { NSString(characters: units, length: units.count) }
