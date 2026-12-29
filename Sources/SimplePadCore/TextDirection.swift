public enum TextDirection {
    /// The first letter decides, as in the Unicode algorithm; digits and signs do not count,
    /// nor does the “x” of a ticked checkbox.
    public static func isRightToLeft(_ units: [UInt16]) -> Bool {
        for (index, unit) in units.enumerated() {
            if unit == 120 || unit == 88, index > 0, units[index - 1] == .openBracket,
               index + 1 < units.count, units[index + 1] == .closeBracket { continue }
            switch unit {
            case 0x05BE...0x07FF, 0x200F, 0xFB1D...0xFDFF, 0xFE70...0xFEFE: return true
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x058F, 0x0900...0x1FFF, 0x200E,
                 0x3040...0xD7FF: return false
            default: continue
            }
        }
        return false
    }
}
