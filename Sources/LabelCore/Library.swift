import CryptoKit
import Foundation

/// A set of labels that is kept by itself from the first letter typed, with what is needed to carry on where it was left.
public struct Kept: Codable, Identifiable, Equatable, Sendable {
    public struct Content: Codable, Equatable, Sendable {
        public var design: LabelSpec
        public var rows: [Recent.Row]
        /// Columns of an imported table that aren't all on the label.
        public var columns: [String]?
        public var sample: [String: String]?
        public var defaults: [String: String]?
        public var finish: String?
        public var density: Int?
        public init(design: LabelSpec, rows: [Recent.Row]) { self.design = design; self.rows = rows }
        public init(_ r: Recent) { self.init(design: r.design, rows: r.rows) }

        public var isBlank: Bool { !design.fields.isEmpty && !rows.contains { !text($0).isEmpty } }
        public func hasSameLabels(as o: Content) -> Bool { design == o.design && rows == o.rows }

        /// The fields with words come before codes.
        private var fieldsByWords: [String] {
            func words(_ l: [Element]) -> [Element] { l.flatMap { $0.type == .text ? [$0] : words($0.elements ?? []) } }
            let first = LabelSpec(words(design.elements)).fields
            return first + design.fields.filter { !first.contains($0) }
        }
        private func text(_ r: Recent.Row) -> String {
            fieldsByWords.lazy.compactMap { r.values[$0] }.first { !$0.isEmpty }?.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
        }
        /// What each label says, in short.
        public var texts: [String] { rows.map(text).filter { !$0.isEmpty } }
        /// A name made from the labels: "110 … 115", or "Salt, Pepper".
        public var title: String {
            var t = texts
            if t.isEmpty {
                func words(_ l: [Element]) -> [String] { l.flatMap { $0.type == .text ? [$0.text ?? ""] : words($0.elements ?? []) } }
                t = design.fields.isEmpty ? words(design.elements).filter { !$0.isEmpty } : []
            } else if t.count > 2, Batch.next(after: t) != nil { return "\(t[0]) … \(t[t.count - 1])" }
            return String(t.prefix(8).joined(separator: ", ").prefix(80))
        }
    }
    /// How the labels were at some time: when they were printed, or before a later change.
    public struct Version: Codable, Equatable, Sendable {
        public var date: Date, content: Content
        public var isPrinted: Bool?
    }
    /// A copy the person saved in a place of their own.
    public struct File: Codable, Equatable, Sendable {
        public var path: String
        /// Finds the file again after it's moved or renamed.
        public var bookmark: Data?
        /// The file's own date when it was last read or written here.
        public var fileDate: Date
        public var saved: Date

        public init(_ u: URL) {
            path = u.path
            bookmark = try? u.bookmarkData()
            fileDate = File.date(u) ?? .distantPast
            saved = Date()
        }
        public static func date(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        /// Where the file is now. Nil if it's gone or in the Trash.
        public var url: URL? {
            var stale = false
            let moved = bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale) }
            return [moved, URL(fileURLWithPath: path)].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) && !$0.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" } }
        }
    }

    public var id: UUID
    /// Only if the person gave one; otherwise the labels name it.
    public var name: String?
    public var content: Content
    public var versions: [Version]?
    public var created: Date
    public var modified: Date
    public var printed: Date?
    public var isPinned: Bool?
    public var deleted: Date?
    public var file: File?

    public init(id: UUID = UUID(), name: String? = nil, content: Content, date: Date = Date()) {
        self.id = id; self.name = name; self.content = content; created = date; modified = date
    }
    public var title: String { name ?? content.title }
    public var lastUsed: Date { max(modified, printed ?? .distantPast) }
    public var isFileOld: Bool { file.map { modified > $0.saved } ?? false }

    public static let maxVersions = 30
    /// Remembers how the labels are now, unless nothing is different from last time.
    public mutating func keepVersion(printed: Bool = false, date: Date = Date()) {
        guard !content.isBlank else { return }
        var l = versions ?? []
        let old = l.firstIndex { $0.content.hasSameLabels(as: content) }.map { l.remove(at: $0) }
        l.append(Version(date: date, content: content, isPrinted: printed || old?.isPrinted == true ? true : nil))
        versions = Array(l.suffix(Self.maxVersions))
    }
    /// Every word in it, for searching.
    public func matches(_ search: String) -> Bool {
        let hay = ([title] + content.rows.flatMap(\.values.values) + content.design.elements.flatMap { [$0.text, $0.data].compactMap { $0 } }).joined(separator: "\n")
        return search.split(separator: " ").allSatisfy { hay.localizedStandardContains($0) }
    }

    /// Without Wi-Fi passwords, which are never written to disk by themselves.
    var withoutPasswords: Kept {
        var k = self
        k.content = Self.withoutPasswords(content)
        k.versions = versions?.map { var v = $0; v.content = Self.withoutPasswords($0.content); return v }
        return k
    }
    private static func withoutPasswords(_ c: Content) -> Content {
        var secrets: Set<String> = [], wifi: [String] = []
        for e in c.design.elements { e.visitStrings { if $0.hasPrefix("WIFI:") { wifi.append($0) } } }
        for r in c.rows { wifi += r.values.values.filter { $0.hasPrefix("WIFI:") } }
        guard !wifi.isEmpty else { return c }
        for w in wifi {
            guard let m = w.firstMatch(of: #/;P:((?:\\.|[^;\\])*)/#) else { continue }
            let p = String(m.1), f = LabelSpec([.text(p)]).fields
            if f.isEmpty { secrets.insert(p); secrets.insert(p.replacing(#/\\(.)/#) { $0.1 }) } else { for r in c.rows { for n in f { if let v = r.values[n] { secrets.insert(v) } } } }
        }
        secrets.remove("")
        func clean(_ s: String) -> String { secrets.contains(s) ? "" : s.hasPrefix("WIFI:") ? secrets.reduce(s) { a, p in a.replacingOccurrences(of: ";P:\(p);", with: ";P:;") } : s }
        var out = c
        out.design.elements = c.design.elements.map { $0.mapStrings(clean) }
        out.rows = c.rows.map { .init(values: $0.values.mapValues(clean), copies: $0.copies) }
        return out
    }
}

/// Everything that was ever made, one file per set.
public struct LabelLibrary: Sendable {
    public let directory: URL
    /// Deleted labels can be brought back this long.
    public static let trashDays = 30.0

    public init(directory: URL = AppPaths.support.appendingPathComponent("Labels")) { self.directory = directory }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    public func ids() -> Set<UUID> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".json") }.compactMap { UUID(uuidString: String($0.dropLast(5))) })
    }
    public func read(_ id: UUID) -> Kept? { (try? Data(contentsOf: url(id))).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }
    public func load() -> [Kept] {
        try? prepare()
        return ids().compactMap(read)
    }
    public func save(_ k: Kept) throws {
        try prepare()
        try JSONEncoder().encode(k.withoutPasswords).write(to: url(k.id), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(k.id).path)
    }
    public func remove(_ id: UUID) throws { try FileManager.default.removeItem(at: url(id)) }

    /// Makes the folder. The first time, what earlier versions kept moves in; their files stay where they are.
    public func prepare() throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: directory.path) else { return }
        let support = directory.deletingLastPathComponent()
        try fm.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let new = LabelLibrary(directory: support.appendingPathComponent("Labels-" + UUID().uuidString))
        try fm.createDirectory(at: new.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var seen: [Recent] = []
        for (name, isPrinted) in [("draft.json", false), ("recent.json", true)] {
            let u = support.appendingPathComponent(name), date = Kept.File.date(u) ?? Date()
            guard let data = try? Data(contentsOf: u), let l = try? JSONDecoder().decode([Recent].self, from: data) else { continue }
            for (i, r) in l.enumerated() where !seen.contains(r) {
                seen.append(r)
                var k = Kept(content: .init(r), date: date.addingTimeInterval(Double(-i) - (isPrinted ? 1 : 0)))
                if isPrinted { k.printed = k.modified }
                if !k.content.isBlank { try new.save(k) }
            }
        }
        do { try fm.moveItem(at: new.directory, to: directory) } catch {
            try? fm.removeItem(at: new.directory)
            // Another labellink was first.
            guard fm.fileExists(atPath: directory.path) else { throw error }
        }
    }

    /// Kept labels by name or by the start of their id; the one used last wins.
    public func find(_ name: String) throws -> Kept {
        let l = load().filter { $0.deleted == nil }.sorted { $0.lastUsed > $1.lastUsed }
        let n = name.trimmingCharacters(in: .whitespaces)
        if let k = l.first(where: { $0.title.localizedCaseInsensitiveCompare(n) == .orderedSame }) ?? (n.count >= 8 ? l.first { $0.id.uuidString.lowercased().hasPrefix(n.lowercased()) } : nil) { return k }
        let near = l.filter { $0.matches(n) }
        if near.count == 1 { return near[0] }
        throw LabelError(near.isEmpty ? "There are no kept labels \"\(name)\"." : "Several kept labels match \"\(name)\": \(near.prefix(10).map { "\($0.title) (\($0.shortID))" }.joined(separator: "; ")).")
    }

    /// A copy of a picture, so the labels still work when the original is moved.
    public func adopt(_ picture: URL) throws -> URL {
        let dir = directory.deletingLastPathComponent().appendingPathComponent("Pictures")
        guard picture.deletingLastPathComponent().standardizedFileURL.path != dir.standardizedFileURL.path else { return picture }
        let data = try Data(contentsOf: picture)
        let name = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        let to = dir.appendingPathComponent(picture.pathExtension.isEmpty ? name : name + "." + picture.pathExtension)
        if !FileManager.default.fileExists(atPath: to.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: to, options: .atomic)
        }
        return to
    }
    public func adoptingPictures(_ d: LabelSpec) -> LabelSpec {
        func adopt(_ e: Element) -> Element {
            var e = e
            if let p = e.path, !p.contains("{{"), let u = try? self.adopt(URL(fileURLWithPath: (p as NSString).expandingTildeInPath)) { e.path = u.path }
            e.elements = e.elements?.map(adopt)
            return e
        }
        var d = d; d.elements = d.elements.map(adopt); return d
    }
}

extension Kept { public var shortID: String { String(id.uuidString.prefix(8)).lowercased() } }

extension Recent {
    /// Finished labels as sets that can be edited: labels that look alike become one design with a list.
    public static func sets(from labels: [LabelSpec]) -> [Recent] {
        var order: [LabelSpec] = [], groups: [LabelSpec: [LabelSpec]] = [:]
        for l in labels {
            var shape = l
            shape.copies = nil; shape.cableMm = nil
            shape.elements = l.elements.map { $0.mapStrings { _ in "" } }
            if groups[shape] == nil { order.append(shape) }
            groups[shape, default: []].append(l)
        }
        return order.map { shape in
            let l = groups[shape]!
            // Strings in the order they are visited; what differs, or is text, becomes a field.
            let strings = l.map { s in var out: [String] = []; s.elements.forEach { $0.visitStrings { out.append($0) } }; return out }
            var design = l[0], rows = l.map { Row(values: $0.mount?.isForCables == true ? $0.cableMm.map { [LabelSpec.cableKey: $0.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX")))] } ?? [:] : [:], copies: $0.copies ?? 1) }
            design.copies = nil
            var names: [Int: String] = [:], n = 0
            func name(_ e: Element) -> Element {
                var e = e
                func field(_ s: String, _ title: String, always: Bool) -> String {
                    defer { n += 1 }
                    let all = strings.map { $0[n] }
                    guard Set(all).count > 1 || always && !Symbols.all.contains(s) else { return s }
                    // The same words in two places, such as a code and its text, are typed once.
                    if let i = names.keys.sorted().first(where: { i in strings.allSatisfy { $0[i] == $0[n] } }) { return "{{\(names[i]!)}}" }
                    var t = title, k = 2
                    while names.values.contains(t) { t = "\(title) \(k)"; k += 1 }
                    names[n] = t
                    for r in rows.indices { rows[r].values[t] = all[r] }
                    return "{{\(t)}}"
                }
                e.text = e.text.map { field($0, "Text", always: true) }
                e.data = e.data.map { field($0, e.type == .barcode ? "Barcode" : "QR code", always: false) }
                e.path = e.path.map { field($0, "Picture", always: false) }
                e.elements = e.elements?.map(name)
                return e
            }
            design.elements = design.elements.map(name)
            return Recent(design: design, rows: design.fields.isEmpty ? [Row(values: rows[0].values, copies: min(rows.reduce(0) { $0 + $1.copies }, PrintJob.maxLabels))] : rows)
        }
    }
}
