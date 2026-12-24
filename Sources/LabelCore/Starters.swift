import Foundation

/// A ready-made design, shown by picture.
public struct Starter: Sendable, Identifiable {
    public var id: String { title }
    public let title: String
    public let design: LabelSpec
    /// Shown until something is typed.
    public let sample: [String: String]
    /// Filled in on every new label.
    public let defaults: [String: String]

    public init(title: String, design: LabelSpec, sample: [String: String], defaults: [String: String] = [:]) {
        self.title = title; self.design = design; self.sample = sample; self.defaults = defaults
    }

    public static func all(today: Date = Date()) -> [Starter] {
        func spec(_ e: [Element], _ f: (inout LabelSpec) -> Void = { _ in }) -> LabelSpec { var s = LabelSpec(e); f(&s); return s }
        func stack(_ top: String, _ bottom: String) -> Element {
            var t = Element.text(top, bold: true), e = Element(type: .stack)
            t.weight = 1.5
            e.elements = [t, .text(bottom)]
            return e
        }
        var wifi = Element.qr("WIFI:T:WPA;S:{{Network}};P:{{Password}};;")
        wifi.correction = "L" // keeps the dots as large as possible
        let date = today.formatted(date: .abbreviated, time: .omitted)
        return [
            Starter(title: "Text", design: spec([.text("{{Text}}")]), sample: ["Text": "Kitchen"]),
            Starter(title: "Bin", design: spec([.qr("{{QR code}}"), .text("{{Text}}", bold: true)]) { $0.border = .rounded },
                    sample: ["Text": "Cables", "QR code": "BIN-01"]),
            Starter(title: "Numbered", design: spec([.qr("{{Text}}"), .text("{{Text}}", bold: true)]), sample: ["Text": "Box 1-20"]),
            Starter(title: "Cable", design: spec([.text("{{Text}}")]) { $0.shape = .flag }, sample: ["Text": "TV"]),
            Starter(title: "Folder", design: spec([.text("{{Text}}", bold: true)]) { $0.lengthMm = 80 }, sample: ["Text": "Taxes"]),
            Starter(title: "Tab", design: spec([.text("{{Text}}", bold: true)]) { $0.shape = .tab }, sample: ["Text": "2026"]),
            Starter(title: "Wi-Fi", design: spec([wifi, stack("{{Network}}", "{{Password}}")]),
                    sample: ["Network": "Home", "Password": "password"]),
            Starter(title: "Food", design: spec([stack("{{Text}}", "{{Date}}")]), sample: ["Text": "Soup", "Date": date], defaults: ["Date": date]),
            Starter(title: "Barcode", design: spec([.barcode("{{Barcode}}")]), sample: ["Barcode": "A-0042"]),
            Starter(title: "Warning", design: spec([.text("⚠\u{FE0E}"), .text("{{Text}}", bold: true)]) { $0.border = .thick }, sample: ["Text": "Hot"]),
        ]
    }
}

/// Signs that print in solid black. The variation selector keeps macOS from swapping in a colour emoji.
public enum Symbols {
    public static let all = "⚠⚡★♥✓✕☎✉✂☀❄♻⚙⌂➜←↑→↓☢☣⚕☕♫⚑☂✈⚓☠⚒♿⏻".map { "\($0)\u{FE0E}" }
}

/// A design with its labels. Used for what was printed lately, to bring back with one click.
public struct Recent: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable {
        public var values: [String: String]
        public var copies: Int
        public init(values: [String: String], copies: Int) { self.values = values; self.copies = copies }
    }
    public var design: LabelSpec
    public var rows: [Row]
    public init(design: LabelSpec, rows: [Row]) { self.design = design; self.rows = rows }
    var isWiFi: Bool { design.elements.contains { $0.data?.hasPrefix("WIFI:") == true } }
}

public struct RecentStore: Sendable {
    public static let limit = 12
    let url: URL
    public init(url: URL = AppPaths.support.appendingPathComponent("recent.json")) { self.url = url }

    public func load() -> [Recent] { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Recent].self, from: $0) } ?? [] }

    /// Newest first. Wi-Fi labels are skipped, so no password is written to disk.
    public func add(_ r: Recent) throws {
        guard !r.isWiFi else { return }
        try save([r] + load().filter { $0 != r }.prefix(Self.limit - 1))
    }
    public func remove(_ r: Recent) throws { try save(load().filter { $0 != r }) }

    /// The labels in the window, so closing the app loses nothing. Wi-Fi labels clear it instead.
    public func saveDraft(_ r: Recent) throws { try save(r.isWiFi ? [] : [r]) }

    private func save(_ list: [Recent]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
