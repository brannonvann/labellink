import Foundation

public enum CSV {
    /// RFC 4180 with a header row. Tabs work too, so a range pasted from a spreadsheet is fine.
    public static func parse(_ input: String) throws -> [[String: String]] {
        let rows = table(input)
        guard let header = rows.first?.map({ $0.trimmingCharacters(in: .whitespaces) }), rows.count > 1 else {
            throw LabelError("The table needs a header row and at least one more row.")
        }
        guard Set(header.map { $0.lowercased() }).count == header.count else { throw LabelError("Two columns have the same name.") }
        return rows.dropFirst().map { r in
            Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0 < r.count ? r[$0] : "") })
        }
    }

    static func table(_ input: String) -> [[String]] {
        var text = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let first = text.prefix { $0 != "\n" }
        let sep: Character = first.contains("\t") ? "\t" : (first.contains(";") && !first.contains(",") ? ";" : ",")
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        var it = Array(text)[...]
        func endRow() {
            row.append(cell); cell = ""
            if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
            row = []
        }
        while let c = it.popFirst() {
            if quoted {
                if c == "\"" { if it.first == "\"" { cell.append("\""); it.removeFirst() } else { quoted = false } } else { cell.append(c) }
            } else if c == "\"" && cell.isEmpty { quoted = true }
            else if c == sep { row.append(cell); cell = "" }
            else if c == "\n" { endRow() }
            else { cell.append(c) }
        }
        endRow()
        return rows
    }
}

public enum Batch {
    /// One label per row of data.
    public static func merge(_ template: LabelSpec, rows: [[String: String]]) throws -> [LabelSpec] {
        try rows.enumerated().map { i, row in
            do { return try template.filled(with: row) } catch let e as LabelError { throw LabelError("Row \(i + 1): \(e.message)") }
        }
    }

    /// Labels meant by a range such as "Bin 1-20", or nil if the text isn't one.
    public static func range(in text: String) -> [String]? {
        guard let m = text.wholeMatch(of: rangePattern), let from = Int(m.2), let to = Int(m.3), to > from, to - from < PrintJob.maxLabels else { return nil }
        return try? series(from: String(m.1 + m.2), count: to - from + 1)
    }
    private static var rangePattern: Regex<(Substring, Substring, Substring, Substring)> { try! Regex(#"((?:.*[^0-9.,:/-])?)([0-9]{1,9}) ?(?:-|–|\.\.\.?|…| to ) ?([0-9]{1,9})"#) }

    /// Counts up from a text that ends in a number: "Box 09" gives Box 09, Box 10, Box 11.
    public static func series(from text: String, count: Int) throws -> [String] {
        let digits = String(text.reversed().prefix { $0.isASCII && $0.isNumber }.reversed())
        return try sequence(start: digits, count: count).map { text.dropLast(digits.count) + $0["n"]! }
    }

    /// Rows with a running number, for {{n}}: start "007", count 3 gives 007, 008, 009.
    public static func sequence(start: String, count: Int, step: Int = 1) throws -> [[String: String]] {
        guard let first = Int(start), first >= 0 else { throw LabelError("The first number must be a whole number.") }
        guard (1...PrintJob.maxLabels).contains(count) else { throw LabelError("Count must be between 1 and \(PrintJob.maxLabels).") }
        return try (0..<count).map {
            let v = first + $0 * step
            guard v >= 0 else { throw LabelError("The sequence goes below zero.") }
            let s = String(v)
            return ["n": String(repeating: "0", count: max(0, start.count - s.count)) + s]
        }
    }
}

/// Saved label designs: one readable JSON file each.
public struct TemplateStore: Sendable {
    public let directory: URL
    public init(directory: URL = AppPaths.support.appendingPathComponent("Templates")) { self.directory = directory }

    private func url(_ name: String) throws -> URL {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n.count <= 80, !n.hasPrefix("."), !n.contains(where: { "/:\\\0\n".contains($0) }) else {
            throw LabelError("\"\(name)\" can't be used as a template name.")
        }
        return directory.appendingPathComponent(n + ".json")
    }
    public func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    public func load(_ name: String) throws -> LabelSpec {
        guard let data = try? Data(contentsOf: url(name)) else {
            throw LabelError("There is no template \"\(name)\". Saved: \(names().isEmpty ? "none" : names().joined(separator: ", ")).")
        }
        return try LabelJSON.decode(LabelSpec.self, from: data)
    }
    public func save(_ spec: LabelSpec, as name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try LabelJSON.encoder(pretty: true).encode(spec).write(to: url(name), options: .atomic)
    }
    /// Moves the file to the Trash so a mistake can be undone.
    public func delete(_ name: String) throws {
        let u = try url(name)
        guard FileManager.default.fileExists(atPath: u.path) else { throw LabelError("There is no template \"\(name)\".") }
        try FileManager.default.trashItem(at: u, resultingItemURL: nil)
    }
}

public enum AppPaths {
    public static let bundleID = "io.github.brannonvann.labellink"
    public static var support: URL {
        if let p = ProcessInfo.processInfo.environment["LABELLINK_HOME"] { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("labellink")
    }
    public static var socket: URL { support.appendingPathComponent("service.sock") }
}
