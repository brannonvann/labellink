import Foundation

/// Byte-level commands for Epson LabelWorks "command level 1" printers (LW-600P).
/// See docs/PROTOCOL.md for where each command comes from and what was checked on hardware.
public enum LWProtocol {
    static let esc: UInt8 = 0x1B

    /// `1B 7B <len> <cmd> <params> <sum> 7D`; len counts cmd through 7D.
    public static func frame(_ command: Character, _ params: [UInt8] = []) -> [UInt8] {
        precondition(params.count <= 252, "LW frame too long")
        let cmd = command.asciiValue!
        let sum = params.reduce(cmd) { $0 &+ $1 }
        return [esc, 0x7B, UInt8(params.count + 3), cmd] + params + [sum, 0x7D]
    }

    public static let requestStatus = frame("Q", [0, 0])
    public static let endJob = frame("@")
    public static let formFeed: [UInt8] = [0x0C]
    public static func feed(cut: Bool) -> [UInt8] { frame("+", [cut ? 1 : 0]) }

    static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    static func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16((v >> 16) & 0xFFFF) }

    public static func jobSetup(cut: CutMode, density: Int, trimLead: Bool = false, rawCut: [UInt8]? = nil) -> [UInt8] {
        // Cut off the blank lead, cut between labels, cut at the end, always 1.
        let lead: UInt8 = trimLead ? 1 : 0
        let cutBytes: [UInt8]
        switch cut {
        case .each: cutBytes = [lead, 1, 1, 1]
        case .end, .strip: cutBytes = [lead, 0, 1, 1]
        case .none: cutBytes = [0, 0, 0, 0]
        }
        return endJob + frame("{", [0, 0, 0x53, 0x54]) + frame("C", rawCut ?? cutBytes)
            + frame("D", [UInt8(min(5, max(-5, density)) + 5)]) + frame("G")
    }

    /// One label: page setup, one raster record per dot column, form feed.
    /// The first record sent is the right-hand end of the label.
    public static func page(_ bitmap: Bitmap) -> [UInt8] {
        let n = bitmap.height
        let rowBytes = (n + 7) / 8
        let header: [UInt8] = [esc, 0x2E, 0, 0, 0, 1] + le16(n)
        var out = frame("L", le32(bitmap.width)) + frame("T", le16(0))
        out.reserveCapacity(out.count + bitmap.width * (rowBytes + header.count) + 1)
        for x in stride(from: bitmap.width - 1, through: 0, by: -1) {
            out += header
            var row = [UInt8](repeating: 0, count: rowBytes)
            for y in 0..<n where bitmap[x, y] { row[y / 8] |= 0x80 >> UInt8(y % 8) }
            out += row
        }
        return out + formFeed
    }
}

public enum CutMode: String, Codable, CaseIterable, Sendable {
    /// Cut after every label.
    case each
    /// One strip, cut once after the last label.
    case end
    /// One strip with dashed lines to cut along with scissors. The only way to get labels under 20 mm.
    case strip
    /// Do not cut.
    case none
}

public struct PrinterStatus: Codable, Equatable, Sendable {
    public var stateCode: Int
    public var state: String
    public var errorCode: Int
    public var error: String?
    public var tapeCode: Int
    public var tapeMm: Int?
    public var raw: String

    public var isBusy: Bool { [0x01, 0x02, 0x03, 0x11, 0x12].contains(stateCode) }
    public var isReady: Bool { errorCode == 0 && [0x00, 0x04, 0x05].contains(stateCode) && tapeMm != nil }

    static let states: [Int: String] = [
        0x00: "idle", 0x01: "feeding", 0x02: "printing", 0x03: "receiving data",
        0x04: "feed finished", 0x05: "print finished", 0x10: "demo printing",
        0x11: "feeding", 0x12: "printing", 0x13: "updating firmware",
    ]
    static let errors: [Int: String] = [
        0x01: "cutter error", 0x06: "no tape cartridge", 0x15: "print head too hot",
        0x20: "cancelled on the printer", 0x21: "cover open", 0x22: "low battery",
        0x23: "cancelled by power off", 0x24: "tape eject error", 0x30: "tape feed error",
        0x40: "ink ribbon slack", 0x41: "ink ribbon short", 0x42: "end of tape",
        0x43: "label cut error", 0x44: "temperature error", 0x5C: "stopped by auto power off",
        0x5D: "stopped by power supply change",
    ]
    static let tapes: [Int: Int] = [0x0B: 4, 0x01: 6, 0x02: 9, 0x03: 12, 0x04: 18, 0x05: 24, 0x06: 36]

    public var isBatteryLow: Bool { errorCode == 0x22 }

    /// Parses the newest complete report (`@BDC ST\r\nST:00;ER:00;…;\xFF`) in a receive buffer.
    public static func parseLast(in buffer: [UInt8]) -> PrinterStatus? {
        guard let end = buffer.lastIndex(of: 0xFF),
              let start = buffer[..<end].lastIndex(of: 0x40) else { return nil }
        let text = String(decoding: buffer[start..<end], as: UTF8.self)
        var fields: [String: Int] = [:]
        for part in text.split(whereSeparator: { ";\r\n".contains($0) }) {
            let kv = part.split(separator: ":")
            if kv.count == 2, let v = Int(kv[1], radix: 16) { fields[String(kv[0])] = v }
        }
        guard let st = fields["ST"], let er = fields["ER"], let tw = fields["TW"] else { return nil }
        // 0x51…0x5B carry the same widths as 0x01…0x0B.
        let width = tapes[tw] ?? ((0x51...0x5B).contains(tw) ? tapes[tw - 0x50] : nil)
        return PrinterStatus(
            stateCode: st, state: states[st] ?? String(format: "unknown (0x%02X)", st), errorCode: er,
            error: er == 0 ? nil : errors[er] ?? String(format: "unknown error 0x%02X", er),
            tapeCode: tw, tapeMm: width, raw: text.replacingOccurrences(of: "\r\n", with: " "))
    }
}

extension PrinterStatus {
    /// The answer to the USB status request: length, state, error and tape code, with the same codes as over Bluetooth.
    public init?(usb b: [UInt8]) {
        guard b.count >= 4 else { return nil }
        let raw = String(format: "ST:%02X;ER:%02X;TW:%02X;", b[1], b[2], b[3])
        guard let s = Self.parseLast(in: Array("@BDC ST\r\n\(raw)".utf8) + [0xFF]) else { return nil }
        self = s
    }
}

public enum Printers {
    /// Bluetooth names (or parts of them) of models known to work. See docs/NEW-PRINTER.md before adding one.
    public static let supported = ["LW-600P"]
}

/// What to do with the blank tape between print head and cutter, which every new job starts with.
public enum Lead: String, Codable, CaseIterable, Sendable {
    /// Make it part of the first label: the same blank at both ends.
    case even
    /// Leave it at the right end only. Uses the least tape.
    case right
    /// Cut it off as a loose piece, as Epson's software does.
    case cut
}

/// Printable area of each tape on a 180 dpi head.
public enum Tape {
    public static let dpi = 180.0
    /// Distance from print head to cutter: 8.5 mm.
    public static let leadDots = 60
    public static var leadMm: Double { mm(fromDots: leadDots) }
    public static let widths = [6, 9, 12, 18, 24]
    static let dots = [6: 36, 9: 54, 12: 72, 18: 108, 24: 128]
    public static func printableDots(_ mm: Int) -> Int? { dots[mm] }
    public static func dots(fromMm mm: Double) -> Int { Int((mm * dpi / 25.4).rounded()) }
    public static func mm(fromDots d: Int) -> Double { Double(d) * 25.4 / dpi }
}
