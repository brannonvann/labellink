import Foundation

public struct LabelError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A piece of a label. Elements are laid out left to right; `stack` puts its children top to bottom.
public struct Element: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case text, qr, barcode, image, space, line, row, stack
    }
    public enum Align: String, Codable, CaseIterable, Sendable { case left, center, right }

    public var type: Kind
    /// Text to print; "\n" starts a new line. Emoji are allowed.
    public var text: String?
    public var font: String?
    public var bold: Bool?
    public var italic: Bool?
    public var underline: Bool?
    /// Line height in mm. Without it the text fills the tape.
    public var sizeMm: Double?
    public var align: Align?
    /// White on black.
    public var inverted: Bool?
    /// Clockwise degrees: 0, 90, 180 or 270.
    public var rotate: Int?
    /// Content of a QR code or barcode.
    public var data: String?
    public var symbology: Barcode.Symbology?
    /// QR error correction: L, M, Q or H.
    public var correction: String?
    /// Print the barcode's value underneath it.
    public var showText: Bool?
    /// Width of the narrowest bar in printer dots (default 2).
    public var moduleDots: Int?
    /// Path of an image file.
    public var path: String?
    /// Image as base64, instead of `path`.
    public var imageBase64: String?
    /// Simulate grey with dots (photos) instead of a hard black/white cut (logos).
    public var dither: Bool?
    /// Length of a `space`.
    public var mm: Double?
    /// Share of the height inside a `stack` (default 1).
    public var weight: Double?
    public var elements: [Element]?

    public init(type: Kind) { self.type = type }

    public static func text(_ s: String, bold: Bool = false) -> Element {
        var e = Element(type: .text); e.text = s; if bold { e.bold = true }; return e
    }
    public static func qr(_ s: String) -> Element { var e = Element(type: .qr); e.data = s; return e }
    public static func barcode(_ s: String, _ symbology: Barcode.Symbology = .code128) -> Element {
        var e = Element(type: .barcode); e.data = s; e.symbology = symbology; return e
    }

    /// Applies `f` to every user-visible string, for {{field}} substitution.
    func mapStrings(_ f: (String) throws -> String) rethrows -> Element {
        var e = self
        e.text = try text.map(f); e.data = try data.map(f); e.path = try path.map(f)
        e.elements = try elements?.map { try $0.mapStrings(f) }
        return e
    }
    func visitStrings(_ f: (String) -> Void) {
        [text, data, path].compactMap { $0 }.forEach(f)
        elements?.forEach { $0.visitStrings(f) }
    }
}

public struct LabelSpec: Codable, Hashable, Sendable {
    public enum Border: String, Codable, CaseIterable, Sendable { case none, line, thick, rounded, double }

    public var elements: [Element]
    /// Blank tape at the left and right end (default 2).
    public var marginMm: Double?
    /// Space between elements (default 2).
    public var gapMm: Double?
    /// Exact label length. Text shrinks to fit.
    public var lengthMm: Double?
    public var minLengthMm: Double?
    /// Where content sits when the label is longer than it needs to be.
    public var align: Element.Align?
    public var border: Border?
    public var inverted: Bool?
    /// Mirror image, for transfer or window tape.
    public var mirror: Bool?
    public var rotate180: Bool?
    /// How the label goes on something round or thin. Without it, the label lies flat.
    public enum Shape: String, Codable, CaseIterable, Sendable {
        /// Round a cable, stuck to itself: the content on both halves, and a gap for the cable.
        case flag
        /// Flat round a cable: the content along the cable, again and again.
        case wrap
        /// Over the edge of a page or folder: the content on both sides, and ends that stick.
        case tab
        public var isForCables: Bool { self != .tab }
    }
    public var shape: Shape?
    /// Thickness of the cable for a flag or a wrap (default 6). A row can set its own with a value named `cable_mm`.
    public var cableMm: Double?
    /// Exact blank for the cable in a flag, instead of one worked out from `cableMm`.
    public var flagWrapMm: Double?

    public static let cableKey = "cable_mm"
    public static let defaultCableMm = 6.0
    /// The shape, also for older designs that only have a gap.
    public var mount: Shape? { shape ?? (flagWrapMm == nil ? nil : .flag) }
    /// The tape between the halves of a flag: once round the cable, and a little room to pinch it shut.
    var foldMm: Double {
        switch mount {
        case .flag: flagWrapMm ?? .pi * (cableMm ?? Self.defaultCableMm) + 3
        case .tab: 3
        case .wrap, nil: 0
        }
    }
    public var copies: Int?

    public init(_ elements: [Element]) { self.elements = elements }

    /// The {{fields}} used in this label, in order of first use.
    public var fields: [String] {
        var out: [String] = []
        for e in elements {
            e.visitStrings { s in
                for m in s.matches(of: Self.field) {
                    let n = String(m.1).trimmingCharacters(in: .whitespaces)
                    if !out.contains(n) { out.append(n) }
                }
            }
        }
        return out
    }

    /// Characters with a meaning in a Wi-Fi code.
    static var wifiSpecial: Regex<Substring> { try! Regex(#"[\\;,:"]"#) }
    static var field: Regex<(Substring, Substring)> { try! Regex(#"\{\{([^{}]+)\}\}"#) }

    /// Fills {{field}} placeholders; an unknown field is an error so a bad label is never printed.
    public func filled(with values: [String: String]) throws -> LabelSpec {
        let byName = Dictionary(values.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        var out = self
        if mount?.isForCables == true, let v = byName[Self.cableKey], !v.isEmpty {
            guard let mm = Double(v) else { throw LabelError("\(Self.cableKey) must be a number, not \"\(v)\".") }
            (out.cableMm, out.flagWrapMm) = (mm, nil)
        }
        out.elements = try elements.map {
            try $0.mapStrings { s in
                let isWiFi = s.hasPrefix("WIFI:")
                let out = try s.replacing(Self.field) { m in
                    let n = String(m.1).trimmingCharacters(in: .whitespaces)
                    guard let v = byName[n.lowercased()] else {
                        throw LabelError("No value for {{\(n)}}. Available: \(values.keys.sorted().joined(separator: ", "))")
                    }
                    return isWiFi ? v.replacing(Self.wifiSpecial) { "\\\($0.output)" } : v
                }
                // Phones need to be told when a network is open.
                return isWiFi && out.contains(";P:;") ? out.replacingOccurrences(of: "WIFI:T:WPA;", with: "WIFI:T:nopass;") : out
            }
        }
        // A row may leave a field blank; that part is then left out of its label.
        func prune(_ list: [Element], _ originals: [Element]) -> [Element] {
            zip(list, originals).compactMap { e, original in
                if e.text == "" && original.text != "" || e.data == "" && original.data != "" || e.path == "" && original.path != "" { return nil }
                guard let kids = e.elements, let before = original.elements else { return e }
                var c = e
                c.elements = prune(kids, before)
                return c.elements!.isEmpty && !before.isEmpty ? nil : c
            }
        }
        out.elements = prune(out.elements, elements)
        if out.elements.isEmpty && !elements.isEmpty { throw LabelError("Every field is blank.") }
        return out
    }
}

/// Labels printed as one job, so the blank lead at the start is only spent once.
public struct PrintJob: Codable, Equatable, Sendable {
    public static let maxLabels = 200
    public var labels: [LabelSpec]
    public var cut: CutMode?
    /// -5 (light) to 5 (dark).
    public var density: Int?
    /// Refuse to print unless this tape is loaded.
    public var tapeMm: Int?
    public var lead: Lead?
    /// Leave the last label in the printer; the next print pushes it out, so no blank tape is used between jobs.
    public var hold: Bool?
    public var rawCut: [UInt8]?

    public init(labels: [LabelSpec], cut: CutMode? = nil, density: Int? = nil, tapeMm: Int? = nil) {
        self.labels = labels; self.cut = cut; self.density = density; self.tapeMm = tapeMm
    }

    /// Labels with copies expanded.
    public func expanded() throws -> [LabelSpec] {
        guard !labels.isEmpty else { throw LabelError("There are no labels to print.") }
        if let d = density, !(-5...5).contains(d) { throw LabelError("Density must be between -5 and 5.") }
        var total = 0
        for l in labels {
            let n = l.copies ?? 1
            guard (1...Self.maxLabels).contains(n) else { throw LabelError("Copies must be between 1 and \(Self.maxLabels).") }
            total += n
        }
        guard total <= Self.maxLabels else { throw LabelError("\(total) labels is over the limit of \(Self.maxLabels) per job.") }
        return labels.flatMap { Array(repeating: $0, count: $0.copies ?? 1) }
    }
}

public enum LabelJSON {
    public static func decoder() -> JSONDecoder { let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d }
    public static func encoder(pretty: Bool = false) -> JSONEncoder {
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.withoutEscapingSlashes]
        return e
    }
    /// Decodes with a message that names the offending field.
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try decoder().decode(type, from: data) } catch let e as DecodingError {
            func at(_ c: DecodingError.Context) -> String { c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".") }
            switch e {
            case .keyNotFound(let k, let c): throw LabelError("Missing \"\(k.stringValue)\" at \(at(c)).")
            case .typeMismatch(_, let c), .valueNotFound(_, let c): throw LabelError("Wrong type at \(at(c)): \(c.debugDescription)")
            case .dataCorrupted(let c): throw LabelError("Invalid value at \(at(c)): \(c.debugDescription)")
            @unknown default: throw LabelError("Invalid JSON: \(e)")
            }
        }
    }
}
