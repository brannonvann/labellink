import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

public enum Barcode {
    public enum Symbology: String, Codable, CaseIterable, Sendable {
        case code128, code39, ean13, ean8, upca, itf, pdf417, aztec
    }

    /// Bars as a one-row pattern, or a full matrix for 2D codes. One pixel per module, no quiet zone.
    static func matrix(_ data: String, _ symbology: Symbology) throws -> (Bitmap, text: String) {
        guard !data.isEmpty else { throw LabelError("The barcode has no data.") }
        switch symbology {
        case .code128:
            guard data.allSatisfy({ $0.isASCII }) else { throw LabelError("Code 128 only takes plain ASCII characters.") }
            let f = CIFilter.code128BarcodeGenerator()
            f.message = Data(data.utf8); f.quietSpace = 0; f.barcodeHeight = 8
            return (try firstRow(render(f.outputImage)), data)
        case .pdf417:
            let f = CIFilter.pdf417BarcodeGenerator()
            f.message = Data(data.utf8)
            return (try render(f.outputImage).trimmed(), data)
        case .aztec:
            let f = CIFilter.aztecCodeGenerator()
            f.message = Data(data.utf8)
            return (try render(f.outputImage).trimmed(), data)
        case .code39: return (try code39(data), data.uppercased())
        case .itf: return (try itf(data), data)
        case .ean13:
            let d = try digits(data, 13, "EAN-13"); return (ean13(d), d.map(String.init).joined())
        case .upca:
            let d = try digits(data, 12, "UPC-A"); return (ean13([0] + d), d.map(String.init).joined())
        case .ean8:
            let d = try digits(data, 8, "EAN-8"); return (ean8(d), d.map(String.init).joined())
        }
    }

    static func qr(_ data: String, correction: String?) throws -> Bitmap {
        guard !data.isEmpty else { throw LabelError("The QR code has no data.") }
        let level = (correction ?? "M").uppercased()
        guard ["L", "M", "Q", "H"].contains(level) else { throw LabelError("QR correction must be L, M, Q or H.") }
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(data.utf8); f.correctionLevel = level
        guard let image = f.outputImage else { throw LabelError("That is too much data for a QR code.") }
        return try render(image).trimmed()
    }

    private static let context = CIContext(options: [.useSoftwareRenderer: true])

    private static func render(_ image: CIImage?) throws -> Bitmap {
        guard let image, let cg = context.createCGImage(image, from: image.extent) else {
            throw LabelError("This data can't be encoded in that barcode type.")
        }
        return Bitmap.drawing(width: cg.width, height: cg.height) { ctx in
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
    }

    private static func firstRow(_ b: Bitmap) throws -> Bitmap {
        let t = b.trimmed()
        var out = Bitmap(width: t.width, height: 1)
        for x in 0..<t.width { out[x, 0] = t[x, t.height / 2] }
        return out
    }

    private static func row(_ pattern: String) -> Bitmap {
        var out = Bitmap(width: pattern.count, height: 1)
        for (i, c) in pattern.enumerated() where c == "1" { out[i, 0] = true }
        return out
    }

    /// Accepts the number with or without its check digit, and rejects a wrong one.
    private static func digits(_ s: String, _ count: Int, _ name: String) throws -> [Int] {
        let d = s.filter { !" -".contains($0) }.map { $0.isASCII ? $0.wholeNumberValue : nil }
        guard d.allSatisfy({ $0 != nil }), d.count == count || d.count == count - 1 else {
            throw LabelError("\(name) needs \(count - 1) or \(count) digits.")
        }
        let v = d.compactMap { $0 }
        let body = Array(v.prefix(count - 1))
        // Weights 3,1,3… counted from the digit next to the check digit.
        let sum = body.reversed().enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 3 : 1) }
        let check = (10 - sum % 10) % 10
        if v.count == count, v[count - 1] != check { throw LabelError("\(name) check digit should be \(check), not \(v[count - 1]).") }
        return body + [check]
    }

    private static let eanL = ["0001101", "0011001", "0010011", "0111101", "0100011", "0110001", "0101111", "0111011", "0110111", "0001011"]
    private static func eanR(_ d: Int) -> String { String(eanL[d].map { $0 == "0" ? "1" : "0" }) }
    private static func eanG(_ d: Int) -> String { String(eanR(d).reversed()) }

    private static func ean13(_ d: [Int]) -> Bitmap {
        let parity = ["LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG", "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL"][d[0]]
        let left = zip(d[1...6], parity).map { $1 == "L" ? eanL[$0] : eanG($0) }.joined()
        return row("101" + left + "01010" + d[7...12].map(eanR).joined() + "101")
    }
    private static func ean8(_ d: [Int]) -> Bitmap {
        row("101" + d[0...3].map { eanL[$0] }.joined() + "01010" + d[4...7].map(eanR).joined() + "101")
    }

    private static func itf(_ s: String) throws -> Bitmap {
        guard s.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw LabelError("ITF only takes digits.") }
        let d = (s.count % 2 == 0 ? s : "0" + s).map { $0.wholeNumberValue! }
        let wide = ["00110", "10001", "01001", "11000", "00101", "10100", "01100", "00011", "10010", "01010"].map(Array.init)
        var out = "1010"
        for i in stride(from: 0, to: d.count, by: 2) {
            for k in 0..<5 {
                out += wide[d[i]][k] == "1" ? "111" : "1"
                out += wide[d[i + 1]][k] == "1" ? "000" : "0"
            }
        }
        return row(out + "11101")
    }

    private static func code39(_ s: String) throws -> Bitmap {
        // Nine elements per character, bar first; 1 = wide.
        let table: [Character: String] = [
            "0": "000110100", "1": "100100001", "2": "001100001", "3": "101100000", "4": "000110001",
            "5": "100110000", "6": "001110000", "7": "000100101", "8": "100100100", "9": "001100100",
            "A": "100001001", "B": "001001001", "C": "101001000", "D": "000011001", "E": "100011000",
            "F": "001011000", "G": "000001101", "H": "100001100", "I": "001001100", "J": "000011100",
            "K": "100000011", "L": "001000011", "M": "101000010", "N": "000010011", "O": "100010010",
            "P": "001010010", "Q": "000000111", "R": "100000110", "S": "001000110", "T": "000010110",
            "U": "110000001", "V": "011000001", "W": "111000000", "X": "010010001", "Y": "110010000",
            "Z": "011010000", "-": "010000101", ".": "110000100", " ": "011000100", "$": "010101000",
            "/": "010100010", "+": "010001010", "%": "000101010", "*": "010010100",
        ]
        let text = s.uppercased()
        guard !text.contains("*") else { throw LabelError("Code 39 data can't contain *.") }
        let parts = try ("*" + text + "*").map { c -> String in
            guard let p = table[c] else { throw LabelError("Code 39 can't encode \"\(c)\".") }
            return p.enumerated().map { i, w in String(repeating: i % 2 == 0 ? "1" : "0", count: w == "1" ? 3 : 1) }.joined()
        }
        return row(parts.joined(separator: "0"))
    }
}
