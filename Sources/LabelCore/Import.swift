import AppKit
import Foundation
import Vision

/// Rows and columns from a file or the clipboard, in the order they came.
public struct Table: Equatable, Sendable {
    public var columns: [String]
    public var rows: [[String: String]]

    /// Nil if there is no table in the cells: it needs a header and two columns, or it's just a list.
    init?(cells: [[String]]) {
        var names: [String] = []
        guard let header = cells.first, cells.count > 1, header.count > 1 else { return nil }
        for (i, h) in header.enumerated() {
            let base = h.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")
            var name = base.isEmpty ? "Column \(i + 1)" : base, n = 2
            while names.contains(where: { $0.lowercased() == name.lowercased() }) { name = "\(base) \(n)"; n += 1 }
            names.append(name)
        }
        columns = names
        rows = cells.dropFirst().map { r in Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0 < r.count ? r[$0] : "") }) }
            .filter { !$0.values.allSatisfy(\.isEmpty) }
        if rows.isEmpty { return nil }
    }
}

public enum Imported: Equatable, Sendable {
    case table(Table)
    /// One label each.
    case list([String])

    public init(text: String) throws {
        let cells = CSV.table(text)
        // Text with a comma in only some lines is a list, not a table.
        if cells.allSatisfy({ $0.count > 1 }), let t = Table(cells: cells) { self = .table(t) } else {
            try self.init(cells: text.components(separatedBy: .newlines).map { [$0] })
        }
    }

    init(cells: [[String]]) throws {
        if let t = Table(cells: cells) { self = .table(t); return }
        let list = cells.map { $0.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !list.isEmpty else { throw LabelError("There is no text in it.") }
        self = .list(list)
    }

    /// Reads CSV, tab-separated, plain text and Excel files.
    public init(file: URL) throws {
        if file.pathExtension.lowercased() == "xlsx" { try self.init(cells: Spreadsheet.cells(file)); return }
        guard let text = (try? String(contentsOf: file, encoding: .utf8)) ?? (try? String(contentsOf: file, encoding: .isoLatin1)) else {
            throw LabelError("\(file.lastPathComponent) can't be read as text.")
        }
        try self.init(text: text)
    }
}

/// The first sheet of an Excel file.
enum Spreadsheet {
    static let limit = 20_000_000

    static func cells(_ file: URL) throws -> [[String]] {
        guard let sheet = try part(file, "xl/worksheets/sheet1.xml") else { throw LabelError("\(file.lastPathComponent) has no sheet that can be read.") }
        let shared = try part(file, "xl/sharedStrings.xml").map { try strings($0) } ?? []
        let dates = try part(file, "xl/styles.xml").map { try dateStyles($0) } ?? []
        var out: [[String]] = []
        for row in try document(sheet).nodes(forXPath: "//*[local-name()='sheetData']/*[local-name()='row']") {
            var line: [String] = []
            for case let c as XMLElement in row.children ?? [] {
                let column = (c.attribute(forName: "r")?.stringValue ?? "").prefix { $0.isLetter }.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
                let index = column >= 0 ? column : line.count
                guard index < 200 else { continue }
                while line.count <= index { line.append("") }
                line[index] = value(c, shared, dates)
            }
            out.append(line)
            if out.count > 5000 { break }
        }
        let width = out.map(\.count).max() ?? 0
        return out.filter { !$0.allSatisfy(\.isEmpty) }.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    private static func value(_ c: XMLElement, _ shared: [String], _ dates: [Bool]) -> String {
        func child(_ n: String) -> String { (c.children ?? []).first { $0.localName == n }?.stringValue ?? "" }
        let v = child("v")
        switch c.attribute(forName: "t")?.stringValue {
        case "s": return Int(v).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? ""
        case "inlineStr": return child("is")
        case "b": return v == "1" ? "Yes" : "No"
        case "str", "e": return v
        default:
            guard let n = Double(v) else { return v }
            if let s = c.attribute(forName: "s")?.stringValue.flatMap(Int.init), dates.indices.contains(s), dates[s] {
                // Day 25569 is 1 January 1970.
                var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
                style.timeZone = TimeZone(identifier: "UTC")!
                return Date(timeIntervalSince1970: (n - 25569) * 86400).formatted(style)
            }
            return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        }
    }

    private static func strings(_ d: Data) throws -> [String] {
        try document(d).nodes(forXPath: "/*/*[local-name()='si']").map { si in
            try si.nodes(forXPath: ".//*[local-name()='t'][not(ancestor::*[local-name()='rPh'])]").map { $0.stringValue ?? "" }.joined()
        }
    }

    /// Which cell styles show a number as a date.
    private static func dateStyles(_ d: Data) throws -> [Bool] {
        let doc = try document(d)
        var custom: [Int: Bool] = [:]
        for case let f as XMLElement in try doc.nodes(forXPath: "//*[local-name()='numFmt']") {
            guard let id = f.attribute(forName: "numFmtId")?.stringValue.flatMap(Int.init), let code = f.attribute(forName: "formatCode")?.stringValue else { continue }
            custom[id] = code.lowercased().contains("yy") || code.lowercased().contains("d")  && code.lowercased().contains("m")
        }
        return try doc.nodes(forXPath: "//*[local-name()='cellXfs']/*[local-name()='xf']").map {
            let id = ($0 as? XMLElement)?.attribute(forName: "numFmtId")?.stringValue.flatMap(Int.init) ?? 0
            return (14...17).contains(id) || id == 22 || custom[id] == true
        }
    }

    private static func document(_ d: Data) throws -> XMLDocument { try XMLDocument(data: d, options: [.nodeLoadExternalEntitiesNever]) }

    /// An .xlsx is a zip file; macOS comes with unzip.
    private static func part(_ file: URL, _ name: String) throws -> Data? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", file.path, name]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run()
        var data = Data()
        while let chunk = try out.fileHandleForReading.read(upToCount: 1 << 20), !chunk.isEmpty {
            data += chunk
            if data.count > limit { p.terminate(); throw LabelError("\(file.lastPathComponent) is too big.") }
        }
        p.waitUntilExit()
        return data.isEmpty ? nil : data
    }
}

/// Reads the lines in a photo or screenshot. Runs on this Mac; nothing is sent anywhere.
public enum TextReader {
    public static func lines(in image: CGImage) throws -> [String] {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([r])
        let found = (r.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }.compactMap { $0.topCandidates(1).first?.string }
        // Bullets and tick boxes belong to the list, not the label.
        return found.map { $0.replacing(try! Regex(#"^\s*(?:[-–•*·○□☐]|\d{1,2}[.)])\s+"#), with: "").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension Symbols {
    private static let words: [(String, String)] = [
        ("⚠", "warning caution danger fragile hot careful"), ("⚡", "power electric electricity volt voltage charger charging battery batteries breaker fuse"),
        ("♥", "love heart favorite favourite"), ("★", "star best special important"), ("☎", "phone telephone call"), ("✉", "mail letters post stamps envelopes"),
        ("✂", "scissors craft crafts sewing"), ("☀", "summer sun sunscreen outdoor"), ("❄", "winter freezer frozen cold ice snow"),
        ("♻", "recycle recycling recyclable"), ("⚙", "parts gears machine motor settings"), ("⌂", "home house"), ("☕", "coffee tea mugs"),
        ("♫", "music audio speaker speakers sound"), ("☂", "umbrella rain"), ("✈", "travel flight airplane passport passports"),
        ("⚓", "boat marine sailing"), ("☠", "poison toxic"), ("⚒", "tools tool hammer workshop"), ("☢", "radiation radioactive"), ("☣", "biohazard"),
        ("⚕", "medicine medical meds first-aid pharmacy"), ("✓", "done checked approved"),
    ]
    /// A symbol that goes with something in the text.
    public static func suggestion(for text: String) -> String? {
        let typed = Set(text.lowercased().split { !$0.isLetter && $0 != "-" }.map(String.init))
        return words.first { !typed.isDisjoint(with: $0.1.split(separator: " ").map(String.init)) }.map { $0.0 + "\u{FE0E}" }
    }
}
