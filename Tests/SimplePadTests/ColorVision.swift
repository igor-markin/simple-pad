import AppKit

/// Simulates color blindness: Machado, Oliveira and Fernandes (2009), full severity, in linear RGB.
@MainActor
enum ColorVision {
    static let kinds: [(name: String, matrix: [Double])] = [
        ("Normal vision", [1, 0, 0, 0, 1, 0, 0, 0, 1]),
        ("Protanopia", [0.152286, 1.052583, -0.204868, 0.114503, 0.786281, 0.099216, -0.003882, -0.048116, 1.051998]),
        ("Deuteranopia", [0.367322, 0.860646, -0.227968, 0.280085, 0.672501, 0.047413, -0.011820, 0.042940, 0.968881]),
        ("No color at all", [0.2126, 0.7152, 0.0722, 0.2126, 0.7152, 0.0722, 0.2126, 0.7152, 0.0722]),
    ]

    nonisolated static func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    nonisolated static func encoded(_ value: Double) -> Double { value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055 }
    nonisolated static func luminance(_ rgb: [Double]) -> Double { 0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2]) }

    static func seen(_ rgb: [Double], _ matrix: [Double]) -> [Double] {
        (0..<3).map { row in
            encoded(min(max((0..<3).reduce(0) { $0 + matrix[row * 3 + $1] * linear(rgb[$1]) }, 0), 1))
        }
    }

    static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// Also returns, for each kind, how far (0...255) the most affected pixel moved.
    static func sheet(_ pictures: [NSBitmapImageRep]) -> (png: Data, changes: [String: Int]) {
        let width = pictures[0].pixelsWide, height = pictures[0].pixelsHigh, title = 60
        let sheet = context(width * pictures.count, (height + title) * kinds.count)
        sheet.setFillColor(gray: 1, alpha: 1)
        sheet.fill(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))
        let table = (0...255).map { linear(Double($0) / 255) }
        var changes: [String: Int] = [:]
        for (row, kind) in kinds.enumerated() {
            let top = sheet.height - row * (height + title)
            for (column, picture) in pictures.enumerated() {
                let one = context(width, height)
                one.draw(picture.cgImage!, in: CGRect(x: 0, y: 0, width: width, height: height))
                let bytes = one.data!.assumingMemoryBound(to: UInt8.self)
                for i in stride(from: 0, to: width * height * 4, by: 4) {
                    let old = (0..<3).map { table[Int(bytes[i + $0])] }
                    for c in 0..<3 {
                        let value = (0..<3).reduce(0) { $0 + kind.matrix[c * 3 + $1] * old[$1] }
                        let new = UInt8((encoded(min(max(value, 0), 1)) * 255).rounded())
                        changes[kind.name] = max(changes[kind.name] ?? 0, abs(Int(new) - Int(bytes[i + c])))
                        bytes[i + c] = new
                    }
                }
                sheet.draw(one.makeImage()!, in: CGRect(x: column * width, y: top - title - height, width: width, height: height))
            }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: sheet, flipped: false)
            NSAttributedString(string: kind.name, attributes: [.font: NSFont.boldSystemFont(ofSize: 34), .foregroundColor: NSColor.black])
                .draw(at: NSPoint(x: 20, y: top - title + 8))
            NSGraphicsContext.current = nil
        }
        return (NSBitmapImageRep(cgImage: sheet.makeImage()!).representation(using: .png, properties: [:])!, changes)
    }
}
