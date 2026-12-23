import Foundation

/// A design with its labels in one file, to keep or send to someone. Pictures travel inside it.
public enum LabelFile {
    public static let ext = "labels"
    static let maxBytes = 20_000_000

    struct Contents: Codable { var version: Int; var design: LabelSpec; var rows: [Recent.Row] }

    public static func data(_ r: Recent) throws -> Data {
        var d = r.design
        d.elements = try d.elements.map(embed)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(Contents(version: 1, design: d, rows: r.rows))
    }

    public static func read(_ url: URL) throws -> Recent {
        let name = url.lastPathComponent
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxBytes, let data = try? Data(contentsOf: url) else { throw LabelError("\(name) can't be opened.") }
        guard let c = try? JSONDecoder().decode(Contents.self, from: data), !c.design.elements.isEmpty else { throw LabelError("\(name) isn't a labellink file.") }
        guard c.version == 1 else { throw LabelError("\(name) was made by a newer labellink.") }
        // A file from someone else can't point at pictures on this Mac.
        guard !c.design.elements.contains(where: hasPath) else { throw LabelError("\(name) refers to pictures that aren't in it.") }
        return Recent(design: c.design, rows: c.rows.prefix(PrintJob.maxLabels).map { .init(values: $0.values, copies: min(max($0.copies, 1), PrintJob.maxLabels)) })
    }

    private static func embed(_ e: Element) throws -> Element {
        var e = e
        if let p = e.path {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: p)) else { throw LabelError("The picture \((p as NSString).lastPathComponent) can't be found.") }
            (e.path, e.imageBase64) = (nil, d.base64EncodedString())
        }
        e.elements = try e.elements?.map(embed)
        return e
    }
    private static func hasPath(_ e: Element) -> Bool { e.path != nil || (e.elements ?? []).contains(where: hasPath) }
}
